import AppKit
import Network
import Observation
import PaperwallCore
import SystemConfiguration

/// What the nearby sheet was opened for.
struct NearbyRequest: Identifiable {
    enum Pane { case send, receive }
    let id = UUID()
    var pane: Pane
    var items: [Item.ID] = []
    /// The title of a single card.
    var title = ""
}

/// A Mac that has been approved before.
struct KnownMac: Codable, Identifiable, Hashable {
    var key: Data
    var name: String
    var acceptsAlways: Bool
    var id: Data { key }
}

/// Sends cards to and receives cards from other Macs.
@MainActor
@Observable
final class Nearby {
    enum Sending: Equatable {
        case connecting(String)
        case comparing(String, code: String)
        case waiting(String, code: String)
        case sending(String, done: Int64, total: Int64)
        case finished(String, ShareResult)
        case failed(String)

        var isActive: Bool {
            switch self {
            case .finished, .failed: false
            default: true
            }
        }
    }

    enum Receiving {
        case asking(ShareRequest, isKnown: Bool)
        case receiving(String, done: Int64, total: Int64)
        case finished(String, count: Int)
        case failed(String)
    }

    private(set) var devices: [ShareDevice] = []
    /// macOS has been told not to let Paperwall look around the network.
    private(set) var isBlocked = false
    private(set) var sending: Sending?
    private(set) var receiving: Receiving?
    /// Receiving is on, but this Mac couldn't be made visible.
    private(set) var cannotReceive = false
    private(set) var macs: [KnownMac] = []

    var isReceiving = UserDefaults.standard.bool(forKey: "receivesNearby") {
        didSet {
            UserDefaults.standard.set(isReceiving, forKey: "receivesNearby")
            listen()
        }
    }

    /// Whether Macs on other networks may connect by address too.
    var isReceivingByAddress = UserDefaults.standard.bool(forKey: "receivesByAddress") {
        didSet {
            UserDefaults.standard.set(isReceivingByAddress, forKey: "receivesByAddress")
            listen()
        }
    }

    /// The port for connections by address is taken.
    private(set) var cannotReceiveByAddress = false

    /// How this Mac appears to others. Empty means the computer name.
    private(set) var name: String

    @ObservationIgnored private let model: WallModel
    @ObservationIgnored private var browser: ShareBrowser?
    @ObservationIgnored private var listener: ShareListener?
    @ObservationIgnored private var addressListener: ShareListener?
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var comparison: Question<Bool>?
    @ObservationIgnored private var current: Arrival?
    @ObservationIgnored private var connecting = 0
    /// The Mac being sent to. Its own name replaces a typed address once it answers.
    @ObservationIgnored private var partner = ""

    init(model: WallModel) {
        self.model = model
        let saved = UserDefaults.standard.string(forKey: "nearbyName") ?? ""
        name = saved.isEmpty ? Self.computerName : saved
        if let file, let data = try? Data(contentsOf: file) { macs = (try? JSONDecoder().decode([KnownMac].self, from: data)) ?? [] }
    }

    static var computerName: String { SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac" }

    private var file: URL? { model.library?.folder.appending(path: "nearby-macs.json") }
    private var identity: ShareIdentity? { model.library.flatMap { try? ShareIdentity(name: name, library: $0) } }

    func rename(_ new: String) {
        let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(trimmed, forKey: "nearbyName")
        let next = trimmed.isEmpty ? Self.computerName : trimmed
        guard next != name else { return }
        name = next
        listen()
    }

    // MARK: Known Macs

    private func known(_ peer: SharePeer) -> KnownMac? { macs.first { $0.key == peer.key } }

    private func remember(_ peer: SharePeer, acceptsAlways: Bool? = nil) {
        var mac = known(peer) ?? KnownMac(key: peer.key, name: peer.name, acceptsAlways: false)
        mac.name = peer.name
        if let acceptsAlways { mac.acceptsAlways = acceptsAlways }
        update(mac)
    }

    func update(_ mac: KnownMac) {
        if let index = macs.firstIndex(where: { $0.key == mac.key }) { macs[index] = mac } else { macs.append(mac) }
        save()
    }

    func forget(_ mac: KnownMac) {
        macs.removeAll { $0.key == mac.key }
        save()
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(macs) else { return }
        try? data.write(to: file, options: .atomic)
    }

    // MARK: Sending

    func startLooking() {
        guard browser == nil, let identity else { return }
        browser = ShareBrowser(excluding: identity.id) { [weak self] found in
            self?.isBlocked = found == nil
            self?.devices = found ?? []
        }
    }

    func stopLooking() {
        browser?.stop()
        browser = nil
        devices = []
    }

    func send(_ ids: [Item.ID], to device: ShareDevice) {
        guard sending?.isActive != true, let library = model.library, let identity else { return }
        sending = .connecting(device.name)
        partner = device.name
        sendTask = Task {
            do {
                let result = try await library.send(ids, to: device, as: identity) { session in
                    await self.compare(session)
                } progress: { done, total in
                    await self.sent(done, total)
                }
                sending = .finished(partner, result)
            } catch is CancellationError {
                sending = nil
            } catch { sending = .failed(error.localizedDescription) }
        }
    }

    private func sent(_ done: Int64, _ total: Int64) { sending = .sending(partner, done: done, total: total) }

    /// The first time, both people check the code. After that the other Mac proves who it is with its key.
    private func compare(_ session: ShareSession) async -> Bool {
        partner = session.peer.name
        if known(session.peer) == nil {
            sending = .comparing(session.peer.name, code: session.code)
            let question = Question(otherwise: false)
            comparison = question
            guard await question.wait() else { return false }
            remember(session.peer)
        }
        sending = .waiting(session.peer.name, code: session.code)
        return true
    }

    func codesMatch() { comparison?.answer(true) }

    func cancelSending() {
        comparison?.answer(false)
        sendTask?.cancel()
        if sending?.isActive != true { sending = nil }
    }

    // MARK: Receiving

    /// Turns visibility on or off to match the setting.
    func listen() {
        listener?.stop()
        listener = nil
        cannotReceive = false
        addressListener?.stop()
        addressListener = nil
        cannotReceiveByAddress = false
        guard isReceiving, let identity else { return }
        // Left behind only if Paperwall quit in the middle of a transfer.
        if connecting == 0, let folder = model.library?.folder { try? FileManager.default.removeItem(at: folder.appending(path: "incoming")) }
        do {
            listener = try ShareListener(as: identity) { [weak self] in self?.cannotReceive = $0 } onConnection: { [weak self] in self?.receive($0) }
        } catch { cannotReceive = true }
        guard isReceivingByAddress else { return }
        do {
            addressListener = try ShareListener(as: identity, port: sharePort) { [weak self] in self?.cannotReceiveByAddress = $0 } onConnection: { [weak self] in self?.receive($0) }
        } catch { cannotReceiveByAddress = true }
    }

    /// One connection from another Mac.
    @MainActor private final class Arrival {
        var name = ""
        var isAccepted = false
        var items: [ReceivedItem] = []
        var question: Question<ShareAnswer>?
        var task: Task<Void, Never>?
    }

    private func receive(_ connection: NWConnection) {
        guard connecting < 4, let library = model.library, let identity else { return connection.cancel() }
        let folder = model.importFolder
        let arrival = Arrival()
        connecting += 1
        arrival.task = Task {
            do {
                let result = try await library.receive(connection, as: identity, into: folder) { request in
                    await self.approve(request, arrival)
                } progress: { done, total in
                    await self.show(arrival, done, total)
                } arrived: { await self.keep($0, arrival) }
                receiving = .finished(arrival.name, count: result.sent)
            } catch {
                // A question that was never answered just goes away.
                if current === arrival { receiving = arrival.isAccepted && !(error is CancellationError) ? .failed(error.localizedDescription) : nil }
            }
            if current === arrival { current = nil }
            connecting -= 1
            if !arrival.items.isEmpty { model.receive(arrival.items) }
        }
    }

    private func approve(_ request: ShareRequest, _ arrival: Arrival) async -> ShareAnswer {
        guard current == nil else { return .busy }
        let peer = request.session.peer
        current = arrival
        arrival.name = peer.name
        let mac = known(peer)
        if mac?.acceptsAlways != true {
            receiving = .asking(request, isKnown: mac != nil)
            NSApp.requestUserAttention(.criticalRequest)
            let question = Question(otherwise: ShareAnswer.declined)
            arrival.question = question
            guard await question.wait() == .accepted else { return .declined }
        }
        arrival.isAccepted = true
        receiving = .receiving(peer.name, done: 0, total: request.bytes)
        return .accepted
    }

    private func show(_ arrival: Arrival, _ done: Int64, _ total: Int64) { receiving = .receiving(arrival.name, done: done, total: total) }
    private func keep(_ item: ReceivedItem, _ arrival: Arrival) { arrival.items.append(item) }

    func accept(always: Bool) {
        guard case .asking(let request, _) = receiving else { return }
        remember(request.session.peer, acceptsAlways: always)
        current?.question?.answer(.accepted)
    }

    func decline() { current?.question?.answer(.declined) }

    /// Stops a transfer, or puts away its result. Cards that already arrived stay.
    func dismissReceiving() {
        if let current { current.task?.cancel() } else { receiving = nil }
    }
}

/// A question on screen that some task is waiting on. Cancelling the task takes the fallback answer.
@MainActor
final class Question<Answer: Sendable> {
    private var waiting: CheckedContinuation<Answer, Never>?
    private var given: Answer?
    private let fallback: Answer

    init(otherwise fallback: Answer) { self.fallback = fallback }

    func wait() async -> Answer {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let given { continuation.resume(returning: given) } else { waiting = continuation }
            }
        } onCancel: { Task { @MainActor in self.answer(self.fallback) } }
    }

    func answer(_ answer: Answer) {
        guard given == nil else { return }
        given = answer
        waiting?.resume(returning: answer)
        waiting = nil
    }
}

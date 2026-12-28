import CryptoKit
import Foundation
import Network

public enum ShareError: LocalizedError, Equatable {
    case disconnected, unreachable, mismatch, declined, busy, noSpace, changed(String), tooMuch

    public var errorDescription: String? {
        switch self {
        case .disconnected: String(localized: "The connection to the other Mac was lost.")
        case .unreachable: String(localized: "The other Mac can't be reached. Check that Paperwall is open and receiving there, and that the two Macs are nearby or on the same network.")
        case .mismatch: String(localized: "The two Macs couldn't agree on a connection. Update Paperwall on both and try again.")
        case .declined: String(localized: "The other Mac declined.")
        case .busy: String(localized: "The other Mac is in the middle of another transfer. Try again when it's done.")
        case .noSpace: String(localized: "The other Mac doesn't have enough free space.")
        case .changed(let name): String(localized: "\(name) changed while it was being sent. Try again.")
        case .tooMuch: String(localized: "The other Mac sent more than it offered, so the transfer was stopped.")
        }
    }
}

/// Who this Mac is to others. The key is made once, so a Mac that was approved can be recognized again.
public struct ShareIdentity: Sendable {
    public var name: String
    let key: Curve25519.Signing.PrivateKey
    public var id: String { SharePeer.id(of: key.publicKey.rawRepresentation) }

    public init(name: String, library: Library) throws {
        self.name = name
        let file = library.folder.appending(path: "device-key")
        if let saved = try? Data(contentsOf: file), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: saved) {
            self.key = key
            return
        }
        key = .init()
        // Only this user account can read it.
        guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: key.rawRepresentation, attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
    }
}

public struct SharePeer: Hashable, Sendable {
    public let name: String
    public let key: Data
    public var id: String { Self.id(of: key) }
    static func id(of key: Data) -> String { String(Library.hex(SHA256.hash(data: key)).prefix(24)) }
}

/// A finished handshake: who is on the other side, and the code both Macs show.
public struct ShareSession: Sendable {
    public let peer: SharePeer
    /// Six digits worked out from the keys of this connection. If someone sits in between, the two Macs show different codes.
    public let code: String
    let channel: ShareChannel
}

/// Async reads and writes on a connection.
struct Wire: Sendable {
    let connection: NWConnection
    private static let queue = DispatchQueue(label: "paperwall.share")

    /// Straight to a Mac close by. Peer-to-peer Wi-Fi reaches it even when the two are on different networks, or on none.
    static var parameters: NWParameters {
        let parameters = routed
        parameters.includePeerToPeer = true
        return parameters
    }

    /// To an address, over whatever network leads there.
    static var routed: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 4
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.prohibitedInterfaceTypes = [.cellular]
        return parameters
    }

    func open() async throws {
        let (states, feed) = AsyncStream.makeStream(of: NWConnection.State.self)
        connection.stateUpdateHandler = { feed.yield($0) }
        connection.start(queue: Self.queue)
        for await state in states {
            switch state {
            case .ready: return
            case .failed, .cancelled: throw ShareError.unreachable
            default: continue
            }
        }
        throw CancellationError()
    }

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { $0 == nil ? done.resume() : done.resume(throwing: ShareError.disconnected) })
        }
    }

    func read(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
                if let data, data.count == count { done.resume(returning: data) } else { done.resume(throwing: ShareError.disconnected) }
            }
        }
    }

    /// Closes the connection when `work` is cancelled or takes too long, which ends any read or write in progress.
    func limited<T: Sendable>(to limit: Duration? = nil, _ work: @Sendable () async throws -> T) async throws -> T {
        let timer = limit.map { limit in Task { try await Task.sleep(for: limit); connection.cancel() } }
        defer { timer?.cancel() }
        return try await withTaskCancellationHandler {
            do { return try await work() } catch { throw Task.isCancelled ? CancellationError() : error }
        } onCancel: { connection.cancel() }
    }
}

/// Encrypted messages in both directions. Each frame is numbered, so none can be dropped, repeated or reordered.
actor ShareChannel {
    enum Frame { case message(ShareMessage), data(Data) }
    static let chunk = 1 << 20

    nonisolated let wire: Wire
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init(wire: Wire, sendKey: SymmetricKey, receiveKey: SymmetricKey) {
        self.wire = wire
        self.sendKey = sendKey
        self.receiveKey = receiveKey
    }

    private static func nonce(_ number: UInt64) throws -> ChaChaPoly.Nonce {
        try .init(data: Data(count: 4) + withUnsafeBytes(of: number.bigEndian) { Data($0) })
    }

    func send(_ message: ShareMessage) async throws { try await send(0, JSONEncoder().encode(message)) }
    func send(_ data: Data) async throws { try await send(1, data) }

    private func send(_ kind: UInt8, _ body: Data) async throws {
        let box = try ChaChaPoly.seal(Data([kind]) + body, using: sendKey, nonce: Self.nonce(sent))
        sent += 1
        let sealed = box.ciphertext + box.tag
        try await wire.write(withUnsafeBytes(of: UInt32(sealed.count).bigEndian) { Data($0) } + sealed)
    }

    /// `limit` keeps a Mac that hasn't been approved from filling up memory.
    func receive(limit: Int = 64 << 10) async throws -> Frame {
        let size = try await wire.read(4).reduce(0) { $0 << 8 | Int($1) }
        guard (17...(limit + 17)).contains(size) else { throw ShareError.mismatch }
        let sealed = try await wire.read(size)
        let box = try ChaChaPoly.SealedBox(nonce: Self.nonce(received), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        received += 1
        guard let plain = try? ChaChaPoly.open(box, using: receiveKey) else { throw ShareError.mismatch }
        if plain.first == 1 { return .data(plain.dropFirst()) }
        guard let message = try? JSONDecoder().decode(ShareMessage.self, from: plain.dropFirst()) else { throw ShareError.mismatch }
        return .message(message)
    }

    func message(limit: Int = 64 << 10) async throws -> ShareMessage {
        guard case .message(let message) = try await receive(limit: limit) else { throw ShareError.mismatch }
        return message
    }
}

extension ShareSession {
    private static let version = Data("PWL1".utf8)

    /// The sender's side commits to its key before seeing the other one. Without that step, someone in between
    /// could try keys until both codes happened to match.
    static func start(_ connection: NWConnection, as identity: ShareIdentity) async throws -> ShareSession {
        let wire = Wire(connection: connection)
        return try await wire.limited(to: .seconds(15)) {
            try await wire.open()
            let mine = Curve25519.KeyAgreement.PrivateKey()
            let myKey = mine.publicKey.rawRepresentation
            let commitment = Data(SHA256.hash(data: myKey))
            try await wire.write(version + commitment)
            let theirKey = try await wire.read(32)
            try await wire.write(myKey)
            return try await finish(wire, mine, theirKey, transcript: version + commitment + theirKey + myKey, isSender: true, identity)
        }
    }

    static func answer(_ connection: NWConnection, as identity: ShareIdentity) async throws -> ShareSession {
        let wire = Wire(connection: connection)
        return try await wire.limited(to: .seconds(15)) {
            try await wire.open()
            let opening = try await wire.read(36)
            guard opening.prefix(4) == version else { throw ShareError.mismatch }
            let commitment = Data(opening.suffix(32))
            let mine = Curve25519.KeyAgreement.PrivateKey()
            let myKey = mine.publicKey.rawRepresentation
            try await wire.write(myKey)
            let theirKey = try await wire.read(32)
            guard Data(SHA256.hash(data: theirKey)) == commitment else { throw ShareError.mismatch }
            return try await finish(wire, mine, theirKey, transcript: version + commitment + myKey + theirKey, isSender: false, identity)
        }
    }

    private static func finish(
        _ wire: Wire, _ mine: Curve25519.KeyAgreement.PrivateKey, _ theirKey: Data, transcript: Data, isSender: Bool, _ identity: ShareIdentity
    ) async throws -> ShareSession {
        let secret = try mine.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: theirKey))
        let salt = Data(SHA256.hash(data: transcript))
        func derive(_ purpose: String) -> SymmetricKey {
            secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data(purpose.utf8), outputByteCount: 32)
        }
        let toReceiver = derive("to receiver"), toSender = derive("to sender")
        let channel = ShareChannel(wire: wire, sendKey: isSender ? toReceiver : toSender, receiveKey: isSender ? toSender : toReceiver)
        let digits = derive("code").withUnsafeBytes { $0.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } } % 1_000_000
        let code = String(format: "%06d", digits)

        // Each side signs this connection's keys with its lasting key, which proves who it is.
        func claim(_ sender: Bool) -> Data { Data((sender ? "sender" : "receiver").utf8) + salt }
        try await channel.send(.hello(
            key: identity.key.publicKey.rawRepresentation, signature: try identity.key.signature(for: claim(isSender)), name: identity.name))
        guard case .hello(let key, let signature, let name) = try await channel.message(),
              let theirs = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
              theirs.isValidSignature(signature, for: claim(!isSender))
        else { throw ShareError.mismatch }
        return ShareSession(peer: SharePeer(name: Library.plainText(name, limit: 60), key: key), code: code, channel: channel)
    }
}

// MARK: Finding other Macs

public struct ShareDevice: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    let endpoint: NWEndpoint
    var isNearby = true
    var parameters: NWParameters { isNearby ? Wire.parameters : Wire.routed }

    init(id: String, name: String, endpoint: NWEndpoint) {
        self.id = id
        self.name = name
        self.endpoint = endpoint
    }

    /// A Mac somewhere else, from what someone typed: an IP address or a host name, with or without a port.
    public init?(address: String) {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        var (host, port) = (text, String(sharePort))
        if text.hasPrefix("["), let end = text.lastIndex(of: "]") {
            host = String(text[text.index(after: text.startIndex)..<end])
            let rest = text[text.index(after: end)...]
            if !rest.isEmpty {
                guard rest.hasPrefix(":") else { return nil }
                port = String(rest.dropFirst())
            }
        } else if text.count(where: { $0 == ":" }) == 1, let colon = text.firstIndex(of: ":") {
            host = String(text[..<colon])
            port = String(text[text.index(after: colon)...])
        }
        let isAllowed = host.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || ".-_:%".unicodeScalars.contains($0) }
        guard !host.isEmpty, isAllowed, let number = UInt16(port), number > 0 else { return nil }
        id = "address:\(host):\(number)"
        name = host
        endpoint = .hostPort(host: .init(host), port: .init(rawValue: number)!)
        isNearby = false
    }
}

/// The port for Macs that connect by address. Nearby ones learn theirs from the announcement.
public let sharePort: UInt16 = 8378

/// An address other Macs might reach this one at.
public struct ShareAddress: Hashable, Sendable, Identifiable {
    public enum Kind: Sendable { case tailscale, vpn, local }
    public let address: String
    public let kind: Kind
    public var id: String { address }

    init?(_ address: String, on interface: String) {
        let parts = address.split(separator: ".").compactMap { UInt8($0) }
        guard parts.count == 4 else { return nil }
        // Loopback, self-assigned, and the range proxy apps make up for themselves.
        if parts[0] == 127 || (parts[0], parts[1]) == (169, 254) || (parts[0] == 198 && parts[1] & 0xFE == 18) { return nil }
        if interface.hasPrefix("en") {
            kind = .local
        } else if ["utun", "ppp", "ipsec"].contains(where: interface.hasPrefix) {
            kind = parts[0] == 100 && parts[1] & 0xC0 == 64 ? .tailscale : .vpn
        } else { return nil }
        self.address = address
    }

    /// Tailscale first, then other VPNs, then the local network.
    public static func current() -> [ShareAddress] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var found: [ShareAddress] = []
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap({ $0?.pointee }) {
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), entry.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let string = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if let one = ShareAddress(string, on: String(cString: entry.ifa_name)), !found.contains(where: { $0.address == one.address }) { found.append(one) }
        }
        let order: [Kind] = [.tailscale, .vpn, .local]
        return order.flatMap { kind in found.filter { $0.kind == kind } }
    }
}

let shareService = "_paperwall._tcp"

/// Lists the Macs close by or on this network that are ready to receive.
@MainActor
public final class ShareBrowser {
    private let browser: NWBrowser

    /// `onChange` gets the devices, or nil when macOS doesn't allow looking around the network.
    public init(excluding own: String, onChange: @escaping @MainActor ([ShareDevice]?) -> Void) {
        browser = NWBrowser(for: .bonjourWithTXTRecord(type: shareService, domain: nil), using: Wire.parameters)
        browser.browseResultsChangedHandler = { results, _ in
            let devices = results.compactMap { result -> ShareDevice? in
                guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let record) = result.metadata,
                      let id = record["id"], id != own else { return nil }
                return ShareDevice(id: id, name: Library.plainText(name, limit: 60), endpoint: result.endpoint)
            }
            // A Mac on Wi-Fi and Ethernet shows up once.
            let unique = Dictionary(devices.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }).values
            let sorted = unique.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
            MainActor.assumeIsolated { onChange(sorted) }
        }
        browser.stateUpdateHandler = { state in
            if case .waiting(let error) = state, case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
                MainActor.assumeIsolated { onChange(nil) }
            }
        }
        browser.start(queue: .main)
    }

    public func stop() { browser.cancel() }
}

/// Makes this Mac visible to others and hands over their connections.
@MainActor
public final class ShareListener {
    private let listener: NWListener
    private var patience: Task<Void, Never>?
    public var port: UInt16? { listener.port?.rawValue }

    /// Without a `port`, Macs nearby find this one by its announcement. With one, Macs anywhere that can reach it connect by address.
    /// `onProblem` says whether other Macs can't get here. macOS holds the announcement back without an error
    /// until Paperwall is allowed on the local network, so silence counts as a problem too.
    public init(as identity: ShareIdentity, advertised: Bool = true, port: UInt16? = nil, onProblem: @escaping @MainActor (Bool) -> Void = { _ in },
                onConnection: @escaping @MainActor (NWConnection) -> Void) throws {
        let parameters = port == nil ? Wire.parameters : Wire.routed
        parameters.acceptLocalOnly = port == nil
        parameters.allowLocalEndpointReuse = port != nil
        listener = try NWListener(using: parameters, on: port.flatMap { .init(rawValue: $0) } ?? .any)
        let advertised = advertised && port == nil
        if advertised { listener.service = .init(name: identity.name, type: shareService, txtRecord: NWTXTRecord(["id": identity.id])) }
        listener.newConnectionLimit = 8
        listener.newConnectionHandler = { [listener] connection in
            listener.newConnectionLimit = 8
            MainActor.assumeIsolated { onConnection(connection) }
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready where !advertised: MainActor.assumeIsolated { onProblem(false) }
            case .waiting, .failed: MainActor.assumeIsolated { onProblem(true) }
            default: break
            }
        }
        listener.serviceRegistrationUpdateHandler = { [weak self] change in
            guard case .add = change else { return }
            MainActor.assumeIsolated {
                self?.patience?.cancel()
                onProblem(false)
            }
        }
        listener.start(queue: .main)
        guard advertised else { return }
        patience = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { onProblem(true) }
        }
    }

    public func stop() {
        patience?.cancel()
        listener.cancel()
    }
}

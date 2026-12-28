import PaperwallCore
import SwiftUI

/// Sends cards to another Mac, or gets this one ready to receive.
struct NearbySheet: View {
    @Bindable var nearby: Nearby
    let request: NearbyRequest
    @State private var pane: NearbyRequest.Pane
    @Environment(\.dismiss) private var dismiss
    /// Receiving has more to set up.
    private var showsMore: Bool { nearby.sending == nil && pane == .receive && nearby.isReceiving }

    init(nearby: Nearby, request: NearbyRequest) {
        self.nearby = nearby
        self.request = request
        _pane = State(initialValue: request.pane)
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let sending = nearby.sending {
                    SendingView(nearby: nearby, state: sending)
                } else {
                    VStack(spacing: 18) {
                        Picker("Direction", selection: $pane) {
                            Text("Send").tag(NearbyRequest.Pane.send)
                            Text("Receive").tag(NearbyRequest.Pane.receive)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        switch pane {
                        case .send: DevicePicker(nearby: nearby, request: request)
                        case .receive: ReceivePane(nearby: nearby)
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Divider()
            HStack {
                Spacer()
                if nearby.sending?.isActive == true {
                    Button("Cancel", role: .cancel) { nearby.cancelSending() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
                if case .comparing = nearby.sending {
                    Button("Codes Match") { nearby.codesMatch() }.buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.large)
            .padding(16)
        }
        .frame(width: 460, height: showsMore ? 560 : 460)
        .interactiveDismissDisabled(nearby.sending?.isActive == true)
        .onAppear { nearby.startLooking() }
        .onDisappear {
            nearby.stopLooking()
            nearby.cancelSending()
        }
    }
}

private struct DevicePicker: View {
    let nearby: Nearby
    let request: NearbyRequest
    @State private var entersAddress = false

    var body: some View {
        if request.items.isEmpty {
            ContentUnavailableView("Nothing to send", systemImage: "square.grid.2x2", description: Text("Pick some cards on the wall first."))
        } else {
            Text(request.title.isEmpty ? "Send \(request.items.count) items" : "Send “\(request.title)”")
                .font(.title3.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            if entersAddress {
                AddressEntry { nearby.send(request.items, to: $0) } back: { entersAddress = false }
            } else if nearby.isBlocked {
                ContentUnavailableView {
                    Label("Paperwall can't see your network", systemImage: "network.slash")
                } description: {
                    Text("Allow Paperwall under Local Network in System Settings, then try again.")
                } actions: {
                    Button("Open System Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!) }
                }
            } else if nearby.devices.isEmpty {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.small)
                    Text("Looking for nearby Macs…")
                    Text("On the other Mac, open Paperwall, choose File › Receive from Nearby Mac and turn on receiving. Keep Wi-Fi on and the two Macs close together. They can be on different networks.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 340, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(nearby.devices) { device in
                            DeviceRow(name: device.name) { nearby.send(request.items, to: device) }
                        }
                    }
                }
            }
            if !entersAddress {
                Button("Connect by Address…") { entersAddress = true }
                #if DEBUG
                    .onAppear { entersAddress = ProcessInfo.processInfo.environment["PAPERWALL_ENTERS"] == "1" }
                #endif
            }
        }
    }
}

/// For a Mac too far away to be found.
private struct AddressEntry: View {
    let send: (ShareDevice) -> Void
    let back: () -> Void
    @AppStorage("lastAddress") private var address = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        let device = ShareDevice(address: address)
        VStack(spacing: 14) {
            Text("On the other Mac, turn on “Receive from other networks” and enter the address it shows. Both Macs need to be on the same VPN, such as Tailscale.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Address", text: $address, prompt: Text(verbatim: "100.101.102.103"))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($isFocused)
                .onSubmit { if let device { send(device) } }
            HStack {
                Button("Back", action: back)
                Button("Send") { if let device { send(device) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(device == nil)
            }
        }
        .frame(maxWidth: 340, maxHeight: .infinity)
        .onAppear { isFocused = true }
    }
}

/// Lets Macs on other networks in, and shows where they can reach this one.
private struct AddressReceiving: View {
    @Bindable var nearby: Nearby
    @State private var addresses: [ShareAddress] = []

    var body: some View {
        Group {
            Toggle(isOn: $nearby.isReceivingByAddress) {
                Text("Receive from other networks")
                Text("For Macs far away that share a VPN with this one, such as Tailscale")
            }
            if nearby.isReceivingByAddress {
                if nearby.cannotReceiveByAddress {
                    Label("Couldn't start. Another app may be using port \(String(sharePort)).", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(addresses) { CopyRow(title: Text(verbatim: $0.address), detail: Text(Self.name($0.kind)), text: $0.address) }
                    if !addresses.contains(where: { $0.kind != .local }) {
                        Text("No VPN is connected. To reach this Mac from far away, install Tailscale on both Macs and sign in with the same account.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .task(id: nearby.isReceivingByAddress) {
            // A VPN can connect while this is on screen.
            while !Task.isCancelled {
                addresses = ShareAddress.current()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private static func name(_ kind: ShareAddress.Kind) -> LocalizedStringResource {
        switch kind {
        case .tailscale: "Tailscale"
        case .vpn: "VPN"
        case .local: "Local network"
        }
    }
}

private struct DeviceRow: View {
    let name: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "laptopcomputer").font(.system(size: 22)).foregroundStyle(.secondary).frame(width: 34)
            Text(name).lineLimit(1)
            Spacer()
            Button("Send", action: action).accessibilityLabel("Send to \(name)")
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
    }
}

private struct ReceivePane: View {
    @Bindable var nearby: Nearby

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: nearby.isReceiving ? "laptopcomputer.and.arrow.down" : "laptopcomputer.slash")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(nearby.isReceiving ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(height: 56)
            Text(!nearby.isReceiving ? "Receiving is off" : nearby.cannotReceive ? "Not visible yet" : "Ready to receive").font(.title3.weight(.semibold))
            Text(nearby.isReceiving
                ? "Nearby Macs can see this one as “\(nearby.name)” while Paperwall is open. Nothing arrives until you accept it."
                : "Turn it on so Macs close by or on your network can find this one and send you cards.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 340)
            Toggle("Receive from nearby Macs", isOn: $nearby.isReceiving).toggleStyle(.switch)
            if nearby.cannotReceive { NetworkWarning() }
            if nearby.isReceiving {
                Form { AddressReceiving(nearby: nearby) }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, -20)
            }
        }
    }
}

struct NetworkWarning: View {
    var body: some View {
        Label("Other Macs can't see this one yet. Check that Wi-Fi is on and that Paperwall is allowed under Local Network in System Settings.", systemImage: "exclamationmark.triangle")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SendingView: View {
    let nearby: Nearby
    let state: Nearby.Sending

    var body: some View {
        VStack(spacing: 18) {
            switch state {
            case .connecting(let name):
                ProgressView()
                Text("Connecting to \(name)…")
            case .comparing(let name, let code):
                Text("Does \(name) show this code?").font(.title3.weight(.semibold))
                CodeText(code: code)
                Text("If the codes are different, cancel: something else on the network may be answering for that Mac.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            case .waiting(let name, let code):
                ProgressView()
                Text("Waiting for \(name) to accept…")
                Text(CodeText.spaced(code)).monospacedDigit().foregroundStyle(.secondary)
            case .sending(let name, let done, let total):
                Text("Sending to \(name)").font(.title3.weight(.semibold))
                TransferProgress(done: done, total: total)
            case .finished(let name, let result):
                Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.tint)
                Text(result.sent > 0 ? "Sent \(result.sent) items to \(name)" : "\(name) already has everything").font(.title3.weight(.semibold))
                VStack(spacing: 4) {
                    if result.sent > 0, result.skipped > 0 { Text("\(result.skipped) were already there.") }
                    if result.unavailable > 0 { Text("\(result.unavailable) couldn't be found on this Mac and were left out.") }
                }
                .foregroundStyle(.secondary)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle").font(.system(size: 38, weight: .light)).foregroundStyle(.secondary)
                Text(message).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button("Back") { nearby.cancelSending() }
            }
        }
        .frame(maxWidth: 360, maxHeight: .infinity)
    }
}

private struct CodeText: View {
    let code: String
    static func spaced(_ code: String) -> String { "\(code.prefix(3)) \(code.suffix(3))" }

    var body: some View {
        Text(Self.spaced(code))
            .font(.system(size: 38, weight: .semibold, design: .rounded).monospacedDigit())
            .textSelection(.enabled)
            .accessibilityLabel(code.map(String.init).joined(separator: " "))
    }
}

private struct TransferProgress: View {
    let done: Int64
    let total: Int64

    private func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file).locale(.interface)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: Double(min(done, total)), total: Double(max(total, 1)))
            Text("\(size(done)) of \(size(total))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

/// Shown over the wall when another Mac wants to send something. It isn't a sheet, so it never waits behind one.
struct IncomingCard: View {
    let nearby: Nearby
    let model: WallModel
    @State private var always = false

    var body: some View {
        if let receiving = nearby.receiving {
            VStack(alignment: .leading, spacing: 14) {
                switch receiving {
                case .asking(let request, let isKnown):
                    let name = request.session.peer.name
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(name) wants to send \(request.count) items").font(.headline)
                        Text(request.bytes.formatted(.byteCount(style: .file).locale(.interface))).foregroundStyle(.secondary)
                    }
                    if !isKnown {
                        CodeText(code: request.session.code).frame(maxWidth: .infinity)
                        Text("Accept only if you know who is sending and they see the same code.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Toggle("Always accept from this Mac", isOn: $always)
                    HStack {
                        Spacer()
                        Button("Decline") { nearby.decline() }
                        Button("Accept") { nearby.accept(always: always) }.buttonStyle(.borderedProminent)
                    }
                case .receiving(let name, let done, let total):
                    Text("Receiving from \(name)").font(.headline)
                    TransferProgress(done: done, total: total)
                    HStack { Spacer(); Button("Cancel") { nearby.dismissReceiving() } }
                case .finished(let name, let count):
                    Text(count > 0 ? "\(count) items from \(name) are on your wall" : "You already have everything \(name) sent").font(.headline)
                    HStack {
                        Spacer()
                        Button("Done") { nearby.dismissReceiving() }
                        if count > 0 {
                            Button("Show") {
                                model.showReceived()
                                nearby.dismissReceiving()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                case .failed(let message):
                    Text(message).fixedSize(horizontal: false, vertical: true)
                    HStack { Spacer(); Button("OK") { nearby.dismissReceiving() } }
                }
            }
            .padding(18)
            .frame(width: 330)
            .background(.regularMaterial, in: .rect(cornerRadius: 18))
            .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.1)) }
            .shadow(color: .black.opacity(0.2), radius: 24, y: 10)
            .padding(18)
            .transition(.move(edge: .top).combined(with: .opacity))
            .onAppear { always = false }
        }
    }
}

struct NearbySettings: View {
    @Bindable var nearby: Nearby
    @State private var name = ""

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $nearby.isReceiving) {
                    Text("Receive from nearby Macs")
                    Text("Macs close by or on the same network can find this one while Paperwall is open")
                }
                TextField("Name", text: $name, prompt: Text(Nearby.computerName))
                    .onSubmit { nearby.rename(name) }
                if nearby.cannotReceive { NetworkWarning() }
                if nearby.isReceiving { AddressReceiving(nearby: nearby) }
            } footer: {
                Text("Transfers are encrypted and go straight from one Mac to the other.")
            }
            Section("Known Macs") {
                ForEach(nearby.macs) { mac in
                    HStack(spacing: 12) {
                        Text(mac.name).lineLimit(1)
                        Spacer()
                        Toggle("Always Accept", isOn: Binding(get: { mac.acceptsAlways }, set: { nearby.update(KnownMac(key: mac.key, name: mac.name, acceptsAlways: $0)) }))
                            .toggleStyle(.checkbox)
                        Button("Forget", systemImage: "minus.circle") { nearby.forget(mac) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Forget this Mac and ask for a code next time")
                    }
                }
                if nearby.macs.isEmpty { Text("Macs you exchange cards with appear here.").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .onAppear { name = nearby.name == Nearby.computerName ? "" : nearby.name }
        .onDisappear { nearby.rename(name) }
    }
}

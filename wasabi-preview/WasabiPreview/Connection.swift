import LocalAuthentication
import SwiftUI

// How the phone reaches Wasabi on the computer. Kept apart from the preferences: it needs Save, and it is what the first
// launch asks for.
struct ConnectionView: View {
    let mirror: Mirror
    @State private var server = Server()
    @State private var scanning = false
    @State private var problem: (server: Server, text: String)? // what the check before Save found, for these values
    @State private var attempt = 0 // bumped by Stop and on leaving, so a check that is still under way saves nothing
    @State private var checking = false
    @State private var forgetting = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Scan the pairing code", systemImage: "qrcode.viewfinder") { scanning = true }.tint(Wasabi.accent).listItemTint(Wasabi.accent).disabled(checking)
                } footer: {
                    Text("desktop/wasabi-remote.sh on the computer shows a QR code that fills in everything below.")
                }
                .wasabiRows()
                Picker("Connection", selection: $server.transport) {
                    Text("Tailscale").tag(Server.Transport.tailscale)
                    Text("Tor onion").tag(Server.Transport.onion)
                }
                .pickerStyle(.segmented)
                .wasabiRows()
                if server.transport == .onion {
                    Section {
                        TextField("xyz.onion", text: $server.onion).keyboardType(.URL)
                        SecureField("Client auth key", text: $server.onionKey)
                        TextField("Wasabi RPC port", value: $server.port, format: .number.grouping(.never)).keyboardType(.numberPad)
                    } header: {
                        Text("Onion service")
                    } footer: {
                        Text("The onion from the computer's HiddenServiceDir/hostname and the x25519 private key from tor-client.auth_private (the part after x25519:, or the whole line). Both stay in the Keychain; Tor runs inside this app.")
                    }
                    .wasabiRows()
                } else {
                    Section {
                        TextField("Host", text: $server.host).keyboardType(.URL)
                        TextField("Port", value: $server.port, format: .number.grouping(.never)).keyboardType(.numberPad)
                    } header: {
                        Text("Computer")
                    } footer: {
                        Text("Tailscale IP or name of the computer running Wasabi.")
                    }
                    .wasabiRows()
                }
                Section {
                    TextField("User", text: $server.user)
                    SecureField("Password", text: $server.password)
                } header: {
                    Text("JSON-RPC login")
                } footer: {
                    Text("desktop/wasabi-remote.sh sets all of this up on the computer and writes these values to ~/.config/wasabi-remote/phone.txt.")
                }
                .wasabiRows()
                // Not in the demo: a decoy neither shows nor deletes the real login.
                if !mirror.demo, Keychain.load() != nil {
                    Section {
                        Button("Forget this computer", role: .destructive) { forgetting = true }.disabled(checking)
                            .confirmationDialog("Forget this computer?", isPresented: $forgetting, titleVisibility: .visible) {
                                Button("Forget", role: .destructive) { mirror.forgetServer(); dismiss() }
                            } message: {
                                Text("Deletes the saved address, keys and login from this phone. Your wallet on the computer is not touched.")
                            }
                    }
                    .wasabiRows()
                }
                Section {
                    if mirror.demo {
                        Button("Leave the demo wallet") { Task { await leaveDemo() } }.tint(Wasabi.accent)
                    } else {
                        Button("Try the demo wallet") { mirror.loadDemo(); dismiss() }.tint(Wasabi.accent)
                    }
                } footer: {
                    Text(mirror.demo
                         ? "Your own wallet comes back after Face ID or your passcode."
                         : "A sample wallet with made-up coins, to look around without a computer. Nothing is sent anywhere.")
                }
                .wasabiRows()
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .dismissableKeyboard()
            .safeAreaInset(edge: .bottom) { checkResult }
            .navigationTitle("Connection")
            .toolbar {
                Button("Save") {
                    // The demo's own made-up login is never saved over the real one.
                    if mirror.demo, server == mirror.server { dismiss(); return }
                    Task { await save(check: true) }
                }
                .disabled(checking)
            }
            .onAppear { server = mirror.server }
            .onDisappear { attempt += 1 }
            .fullScreenCover(isPresented: $scanning) {
                ScannerSheet(title: "Scan the pairing code", fallback: "Paste the pairing link from phone.txt instead.", parse: server.paired) { server = $0 }
            }
        }
    }

    // Pinned below the form, not a row in it: on a phone the last rows are off screen when Save is tapped.
    @ViewBuilder private var checkResult: some View {
        if checking || problem?.server == server {
            VStack(alignment: .leading, spacing: 12) {
                if checking {
                    HStack { ProgressView(); Text(server.transport == .onion ? "Asking Wasabi over Tor, this can take a minute…" : "Asking Wasabi…") }
                    Button("Stop") { attempt += 1; checking = false }
                } else if let problem {
                    Label { Text(problem.text) } icon: { Icon(.warning, size: 14) }.foregroundStyle(Wasabi.error)
                    Button("Save anyway") { Task { await save(check: false) } }
                }
            }
            .font(.footnote).tint(Wasabi.accent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16).glassEffect(.regular, in: .rect(cornerRadius: 20)).padding()
        }
    }

    // Save first asks Wasabi for its status with the new values; what goes wrong is shown with "Save anyway" (the
    // computer may just be off).
    private func save(check: Bool) async {
        // Saving a new login also leaves the demo, so it asks what leaving does: a decoy stays a decoy.
        if mirror.demo, !(await ownerConfirmed()) { return }
        server.onion = server.onion.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        server.host = server.host.trimmingCharacters(in: .whitespacesAndNewlines)
        if check, !server.isBlank {
            attempt += 1
            let attempt = attempt
            let server = server
            checking = true
            var failure: String?
            do { try await server.check() } catch { failure = error.localizedDescription }
            guard attempt == self.attempt else { return } // stopped or left meanwhile
            checking = false
            if let failure { problem = (server, failure) }
            guard failure == nil, server == self.server else { return } // edited meanwhile: the next Save checks those
        }
        Keychain.save(server)
        if mirror.demo { mirror.leaveDemo() }
        mirror.server = server
        dismiss()
    }

    // The real wallet behind the demo, so a decoy handed over stays a decoy. No saved login: nothing to protect.
    private func leaveDemo() async {
        guard await ownerConfirmed() else { return }
        mirror.leaveDemo()
        dismiss()
    }

    // Face ID or the passcode. A phone without a passcode has nothing to ask (it would otherwise stay in the demo for good).
    private func ownerConfirmed() async -> Bool {
        let context = LAContext()
        guard Keychain.load() != nil, context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return true }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Show your own wallet")) == true
    }
}

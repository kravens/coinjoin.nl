import SwiftUI

// The app's own preferences, for every wallet. They apply right away; the wallet's privacy choice lives on the Privacy
// screen and the link to the computer under Connection.
struct SettingsView: View {
    @AppStorage("theme") private var theme = AppTheme.wasabi
    @AppStorage("taproot") private var taproot = true
    @AppStorage("customFee") private var customFee = false
    @AppStorage("decoy") private var decoy = false
    @Environment(\.dismiss) private var dismiss
    let mirror: Mirror

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Receive to Taproot addresses", isOn: $taproot)
                    Toggle("Custom fee rate when sending", isOn: $customFee)
                } header: {
                    Text("Sending and receiving")
                } footer: {
                    Text("Taproot is the newest address type; turn it off to hand out SegWit addresses to senders whose wallets cannot pay Taproot. A custom fee rate adds a sat/vB choice next to the confirmation times.")
                }
                .wasabiRows()
                Section {
                    Picker("Theme", selection: $theme) {
                        Text("Wasabi").tag(AppTheme.wasabi)
                        Text("Black").tag(AppTheme.black)
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("Black keeps most of the screen pure black, so OLED pixels stay off and use less energy.")
                }
                .wasabiRows()
                // Not in the demo while a login is saved: there the switch would tell whoever holds the phone that this is
                // a decoy, and let them turn it off without Face ID.
                if !mirror.demo || Keychain.load() == nil { Section {
                    Toggle("Open with the demo wallet", isOn: $decoy)
                } header: {
                    Text("Decoy")
                } footer: {
                    Text("The app opens, and returns from the background, showing the demo wallet's made-up coins, so whoever holds your phone does not see your own. Your wallet comes back under Connection, after Face ID or your passcode.")
                }
                .wasabiRows() }
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

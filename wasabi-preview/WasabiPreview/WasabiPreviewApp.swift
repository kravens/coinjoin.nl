import SwiftUI

@main
struct WasabiPreviewApp: App {
    init() {
        #if DEBUG
        Bitcoin.selfCheck()
        WasabiIcon.selfCheck()
        #endif
    }

    var body: some Scene {
        WindowGroup { RootView() }
    }
}

// Owns the theme. @AppStorage re-evaluates reliably in a View, not in the App struct, and dark mode goes through the
// windows: preferredColorScheme does not revert once set back to nil, overrideUserInterfaceStyle does, and sheets follow.
struct RootView: View {
    @AppStorage("theme") private var theme = AppTheme.wasabi

    var body: some View {
        ContentView()
            .environment(\.appTheme, theme)
            .onChange(of: theme, initial: true) {
                let style: UIUserInterfaceStyle = theme == .black ? .dark : .unspecified
                for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                    scene.windows.forEach { $0.overrideUserInterfaceStyle = style }
                }
            }
    }
}

// One home screen under a NavigationStack; Receive and Send open as sheets, so pulling down always lands back home.
// Details (a transaction, a coin, the Privacy screen) push onto the stack. Everything that is not the wallet itself
// (connection, Privacy, Settings, node facts) lives in the side menu behind the ≡ button.
struct ContentView: View {
    @State private var mirror = Mirror()
    @State private var flow: Flow?
    @State private var path = NavigationPath()
    @State private var sheet: MenuSheet?
    @State private var menu = false
    @State private var scanning = false
    @State private var scanDrag: CGFloat = 0 // the right-edge pan in progress; a camera glyph follows it
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("decoy") private var decoy = false
    @State private var networkChanges = 0

    // The refresh loop restarts, dropping a request stuck on a dead link, when any of these change.
    private struct LoopKey: Equatable { let session: Int; let active: Bool; let network: Int }

    enum Flow: Identifiable, Equatable {
        case receive
        case send(Bitcoin.Payment?) // pre-filled from a scan, or empty from the action bar
        var id: String {
            switch self {
            case .receive: "receive"
            case .send: "send"
            }
        }
    }

    enum Route: Hashable { case privacy }
    enum MenuSheet: String, Identifiable { case connection, settings; var id: String { rawValue } }

    init() {
        #if DEBUG
        if let flow = Screen.current?.flow { _flow = State(initialValue: flow) }
        if Screen.current == .privacy { _path = State(initialValue: NavigationPath([Route.privacy])) }
        if Screen.current == .menu { _menu = State(initialValue: true) }
        #endif
    }

    var body: some View {
        NavigationStack(path: $path) {
            HomeView(mirror: mirror) { path.append($0) }
                .safeAreaBar(edge: .bottom) { ActionBar(mirror: mirror) { flow = $0 } }
                .navigationTitle(mirror.wallet ?? "Wasabi")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { menuButton }
                    ToolbarItem(placement: .principal) { walletMenu }.sharedBackgroundVisibility(.hidden)
                    ToolbarItem(placement: .topBarTrailing) {
                        // The findable twin of the right-edge swipe: edge gestures are neither discoverable nor usable with VoiceOver.
                        Button("Scan to pay", systemImage: "qrcode.viewfinder") { scanning = true }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { mirror.discreet.toggle() } label: {
                            Label { Text(mirror.discreet ? "Show amounts" : "Discreet mode") } icon: { Image(uiImage: (mirror.discreet ? WasabiIcon.eyeHide : .eyeShow).uiImage) }
                        }
                    }
                }
                .navigationDestination(for: HistoryItem.self) { TransactionView(mirror: mirror, item: $0) }
                .navigationDestination(for: [HistoryItem].self) { PrivacyRoundsView(mirror: mirror, rounds: $0) }
                .navigationDestination(for: Coin.self) { CoinView(mirror: mirror, coin: $0) }
                .navigationDestination(for: AddressProof.self) { AddressProofView(mirror: mirror, proof: $0) }
                .navigationDestination(for: Route.self) { _ in PrivacyView(mirror: mirror) }
        }
        .tint(Wasabi.accent)
        .sideMenu(open: $menu, edgeSwipe: path.isEmpty) { menuContent }
        // Pan in from the right screen edge on the home: the scanner. A screen-edge pan only starts in the system's edge
        // strip, so coin rows keep their trailing swipe action everywhere else.
        .gesture(EdgePan(edge: .right, enabled: path.isEmpty && !menu) { scanDrag = max(0, -$0) } ended: { x, velocity in
            withAnimation(.spring(duration: 0.3)) {
                if EdgePan.projected(-x, velocity: -velocity) > EdgePan.commit { scanning = true }
                scanDrag = 0
            }
        })
        .overlay(alignment: .trailing) { if scanDrag > 0, !reduceMotion { scanHint } }
        .fullScreenCover(isPresented: $scanning) { ScannerSheet(network: mirror.network) { flow = .send($0) } }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .connection: ConnectionView(mirror: mirror).decoyCover(mirror)
            case .settings: SettingsView(mirror: mirror).decoyCover(mirror)
            }
        }
        .sheet(item: $flow) { flow in
            switch flow {
            case .receive: ReceiveView(mirror: mirror)
            case .send(let payment): SendView(mirror: mirror, payment: payment)
            }
        }
        .wasabiAlerts(mirror, active: flow == nil && sheet == nil)
        .overlay { if mirror.busy, flow == nil { ProgressView().padding().glassEffect() } }
        // Decoy: the app switcher's snapshot may be taken before the demo below is drawn, so the real wallet is covered
        // as soon as the app stops being in front.
        .decoyCover(mirror)
        // Decoy: leaving the app puts the demo wallet back, with nothing of the real one left open behind it.
        .onChange(of: scenePhase) {
            guard scenePhase == .background, decoy, !mirror.demo else { return }
            flow = nil; sheet = nil; menu = false; path = NavigationPath()
            mirror.loadDemo()
        }
        .onAppear {
            if mirror.server.user.isEmpty { sheet = .connection }
            #if DEBUG
            if Screen.current == .connection { sheet = .connection }
            if Screen.current == .settings { sheet = .settings }
            #endif
        }
        // Polls while the app is in front. Coming back to the app or a network change (Tailscale's tunnel coming up, Wi-Fi
        // to cellular) restarts it at once instead of waiting out a request's timeout on the old path.
        .task(id: LoopKey(session: mirror.session, active: scenePhase == .active, network: networkChanges)) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await mirror.refresh()
                try? await Task.sleep(for: .seconds(mirror.torProgress == nil ? 5 : 1))
            }
        }
        .task { for await _ in Mirror.networkChanges().dropFirst() { networkChanges += 1 } }
        #if DEBUG
        .onChange(of: mirror.history.count, initial: true) {
            if Screen.current == .rounds, path.isEmpty, let chain = HistoryItem.chains(mirror.history).first(where: { $0.count > 1 }) { path.append(chain) }
            if Screen.current == .transaction, path.isEmpty, let first = mirror.history.max(by: { $0.datetime < $1.datetime }) { path.append(first) }
            if Screen.current == .proof, path.isEmpty, let sent = mirror.history.first(where: { !mirror.spentFrom($0.tx).isEmpty }) {
                path.append(sent)
                path.append(AddressProof(item: sent, address: mirror.spentFrom(sent.tx)[0].address))
            }
        }
        .onChange(of: mirror.coins.count) {
            if Screen.current == .coin, path.isEmpty, let coin = mirror.coins.max(by: { $0.anonymityScore < $1.anonymityScore }) { path.append(coin) }
        }
        #endif
    }

    // A camera glyph peeks in with the finger, so the right-edge pan has something to follow before the scanner opens.
    private var scanHint: some View {
        Image(systemName: "qrcode.viewfinder").font(.title2)
            .frame(width: 56, height: 56)
            .glassEffect(.regular, in: .circle)
            .offset(x: max(-16, 72 - scanDrag))
            .accessibilityHidden(true)
    }

    // ≡ opens the side menu. The link light used to sit here; now a grey dot on the button says the link is down.
    private var menuButton: some View {
        // A custom view, not a Label: the toolbar renders Label icons as bare template images and drops the badge.
        Button { menu = true } label: {
            Image(systemName: "line.3.horizontal")
                .overlay(alignment: .topTrailing) {
                    if mirror.link == .failed {
                        Circle().fill(.gray).frame(width: 8, height: 8)
                            .overlay(Circle().strokeBorder(.background, lineWidth: 1))
                            .offset(x: 5, y: -4)
                    }
                }
        }
        .accessibilityLabel("Menu")
        .accessibilityValue(mirror.link == .failed ? "Link timed out" : "")
    }

    // By scope: the link to the computer on top (what the ≡ dot is about; tapping it edits the connection), then this
    // wallet's privacy and the app's own settings, then what the computer's Wasabi reports, for reference.
    private var menuContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            Button { menu = false; sheet = .connection } label: {
                HStack {
                    LinkStatus(mirror: mirror)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("menu.connection")
            .accessibilityHint("Edit the connection")
            if mirror.link == .failed {
                Button("Retry now") { Task { await mirror.refresh() } }
                    .buttonStyle(.glass)
                    .disabled(mirror.refreshing)
            }
            Divider()
            menuItem("Privacy", .shieldTick, detail: mirror.wallet.map { "\($0): \(mirror.privacyStop.name)" }) { path.append(Route.privacy) }
            menuItem("Settings", .settings, detail: "Addresses, fees, theme") { sheet = .settings }
            if let status = mirror.status {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("WASABI ON THE COMPUTER").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                    nodeRow(.network, "Network", status.network)
                    nodeRow(.tor, "Tor", status.torStatus)
                    nodeRow(.blockHeight, "Block height", status.bestBlockchainHeight)
                    if status.filtersLeft > 0 { LabeledContent { Text("\(status.filtersLeft)") } label: { Label("Filters left", systemImage: "arrow.down.circle") } }
                    nodeRow(.peers, "Peers", "\(status.peers.filter(\.isConnected).count)")
                }
                .font(.subheadline)
            }
        }
    }

    private func menuItem(_ title: String, _ icon: WasabiIcon, detail: String? = nil, _ act: @escaping () -> Void) -> some View {
        Button { menu = false; act() } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
            } icon: { Icon(icon, size: 20) }
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func nodeRow(_ icon: WasabiIcon, _ label: String, _ value: String) -> some View {
        LabeledContent { Text(value).monospacedDigit() } label: { Label { Text(label) } icon: { Icon(icon, size: 16) } }
    }

    // The wallet name is the title; tapping it switches wallets. Toolbars render Labels icon-only, so the name lives here.
    private var walletMenu: some View {
        Menu {
            Picker("Wallet", selection: Binding { mirror.wallet } set: { mirror.wallet = $0; Task { await mirror.refresh() } }) {
                ForEach(mirror.wallets, id: \.self) { Text($0).tag(Optional($0)) }
            }
        } label: {
            HStack(spacing: 7) {
                WasabiLogo().frame(height: 17)
                Text(mirror.wallet ?? "Wasabi").font(.headline).foregroundStyle(.primary)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }
        }
        .tint(.primary)
        .accessibilityLabel("Wallet \(mirror.wallet ?? "not chosen"), switch wallet")
    }
}

// Passphrase prompt and notices. Alerts only present from the topmost screen, so the home passes `active: false` while a
// flow sheet is up and the sheet shows them instead.
struct WasabiAlerts: ViewModifier {
    let mirror: Mirror
    let active: Bool
    @State private var typed = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: mirror.passphrase?.id) { typed = "" } // also when a decoy relock took the prompt away
            .alert(mirror.passphrase?.title ?? "", isPresented: Binding { active && mirror.passphrase != nil } set: { if !$0 { mirror.passphrase = nil } }, presenting: mirror.passphrase) { request in
                SecureField("Wallet passphrase", text: $typed)
                Button("Cancel", role: .cancel) { typed = "" }
                Button("Continue") {
                    let password = typed
                    typed = ""
                    Task { await mirror.perform(request.title, password: password, request.action) }
                }
            } message: { _ in
                Text("The wallet is not logged in on your computer. The passphrase is sent once and not stored.")
            }
            .alert("Wasabi", isPresented: Binding { active && mirror.notice != nil } set: { if !$0 { mirror.notice = nil } }, presenting: mirror.notice) { _ in
                Button("OK") {}
            } message: { Text($0) }
    }
}

extension View {
    func wasabiAlerts(_ mirror: Mirror, active: Bool = true) -> some View { modifier(WasabiAlerts(mirror: mirror, active: active)) }

    // Common list header: connection error, or the unloaded-wallet state with a Load button.
    @ViewBuilder func walletGate(_ mirror: Mirror) -> some View {
        if mirror.status == nil || !mirror.walletLoaded, mirror.error == nil, mirror.linkError == nil {
            ConnectingLoader(transport: mirror.server.transport, progress: mirror.torProgress)
        } else if let error = mirror.error ?? (mirror.status == nil || !mirror.walletLoaded ? mirror.linkError : nil) {
            Label { Text(error) } icon: { Icon(.warning) }.foregroundStyle(Wasabi.error)
        } else if let walletError = mirror.walletError, let wallet = mirror.wallet {
            Label(walletError, systemImage: "lock").foregroundStyle(.secondary)
            if mirror.walletNotLoaded {
                Button("Load \(wallet) on the computer") {
                    Task { await mirror.perform("Load wallet") { _ in try await mirror.rpc.call("loadwallet", params: [wallet]); return nil } }
                }
            }
        } else {
            self
        }
    }
}

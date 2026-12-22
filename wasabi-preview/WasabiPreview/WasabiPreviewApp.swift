import CryptoKit
import LocalAuthentication
import Network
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

@MainActor @Observable
final class Mirror {
    var server = Keychain.load() ?? Server() {
        didSet {
            failingSince = nil; error = nil; linkError = nil; torProgress = nil; status = nil; updated = nil; walletLoaded = false
            // Another computer: an answer still on its way from the old one must not land here, nor its coin list stay.
            if server != oldValue { session += 1; allCoins = [] }
        }
    }
    var wallets: [String] = []
    var wallet: String? = UserDefaults.standard.string(forKey: "wallet") {
        didSet {
            guard wallet != oldValue else { return }
            if !demo { UserDefaults.standard.set(wallet, forKey: "wallet") }
            loadPrivacyStop(); seenIncoming = nil; coinjoinHint = nil; allCoins = []
            // Never the old wallet's numbers under the new wallet's name.
            info = nil; coins = []; history = []; payments = []; walletError = nil; walletLoaded = false
        }
    }
    // The privacy slider's stop, per wallet; the default is the desktop's Default Strategy.
    var privacyStop = PrivacyStop.balanced {
        didSet {
            #if DEBUG
            if Screen.current != nil { return } // screenshot runs force a stop without leaving it behind in the simulator
            #endif
            if let wallet, !demo { UserDefaults.standard.set(privacyStop.rawValue, forKey: "privacy." + wallet) }
        }
    }
    // A private payment on a Lower fees wallet starts coinjoin for that payment only; Wasabi itself would keep going until
    // every coin is private, so refresh stops it again once no payment waits. ponytail: only while the app refreshes; a
    // phone left closed lets rounds run until it opens again (or the wallet is private), a desktop-side stop if that bites.
    var stopAfterPayments: Bool {
        get { wallet.map { UserDefaults.standard.bool(forKey: "paymentStop." + $0) } ?? false }
        set { if let wallet { UserDefaults.standard.set(newValue, forKey: "paymentStop." + wallet) } }
    }
    var coinjoinHint: String? // why a coinjoin did not start by itself (wallet not logged in on the computer); shown quietly, never as a prompt
    var allCoins: [Coin] = [] // listcoins, fetched when a coin screen opens
    // Incoming txids already on screen, tagged with their wallet so a refresh that lands after a wallet switch can never
    // make the new wallet's history look "new" and start a coinjoin on it. nil until a wallet's first history.
    private var seenIncoming: (wallet: String, txs: Set<String>)?
    var discreet = UserDefaults.standard.bool(forKey: "discreet") {
        didSet { UserDefaults.standard.set(discreet, forKey: "discreet") }
    }
    var status: Status?
    var info: WalletInfo?
    var coins: [Coin] = []
    var history: [HistoryItem] = []
    var payments: [CoinjoinPayment] = []
    var fees: FeeRates = [:]
    var error: String?
    var walletError: String?
    var walletLoaded = false // info, coins, history and payments belong to `wallet`
    var updated: Date?
    var notice: String?
    var passphrase: PassphraseRequest?
    var busy = false
    var torProgress: Int? // 0...100 while Arti bootstraps; nil on Tailscale or once ready
    var linkError: String? // last link failure (Tor circuit, timeout); the dashboard keeps showing the last good data
    var refreshing = false
    private var failingSince: Date?
    // The demo wallet is on screen: made-up data, no link, nothing written to the Keychain or the real wallet's settings.
    private(set) var demo = false
    // Bumped when the demo starts or ends: a refresh still waiting on the old link checks it after every answer, so a
    // late answer from the real wallet never lands in the decoy (or the demo's in the real wallet).
    private(set) var session = 0

    enum Link { case connecting, connected, failed }
    var link: Link {
        if linkError != nil { return .failed }
        return torProgress != nil || updated == nil ? .connecting : .connected
    }

    init() {
        #if DEBUG
        // Simulator runs: `SIMCTL_CHILD_WASABI_RPC_PASSWORD=... simctl launch ...` skips the Settings sheet.
        let env = ProcessInfo.processInfo.environment
        if let password = env["WASABI_RPC_PASSWORD"] {
            server = Server(host: env["WASABI_RPC_HOST"] ?? "127.0.0.1", user: env["WASABI_RPC_USER"] ?? "preview", password: password)
            // WASABI_ONION_KEY is a C tor .auth_private line: <onion>:descriptor:x25519:<key>.
            if let line = env["WASABI_ONION_KEY"], let onion = line.split(separator: ":").first {
                server.transport = .onion
                server.onion = onion + ".onion"
                server.onionKey = line
            }
        }
        if let flag = env["WASABI_DISCREET"] { discreet = flag == "1" }
        if env["WASABI_DEMO"] == "1" { loadDemo() }
        #endif
        if UserDefaults.standard.bool(forKey: "decoy") { loadDemo() }
        loadPrivacyStop()
    }

    private func loadPrivacyStop() {
        #if DEBUG
        if let stop = Screen.current?.stop { privacyStop = stop; return }
        #endif
        privacyStop = wallet.flatMap { UserDefaults.standard.string(forKey: "privacy." + $0) }.flatMap(PrivacyStop.init) ?? .balanced
    }

    // A mutating call that needs the wallet passphrase; the typed passphrase only ever lives in the retry call.
    struct PassphraseRequest: Identifiable {
        let id = UUID()
        let title: String
        let action: @MainActor (String) async throws -> String?
    }

    var rpc: WasabiRPC { WasabiRPC(server: server) }
    var network: Bitcoin.Network? { status.map { Bitcoin.Network(wasabi: $0.network) } } // nil until getstatus answered
    var target: Int { info?.anonScoreTarget ?? 5 }
    var balance: Int { info?.balance ?? coins.reduce(0) { $0 + $1.amount } }
    var walletNotLoaded: Bool { walletError?.contains("no wallet loaded") == true }
    var ready: Bool { status != nil && walletLoaded && error == nil && walletError == nil }

    // Wasabi's buckets (SmartCoinExtensions.cs): private at/above the anon target, semi-private from 2 (Constants.SemiPrivateThreshold).
    var privacy: (private: Int, semi: Int, nonPrivate: Int) {
        coins.reduce(into: (0, 0, 0)) { acc, c in
            if c.anonymityScore >= Double(target) { acc.0 += c.amount } else if c.anonymityScore >= 2 { acc.1 += c.amount } else { acc.2 += c.amount }
        }
    }

    var privacyPercentage: Int { Self.privacyPercentage(coins, target: target) }

    // Plain words for the home tile; Wasabi's own state names stay on the Privacy screen.
    var coinjoinState: (text: String, active: Bool) {
        switch info?.coinjoinStatus {
        case "In progress", "In critical phase": ("Making your coins private…", true)
        case "In schedule": ("Waiting for the next round", true)
        case nil: ("Unknown", false)
        default: (privacyPercentage >= 100 ? "All coins are private" : "Paused", false)
        }
    }

    // Same weighting as Wallet.GetPrivacyPercentage() in Wasabi, so the number matches the desktop: semi-private coins count partly.
    nonisolated static func privacyPercentage(_ coins: [Coin], target: Int) -> Int {
        let current = coins.reduce(0.0) { sum, c in
            let cap = Double(c.anonymityScore >= Double(target) ? target - 1 : target - 2)
            return sum + Double(c.amount) * min(c.anonymityScore - 1, cap)
        }
        let max = Double(coins.reduce(0) { $0 + $1.amount }) * Double(target - 1)
        return max == 0 ? 0 : Int(current * 100 / max)
    }

    func refresh() async {
        // The demo wallet is the whole truth, no link is ever tried. Switching wallet in the demo cleared the data;
        // this puts that wallet's made-up data back instead of leaving it on "Connecting" for ever.
        if demo { if !walletLoaded, let wallet { loadDemo(wallet) }; return }
        let session = session
        refreshing = true
        defer { refreshing = false }
        if server.transport == .onion, !server.isBlank {
            await Task.detached { Tor.start() }.value // opens Arti's state on disk; keep it off the main thread
            guard session == self.session else { return }
            // Arti waits for bootstrap before connecting anyway; polling instead keeps the progress visible.
            if let progress = Tor.progress, progress < 100 {
                torProgress = progress
                return
            }
        }
        torProgress = nil
        let rpc = rpc
        let started = Date.now // a Tor request can hang for minutes, so the grace period counts from when it began
        do {
            let status: Status = try await rpc.call("getstatus")
            let wallets = try await rpc.call("listwallets", as: [WalletName].self).map(\.walletName)
            var fees: FeeRates?
            do { fees = try await rpc.call("getfeerates") } catch where !RPCError.isTransport(error) {}
            guard session == self.session else { return }
            self.status = status
            self.wallets = wallets
            if let fees { self.fees = fees }
            error = nil
            linkError = nil
            failingSince = nil
            updated = .now
        } catch where RPCError.isTransport(error) {
            if session == self.session { linkFailed(error, started: started) }
            return
        } catch {
            if session == self.session { self.error = error.localizedDescription } // Wasabi itself said no (wrong RPC password, ...)
            return
        }

        if wallet.map(wallets.contains) != true { wallet = wallets.first }
        guard let wallet else { walletLoaded = true; return }
        do {
            // getwalletinfo fails when no coordinator is configured; balance then falls back to the coin sum.
            var info: WalletInfo?
            do { info = try await rpc.call("getwalletinfo", wallet: wallet) } catch where !RPCError.isTransport(error) {}
            let coins: [Coin] = try await rpc.call("listunspentcoins", wallet: wallet)
            let history: [HistoryItem] = try await rpc.call("gethistory", wallet: wallet)
            var payments: [CoinjoinPayment]? // nil when unknown: never read as "no payment waits"
            do { payments = try await rpc.call("listpaymentsincoinjoin", wallet: wallet) } catch where !RPCError.isTransport(error) {}
            guard self.wallet == wallet, session == self.session else { return } // switched meanwhile; that wallet's own refresh fills these in
            self.info = info
            self.coins = coins
            self.history = history
            self.payments = payments ?? []
            walletLoaded = true
            walletError = nil
            // A payment that was not on screen before: this is what "after receiving" means while the app is open.
            let incoming = Set(history.filter { $0.amount > 0 && !$0.islikelycoinjoin }.map(\.tx))
            let fresh = seenIncoming.map { $0.wallet == wallet && !incoming.subtracting($0.txs).isEmpty } ?? false
            seenIncoming = (wallet, incoming)
            if fresh { await autoCoinjoin() }
            if let payments, stopAfterPayments, !payments.contains(where: \.waiting) { await stopPaymentCoinjoin(wallet) }
        } catch where RPCError.isTransport(error) {
            if session == self.session { linkFailed(error, started: started) } // keep the last coins and history on screen
        } catch {
            guard self.wallet == wallet, session == self.session else { return }
            coins = []
            history = []
            payments = []
            walletLoaded = true // loaded as far as it goes: the gate shows walletError
            walletError = error.localizedDescription
        }
    }

    // With data on screen a dropped link only greys the top-left light. Before the first answer, a slow first Tor circuit
    // (Arti reports it as a timeout) still counts as connecting for 3 minutes.
    // The phone's network path, each time it changes; the first value is the current path.
    static func networkChanges() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { _ in continuation.yield() }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: .global(qos: .utility))
        }
    }

    private func linkFailed(_ error: any Error, started: Date) {
        if Task.isCancelled { return } // the refresh loop restarted (foreground, network change); the link did not fail
        let since = failingSince ?? started
        failingSince = since
        if status == nil, server.transport == .onion, Date.now.timeIntervalSince(since) < 180 { return }
        linkError = error.localizedDescription
    }

    // Starts a coinjoin the way the desktop's auto-coinjoin would, for hot wallets only and without ever prompting: a wallet
    // that is not logged in on the computer gets a quiet hint in the Privacy tile. Balanced stops once every coin reaches the
    // target (desktop Play); More private stays armed for whatever arrives next (desktop auto-coinjoin, Wasabi's
    // stopWhenAllMixed parameter false). Neither overrides Wasabi's stop threshold. Skipped when the desktop's own auto-coinjoin is on.
    func autoCoinjoin() async {
        #if DEBUG
        // Simulator and screenshot runs talk to the live wallet read-only; nothing may start from them.
        if Screen.current != nil || ProcessInfo.processInfo.environment["WASABI_RPC_PASSWORD"] != nil { return }
        #endif
        guard !demo, privacyStop != .cheap, let wallet, let info, info.canAutoCoinjoin, info.isAutoCoinjoin != true, !info.coinjoining else { return }
        let session = session
        // An answer that comes after the decoy relocked or the wallet changed says nothing here: the hint names the wallet.
        var current: Bool { session == self.session && self.wallet == wallet }
        do {
            try await rpc.call("startcoinjoin", params: ["", privacyStop == .balanced, false] as [any Sendable], wallet: wallet)
            if current { coinjoinHint = nil }
        } catch where !current {
        } catch let error as RPCError where error.needsPassphrase {
            coinjoinHint = "New coins arrived. Log in to \(wallet) on your computer and they will be made private."
        } catch {
            coinjoinHint = error.localizedDescription
        }
    }

    private func stopPaymentCoinjoin(_ wallet: String) async {
        guard privacyStop == .cheap, info?.coinjoining == true else { stopAfterPayments = false; return }
        do {
            try await rpc.call("stopcoinjoin", wallet: wallet)
            stopAfterPayments = false
        } catch {} // kept, so the next refresh tries again
    }

    // Whether this Wasabi has setanonscoretarget, which older ones do not. Asked without the number it needs, so nothing
    // changes: Wasabi then answers how many parameters it expected, or that there is no such method.
    func canSetTarget() async -> Bool {
        guard !demo, let wallet else { return false }
        do { try await rpc.call("setanonscoretarget", wallet: wallet) } catch { return error.localizedDescription.contains("parameters were expected") }
        return false
    }

    // Runs a mutating action. If Wasabi says the wallet is not logged in, asks for the passphrase once and retries with it.
    @discardableResult
    func perform(_ title: String, password: String = "", _ action: @escaping @MainActor (String) async throws -> String?) async -> Bool {
        if demo { notice = "This is the demo wallet, so \(title.lowercased()) is not done. Your own wallet is under Connection."; return false }
        if busy { return false } // one action at a time: a second tap must never send a second payment
        busy = true
        defer { busy = false }
        let session = session
        do {
            let message = try await action(password)
            guard session == self.session else { return true } // the decoy relocked meanwhile: nothing of this shows there
            if let message { notice = message }
            await refresh()
            return true
        } catch where session != self.session {
        } catch let error as RPCError where error.needsPassphrase && password.isEmpty {
            passphrase = PassphraseRequest(title: title, action: action)
        } catch {
            notice = error.localizedDescription
        }
        return false
    }

    // Discreet mode (sabi's DISCREET): keep the shape, hide the digits.
    func btc(_ sats: Int) -> String {
        let text = Bitcoin.btc(sats) + " BTC"
        return discreet ? text.replacing(/\d/, with: "*") : text
    }

    // Whole dollars, except under a dollar where bitcoin.design asks for two meaningful digits rather than "$0".
    func usd(_ sats: Int) -> String? {
        guard let rate = status?.exchangeRate, rate > 0 else { return nil }
        if discreet { return "$***" }
        let value = Double(sats) / 1e8 * rate
        let style = FloatingPointFormatStyle<Double>.Currency(code: "USD")
        return value.formatted(value < 1 ? style.precision(.significantDigits(2)) : style.precision(.fractionLength(0)))
    }

    func mask(_ address: String) -> String {
        discreet ? address.prefix(4) + String(repeating: "*", count: 8) : address
    }

    // A whole address to read and compare, in groups of four (bitcoin.design). The spaces are also where it may wrap:
    // without them a narrow screen (iPhone Duo's outer display) hyphenated it, and a "-" is not part of an address.
    func spaced(_ address: String) -> String {
        discreet ? mask(address) : Self.groups(address)
    }

    nonisolated static func groups(_ address: String) -> String {
        let c = Array(address)
        return stride(from: 0, to: c.count, by: 4).map { String(c[$0..<min($0 + 4, c.count)]) }.joined(separator: " ")
    }
}

#if DEBUG
// Screenshot runs: `SIMCTL_CHILD_WASABI_SCREEN=sendReview simctl launch ...` opens that screen, with demo data where a step would
// otherwise need a write to the RPC (new address, build). Nothing here ever reaches Wasabi.
enum Screen: String {
    case home, coins, coin, transaction, proof, rounds, privacy, menu, settings, connection
    case receive, receiveLow, receiveHigh, receiveAddress, receivePaid
    case send, sendLow, sendHigh, sendAmount, sendAmountHigh, sendFee, sendReview, sendSuccess

    static let current = ProcessInfo.processInfo.environment["WASABI_SCREEN"].flatMap(Screen.init)
    static let demoAddress = Mirror.demoAddress
    static let demoTaprootAddress = "bc1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqzk5jj0" // BIP350 test vector
    static let demoTxid = "4a5e1e4baab89f3a32518a88c31bc87f618f76673e2cc77ab2127b7afdeda33b"

    var flow: ContentView.Flow? {
        switch self {
        case .receive, .receiveLow, .receiveHigh, .receiveAddress, .receivePaid: .receive
        case .send, .sendLow, .sendHigh, .sendAmount, .sendAmountHigh, .sendFee, .sendReview, .sendSuccess: .send(nil)
        case .home, .coins, .coin, .transaction, .proof, .rounds, .privacy, .menu, .settings, .connection: nil
        }
    }

    // Screens whose Send sheet opens pre-filled with the demo payment.
    var prefilledSend: Bool { [.sendAmount, .sendAmountHigh, .sendFee, .sendReview, .sendSuccess].contains(self) }

    // The slider stop a screenshot run forces; nil keeps the stored one.
    var stop: PrivacyStop? {
        switch self {
        case .receiveLow, .sendLow: .cheap
        case .receiveHigh, .sendHigh, .sendAmountHigh: .private
        default: nil
        }
    }
}

#endif

// The demo wallet: for App Review and first looks without a computer, and as a decoy (Settings) that the app opens with,
// so whoever holds the phone sees made-up coins. UI tests and screenshots use it too (`WASABI_DEMO=1`).
extension Mirror {
    nonisolated static let demoAddress = "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4" // BIP173 test vector
    nonisolated static let demoServer = Server(host: "100.64.0.1", user: "demo", password: "demo")

    // Made-up but believable data in Wasabi's own response shapes. Addresses are BIP173's public test vector, txids are
    // hashes of a counter; nothing here belongs to a real wallet.
    // Daily is a spending wallet halfway through its coinjoins; Savings holds a few large coins, all private already.
    func loadDemo(_ name: String = "Daily") {
        demo = true // first: the wallet and privacy choice below must not overwrite the real wallet's
        session += 1
        let savings = name == "Savings"
        func decode<T: Decodable>(_ json: String) -> T { try! JSONDecoder().decode(T.self, from: Data(json.utf8)) }
        func txid(_ i: Int) -> String { SHA256.hash(data: Data("wasabi-preview-demo-\(name)-\(i)".utf8)).map { String(format: "%02x", $0) }.joined() }
        if server != Self.demoServer { server = Self.demoServer }
        wallet = savings ? "Savings" : "Daily" // first: switching wallet clears the data below
        // Cleared here too: a real wallet that is itself called Daily skips the clearing above, and its queued payments
        // must not show in the decoy.
        payments = []; seenIncoming = nil; coinjoinHint = nil; passphrase = nil; notice = nil
        error = nil; walletError = nil; linkError = nil; torProgress = nil // e.g. an unreachable login's error from before the demo
        status = decode(#"{"torStatus":"Running","bestBlockchainHeight":"921337","filtersLeft":0,"network":"Main","exchangeRate":95000,"peers":[{"isConnected":true},{"isConnected":true},{"isConnected":true},{"isConnected":true},{"isConnected":true},{"isConnected":true},{"isConnected":true},{"isConnected":true}]}"#)
        wallets = ["Daily", "Savings"]
        fees = ["2": 3.1, "6": 1.6, "144": 1.0]
        // Modest on purpose: a decoy is shown to whoever holds the phone, and a big balance would make the holder a
        // target. Daily is about US$ 460 and Savings about US$ 1,100 at the demo's rate.
        let coinSpecs: [(Int, Double, String?)] = savings ? [
            (524_288, 52, nil), (262_144, 47, nil), (262_144, 38, nil), (131_072, 33, nil),
        ] : [
            (131_072, 34, nil), (65_536, 21, nil), (65_536, 27, nil), (32_768, 12, nil), (32_768, 15, nil),
            (50_000, 6, "Bitcoin meetup refund"), (91_856, 1, "Sold a concert ticket"), (18_118, 1, "Coffee change"),
        ]
        let balance = coinSpecs.reduce(0) { $0 + $1.0 }
        info = decode(#"{"loaded":true,"balance":\#(balance),"coinjoinStatus":"\#(savings ? "Idle" : "In progress")","anonScoreTarget":10,"isWatchOnly":false,"isHardwareWallet":false}"#)
        coins = coinSpecs.enumerated().map { i, spec in
            Coin(txid: txid(i), index: i % 3, amount: spec.0, anonymityScore: spec.1, confirmed: i != 7, confirmations: i == 7 ? 0 : 6 + 17 * i,
                 label: spec.2, address: Self.demoAddress, excludedFromCoinjoin: false, spentBy: nil)
        }
        let historySpecs: [(Int, String, Bool)] = savings ? [
            (-200_000, "To Daily", false), (-1_312, "", true), (-1_208, "", true), (-1_544, "", true),
            (600_000, "Year-end bonus", false), (-1_190, "", true), (781_000, "Sold the old bike", false),
        ] : [
            (-21_500, "Groceries", false), (-1_237, "", true), (-988, "", true), (-1_412, "", true), (91_856, "Sold a concert ticket", false),
            (-64_000, "Dinner with friends", false), (50_000, "Bitcoin meetup refund", false),
            (-15_000, "Coffee at the corner bar", false), (200_000, "From savings", false), (-1_105, "", true),
        ]
        history = decode("[" + historySpecs.enumerated().map { i, spec in
            #"{"datetime":\#(1_792_000_000 - i * (savings ? 604_800 : 61_200)),"height":"\#(i == 0 && !savings ? "Mempool" : String(921_337 - 9 * i))","amount":\#(spec.0),"label":"\#(spec.1)","tx":"\#(txid(100 + i))","islikelycoinjoin":\#(spec.2)}"#
        }.joined(separator: ",") + "]")
        // What each payment spent: one earlier coin per send, a standard denomination with room for change and fee.
        let spent = historySpecs.enumerated().filter { $1.0 < 0 && !$1.2 }.map { i, spec in
            Coin(txid: txid(200 + i), index: 0, amount: 1 << (64 - (-spec.0 + 1_000).leadingZeroBitCount), anonymityScore: 1, confirmed: true,
                 confirmations: 100 + 9 * i, label: nil, address: Self.demoAddress, excludedFromCoinjoin: false, spentBy: txid(100 + i))
        }
        allCoins = coins + spent
        updated = .now
        walletLoaded = true
    }

    // listkeys, read-only, for Receive's label suggestions and its addresses awaiting payment.
    func loadKeys() async -> [WalletKey] {
        if demo { return Self.demoKeys }
        guard let wallet else { return [] }
        let session = session
        let keys: [WalletKey] = (try? await rpc.call("listkeys", wallet: wallet)) ?? []
        return session == self.session && self.wallet == wallet ? keys : []
    }

    // Made-up labels like the demo history's, and two addresses awaiting payment (BIP350 and BIP173 test vectors, which
    // no demo coin uses, so they never show as paid).
    static let demoKeys: [WalletKey] = [
        ("84'/0'/0'/0/3", 2, "Bitcoin meetup refund", demoAddress),
        ("84'/0'/0'/0/4", 2, "Sold a concert ticket", demoAddress),
        ("84'/0'/0'/0/5", 2, "Alice", demoAddress),
        ("84'/0'/0'/0/6", 0, "Bob, bike repair", "bc1qrp33g0q5c5txsp9arysrx4k6zdkfs4nce4xj0gdcccefvpysxf3qccfmv3"),
        ("86'/0'/0'/0/7", 0, "Alice, concert tickets", "bc1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqzk5jj0"),
    ].map { WalletKey(fullKeyPath: $0.0, isInternal: false, keyState: $0.1, label: $0.2, address: $0.3) }

    // Back to the computer's wallet; the refresh loop picks up the restored server at once.
    func leaveDemo() {
        demo = false
        session += 1
        wallets = []; fees = [:]; error = nil; notice = nil; passphrase = nil
        wallet = UserDefaults.standard.string(forKey: "wallet")
        server = Keychain.load() ?? Server()
        info = nil; coins = []; history = []; payments = []; allCoins = []; walletLoaded = false
        loadPrivacyStop()
    }

    // Deletes the saved login, everything kept under a wallet's name and the decoy, which has nothing left to hide.
    func forgetServer() {
        Keychain.clear()
        let settings = UserDefaults.standard
        for key in settings.dictionaryRepresentation().keys where ["wallet", "decoy"].contains(key) || key.hasPrefix("privacy.") || key.hasPrefix("paymentStop.") {
            settings.removeObject(forKey: key)
        }
        leaveDemo() // clears what is on screen and loads what is saved: nothing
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
    private struct LoopKey: Equatable { let server: Server; let active: Bool; let network: Int }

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
        .task(id: LoopKey(server: mirror.server, active: scenePhase == .active, network: networkChanges)) {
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

// The home is the wallet: one card that carries its name in the caption, the balance, the coins folded behind it and
// the privacy state, then a Transactions card right under it. Both are List sections so coin rows keep their swipe
// action; the wallet card's rows share one surface so they read as a single card (bitcoin.design: balance first).
// The two-column home on wide screens (design/DESIGN.md, Layout): the balance card has a fixed width on the right, the
// transactions card takes the rest, and Receive and Send sit exactly under them.
enum WideHome {
    static let minWidth: CGFloat = 640
    static let margin: CGFloat = 16 // screen edge to card
    static let gap: CGFloat = 12 // between the two cards, and between Receive and Send
    static let sideCard: CGFloat = 378 // the balance and privacy card

    // The balance card's width at this screen width, or nil for the phone layout. Where 378 would squeeze the
    // transactions (iPhone Duo unfolded and held upright, 669 wide), the two columns share the width equally.
    static func side(for width: CGFloat) -> CGFloat? {
        width < minWidth ? nil : min(sideCard, (width - 2 * margin - gap) / 2)
    }
}

private extension View {
    // The navigation bar and the Receive and Send bar give their scroll edge effect to one scroll view only, so in two
    // columns the right one scrolled under them unfrosted. The wide home draws one frost across both columns instead.
    func edgeFrost() -> some View {
        scrollEdgeEffectHidden(true, for: .vertical)
            .overlay(alignment: .top) { EdgeFrost(top: true) }
            .overlay(alignment: .bottom) { EdgeFrost(top: false) }
    }
}

// Solid over the bar's safe area, then fading out over 40 below it: a blur on Wasabi, black on Black so OLED pixels stay
// off. Under Receive and Send it stays lighter, so the list still shows faintly through the glass buttons.
private struct EdgeFrost: View {
    let top: Bool
    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            if !top { fade }
            Color.clear.frame(height: 0).background { fill.opacity(top ? 1 : 0.6).ignoresSafeArea() }
            if top { fade }
        }
        .ignoresSafeArea(edges: .horizontal)
        .allowsHitTesting(false)
    }

    private var fade: some View {
        fill.opacity(top ? 1 : 0.6)
            .mask(LinearGradient(colors: [.black, .clear], startPoint: top ? .top : .bottom, endPoint: top ? .bottom : .top))
            .frame(height: 40)
    }

    @ViewBuilder private var fill: some View {
        if theme == .black { Color.black } else { Rectangle().fill(.ultraThinMaterial) }
    }
}

struct HomeView: View {
    let mirror: Mirror
    let open: (ContentView.Route) -> Void
    @State private var showCoins = false
    @State private var side: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(mirror: Mirror, open: @escaping (ContentView.Route) -> Void) {
        self.mirror = mirror
        self.open = open
        #if DEBUG
        if Screen.current == .coins || Screen.current == .coin { _showCoins = State(initialValue: true) }
        #endif
    }

    var body: some View {
        // A wide screen (iPhone Duo unfolded, a phone on its side) puts the transactions on the left and keeps balance
        // and privacy on the right, each scrolling on its own; a phone in portrait stacks them as before.
        // The Lists get no side margins of their own and sit inside the safe area with WideHome's margin, the same edges
        // the Receive and Send bar uses, so the buttons line up with the two cards (a List's own margin would grow into
        // the landscape notch and the Duo's side rail, the bar's would not).
        Group {
            if let side {
                // 1 pt of List margin, not 0: at 0 the inset-grouped cards lose their rounded corners.
                HStack(alignment: .top, spacing: WideHome.gap - 2) {
                    list { if mirror.ready { transactions } }
                        .contentMargins(.horizontal, 1, for: .scrollContent)
                    list { summary }
                        .contentMargins(.horizontal, 1, for: .scrollContent)
                        .frame(width: side + 2)
                }
                .padding(.horizontal, WideHome.margin - 1)
                .edgeFrost()
            } else {
                list {
                    summary
                    if mirror.ready { transactions }
                }
            }
        }
        .onGeometryChange(for: CGFloat?.self) { WideHome.side(for: $0.size.width) } action: { side = $0 }
        .background { Backdrop() }
    }

    private func list(@ViewBuilder _ content: () -> some View) -> some View {
        List { content() }
            .listSectionSpacing(10)
            .contentMargins(.top, 6, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .refreshable { await mirror.refresh() }
    }

    private var summary: some View {
        Section {
            balance
            if mirror.ready {
                if showCoins { coins }
                privacy
            }
        }
        .wasabiRows(card: true)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.bold)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
    }

    // "Balance <wallet>" ties the number to the name above it. Tapping it folds the coins out underneath.
    private var balance: some View {
        let content = VStack(spacing: 10) {
            caption("Balance \(mirror.wallet ?? "")")
            VStack(spacing: 4) {
                Amount(sats: mirror.balance, mirror: mirror, font: .largeTitle.weight(.light)).lineLimit(1).minimumScaleFactor(0.6)
                if let usd = mirror.usd(mirror.balance) { Text(usd).foregroundStyle(.secondary).frosted(mirror.discreet) }
            }
            .walletGate(mirror)
            if mirror.ready {
                HStack(spacing: 4) {
                    Text("\(mirror.coins.count) coins")
                    Image(systemName: "chevron.down").rotationEffect(.degrees(showCoins ? 180 : 0))
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        return Group {
            if mirror.ready {
                Button { withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { showCoins.toggle() } } label: { content }
                    .buttonStyle(.plain)
                    .accessibilityValue(showCoins ? "Expanded" : "Collapsed")
                    .accessibilityHint(showCoins ? "Hides the coins" : "Shows the coins in this wallet")
            } else {
                content
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 } // the sketch's divider runs the whole card
    }

    // The accordion: the same coin rows as the desktop list, swipe left to exclude one from coinjoins, tap for the Coin screen.
    @ViewBuilder private var coins: some View {
        ForEach(mirror.coins.sorted { $0.amount > $1.amount }) { coin in
            let tier = mirror.privacyTier(coin.anonymityScore)
            let score = coin.anonymityScore.formatted(.number.precision(.fractionLength(0)))
            NavigationLink(value: coin) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Amount(sats: coin.amount, mirror: mirror)
                        Text(coin.label?.isEmpty == false ? coin.label! : mirror.mask(coin.address))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            .frosted(mirror.discreet && coin.label?.isEmpty != false)
                    }
                    Spacer(minLength: 8)
                    // Same indicators as the desktop coin list: excluded in coin-orange, pending clock, shield tier by anon score.
                    if coin.excluded { Icon(.forbidden, size: 14).foregroundStyle(Wasabi.orangeCoin).accessibilityLabel("Excluded from coinjoin") }
                    if !coin.confirmed { Icon(.clock, size: 15).foregroundStyle(.secondary).accessibilityLabel("Pending") }
                    Label { Text(score) } icon: { Icon(tier.icon, size: 16) }
                        .labelStyle(.titleAndIcon).monospacedDigit().fixedSize()
                        .foregroundStyle(tier.color)
                        .accessibilityLabel("Anonymity score \(score), \(tier.name)")
                }
            }
            // Swipe instead of a toggle per row: 77 switches crowded the list and covered the address.
            .swipeActions { ExcludeButton(mirror: mirror, coin: coin, short: true) }
        }
        Text("A green shield has reached the privacy target (\(mirror.target)). Tap a coin for details; swipe left to exclude it from coinjoins.")
            .font(.footnote).foregroundStyle(.secondary)
    }

    // The music box in plain words: shield, percentage, what Wasabi is doing, the bar, and only the private amount; the
    // semi- and non-private split stays on the Privacy screen. The whole row opens that screen.
    private var privacy: some View {
        let p = mirror.privacy
        let percentage = min(max(mirror.privacyPercentage, 0), 100)
        let state = mirror.coinjoinState
        return Button { open(.privacy) } label: {
            VStack(spacing: 10) {
                caption("PRIVACY")
                VStack(spacing: 4) {
                    HStack(spacing: 10) {
                        // Greens up with the percentage, like the bar below it fills.
                        Icon(.shieldTick, size: 34).foregroundStyle(Color.secondary.mix(with: Wasabi.privacyStrong, by: Double(percentage) / 100))
                            .animation(.easeInOut(duration: 0.6), value: percentage)
                        Text(mirror.discreet ? "**%" : "\(percentage)%").font(.title.weight(.bold)).monospacedDigit().frosted(mirror.discreet)
                    }
                    HStack(spacing: 5) {
                        Icon(state.active ? .play : .pause, size: 11)
                        Text(state.text)
                    }
                    .font(.subheadline).foregroundStyle(state.active ? Wasabi.accent : .secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(mirror.discreet ? "Privacy hidden, \(state.text)" : "\(percentage) percent private, \(state.text)")
                PrivacyBar(private: p.private, semi: p.semi, total: mirror.balance, discreet: mirror.discreet)
                HStack(spacing: 6) {
                    Circle().fill(Wasabi.privacyStrong).frame(width: 8, height: 8)
                    Text("Private").foregroundStyle(.secondary)
                    Amount(sats: p.private, mirror: mirror, font: .subheadline)
                }
                .font(.subheadline)
                if let hint = mirror.coinjoinHint {
                    Label { Text(hint) } icon: { Image(systemName: "lock") }.font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .overlay(alignment: .topTrailing) {
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).padding(.top, 10)
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the Privacy screen")
    }

    private var transactions: some View {
        Section {
            caption("TRANSACTIONS").listRowSeparator(.hidden).padding(.top, 4)
            if mirror.history.isEmpty {
                Text("No transactions yet").foregroundStyle(.secondary)
            }
            ForEach(HistoryItem.chains(mirror.history), id: \.[0].id) { HistoryRow(mirror: mirror, items: $0) }
        }
        .wasabiRows(card: true)
    }
}

extension HistoryItem {
    var title: String { islikelycoinjoin ? "Privacy round" : (label?.isEmpty == false ? label! : amount > 0 ? "Received" : "Sent") }
    var pending: Bool { height == "Mempool" }

    // Newest first, with each run of consecutive privacy rounds as one entry; any other transaction ends a run.
    static func chains(_ items: [HistoryItem]) -> [[HistoryItem]] {
        var chains: [[HistoryItem]] = []
        for item in items.sorted(by: { $0.datetime > $1.datetime }) {
            if item.islikelycoinjoin, chains.last?.last?.islikelycoinjoin == true {
                chains[chains.count - 1].append(item)
            } else {
                chains.append([item])
            }
        }
        return chains
    }
}

// Stacked shields for a chain of privacy rounds: each one hides what is behind it, so the outlines don't tangle.
struct ShieldStack: View {
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 16

    init(size: CGFloat = 16) { _size = ScaledMetric(wrappedValue: size, relativeTo: .body) }

    // The shield's outer contour, without the second one that cuts out its inside.
    private struct Silhouette: Shape {
        static let outer = SVGPath(WasabiIcon.shield.rawValue.prefix { $0 != "Z" } + "Z")
        func path(in rect: CGRect) -> Path { Self.outer.path(in: rect) }
    }

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach([2, 1, 0], id: \.self) { layer in
                ZStack {
                    Silhouette().fill(.black).blendMode(.destinationOut) // opaque, or a translucent style only half erases
                    Icon(.shield, size: size * 0.875).opacity(1 - Double(layer) * 0.3)
                }
                .frame(width: size * 0.875, height: size * 0.875)
                .offset(x: size * 0.1875 * Double(layer))
            }
        }
        .compositingGroup()
        .frame(width: size * 1.25, height: size, alignment: .leading)
        .accessibilityHidden(true)
    }
}

// Transaction row as bitcoin.design describes it: direction icon, label, date, signed amount; tap for details.
// More than one item is a chain of privacy rounds, which opens its own list.
struct HistoryRow: View {
    let mirror: Mirror
    let items: [HistoryItem]

    var body: some View {
        if items.count > 1 {
            NavigationLink(value: items) { content }
        } else {
            NavigationLink(value: items[0]) { content }
        }
    }

    private var content: some View {
        let item = items[0]
        let title = Text(items.count > 1 ? "Privacy rounds" : item.title).lineLimit(1)
        let date = Text(items.count > 1 ? "\(items.count) rounds, \(item.datetime.formatted(.dateTime.day().month()))" : item.datetime.formatted(date: .abbreviated, time: .shortened))
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        // One line always: a pending clock next to a long amount used to wrap "BTC" onto a second line.
        let amount = HStack(spacing: 8) {
            Amount(sats: items.reduce(0) { $0 + $1.amount }, mirror: mirror, signed: true).lineLimit(1).minimumScaleFactor(0.7)
            if items.contains(where: \.pending) { Icon(.clock, size: 15).foregroundStyle(.secondary).accessibilityLabel("Pending") }
        }
        return HStack(spacing: 12) {
            Group {
                if items.count > 1 {
                    ShieldStack()
                } else {
                    Icon(item.islikelycoinjoin ? .shield : item.amount > 0 ? .receive : .send, size: 16).frame(width: 20) // as wide as the stack
                }
            }
            .foregroundStyle(.secondary)
            // Side by side where it fits; on a narrow screen (iPhone Duo's outer display) the amount moves under the
            // title instead of cutting "Groceries" down to "Groce...", and in a narrow column (the Duo unfolded and
            // upright) under the date.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading) { title; date }
                    Spacer(minLength: 8)
                    amount
                }
                VStack(alignment: .leading, spacing: 2) {
                    title
                    HStack(spacing: 8) { date; Spacer(minLength: 8); amount.layoutPriority(1) }
                }
                VStack(alignment: .leading, spacing: 2) { title; date; amount } // narrower still: each on its own line
            }
        }
    }
}

// The rounds of one chain, each opening its own transaction.
struct PrivacyRoundsView: View {
    let mirror: Mirror
    let rounds: [HistoryItem]

    var body: some View {
        let total = rounds.reduce(0) { $0 + $1.amount }
        List {
            Section {
                VStack(spacing: 6) {
                    ShieldStack(size: 30).foregroundStyle(.secondary)
                    Amount(sats: total, mirror: mirror, signed: true, font: .title.weight(.light))
                    if let usd = mirror.usd(abs(total)) { Text(usd).foregroundStyle(.secondary).frosted(mirror.discreet) }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .tileSurface()
            }
            .glassRow()
            Section("\(rounds.count) rounds") {
                ForEach(rounds) { HistoryRow(mirror: mirror, items: [$0]) }
            }
            .wasabiRows()
        }
        .readableWidth()
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .navigationTitle("Privacy rounds")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// Receive | Send, pinned under the home: the two things a wallet is for. Coinjoin is a setting of those flows (the privacy
// slider) and a status on the Privacy tile, not a third verb.
struct ActionBar: View {
    let mirror: Mirror
    let open: (ContentView.Flow) -> Void
    @Environment(\.appTheme) private var theme
    @State private var side: CGFloat?

    var body: some View {
        GlassEffectContainer(spacing: WideHome.gap) {
            HStack(spacing: WideHome.gap) {
                action("Receive", .receive) { open(.receive) }
                action("Send", .send) { open(.send(nil)) }
                    .frame(width: side) // under the balance card, as Receive is under the transactions
            }
        }
        .padding(.horizontal, WideHome.margin)
        .onGeometryChange(for: CGFloat?.self) { WideHome.side(for: $0.size.width) } action: { side = $0 }
        .padding(.top, 4)
        .padding(.bottom, 2)
        .background {
            // Rows recede into the window colour under the bar instead of peeking between its buttons.
            LinearGradient(colors: [Wasabi.window(theme).opacity(0), Wasabi.window(theme).opacity(0.94)], startPoint: .top, endPoint: .bottom)
                .padding(.top, -36)
                .ignoresSafeArea()
        }
        .disabled(!mirror.ready)
    }

    private func action(_ title: String, _ icon: WasabiIcon, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { label(title, icon) }.buttonStyle(.glass)
    }

    private func label(_ title: String, _ icon: WasabiIcon) -> some View {
        VStack(spacing: 3) {
            Icon(icon, size: 22)
            Text(title).font(.caption.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }
}

// The desktop privacy bar: neutral track, semi-private + private in the medium green, private on top in the strong green.
// Discreet mode fades the proportions out and leaves the neutral track, as Wasabi does.
struct PrivacyBar: View {
    let `private`: Int, semi: Int, total: Int, discreet: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Wasabi.privacyNone)
                if total > 0 {
                    Capsule().fill(Wasabi.privacyMedium).frame(width: geo.size.width * Double(semi + `private`) / Double(total))
                    Capsule().fill(Wasabi.privacyStrong).frame(width: geo.size.width * Double(`private`) / Double(total))
                }
            }
            .opacity(discreet ? 0 : 1)
            .background(Capsule().fill(.primary.opacity(0.2)))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: discreet)
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}

// Transaction details, pushed from the Transactions card: the amount, then the facts, the txid last (bitcoin.design keeps
// technical details reachable but out of the way).
struct TransactionView: View {
    let mirror: Mirror
    let item: HistoryItem

    var body: some View {
        List {
            Section {
                VStack(spacing: 6) {
                    Icon(item.islikelycoinjoin ? .shield : item.amount > 0 ? .receive : .send, size: 30).foregroundStyle(.secondary)
                    Amount(sats: item.amount, mirror: mirror, signed: true, font: .title.weight(.light))
                    if let usd = mirror.usd(abs(item.amount)) { Text(usd).foregroundStyle(.secondary).frosted(mirror.discreet) }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .tileSurface()
            }
            .glassRow()
            Section {
                LabeledContent("Type", value: item.islikelycoinjoin ? "Coinjoin round" : item.amount > 0 ? "Received" : "Sent")
                if let label = item.label, !label.isEmpty { LabeledContent("Label", value: label) }
                LabeledContent("Date", value: item.datetime.formatted(date: .long, time: .shortened))
                LabeledContent("Status") {
                    if item.pending {
                        Label { Text("Pending in the mempool") } icon: { Icon(.clock, size: 14) }
                    } else {
                        Text("Confirmed in block \(item.height)")
                    }
                }
            }
            .wasabiRows()
            Section("Transaction ID") {
                Text(mirror.mask(item.tx)).font(.footnote.monospaced()).textSelection(.enabled).frosted(mirror.discreet)
                CopyButton("Copy transaction ID", text: item.tx)
            }
            .wasabiRows()
            let from = mirror.spentFrom(item.tx)
            if !from.isEmpty {
                Section {
                    ForEach(from, id: \.address) { group in
                        NavigationLink(value: AddressProof(item: item, address: group.address)) {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(mirror.mask(group.address)).font(.footnote.monospaced()).lineLimit(1).truncationMode(.middle).frosted(mirror.discreet)
                                    Amount(sats: group.coins.reduce(0) { $0 + $1.amount }, mirror: mirror, font: .subheadline)
                                }
                                Spacer()
                                Label { Text("Proof") } icon: { Icon(.shieldTick, size: 16) }.foregroundStyle(Wasabi.accent)
                            }
                        }
                    }
                } header: {
                    Text("Spent from")
                } footer: {
                    Text("Tap an address for a picture that proves it is yours, for example for an exchange.")
                }
                .wasabiRows()
            }
        }
        .readableWidth()
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: item.tx) { if item.amount < 0 || item.islikelycoinjoin { await mirror.loadAllCoins(spentBy: item.tx) } }
    }
}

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

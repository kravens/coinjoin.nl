import Network
import SwiftUI

// The phone's mirror of desktop Wasabi: what getstatus, the wallet calls and the user's choices say right now.
@MainActor @Observable
final class Mirror {
    // Another computer, the demo or the way back from it: an answer still on its way from the old one must not land here
    // (`session`), and nothing it said stays. The one place that clears all of it, with clearWallet for what is the wallet's.
    var server = Keychain.load() ?? Server() {
        didSet {
            session += 1
            status = nil; updated = nil; error = nil; linkError = nil; torProgress = nil; failingSince = nil
            wallets = []; fees = [:]; notice = nil; passphrase = nil
            clearWallet()
        }
    }
    var wallets: [String] = []
    var wallet: String? = UserDefaults.standard.string(forKey: "wallet") {
        didSet {
            guard wallet != oldValue else { return }
            if !demo { UserDefaults.standard.set(wallet, forKey: "wallet") }
            loadPrivacyStop()
            clearWallet()
        }
    }

    // Never the old wallet's numbers under the new wallet's name.
    private func clearWallet() {
        info = nil; coins = []; history = []; payments = []; allCoins = []
        walletError = nil; walletLoaded = false; seenIncoming = nil; coinjoinHint = nil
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
    // By wallet name, not for whichever wallet is on screen: the decoy may have taken its place while Wasabi answered.
    func stopsAfterPayments(_ wallet: String) -> Bool { UserDefaults.standard.bool(forKey: "paymentStop." + wallet) }
    func setStopAfterPayments(_ stop: Bool, _ wallet: String) { UserDefaults.standard.set(stop, forKey: "paymentStop." + wallet) }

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
    // The session whose action is under way. Only that session is busy: a slow answer for the real wallet shows no spinner
    // over the decoy, and holds up nothing on another computer.
    private var busySession: Int?
    var busy: Bool { busySession == session }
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
        // The demo's Daily never shows what was chosen for a real wallet called Daily.
        privacyStop = (demo ? nil : wallet).flatMap { UserDefaults.standard.string(forKey: "privacy." + $0) }.flatMap(PrivacyStop.init) ?? .balanced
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
        if demo { if !walletLoaded { showDemoWallet() }; return }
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
            if let payments, stopsAfterPayments(wallet), !payments.contains(where: \.waiting) { await stopPaymentCoinjoin(wallet) }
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

    // The phone's network path, each time it changes; the first value is the current path.
    static func networkChanges() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { _ in continuation.yield() }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: .global(qos: .utility))
        }
    }

    // With data on screen a dropped link only greys the top-left light. Before the first answer, a slow first Tor circuit
    // (Arti reports it as a timeout) still counts as connecting for 3 minutes.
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
        guard privacyStop == .cheap, info?.coinjoining == true else { setStopAfterPayments(false, wallet); return }
        do {
            try await rpc.call("stopcoinjoin", wallet: wallet)
            setStopAfterPayments(false, wallet)
        } catch {} // kept, so the next refresh tries again
    }

    // Whether this Wasabi has setanonscoretarget, which older ones do not. Asked without the number it needs, so nothing
    // changes: Wasabi then answers how many parameters it expected, or that there is no such method.
    func canSetTarget() async -> Bool {
        guard !demo, let wallet else { return false }
        do { try await rpc.call("setanonscoretarget", wallet: wallet) } catch { return error.localizedDescription.contains("parameters were expected") }
        return false
    }

    // Runs a mutating action. It outlives the screen that asked for it, and the passphrase prompt can come after another
    // wallet was picked: an action names the wallet it was asked for, never `wallet` at the time it runs. If Wasabi says the wallet is not logged in, asks for the passphrase once and retries with it.
    @discardableResult
    func perform(_ title: String, password: String = "", _ action: @escaping @MainActor (String) async throws -> String?) async -> Bool {
        if demo { notice = "This is the demo wallet, so \(title.lowercased()) is not done. Your own wallet is under Connection."; return false }
        if busy { return false } // one action at a time: a second tap must never send a second payment
        let session = session
        busySession = session
        defer { if busySession == session { busySession = nil } } // else a later session's action is under way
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

    // listkeys, read-only, for Receive's label suggestions and its addresses awaiting payment.
    func loadKeys() async -> [WalletKey] {
        if demo { return DemoWallet.keys }
        guard let wallet else { return [] }
        let session = session
        let keys: [WalletKey] = (try? await rpc.call("listkeys", wallet: wallet)) ?? []
        return session == self.session && self.wallet == wallet ? keys : []
    }

    // listcoins: every coin the wallet ever had, with what spent it. Read-only; the coin screen and a transaction's
    // "Spent from" need it. Fetched again when a transaction it should know the inputs of is newer than the cache.
    func loadAllCoins(spentBy tx: String? = nil, coin: String? = nil) async {
        let stale = allCoins.isEmpty || tx.map { tx in !allCoins.contains { $0.spentBy == tx } } == true
            || coin.map { id in !allCoins.contains { $0.id == id } } == true
        guard let wallet, stale, !demo else { return }
        let session = session
        // A failed fetch keeps the list there is: it is older, not wrong.
        guard let all: [Coin] = try? await rpc.call("listcoins", wallet: wallet) else { return }
        if self.wallet == wallet, session == self.session { allCoins = all }
    }

    // The demo wallet: for App Review and first looks without a computer, and as a decoy (Settings) that the app opens with.
    func loadDemo() {
        demo = true // first: the wallet and privacy choice below must not overwrite the real wallet's
        server = DemoWallet.server // clears everything, also for a real wallet that is itself called Daily
        wallet = DemoWallet.names[0]
        loadPrivacyStop()
        showDemoWallet()
    }

    // What a refresh does for a real wallet; also after switching wallet in the demo, which is not a new session.
    private func showDemoWallet() {
        let data = DemoWallet(wallet ?? DemoWallet.names[0])
        status = DemoWallet.status
        wallets = DemoWallet.names
        fees = DemoWallet.fees
        info = data.info
        coins = data.coins
        history = data.history
        allCoins = data.coins + data.spent
        updated = .now
        walletLoaded = true
    }

    // Back to the computer's wallet; the refresh loop picks up the restored server at once.
    func leaveDemo() {
        demo = false
        wallet = UserDefaults.standard.string(forKey: "wallet")
        loadPrivacyStop() // also when the real wallet has a demo wallet's name
        server = Keychain.load() ?? Server()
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

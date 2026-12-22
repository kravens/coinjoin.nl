import SwiftUI

// The privacy slider: desktop Wasabi's three strategies (WalletCoinJoinSettingsView: Reduce Costs, Default Strategy,
// Enhance Privacy) as one 3-stop control shared by Receive and Send. bitcoin.design keeps coin control and coinjoin out
// of the default path and warns where the risk is, at the moment of requesting or sending, so the choice lives there.
enum PrivacyStop: String, CaseIterable {
    case cheap, balanced, `private`

    var name: String {
        switch self {
        case .cheap: "Lower fees"
        case .balanced: "Balanced"
        case .private: "More private"
        }
    }
}

// Exclude a coin from coinjoins, or let it back in (excludefromcoinjoin). Short titles fit a swipe action.
struct ExcludeButton: View {
    let mirror: Mirror
    let coin: Coin
    var short = false

    var body: some View {
        Button(coin.excluded ? (short ? "Include" : "Include in coinjoin") : (short ? "Exclude" : "Exclude from coinjoin"), systemImage: coin.excluded ? "arrow.triangle.2.circlepath" : "nosign") {
            let exclude = !coin.excluded
            Task { await mirror.perform("Exclude coin") { _ in try await mirror.rpc.call("excludefromcoinjoin", params: [coin.txid, coin.index, exclude] as [any Sendable], wallet: mirror.wallet); return nil } }
        }
        .tint(coin.excluded ? Wasabi.accent : Wasabi.orangeCoin)
    }
}

// The Privacy screen, pushed from the home tile: the music box with its controls, the facts
// (target, who signs, the desktop's own auto-start), sweep, and private payments waiting in a round. Technical terms are
// fine here; this is where power users come.
struct PrivacyView: View {
    let mirror: Mirror
    @State private var sweepTo = ""
    @State private var canSetTarget = false
    @State private var editingTarget = false
    private var targetEditable: Bool { canSetTarget && mirror.info != nil } // without the wallet's info the target shown is a guess
    @State private var typedTarget = ""

    var body: some View {
        List {
            Section { musicBox.glassRow() }.walletGate(mirror)
            if mirror.walletError == nil {
                Section {
                    Picker("Privacy", selection: Binding { mirror.privacyStop } set: { mirror.privacyStop = $0 }) {
                        ForEach(PrivacyStop.allCases, id: \.self) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(privacyFooter)
                }
                .wasabiRows()
                Section {
                    if targetEditable {
                        Button { typedTarget = "\(mirror.target)"; editingTarget = true } label: {
                            LabeledContent { Text("\(mirror.target)").foregroundStyle(Wasabi.accent) } label: { Text("Privacy target (anonymity score)").foregroundStyle(.primary) }
                        }
                        .accessibilityHint("Changes the target")
                    } else {
                        LabeledContent("Privacy target (anonymity score)", value: "\(mirror.target)")
                    }
                    LabeledContent("Automatic start on the computer", value: mirror.info?.isAutoCoinjoin == true ? "On" : "Off")
                    if let info = mirror.info, info.isHardwareWallet {
                        LabeledContent("Signing", value: info.deviceSigns ? "Hardware device" : "Watch-only")
                    }
                    if mirror.info?.coinjoining != true {
                        Button { start(stopWhenAllPrivate: false) } label: { Label { Text("Keep making new coins private") } icon: { Icon(.coinjoin) } }
                    }
                } footer: {
                    Text("Start runs coinjoins until every coin reaches the target, then stops. Keep making new coins private stays on and picks up whatever arrives later, like Wasabi's automatic coinjoin. \(targetEditable ? "Tap the target to change it." : "The target itself is set in Wasabi on your computer.")")
                }
                .wasabiRows()
                if mirror.wallets.count > 1 {
                    Section {
                        Picker("Sweep into", selection: $sweepTo) {
                            Text("Choose wallet").tag("")
                            ForEach(mirror.wallets.filter { $0 != mirror.wallet }, id: \.self) { Text($0).tag($0) }
                        }
                        Button("Sweep via coinjoin") {
                            let target = sweepTo
                            Task { await mirror.perform("Sweep") { pw in try await mirror.rpc.call("startcoinjoinsweep", params: [pw, target], wallet: mirror.wallet); return nil } }
                        }
                        .disabled(sweepTo.isEmpty)
                    } footer: {
                        Text("Coinjoins every coin and sends the outputs to another wallet on your computer.")
                    }
                    .wasabiRows()
                }
                if !mirror.payments.isEmpty {
                    Section {
                        ForEach(mirror.payments) { payment in
                            VStack(alignment: .leading) {
                                HStack {
                                    Amount(sats: payment.amount, mirror: mirror)
                                    Spacer()
                                    Text(payment.status).foregroundStyle(.secondary)
                                }
                                Text(mirror.mask(payment.address ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    .frosted(mirror.discreet)
                            }
                            .swipeActions {
                                Button("Cancel", role: .destructive) {
                                    Task { await mirror.perform("Cancel payment") { _ in try await mirror.rpc.call("cancelpaymentincoinjoin", params: [payment.id], wallet: mirror.wallet); return nil } }
                                }
                            }
                        }
                    } header: {
                        Label { Text("Private payments waiting for a round") } icon: { Icon(.embeddedPayment, size: 14) }
                    } footer: {
                        Text("Swipe left to cancel a payment that has not been paid yet.")
                    }
                    .wasabiRows()
                }
            }
        }
        .readableWidth()
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: [mirror.session, mirror.walletLoaded ? 1 : 0]) {
            canSetTarget = false
            let able = await mirror.canSetTarget()
            if !Task.isCancelled { canSetTarget = able } // a late answer from the old computer says nothing about this one
        }
        .alert("Privacy target", isPresented: $editingTarget) {
            TextField("2 to 300", text: $typedTarget).keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("Save") { saveTarget() }.disabled(!(2...300).contains(Int(typedTarget) ?? 0))
        } message: {
            Text("From 2 to 300. A higher target takes more coinjoins and mining fees. A coinjoin that is running keeps the old target until it is started again.")
        }
    }

    private func saveTarget() {
        guard let target = Int(typedTarget) else { return }
        let wallet = mirror.wallet
        Task { await mirror.perform("Change target") { _ in try await mirror.rpc.call("setanonscoretarget", params: [target], wallet: wallet); return nil } }
    }

    // Desktop Wasabi's "music box": logo, status line and progress strip on glass, with the play or stop control beside it.
    private var musicBox: some View {
        let coinjoining = mirror.info?.coinjoining == true
        return HStack(spacing: 12) {
            HStack(spacing: 14) {
                WasabiLogo().frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 8) {
                    Text(mirror.coinjoinState.text).font(.subheadline).lineLimit(2)
                    Text("Wasabi: \(mirror.info?.coinjoinStatus ?? "Unknown")").font(.caption.monospaced()).foregroundStyle(.secondary)
                    Capsule().fill(.secondary.opacity(0.4)).frame(height: 4)
                        .overlay(alignment: .leading) { if coinjoining { Capsule().fill(Wasabi.accent.opacity(0.6)) } }
                        .accessibilityHidden(true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            .tileSurface()
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Coinjoin status: \(mirror.coinjoinState.text)")

            if coinjoining {
                Button(role: .destructive) {
                    Task { await mirror.perform("Stop coinjoin") { _ in mirror.stopAfterPayments = false; try await mirror.rpc.call("stopcoinjoin", wallet: mirror.wallet); return nil } }
                } label: {
                    Label { Text("Stop coinjoin") } icon: { Icon(.stop, size: 22) }.labelStyle(.iconOnly).frame(width: 44, height: 44)
                }
                .buttonStyle(.glassProminent)
                .tint(Wasabi.error)
            } else {
                Button { start(stopWhenAllPrivate: true) } label: {
                    Label { Text("Start coinjoin") } icon: { Icon(.play, size: 22) }.labelStyle(.iconOnly).frame(width: 44, height: 44)
                }
                .buttonStyle(.glassProminent)
                .tint(Wasabi.accent)
            }
        }
        .buttonBorderShape(.circle)
        .padding(.vertical, 4)
    }

    // What the choice does for receiving and for paying, in the words of what the RPC can really do. Applies right away.
    private var privacyFooter: String {
        let target = mirror.target, info = mirror.info
        let byHand = info?.canAutoCoinjoin == false ? " This wallet's keys are on a device, so coinjoins are started by hand from the Privacy screen." : ""
        switch mirror.privacyStop {
        case .cheap:
            return "Received coins stay as they arrive and no coinjoin fees are paid. A private payment starts coinjoin and this app stops it again once the payment is out. Regular transactions spend your most private coins first and warn before combining private and non-private coins."
        case .balanced:
            return "Regular transactions spend your most private coins first and warn before combining private and non-private coins. "
                + (info?.isAutoCoinjoin == true
                    ? "Wasabi on your computer already makes received coins private, up to the privacy target (\(target))."
                    : "Received coins are made private while this app is open, until they reach the privacy target (\(target)); each round costs a share of its mining fee.")
                + byHand
        case .private:
            return "Regular transactions spend only coins that reached the privacy target (\(target)). Coinjoin stays on for everything that arrives, now and later." + byHand
        }
    }

    // Wasabi's startcoinjoin [password, stopWhenAllMixed, overridePlebStop]. An explicit tap overrides the stop threshold, as
    // the desktop's second click on "click to continue" does; the automatic start in Mirror.autoCoinjoin never does.
    private func start(stopWhenAllPrivate: Bool) {
        Task {
            await mirror.perform("Start coinjoin") { pw in
                mirror.stopAfterPayments = false // started by hand: runs as asked, not just for a payment
                try await mirror.rpc.call("startcoinjoin", params: [pw, stopWhenAllPrivate, true] as [any Sendable], wallet: mirror.wallet)
                return nil
            }
        }
    }
}

// One coin: what it is worth, how private it is and why, where it came from, and whether it is spent. The anonymity set
// is drawn from Wasabi's own score, since no Wasabi RPC returns the transaction's outputs and asking a block explorer
// would tell that explorer which transactions are ours.
struct CoinView: View {
    let mirror: Mirror
    let coin: Coin

    var body: some View {
        let live = mirror.coins.first { $0.id == coin.id } ?? coin
        let full = mirror.allCoins.first { $0.id == coin.id } // listcoins: adds spentBy
        let own = Bitcoin.ownEqualOutputs(of: coin, among: mirror.allCoins.isEmpty ? [coin] : mirror.allCoins)
        let tier = mirror.privacyTier(live.anonymityScore)
        let score = live.anonymityScore.formatted(.number.precision(.fractionLength(0)))
        let origin = mirror.history.first { $0.tx == coin.txid }
        List {
            Section {
                VStack(spacing: 6) {
                    Icon(tier.icon, size: 30).foregroundStyle(tier.color)
                    Amount(sats: coin.amount, mirror: mirror, font: .title.weight(.light))
                    if let usd = mirror.usd(coin.amount) { Text(usd).foregroundStyle(.secondary).frosted(mirror.discreet) }
                    Text("\(tier.name.capitalized) · anonymity score \(score), target \(mirror.target)").font(.subheadline).foregroundStyle(tier.color)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .tileSurface()
            }
            .glassRow()
            Section {
                AnonymitySetGrid(score: live.anonymityScore, own: own.count)
            } header: {
                Text("Who else looks like this coin")
            } footer: {
                Text(own.count > 1
                    ? "Wasabi's score estimates how many equal outputs this coin blends in with; \(own.count) of them are yours from the same transaction. The exact crowd needs the full transaction, which Wasabi's RPC does not return, and this app never asks a block explorer."
                    : "Wasabi's score estimates how many equal outputs this coin blends in with. The exact crowd needs the full transaction, which Wasabi's RPC does not return, and this app never asks a block explorer.")
            }
            .wasabiRows()
            Section("Coin") {
                if let label = live.label, !label.isEmpty { LabeledContent("Label", value: label) }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Address").foregroundStyle(.secondary).font(.subheadline)
                    Text(mirror.mask(coin.address)).font(.footnote.monospaced()).textSelection(.enabled).frosted(mirror.discreet)
                    CopyButton("Copy address", text: coin.address).font(.subheadline)
                }
                LabeledContent("Status") {
                    if live.confirmed {
                        Text(live.confirmations.map { "Confirmed, \($0) confirmations" } ?? "Confirmed")
                    } else {
                        Label { Text("Pending in the mempool") } icon: { Icon(.clock, size: 14) }
                    }
                }
                if let spender = full?.spentBy {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Spent by").foregroundStyle(.secondary).font(.subheadline)
                        Text(mirror.mask(spender)).font(.footnote.monospaced()).textSelection(.enabled).frosted(mirror.discreet)
                        CopyButton("Copy transaction ID", text: spender).font(.subheadline)
                    }
                } else {
                    LabeledContent("Spent", value: "No")
                }
                LabeledContent("Coinjoin") {
                    Label { Text(live.excluded ? "Excluded" : "Included") } icon: { if live.excluded { Icon(.forbidden, size: 14) } }
                        .foregroundStyle(live.excluded ? Wasabi.orangeCoin : .primary)
                }
                ExcludeButton(mirror: mirror, coin: live)
            }
            .wasabiRows()
            Section {
                if let origin {
                    NavigationLink(value: origin) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(origin.title)
                            Text(origin.datetime.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent("Block", value: origin.pending ? "Pending" : origin.height)
                }
                Text(mirror.mask(coin.txid)).font(.footnote.monospaced()).textSelection(.enabled).frosted(mirror.discreet)
                CopyButton("Copy transaction ID", text: coin.txid)
            } header: {
                Text("Came from transaction, output \(coin.index)")
            }
            .wasabiRows()
        }
        .readableWidth()
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .navigationTitle("Coin")
        .navigationBarTitleDisplayMode(.inline)
        .task { await mirror.loadAllCoins(coin: coin.id) }
    }
}

// The anonymity set as a crowd of equal outputs: Wasabi's score rounded to a count, ours in Wasabi green (this coin
// outlined), the rest neutral. Capped at 120 dots; the rest is said in words.
struct AnonymitySetGrid: View {
    let score: Double
    let own: Int
    private static let cap = 120

    var body: some View {
        let count = max(1, Int(score.rounded()))
        let shown = min(count, Self.cap)
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 14), spacing: 6)], spacing: 6) {
                ForEach(0..<shown, id: \.self) { i in
                    Circle()
                        .fill(i < own ? Wasabi.privacyStrong : Wasabi.privacyNone)
                        .overlay { if i == 0 { Circle().strokeBorder(.primary, lineWidth: 1.5) } }
                        .frame(width: 14, height: 14)
                }
            }
            HStack(spacing: 14) {
                legend(Wasabi.privacyStrong, own > 1 ? "Yours (\(own))" : "Yours", outlined: true)
                legend(Wasabi.privacyNone, count > shown ? "Others, \(count - shown) more not drawn" : "Others, estimated by Wasabi", outlined: false)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("About \(count) equal outputs, \(own) of them yours")
    }

    private func legend(_ color: Color, _ text: String, outlined: Bool) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).overlay { if outlined { Circle().strokeBorder(.primary, lineWidth: 1.5) } }.frame(width: 10, height: 10)
            Text(text)
        }
    }
}

extension Mirror {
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
}

import LocalAuthentication
import SwiftUI

// Receive as bitcoin.design's payment request: who is paying and an optional amount first, then one big QR with copy and share.
struct ReceiveView: View {
    let mirror: Mirror
    @State private var label = "" // what is being typed; a comma or Return turns it into a chip
    @State private var chips: [String] = [] // labels chosen so far; Wasabi stores them as one comma-separated set
    @State private var keys: [WalletKey] = [] // listkeys: earlier labels and addresses awaiting payment
    @State private var amount = TypedAmount()
    @AppStorage("taproot") private var taproot = true // Settings › Sending and receiving
    @State private var address: String?
    @State private var brightness: CGFloat?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(mirror: Mirror) {
        self.mirror = mirror
        #if DEBUG
        if Screen.current == .receiveAddress { _chips = State(initialValue: ["Alice", "concert tickets"]); _amount = State(initialValue: TypedAmount(text: "0.001")); _address = State(initialValue: DemoWallet.taprootAddress) }
        // The demo coins sit on this address, so its request shows the "Payment received" state.
        if Screen.current == .receivePaid { _chips = State(initialValue: ["Bitcoin meetup refund"]); _address = State(initialValue: DemoWallet.address) }
        #endif
    }

    private var uri: String? { address.map { Bitcoin.uri(address: $0, sats: amount.sats) } }
    private var labels: [String] { chips + Labels.split(label) }
    private var fullLabel: String { labels.joined(separator: ", ") }

    private func commit() {
        chips = Labels.merged(chips, Labels.split(label))
        label = ""
    }
    private var screen: UIScreen? { (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen }

    var body: some View {
        NavigationStack {
            Group {
                if let address, let uri { request(address, uri) } else { form }
            }
            .flowScreen(address == nil ? "Receive" : "Payment request") { dismiss() }
        }
        .flowSheet(mirror)
    }

    private var form: some View {
        List {
            Section {
                if !chips.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(chips, id: \.self) { chip in
                                Button { chips.removeAll { $0 == chip } } label: { Label(chip, systemImage: "xmark").labelStyle(ChipLabel()) }
                                    .buttonStyle(.borderedProminent).tint(Wasabi.accent.opacity(0.85)).controlSize(.small)
                                    .accessibilityLabel("\(chip), remove")
                            }
                        }
                    }
                }
                TextField(chips.isEmpty ? "Who is paying you" : "Add another label", text: $label)
                    .submitLabel(.next)
                    .onSubmit { commit() }
                    .onChange(of: label) { if label.contains(",") { commit() } }
                let suggestions = Labels.suggestions(Labels.ranked(keys), typed: label, chosen: labels)
                if !suggestions.isEmpty {
                    // Earlier labels, like desktop Wasabi's suggestions: tap one to add it.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(suggestions, id: \.self) { suggestion in
                                Button(suggestion) { label = ""; chips.append(suggestion) }
                                    .buttonStyle(.bordered).tint(Wasabi.accent).controlSize(.small)
                            }
                        }
                    }
                }
                HStack {
                    TextField("Amount (optional)", text: $amount.text).keyboardType(.decimalPad)
                    UnitPicker(unit: $amount.unit)
                }
                if let sats = amount.sats, let usd = mirror.usd(sats) { Text(usd).font(.caption).foregroundStyle(.secondary).frosted(mirror.discreet) }
                // Said, because the request would silently carry no amount.
                if amount.invalid { Label { Text("Not an amount") } icon: { Icon(.warning, size: 14) }.font(.caption).foregroundStyle(Wasabi.error) }
            } footer: {
                Text("Only you see the label: Wasabi keeps it so you know later where the coins came from. Separate people or reasons with a comma. Leave the amount empty and the sender fills it in.")
            }
            .wasabiRows()
            .walletGate(mirror)
            let waiting = Labels.waiting(keys)
            if !waiting.isEmpty {
                Section {
                    ForEach(waiting, id: \.address) { key in
                        // Show this address again instead of handing out a new one to someone who has not paid yet.
                        Button {
                            chips = Labels.merged([], key.labels) // Wasabi may keep "Alice, alice"
                            label = ""; amount.text = ""; address = key.address
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(key.labels.joined(separator: ", ")).lineLimit(1)
                                Text(mirror.mask(key.address)).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    .frosted(mirror.discreet)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Waiting for payment")
                } footer: {
                    Text("Addresses you handed out that have not been paid yet. Tap one to show it again.")
                }
                .wasabiRows()
            }
        }
        .task { keys = await mirror.loadKeys() }
        .dismissableKeyboard()
        .safeAreaInset(edge: .bottom) {
            PrimaryAction(title: "Create address", icon: .receive, disabled: labels.isEmpty || amount.invalid || mirror.busy) {
                commit()
                let (label, taproot, wallet) = (fullLabel, taproot, mirror.wallet)
                // sabi.py: getnewaddress [label, taproot]; Wasabi refuses an empty label.
                Task {
                    await mirror.perform("New address") { _ in
                        address = try await mirror.rpc.call("getnewaddress", params: [label, taproot] as [any Sendable], wallet: wallet, as: NewAddress.self).address
                        return nil
                    }
                }
            }
        }
    }

    private func request(_ address: String, _ uri: String) -> some View {
        // The refresh loop keeps running under this sheet, so a coin on this address shows up here within seconds.
        let paid = mirror.coins.filter { $0.address == address }
        return ScrollView {
            VStack(spacing: 14) {
                if !paid.isEmpty {
                    HStack(spacing: 12) {
                        Icon(.check, size: 26).foregroundStyle(Wasabi.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Payment received").font(.headline)
                            Amount(sats: paid.reduce(0) { $0 + $1.amount }, mirror: mirror)
                            Text(paid.allSatisfy(\.confirmed) ? "Confirmed" : "Pending, waiting for a block").font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .tileSurface()
                    .accessibilityElement(children: .combine)
                    .transition(.scale(scale: 0.95).combined(with: .opacity))
                }
                VStack(spacing: 14) {
                    if let qr = Bitcoin.qr(uri) {
                        // Wasabi draws the QR on a white card; keep it scannable in dark mode and under discreet frosting.
                        Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                            .padding(12).background(.white, in: .rect(cornerRadius: 12))
                            .frame(maxWidth: 260)
                            .frosted(mirror.discreet)
                            .accessibilityLabel("QR code of the payment request")
                    }
                    Text(mirror.spaced(address)).font(.footnote.monospaced()).multilineTextAlignment(.center) // Copy and Share give it whole
                        .frosted(mirror.discreet)
                    HStack(spacing: 12) {
                        CopyButton(text: uri)
                        ShareLink(item: uri) { Label { Text("Share") } icon: { Icon(.share) } }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(14)
                .frame(maxWidth: .infinity)
                .tileSurface()
                Tile("REQUEST") {
                    LabeledContent("From", value: fullLabel)
                    if let sats = amount.sats, sats > 0 { LabeledContent("Amount") { Amount(sats: sats, mirror: mirror) } }
                    // From the address itself: a reopened one keeps the type it was made with, whatever Settings says now.
                    LabeledContent("Address type", value: Bitcoin.isTaproot(address) ? "Taproot" : "SegWit")
                }
                .font(.subheadline)
                Text("Each address is used once. Create a new one for the next payment.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
            }
            .padding()
        }
        .animation(.snappy(duration: 0.3), value: paid.count)
        // Done also arms the coinjoin for Balanced and More private; autoCoinjoin is quiet and does nothing for Lower fees.
        .safeAreaInset(edge: .bottom) { PrimaryAction(title: "Done", system: "checkmark") { Task { await mirror.autoCoinjoin() }; dismiss() } }
        // bitcoin.design: brighten the screen while a QR is shown so it scans first time.
        .onAppear { brightness = screen?.brightness; screen?.brightness = 1 }
        .onDisappear { if let brightness { screen?.brightness = brightness } }
        // The brightness is the whole phone's: give it back when the app is left with the QR still up.
        .onChange(of: scenePhase) { if let brightness { screen?.brightness = scenePhase == .active ? 1 : brightness } }
    }
}

// A label chip: the title, then a small cross that says "tap to remove".
struct ChipLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title; configuration.icon.font(.caption2.weight(.bold)) }
    }
}

struct UnitPicker: View {
    @Binding var unit: TypedAmount.Unit

    var body: some View {
        Picker("Unit", selection: $unit) { ForEach(TypedAmount.Unit.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.segmented).fixedSize()
    }
}

// What Confirm is asked about, and what it then does.
struct Review: Identifiable {
    let id = UUID()
    let address: String
    let sats: Int
    let fee: Int?
    let inputs: Int
    let toxic: Bool
    let inCoinjoin: Bool
    let onlyPrivate: Bool
    var sendAll = false // the mining fee comes out of the amount
    let send: @MainActor (String) async throws -> String?
}

// The Send flow's state and what it asks Wasabi, from the first step to Done; the same model as on Android.
@MainActor @Observable
final class SendModel {
    enum Fee: Hashable { case inCoinjoin, custom, blocks(Int) } // a private payment, a rate of one's own, or Wasabi's estimate for a target

    private let mirror: Mirror
    var address = ""
    var amount = TypedAmount()
    var label = ""
    var fee = Fee.blocks(6)
    var customRate = 1
    var review: Review?
    var sent: String? // txid, or the payment id when paid in coinjoin

    init(mirror: Mirror, payment: Bitcoin.Payment?) {
        self.mirror = mirror
        if mirror.info?.deviceSigns != true { fee = .inCoinjoin } // the mobile default
        if let payment { apply(payment) }
    }

    // A private payment (payincoinjoin) is the default. Not for a device-signed wallet, whose rounds need the device
    // (payincoinjoin refuses), and not for Send all: a round cannot pay out the whole balance.
    var privateAllowed: Bool { mirror.info?.deviceSigns != true && !sendAll }
    var inCoinjoin: Bool { fee == .inCoinjoin && privateAllowed }
    var onlyPrivate: Bool { mirror.privacyStop == .private } // regular transactions only
    var spendable: [Coin] { mirror.coins.filter { $0.confirmed && (!onlyPrivate || $0.anonymityScore >= Double(mirror.target)) } }
    var available: Int { spendable.reduce(0) { $0 + $1.amount } }
    var confirmed: Int { mirror.coins.filter(\.confirmed).reduce(0) { $0 + $1.amount } }
    var notYetPrivate: Int { confirmed - available } // confirmed but not yet private
    var feeTargets: [Int] { Bitcoin.feeChoices(mirror.fees) }
    // Only a send-all pays its fee out of the amount; anything less leaves room for the fee on top.
    var sendAll: Bool { amount.sats == available }
    // A round can draw on any confirmed coin; a regular transaction only on what the privacy setting lets it spend.
    var amountValid: Bool { amount.sats.map { $0 > 0 && $0 <= (inCoinjoin ? confirmed : available) } ?? false }

    // Checksums, address type and the wallet's network, in the words Bitcoin.address gives; nil while the field is empty or fine.
    var addressError: String? {
        guard !address.isEmpty else { return nil }
        do { _ = try Bitcoin.parse(address, network: mirror.network); return nil } catch { return error.description }
    }

    // A regular transaction needs a rate: a target Wasabi has an estimate for, or the custom one.
    var feeUsable: Bool {
        switch fee {
        case .inCoinjoin: privateAllowed
        case .custom: true
        case .blocks(let target): feeTargets.contains(target)
        }
    }

    // A fee choice the screen still offers, else about an hour.
    func keepFeeUsable(customFee: Bool) {
        if feeUsable, fee != .custom || customFee { return }
        if let hour = feeTargets.min(by: { abs($0 - 6) < abs($1 - 6) }) { fee = .blocks(hour) }
    }

    // A scanned or pasted payment: a link fills amount and label too, a bare address just the address.
    func apply(_ payment: Bitcoin.Payment) {
        address = payment.address
        if let paid = payment.sats, paid > 0 { amount = TypedAmount(text: Bitcoin.btc(paid)) }
        if let l = payment.label ?? payment.message, label.isEmpty { label = l }
    }

    // Pasted text that does not parse lands in the field as it is, so the inline message can say what is wrong with it.
    func paste(_ text: String) {
        if let payment = try? Bitcoin.parse(text, network: mirror.network) { apply(payment) } else { address = text.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    // Fills in `review`. The link and the wallet are the ones of this moment: whatever a refresh or the decoy puts on screen
    // before Wasabi has answered, the payment is finished on the wallet it was reviewed for.
    func prepare() {
        guard let sats = amount.sats, let wallet = mirror.wallet else { return }
        if inCoinjoin { review = privatePayment(sats, rpc: mirror.rpc, wallet: wallet) } else { buildTransaction(sats, rpc: mirror.rpc, wallet: wallet) }
    }

    // Wasabi PayInCoinJoin(address, amount, password); the passphrase is re-checked at the call. A queued payment
    // only goes out while the wallet is in coinjoin and Wasabi does not start one for it, so this does, like the
    // desktop's Play; stopWhenAllMixed follows the privacy setting and PlebStop is overridden for the payment's sake.
    private func privatePayment(_ sats: Int, rpc: WasabiRPC, wallet: String) -> Review {
        let mirror = mirror, address = address
        return Review(address: address, sats: sats, fee: nil, inputs: 0, toxic: false, inCoinjoin: true, onlyPrivate: false) { [weak self] pw in // weak: this model holds the review
            let stop = mirror.privacyStop, running = mirror.info?.coinjoining == true
            let id: String
            do {
                id = try await rpc.call("payincoinjoin", params: [address, sats, pw] as [any Sendable], wallet: wallet)
            } catch where RPCError.isTransport(error) {
                // Wasabi may have queued it before the link dropped, and a second Confirm would queue it twice.
                throw RPCError("The connection dropped before Wasabi answered (\(error.localizedDescription)). The payment may be queued already: look at the Privacy screen before you confirm again.")
            }
            self?.sent = id
            if running { return nil }
            do {
                try await rpc.call("startcoinjoin", params: [pw, stop != .private, true] as [any Sendable], wallet: wallet)
                if stop == .cheap { mirror.setStopAfterPayments(true, wallet) }
            } catch {
                return "The payment is queued, but coinjoin did not start (\(error.localizedDescription)). Start it from the Privacy screen."
            }
            return nil
        }
    }

    private func buildTransaction(_ sats: Int, rpc: WasabiRPC, wallet: String) {
        let address = address, label = label, onlyPrivate = onlyPrivate, sendAll = sendAll
        let rate: (name: String, value: Int, satPerVByte: Double)
        switch fee {
        case .custom: rate = ("feeRate", customRate, Double(customRate))
        case .blocks(let target): rate = ("feeTarget", target, mirror.fees[target] ?? 10)
        case .inCoinjoin: return // no rate chosen; feeUsable keeps the button off
        }
        // Send all pays its fee out of the amount, so the coins only have to cover the amount itself.
        let (coins, toxic, need) = sendAll
            ? { ($0.coins, $0.toxic, sats) }(Bitcoin.pickCoins(from: mirror.coins, target: mirror.target, need: sats, onlyPrivate: onlyPrivate))
            : Bitcoin.pickCoins(from: mirror.coins, target: mirror.target, sats: sats, feeRate: rate.satPerVByte, onlyPrivate: onlyPrivate)
        if onlyPrivate, coins.reduce(0, { $0 + $1.amount }) < need {
            // Said here rather than as Wasabi's "insufficient funds": the private coins cover the amount but not the fee too.
            mirror.notice = "Your private coins cover the amount but not the mining fee as well. Send a little less, wait until more coins are private (\(mirror.btc(notYetPrivate)) is on its way), or choose Balanced."
            return
        }
        // sabi.py do_send(): named params; coins as {transactionid, index} (OutPointAsTxoRefJsonConverter is case-insensitive).
        let params: [String: any Sendable] = [
            "payments": [["sendto": address, "amount": sats, "label": label, "subtractFee": sendAll] as [String: any Sendable]],
            "coins": coins.map { ["transactionid": $0.txid, "index": $0.index] as [String: any Sendable] },
            rate.name: rate.value,
        ]
        Task {
            // `build` signs the transaction; its hex gives the exact fee, and is what Confirm broadcasts.
            await mirror.perform("Build transaction") { [self] pw in
                let hex: String = try await rpc.call("build", params: params.merging(["password": pw]) { $1 }, wallet: wallet)
                let parsed = Bitcoin.inspect(hex: hex)
                let byId = Dictionary(uniqueKeysWithValues: coins.map { ($0.id, $0.amount) })
                let inputs = parsed?.inputs.compactMap { byId[$0] }
                let fee = inputs.flatMap { $0.count == parsed?.inputs.count ? $0.reduce(0, +) - parsed!.outputs : nil }
                self.review = Review(address: address, sats: sats, fee: fee, inputs: parsed?.inputs.count ?? coins.count, toxic: toxic, inCoinjoin: false, onlyPrivate: onlyPrivate, sendAll: sendAll) { [weak self] _ in
                    // The transaction on the Review screen itself, already signed. Wasabi's `send` would build a new one,
                    // whose fee can differ when the estimates moved; sending this one twice is still one payment.
                    let result: SendResult = try await rpc.call("broadcast", params: [hex])
                    self?.sent = result.txid
                    return nil
                }
                return nil
            }
        }
    }
}

// Send as bitcoin.design's step-by-step flow: where to, how much, how fast, then review, Face ID and a success screen.
struct SendView: View {
    let mirror: Mirror
    @State private var model: SendModel
    @State private var path: [Step]
    @AppStorage("customFee") private var customFee = false // Settings › Sending and receiving
    @State private var scanning = false
    @Environment(\.dismiss) private var dismiss

    enum Step: Hashable { case amount, fee, review, success }

    // `payment` comes from the home's scanner: the flow opens where there is still something to decide. The amount step
    // when the link has no (usable) amount, the fee step when it has; the review and Face ID are never skipped.
    init(mirror: Mirror, payment: Bitcoin.Payment? = nil) {
        self.mirror = mirror
        let model = SendModel(mirror: mirror, payment: payment)
        var path: [Step] = payment == nil || !mirror.ready ? [] : model.amountValid ? [.amount, .fee] : [.amount]
        #if DEBUG
        if payment == nil, let screen = Screen.current, screen.prefilledSend {
            model.apply(Bitcoin.Payment(address: DemoWallet.address, sats: 150_000, label: "Demo", message: nil))
            let demo = Review(address: DemoWallet.address, sats: 150_000, fee: 1_234, inputs: 2, toxic: true, inCoinjoin: false, onlyPrivate: false) { _ in nil }
            switch screen {
            case .sendFee: path = [.amount, .fee]
            case .sendReview: model.review = demo; path = [.amount, .fee, .review]
            case .sendSuccess: model.review = demo; model.sent = Screen.demoTxid; path = [.amount, .fee, .review, .success]
            default: path = [.amount]
            }
        }
        #endif
        _model = State(initialValue: model)
        _path = State(initialValue: path)
    }

    var body: some View {
        NavigationStack(path: $path) {
            destination
                .navigationDestination(for: Step.self) { step in
                    switch step {
                    case .amount: amountStep
                    case .fee: feeStep.navigationBarBackButtonHidden(mirror.busy)
                    case .review: if let review = model.review { ReviewView(mirror: mirror, review: review).flowScreen("Review") { if !mirror.busy { dismiss() } }.navigationBarBackButtonHidden(mirror.busy) }
                    case .success: success
                    }
                }
        }
        .flowSheet(mirror)
        .interactiveDismissDisabled(mirror.busy) // a half-finished build or send should not be swiped away
        .sheet(isPresented: $scanning) { ScannerSheet(network: mirror.network, found: model.apply) }
        .onChange(of: model.review?.id) { if model.review != nil { path.append(.review) } }
        // On `sent` rather than on perform's result: a retry from the passphrase prompt succeeds outside the Review screen.
        .onChange(of: model.sent) { if model.sent != nil { path.append(.success) } }
        // Fee rates may arrive after the view appears; keep the picker on a target Wasabi actually offers.
        .onChange(of: model.feeTargets, initial: true) { model.keepFeeUsable(customFee: customFee) }
        .onChange(of: model.privateAllowed) { model.keepFeeUsable(customFee: customFee) }
    }

    // Step 1: where to. Scanning is the primary way in, as the guide suggests; paste and typing are right there too.
    private var destination: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Button { scanning = true } label: { HStack(spacing: 8) { Icon(.qr); Text("Scan QR") }.frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent)
                    Button { model.paste(UIPasteboard.general.string ?? "") } label: { HStack(spacing: 8) { Icon(.paste); Text("Paste") }.frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered)
                }
                .controlSize(.large)
                .lineLimit(1)
                .glassRow()
                .padding(.bottom, 4)
                TextField("Address or bitcoin: link", text: $model.address, axis: .vertical)
                    .font(.callout.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
                if let addressError = model.addressError {
                    Label { Text(addressError) } icon: { Icon(.warning, size: 14) }.font(.caption).foregroundStyle(Wasabi.error)
                }
            } header: {
                Text("To")
            }
            .wasabiRows()
            .walletGate(mirror)
            Section {
                TextField("Who are you paying", text: $model.label)
            } header: {
                Text("Label")
            } footer: {
                Text("Stored with the transaction so the history keeps its meaning.")
            }
            .wasabiRows()
        }
        .dismissableKeyboard()
        .flowScreen("Send") { dismiss() }
        .safeAreaInset(edge: .bottom) {
            PrimaryAction(title: "Continue", system: "chevron.right", disabled: model.address.isEmpty || model.addressError != nil) {
                model.paste(model.address) // typed or pasted by the keyboard: a link fills the amount too, and an address goes on as Bitcoin.address wrote it
                path.append(.amount)
            }
        }
    }

    // Step 2: how much, in BTC or sats with the fiat value underneath; switching units converts instead of clearing.
    private var amountStep: some View {
        List {
            Section {
                HStack {
                    TextField("0", text: $model.amount.text).keyboardType(.decimalPad).font(.title2.weight(.medium)).monospacedDigit()
                    UnitPicker(unit: $model.amount.unit)
                }
                if let sats = model.amount.sats, let usd = mirror.usd(sats) { Text(usd).foregroundStyle(.secondary).frosted(mirror.discreet) }
                if let sats = model.amount.sats, sats > 0, !model.amountValid { overBalance }
            } footer: {
                if model.inCoinjoin {
                    Text("Available: \(mirror.btc(model.confirmed)) in confirmed coins")
                } else if model.onlyPrivate {
                    Text("Private and ready: \(mirror.btc(model.available)) in \(model.spendable.count) coins." + (model.notYetPrivate > 0 ? " Another \(mirror.btc(model.notYetPrivate)) is still being made private." : ""))
                } else {
                    Text("Available: \(mirror.btc(model.available)) in \(model.spendable.count) confirmed coins")
                }
            }
            .wasabiRows()
            Section {
                Button {
                    model.amount.set(model.available)
                } label: {
                    HStack(spacing: 0) { Text("Send all ("); Amount(sats: model.available, mirror: mirror); Text(verbatim: ")") }
                }
            } footer: {
                Text("Send all is a regular transaction: it spends every \(model.onlyPrivate ? "private" : "confirmed") coin and takes the mining fee out of the amount.")
            }
            .wasabiRows()
        }
        .dismissableKeyboard()
        .flowScreen("Amount") { dismiss() }
        .safeAreaInset(edge: .bottom) {
            PrimaryAction(title: "Continue", system: "chevron.right", disabled: !model.amountValid || mirror.busy) { path.append(.fee) }
        }
    }

    private var overBalance: some View {
        Label { Text(!model.inCoinjoin && model.onlyPrivate ? "More than the private balance" : "More than the confirmed balance") } icon: { Icon(.warning, size: 14) }
            .font(.caption).foregroundStyle(Wasabi.error)
    }

    // Step 3: how to pay. A private payment first, as the default; then regular transactions by rough wait time, because
    // that is what people choose by. Two pickers on one selection, so each section keeps its own header.
    private var feeStep: some View {
        List {
            if model.privateAllowed {
                Section {
                    Picker("Private payment", selection: $model.fee) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Private payment")
                            Text("With one of the next privacy rounds, usually within hours").font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(SendModel.Fee.inCoinjoin)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } footer: {
                    Text("No separate mining fee, and the receiver cannot tell which of the round's coins paid them.")
                }
                .wasabiRows()
            }
            Section {
                Picker("Regular transaction", selection: $model.fee) {
                    ForEach(model.feeTargets, id: \.self) { target in
                        HStack {
                            Text(Self.wait(blocks: target))
                            Spacer()
                            Text("\(target) blocks · \((mirror.fees[target] ?? 0).formatted(.number.precision(.fractionLength(1)))) sat/vB").foregroundStyle(.secondary)
                        }
                        .tag(SendModel.Fee.blocks(target))
                    }
                    if customFee { Text("Custom rate").tag(SendModel.Fee.custom) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                if customFee, model.fee == .custom { Stepper("\(model.customRate) sat/vB", value: $model.customRate, in: 1...500) }
                if model.feeTargets.isEmpty { Text("Waiting for Wasabi's fee estimates…").foregroundStyle(.secondary) }
                if !model.inCoinjoin, !model.amountValid { overBalance }
            } header: {
                Text("Regular transaction")
            } footer: {
                if mirror.info?.deviceSigns == true {
                    Text("A device signs this wallet's rounds, so a private payment is not possible here. The exact mining fee is shown on the next screen.")
                } else {
                    Text("Confirms sooner, as its own transaction. The exact mining fee is shown on the next screen before anything is sent.")
                }
            }
            .wasabiRows()
            if mirror.info?.isWatchOnly == true, mirror.info?.isHardwareWallet == true, !model.inCoinjoin {
                // Wasabi signs through the device on the computer ("no Trezor device found" when it is unplugged), and it
                // signs when the transaction is built: what the next screen shows is what goes out.
                Label { Text("Your hardware wallet signs this payment. Connect it to your computer and confirm on the device when you continue.") } icon: { Icon(.wallet) }
                    .font(.footnote).foregroundStyle(.secondary).wasabiRows()
            }
        }
        .flowScreen("How to pay") { if !mirror.busy { dismiss() } }
        .safeAreaInset(edge: .bottom) {
            PrimaryAction(title: model.inCoinjoin ? "Review payment" : "Review transaction", icon: .send, disabled: !model.amountValid || mirror.busy || !model.feeUsable) { model.prepare() }
        }
    }

    // "about 20 min", "about 1 hr", "about 1 day": a block every ten minutes.
    private static func wait(blocks: Int) -> String {
        "about " + Duration.seconds(blocks * 600).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated, maximumUnitCount: 1))
    }

    // Step 5: done. The proof (txid) is right here to copy or share; Done pulls the whole flow down.
    private var success: some View {
        ScrollView {
            VStack(spacing: 18) {
                Icon(.check, size: 56).foregroundStyle(Wasabi.accent).padding(.top, 24)
                Text(model.review?.inCoinjoin == true ? "Queued" : "Sent").font(.title2.weight(.semibold))
                if let review = model.review {
                    Amount(sats: review.sats, mirror: mirror, font: .title.weight(.light))
                    Text(mirror.spaced(review.address)).font(.footnote.monospaced()).multilineTextAlignment(.center).frosted(mirror.discreet)
                }
                if let sent = model.sent {
                    Tile(model.review?.inCoinjoin == true ? "PAYMENT ID" : "TRANSACTION ID", alignment: .center) {
                        Text(mirror.mask(sent)).font(.footnote.monospaced()).textSelection(.enabled).frosted(mirror.discreet)
                        HStack(spacing: 12) {
                            CopyButton(text: sent)
                            ShareLink(item: sent) { Label { Text("Share") } icon: { Icon(.share) } }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                Text(model.review?.inCoinjoin == true ? "It goes out with one of the next privacy rounds, usually within hours. Until then it is listed on the Privacy screen, where you can still cancel it." : "It shows as pending in Transactions until a block confirms it.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding()
        }
        .navigationBarBackButtonHidden()
        .flowScreen("") { dismiss() }
        .safeAreaInset(edge: .bottom) { PrimaryAction(title: "Done", system: "checkmark") { dismiss() } }
    }
}

// Step 4: the compact summary the guide asks for, anything to notice (toxic merge) highlighted, Face ID as the final consent.
struct ReviewView: View {
    let mirror: Mirror
    let review: Review
    @State private var authError: String?
    @State private var confirming = false // from the tap on: Face ID takes a moment, and mirror.busy only starts after it

    var body: some View {
        List {
            Section(review.inCoinjoin ? "Private payment" : "Transaction") {
                LabeledContent("To") { Text(mirror.spaced(review.address)).font(.footnote.monospaced()).multilineTextAlignment(.trailing).frosted(mirror.discreet) }
                LabeledContent("Amount") { Amount(sats: review.sats, mirror: mirror) }
                if let usd = mirror.usd(review.sats) { LabeledContent("Value") { Text(usd).frosted(mirror.discreet) } }
                if review.inCoinjoin {
                    LabeledContent("Mining fee", value: "None separately; paid within the round")
                } else {
                    LabeledContent("Mining fee") { if let fee = review.fee { Amount(sats: fee, mirror: mirror) } else { Text("Unknown") } }
                    // Send all, also when a typed or scanned amount happens to be the whole balance: the receiver gets less.
                    if review.sendAll, let fee = review.fee { LabeledContent("Receiver gets") { Amount(sats: review.sats - fee, mirror: mirror) } }
                    LabeledContent("Coins spent", value: review.onlyPrivate ? "\(review.inputs), all private" : "\(review.inputs)")
                }
            }
            .wasabiRows()
            if review.toxic {
                Label { Text("This spend combines private and non-private coins, which undoes their privacy. Choose More private on the Privacy screen to avoid it.") } icon: { Icon(.warning) }
                    .foregroundStyle(Wasabi.warning)
                    .wasabiRows()
            }
            if let authError { Text(authError).foregroundStyle(Wasabi.error).wasabiRows() }
        }
        .safeAreaInset(edge: .bottom) {
            PrimaryAction(title: review.inCoinjoin ? "Confirm and queue" : "Confirm and send", system: "faceid", disabled: mirror.busy || confirming) { confirm() }
        }
    }

    private func confirm() {
        guard !confirming else { return }
        confirming = true
        Task {
            defer { confirming = false }
            do {
                guard try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Send \(Bitcoin.btc(review.sats)) BTC") else { return }
            } catch {
                authError = error.localizedDescription
                return
            }
            await mirror.perform(review.inCoinjoin ? "Private payment" : "Send", review.send)
        }
    }
}

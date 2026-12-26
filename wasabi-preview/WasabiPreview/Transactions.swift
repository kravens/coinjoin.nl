import SwiftUI

extension HistoryItem {
    var title: String { islikelycoinjoin ? "Privacy round" : (label?.isEmpty == false ? label! : amount > 0 ? "Received" : "Sent") }
    var icon: WasabiIcon { islikelycoinjoin ? .shield : amount > 0 ? .receive : .send }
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
                    Icon(item.icon, size: 16).frame(width: 20) // as wide as the stack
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
                HeroTile(mirror: mirror, sats: total, signed: true) { ShieldStack(size: 30).foregroundStyle(.secondary) }
            }
            Section("\(rounds.count) rounds") {
                ForEach(rounds) { HistoryRow(mirror: mirror, items: [$0]) }
            }
            .wasabiRows()
        }
        .detailScreen("Privacy rounds")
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
                HeroTile(mirror: mirror, sats: item.amount, signed: true) { Icon(item.icon, size: 30).foregroundStyle(.secondary) }
            }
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
        .detailScreen(item.title)
        .task(id: item.tx) { if item.amount < 0 || item.islikelycoinjoin { await mirror.loadAllCoins(spentBy: item.tx) } }
    }
}

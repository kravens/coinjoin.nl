import SwiftUI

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

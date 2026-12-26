import CryptoKit
import Foundation

#if DEBUG
// Screenshot runs: `SIMCTL_CHILD_WASABI_SCREEN=sendReview simctl launch ...` opens that screen, with demo data where a step would
// otherwise need a write to the RPC (new address, build). Nothing here ever reaches Wasabi.
enum Screen: String {
    case home, coins, coin, transaction, proof, rounds, privacy, menu, settings, connection
    case receive, receiveLow, receiveHigh, receiveAddress, receivePaid
    case send, sendLow, sendHigh, sendAmount, sendAmountHigh, sendFee, sendReview, sendSuccess

    static let current = ProcessInfo.processInfo.environment["WASABI_SCREEN"].flatMap(Screen.init)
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

// The demo wallet's made-up but believable data, in Wasabi's own response shapes. Mirror.loadDemo puts it on screen. Addresses
// are public test vectors, txids are hashes of a counter; nothing here belongs to a real wallet.
// Daily is a spending wallet halfway through its coinjoins; Savings holds a few large coins, all private already.
struct DemoWallet {
    static let address = "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4" // BIP173 test vector
    static let taprootAddress = "bc1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqzk5jj0" // BIP350 test vector
    static let server = Server(host: "100.64.0.1", user: "demo", password: "demo")
    static let names = ["Daily", "Savings"]
    static let fees: FeeRates = [2: 3.1, 6: 1.6, 144: 1.0]
    static let status = Status(torStatus: "Running", bestBlockchainHeight: "921337", filtersLeft: 0, network: "Main", exchangeRate: 95_000,
                               peers: Array(repeating: .init(isConnected: true), count: 8))

    // Made-up labels like the history's, and two addresses awaiting payment (BIP350 and BIP173 test vectors, which no demo
    // coin uses, so they never show as paid).
    static let keys: [WalletKey] = [
        ("84'/0'/0'/0/3", 2, "Bitcoin meetup refund", address),
        ("84'/0'/0'/0/4", 2, "Sold a concert ticket", address),
        ("84'/0'/0'/0/5", 2, "Alice", address),
        ("84'/0'/0'/0/6", 0, "Bob, bike repair", "bc1qrp33g0q5c5txsp9arysrx4k6zdkfs4nce4xj0gdcccefvpysxf3qccfmv3"),
        ("86'/0'/0'/0/7", 0, "Alice, concert tickets", taprootAddress),
    ].map { WalletKey(fullKeyPath: $0.0, isInternal: false, keyState: $0.1, label: $0.2, address: $0.3) }

    let name: String
    let info: WalletInfo
    let coins: [Coin]
    let history: [HistoryItem]
    let spent: [Coin] // what each payment in the history spent

    init(_ wanted: String) {
        let savings = wanted == "Savings"
        let name = savings ? "Savings" : "Daily"
        self.name = name
        func txid(_ i: Int) -> String { SHA256.hash(data: Data("wasabi-preview-demo-\(name)-\(i)".utf8)).map { String(format: "%02x", $0) }.joined() }
        func coin(_ tx: Int, _ index: Int, _ sats: Int, _ score: Double, confirmations: Int, label: String? = nil, spentBy: String? = nil) -> Coin {
            Coin(txid: txid(tx), index: index, amount: sats, anonymityScore: score, confirmed: confirmations > 0, confirmations: confirmations,
                 label: label, address: Self.address, excludedFromCoinjoin: false, spentBy: spentBy)
        }
        // Modest on purpose: a decoy is shown to whoever holds the phone, and a big balance would make the holder a
        // target. Daily is about US$ 460 and Savings about US$ 1,100 at the demo's rate.
        let coinSpecs: [(Int, Double, String?)] = savings ? [
            (524_288, 52, nil), (262_144, 47, nil), (262_144, 38, nil), (131_072, 33, nil),
        ] : [
            (131_072, 34, nil), (65_536, 21, nil), (65_536, 27, nil), (32_768, 12, nil), (32_768, 15, nil),
            (50_000, 6, "Bitcoin meetup refund"), (91_856, 1, "Sold a concert ticket"), (18_118, 1, "Coffee change"),
        ]
        info = WalletInfo(loaded: true, balance: coinSpecs.reduce(0) { $0 + $1.0 }, coinjoinStatus: savings ? "Idle" : "In progress", anonScoreTarget: 10,
                          isWatchOnly: false, isHardwareWallet: false, isAutoCoinjoin: nil, coinjoinSignedByDevice: nil)
        coins = coinSpecs.enumerated().map { i, spec in coin(i, i % 3, spec.0, spec.1, confirmations: i == 7 ? 0 : 6 + 17 * i, label: spec.2) }
        let historySpecs: [(Int, String, Bool)] = savings ? [
            (-200_000, "To Daily", false), (-1_312, "", true), (-1_208, "", true), (-1_544, "", true),
            (600_000, "Year-end bonus", false), (-1_190, "", true), (781_000, "Sold the old bike", false),
        ] : [
            (-21_500, "Groceries", false), (-1_237, "", true), (-988, "", true), (-1_412, "", true), (91_856, "Sold a concert ticket", false),
            (-64_000, "Dinner with friends", false), (50_000, "Bitcoin meetup refund", false),
            (-15_000, "Coffee at the corner bar", false), (200_000, "From savings", false), (-1_105, "", true),
        ]
        history = historySpecs.enumerated().map { i, spec in
            HistoryItem(datetime: Date(timeIntervalSince1970: Double(1_792_000_000 - i * (savings ? 604_800 : 61_200))),
                        height: i == 0 && !savings ? "Mempool" : String(921_337 - 9 * i), amount: spec.0, label: spec.1, tx: txid(100 + i), islikelycoinjoin: spec.2)
        }
        // One earlier coin per send, a standard denomination with room for change and fee.
        spent = historySpecs.enumerated().filter { $1.0 < 0 && !$1.2 }.map { i, spec in
            coin(200 + i, 0, 1 << (64 - (-spec.0 + 1_000).leadingZeroBitCount), 1, confirmations: 100 + 9 * i, spentBy: txid(100 + i))
        }
    }
}

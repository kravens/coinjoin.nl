import CoreImage.CIFilterBuiltins
import CryptoKit
import UIKit

// Money helpers. Everything is integer satoshis; BTC strings never go through Double.
enum Bitcoin {
    // Which chain. getstatus.network is NBitcoin's name: Main, TestNet, TestNet4, Signet or RegTest.
    enum Network: Equatable {
        case main, test, regtest

        init(wasabi name: String) {
            switch name.lowercased() {
            case "main", "mainnet": self = .main
            case "regtest": self = .regtest
            default: self = .test // TestNet, TestNet4 and Signet share tb1, m, n and 2
            }
        }

        var name: String {
            switch self {
            case .main: "mainnet"
            case .test: "testnet"
            case .regtest: "regtest"
            }
        }
    }

    struct Payment: Equatable {
        var address: String
        var sats: Int?
        var label: String?
        var message: String?
    }

    // Why scanned or pasted text cannot be paid, in words the scanner shows as they are.
    enum ParseError: Error, Equatable, CustomStringConvertible {
        case notBitcoin
        case invalid // shaped like an address, but the checksum, length, padding or version is wrong
        case unsupported(version: Int) // a segwit version without spending rules yet
        case network(address: Network, wallet: Network)
        case amount
        case duplicate(String)
        case required(String)
        case offChain([String]) // only Lightning or silent-payment instructions, nothing on-chain
        case empty

        var description: String {
            switch self {
            case .notBitcoin: "Not a bitcoin address or payment link"
            case .invalid: "This looks like a bitcoin address, but it is not valid: a character is wrong or missing"
            case .unsupported(let v): "Segwit version \(v) addresses of this shape have no spending rules yet; coins sent there could be taken by anyone"
            case .network(let a, let w): "This is a \(a.name) address, but the wallet is on \(w.name)"
            case .amount: "The amount in this request is not a valid BTC amount"
            case .duplicate(let key): "This request repeats \(key), which is not allowed"
            case .required(let key): "This request requires \(key), which this app does not support"
            case .offChain(let keys): "Wasabi pays on-chain only; this request has no on-chain address, only " + keys.map(Self.name).formatted(.list(type: .and))
            case .empty: "This payment link has no address to pay"
            }
        }

        private static func name(_ key: String) -> String {
            switch key {
            case "lightning": "a Lightning invoice"
            case "lno": "a Lightning offer"
            case "sp": "a silent payment address"
            case "pay": "a BIP 351 private payment address"
            default: key
            }
        }
    }

    // "0.001" -> 100_000. Nil for anything that is not a plain decimal with at most 8 fraction digits.
    static func sats(btc: String) -> Int? {
        let text = btc.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard !text.isEmpty, parts.count <= 2, text.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        let whole = parts[0].isEmpty ? 0 : Int(parts[0])
        let fraction = parts.count == 2 ? parts[1] : ""
        guard let whole, whole <= 21_000_000, fraction.count <= 8, let frac = Int(fraction.padding(toLength: 8, withPad: "0", startingAt: 0)) else { return nil }
        return whole * 100_000_000 + frac
    }

    static func btc(_ sats: Int) -> String {
        let magnitude = abs(sats)
        return (sats < 0 ? "-" : "") + String(format: "%d.%08d", magnitude / 100_000_000, magnitude % 100_000_000)
    }

    // A plain address, or a BIP 321 (BIP 21) link. `bitcoin:` and the query keys are case-insensitive; the path may be empty
    // when a query parameter carries the payment instruction, and bech32/bech32m addresses may also come under their
    // human-readable part as the key (bc=, tb=). The first supported on-chain address wins, in the order given; Lightning and
    // silent-payment instructions are explained rather than silently dropped. pop is never contacted; req-pop, like any
    // req- key this app does not implement, makes the whole link invalid.
    static func parse(_ text: String, network wallet: Network? = nil) throws(ParseError) -> Payment {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.lowercased().hasPrefix("bitcoin:") else {
            return Payment(address: try address(text, network: wallet), sats: nil, label: nil, message: nil)
        }
        let body = text.dropFirst("bitcoin:".count)
        let path = String(body.prefix { $0 != "?" })
        var candidates = path.isEmpty ? [] : [path]
        var offChain: [String] = []
        var seen: Set<String> = []
        var payment = Payment(address: "", sats: nil, label: nil, message: nil)
        for item in body.drop(while: { $0 != "?" }).dropFirst().split(separator: "&") {
            let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = pair[0].lowercased()
            let raw = pair.count == 2 ? String(pair[1]) : ""
            let value = raw.removingPercentEncoding ?? raw
            switch key {
            case "amount", "label", "message", "pop": // these MUST NOT repeat
                guard seen.insert(key).inserted else { throw .duplicate(key) }
                switch key {
                case "amount":
                    // Decimal BTC only: digits and one period; no sign, exponent or thousands separator.
                    guard raw.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), let amount = sats(btc: raw) else { throw .amount }
                    payment.sats = amount
                case "label": payment.label = value
                case "message": payment.message = value
                default: break // pop: proof of payment is not implemented and never contacted
                }
            case "bc", "tb", "bcrt": // an address keyed by its hrp must carry that hrp
                guard value.lowercased().hasPrefix(key + "1") else { throw .invalid }
                candidates.append(value)
            case "lightning", "lno", "sp", "pay":
                if !offChain.contains(key) { offChain.append(key) }
            case _ where key.hasPrefix("req-"):
                throw .required(String(key.dropFirst(4)))
            default:
                break // pj, pjos and anything else optional can be ignored; the on-chain address still gets paid
            }
        }
        var problem: ParseError?
        for candidate in candidates {
            do {
                payment.address = try address(candidate, network: wallet)
                return payment
            } catch ParseError.invalid {
                throw .invalid // a damaged address is never skipped over
            } catch {
                problem = problem ?? error // wrong network or a future version: the next candidate may do
            }
        }
        if let problem { throw problem }
        throw offChain.isEmpty ? .empty : .offChain(offChain)
    }

    // One entry point for "can Wasabi pay this": real checksums (base58check, BIP173 bech32, BIP350 bech32m), the shapes
    // Wasabi can pay (P2PKH, P2SH, P2WPKH, P2WSH, P2TR) and, when known, the wallet's network. Returns the address as it
    // should be sent: bech32 lower-cased, base58 untouched.
    static func address(_ s: String, network wallet: Network? = nil) throws(ParseError) -> String {
        let s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let low = s.lowercased()
        let network: Network
        var legacy = false
        if let hrp = ["bc", "tb", "bcrt"].first(where: { low.hasPrefix($0 + "1") }) {
            guard let decoded = segwit(s) else { throw .invalid }
            // Spendable today: v0 (P2WPKH 20 bytes, P2WSH 32) and v1 P2TR (32). Other versions are anyone-can-spend until a soft fork.
            guard decoded.version == 0 || (decoded.version == 1 && decoded.program.count == 32) else { throw .unsupported(version: decoded.version) }
            network = hrp == "bc" ? .main : hrp == "tb" ? .test : .regtest
        } else if let first = s.first, "123mn".contains(first), (25...35).contains(s.count), s.allSatisfy(base58.contains) {
            // Version byte 0x00 P2PKH, 0x05 P2SH; 0x6f and 0xc4 on the test networks. The hash is always 20 bytes.
            guard let payload = base58check(s), payload.count == 21, [0x00, 0x05, 0x6f, 0xc4].contains(payload[0]) else { throw .invalid }
            network = payload[0] < 0x6f ? .main : .test
            legacy = true
        } else {
            throw .notBitcoin
        }
        // base58 test bytes are shared by testnet, signet and regtest; bech32 names its chain in the hrp.
        if let wallet, network != wallet, !(legacy && network == .test && wallet == .regtest) { throw .network(address: network, wallet: wallet) }
        return legacy ? s : low
    }

    static func isAddress(_ s: String, network: Network? = nil) -> Bool { (try? address(s, network: network)) != nil }

    private static let bech32Charset = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l")
    private static let base58 = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")

    private static func polymod(_ values: [UInt8]) -> UInt32 {
        var chk: UInt32 = 1
        for v in values {
            let top = chk >> 25
            chk = (chk & 0x1ff_ffff) << 5 ^ UInt32(v)
            for (i, g) in [0x3b6a_57b2, 0x2650_8e6d, 0x1ea1_19fa, 0x3d42_33dd, 0x2a14_62b3].enumerated() where top >> i & 1 == 1 { chk ^= UInt32(g) }
        }
        return chk
    }

    // BIP173/BIP350: the human-readable part, the 5-bit data without its checksum, and whether the bech32m constant matched.
    // nil for anything that is not a well-formed string of either kind (upper and lower case together, bad characters, too long, wrong checksum).
    static func bech32(_ s: String) -> (hrp: String, data: [UInt8], m: Bool)? {
        guard s.count <= 90, s == s.lowercased() || s == s.uppercased() else { return nil }
        let low = s.lowercased()
        guard let separator = low.lastIndex(of: "1") else { return nil }
        let hrp = String(low[..<separator]), rest = low[low.index(after: separator)...]
        guard (1...83).contains(hrp.count), hrp.utf8.allSatisfy({ (33...126).contains($0) }), rest.count >= 6 else { return nil }
        let values = rest.compactMap { c in bech32Charset.firstIndex(of: c).map(UInt8.init) }
        guard values.count == rest.count else { return nil }
        let expanded = hrp.utf8.map { $0 >> 5 } + [0] + hrp.utf8.map { $0 & 31 }
        switch polymod(expanded + values) {
        case 1: return (hrp, Array(values.dropLast(6)), false)
        case 0x2bc8_30a3: return (hrp, Array(values.dropLast(6)), true)
        default: return nil
        }
    }

    // A segwit address: hrp, witness version and program, per BIP173 (v0, bech32) and BIP350 (v1+, bech32m). nil when invalid.
    static func segwit(_ s: String) -> (hrp: String, version: Int, program: [UInt8])? {
        guard let decoded = bech32(s), ["bc", "tb", "bcrt"].contains(decoded.hrp), let version = decoded.data.first, version <= 16, (version == 0) != decoded.m else { return nil }
        // 5-bit groups to bytes; the leftover must be fewer than 5 bits and all zero.
        var acc = 0, bits = 0
        var program: [UInt8] = []
        for v in decoded.data.dropFirst() {
            acc = acc << 5 | Int(v)
            bits += 5
            while bits >= 8 { bits -= 8; program.append(UInt8(acc >> bits & 0xff)) }
            acc &= (1 << bits) - 1
        }
        guard bits < 5, acc == 0, (2...40).contains(program.count), version != 0 || program.count == 20 || program.count == 32 else { return nil }
        return (decoded.hrp, Int(version), program)
    }

    // base58check payload (version byte and hash) when the double-SHA-256 checksum holds. nil otherwise.
    static func base58check(_ s: String) -> [UInt8]? {
        var bytes: [UInt8] = [] // big-endian
        for c in s {
            guard var carry = base58.firstIndex(of: c) else { return nil }
            for i in bytes.indices.reversed() {
                carry += 58 * Int(bytes[i])
                bytes[i] = UInt8(carry & 0xff)
                carry >>= 8
            }
            while carry > 0 { bytes.insert(UInt8(carry & 0xff), at: 0); carry >>= 8 }
        }
        bytes = Array(repeating: 0, count: s.prefix { $0 == "1" }.count) + bytes
        guard bytes.count > 4 else { return nil }
        let payload = Array(bytes.dropLast(4))
        let hash = SHA256.hash(data: Data(SHA256.hash(data: Data(payload))))
        return Array(hash.prefix(4)) == Array(bytes.suffix(4)) ? payload : nil
    }

    // No label: Wasabi's label says who is paying, which is the receiver's private note, not something to hand the payer.
    static func uri(address: String, sats: Int?) -> String {
        guard let sats, sats > 0 else { return "bitcoin:" + address }
        return "bitcoin:" + address + "?amount=" + btc(sats).replacing(/0+$/, with: "").replacing(/\.$/, with: "")
    }

    // Raw tx from `build`: which outpoints it spends and the output total. Fee = known inputs - outputs.
    static func inspect(hex: String) -> (inputs: [String], outputs: Int)? {
        guard hex.count % 2 == 0 else { return nil }
        let bytes = hex.chunks(of: 2).compactMap { UInt8($0, radix: 16) }
        guard bytes.count * 2 == hex.count, bytes.count > 4 else { return nil }
        var p = 4
        var inputs: [String] = []
        var outputs = 0
        func varint() -> Int? {
            guard p < bytes.count else { return nil }
            let first = bytes[p]; p += 1
            let width = first < 0xfd ? 0 : first == 0xfd ? 2 : first == 0xfe ? 4 : 8
            guard width > 0 else { return Int(first) }
            guard p + width <= bytes.count else { return nil }
            defer { p += width }
            return (0..<width).reduce(0) { $0 | Int(bytes[p + $1]) << (8 * $1) }
        }
        if bytes.count > 6, bytes[4] == 0, bytes[5] == 1 { p += 2 } // segwit marker + flag
        guard let vin = varint() else { return nil }
        for _ in 0..<vin {
            guard p + 36 <= bytes.count else { return nil }
            let txid = bytes[p..<p + 32].reversed().map { String(format: "%02x", $0) }.joined()
            let index = (0..<4).reduce(0) { $0 | Int(bytes[p + 32 + $1]) << (8 * $1) }
            inputs.append("\(txid):\(index)")
            p += 36
            guard let scriptLength = varint() else { return nil }
            p += scriptLength + 4
        }
        guard let vout = varint() else { return nil }
        for _ in 0..<vout {
            guard p + 8 <= bytes.count else { return nil }
            outputs += (0..<8).reduce(0) { $0 | Int(bytes[p + $1]) << (8 * $1) }
            p += 8
            guard let scriptLength = varint() else { return nil }
            p += scriptLength
        }
        return (inputs, outputs)
    }

    // At most three fee choices, the ones people pick by: fastest, about an hour and about a day. Wasabi's own list can run
    // to a dozen targets, or collapse to one when fees are flat; targets with the same rate as a faster one are dropped.
    static func feeChoices(_ fees: FeeRates) -> [Int] {
        let targets = fees.keys.sorted()
        guard let fastest = targets.first else { return [] }
        let near = { (want: Int) in targets.min { abs($0 - want) < abs($1 - want) }! }
        var choices: [Int] = []
        for target in Set([fastest, near(6), near(144)]).sorted() where choices.last.map({ fees[$0] != fees[target] }) ?? true {
            choices.append(target)
        }
        return choices
    }

    // sabi.py pick_coins(): confirmed coins, private first, then semi, then non-private, largest first. `onlyPrivate` (the
    // "More private" stop) never reaches past the private group, so the caller sees a shortfall instead of a toxic merge.
    static func pickCoins(from coins: [Coin], target: Int, need: Int, onlyPrivate: Bool = false) -> (coins: [Coin], toxic: Bool) {
        let target = Double(target)
        let spendable = coins.filter(\.confirmed)
        var groups = [spendable.filter { $0.anonymityScore >= target }]
        if !onlyPrivate { groups += [spendable.filter { 1 < $0.anonymityScore && $0.anonymityScore < target }, spendable.filter { $0.anonymityScore <= 1 }] }
        var picked: [Coin] = []
        var total = 0
        for group in groups {
            for coin in group.sorted(by: { $0.amount > $1.amount }) where total < need {
                picked.append(coin); total += coin.amount
            }
            if total >= need { break }
        }
        let toxic = picked.contains { $0.anonymityScore >= target } && picked.contains { $0.anonymityScore <= 1 }
        return (picked, toxic)
    }

    // Coins for an amount plus its mining fee. The fee follows the transaction's size, not its value: about 80 vB for the
    // frame and two outputs and 70 for each coin spent (a P2WPKH input is 68), at the fee rate plus a quarter, so the
    // pick is never short of what Wasabi's build asks. `need` is what the coins had to cover.
    static func pickCoins(from coins: [Coin], target: Int, sats: Int, feeRate: Double, onlyPrivate: Bool = false) -> (coins: [Coin], toxic: Bool, need: Int) {
        var inputs = 1
        while true {
            let need = sats + Int((feeRate * 1.25 * Double(80 + 70 * inputs)).rounded(.up))
            let pick = pickCoins(from: coins, target: target, need: need, onlyPrivate: onlyPrivate)
            if pick.coins.count <= inputs { return (pick.coins, pick.toxic, need) }
            inputs = pick.coins.count // more coins make a larger transaction: estimate again for that many
        }
    }

    // Own outputs of the same transaction with the same value as `coin`, itself included: what the wallet can count of
    // the coin's anonymity set without the full transaction (no Wasabi RPC returns one).
    static func ownEqualOutputs(of coin: Coin, among coins: [Coin]) -> [Coin] {
        coins.filter { $0.txid == coin.txid && $0.amount == coin.amount }.sorted { $0.index < $1.index }
    }

    static func qr(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    // bech32m witness v1 ("bc1p…", "tb1p…", "bcrt1p…"): Taproot; anything else Wasabi hands out is SegWit v0.
    static func isTaproot(_ address: String) -> Bool { address.lowercased().range(of: #"^(bc|tb|bcrt)1p"#, options: .regularExpression) != nil }
}

// An amount as it is typed, in BTC or sats. Switching the unit converts; keeping the digits would turn 1 BTC into 1 sat.
struct TypedAmount {
    enum Unit: String, CaseIterable {
        case btc = "BTC", sats

        func parse(_ text: String) -> Int? { self == .btc ? Bitcoin.sats(btc: text) : Int(text) }
        func text(_ sats: Int) -> String { self == .btc ? Bitcoin.btc(sats) : String(sats) }
    }

    var text = ""
    var unit = Unit.btc { didSet { if unit != oldValue { text = oldValue.parse(text).map(unit.text) ?? "" } } }

    var sats: Int? { unit.parse(text) }
    // Typed but not an amount ("1.2.3", nine decimals).
    var invalid: Bool { !text.trimmingCharacters(in: .whitespaces).isEmpty && (sats ?? 0) <= 0 }

    mutating func set(_ sats: Int) { text = unit.text(sats) } // in the unit on screen
}

extension String {
    func chunks(of size: Int) -> [String] {
        stride(from: 0, to: count, by: size).map { String(self[index(startIndex, offsetBy: $0)..<index(startIndex, offsetBy: $0 + size)]) }
    }
}

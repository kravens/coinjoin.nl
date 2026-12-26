#if DEBUG
import Foundation

extension Bitcoin {
    // Money logic gets one runnable check; it runs once at app launch in debug builds.
    static func selfCheck() {
        let paired = try? Server().paired("wasabi-remote://pair?host=100.101.102.103&port=37128&onion=\(String(repeating: "a", count: 56)).onion&key=KEY&user=wasabi&password=p%20%2B%26")
        assert(paired?.isAllowed == true && paired?.password == "p +&" && paired?.onionKey == "KEY" && paired?.transport == .tailscale)
        assert((try? Server().paired("wasabi-remote://pair?onion=x.onion&user=u&password=p"))?.transport == .onion)
        // Another computer's code keeps nothing of this one; the same onion's keeps what it leaves out.
        let old = Server(transport: .tailscale, host: "100.64.0.1", port: 1234, user: "a", password: "b", onion: "x.onion", onionKey: "OLD")
        let other = try? old.paired("wasabi-remote://pair?onion=y.onion&port=999999&user=u&password=p")
        assert(other?.host == "" && other?.onionKey == "" && other?.port == 37128)
        let same = try? old.paired("wasabi-remote://pair?onion=X.onion&host=&user=u&password=p")
        assert(same?.host == "100.64.0.1" && same?.onionKey == "OLD" && same?.port == 1234 && same?.password == "p")
        assert((try? old.paired("wasabi-remote://pair?onion=x.onion&user=&password=")) == nil)
        assert((try? Server().paired("bitcoin:bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4")) == nil && (try? Server().paired("wasabi-remote://pair?host=100.64.0.1")) == nil)
        assert(isTaproot("bc1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqzk5jj0") && !isTaproot("bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4"))
        assert(sats(btc: "0.001") == 100_000)
        let keys = [
            WalletKey(fullKeyPath: "84'/0'/0'/0/1", isInternal: false, keyState: 2, label: "Bob", address: "a"),
            WalletKey(fullKeyPath: "84'/0'/0'/0/2", isInternal: false, keyState: 0, label: "alice, Concert tickets", address: "b"),
            WalletKey(fullKeyPath: "84'/0'/0'/0/3", isInternal: false, keyState: 0, label: "", address: "c"),
            WalletKey(fullKeyPath: "84'/0'/0'/1/9", isInternal: true, keyState: 2, label: "Zed", address: "d"),
        ]
        assert(Labels.ranked(keys) == ["alice", "Concert tickets", "Bob", "Zed"])
        assert(Labels.suggestions(Labels.ranked(keys), typed: "c", chosen: ["Alice"]) == ["Concert tickets"])
        assert(Labels.waiting(keys).map(\.address) == ["b"])
        func coin(_ sats: Int, _ score: Double, tx: String = "", index: Int = 0, confirmed: Bool = true) -> Coin {
            Coin(txid: tx, index: index, amount: sats, anonymityScore: score, confirmed: confirmed, confirmations: nil, label: nil, address: "", excludedFromCoinjoin: false, spentBy: nil)
        }
        let wallet = [coin(500, 1), coin(300, 10), coin(200, 10), coin(100, 4), coin(900, 10, confirmed: false)]
        var pick = pickCoins(from: wallet, target: 10, need: 450)
        assert(pick.coins.map(\.amount) == [300, 200] && !pick.toxic) // private coins first, largest first, unconfirmed never
        pick = pickCoins(from: wallet, target: 10, need: 550)
        assert(pick.coins.map(\.amount) == [300, 200, 100] && !pick.toxic) // semi-private next, still no toxic merge
        pick = pickCoins(from: wallet, target: 10, need: 700)
        assert(pick.coins.map(\.amount) == [300, 200, 100, 500] && pick.toxic) // reaching a non-private coin flags the merge
        pick = pickCoins(from: wallet, target: 10, need: 700, onlyPrivate: true)
        assert(pick.coins.map(\.amount) == [300, 200] && !pick.toxic && pick.coins.reduce(0) { $0 + $1.amount } < 700) // short, never toxic
        // By fee rate: one coin of 100 000 pays 99 000 at 2 sat/vB (fee estimate 375), whatever the amount's size.
        let big = [Coin(txid: "f", index: 0, amount: 100_000, anonymityScore: 50, confirmed: true, confirmations: 6, label: nil, address: "", excludedFromCoinjoin: false, spentBy: nil),
                   Coin(txid: "f", index: 1, amount: 400, anonymityScore: 1, confirmed: true, confirmations: 6, label: nil, address: "", excludedFromCoinjoin: false, spentBy: nil)]
        let byRate = pickCoins(from: big, target: 10, sats: 99_000, feeRate: 2)
        assert(byRate.coins.count == 1 && !byRate.toxic && byRate.need == 99_375)
        assert(pickCoins(from: big, target: 10, sats: 99_900, feeRate: 2).coins.count == 2) // a second coin, and its own size counted
        let siblings = [coin(100, 5, tx: "a", index: 2), coin(100, 5, tx: "a", index: 0), coin(100, 5, tx: "b"), coin(200, 5, tx: "a", index: 1)]
        assert(ownEqualOutputs(of: siblings[0], among: siblings).map(\.index) == [0, 2]) // same tx and value only, in output order
        assert(Mirror.privacyPercentage([coin(100, 50)], target: 50) == 100)
        assert(Mirror.privacyPercentage([coin(100, 1)], target: 50) == 0)
        assert(Mirror.privacyPercentage([coin(100, 25.5)], target: 50) == 50) // semi-private counts partly, as in Wasabi
        assert(Mirror.privacyPercentage([coin(100, 50), coin(100, 1)], target: 50) == 50)
        assert(Server(host: "100.101.102.103").isTailscale && Server(host: "mac.example.ts.net").isTailscale)
        assert(!Server(host: "evil.example/.ts.net").isTailscale && !Server(host: "evil.example?.ts.net").isTailscale && !Server(host: "a@b.ts.net").isTailscale && !Server(host: ".ts.net").isTailscale)
        assert(!Server(host: "192.168.1.20").isTailscale && !Server(host: "100.128.0.1").isTailscale && !Server(host: "100.64.1").isTailscale)
        let onion = String(repeating: "a", count: 56) + ".onion"
        assert(Server(transport: .onion, onion: onion, onionKey: "KEY").isAllowed && Server(transport: .onion, onion: onion, onionKey: "x:descriptor:x25519:KEY\n").authLine == String(repeating: "a", count: 56) + ":descriptor:x25519:KEY")
        assert(!Server(transport: .onion, onion: "100.101.102.103").isAllowed && !Server(transport: .tailscale, host: onion).isAllowed) // .onion only over Tor, Tailscale only over Tailscale
        func tx(_ time: Int, round: Bool) -> HistoryItem {
            try! JSONDecoder().decode(HistoryItem.self, from: Data(#"{"datetime":\#(time),"height":"1","amount":-1,"tx":"\#(time)","islikelycoinjoin":\#(round)}"#.utf8))
        }
        let chains = HistoryItem.chains([tx(1, round: true), tx(5, round: true), tx(3, round: false), tx(4, round: true), tx(2, round: true), tx(6, round: false)])
        assert(chains.map { $0.map(\.tx) } == [["6"], ["5", "4"], ["3"], ["2", "1"]]) // newest first; a normal transaction splits a chain
        assert(feeChoices([2: 9, 3: 8, 6: 5, 12: 4, 144: 2, 1008: 1]) == [2, 6, 144])
        assert(feeChoices([2: 1]) == [2] && feeChoices([:]).isEmpty)
        assert(feeChoices([2: 3, 6: 3, 144: 1]) == [2, 144]) // same rate as a faster target: dropped
        assert(sats(btc: "1") == 100_000_000)
        assert(sats(btc: "0.00000001") == 1)
        assert(sats(btc: "99999999999") == nil) // above 21M BTC: rejected instead of overflowing
        assert(sats(btc: "0.1") == 10_000_000)
        assert(sats(btc: "21000000.00000001") == 2_100_000_000_000_001)
        assert(sats(btc: "0.000000001") == nil) // too many decimals
        assert(sats(btc: "abc") == nil && sats(btc: "") == nil && sats(btc: "1.2.3") == nil)
        assert((try? JSONDecoder().decode(FeeRates.self, from: Data(#"{"2": 1.064, "144": 0.5}"#.utf8))) == [2: 1.064, 144: 0.5]) // getfeerates' own shape
        var typed = TypedAmount(text: "0.001")
        typed.unit = .sats
        assert(typed.text == "100000" && typed.sats == 100_000)
        typed.unit = .sats
        assert(typed.text == "100000") // picking the same unit again converts nothing
        typed.unit = .btc
        assert(typed.text == "0.00100000" && !typed.invalid)
        typed.text = "1.2.3"
        assert(typed.invalid && !TypedAmount().invalid)
        typed.unit = .sats
        assert(typed.text.isEmpty) // nothing to convert: cleared rather than read as sats
        assert(Labels.merged(["Alice"], ["alice", "Bob", "bob"]) == ["Alice", "Bob"])
        assert(btc(123_456_789) == "1.23456789" && btc(-1) == "-0.00000001")

        func bytes(_ hex: String) -> [UInt8] { hex.chunks(of: 2).compactMap { UInt8($0, radix: 16) } }
        func fails(_ text: String, _ expected: ParseError, network: Network? = nil) -> Bool {
            do { _ = try parse(text, network: network); return false } catch { return error == expected }
        }
        func seg(_ s: String, _ hrp: String, _ version: Int, _ program: String) -> Bool {
            guard let d = segwit(s) else { return false }
            return d.hrp == hrp && d.version == version && d.program == bytes(program)
        }
        let v0 = "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4", v1 = "bc1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqzk5jj0"
        let v2 = "bc1zw508d6qejxtdg4y5r3zarvaryvaxxpcs", tb = "tb1qrp33g0q5c5txsp9arysrx4k6zdkfs4nce4xj0gdcccefvpysxf3q0sl5k7"
        let legacy = "1BvBMSEYstWetqTFn5Au4m4GFg7xJaNVN2"

        // BIP21 as this app writes and reads it.
        let uri = try? parse("BITCOIN:BC1QW508D6QEJXTDG4Y5R3ZARVARY0C5XW7KV8F3T4?amount=0.00123&label=Caf%C3%A9&foo=bar")
        assert(uri == Payment(address: v0, sats: 123_000, label: "Café", message: nil))
        assert((try? parse(" \(legacy) ")) == Payment(address: legacy, sats: nil, label: nil, message: nil))
        assert(fails("hello", .notBitcoin) && fails("", .notBitcoin))
        assert((try? parse(self.uri(address: v0, sats: 123_000))) == Payment(address: v0, sats: 123_000, label: nil, message: nil))

        // BIP 321 test vectors. The spec's own example addresses (175tWpb8K1S7NmH4Zx6rewF9WQrcZv245W and its bc1/tb1 strings) fail
        // their checksums, so the structure is checked with real addresses of the same types and the literal vector must fail.
        assert(fails("bitcoin:175tWpb8K1S7NmH4Zx6rewF9WQrcZv245W", .invalid))
        assert((try? parse("bitcoin:\(legacy)?label=Luke-Jr")) == Payment(address: legacy, sats: nil, label: "Luke-Jr", message: nil))
        assert((try? parse("bitcoin:\(legacy)?amount=20.3&label=Luke-Jr"))?.sats == 2_030_000_000)
        assert((try? parse("bitcoin:\(legacy)?amount=50&label=Luke-Jr&message=Donation%20for%20project%20xyz")) == Payment(address: legacy, sats: 5_000_000_000, label: "Luke-Jr", message: "Donation for project xyz"))
        assert((try? parse("bitcoin:\(legacy)?lightning=lnbc420bogusinvoice"))?.address == legacy) // the on-chain fallback is what gets paid
        assert((try? parse("bitcoin:\(legacy)?sp=sp1qsilentpayment"))?.address == legacy)
        assert(fails("bitcoin:?lightning=lnbc420bogusinvoice", .offChain(["lightning"])))
        assert(fails("bitcoin:?lno=lno1bogusoffer", .offChain(["lno"])))
        assert(fails("bitcoin:?lno=lno1bogusoffer&sp=sp1qsilentpayment", .offChain(["lno", "sp"])))
        assert(fails("bitcoin:?sp=sp1qsilentpayment", .offChain(["sp"])))
        assert(fails("bitcoin:\(legacy)?req-somethingyoudontunderstand=50&req-somethingelseyoudontget=999", .required("somethingyoudontunderstand")))
        assert((try? parse("bitcoin:\(legacy)?somethingyoudontunderstand=50&somethingelseyoudontget=999"))?.address == legacy)
        assert((try? parse("bitcoin:?bc=\(v0)&bc=\(v1)"))?.address == v0) // the first supported on-chain address
        assert((try? parse("BITCOIN:\(v0.uppercased())?BC=\(v1.uppercased())"))?.address == v0)
        assert((try? parse("BITCOIN:?BC=\(v0.uppercased())&BC=\(v1.uppercased())"))?.address == v0)
        assert((try? parse("bitcoin:?tb=\(tb)", network: .test))?.address == tb)
        assert(fails("bitcoin:?tb=\(tb)", .network(address: .test, wallet: .main), network: .main))
        assert(fails("bitcoin:\(legacy)?label=Luke-Jr&label=Matt", .duplicate("label")))
        assert(fails("bitcoin:\(legacy)?amount=42&amount=10", .duplicate("amount")))
        assert(fails("bitcoin:\(legacy)?amount=42&amount=42", .duplicate("amount")))
        assert(fails("bitcoin:\(legacy)?pop=callback%3a&req-pop=callback%3a", .required("pop")))
        assert(fails("bitcoin:?bc=\(tb)", .invalid)) // a testnet address under the bc key
        assert((try? parse("bitcoin:\(legacy)?pop=callback%3a"))?.address == legacy) // optional pop: paid, never contacted
        assert(fails("bitcoin:", .empty) && fails("bitcoin:?foo=bar", .empty))
        assert((try? parse("bitcoin:?bc=\(v2)&bc=\(v0)"))?.address == v0) // a future version is skipped for one Wasabi can pay
        assert(fails(v2, .unsupported(version: 2)) && fails("bitcoin:?bc=\(v2)", .unsupported(version: 2)))
        assert((try? parse("bitcoin:\(v0)?pj=https%3A%2F%2Fexample.com&pjos=0"))?.address == v0) // payjoin is optional; the plain address is paid
        assert(fails("bitcoin:\(legacy)?amount=50,000.00", .amount) && fails("bitcoin:\(legacy)?amount=-1", .amount) && fails("bitcoin:\(legacy)?amount=1e3", .amount))
        assert(fails("bitcoin:\(legacy)?amount=0.000000001", .amount) && fails("bitcoin:\(legacy)?amount=21000001", .amount) && fails("bitcoin:\(legacy)?amount=", .amount))
        assert((try? parse("bitcoin:\(legacy)?amount=.5"))?.sats == 50_000_000 && (try? parse("bitcoin:\(legacy)?amount=5."))?.sats == 500_000_000)

        // BIP173 / BIP350 segwit address vectors.
        assert(seg("BC1QW508D6QEJXTDG4Y5R3ZARVARY0C5XW7KV8F3T4", "bc", 0, "751e76e8199196d454941c45d1b3a323f1433bd6"))
        assert(seg(tb, "tb", 0, "1863143c14c5166804bd19203356da136c985678cd4d27a1b8c6329604903262"))
        assert(seg("bc1pw508d6qejxtdg4y5r3zarvary0c5xw7kw508d6qejxtdg4y5r3zarvary0c5xw7kt5nd6y", "bc", 1, "751e76e8199196d454941c45d1b3a323f1433bd6751e76e8199196d454941c45d1b3a323f1433bd6"))
        assert(seg("BC1SW50QGDZ25J", "bc", 16, "751e"))
        assert(seg(v2, "bc", 2, "751e76e8199196d454941c45d1b3a323"))
        assert(seg("tb1qqqqqp399et2xygdj5xreqhjjvcmzhxw4aywxecjdzew6hylgvsesrxh6hy", "tb", 0, "000000c4a5cad46221b2a187905e5266362b99d5e91c6ce24d165dab93e86433"))
        assert(seg("tb1pqqqqp399et2xygdj5xreqhjjvcmzhxw4aywxecjdzew6hylgvsesf3hn0c", "tb", 1, "000000c4a5cad46221b2a187905e5266362b99d5e91c6ce24d165dab93e86433"))
        assert(seg(v1, "bc", 1, "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"))
        for bad in [
            "tc1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vq5zuyut", // human-readable part
            "bc1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqh2y7hd", // bech32 for v1
            "tb1z0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqglt7rf",
            "BC1S0XLXVLHEMJA6C4DQV22UAPCTQUPFHLXM9H8Z3K2E72Q4K9HCZ7VQ54WELL",
            "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kemeawh", // bech32m for v0
            "tb1q0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vq24jc47",
            "bc1p38j9r5y49hruaue7wxjce0updqjuyyx0kh56v8s25huc6995vvpql3jow4", // character in checksum
            "BC130XLXVLHEMJA6C4DQV22UAPCTQUPFHLXM9H8Z3K2E72Q4K9HCZ7VQ7ZWS8R", // witness version 17
            "bc1pw5dgrnzv", // 1-byte program
            "bc1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7v8n0nx0muaewav253zgeav", // 41-byte program
            "BC1QR508D6QEJXTDG4Y5R3ZARVARYV98GJ9P", // v0 with a program that is neither 20 nor 32 bytes
            "tb1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vq47Zagq", // upper and lower case together
            "bc1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7v07qwwzcrf", // zero padding of more than 4 bits
            "tb1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vpggkg4j", // non-zero padding
            "bc1gmk9yu", // empty data
            "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t5", // BIP173: checksum
            "bc1rw5uspcuh", "bc10w508d6qejxtdg4y5r3zarvary0c5xw7kw508d6qejxtdg4y5r3zarvary0c5xw7kw5rljs90", // BIP173: program length
        ] { assert(segwit(bad) == nil, bad) }
        // Raw bech32 and bech32m strings from the same specs.
        for good in ["A12UEL5L", "a12uel5l", "abcdef1qpzry9x8gf2tvdw0s3jn54khce6mua7lmqqqxw", "split1checkupstagehandshakeupstreamerranterredcaperred2y9e3w", "?1ezyfcl",
                     "an83characterlonghumanreadablepartthatcontainsthenumber1andtheexcludedcharactersbio1tt5tgs"] { assert(bech32(good)?.m == false, good) }
        for good in ["A1LQFN3A", "a1lqfn3a", "abcdef1l7aum6echk45nj3s0wdvt2fg8x9yrzpqzd3ryx", "split1checkupstagehandshakeupstreamerranterredcaperredlc445v", "?1v759aa",
                     "an83characterlonghumanreadablepartthatcontainsthetheexcludedcharactersbioandnumber11sg7hg6"] { assert(bech32(good)?.m == true, good) }
        for bad in ["\u{20}1nwldj5", "\u{7F}1axkwrx", "\u{80}1eym55h", "an84characterslonghumanreadablepartthatcontainsthenumber1andtheexcludedcharactersbio1569pvx",
                    "pzry9x0s0muk", "1pzry9x0s0muk", "x1b4n0q5v", "li1dgmt3", "de1lg7wt\u{FF}", "A1G7SGD8", "10a06t8", "1qzzfhee",
                    "qyrz8wqd2c9m", "1qyrz8wqd2c9m", "y1b0jsk6g", "lt1igcx5c0", "in1muywd", "mm1crxm3i", "au1s5cgom", "M1VUXWEZ", "16plkw9", "1p2gdwpf"] { assert(bech32(bad) == nil, bad) }

        // base58check: double SHA-256 over version byte and hash; one wrong character fails. Test bytes serve signet and regtest too.
        assert(isAddress(legacy) && isAddress("3J98t1WpEZ73CNmQviecrnyiWrnqRhWNLy") && isAddress("1111111111111111111114oLvT2"))
        assert(isAddress("mipcBbFg9gMiCh81Kj8tqqdgoZub1ZJRfn", network: .test) && isAddress("2MzQwSSnBHWHqSAqtTVQ6v47XtaisrJa1Vc", network: .regtest))
        assert(fails("1BvBMSEYstWetqTFn5Au4m4GFg7xJaNVN3", .invalid) && fails("3J98t1WpEZ73CNmQviecrnyiWrnqRhWNLz", .invalid))
        assert(fails(legacy, .network(address: .main, wallet: .test), network: .test))
        assert(fails("mipcBbFg9gMiCh81Kj8tqqdgoZub1ZJRfn", .network(address: .test, wallet: .main), network: .main))
        assert(fails(tb, .network(address: .test, wallet: .regtest), network: .regtest)) // bech32 names its chain
        let bcrt = "bcrt1qw508d6qejxtdg4y5r3zarvary0c5xw7kygt080"
        assert(isAddress(bcrt, network: .regtest) && fails(bcrt, .network(address: .regtest, wallet: .main), network: .main))
        assert(Network(wasabi: "Main") == .main && Network(wasabi: "TestNet4") == .test && Network(wasabi: "Signet") == .test && Network(wasabi: "RegTest") == .regtest)
        assert((try? address("BC1QW508D6QEJXTDG4Y5R3ZARVARY0C5XW7KV8F3T4")) == v0) // bech32 is sent lower-case
        assert(fails(v0 + "x", .invalid) && fails("bc1", .invalid))

        // 1-in 2-out legacy tx skeleton: input 00..01:0, outputs 1000 + 2000 sats, empty scripts.
        let tx = "01000000" + "01" + String(repeating: "00", count: 31) + "01" + "00000000" + "00" + "ffffffff"
            + "02" + "e803000000000000" + "00" + "d007000000000000" + "00" + "00000000"
        let parsed = inspect(hex: tx)
        assert(parsed?.outputs == 3000 && parsed?.inputs == ["01" + String(repeating: "00", count: 31) + ":0"])
        assert(inspect(hex: "0100") == nil)
    }
}
#endif

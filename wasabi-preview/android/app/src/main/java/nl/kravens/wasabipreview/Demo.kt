package nl.kravens.wasabipreview

import java.security.MessageDigest
import java.time.Instant

// The demo wallet's made-up data; Mirror.loadDemo puts it on screen. Daily is a spending wallet halfway through its
// coinjoins; Savings holds a few coins, all private already. Modest on purpose: a decoy worth thousands would make its
// holder a target (Daily is about US$ 460, Savings about US$ 1,100 at the demo rate). Addresses are public test vectors,
// txids are hashes of a counter; nothing here belongs to a real wallet.
class DemoWallet(wanted: String) {
    private val savings = wanted == "Savings"
    val name = if (savings) "Savings" else "Daily"

    private fun txid(i: Int) = MessageDigest.getInstance("SHA-256").digest("wasabi-preview-demo-$name-$i".toByteArray()).joinToString("") { "%02x".format(it) }

    val coins = (if (savings) listOf(
        Triple(524_288L, 52.0, null), Triple(262_144L, 47.0, null), Triple(262_144L, 38.0, null), Triple(131_072L, 33.0, null),
    ) else listOf(
        Triple(131_072L, 34.0, null), Triple(65_536L, 21.0, null), Triple(65_536L, 27.0, null), Triple(32_768L, 12.0, null),
        Triple(32_768L, 15.0, null), Triple(50_000L, 6.0, "Bitcoin meetup refund"), Triple(91_856L, 1.0, "Sold a concert ticket"),
        Triple(18_118L, 1.0, "Coffee change"),
    )).mapIndexed { i, (sats, score, label) -> Coin(txid(i), i % 3, sats, score, i != 7, if (i == 7) 0 else 6 + 17 * i, label, ADDRESS) }

    val info = WalletInfo(true, coins.sumOf { it.amount }, if (savings) "Idle" else "In progress", 10, false, false, null, null)

    val history = (if (savings) listOf(
        Triple(-200_000L, "To Daily", false), Triple(-1_312L, "", true), Triple(-1_208L, "", true), Triple(-1_544L, "", true),
        Triple(600_000L, "Year-end bonus", false), Triple(-1_190L, "", true), Triple(781_000L, "Sold the old bike", false),
    ) else listOf(
        Triple(-21_500L, "Groceries", false), Triple(-1_237L, "", true), Triple(-988L, "", true), Triple(-1_412L, "", true),
        Triple(91_856L, "Sold a concert ticket", false), Triple(-64_000L, "Dinner with friends", false), Triple(50_000L, "Bitcoin meetup refund", false),
        Triple(-15_000L, "Coffee at the corner bar", false), Triple(200_000L, "From savings", false), Triple(-1_105L, "", true),
    )).mapIndexed { i, (sats, label, round) ->
        val height = if (i == 0 && !savings) "Mempool" else (921_337 - 9 * i).toString()
        HistoryItem(Instant.ofEpochSecond(1_792_000_000L - i * if (savings) 604_800L else 61_200L), height, sats, label, txid(100 + i), round)
    }

    // What each payment spent: one earlier coin per send, a standard denomination with room for change and fee.
    val spent = history.withIndex().filter { (_, item) -> item.amount < 0 && !item.islikelycoinjoin }.map { (i, item) ->
        Coin(txid(200 + i), 0, java.lang.Long.highestOneBit(-item.amount + 1_000) * 2, 1.0, true, 100 + 9 * i, null, ADDRESS, spentBy = item.tx)
    }

    companion object {
        const val ADDRESS = "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4" // BIP173 test vector
        const val TAPROOT = "bc1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqzk5jj0" // BIP350 test vector
        const val TXID = "4a5e1e4baab89f3a32518a88c31bc87f618f76673e2cc77ab2127b7afdeda33b"
        val SERVER = Server(host = "100.64.0.1", user = "demo", password = "demo")
        val NAMES = listOf("Daily", "Savings")
        val FEES = mapOf(2 to 3.1, 6 to 1.6, 144 to 1.0)
        val STATUS = Status("Running", "921337", 0, "Main", 95000.0, 8)

        // Made-up labels like the history's, and two addresses awaiting payment (BIP350 and BIP173 test vectors, which no
        // demo coin uses, so they never show as paid).
        val KEYS = listOf(
            WalletKey("84'/0'/0'/0/3", false, 2, "Bitcoin meetup refund", ADDRESS),
            WalletKey("84'/0'/0'/0/4", false, 2, "Sold a concert ticket", ADDRESS),
            WalletKey("84'/0'/0'/0/5", false, 2, "Alice", ADDRESS),
            WalletKey("84'/0'/0'/0/6", false, 0, "Bob, bike repair", "bc1qrp33g0q5c5txsp9arysrx4k6zdkfs4nce4xj0gdcccefvpysxf3qccfmv3"),
            WalletKey("86'/0'/0'/0/7", false, 0, "Alice, concert tickets", TAPROOT),
        )
    }
}

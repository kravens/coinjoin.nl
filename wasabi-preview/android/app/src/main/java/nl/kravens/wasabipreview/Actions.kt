package nl.kravens.wasabipreview

import android.app.Activity
import android.content.ClipboardManager
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_STRONG
import android.hardware.biometrics.BiometricManager.Authenticators.DEVICE_CREDENTIAL
import android.hardware.biometrics.BiometricPrompt
import android.os.CancellationSignal
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import java.util.UUID
import kotlin.coroutines.resume
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import org.json.JSONArray

@Composable
fun Field(value: String, onChange: (String) -> Unit, placeholder: String, modifier: Modifier = Modifier, keyboard: KeyboardType = KeyboardType.Text, mono: Boolean = false, singleLine: Boolean = true, big: Boolean = false, secret: Boolean = false,
          imeAction: ImeAction = ImeAction.Default, onIme: (() -> Unit)? = null) {
    TextField(
        value, onChange, modifier.fillMaxWidth(), placeholder = { Text(placeholder) }, singleLine = singleLine,
        textStyle = (if (big) MaterialTheme.typography.headlineSmall.copy(fontWeight = FontWeight.Medium) else MaterialTheme.typography.bodyLarge).copy(fontFamily = if (mono) FontFamily.Monospace else null),
        visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
        keyboardOptions = KeyboardOptions(keyboardType = if (secret) KeyboardType.Password else keyboard, autoCorrectEnabled = false, imeAction = imeAction),
        keyboardActions = KeyboardActions(onAny = { onIme?.invoke() ?: defaultKeyboardAction(imeAction) }),
        colors = TextFieldDefaults.colors(focusedContainerColor = Color.Transparent, unfocusedContainerColor = Color.Transparent, disabledContainerColor = Color.Transparent,
            focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent),
    )
}

@Composable
fun UnitPicker(amount: TypedAmount, onChange: (TypedAmount) -> Unit) {
    Segmented(AmountUnit.entries.map { it to it.label }, amount.unit, Modifier.width(140.dp)) { onChange(amount.converted(it)) }
}

@Composable
fun Warning(text: String) {
    Row(Modifier.padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(WasabiIcon.warning, 14.dp, Wasabi.error); Spacer(Modifier.width(6.dp)); Text(text, color = Wasabi.error, style = MaterialTheme.typography.bodySmall)
    }
}

fun Context.activity(): Activity? = this as? Activity ?: (this as? ContextWrapper)?.baseContext?.activity()

fun share(context: Context, text: String) {
    context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text), null))
}

// Receive as bitcoin.design's payment request: who is paying and an optional amount first, then one big QR with copy and share.
@Composable
fun ReceiveScreen(mirror: Mirror, nav: Nav) {
    val context = LocalContext.current
    val taproot = remember { context.getSharedPreferences("app", Context.MODE_PRIVATE).getBoolean("taproot", true) } // Settings › Sending and receiving
    val demo = mirror.screen == "receiveAddress"
    val paidDemo = mirror.screen == "receivePaid" // the demo coins sit on this address, so its request shows "Payment received"
    var label by remember { mutableStateOf("") } // what is being typed; a comma or Enter turns it into a chip
    // Labels chosen so far; Wasabi stores them as one comma-separated set.
    var chips by remember { mutableStateOf(if (demo) listOf("Alice", "concert tickets") else if (paidDemo) listOf("Bitcoin meetup refund") else emptyList()) }
    var keys by remember { mutableStateOf(emptyList<WalletKey>()) } // listkeys: earlier labels and addresses awaiting payment
    LaunchedEffect(Unit) { keys = mirror.loadKeys() }
    var amount by remember { mutableStateOf(TypedAmount(if (demo) "0.001" else "")) }
    var address by remember { mutableStateOf<String?>(if (demo) DemoWallet.TAPROOT else if (paidDemo) DemoWallet.ADDRESS else null) }
    val sats = amount.sats
    val labels = chips + Labels.split(label)
    fun commit() {
        chips = Labels.merged(chips, Labels.split(label))
        label = ""
    }

    val shown = address
    if (shown == null) {
        Screen("Receive", onBack = null, onClose = nav::close, bottom = {
            PrimaryAction("Create address", WasabiIcon.receive, labels.isNotEmpty() && !amount.invalid && !mirror.busy) {
                commit()
                val full = chips.joinToString(", ")
                val wallet = mirror.wallet
                // sabi.py: getnewaddress [label, taproot]; Wasabi refuses an empty label.
                mirror.perform("New address") { address = mirror.rpc.obj("getnewaddress", jsonArray(full, taproot), wallet).getString("address"); null }
            }
        }) { padding ->
            Sections(padding) {
                item {
                    Section(footer = "Only you see the label: Wasabi keeps it so you know later where the coins came from. Separate people or reasons with a comma. Leave the amount empty and the sender fills it in.") {
                        WalletGate(mirror) {
                            Column {
                                val p = LocalPalette.current
                                if (chips.isNotEmpty()) Row(Modifier.horizontalScroll(rememberScrollState()).padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    for (chip in chips) Button(
                                        { chips -= chip }, Modifier.semantics { contentDescription = "$chip, remove" },
                                        shape = CircleShape, contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp),
                                        colors = ButtonDefaults.buttonColors(containerColor = p.accent.copy(alpha = 0.85f), contentColor = Color.White),
                                    ) { Text(chip); Spacer(Modifier.width(4.dp)); Glyph(Glyph.CLOSE, 9.dp, Color.White) }
                                }
                                Field(label, { label = it; if (',' in it) commit() }, if (chips.isEmpty()) "Who is paying you" else "Add another label",
                                    imeAction = ImeAction.Next, onIme = { commit() })
                                val suggestions = Labels.suggestions(Labels.ranked(keys), label, labels)
                                // Earlier labels, like desktop Wasabi's suggestions: tap one to add it.
                                if (suggestions.isNotEmpty()) Row(Modifier.horizontalScroll(rememberScrollState()).padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    for (s in suggestions) TintedButton({ label = ""; chips += s }, contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp)) { Text(s) }
                                }
                                Divider()
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Field(amount.text, { amount = amount.copy(text = it) }, "Amount (optional)", Modifier.weight(1f), KeyboardType.Decimal)
                                    UnitPicker(amount) { amount = it }
                                }
                                if (sats != null) mirror.usd(sats)?.let { Secondary(it, Modifier.padding(bottom = 8.dp).frosted(mirror.discreet)) }
                                if (amount.invalid) Warning("Not an amount") // said, because the request would silently carry no amount
                            }
                        }
                    }
                }
                val waiting = Labels.waiting(keys)
                if (waiting.isNotEmpty()) item {
                    Section("Waiting for payment", "Addresses you handed out that have not been paid yet. Tap one to show it again.") {
                        waiting.forEachIndexed { i, key ->
                            if (i > 0) Divider()
                            // Show this address again instead of handing out a new one to someone who has not paid yet.
                            Column(Modifier.fillMaxWidth().clickable { chips = Labels.merged(emptyList(), key.labels); label = ""; amount = amount.copy(text = ""); address = key.address }.padding(vertical = 10.dp)) {
                                Text(key.labels.joinToString(", "), maxLines = 1, overflow = TextOverflow.Ellipsis)
                                Text(mirror.mask(key.address), Modifier.frosted(mirror.discreet), fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall,
                                    color = LocalPalette.current.secondary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                            }
                        }
                    }
                }
            }
        }
    } else {
        val uri = Bitcoin.uri(shown, sats)
        // bitcoin.design: brighten the screen while a QR is shown so it scans first time.
        DisposableEffect(Unit) {
            val window = context.activity()?.window
            val before = window?.attributes?.screenBrightness
            window?.attributes = window.attributes.apply { screenBrightness = 1f }
            onDispose { if (before != null) window.attributes = window.attributes.apply { screenBrightness = before } }
        }
        Screen("Payment request", onBack = null, onClose = nav::close, bottom = {
            // Done also arms the coinjoin for Balanced and More private; autoCoinjoin is quiet and does nothing for Lower fees.
            PrimaryAction("Done", WasabiIcon.check) { mirror.scope.launch { mirror.autoCoinjoin() }; nav.home() }
        }) { padding ->
            // The refresh loop keeps running under this screen, so a coin on this address shows up here within seconds.
            val paid = mirror.coins.filter { it.address == shown }
            Sections(padding) {
                if (paid.isNotEmpty()) item {
                    Row(Modifier.fillMaxWidth().glass(LocalPalette.current, RoundedCornerShape(15.dp)).padding(14.dp).semantics(mergeDescendants = true) {}, verticalAlignment = Alignment.CenterVertically) {
                        Icon(WasabiIcon.check, 26.dp, LocalPalette.current.accent)
                        Spacer(Modifier.width(12.dp))
                        Column {
                            Text("Payment received", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                            Amount(paid.sumOf { it.amount }, mirror, Modifier.frosted(mirror.discreet))
                            Secondary(if (paid.all { it.confirmed }) "Confirmed" else "Pending, waiting for a block")
                        }
                    }
                }
                item {
                    Tile(centered = true) {
                        val qr = remember(uri) { Bitcoin.qr(uri).asImageBitmap() }
                        // Wasabi draws the QR on a white card; keep it scannable in dark mode and under discreet frosting.
                        Image(qr, "QR code of the payment request", Modifier.widthIn(max = 260.dp).fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Color.White).padding(12.dp).frosted(mirror.discreet), filterQuality = FilterQuality.None)
                        Text(mirror.spaced(shown), Modifier.frosted(mirror.discreet), fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall, textAlign = TextAlign.Center) // Copy and Share give it whole
                        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            CopyButton(uri)
                            TintedButton({ share(context, uri) }) { Icon(WasabiIcon.share, 16.dp, LocalPalette.current.accent); Spacer(Modifier.width(6.dp)); Text("Share", color = LocalPalette.current.accent) }
                        }
                    }
                }
                item {
                    Tile("Request") {
                        InfoRow("From", chips.joinToString(", "))
                        if (sats != null && sats > 0) LabeledRow("Amount") { Amount(sats, mirror, Modifier.frosted(mirror.discreet)) }
                        // From the address itself: a reopened one keeps the type it was made with, whatever Settings says now.
                        InfoRow("Address type", if (Bitcoin.isTaproot(shown)) "Taproot" else "SegWit")
                    }
                }
                item { Secondary("Each address is used once. Create a new one for the next payment.", Modifier.fillMaxWidth(), align = TextAlign.Center) }
            }
        }
    }
}

enum class SendStep { TO, AMOUNT, FEE, REVIEW, SUCCESS }

// What Confirm is asked about, and what it then does.
class Review(
    val address: String, val sats: Long, val fee: Long?, val inputs: Int, val toxic: Boolean, val inCoinjoin: Boolean, val onlyPrivate: Boolean,
    val sendAll: Boolean = false, // the mining fee comes out of the amount
    val send: suspend (String) -> String?,
) { val id: UUID = UUID.randomUUID() }

// How to pay: a private payment, a rate of one's own, or Wasabi's estimate for a number of blocks.
sealed interface Fee {
    data object InCoinjoin : Fee
    data object Custom : Fee
    data class Blocks(val target: Int) : Fee
}

// The Send flow's state and what it asks Wasabi, from the first step to Done; the same model as on iOS. `payment` comes
// from a scan or a bitcoin: link.
class SendModel(private val mirror: Mirror, payment: Bitcoin.Payment?) {
    var address by mutableStateOf("")
    var amount by mutableStateOf(TypedAmount())
    var label by mutableStateOf("")
    var fee by mutableStateOf(if (mirror.info?.deviceSigns != true) Fee.InCoinjoin else Fee.Blocks(6)) // a private payment is the mobile default
    var customRate by mutableIntStateOf(1)
    var review by mutableStateOf<Review?>(null)
    var sent by mutableStateOf<String?>(null) // txid, or the payment id when paid in coinjoin

    init {
        payment?.let(::apply)
        if (mirror.screen in setOf("sendReview", "sendSuccess")) {
            review = Review(DemoWallet.ADDRESS, 150_000, 1_234, 2, true, false, false) { null }
            fee = Fee.Blocks(6)
            if (mirror.screen == "sendSuccess") sent = DemoWallet.TXID
        }
    }

    // A private payment (payincoinjoin) is the default. Not for a device-signed wallet, whose rounds need the device
    // (payincoinjoin refuses), and not for Send all: a round cannot pay out the whole balance.
    val privateAllowed get() = mirror.info?.deviceSigns != true && !sendAll
    val inCoinjoin get() = fee == Fee.InCoinjoin && privateAllowed
    val onlyPrivate get() = mirror.privacyStop == PrivacyStop.PRIVATE // regular transactions only
    val spendable get() = mirror.coins.filter { it.confirmed && (!onlyPrivate || it.anonymityScore >= mirror.target) }
    val available get() = spendable.sumOf { it.amount }
    val confirmed get() = mirror.coins.filter { it.confirmed }.sumOf { it.amount }
    val notYetPrivate get() = confirmed - available
    val feeTargets get() = Bitcoin.feeChoices(mirror.fees)
    // Only a send-all pays its fee out of the amount; anything less leaves room for the fee on top.
    val sendAll get() = amount.sats == available
    // A round can draw on any confirmed coin; a regular transaction only on what the privacy setting lets it spend.
    val amountValid get() = amount.sats.let { it != null && it > 0 && it <= (if (inCoinjoin) confirmed else available) }

    // Checksums, address type and the wallet's network; null while the field is empty or fine.
    val addressError: String?
        get() = if (address.isEmpty()) null else try { Bitcoin.parse(address, mirror.network); null } catch (e: Bitcoin.ParseError) { e.message }

    // A regular transaction needs a rate: a target Wasabi has an estimate for, or the custom one.
    val feeUsable: Boolean
        get() = when (val fee = fee) {
            Fee.InCoinjoin -> privateAllowed
            Fee.Custom -> true
            is Fee.Blocks -> fee.target in feeTargets
        }

    // A fee choice the screen still offers, else about an hour.
    fun keepFeeUsable(customFee: Boolean) {
        if (feeUsable && (fee != Fee.Custom || customFee)) return
        feeTargets.minByOrNull { Math.abs(it - 6) }?.let { fee = Fee.Blocks(it) }
    }

    // A scanned or pasted payment: a link fills amount and label too, a bare address just the address.
    fun apply(payment: Bitcoin.Payment) {
        address = payment.address
        payment.sats?.takeIf { it > 0 }?.let { amount = TypedAmount(Bitcoin.btc(it)) }
        val l = payment.label ?: payment.message
        if (l != null && label.isEmpty()) label = l
    }

    // Pasted text that does not parse lands in the field as it is, so the inline message can say what is wrong with it.
    fun paste(text: String) {
        try { apply(Bitcoin.parse(text, mirror.network)) } catch (e: Bitcoin.ParseError) { address = text.trim() }
    }

    // Fills in `review`. The link and the wallet are the ones of this moment: whatever a refresh or the decoy puts on screen
    // before Wasabi has answered, the payment is finished on the wallet it was reviewed for.
    fun prepare() {
        val sats = amount.sats ?: return
        val wallet = mirror.wallet ?: return
        if (inCoinjoin) review = privatePayment(sats, mirror.rpc, wallet) else buildTransaction(sats, mirror.rpc, wallet)
    }

    // Wasabi PayInCoinJoin(address, amount, password); the passphrase is re-checked at the call. A queued payment
    // only goes out while the wallet is in coinjoin and Wasabi does not start one for it, so this does, like the
    // desktop's Play; stopWhenAllMixed follows the privacy setting and PlebStop is overridden for the payment's sake.
    private fun privatePayment(sats: Long, rpc: WasabiRpc, wallet: String): Review {
        val address = address
        return Review(address, sats, null, 0, false, true, false) { pw ->
            val stop = mirror.privacyStop
            val running = mirror.info?.coinjoining == true
            sent = try {
                rpc.string("payincoinjoin", jsonArray(address, sats, pw), wallet)
            } catch (e: Exception) {
                if (!RpcError.isTransport(e)) throw e
                // Wasabi may have queued it before the link dropped, and a second Confirm would queue it twice.
                throw RpcError("The connection dropped before Wasabi answered (${e.message}). The payment may be queued already: look at the Privacy screen before you confirm again.")
            }
            if (running) return@Review null
            try {
                rpc.call("startcoinjoin", jsonArray(pw, stop != PrivacyStop.PRIVATE, true), wallet)
                if (stop == PrivacyStop.CHEAP) mirror.setStopAfterPayments(true, wallet)
                null
            } catch (e: Exception) {
                "The payment is queued, but coinjoin did not start (${e.message}). Start it from the Privacy screen."
            }
        }
    }

    private fun buildTransaction(sats: Long, rpc: WasabiRpc, wallet: String) {
        val address = address; val label = label; val onlyPrivate = onlyPrivate; val sendAll = sendAll
        val (rateName, rateValue, satPerVByte) = when (val fee = fee) {
            Fee.Custom -> Triple("feeRate", customRate, customRate.toDouble())
            is Fee.Blocks -> Triple("feeTarget", fee.target, mirror.fees[fee.target] ?: 10.0)
            Fee.InCoinjoin -> return // no rate chosen; feeUsable keeps the button off
        }
        // Send all pays its fee out of the amount, so the coins only have to cover the amount itself.
        val (pick, need) = if (sendAll) Bitcoin.pickCoins(mirror.coins, mirror.target, sats, onlyPrivate) to sats
            else Bitcoin.pickCoins(mirror.coins, mirror.target, sats, satPerVByte, onlyPrivate)
        if (onlyPrivate && pick.coins.sumOf { it.amount } < need) {
            // Said here rather than as Wasabi's "insufficient funds": the private coins cover the amount but not the fee too.
            mirror.notice = "Your private coins cover the amount but not the mining fee as well. Send a little less, wait until more coins are private (${mirror.btc(notYetPrivate)} is on its way), or choose Balanced."
            return
        }
        // sabi.py do_send(): named params; coins as {transactionid, index} (OutPointAsTxoRefJsonConverter is case-insensitive).
        val payments = JSONArray().put(jsonObject("sendto" to address, "amount" to sats, "label" to label, "subtractFee" to sendAll))
        val coins = JSONArray(pick.coins.map { jsonObject("transactionid" to it.txid, "index" to it.index) })
        // `build` signs the transaction; its hex gives the exact fee, and is what Confirm broadcasts.
        mirror.perform("Build transaction") { pw ->
            val hex = rpc.string("build", jsonObject("payments" to payments, "coins" to coins, "password" to pw, rateName to rateValue), wallet)
            val parsed = Bitcoin.inspect(hex)
            val byId = pick.coins.associate { it.id to it.amount }
            val inputs = parsed?.inputs?.mapNotNull { byId[it] }
            val fee = if (inputs != null && inputs.size == parsed.inputs.size) inputs.sum() - parsed.outputs else null
            review = Review(address, sats, fee, parsed?.inputs?.size ?: pick.coins.size, pick.toxic, false, onlyPrivate, sendAll) {
                // The transaction on the Review screen itself, already signed. Wasabi's `send` would build a new one,
                // whose fee can differ when the estimates moved; sending this one twice is still one payment.
                sent = rpc.obj("broadcast", jsonArray(hex)).getString("txid")
                null
            }
            null
        }
    }
}

// Send as bitcoin.design's step-by-step flow: where to, how much, how to pay, then review, the lock screen and success.
@Composable
fun SendScreen(mirror: Mirror, nav: Nav, model: SendModel, step: SendStep) {
    val context = LocalContext.current
    val customFee = remember { context.getSharedPreferences("app", Context.MODE_PRIVATE).getBoolean("customFee", false) } // Settings › Sending and receiving
    LaunchedEffect(model.feeTargets, model.privateAllowed) { model.keepFeeUsable(customFee) }
    // Move on when the build step produced a review, and when the payment went out (a passphrase retry included).
    // Back from Review shows this step anew, with the review it came from still there: only a newer one moves on.
    val seen = remember { model.review?.id }
    LaunchedEffect(model.review?.id) { if (model.review != null && model.review?.id != seen && step == SendStep.FEE) nav.push(Route.Send(SendStep.REVIEW)) }
    LaunchedEffect(model.sent) { if (model.sent != null && step == SendStep.REVIEW) nav.push(Route.Send(SendStep.SUCCESS)) }
    when (step) {
        SendStep.TO -> SendTo(mirror, nav, model)
        SendStep.AMOUNT -> SendAmount(mirror, nav, model)
        SendStep.FEE -> SendFee(mirror, nav, model, customFee)
        SendStep.REVIEW -> model.review?.let { ReviewStep(mirror, nav, it) }
        SendStep.SUCCESS -> SendSuccess(mirror, nav, model)
    }
}

// Step 1: where to. Scanning is the primary way in, as the guide suggests; paste and typing are right there too.
@Composable
private fun SendTo(mirror: Mirror, nav: Nav, model: SendModel) {
    val context = LocalContext.current
    var scanning by remember { mutableStateOf(false) }
    if (scanning) {
        ScannerScreen(mirror.network, onClose = { scanning = false }) { model.apply(it); scanning = false }
        return
    }
    Screen("Send", onBack = null, onClose = nav::close, bottom = {
        PrimaryAction("Continue", enabled = model.address.isNotEmpty() && model.addressError == null) {
            model.paste(model.address) // typed or pasted by the keyboard: a link fills the amount too, and an address goes on as Bitcoin.address wrote it
            nav.push(Route.Send(SendStep.AMOUNT))
        }
    }) { padding ->
        Sections(padding) {
            item {
                Section("To") {
                    WalletGate(mirror) {
                        Column {
                            Row(Modifier.padding(vertical = 10.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                Button({ scanning = true }, Modifier.weight(1f).height(48.dp), colors = ButtonDefaults.buttonColors(containerColor = LocalPalette.current.accent)) {
                                    Icon(WasabiIcon.qr, 18.dp, Color.White); Spacer(Modifier.width(8.dp)); Text("Scan QR", color = Color.White)
                                }
                                TintedButton({
                                    val clip = (context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).primaryClip
                                    model.paste(clip?.getItemAt(0)?.coerceToText(context)?.toString() ?: "")
                                }, Modifier.weight(1f).height(48.dp)) {
                                    Icon(WasabiIcon.paste, 18.dp, LocalPalette.current.accent); Spacer(Modifier.width(8.dp)); Text("Paste", color = LocalPalette.current.accent)
                                }
                            }
                            Field(model.address, { model.address = it }, "Address or bitcoin: link", mono = true, singleLine = false)
                            model.addressError?.let { Warning(it) }
                        }
                    }
                }
            }
            item { Section("Label", "Stored with the transaction so the history keeps its meaning.") { Field(model.label, { model.label = it }, "Who are you paying") } }
        }
    }
}

// Step 2: how much, in BTC or sats with the fiat value underneath; switching units converts instead of clearing.
@Composable
private fun SendAmount(mirror: Mirror, nav: Nav, model: SendModel) {
    val footer = when {
        model.inCoinjoin -> "Available: ${mirror.btc(model.confirmed)} in confirmed coins"
        model.onlyPrivate -> "Private and ready: ${mirror.btc(model.available)} in ${model.spendable.size} coins." + if (model.notYetPrivate > 0) " Another ${mirror.btc(model.notYetPrivate)} is still being made private." else ""
        else -> "Available: ${mirror.btc(model.available)} in ${model.spendable.size} confirmed coins"
    }
    Screen("Amount", onBack = nav::back, onClose = nav::close, bottom = {
        PrimaryAction("Continue", enabled = model.amountValid && !mirror.busy) { nav.push(Route.Send(SendStep.FEE)) }
    }) { padding ->
        Sections(padding) {
            item {
                Section(footer = footer) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Field(model.amount.text, { model.amount = model.amount.copy(text = it) }, "0", Modifier.weight(1f), KeyboardType.Decimal, big = true)
                        UnitPicker(model.amount) { model.amount = it }
                    }
                    model.amount.sats?.let { s -> mirror.usd(s)?.let { Secondary(it, Modifier.padding(bottom = 8.dp).frosted(mirror.discreet), MaterialTheme.typography.bodyLarge) } }
                    if ((model.amount.sats ?: 0) > 0 && !model.amountValid) OverBalance(model)
                }
            }
            item {
                Section(footer = "Send all is a regular transaction: it spends every ${if (model.onlyPrivate) "private" else "confirmed"} coin and takes the mining fee out of the amount.") {
                    Row(Modifier.fillMaxWidth().clickable { model.amount = model.amount.of(model.available) }.padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("Send all (", color = LocalPalette.current.accent)
                        Amount(model.available, mirror, Modifier.frosted(mirror.discreet))
                        Text(")", color = LocalPalette.current.accent)
                    }
                }
            }
        }
    }
}

@Composable
private fun OverBalance(model: SendModel) = Warning(if (!model.inCoinjoin && model.onlyPrivate) "More than the private balance" else "More than the confirmed balance")

// "about 20 min", "about 1 hr", "about 1 day": a block every ten minutes.
private fun wait(blocks: Int): String {
    val minutes = blocks * 10
    return "about " + when {
        minutes >= 1440 -> "${Math.round(minutes / 1440.0)} day" + if (Math.round(minutes / 1440.0) == 1L) "" else "s"
        minutes >= 60 -> "${Math.round(minutes / 60.0)} hr"
        else -> "$minutes min"
    }
}

// Step 3: how to pay. A private payment first, as the default; then regular transactions by rough wait time.
@Composable
private fun SendFee(mirror: Mirror, nav: Nav, model: SendModel, customFee: Boolean) {
    val p = LocalPalette.current
    @Composable fun Choice(tag: Fee, title: String, detail: String?, trailing: String? = null) {
        Row(Modifier.fillMaxWidth().clickable { model.fee = tag }.padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            RadioButton(model.fee == tag, { model.fee = tag })
            Column(Modifier.weight(1f)) {
                Text(title)
                if (detail != null) Secondary(detail)
            }
            if (trailing != null) Text(trailing, color = p.secondary, style = MaterialTheme.typography.bodyMedium)
        }
    }
    Screen("How to pay", onBack = nav::back, onClose = nav::close, bottom = {
        PrimaryAction(if (model.inCoinjoin) "Review payment" else "Review transaction", WasabiIcon.send, model.amountValid && !mirror.busy && model.feeUsable) { model.prepare() }
    }) { padding ->
        Sections(padding) {
            if (model.privateAllowed) item {
                Section(footer = "No separate mining fee, and the receiver cannot tell which of the round's coins paid them.") {
                    Choice(Fee.InCoinjoin, "Private payment", "With one of the next privacy rounds, usually within hours")
                }
            }
            item {
                Section("Regular transaction", if (mirror.info?.deviceSigns == true) "A device signs this wallet's rounds, so a private payment is not possible here. The exact mining fee is shown on the next screen."
                    else "Confirms sooner, as its own transaction. The exact mining fee is shown on the next screen before anything is sent.") {
                    model.feeTargets.forEach { target ->
                        Choice(Fee.Blocks(target), wait(target), null, "$target blocks · ${"%.1f".format(mirror.fees[target] ?: 0.0)} sat/vB")
                    }
                    if (customFee) Choice(Fee.Custom, "Custom rate", null)
                    if (customFee && model.fee == Fee.Custom) Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(vertical = 6.dp)) {
                        Text("${model.customRate} sat/vB", Modifier.weight(1f))
                        TextButton({ if (model.customRate > 1) model.customRate-- }) { Text("−") }
                        TextButton({ if (model.customRate < 500) model.customRate++ }) { Text("+") }
                    }
                    if (model.feeTargets.isEmpty()) Secondary("Waiting for Wasabi's fee estimates…", Modifier.padding(vertical = 10.dp))
                    if (!model.inCoinjoin && !model.amountValid) OverBalance(model)
                }
            }
            if (mirror.info?.isWatchOnly == true && mirror.info?.isHardwareWallet == true && !model.inCoinjoin) item {
                // Wasabi signs through the device on the computer ("no Trezor device found" when it is unplugged), and it
                // signs when the transaction is built: what the next screen shows is what goes out.
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(WasabiIcon.wallet, 17.dp, LocalPalette.current.secondary); Spacer(Modifier.width(10.dp))
                    Secondary("Your hardware wallet signs this payment. Connect it to your computer and confirm on the device when you continue.")
                }
            }
        }
    }
}

// Step 4: the compact summary the guide asks for, anything to notice (toxic merge) highlighted, the lock screen as final consent.
@Composable
private fun ReviewStep(mirror: Mirror, nav: Nav, review: Review) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var authError by remember { mutableStateOf<String?>(null) }
    var confirming by remember { mutableStateOf(false) } // from the tap on: the lock screen takes a moment, and mirror.busy only starts after it
    Screen("Review", onBack = nav::back, onClose = nav::close, bottom = {
        PrimaryAction(if (review.inCoinjoin) "Confirm and queue" else "Confirm and send", WasabiIcon.check, !mirror.busy && !confirming) {
            if (confirming) return@PrimaryAction
            confirming = true
            scope.launch {
                try {
                    authError = authenticate(context, "Send ${Bitcoin.btc(review.sats)} BTC")
                    if (authError == null) mirror.perform(if (review.inCoinjoin) "Private payment" else "Send", action = review.send)
                } finally {
                    confirming = false
                }
            }
        }
    }) { padding ->
        Sections(padding) {
            item {
                Section(if (review.inCoinjoin) "Private payment" else "Transaction") {
                    LabeledRow("To") { Text(mirror.spaced(review.address), Modifier.weight(1.5f, false).frosted(mirror.discreet), fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall, textAlign = TextAlign.End) }
                    Divider(); LabeledRow("Amount") { Amount(review.sats, mirror, Modifier.frosted(mirror.discreet)) }
                    mirror.usd(review.sats)?.let { Divider(); LabeledRow("Value") { Text(it, Modifier.frosted(mirror.discreet)) } }
                    Divider()
                    if (review.inCoinjoin) InfoRow("Mining fee", "None separately; paid within the round")
                    else {
                        LabeledRow("Mining fee") { val fee = review.fee; if (fee != null) Amount(fee, mirror, Modifier.frosted(mirror.discreet)) else Text("Unknown") }
                        // Send all, also when a typed or scanned amount happens to be the whole balance: the receiver gets less.
                        val fee = review.fee
                        if (review.sendAll && fee != null) { Divider(); LabeledRow("Receiver gets") { Amount(review.sats - fee, mirror, Modifier.frosted(mirror.discreet)) } }
                        Divider(); InfoRow("Coins spent", if (review.onlyPrivate) "${review.inputs}, all private" else "${review.inputs}")
                    }
                }
            }
            if (review.toxic) item {
                Tile {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(WasabiIcon.warning, 17.dp, Wasabi.warning); Spacer(Modifier.width(10.dp))
                        Text("This spend combines private and non-private coins, which undoes their privacy. Choose More private on the Privacy screen to avoid it.", color = Wasabi.warning)
                    }
                }
            }
            authError?.let { item { Text(it, color = Wasabi.error) } }
        }
    }
}

// The lock screen (fingerprint, face or PIN) as consent, through the platform prompt: no Google services needed. Null when it passed.
suspend fun authenticate(context: Context, reason: String): String? = suspendCancellableCoroutine { done ->
    val cancel = CancellationSignal()
    done.invokeOnCancellation { cancel.cancel() }
    runCatching {
        BiometricPrompt.Builder(context).setTitle(reason).setAllowedAuthenticators(BIOMETRIC_STRONG or DEVICE_CREDENTIAL).build()
            .authenticate(cancel, context.mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) { if (done.isActive) done.resume(null) }
                override fun onAuthenticationError(code: Int, message: CharSequence) { if (done.isActive) done.resume(message.toString()) }
            })
    }.onFailure { if (done.isActive) done.resume(it.message ?: "Set a screen lock to confirm payments") }
}

// Step 5: done. The proof (txid) is right here to copy or share; Done closes the whole flow.
@Composable
private fun SendSuccess(mirror: Mirror, nav: Nav, model: SendModel) {
    val context = LocalContext.current
    val review = model.review
    val queued = review?.inCoinjoin == true
    Screen("", onBack = null, onClose = nav::close, bottom = { PrimaryAction("Done", WasabiIcon.check) { nav.home() } }) { padding ->
        Sections(padding) {
            item {
                Column(Modifier.fillMaxWidth().padding(top = 24.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(18.dp)) {
                    Icon(WasabiIcon.check, 56.dp, LocalPalette.current.accent)
                    Text(if (queued) "Queued" else "Sent", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold)
                    if (review != null) {
                        Amount(review.sats, mirror, Modifier.frosted(mirror.discreet), style = MaterialTheme.typography.headlineMedium.copy(fontWeight = FontWeight.Light))
                        Text(mirror.spaced(review.address), Modifier.frosted(mirror.discreet), fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall, textAlign = TextAlign.Center)
                    }
                    model.sent?.let { sent ->
                        Tile(if (queued) "Payment ID" else "Transaction ID", centered = true) {
                            SelectionContainer { Text(mirror.mask(sent), Modifier.frosted(mirror.discreet), fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall, textAlign = TextAlign.Center) }
                            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                CopyButton(sent)
                                TintedButton({ share(context, sent) }) { Icon(WasabiIcon.share, 16.dp, LocalPalette.current.accent); Spacer(Modifier.width(6.dp)); Text("Share", color = LocalPalette.current.accent) }
                            }
                        }
                    }
                    Secondary(if (queued) "It goes out with one of the next privacy rounds, usually within hours. Until then it is listed on the Privacy screen, where you can still cancel it." else "It shows as pending in Transactions until a block confirms it.", align = TextAlign.Center)
                }
            }
        }
    }
}

package nl.kravens.wasabipreview

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CenterAlignedTopAppBar
import androidx.compose.material3.DrawerValue
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalDrawerSheet
import androidx.compose.material3.ModalNavigationDrawer
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.rememberDrawerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch

// Every screen of the app. The home is always the bottom of the stack; Receive and Send are flows whose Close returns
// home, like the iOS sheets; details (a transaction, a coin, Privacy) push on top.
sealed interface Route {
    data object Home : Route
    data object Privacy : Route
    data class Transaction(val tx: HistoryItem) : Route
    data class Rounds(val rounds: List<HistoryItem>) : Route
    data class CoinDetail(val coin: Coin) : Route
    data class Proof(val tx: HistoryItem, val address: String) : Route
    data object Receive : Route
    data class Send(val step: SendStep) : Route
    data object Connection : Route
    data object Settings : Route
    data object Scanner : Route
}

class Nav(start: List<Route>, private val mirror: Mirror) {
    val stack = mutableStateListOf<Route>().apply { addAll(start) }
    val top get() = stack.last()
    fun push(route: Route) { stack.add(route) }
    fun pop() { if (stack.size > 1) stack.removeAt(stack.lastIndex) }
    fun home() { while (stack.size > 1) stack.removeAt(stack.lastIndex) } // closes a whole flow

    private val step get() = (top as? Route.Send)?.step
    // A build or a send is under way: its result must be seen, so its screen stays.
    private val held get() = mirror.busy && (step == SendStep.FEE || step == SendStep.REVIEW)

    // What the person asks for, by button or gesture. Back from "Sent" must not land on Review, where Confirm would pay again.
    fun back() { if (!held) { if (step == SendStep.SUCCESS) home() else pop() } }
    fun close() { if (!held) home() }
}

@Composable
fun App(mirror: Mirror, theme: AppTheme, link: Bitcoin.Payment?) {
    val start = remember { startRoutes(mirror, link) }
    val nav = remember { Nav(start, mirror) }
    var send by remember { mutableStateOf(if (start.any { it is Route.Send }) SendModel(mirror, link ?: demoPayment(mirror)) else null) }
    val screen = rememberGlassSource() // the current screen, which the side menu's glass blurs
    val drawer = rememberDrawerState(if (mirror.screen == "menu") DrawerValue.Open else DrawerValue.Closed)
    val scope = rememberCoroutineScope()

    fun startSend(payment: Bitcoin.Payment?) {
        send = SendModel(mirror, payment)
        nav.push(Route.Send(if (payment != null && mirror.ready) (if (send!!.amountValid) SendStep.FEE else SendStep.AMOUNT) else SendStep.TO))
    }

    RefreshLoop(mirror)
    BackHandler(nav.stack.size > 1 || drawer.isOpen) { if (drawer.isOpen) scope.launch { drawer.close() } else nav.back() }
    LaunchedEffect(Unit) { if (mirror.server.user.isEmpty() && !mirror.demo || mirror.screen == "connection") nav.push(Route.Connection) }
    // Decoy relock (the app went to the background): nothing of the real wallet stays open behind the demo.
    LaunchedEffect(mirror.relocks) { if (mirror.relocks > 0) { nav.home(); send = null; drawer.snapTo(DrawerValue.Closed) } }
    // Another computer, or none: a finished payment still holds the old wallet's transaction and passphrase.
    LaunchedEffect(mirror.session) { if (nav.top !is Route.Send) send = null }

    Backdrop {
        ModalNavigationDrawer(
            drawerState = drawer,
            gesturesEnabled = nav.top == Route.Home,
            scrimColor = Color.Black.copy(alpha = 0.35f),
            drawerContent = {
                // Frosted like the iPhone's side menu: the screen behind it shows through, blurred. The Black theme keeps
                // its solid near-black panel (glass draws no blur under an opaque tint).
                val menuShape = RoundedCornerShape(topEnd = 28.dp, bottomEnd = 28.dp)
                ModalDrawerSheet(
                    Modifier.width(300.dp).glass(LocalPalette.current, menuShape, LocalGlassSources.current + screen), drawerShape = menuShape,
                    drawerContainerColor = if (LocalPalette.current.theme == AppTheme.BLACK) Color(0xFF0E0E0E) else Color.Transparent,
                    // Stated, not derived: contentColorFor(Transparent) falls back to black, which made the menu's titles black.
                    drawerContentColor = MaterialTheme.colorScheme.onBackground,
                ) {
                    SideMenu(mirror) { route -> scope.launch { drawer.close() }; nav.push(route) }
                }
            },
        ) {
            AnimatedContent(
                nav.stack.toList(),
                Modifier.glassSource(screen),
                transitionSpec = {
                    val forward = targetState.size >= initialState.size
                    if (forward) slideInHorizontally(tween(260)) { it / 3 } + fadeIn(tween(200)) togetherWith fadeOut(tween(160))
                    else fadeIn(tween(200)) togetherWith slideOutHorizontally(tween(260)) { it / 3 } + fadeOut(tween(200))
                },
                contentKey = { it.size.toString() + it.last().javaClass.simpleName + (it.last() as? Route.Send)?.step },
                label = "nav",
            ) { stack ->
                when (val route = stack.last()) {
                    Route.Home -> Home(mirror, nav, onMenu = { scope.launch { drawer.open() } }, onReceive = { nav.push(Route.Receive) }, onSend = { startSend(null) }, onScan = { nav.push(Route.Scanner) })
                    Route.Privacy -> PrivacyScreen(mirror, nav)
                    is Route.Transaction -> TransactionScreen(mirror, nav, route.tx)
                    is Route.Rounds -> RoundsScreen(mirror, nav, route.rounds)
                    is Route.CoinDetail -> CoinScreen(mirror, nav, route.coin)
                    is Route.Proof -> ProofScreen(mirror, nav, route.tx, route.address)
                    Route.Receive -> ReceiveScreen(mirror, nav)
                    is Route.Send -> send?.let { SendScreen(mirror, nav, it, route.step) }
                    Route.Connection -> ConnectionScreen(mirror, nav)
                    Route.Settings -> SettingsScreen(mirror, nav)
                    Route.Scanner -> ScannerScreen(mirror.network, onClose = { nav.pop() }) { payment -> nav.pop(); startSend(payment) }
                }
            }
        }
        if (mirror.busy && nav.top !is Route.Send) Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { Spinner() }
    }
    Alerts(mirror)
}

private fun startRoutes(mirror: Mirror, link: Bitcoin.Payment?): List<Route> {
    val home = listOf<Route>(Route.Home)
    if (link != null) return home + Route.Send(SendStep.TO)
    return home + when (mirror.screen) {
        "privacy" -> listOf(Route.Privacy)
        "transaction" -> mirror.history.maxByOrNull { it.datetime }?.let { listOf(Route.Transaction(it)) } ?: emptyList()
        "proof" -> mirror.history.firstOrNull { mirror.spentFrom(it.tx).isNotEmpty() }?.let { listOf(Route.Transaction(it), Route.Proof(it, mirror.spentFrom(it.tx)[0].first)) } ?: emptyList()
        "rounds" -> HistoryItem.chains(mirror.history).firstOrNull { it.size > 1 }?.let { listOf(Route.Rounds(it)) } ?: emptyList()
        "coin" -> mirror.coins.maxByOrNull { it.anonymityScore }?.let { listOf(Route.CoinDetail(it)) } ?: emptyList()
        "settings" -> listOf(Route.Settings)
        "receive", "receiveLow", "receiveHigh", "receiveAddress", "receivePaid" -> listOf(Route.Receive)
        "send", "sendLow", "sendHigh" -> listOf(Route.Send(SendStep.TO))
        "sendAmount", "sendAmountHigh" -> listOf(Route.Send(SendStep.AMOUNT))
        "sendFee" -> listOf(Route.Send(SendStep.FEE))
        "sendReview" -> listOf(Route.Send(SendStep.REVIEW))
        "sendSuccess" -> listOf(Route.Send(SendStep.SUCCESS))
        else -> emptyList()
    }
}

private fun demoPayment(mirror: Mirror) = if (mirror.screen?.startsWith("send") == true && mirror.screen !in setOf("send", "sendLow", "sendHigh")) Bitcoin.Payment(DemoWallet.ADDRESS, 150_000, "Demo") else null

// Polls while the app is in front. Coming back to the app or a network change (Tailscale's tunnel coming up, Wi-Fi to
// mobile data) restarts it at once instead of waiting out a request's timeout on the old path.
@Composable
private fun RefreshLoop(mirror: Mirror) {
    val owner = LocalLifecycleOwner.current
    val context = LocalContext.current
    var resumed by remember { mutableStateOf(owner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) }
    var networkChanges by remember { mutableIntStateOf(0) }
    DisposableEffect(owner) {
        val observer = LifecycleEventObserver { _, _ -> resumed = owner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) }
        owner.lifecycle.addObserver(observer)
        onDispose { owner.lifecycle.removeObserver(observer) }
    }
    LaunchedEffect(Unit) { networkChanges(context).drop(1).collect { networkChanges++ } }
    LaunchedEffect(mirror.session, resumed, networkChanges) {
        if (!resumed) return@LaunchedEffect
        while (true) {
            mirror.refresh()
            delay(if (mirror.torProgress == null) 5000 else 1000)
        }
    }
}

// The phone's default network, each time it changes; the first value is the current one.
private fun networkChanges(context: Context) = callbackFlow {
    val manager = context.getSystemService(ConnectivityManager::class.java)
    val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) { trySend(Unit) }
        override fun onLost(network: Network) { trySend(Unit) }
    }
    trySend(Unit)
    manager.registerDefaultNetworkCallback(callback)
    awaitClose { manager.unregisterNetworkCallback(callback) }
}

// Passphrase prompt and notices.
@Composable
private fun Alerts(mirror: Mirror) {
    mirror.passphrase?.let { request ->
        var typed by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { mirror.passphrase = null },
            title = { Text(request.title) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text("The wallet is not logged in on your computer. The passphrase is sent once and not stored.")
                    SecretField(typed, { typed = it }, "Wallet passphrase")
                }
            },
            confirmButton = { TextButton({ val pw = typed; mirror.passphrase = null; mirror.perform(request.title, pw, request.action) }) { Text("Continue") } },
            dismissButton = { TextButton({ mirror.passphrase = null }) { Text("Cancel") } },
        )
    }
    mirror.notice?.let { notice ->
        AlertDialog(onDismissRequest = { mirror.notice = null }, title = { Text("Wasabi") }, text = { Text(notice) }, confirmButton = { TextButton({ mirror.notice = null }) { Text("OK") } })
    }
}

// A screen with an inline title, a back (or close) control and the backdrop; `bottom` is the pinned primary action.
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun Screen(title: String, onBack: (() -> Unit)?, onClose: (() -> Unit)? = null, actions: @Composable () -> Unit = {}, bottom: @Composable () -> Unit = {}, content: @Composable (PaddingValues) -> Unit) {
    Scaffold(
        containerColor = Color.Transparent,
        contentColor = MaterialTheme.colorScheme.onBackground,
        topBar = {
            CenterAlignedTopAppBar(
                title = { Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                navigationIcon = {
                    if (onBack != null) Box(
                        Modifier.padding(start = 12.dp).size(44.dp).glass(LocalPalette.current, CircleShape).clickable(onClick = onBack).semantics { contentDescription = "Back" },
                        contentAlignment = Alignment.Center,
                    ) { Glyph(Glyph.BACK, 16.dp, LocalContentColor.current) }
                },
                actions = {
                    actions()
                    if (onClose != null) IconButton(onClose, Modifier.semantics { contentDescription = "Close" }) {
                        Box(Modifier.size(44.dp).glass(LocalPalette.current, CircleShape).background(LocalPalette.current.accent.copy(alpha = 0.2f)), contentAlignment = Alignment.Center) { Glyph(Glyph.CLOSE, 14.dp, LocalPalette.current.accent) }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = Color.Transparent),
            )
        },
        bottomBar = bottom,
        content = content,
    )
}

// A list of grouped rows (the iOS inset-grouped List). On a wide screen (a foldable opened, a tablet, a phone on its
// side) the rows stay at most 600 dp wide, centred, while the backdrop still fills the screen.
@Composable
fun Sections(padding: PaddingValues, content: LazyListScope.() -> Unit) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val side = maxOf(16.dp, (maxWidth - 600.dp) / 2)
        LazyColumn(
            Modifier.fillMaxSize(), contentPadding = PaddingValues(start = side, end = side, top = padding.calculateTopPadding() + 4.dp, bottom = padding.calculateBottomPadding() + 24.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp), content = content,
        )
    }
}

// One inset-grouped section: optional header above the card, footer below it.
@Composable
fun Section(header: String? = null, footer: String? = null, card: Boolean = true, content: @Composable () -> Unit) {
    val p = LocalPalette.current
    Column {
        if (header != null) Text(header, Modifier.padding(start = 16.dp, bottom = 6.dp, top = 6.dp), style = MaterialTheme.typography.titleSmall, color = p.secondary)
        if (card) Column(Modifier.fillMaxWidth().glass(p, RoundedCornerShape(15.dp)).padding(horizontal = 16.dp, vertical = 4.dp)) { content() } else content()
        if (footer != null) Secondary(footer, Modifier.padding(start = 16.dp, end = 16.dp, top = 6.dp))
    }
}

@Composable
fun InfoRow(label: String, value: String, mono: Boolean = false) = LabeledRow(label) { Text(value, color = LocalPalette.current.secondary, fontFamily = if (mono) FontFamily.Monospace else null, textAlign = TextAlign.End) }

@Composable
fun LabeledRow(label: String, value: @Composable RowScope.() -> Unit) {
    Row(Modifier.fillMaxWidth().padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f))
        Spacer(Modifier.width(12.dp))
        value()
    }
}

@Composable
fun Divider() = HorizontalDivider(color = LocalPalette.current.tertiary.copy(alpha = 0.3f))

// Common header: connection error, or the unloaded-wallet state with a Load button. `content` shows once the wallet is ready.
@Composable
fun WalletGate(mirror: Mirror, content: @Composable () -> Unit) {
    val error = mirror.error ?: (if (mirror.status == null || !mirror.walletLoaded) mirror.linkError else null)
    when {
        (mirror.status == null || !mirror.walletLoaded) && mirror.error == null && mirror.linkError == null -> ConnectingLoader(mirror.server.transport, mirror.torProgress)
        error != null -> Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(WasabiIcon.warning, 17.dp, Wasabi.error); Spacer(Modifier.width(8.dp)); Text(error, color = Wasabi.error)
        }
        mirror.walletError != null && mirror.wallet != null -> Column {
            Secondary(mirror.walletError!!, style = MaterialTheme.typography.bodyMedium)
            if (mirror.walletNotLoaded) TextButton({ mirror.perform("Load wallet") { mirror.rpc.call("loadwallet", jsonArray(mirror.wallet)); null } }) { Text("Load ${mirror.wallet} on the computer") }
        }
        else -> content()
    }
}

val dateTime: DateTimeFormatter = DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT).withZone(ZoneId.systemDefault())
val longDateTime: DateTimeFormatter = DateTimeFormatter.ofLocalizedDateTime(FormatStyle.LONG, FormatStyle.SHORT).withZone(ZoneId.systemDefault())
val dayMonth: DateTimeFormatter = DateTimeFormatter.ofPattern("d MMM").withZone(ZoneId.systemDefault())

// The top of a detail screen: what it is, its amount and value, and a last line if there is more to say.
@Composable
fun HeroTile(mirror: Mirror, sats: Long, signed: Boolean = false, icon: @Composable () -> Unit, note: @Composable () -> Unit = {}) {
    Column(Modifier.fillMaxWidth().glass(LocalPalette.current, RoundedCornerShape(15.dp)).padding(vertical = 18.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        icon()
        Amount(sats, mirror, Modifier.frosted(mirror.discreet), signed = signed, style = MaterialTheme.typography.headlineMedium.copy(fontWeight = FontWeight.Light))
        mirror.usd(Math.abs(sats))?.let { Secondary(it, Modifier.frosted(mirror.discreet), MaterialTheme.typography.bodyLarge) }
        note()
    }
}

// By scope: the link to the computer on top (tapping it edits the connection), then this wallet's privacy and the app's
// own settings, then what the computer's Wasabi reports, for reference.
@Composable
private fun SideMenu(mirror: Mirror, open: (Route) -> Unit) {
    val p = LocalPalette.current
    val scope = rememberCoroutineScope()
    Column(Modifier.verticalScroll(rememberScrollState()).statusBarsPadding().padding(horizontal = 20.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
        Row(Modifier.fillMaxWidth().clickable { open(Route.Connection) }, verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) { LinkStatus(mirror) }
            Glyph(Glyph.FORWARD, 12.dp, p.tertiary)
        }
        if (mirror.link == Link.FAILED) TextButton({ scope.launch { mirror.refresh() } }, enabled = !mirror.refreshing) { Text("Retry now") }
        Divider()
        MenuItem("Privacy", WasabiIcon.shieldTick, mirror.wallet?.let { "$it: ${mirror.privacyStop.label}" }) { open(Route.Privacy) }
        MenuItem("Settings", WasabiIcon.settings, "Addresses, fees, theme") { open(Route.Settings) }
        mirror.status?.let { status ->
            Divider()
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Caption("Wasabi on the computer")
                NodeRow(WasabiIcon.network, "Network", status.network)
                NodeRow(WasabiIcon.tor, "Tor", status.torStatus)
                NodeRow(WasabiIcon.blockHeight, "Block height", status.bestBlockchainHeight)
                if (status.filtersLeft > 0) NodeRow(WasabiIcon.clock, "Filters left", status.filtersLeft.toString())
                NodeRow(WasabiIcon.peers, "Peers", status.connectedPeers.toString())
            }
        }
    }
}

@Composable
private fun MenuItem(title: String, icon: WasabiIcon, detail: String?, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, 20.dp)
        Spacer(Modifier.width(14.dp))
        Column {
            Text(title)
            if (detail != null) Secondary(detail)
        }
    }
}

@Composable
private fun NodeRow(icon: WasabiIcon, label: String, value: String) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, 16.dp)
        Spacer(Modifier.width(10.dp))
        Text(label, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
        Text(value, color = LocalPalette.current.secondary, style = MaterialTheme.typography.bodyMedium)
    }
}

@Composable
fun SecretField(value: String, onChange: (String) -> Unit, label: String) {
    OutlinedTextField(value, onChange, label = { Text(label) }, singleLine = true, visualTransformation = PasswordVisualTransformation(),
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, autoCorrectEnabled = false))
}

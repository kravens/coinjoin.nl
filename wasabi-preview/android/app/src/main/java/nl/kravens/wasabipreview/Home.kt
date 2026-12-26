package nl.kravens.wasabipreview

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

// The home is the wallet: one card with its name in the caption, the balance, the coins folded behind it and the privacy
// state, then a Transactions card under it (bitcoin.design: balance first).
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun Home(mirror: Mirror, nav: Nav, onMenu: () -> Unit, onReceive: () -> Unit, onSend: () -> Unit, onScan: () -> Unit) {
    val p = LocalPalette.current
    val scope = rememberCoroutineScope()
    var showCoins by remember { mutableStateOf(mirror.screen == "coins" || mirror.screen == "coin") }
    var refreshing by remember { mutableStateOf(false) }
    val list = rememberGlassSource()
    val side = rememberGlassSource()
    // A foldable opened (or a phone on its side): transactions on the left, balance and privacy on the right, each
    // scrolling on its own, as on the iPhone Duo. Below 640 dp the single stacked list stays.
    val sideCard = wideSideCard(LocalConfiguration.current.screenWidthDp)
    val wide = sideCard != null
    Scaffold(
        containerColor = Color.Transparent,
        contentColor = MaterialTheme.colorScheme.onBackground,
        topBar = {
            TopAppBar(
                title = { WalletMenu(mirror) },
                navigationIcon = {
                    Box(
                        Modifier.padding(start = 12.dp).size(44.dp).glass(p, CircleShape).clickable(onClick = onMenu)
                            .semantics { contentDescription = if (mirror.link == Link.FAILED) "Menu, link timed out" else "Menu" },
                        contentAlignment = Alignment.Center,
                    ) {
                        Glyph(Glyph.MENU, 20.dp, p.accent)
                        if (mirror.link == Link.FAILED) Box(Modifier.align(Alignment.TopEnd).padding(9.dp).size(8.dp).clip(CircleShape).background(Color.Gray))
                    }
                },
                actions = {
                    Row(Modifier.padding(end = 12.dp).glass(p, RoundedCornerShape(22.dp))) {
                    IconButton(onScan, Modifier.semantics { contentDescription = "Scan to pay" }) { Icon(WasabiIcon.qr, 22.dp, p.accent) }
                    IconButton({ mirror.toggleDiscreet() }, Modifier.semantics { contentDescription = if (mirror.discreet) "Show amounts" else "Discreet mode" }) {
                        Icon(if (mirror.discreet) WasabiIcon.eyeHide else WasabiIcon.eyeShow, 22.dp, p.accent)
                    }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = Color.Transparent),
            )
        },
        // Receive and Send float over the list, so their glass shows it blurred as well as the backdrop.
        bottomBar = {
            val sources = LocalGlassSources.current + list + if (wide) listOf(side) else emptyList()
            CompositionLocalProvider(LocalGlassSources provides sources) { ActionBar(mirror.ready, sideCard, onReceive, onSend) }
        },
    ) { padding ->
        val summary: LazyListScope.() -> Unit = {
            item {
                Column(Modifier.fillMaxWidth().glass(p, RoundedCornerShape(15.dp)).padding(horizontal = 16.dp)) {
                    Balance(mirror, showCoins) { showCoins = !showCoins }
                    if (mirror.ready) {
                        if (showCoins) CoinList(mirror, nav)
                        Divider()
                        PrivacyTile(mirror) { nav.push(Route.Privacy) }
                    }
                }
            }
        }
        val transactions: LazyListScope.() -> Unit = {
            if (mirror.ready) item {
                Column(Modifier.fillMaxWidth().glass(p, RoundedCornerShape(15.dp)).padding(horizontal = 16.dp)) {
                    Caption("Transactions", Modifier.fillMaxWidth().padding(top = 14.dp, bottom = 6.dp))
                    if (mirror.history.isEmpty()) Secondary("No transactions yet", Modifier.padding(vertical = 12.dp), MaterialTheme.typography.bodyLarge)
                    HistoryItem.chains(mirror.history).forEachIndexed { i, chain ->
                        if (i > 0) Divider()
                        HistoryRow(mirror, chain) { if (chain.size > 1) nav.push(Route.Rounds(chain)) else nav.push(Route.Transaction(chain[0])) }
                    }
                }
            }
        }
        @Composable
        fun column(source: GlassSource, modifier: Modifier, start: Dp, end: Dp, content: LazyListScope.() -> Unit) = LazyColumn(
            modifier.fillMaxHeight().glassSource(source),
            contentPadding = PaddingValues(start = start, end = end, top = 6.dp, bottom = padding.calculateBottomPadding() + 16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp), content = content,
        )
        PullToRefreshBox(refreshing, { scope.launch { refreshing = true; mirror.refresh(); refreshing = false } }, Modifier.padding(top = padding.calculateTopPadding())) {
            if (sideCard != null) Row(Modifier.fillMaxSize()) {
                column(list, Modifier.weight(1f), 16.dp, 6.dp, transactions)
                column(side, Modifier.width(sideCard + 22.dp), 6.dp, 16.dp, summary)
            } else column(list, Modifier.fillMaxWidth(), 16.dp, 16.dp) { summary(); transactions() }
        }
    }
}

// The wallet name is the title; tapping it switches wallets.
@Composable
private fun WalletMenu(mirror: Mirror) {
    var open by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
        Row(
            Modifier.clip(RoundedCornerShape(12.dp)).clickable { open = true }.padding(horizontal = 8.dp, vertical = 4.dp).semantics { contentDescription = "Wallet ${mirror.wallet ?: "not chosen"}, switch wallet" },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            WasabiLogo(Modifier.height(17.dp))
            Spacer(Modifier.width(7.dp))
            Text(mirror.wallet ?: "Wasabi", fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.width(6.dp))
            Glyph(Glyph.DOWN, 11.dp, LocalPalette.current.secondary)
        }
        DropdownMenu(open, { open = false }) {
            mirror.wallets.forEach { name ->
                DropdownMenuItem({ Text((if (name == mirror.wallet) "✓  " else "    ") + name) }, { open = false; mirror.selectWallet(name); scope.launch { mirror.refresh() } })
            }
        }
    }
}

// "Balance <wallet>" ties the number to the name above it. Tapping it folds the coins out underneath.
@Composable
private fun Balance(mirror: Mirror, showCoins: Boolean, toggle: () -> Unit) {
    Column(
        Modifier.fillMaxWidth().then(if (mirror.ready) Modifier.clickable(onClick = toggle) else Modifier).padding(vertical = 14.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Caption("Balance ${mirror.wallet ?: ""}")
        WalletGate(mirror) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Amount(mirror.balance, mirror, Modifier.frosted(mirror.discreet), style = MaterialTheme.typography.headlineLarge.copy(fontWeight = FontWeight.Light))
                mirror.usd(mirror.balance)?.let { Secondary(it, Modifier.frosted(mirror.discreet), MaterialTheme.typography.bodyLarge) }
            }
        }
        if (mirror.ready) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Secondary("${mirror.coins.size} coins", style = MaterialTheme.typography.labelLarge)
            Glyph(if (showCoins) Glyph.UP else Glyph.DOWN, 9.dp, LocalPalette.current.secondary, 1.5.dp)
        }
    }
}

// The accordion: the same coin rows as the desktop list; swipe one away to exclude it from coinjoins, tap for the Coin screen.
@Composable
private fun CoinList(mirror: Mirror, nav: Nav) {
    val p = LocalPalette.current
    mirror.coins.sortedByDescending { it.amount }.forEach { coin ->
        Divider()
        SwipeAction(if (coin.excluded) "Include" else "Exclude", if (coin.excluded) p.accent else Wasabi.orangeCoin, { excludeCoin(mirror, coin) }) {
            CoinRow(mirror, coin) { nav.push(Route.CoinDetail(coin)) }
        }
    }
    Secondary("A green shield has reached the privacy target (${mirror.target}). Tap a coin for details; swipe left to exclude it from coinjoins.", Modifier.padding(vertical = 10.dp))
}

@Composable
fun CoinRow(mirror: Mirror, coin: Coin, onClick: () -> Unit) {
    val p = LocalPalette.current
    val tier = mirror.tier(coin.anonymityScore)
    val score = Math.round(coin.anonymityScore).toString()
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Amount(coin.amount, mirror, Modifier.frosted(mirror.discreet))
            Secondary(if (!coin.label.isNullOrEmpty()) coin.label else mirror.mask(coin.address), Modifier.frosted(mirror.discreet && coin.label.isNullOrEmpty()))
        }
        // Same indicators as the desktop coin list: excluded in coin-orange, pending clock, shield tier by anon score.
        if (coin.excluded) Icon(WasabiIcon.forbidden, 14.dp, Wasabi.orangeCoin, Modifier.padding(end = 6.dp).semantics { contentDescription = "Excluded from coinjoin" })
        if (!coin.confirmed) Icon(WasabiIcon.clock, 15.dp, p.secondary, Modifier.padding(end = 6.dp).semantics { contentDescription = "Pending" })
        Icon(if (tier == Mirror.Tier.PRIVATE) WasabiIcon.shieldTick else WasabiIcon.shield, 16.dp, tierColor(tier))
        Spacer(Modifier.width(4.dp))
        Text(score, color = tierColor(tier), modifier = Modifier.semantics { contentDescription = "Anonymity score $score, ${tier.label}" })
        Spacer(Modifier.width(8.dp)); Glyph(Glyph.FORWARD, 11.dp, p.tertiary)
    }
}

@Composable
fun tierColor(tier: Mirror.Tier) = when (tier) {
    Mirror.Tier.PRIVATE -> LocalPalette.current.privacyStrong
    Mirror.Tier.SEMI -> LocalPalette.current.privacyMedium
    Mirror.Tier.NONE -> LocalPalette.current.secondary
}

fun excludeCoin(mirror: Mirror, coin: Coin) {
    val wallet = mirror.wallet
    mirror.perform("Exclude coin") { mirror.rpc.call("excludefromcoinjoin", jsonArray(coin.txid, coin.index, !coin.excluded), wallet); null }
}

// A row that reveals one action when swiped from right to left (the iOS swipe action), then springs back.
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SwipeAction(title: String, color: Color, action: () -> Unit, content: @Composable () -> Unit) {
    val state = rememberSwipeToDismissBoxState()
    LaunchedEffect(state.currentValue) {
        if (state.currentValue == SwipeToDismissBoxValue.EndToStart) { state.reset(); action() }
    }
    SwipeToDismissBox(state, enableDismissFromStartToEnd = false, backgroundContent = {
        Box(Modifier.fillMaxSize().clip(RoundedCornerShape(10.dp)).background(color).padding(horizontal = 16.dp), contentAlignment = Alignment.CenterEnd) {
            Text(title, color = Color.White, fontWeight = FontWeight.SemiBold)
        }
    }) { Box(Modifier.background(LocalPalette.current.let { if (it.theme == AppTheme.BLACK) Color(0xFF0E0E0E) else lerp(it.window, it.tile, 0.72f) })) { content() } }
}

// The music box in plain words: shield, percentage, what Wasabi is doing, the bar, and the private amount. Opens Privacy.
@Composable
private fun PrivacyTile(mirror: Mirror, open: () -> Unit) {
    val p = LocalPalette.current
    val split = mirror.privacy
    val percentage = mirror.privacyPercentage.coerceIn(0, 100)
    val (text, active) = mirror.coinjoinState
    val shield by animateColorAsState(lerp(p.secondary, p.privacyStrong, percentage / 100f), tween(600), label = "shield")
    Column(Modifier.fillMaxWidth().clickable(onClick = open).padding(vertical = 14.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.fillMaxWidth()) {
            Caption("Privacy", Modifier.align(Alignment.Center))
            Box(Modifier.align(Alignment.CenterEnd)) { Glyph(Glyph.FORWARD, 12.dp, p.tertiary) }
        }
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.semantics { contentDescription = if (mirror.discreet) "Privacy hidden, $text" else "$percentage percent private, $text" }) {
            Icon(WasabiIcon.shieldTick, 34.dp, shield)
            Spacer(Modifier.width(10.dp))
            Text(if (mirror.discreet) "**%" else "$percentage%", Modifier.frosted(mirror.discreet), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(if (active) WasabiIcon.play else WasabiIcon.pause, 11.dp, if (active) p.accent else p.secondary)
            Spacer(Modifier.width(5.dp))
            Text(text, color = if (active) p.accent else p.secondary, style = MaterialTheme.typography.bodyMedium)
        }
        PrivacyBar(split.private, split.semi, mirror.balance, mirror.discreet)
        Row(verticalAlignment = Alignment.CenterVertically) {
            Canvas(Modifier.size(8.dp)) { drawCircle(p.privacyStrong) }
            Spacer(Modifier.width(6.dp))
            Secondary("Private ", style = MaterialTheme.typography.bodyMedium)
            Amount(split.private, mirror, Modifier.frosted(mirror.discreet), style = MaterialTheme.typography.bodyMedium)
        }
        mirror.coinjoinHint?.let { Secondary(it, align = TextAlign.Center) }
    }
}

// The balance card's width on the wide home (design/DESIGN.md, Layout); Send takes the same width so the two buttons sit
// exactly under the transactions card and the balance card.
// Where 394 would squeeze the transactions (a foldable held upright, about 670 dp wide), the two columns share the width
// equally. Null below 640 dp: the phone layout.
private fun wideSideCard(widthDp: Int): Dp? = if (widthDp < 640) null else minOf(394, (widthDp - 16 - 12 - 16) / 2).dp

// Receive | Send, pinned under the home: the two things a wallet is for.
@Composable
private fun ActionBar(enabled: Boolean, sideWidth: Dp?, onReceive: () -> Unit, onSend: () -> Unit) {
    val p = LocalPalette.current
    Row(
        Modifier.fillMaxWidth().background(Brush.verticalGradient(listOf(p.window.copy(alpha = 0f), p.window.copy(alpha = 0.94f)))).navigationBarsPadding().padding(horizontal = 16.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        for ((title, icon, action) in listOf(Triple("Receive", WasabiIcon.receive, onReceive), Triple("Send", WasabiIcon.send, onSend))) {
            val width = if (title == "Send" && sideWidth != null) Modifier.width(sideWidth) else Modifier.weight(1f)
            Column(
                width.glass(p, RoundedCornerShape(30.dp)).clickable(enabled, onClick = action).padding(vertical = 10.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Icon(icon, 22.dp, if (enabled) p.accent else p.tertiary)
                Text(title, style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold, color = if (enabled) p.accent else p.tertiary)
            }
        }
    }
}

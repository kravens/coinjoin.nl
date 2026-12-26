package nl.kravens.wasabipreview

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

// The rounds of one chain, each opening its own transaction.
@Composable
fun RoundsScreen(mirror: Mirror, nav: Nav, rounds: List<HistoryItem>) {
    val total = rounds.sumOf { it.amount }
    Screen("Privacy rounds", onBack = { nav.pop() }) { padding ->
        Sections(padding) {
            item { HeroTile(mirror, total, signed = true, icon = { ShieldStack(30.dp, LocalPalette.current.secondary) }) }
            item {
                Section("${rounds.size} rounds") {
                    rounds.forEachIndexed { i, round -> if (i > 0) Divider(); HistoryRow(mirror, listOf(round)) { nav.push(Route.Transaction(round)) } }
                }
            }
        }
    }
}

// Transaction row as bitcoin.design describes it: direction icon, label, date, signed amount; tap for details. More than
// one item is a chain of privacy rounds, which opens its own list.
@Composable
fun HistoryRow(mirror: Mirror, items: List<HistoryItem>, onClick: () -> Unit) {
    val p = LocalPalette.current
    val item = items[0]
    val title = if (items.size > 1) "Privacy rounds" else item.title
    val sats = items.sumOf { it.amount }
    val pending = items.any { it.pending }
    val amount = @Composable {
        Amount(sats, mirror, Modifier.frosted(mirror.discreet), signed = true)
        if (pending) Icon(WasabiIcon.clock, 15.dp, p.secondary, Modifier.padding(start = 6.dp).semantics { contentDescription = "Pending" })
    }
    val dateText = if (items.size > 1) "${items.size} rounds, ${dayMonth.format(item.datetime)}" else dateTime.format(item.datetime)
    val date = @Composable {
        Text(dateText, style = MaterialTheme.typography.bodySmall, color = p.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
    val measurer = rememberTextMeasurer()
    val body = MaterialTheme.typography.bodyLarge
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        // Side by side where title and amount both fit; on a narrow screen (a foldable's cover display) the amount moves
        // under the title instead of cutting "Groceries" down to "Groce...", and in a narrow column (a foldable unfolded
        // and upright) under the date. 22 + 12 + 8 + 8 + 11 dp of icon, gaps, chevron.
        val density = LocalDensity.current
        fun width(text: String, style: TextStyle) = with(density) { measurer.measure(text, style).size.width.toDp() }
        val amountWidth = width((if (sats < 0) "-" else "+") + mirror.btc(Math.abs(sats)), body.copy(fontWeight = FontWeight.Bold)) + if (pending) 21.dp else 0.dp
        val fits = width(title, body) + amountWidth + 61.dp <= maxWidth
        val besideDate = width(dateText, MaterialTheme.typography.bodySmall) + amountWidth + 61.dp <= maxWidth
        Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.width(22.dp)) {
                if (items.size > 1) ShieldStack(16.dp, p.secondary)
                else Icon(item.icon, 16.dp, p.secondary)
            }
            Spacer(Modifier.width(12.dp))
            if (fits) {
                Column(Modifier.weight(1f)) { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis); date() }
                Spacer(Modifier.width(8.dp))
                amount()
            } else if (besideDate) Column(Modifier.weight(1f)) {
                Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.weight(1f)) { date() }
                    Spacer(Modifier.width(8.dp))
                    amount()
                }
            } else Column(Modifier.weight(1f)) {
                Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                date()
                Row(verticalAlignment = Alignment.CenterVertically) { amount() }
            }
            Spacer(Modifier.width(8.dp)); Glyph(Glyph.FORWARD, 11.dp, p.tertiary)
        }
    }
}

// Stacked shields for a chain of privacy rounds: each one hides what is behind it, so the outlines don't tangle.
@Composable
fun ShieldStack(size: Dp, color: Color) {
    val shield = Geometry.of(WasabiIcon.shield)
    val outer = remember { Geometry(WasabiIcon.shield.path.takeWhile { it != 'Z' } + "Z") }
    // Offscreen, so the clear only erases this stack's own earlier shields, not the card under it.
    Canvas(Modifier.size(size * 1.25f, size).graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }) {
        val s = size.toPx() * 0.875f
        for (layer in 2 downTo 0) {
            val dx = size.toPx() * 0.1875f * layer
            val box = Size(s, s)
            val silhouette = outer.fitted(box).apply { translate(Offset(dx, (this@Canvas.size.height - s) / 2)) }
            drawPath(silhouette, Color.Black, blendMode = BlendMode.Clear)
            val icon = shield.fitted(box).apply { translate(Offset(dx, (this@Canvas.size.height - s) / 2)) }
            drawPath(icon, color.copy(alpha = color.alpha * (1 - layer * 0.3f)))
        }
    }
}

// Transaction details: the amount, then the facts, the txid last (bitcoin.design keeps technical details reachable but out of the way).
@Composable
fun TransactionScreen(mirror: Mirror, nav: Nav, item: HistoryItem) {
    LaunchedEffect(item.tx) { if (item.amount < 0 || item.islikelycoinjoin) mirror.loadAllCoins(spentBy = item.tx) }
    Screen(item.title, onBack = { nav.pop() }) { padding ->
        Sections(padding) {
            item { HeroTile(mirror, item.amount, signed = true, icon = { Icon(item.icon, 30.dp, LocalPalette.current.secondary) }) }
            item {
                Section {
                    InfoRow("Type", if (item.islikelycoinjoin) "Coinjoin round" else if (item.amount > 0) "Received" else "Sent")
                    if (!item.label.isNullOrEmpty()) { Divider(); InfoRow("Label", item.label) }
                    Divider(); InfoRow("Date", longDateTime.format(item.datetime))
                    Divider(); InfoRow("Status", if (item.pending) "Pending in the mempool" else "Confirmed in block ${item.height}")
                }
            }
            item {
                Section("Transaction ID") {
                    SelectionContainer { Text(mirror.mask(item.tx), Modifier.padding(vertical = 10.dp).frosted(mirror.discreet), fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall) }
                    CopyButton(item.tx, "Copy transaction ID")
                    Spacer(Modifier.height(8.dp))
                }
            }
            if (mirror.spentFrom(item.tx).isNotEmpty()) item { SpentFromSection(mirror, nav, item) }
        }
    }
}

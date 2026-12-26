package nl.kravens.wasabipreview

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.provider.MediaStore
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import java.time.Instant
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

// Proof of address ownership: an exchange may ask (EU Transfer of Funds Regulation) to show that the address a deposit
// came from is yours. Wasabi's RPC cannot sign a message, so the proof is a picture of the wallet: the address, the
// coins it held and the transaction that spent them. Opened from a transaction's "Spent from" rows.

// The wallet's own coins a transaction spent (listcoins' spentBy), one group per address, in listcoins' order.
fun Mirror.spentFrom(tx: String): List<Pair<String, List<Coin>>> =
    allCoins.filter { it.spentBy == tx }.groupBy { it.address }.toList()

// Under a transaction's details: one row per address it spent from, each opening its proof.
@Composable
fun SpentFromSection(mirror: Mirror, nav: Nav, item: HistoryItem) {
    val p = LocalPalette.current
    Section("Spent from", footer = "Tap an address for a picture that proves it is yours, for example for an exchange.") {
        mirror.spentFrom(item.tx).forEachIndexed { i, (address, coins) ->
            if (i > 0) Divider()
            Row(Modifier.fillMaxWidth().clickable { nav.push(Route.Proof(item, address)) }.padding(vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(mirror.mask(address), Modifier.frosted(mirror.discreet), fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall, maxLines = 1,
                        overflow = TextOverflow.MiddleEllipsis)
                    Amount(coins.sumOf { it.amount }, mirror, Modifier.frosted(mirror.discreet), style = MaterialTheme.typography.bodyMedium)
                }
                Icon(WasabiIcon.shieldTick, 16.dp, p.accent)
                Spacer(Modifier.width(6.dp))
                Text("Proof", color = p.accent)
                Spacer(Modifier.width(8.dp))
                Glyph(Glyph.FORWARD, 11.dp, p.tertiary)
            }
        }
    }
}

@Composable
fun ProofScreen(mirror: Mirror, nav: Nav, item: HistoryItem, address: String) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val layer = rememberGraphicsLayer()
    var saved by remember { mutableStateOf<Uri?>(null) }
    var message by remember { mutableStateOf<String?>(null) }
    suspend fun picture(): Uri? = saved ?: savePicture(context, layer.toImageBitmap().asAndroidBitmap()).also { saved = it }
    Screen("Address proof", onBack = { nav.pop() }) { padding ->
        Sections(padding) {
            item {
                // The same card that goes into the picture, so what is on screen is what gets sent.
                ProofCard(mirror, item, address, Modifier.clip(RoundedCornerShape(15.dp)).drawWithContent { layer.record { this@drawWithContent.drawContent() }; drawLayer(layer) })
            }
            item {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    PrimaryButton("Save picture", Modifier.weight(1f)) { scope.launch { message = if (picture() != null) "Saved to Pictures/Wasabi" else "Could not save the picture" } }
                    TintedButton({
                        scope.launch {
                            val uri = picture() ?: return@launch run { message = "Could not save the picture" }
                            val send = Intent(Intent.ACTION_SEND).setType("image/png").putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            context.startActivity(Intent.createChooser(send, null))
                        }
                    }, Modifier.weight(1f)) {
                        Icon(WasabiIcon.share, 16.dp, LocalPalette.current.accent); Spacer(Modifier.width(6.dp)); Text("Share", color = LocalPalette.current.accent)
                    }
                }
            }
            item { Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) { CopyButton(address, "Copy address") } }
            item {
                Secondary((message?.let { "$it. " } ?: "") + "The picture shows the full address and amounts, also in discreet mode, and stays in Pictures until you delete it.",
                    Modifier.fillMaxWidth().padding(horizontal = 16.dp), align = TextAlign.Center)
            }
        }
    }
}

@Composable
private fun PrimaryButton(title: String, modifier: Modifier, onClick: () -> Unit) {
    Button(onClick, modifier, colors = ButtonDefaults.buttonColors(containerColor = LocalPalette.current.accent, contentColor = Color.White)) { Text(title) }
}

// A white, document-like card: readable on any theme and in an exchange's review tool. Full values, never masked.
@Composable
private fun ProofCard(mirror: Mirror, item: HistoryItem, address: String, modifier: Modifier) {
    val coins = mirror.allCoins.filter { it.spentBy == item.tx && it.address == address }
    val light = palette(false, AppTheme.WASABI)
    CompositionLocalProvider(LocalPalette provides light) {
        Column(modifier.fillMaxWidth().background(Color.White).padding(20.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                WasabiLogo(Modifier.height(26.dp))
                Spacer(Modifier.weight(1f))
                Text("Address proof", color = Color.Black, style = MaterialTheme.typography.titleMedium)
            }
            Field("Wallet") { Text("${mirror.wallet ?: "Wasabi"} in Wasabi Wallet" + (mirror.status?.network?.takeIf { it != "Main" }?.let { ", $it" } ?: ""), color = Color.Black) }
            Field("Address this transaction spent from") {
                Text(address.chunked(4).joinToString(" "), color = Color.Black, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Medium, style = MaterialTheme.typography.titleLarge)
            }
            Field(if (coins.size == 1) "Coin on this address before spending" else "${coins.size} coins on this address before spending") {
                coins.forEach { coin ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("${coin.txid.take(8)}…${coin.txid.takeLast(8)}:${coin.index}", Modifier.weight(1f), color = light.secondary, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall)
                        Text(Bitcoin.btc(coin.amount) + " BTC", color = Color.Black)
                    }
                }
                if (coins.size > 1) Row {
                    Text("Total", Modifier.weight(1f), color = Color.Black, fontWeight = FontWeight.Bold)
                    Text(Bitcoin.btc(coins.sumOf { it.amount }) + " BTC", color = Color.Black, fontWeight = FontWeight.Bold)
                }
            }
            HorizontalDivider(color = light.tertiary)
            Field("Spent in transaction") {
                // Zero-width spaces: the txid may break anywhere, never at an inserted hyphen.
                Text(item.tx.toList().joinToString("​"), color = Color.Black, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall)
                Text("${longDateTime.format(item.datetime)}, ${if (item.pending) "pending in the mempool" else "block ${item.height}"}", color = Color.Black, style = MaterialTheme.typography.bodySmall)
            }
            Text("Shown by Wasabi Preview Mobile on ${longDateTime.format(Instant.now())}", color = light.secondary, style = MaterialTheme.typography.labelSmall)
        }
    }
}

@Composable
private fun Field(title: String, content: @Composable () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(title, color = LocalPalette.current.secondary, style = MaterialTheme.typography.labelMedium)
        content()
    }
}

// Pictures/Wasabi through MediaStore: no storage permission from Android 10 on.
private suspend fun savePicture(context: Context, bitmap: Bitmap): Uri? = withContext(Dispatchers.IO) {
    val values = ContentValues().apply {
        put(MediaStore.Images.Media.DISPLAY_NAME, "Wasabi address proof ${System.currentTimeMillis()}.png")
        put(MediaStore.Images.Media.MIME_TYPE, "image/png")
        put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/Wasabi")
        put(MediaStore.Images.Media.IS_PENDING, 1)
    }
    val resolver = context.contentResolver
    val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values) ?: return@withContext null
    val ok = runCatching { resolver.openOutputStream(uri)?.use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) } == true }.getOrDefault(false)
    if (!ok) { resolver.delete(uri, null, null); return@withContext null }
    resolver.update(uri, ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }, null, null)
    uri
}

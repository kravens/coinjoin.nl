package nl.kravens.wasabipreview

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Switch
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext

// The app's own preferences, for every wallet. They apply right away; the wallet's privacy choice lives on the Privacy
// screen and the link to the computer under Connection.
@Composable
fun SettingsScreen(mirror: Mirror, nav: Nav) {
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences("app", Context.MODE_PRIVATE) }
    var taproot by remember { mutableStateOf(prefs.getBoolean("taproot", true)) }
    var customFee by remember { mutableStateOf(prefs.getBoolean("customFee", false)) }
    var theme by remember { mutableStateOf(prefs.getString("theme", "wasabi")) }
    var decoy by remember { mutableStateOf(prefs.getBoolean("decoy", false)) }
    Screen("Settings", onBack = { nav.pop() }) { padding ->
        Sections(padding) {
            item {
                Section("Sending and receiving", "Taproot is the newest address type; turn it off to hand out SegWit addresses to senders whose wallets cannot pay Taproot. A custom fee rate adds a sat/vB choice next to the confirmation times.") {
                    LabeledRow("Receive to Taproot addresses") { Switch(taproot, { taproot = it; prefs.edit().putBoolean("taproot", it).apply() }) }
                    Divider()
                    LabeledRow("Custom fee rate when sending") { Switch(customFee, { customFee = it; prefs.edit().putBoolean("customFee", it).apply() }) }
                }
            }
            item {
                Section("Appearance", "Black keeps most of the screen pure black, so OLED pixels stay off and use less energy.", card = false) {
                    Segmented(listOf("wasabi" to "Wasabi", "black" to "Black"), theme, Modifier.fillMaxWidth()) { theme = it; prefs.edit().putString("theme", it).apply() }
                }
            }
            // Not in the demo while a login is saved: there the switch would tell whoever holds the phone that this is a
            // decoy, and let them turn it off without the screen lock.
            if (!mirror.demo || SecureStore.load(context) == null) item {
                Section("Decoy", "The app opens, and returns from the background, showing the demo wallet's made-up coins, so whoever holds your phone does not see your own. The app switcher shows no preview of the app. Your wallet comes back under Connection, after your fingerprint, face or screen lock.") {
                    LabeledRow("Open with the demo wallet") { Switch(decoy, { decoy = it; prefs.edit().putBoolean("decoy", it).apply() }) }
                }
            }
        }
    }
}

package nl.kravens.wasabipreview

import android.app.KeyguardManager
import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

// Fingerprint, face or screen lock before the real wallet shows. A phone without a screen lock has nothing to ask (it
// would otherwise stay in the demo for good), and without a saved login there is nothing to protect.
private suspend fun ownerConfirmed(context: Context): Boolean {
    val locked = context.getSystemService(KeyguardManager::class.java).isDeviceSecure
    return SecureStore.load(context) == null || !locked || authenticate(context, "Show your own wallet") == null
}

// How the phone reaches Wasabi on the computer. Kept apart from the preferences: it needs Save, and it is what the first
// launch asks for.
@Composable
fun ConnectionScreen(mirror: Mirror, nav: Nav) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var server by remember { mutableStateOf(mirror.server) }
    var scanning by remember { mutableStateOf(false) }
    var forgetting by remember { mutableStateOf(false) }
    val saved = remember(mirror.demo) { SecureStore.load(context) != null } // not on every keystroke: it asks the Keystore
    var problem by remember { mutableStateOf<Pair<Server, String>?>(null) } // what the check before Save found, for these values
    var checking by remember { mutableStateOf<Job?>(null) } // leaving the screen cancels it with the scope
    if (scanning) {
        ScannerScreen("Scan the pairing code", "the pairing link from phone.txt", server::paired, onClose = { scanning = false }) { server = it; scanning = false }
        return
    }
    if (forgetting) AlertDialog(
        onDismissRequest = { forgetting = false },
        title = { Text("Forget this computer?") },
        text = { Text("Deletes the saved address, keys and login from this phone. Your wallet on the computer is not touched.") },
        confirmButton = { TextButton({ forgetting = false; mirror.forgetServer(); nav.pop() }) { Text("Forget", color = Wasabi.error) } },
        dismissButton = { TextButton({ forgetting = false }) { Text("Cancel") } },
    )
    // Save first asks Wasabi for its status with the new values; what goes wrong is shown with "Save anyway" (the
    // computer may just be off).
    fun save(check: Boolean) {
        checking = scope.launch {
            try {
                // Saving a new login also leaves the demo, so it asks what leaving does: a decoy stays a decoy.
                if (mirror.demo && !ownerConfirmed(context)) return@launch
                server = server.copy(onion = server.onion.trim().lowercase(), host = server.host.trim())
                val saved = server
                if (check && !saved.isBlank) {
                    try {
                        // On a first setup nothing has started Tor yet: the home only does for a saved onion.
                        if (saved.transport == Transport.ONION) withContext(Dispatchers.IO) { Tor.start(context.filesDir.resolve("tor").path) }
                        saved.check()
                    } catch (e: CancellationException) { throw e } catch (e: Exception) {
                        problem = saved to (e.message ?: "No answer from Wasabi")
                        return@launch
                    }
                    if (saved != server) return@launch // edited meanwhile: the next Save checks those
                }
                if (mirror.demo) mirror.leaveDemo()
                mirror.saveServer(saved)
                nav.pop()
            } finally { if (checking == coroutineContext[Job]) checking = null }
        }
    }
    Screen("Connection", onBack = { nav.pop() }, actions = {
        TextButton({
            // The demo's own made-up login is never saved over the real one.
            if (mirror.demo && server == mirror.server) { nav.pop(); return@TextButton }
            save(check = true)
        }, enabled = checking == null) { Text("Save", color = LocalPalette.current.accent) }
    }, bottom = {
        // Pinned below the form, not a row in it: on a phone the last rows are off screen when Save is tapped.
        val failure = problem?.takeIf { it.first == server }?.second
        if (checking != null || failure != null) Column(
            Modifier.fillMaxWidth().navigationBarsPadding().imePadding().padding(16.dp)
                .background(MaterialTheme.colorScheme.surface, RoundedCornerShape(20.dp)) // the form scrolls under it
                .glass(LocalPalette.current, RoundedCornerShape(20.dp), sources = emptyList()).padding(horizontal = 16.dp, vertical = 8.dp)
        ) {
            if (checking != null) {
                Text(if (server.transport == Transport.ONION) "Asking Wasabi over Tor, this can take a minute…" else "Asking Wasabi…", Modifier.padding(vertical = 8.dp))
                TextButton({ checking?.cancel(); checking = null }) { Text("Stop", color = LocalPalette.current.accent) }
            } else {
                Warning(failure ?: "")
                TextButton({ save(check = false) }) { Text("Save anyway", color = LocalPalette.current.accent) }
            }
        }
    }) { padding ->
        Sections(padding) {
            item {
                Section(footer = "desktop/wasabi-remote.sh on the computer shows a QR code that fills in everything below.") {
                    TextButton({ scanning = true }, Modifier.fillMaxWidth(), enabled = checking == null) { Text("Scan the pairing code", Modifier.fillMaxWidth(), color = LocalPalette.current.accent) }
                }
            }
            item {
                Segmented(listOf(Transport.TAILSCALE to "Tailscale", Transport.ONION to "Tor onion"), server.transport, Modifier.fillMaxWidth()) { server = server.copy(transport = it) }
            }
            if (server.transport == Transport.ONION) item {
                Section("Onion service", "The onion from the computer's HiddenServiceDir/hostname and the x25519 private key from tor-client.auth_private (the part after x25519:, or the whole line). Both stay encrypted in the Android Keystore; Tor runs inside this app.") {
                    Field(server.onion, { server = server.copy(onion = it) }, "xyz.onion", keyboard = KeyboardType.Uri)
                    Divider(); Field(server.onionKey, { server = server.copy(onionKey = it) }, "Client auth key", secret = true)
                    Divider(); Field(server.port.toString(), { v -> v.toIntOrNull()?.let { server = server.copy(port = it) } }, "Wasabi RPC port", keyboard = KeyboardType.Number)
                }
            } else item {
                Section("Computer", "Tailscale IP or name of the computer running Wasabi.") {
                    Field(server.host, { server = server.copy(host = it.trim()) }, "Host", keyboard = KeyboardType.Uri)
                    Divider(); Field(server.port.toString(), { v -> v.toIntOrNull()?.let { server = server.copy(port = it) } }, "Port", keyboard = KeyboardType.Number)
                }
            }
            item {
                Section("JSON-RPC login", "desktop/wasabi-remote.sh sets all of this up on the computer and writes these values to ~/.config/wasabi-remote/phone.txt.") {
                    Field(server.user, { server = server.copy(user = it) }, "User")
                    Divider(); Field(server.password, { server = server.copy(password = it) }, "Password", secret = true)
                }
            }
            // Not in the demo: a decoy neither shows nor deletes the real login.
            if (saved && !mirror.demo) item {
                Section {
                    TextButton({ forgetting = true }, Modifier.fillMaxWidth(), enabled = checking == null) { Text("Forget this computer", Modifier.fillMaxWidth(), color = Wasabi.error) }
                }
            }
            item {
                Section(footer = if (mirror.demo) "Your own wallet comes back after your fingerprint, face or screen lock."
                        else "A sample wallet with made-up coins, to look around without a computer. Nothing is sent anywhere.") {
                    TextButton({
                        if (!mirror.demo) { mirror.loadDemo(); nav.pop(); return@TextButton }
                        // The real wallet behind the demo, so a decoy handed over stays a decoy. No saved login: nothing to protect.
                        scope.launch {
                            if (!ownerConfirmed(context)) return@launch
                            mirror.leaveDemo(); nav.pop()
                        }
                    }, Modifier.fillMaxWidth()) {
                        Text(if (mirror.demo) "Leave the demo wallet" else "Try the demo wallet", Modifier.fillMaxWidth(), color = LocalPalette.current.accent)
                    }
                }
            }
        }
    }
}

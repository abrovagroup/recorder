package com.abrovagroup.recorder

import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.material3.darkColorScheme
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val app get() = application as RecorderApp

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(Palette.background.toArgb()),
            navigationBarStyle = SystemBarStyle.dark(Palette.surface.toArgb()),
        )
        handleLink(intent)
        pollWhileVisible()
        setContent {
            MaterialTheme(colorScheme = scheme) {
                MainScreen(app)
                pendingSetup?.let { (config, json) -> SetupDialog(config, json) }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleLink(intent)
    }

    override fun onResume() {
        super.onResume()
        app.sync.kick()
    }

    /** V popředí se každou minutu podívá na Mac, jestli iPhone nepřidal něco nového. */
    private fun pollWhileVisible() {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                while (true) {
                    delay(60_000)
                    app.sync.kick()
                }
            }
        }
    }

    /** Odkaz na propojení, který čeká na potvrzení. */
    private var pendingSetup by mutableStateOf<Pair<MacConfig, String>?>(null)

    /**
     * recorder://setup?c=… ze stránky install-link.sh nebo z install-usb.sh. Odkaz může otevřít kdokoli
     * (jiná aplikace, webová stránka), proto se spojení uloží až po potvrzení.
     */
    private fun handleLink(intent: Intent?) {
        val uri = intent?.data ?: return
        if (uri.scheme != "recorder") return
        val parsed = MacConfig.fromLink(uri)
        if (parsed == null) {
            Toast.makeText(this, "Odkaz pro propojení s Macem je neplatný.", Toast.LENGTH_LONG).show()
        } else {
            pendingSetup = parsed
        }
        setIntent(Intent(this, MainActivity::class.java))
    }

    @Composable
    private fun SetupDialog(config: MacConfig, json: String) {
        val current = MacConfig.load(this)
        val otherMac = current != null && current.pin != config.pin
        AlertDialog(
            onDismissRequest = { pendingSetup = null },
            containerColor = Palette.surface,
            title = { Text(if (otherMac) "Přepojit na jiný Mac?" else "Propojit s ${config.name}?") },
            text = {
                Text(
                    buildString {
                        if (otherMac) {
                            append("Recorder je teď propojený s ${current!!.name}. Tenhle odkaz patří jinému počítači ")
                            append("a nahrávky by se posílaly tam. Potvrď, jen když odkaz pochází z tvého Macu.\n\n")
                        } else {
                            append("Nahrávky se budou posílat na tento Mac. Potvrď, jen když odkaz pochází z tvého Macu.\n\n")
                        }
                        append("Název: ${config.name}\n")
                        append("Adresy: ${config.hosts.joinToString(", ")}\n")
                        append("Otisk certifikátu: ${config.pin.take(16)}…")
                    }
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    MacConfig.save(this, json)
                    app.sync.configure(config)
                    pendingSetup = null
                    Toast.makeText(this, "Propojeno s ${config.name}", Toast.LENGTH_SHORT).show()
                }) { Text(if (otherMac) "Přepojit" else "Propojit", color = if (otherMac) Palette.record else Palette.text) }
            },
            dismissButton = { TextButton(onClick = { pendingSetup = null }) { Text("Zrušit") } },
        )
    }

    private val scheme = darkColorScheme(
        primary = Palette.text,
        onPrimary = Palette.background,
        secondary = Palette.text,
        onSecondary = Palette.background,
        background = Palette.background,
        onBackground = Palette.text,
        surface = Palette.surface,
        onSurface = Palette.text,
        surfaceVariant = Palette.raised,
        onSurfaceVariant = Palette.secondary,
        surfaceContainer = Palette.surface,
        surfaceContainerHigh = Palette.raised,
        surfaceContainerHighest = Palette.raised,
        surfaceContainerLow = Palette.surface,
        outline = Palette.hairline,
        outlineVariant = Palette.hairline,
        error = Palette.record,
    )
}

/** Barvy jako v iPhonu. */
object Palette {
    val background = Color(0xFF111113)
    val surface = Color(0xFF1A1A1D)
    val raised = Color(0xFF27272B)
    val text = Color(0xFFF2F2F3)
    val secondary = Color(0x94FFFFFF)
    val tertiary = Color(0x57FFFFFF)
    val hairline = Color(0x14FFFFFF)
    val record = Color(0xFFF2483F)
    val waiting = Color(0xFFE8B45E)
}

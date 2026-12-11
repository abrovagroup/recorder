package com.abrovagroup.recorder

import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.material3.MaterialTheme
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

    /** recorder://setup?c=… ze stránky install-link.sh: uloží spojení s Macem. */
    private fun handleLink(intent: Intent?) {
        val uri = intent?.data ?: return
        if (uri.scheme != "recorder") return
        val config = MacConfig.fromLink(this, uri)
        if (config == null) {
            Toast.makeText(this, "Odkaz pro propojení s Macem je neplatný.", Toast.LENGTH_LONG).show()
        } else {
            app.sync.configure(config)
            Toast.makeText(this, "Propojeno s ${config.name}", Toast.LENGTH_SHORT).show()
        }
        setIntent(Intent(this, MainActivity::class.java))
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

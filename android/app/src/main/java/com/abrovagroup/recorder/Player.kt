package com.abrovagroup.recorder

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.File

/** Přehrávání uložených nahrávek, vždy jen jedna naráz. Volá se z hlavního vlákna. */
class Player(context: Context) {
    data class State(
        val currentId: String? = null,
        val playing: Boolean = false,
        val position: Double = 0.0,
        val duration: Double = 0.0,
        val rate: Float = 1f,
    )

    private val prefs = context.getSharedPreferences("player", Context.MODE_PRIVATE)
    private val _state = MutableStateFlow(State(rate = prefs.getFloat("rate", 1f).takeIf { it in RATES } ?: 1f))
    val state: StateFlow<State> = _state

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var player: MediaPlayer? = null
    private var ticker: Job? = null

    fun toggle(id: String, file: File) {
        val current = player
        if (_state.value.currentId == id && current != null) {
            if (current.isPlaying) {
                current.pause()
                ticker?.cancel()
                _state.update { it.copy(playing = false) }
            } else {
                play()
            }
            return
        }
        stop()
        val p = MediaPlayer()
        try {
            p.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            p.setDataSource(file.path)
            p.prepare()
        } catch (e: Exception) {
            p.release()
            return
        }
        p.setOnCompletionListener { stop() }
        player = p
        _state.update { it.copy(currentId = id, playing = false, position = 0.0, duration = p.duration / 1000.0) }
        play()
    }

    private fun play() {
        val p = player ?: return
        p.start()
        // Rychlost až po spuštění: nastavení na připraveném přehrávači ho samo rozjede.
        runCatching { p.playbackParams = p.playbackParams.setSpeed(_state.value.rate) }
        _state.update { it.copy(playing = true) }
        ticker?.cancel()
        ticker = scope.launch {
            while (isActive) {
                val now = player ?: break
                _state.update { it.copy(position = now.currentPosition / 1000.0) }
                delay(100)
            }
        }
    }

    fun seek(seconds: Double) {
        val p = player ?: return
        val ms = (seconds * 1000).toInt().coerceIn(0, p.duration)
        p.seekTo(ms)
        _state.update { it.copy(position = ms / 1000.0) }
    }

    fun skip(seconds: Double) = seek(_state.value.position + seconds)

    /** Další rychlost v řadě 1× → 1,25× → 1,5× → 2× → 1×. */
    fun cycleRate() {
        val rate = RATES[(RATES.indexOf(_state.value.rate) + 1) % RATES.size]
        prefs.edit().putFloat("rate", rate).apply()
        _state.update { it.copy(rate = rate) }
        player?.takeIf { it.isPlaying }?.let { p -> runCatching { p.playbackParams = p.playbackParams.setSpeed(rate) } }
    }

    fun stop() {
        ticker?.cancel()
        player?.let {
            runCatching { it.stop() }
            it.release()
        }
        player = null
        _state.update { State(rate = it.rate) }
    }

    companion object {
        val RATES = listOf(1f, 1.25f, 1.5f, 2f)
    }
}

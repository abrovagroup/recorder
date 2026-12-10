package com.abrovagroup.recorder

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.media.MediaRecorder
import android.os.Build
import android.os.SystemClock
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
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.ByteBuffer
import java.time.Instant
import java.util.UUID
import kotlin.math.log10
import kotlin.math.max

class NothingToSave : Exception("Nahrávka je prázdná.")

/**
 * Každý úsek mezi pauzami je samostatný soubor (pauza ho uzavře, takže ho neztratí ani zabití aplikace).
 * Po dokončení se úseky složí do jedné nahrávky bez překódování.
 */
object AudioMerge {
    private const val FRAME_US = 23_220L   // jeden rámec AAC při 44,1 kHz

    private fun audioTrack(extractor: MediaExtractor): Int =
        (0 until extractor.trackCount).firstOrNull {
            extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
        } ?: -1

    /** Délka v sekundách, nebo null, když soubor nejde přečíst (úsek rozepsaný při pádu). */
    fun duration(file: File): Double? {
        val extractor = MediaExtractor()
        return try {
            extractor.setDataSource(file.path)
            val track = audioTrack(extractor)
            if (track < 0) return null
            val format = extractor.getTrackFormat(track)
            val us = if (format.containsKey(MediaFormat.KEY_DURATION)) format.getLong(MediaFormat.KEY_DURATION) else 0L
            if (us > 0) us / 1e6 else null
        } catch (e: Exception) {
            null
        } finally {
            extractor.release()
        }
    }

    /** Složí čitelné úseky v daném pořadí do [out] a vrátí délku v sekundách. Úseky nemaže. */
    fun merge(parts: List<File>, out: File): Double {
        val readable = parts.filter { duration(it) != null }
        if (readable.isEmpty()) throw NothingToSave()
        out.delete()
        if (readable.size == 1) {
            readable[0].copyTo(out, overwrite = true)
            return duration(out) ?: throw NothingToSave()
        }
        val muxer = MediaMuxer(out.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        val buffer = ByteBuffer.allocate(1 shl 20)
        val info = MediaCodec.BufferInfo()
        var target = -1
        var offset = 0L
        var lastWritten = -1L
        try {
            for (file in readable) {
                val extractor = MediaExtractor()
                try {
                    extractor.setDataSource(file.path)
                    val track = audioTrack(extractor)
                    if (track < 0) continue
                    val format = extractor.getTrackFormat(track)
                    extractor.selectTrack(track)
                    if (target < 0) {
                        target = muxer.addTrack(format)
                        muxer.start()
                    }
                    var lastSample = 0L
                    while (true) {
                        val size = extractor.readSampleData(buffer, 0)
                        if (size < 0) break
                        val pts = max(offset + extractor.sampleTime, lastWritten + 1)
                        info.set(0, size, pts, if (extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
                        muxer.writeSampleData(target, buffer, info)
                        lastWritten = pts
                        lastSample = extractor.sampleTime
                        extractor.advance()
                    }
                    val durationUs = if (format.containsKey(MediaFormat.KEY_DURATION)) format.getLong(MediaFormat.KEY_DURATION) else 0L
                    offset += max(durationUs, lastSample + FRAME_US)
                } finally {
                    extractor.release()
                }
            }
            muxer.stop()
        } catch (e: Exception) {
            out.delete()
            throw e
        } finally {
            muxer.release()
        }
        return duration(out) ?: throw IllegalStateException("Složenou nahrávku nejde přečíst.")
    }
}

/** Rozpracovaná nahrávka; leží ve vlastní složce, dokud se nedokončí. */
private data class Session(
    val id: String,
    val created: Long,
    val parts: MutableList<Part>,
    var appendTo: String? = null,
    var baseDuration: Double = 0.0,
) {
    data class Part(val file: String, var duration: Double)

    val duration get() = baseDuration + parts.sumOf { it.duration }

    fun toJson() = JSONObject().apply {
        put("id", id)
        put("created", Instant.ofEpochMilli(created).toString())
        appendTo?.let { put("appendTo", it) }
        put("baseDuration", baseDuration)
        put("parts", JSONArray().apply { parts.forEach { put(JSONObject().put("file", it.file).put("duration", it.duration)) } })
    }

    companion object {
        fun fromJson(o: JSONObject): Session {
            val list = o.getJSONArray("parts")
            return Session(
                id = o.getString("id"),
                created = Instant.parse(o.getString("created")).toEpochMilli(),
                parts = (0 until list.length()).map { list.getJSONObject(it) }
                    .map { Part(it.getString("file"), it.optDouble("duration", 0.0)) }.toMutableList(),
                appendTo = o.str("appendTo"),
                baseDuration = o.optDouble("baseDuration", 0.0),
            )
        }
    }
}

/** Nahrávání s pauzami. Volá se jen z hlavního vlákna. */
class RecorderEngine(private val context: Context, private val library: Library, private val root: File) {
    enum class State { IDLE, RECORDING, PAUSED, SAVING }

    data class Ui(
        val state: State = State.IDLE,
        val elapsed: Double = 0.0,
        /** Hlasitost (0…1) po dvacetinách sekundy, nejnovější na konci. */
        val levels: List<Float> = emptyList(),
        val appendingTo: String? = null,
        val notice: String? = null,
    ) {
        val active get() = state != State.IDLE
    }

    private val _ui = MutableStateFlow(Ui())
    val ui: StateFlow<Ui> = _ui
    var onSaved: ((Recording) -> Unit)? = null

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var session: Session? = null
    private var recorder: MediaRecorder? = null
    private var partStarted = 0L
    private var meter: Job? = null

    init {
        root.mkdirs()
    }

    private fun folder(s: Session) = File(root, s.id)

    fun dismissNotice() = _ui.update { it.copy(notice = null) }

    // MARK: Ovládání

    fun start(appendTo: Recording? = null): Boolean {
        if (_ui.value.state != State.IDLE) return false
        val s = Session(UUID.randomUUID().toString().uppercase(), System.currentTimeMillis(), mutableListOf(),
            appendTo?.id, appendTo?.duration ?: 0.0)
        folder(s).mkdirs()
        session = s
        saveState()
        _ui.value = Ui(State.RECORDING, s.duration, emptyList(), s.appendTo)
        if (!beginPart()) {
            folder(s).deleteRecursively()
            session = null
            _ui.update { Ui(notice = it.notice) }
            return false
        }
        RecordingService.start(context)
        return true
    }

    fun resume(): Boolean {
        if (_ui.value.state != State.PAUSED) return false
        if (!beginPart()) return false
        RecordingService.start(context)
        return true
    }

    fun pause() {
        if (_ui.value.state != State.RECORDING) return
        endPart()
        _ui.update { it.copy(state = State.PAUSED) }
    }

    fun toggle(): Boolean = when (_ui.value.state) {
        State.IDLE -> start()
        State.RECORDING -> { pause(); true }
        State.PAUSED -> resume()
        State.SAVING -> false
    }

    /** Ukončí nahrávání a uloží nahrávku (nebo ji připojí k původní při donahrávání). */
    fun finish() {
        val s = session ?: return
        if (_ui.value.state != State.RECORDING && _ui.value.state != State.PAUSED) return
        endPart()
        _ui.update { it.copy(state = State.SAVING, notice = null) }
        scope.launch {
            try {
                val saved = withContext(Dispatchers.IO) { save(s) }
                session = null
                reset()
                onSaved?.invoke(saved)
            } catch (e: NothingToSave) {
                folder(s).deleteRecursively()
                session = null
                reset("Nahrávka byla prázdná, nic se neuložilo.")
            } catch (e: Exception) {
                _ui.update {
                    it.copy(state = State.PAUSED, notice = "Nahrávku se nepodařilo uložit (${e.message}). Zůstala v telefonu, zkus Uložit znovu.")
                }
            }
        }
    }

    fun discard() {
        val s = session ?: return
        recorder?.let { runCatching { it.stop() }; it.release() }
        recorder = null
        meter?.cancel()
        folder(s).deleteRecursively()
        session = null
        reset()
    }

    private fun reset(notice: String? = null) {
        _ui.value = Ui(notice = notice)
        RecordingService.stop(context)
    }

    // MARK: Úseky

    private fun beginPart(): Boolean {
        val s = session ?: return false
        val name = "${System.currentTimeMillis()}.m4a"
        val file = File(folder(s), name)
        val r = if (Build.VERSION.SDK_INT >= 31) MediaRecorder(context) else @Suppress("DEPRECATION") MediaRecorder()
        try {
            r.setAudioSource(MediaRecorder.AudioSource.MIC)
            r.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            r.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            r.setAudioSamplingRate(44_100)
            r.setAudioChannels(1)
            r.setAudioEncodingBitRate(96_000)
            r.setOutputFile(file.path)
            r.prepare()
            r.start()
        } catch (e: Exception) {
            r.release()
            file.delete()
            _ui.update { it.copy(notice = "Nahrávání nejde spustit. Nepoužívá mikrofon jiná aplikace?") }
            return false
        }
        recorder = r
        partStarted = SystemClock.elapsedRealtime()
        s.parts.add(Session.Part(name, 0.0))
        saveState()
        _ui.update { it.copy(state = State.RECORDING, notice = null) }
        startMeter()
        return true
    }

    /** Zastaví a uzavře právě nahrávaný úsek. */
    private fun endPart() {
        val r = recorder ?: return
        val s = session ?: return
        meter?.cancel()
        val seconds = (SystemClock.elapsedRealtime() - partStarted) / 1000.0
        val ok = runCatching { r.stop() }.isSuccess
        r.release()
        recorder = null
        val part = s.parts.lastOrNull()
        if (part != null) {
            if (ok) {
                part.duration = AudioMerge.duration(File(folder(s), part.file)) ?: seconds
            } else {
                // Příliš krátký úsek (stop hned po startu) nejde uložit.
                File(folder(s), part.file).delete()
                s.parts.removeAt(s.parts.lastIndex)
            }
        }
        saveState()
        _ui.update { it.copy(elapsed = s.duration) }
    }

    private fun save(s: Session): Recording {
        val dir = folder(s)
        val parts = s.parts.map { File(dir, it.file) }
        val target = s.appendTo?.let { library[it] }
        if (target != null) {
            // Donahrání: složit vedle a teprve pak nahradit, aby původní nahrávka přežila každou chybu.
            if (parts.isEmpty()) throw NothingToSave()
            val out = File(dir, "merged.m4a")
            val duration = AudioMerge.merge(listOf(library.audio(target.id)) + parts, out)
            val (hash, size) = sha256(out)
            library.replaceAudio(target.id, out, duration, size, hash)
            dir.deleteRecursively()
            return library[target.id] ?: error("Nahrávka zmizela.")
        }
        val out = library.audio(s.id)
        try {
            val duration = AudioMerge.merge(parts, out)
            val (hash, size) = sha256(out)
            val recording = Recording(s.id, s.created, duration, size, hash)
            library.add(recording)
            dir.deleteRecursively()
            return recording
        } catch (e: Exception) {
            out.delete()
            throw e
        }
    }

    private fun saveState() {
        val s = session ?: return
        val dir = folder(s)
        val tmp = File(dir, "state.json.tmp")
        runCatching {
            tmp.writeText(s.toJson().toString())
            tmp.renameTo(File(dir, "state.json"))
        }
    }

    // MARK: Obnova po zabití aplikace

    /** Rozpracovanou nahrávku z minula vrátí jako pozastavenou; starší (kdyby jich bylo víc) rovnou uloží. */
    fun restore() {
        scope.launch {
            val found = withContext(Dispatchers.IO) {
                root.listFiles { f -> f.isDirectory }.orEmpty().mapNotNull { dir ->
                    val s = runCatching { Session.fromJson(JSONObject(File(dir, "state.json").readText())) }.getOrNull()
                    if (s == null) {
                        dir.deleteRecursively()
                        return@mapNotNull null
                    }
                    val kept = s.parts.mapNotNull { part ->
                        val file = File(dir, part.file)
                        val seconds = AudioMerge.duration(file)
                        if (seconds == null) {
                            file.delete()
                            null
                        } else {
                            Session.Part(part.file, seconds)
                        }
                    }
                    s.parts.clear()
                    s.parts.addAll(kept)
                    if (kept.isEmpty()) {
                        dir.deleteRecursively()
                        null
                    } else {
                        s
                    }
                }.sortedBy { it.created }
            }
            if (found.isEmpty()) return@launch
            for (older in found.dropLast(1)) {
                runCatching { withContext(Dispatchers.IO) { save(older) } }.onSuccess { onSaved?.invoke(it) }
            }
            if (_ui.value.state != State.IDLE) return@launch
            val s = found.last()
            if (s.appendTo != null && library[s.appendTo!!] == null) {
                s.appendTo = null
                s.baseDuration = 0.0
            }
            session = s
            saveState()
            _ui.value = Ui(State.PAUSED, s.duration, emptyList(), s.appendTo,
                "Nahrávka z minula je pozastavená. Můžeš pokračovat, nebo ji uložit.")
        }
    }

    // MARK: Hlasitost a čas

    private fun startMeter() {
        meter?.cancel()
        meter = scope.launch {
            while (isActive) {
                val r = recorder ?: break
                val amplitude = runCatching { r.maxAmplitude }.getOrDefault(0)
                val db = if (amplitude > 0) 20 * log10(amplitude / 32767.0) else -60.0
                val level = ((db + 50) / 50).coerceIn(0.0, 1.0).toFloat()
                val base = session?.duration ?: 0.0
                val now = (SystemClock.elapsedRealtime() - partStarted) / 1000.0
                _ui.update { it.copy(levels = (it.levels + level).takeLast(LEVELS), elapsed = base + now) }
                delay(50)
            }
        }
    }

    companion object {
        const val LEVELS = 72
    }
}

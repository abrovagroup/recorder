package com.abrovagroup.recorder

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.time.Instant

/** Značka nahrávky. Pořadí tady je pořadí v aplikaci (stejné jako v iPhonu). */
enum class Mark(val id: String, val label: String) {
    STAR("star", "Hvězdička"),
    DOLLAR("dollar", "Peníze"),
    IDEA("idea", "Nápad"),
    COMPUTER("computer", "Počítač"),
    ROBOT("robot", "Robot"),
    RED("red", "Červená"),
    YELLOW("yellow", "Žlutá"),
    GREEN("green", "Zelená"),
    BLUE("blue", "Modrá"),
    PURPLE("purple", "Fialová");

    companion object {
        /** Značky v pořadí aplikace, bez opakování a neznámých (z novější verze). */
        fun ordered(ids: Collection<String>): List<Mark> = entries.filter { it.id in ids }
    }
}

/** Co o nahrávce ví Mac kromě zvuku: název, poznámky a značky. */
data class Meta(val title: String?, val notes: String, val marks: List<String>) {
    fun toJson(): JSONObject = JSONObject().apply {
        title?.let { put("title", it) }
        put("notes", notes)
        put("marks", JSONArray(marks))
    }

    companion object {
        fun fromJson(o: JSONObject) = Meta(o.str("title"), o.optString("notes", ""), o.optJSONArray("marks").strings())
    }
}

/** Jedna uložená nahrávka. Zvuk je `<id>.m4a`, popis `<id>.json` vedle něj (stejně jako v iPhonu). */
data class Recording(
    val id: String,
    val created: Long,
    val duration: Double,
    val size: Long,
    val sha256: String,
    val title: String? = null,
    val marks: List<Mark> = emptyList(),
    val notes: String = "",
    /** Kontrolní součet verze, kterou má Mac. Jiný než [sha256] = tahle verze na Mac ještě nedorazila. */
    val uploadedSha: String? = null,
    /** Název, poznámky a značky, jak je má Mac. Null = neví se (po donahrání), pošlou se znovu. */
    val remoteMeta: Meta? = null,
    /** Jméno souboru na Macu. */
    val remoteName: String? = null,
) {
    val meta get() = Meta(title, notes, marks.map { it.id })
    val needsUpload get() = uploadedSha != sha256
    /** Zvuk na Macu je, ale název, poznámky nebo značky jsou jiné. */
    val needsMetaSync get() = !needsUpload && remoteMeta != meta
    val needsSync get() = needsUpload || needsMetaSync
    val isOnMac get() = !needsUpload
    val displayTitle get() = title ?: Fmt.time(created)
    /** První neprázdný řádek poznámek. */
    val notesPreview get() = notes.lineSequence().map { it.trim() }.firstOrNull { it.isNotEmpty() }

    fun toJson(): JSONObject = JSONObject().apply {
        put("id", id)
        put("created", Instant.ofEpochMilli(created).toString())
        put("duration", duration)
        put("size", size)
        put("sha256", sha256)
        put("marks", JSONArray(marks.map { it.id }))
        put("notes", notes)
        title?.let { put("title", it) }
        uploadedSha?.let { put("uploadedSHA", it) }
        remoteMeta?.let { put("remoteMeta", it.toJson()) }
        remoteName?.let { put("remoteName", it) }
    }

    companion object {
        fun fromJson(o: JSONObject): Recording {
            val uploadedSha = o.str("uploadedSHA")
            return Recording(
                id = o.getString("id"),
                created = Instant.parse(o.getString("created")).toEpochMilli(),
                duration = o.getDouble("duration"),
                size = o.getLong("size"),
                sha256 = o.getString("sha256"),
                title = o.str("title"),
                // Dřívější verze znaly jen hvězdičku.
                marks = o.optJSONArray("marks")?.let { Mark.ordered(it.strings()) }
                    ?: if (o.optBoolean("starred", false)) listOf(Mark.STAR) else emptyList(),
                notes = o.optString("notes", ""),
                uploadedSha = uploadedSha,
                // Dřívější verze posílaly na Mac jen název.
                remoteMeta = o.optJSONObject("remoteMeta")?.let { Meta.fromJson(it) }
                    ?: uploadedSha?.let { Meta(o.str("remoteTitle"), "", emptyList()) },
                remoteName = o.str("remoteName"),
            )
        }
    }
}

fun JSONArray?.strings(): List<String> = if (this == null) emptyList() else (0 until length()).mapNotNull { optString(it, null) }

fun JSONObject.str(key: String): String? = if (has(key) && !isNull(key)) getString(key) else null

/** Název bez mezer na krajích; prázdný = žádný. */
fun String.cleanTitle(): String? = trim().take(120).ifEmpty { null }

/** Nahrávky uložené v telefonu. Mění se z hlavního vlákna i z odesílání na pozadí, proto synchronized. */
class Library(private val dir: File) {
    private val _items = MutableStateFlow<List<Recording>>(emptyList())
    val items: StateFlow<List<Recording>> = _items
    /** Stav synchronizace (bez přípony .json, ať se neplete s popisy nahrávek). */
    private val stateFile = File(dir, "sync-state")
    private val deletions = mutableSetOf<String>()
    /** Smazané v telefonu, o kterých to Mac ještě neví. */
    val pendingDeletes: Set<String>
        @Synchronized get() = deletions.toSet()
    /** Pořadové číslo poslední změny na Macu, kterou telefon zná (null = ještě nic). */
    @Volatile
    var cursor: Int? = null
        private set

    init {
        dir.mkdirs()
        reload()
        runCatching {
            val o = JSONObject(stateFile.readText())
            cursor = if (o.has("cursor")) o.getInt("cursor") else null
            deletions += o.optJSONArray("deletions").strings()
        }
    }

    private fun saveState() {
        val o = JSONObject().put("deletions", JSONArray(deletions.toList()))
        cursor?.let { o.put("cursor", it) }
        val tmp = File(dir, "sync-state.tmp")
        tmp.writeText(o.toString())
        tmp.renameTo(stateFile)
    }

    @Synchronized
    fun reload() {
        _items.value = dir.listFiles { f -> f.extension == "json" }.orEmpty().mapNotNull { file ->
            runCatching { Recording.fromJson(JSONObject(file.readText())) }.getOrNull()
                ?.takeIf { audio(it.id).exists() }
        }.sortedByDescending { it.created }
    }

    fun audio(id: String) = File(dir, "$id.m4a")
    private fun meta(id: String) = File(dir, "$id.json")

    operator fun get(id: String): Recording? = _items.value.firstOrNull { it.id == id }

    /** Co je potřeba poslat na Mac, nejstarší první. */
    val pending: List<Recording> get() = _items.value.filter { it.needsSync }.sortedBy { it.created }

    /** Přidá nahrávku, jejíž zvuk už leží v [audio]. */
    @Synchronized
    fun add(recording: Recording) {
        write(recording)
        _items.value = (_items.value.filter { it.id != recording.id } + recording).sortedByDescending { it.created }
    }

    @Synchronized
    fun update(id: String, change: (Recording) -> Recording): Recording? {
        val current = get(id) ?: return null
        val changed = change(current)
        if (changed == current) return current
        write(changed)
        _items.value = _items.value.map { if (it.id == id) changed else it }
        return changed
    }

    fun rename(id: String, title: String) = update(id) { it.copy(title = title.cleanTitle()) }
    fun toggleMark(id: String, mark: Mark) = update(id) {
        val set = it.marks.toSet()
        it.copy(marks = Mark.entries.filter { m -> if (m == mark) m !in set else m in set })
    }

    fun setNotes(id: String, notes: String) = update(id) { it.copy(notes = notes) }

    /**
     * Mac potvrdil verzi [sha] pod názvem [title]. U nové nahrávky má Mac jen název;
     * u nahrazené si nechal dřívější poznámky a značky, ty se pošlou znovu.
     */
    fun markUploaded(id: String, sha: String, title: String?, remoteName: String?, isNew: Boolean) =
        update(id) { it.copy(uploadedSha = sha, remoteMeta = if (isNew) Meta(title, "", emptyList()) else null, remoteName = remoteName) }

    fun markMetaSynced(id: String, meta: Meta, remoteName: String?) =
        update(id) { it.copy(remoteMeta = meta, remoteName = remoteName) }

    /** Mac nahrávku nezná: pošle se znovu celá. */
    fun forgetUpload(id: String) = update(id) { it.copy(uploadedSha = null) }

    /** Nahradí zvuk nahrávky (donahrání). [newAudio] se přesune na místo původního souboru. */
    @Synchronized
    fun replaceAudio(id: String, newAudio: File, duration: Double, size: Long, sha: String) {
        check(get(id) != null) { "Nahrávka zmizela." }
        if (!newAudio.renameTo(audio(id))) {
            newAudio.copyTo(audio(id), overwrite = true)
            newAudio.delete()
        }
        update(id) { it.copy(duration = duration, size = size, sha256 = sha) }
    }

    /** Smazání v telefonu. Když nějakou verzi už má Mac, smaže ji i tam (do Smazané) a v druhém telefonu. */
    @Synchronized
    fun delete(id: String) {
        if (get(id)?.uploadedSha != null) {
            deletions += id
            saveState()
        }
        removeLocal(id)
    }

    /** Smaže jen z tohoto telefonu (smazaná v druhém telefonu). */
    @Synchronized
    fun removeLocal(id: String) {
        meta(id).delete()
        audio(id).delete()
        _items.value = _items.value.filter { it.id != id }
    }

    /** Mac o smazání ví. */
    @Synchronized
    fun confirmDeleted(id: String) {
        deletions -= id
        saveState()
    }

    @Synchronized
    fun setCursor(rev: Int) {
        if (cursor == rev) return
        cursor = rev
        saveState()
    }

    /** Nahrávka z druhého telefonu: zvuk [audioFile] se přesune do knihovny. */
    @Synchronized
    fun addRemote(remote: RemoteRecording, audioFile: File) {
        move(audioFile, audio(remote.id))
        add(
            Recording(
                id = remote.id, created = remote.created, duration = remote.duration, size = remote.size,
                sha256 = remote.sha256, title = remote.meta.title, marks = Mark.ordered(remote.meta.marks),
                notes = remote.meta.notes, uploadedSha = remote.sha256, remoteMeta = remote.meta, remoteName = remote.file,
            )
        )
    }

    /** Donahraná verze z druhého telefonu nahradí zvuk. */
    @Synchronized
    fun applyRemoteAudio(remote: RemoteRecording, audioFile: File) {
        replaceAudio(remote.id, audioFile, remote.duration, remote.size, remote.sha256)
        update(remote.id) { it.copy(uploadedSha = remote.sha256) }
    }

    /**
     * Název, poznámky a značky z Macu. Co se v tomhle telefonu od poslední synchronizace změnilo, zůstane
     * (a pošle se na Mac); ostatní se převezme z Macu.
     */
    fun mergeRemote(remote: RemoteRecording) = update(remote.id) { r ->
        val local = r.meta
        val base = r.remoteMeta
        val merged = if (base == null) local else Meta(
            title = if (local.title == base.title) remote.meta.title else local.title,
            notes = if (local.notes == base.notes) remote.meta.notes else local.notes,
            marks = if (local.marks == base.marks) remote.meta.marks else local.marks,
        )
        r.copy(
            title = merged.title,
            notes = merged.notes,
            marks = Mark.ordered(merged.marks),
            remoteMeta = remote.meta,
            remoteName = remote.file,
            uploadedSha = if (r.sha256 == remote.sha256) remote.sha256 else r.uploadedSha,
        )
    }

    private fun move(from: File, to: File) {
        if (!from.renameTo(to)) {
            from.copyTo(to, overwrite = true)
            from.delete()
        }
    }

    private fun write(recording: Recording) {
        val tmp = File(dir, "${recording.id}.json.tmp")
        tmp.writeText(recording.toJson().toString(2))
        if (!tmp.renameTo(meta(recording.id))) error("Popis nahrávky nejde uložit.")
    }
}

/** SHA-256 souboru (hex) a jeho velikost. */
fun sha256(file: File): Pair<String, Long> {
    val digest = MessageDigest.getInstance("SHA-256")
    var size = 0L
    file.inputStream().use { input ->
        val buffer = ByteArray(1 shl 20)
        while (true) {
            val n = input.read(buffer)
            if (n < 0) break
            digest.update(buffer, 0, n)
            size += n
        }
    }
    return digest.digest().joinToString("") { "%02x".format(it) } to size
}

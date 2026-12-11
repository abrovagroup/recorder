package com.abrovagroup.recorder

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileNotFoundException
import java.util.concurrent.TimeUnit

/**
 * Synchronizace s Macem a přes něj s druhým telefonem: posílá čekající nahrávky a stahuje novinky.
 * Hned po uložení, při otevření aplikace, každou minutu v popředí a přes WorkManager, kdykoli je síť
 * (i když aplikace neběží). Nová nebo donahraná verze se pošle celá, jinak jen název, poznámky a značky.
 */
class SyncEngine(private val context: Context, private val library: Library) {
    enum class Link { NOT_CONFIGURED, UNKNOWN, SEARCHING, ONLINE, OFFLINE, WRONG_CERTIFICATE, UNAUTHORIZED }

    data class State(
        val link: Link,
        val macName: String = "Mac",
        /** Průběh odesílání (0…1) u nahrávky, která se právě posílá. */
        val progress: Map<String, Double> = emptyMap(),
        /** Chyba u nahrávky, kterou Mac odmítl. */
        val failures: Map<String, String> = emptyMap(),
    )

    private var client: MacClient? = MacConfig.load(context)?.let { MacClient(it) }
    private val _state = MutableStateFlow(initialState())
    val state: StateFlow<State> = _state
    private val mutex = Mutex()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    @Volatile
    private var host: String? = null
    /** Nahrávky, které teď synchronizace nesmí smazat ani nahradit (právě se k nim nahrává). */
    var isBusy: (String) -> Boolean = { false }

    private fun initialState() = client?.let { State(Link.UNKNOWN, it.config.name) } ?: State(Link.NOT_CONFIGURED)

    /** Nové nastavení z odkazu recorder://setup. */
    fun configure(config: MacConfig) {
        client = MacClient(config)
        host = null
        _state.value = State(Link.UNKNOWN, config.name)
        kick()
    }

    /** Hned zkusit (aplikace je v popředí), a pro jistotu i přes WorkManager. */
    fun kick() {
        scope.launch { if (!runOnce()) enqueue(context) }
    }

    /** Jeden průchod. Vrací true, když je hotovo (nic nečeká, nebo to Mac odmítl), false = zkusit později. */
    suspend fun runOnce(): Boolean {
        val client = client ?: return true
        if (!mutex.tryLock()) return false
        try {
            return withContext(Dispatchers.IO) { pass(client) }
        } finally {
            mutex.unlock()
        }
    }

    private suspend fun pass(client: MacClient): Boolean {
        var target = host
        val reused = target != null
        if (target == null) {
            _state.update { if (it.link == Link.ONLINE) it else it.copy(link = Link.SEARCHING) }
            target = try {
                client.findHost()
            } catch (e: MacException) {
                _state.update { it.copy(link = if (e.kind == MacException.Kind.WRONG_CERTIFICATE) Link.WRONG_CERTIFICATE else Link.UNAUTHORIZED) }
                return false
            }
            if (target == null) {
                _state.update { it.copy(link = Link.OFFLINE) }
                return library.pending.isEmpty()
            }
            host = target
        }

        // Smazané v telefonu a novinky z Macu (z druhého telefonu). Zároveň ověří, že je Mac pořád k zastižení.
        var pulled = true
        try {
            sendDeletions(client, target)
            pulled = pull(client, target)
        } catch (e: MacException) {
            when (e.kind) {
                MacException.Kind.UNAUTHORIZED, MacException.Kind.WRONG_CERTIFICATE -> {
                    host = null
                    _state.update { it.copy(link = if (e.kind == MacException.Kind.UNAUTHORIZED) Link.UNAUTHORIZED else Link.WRONG_CERTIFICATE) }
                    return false
                }
                else -> pulled = false   // odeslání vlastních nahrávek to nebrzdí
            }
        } catch (e: Exception) {
            host = null
            if (reused) return pass(client)   // Mac je možná na jiné adrese
            _state.update { it.copy(link = Link.OFFLINE) }
            return false
        }
        _state.update { it.copy(link = Link.ONLINE) }

        for (recording in library.pending) {
            val current = library[recording.id]?.takeIf { it.needsSync } ?: continue
            try {
                if (current.needsUpload) {
                    upload(current, client, target)
                } else {
                    try {
                        val meta = current.meta
                        val name = client.updateMeta(current.id, meta, target)
                        library.markMetaSynced(current.id, meta, name)
                    } catch (e: MacException) {
                        if (e.kind != MacException.Kind.REJECTED || e.status != 404) throw e
                        // Mac ji nezná: pošle se celá.
                        library.forgetUpload(current.id)
                        library[current.id]?.let { upload(it, client, target) }
                    }
                }
                _state.update { it.copy(failures = it.failures - current.id) }
            } catch (e: MacException) {
                when (e.kind) {
                    MacException.Kind.REJECTED, MacException.Kind.BAD_RESPONSE ->
                        _state.update { it.copy(failures = it.failures + (current.id to (e.message ?: ""))) }
                    MacException.Kind.UNAUTHORIZED -> {
                        host = null
                        _state.update { it.copy(link = Link.UNAUTHORIZED) }
                        return false
                    }
                    MacException.Kind.WRONG_CERTIFICATE -> {
                        host = null
                        _state.update { it.copy(link = Link.WRONG_CERTIFICATE) }
                        return false
                    }
                }
            } catch (e: FileNotFoundException) {
                // smazaná během odesílání
            } catch (e: Exception) {
                // Síť: Mac přestal odpovídat, příště se adresa hledá znovu.
                host = null
                _state.update { it.copy(link = Link.OFFLINE) }
                return false
            }
        }
        val failures = _state.value.failures
        return pulled && library.pending.none { it.id !in failures }
    }

    private fun sendDeletions(client: MacClient, host: String) {
        for (id in library.pendingDeletes) {
            try {
                client.delete(id, host)
            } catch (e: MacException) {
                if (e.kind != MacException.Kind.REJECTED || e.status != 404) throw e   // 404: Mac ji nezná
            }
            library.confirmDeleted(id)
        }
    }

    /**
     * Stáhne z Macu, co se změnilo v druhém telefonu: nové nahrávky, donahrané verze, název, poznámky,
     * značky a smazání. Úpravy z tohoto telefonu, které Mac ještě nemá, mají přednost. Vrací true, když je vše staženo.
     */
    private fun pull(client: MacClient, host: String): Boolean {
        val (rev, changes) = client.changes(library.cursor, host)
        var complete = true
        for (remote in changes) {
            val id = remote.id
            if (id in library.pendingDeletes) continue
            val local = library[id]
            if (local != null) {
                if (remote.deleted) {
                    // Smazaná v druhém telefonu. Když ji tady mezitím někdo změnil, zůstane a pošle se znovu.
                    if (local.needsSync) continue
                    if (isBusy(id)) complete = false else library.removeLocal(id)
                    continue
                }
                if (remote.sha256 != local.sha256 && !local.needsUpload && remote.available) {
                    if (isBusy(id)) {
                        complete = false
                        continue
                    }
                    val file = File(context.cacheDir, "download-$id.m4a")
                    try {
                        client.download(id, remote.sha256, host, file)
                        library.applyRemoteAudio(remote, file)
                    } catch (e: MacException) {
                        if (e.kind != MacException.Kind.REJECTED) throw e
                        complete = false
                        continue
                    } finally {
                        file.delete()
                    }
                }
                library.mergeRemote(remote)
            } else if (!remote.deleted && remote.available) {
                val file = File(context.cacheDir, "download-$id.m4a")
                try {
                    client.download(id, remote.sha256, host, file)
                    library.addRemote(remote, file)
                } catch (e: MacException) {
                    if (e.kind != MacException.Kind.REJECTED) throw e
                    complete = false
                } finally {
                    file.delete()
                }
            }
        }
        if (complete) library.setCursor(rev)
        return complete
    }

    private fun upload(recording: Recording, client: MacClient, host: String) {
        _state.update { it.copy(progress = it.progress + (recording.id to 0.0)) }
        try {
            val result = client.upload(library.audio(recording.id), recording, host) { value ->
                _state.update { it.copy(progress = it.progress + (recording.id to value)) }
            }
            library.markUploaded(recording.id, recording.sha256, recording.title, result.file, result.isNew)
        } finally {
            _state.update { it.copy(progress = it.progress - recording.id) }
        }
    }

    companion object {
        private const val ONCE = "sync"
        private const val PERIODIC = "sync-periodic"

        private val network = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()

        /** Pokus, až bude síť; při neúspěchu znovu s rostoucím odstupem. */
        fun enqueue(context: Context) {
            val request = OneTimeWorkRequestBuilder<SyncWorker>()
                .setConstraints(network)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(ONCE, ExistingWorkPolicy.KEEP, request)
        }

        /** Pojistka: jednou za čtvrt hodiny, když je síť, i bez otevření aplikace. */
        fun schedulePeriodic(context: Context) {
            val request = PeriodicWorkRequestBuilder<SyncWorker>(15, TimeUnit.MINUTES).setConstraints(network).build()
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(PERIODIC, ExistingPeriodicWorkPolicy.KEEP, request)
        }
    }
}

class SyncWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        // I když nic nečeká: stáhne novinky z iPhonu.
        val app = applicationContext as RecorderApp
        return if (app.sync.runOnce()) Result.success() else Result.retry()
    }
}

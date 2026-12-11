package com.abrovagroup.recorder

import android.content.Context
import android.net.Uri
import android.util.Base64
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.time.Instant
import java.util.Locale
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.X509TrustManager

/**
 * Spojení s Macem. Do aplikace se dostane odkazem recorder://setup?c=… (base64url JSON), který vypíše
 * android/scripts/install-link.sh; v repozitáři ani v APK není.
 */
data class MacConfig(val name: String, val port: Int, val token: String, val pin: String, val hosts: List<String>) {
    companion object {
        private const val KEY = "config"

        private fun prefs(context: Context) = context.getSharedPreferences("mac", Context.MODE_PRIVATE)

        fun load(context: Context): MacConfig? = prefs(context).getString(KEY, null)?.let { parse(it) }

        fun parse(json: String): MacConfig? = runCatching {
            val o = JSONObject(json)
            val list = o.getJSONArray("hosts")
            MacConfig(
                name = o.optString("name", "Mac"),
                port = o.getInt("port"),
                token = o.getString("token"),
                pin = o.getString("pin").lowercase(Locale.ROOT),
                hosts = (0 until list.length()).map { list.getString(it) },
            )
        }.getOrNull()?.takeIf { it.token.length >= 32 && it.pin.matches(Regex("[0-9a-f]{64}")) && it.hosts.isNotEmpty() }

        /**
         * Nastavení z odkazu (bez uložení). Odkaz může otevřít kterákoli aplikace nebo stránka, proto se uloží
         * až po potvrzení v aplikaci ([save]). Null, když odkaz nesedí.
         */
        fun fromLink(uri: Uri): Pair<MacConfig, String>? {
            if (uri.scheme != "recorder" || uri.host != "setup") return null
            val raw = uri.getQueryParameter("c") ?: return null
            val json = runCatching {
                String(Base64.decode(raw, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP), Charsets.UTF_8)
            }.getOrNull() ?: return null
            val config = parse(json) ?: return null
            return config to json
        }

        fun save(context: Context, json: String) {
            prefs(context).edit().putString(KEY, json).apply()
        }
    }
}

class MacException(val kind: Kind, message: String, val status: Int = 0) : Exception(message) {
    enum class Kind { WRONG_CERTIFICATE, UNAUTHORIZED, REJECTED, BAD_RESPONSE }
}

/** HTTPS spojení s Recorder Serverem. Přijme jen certifikát s otiskem z nastavení. */
class MacClient(val config: MacConfig) {
    @Volatile
    private var certificateMismatch = false

    private val socketFactory: SSLSocketFactory = SSLContext.getInstance("TLS").apply {
        init(null, arrayOf(PinningTrustManager()), SecureRandom())
    }.socketFactory

    private inner class PinningTrustManager : X509TrustManager {
        override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) =
            throw CertificateException("Klientské certifikáty se nepoužívají.")

        override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) {
            val leaf = chain.firstOrNull() ?: throw CertificateException("Mac neposlal certifikát.")
            val fingerprint = MessageDigest.getInstance("SHA-256").digest(leaf.encoded).joinToString("") { "%02x".format(it) }
            if (fingerprint != config.pin) {
                certificateMismatch = true
                throw CertificateException("Certifikát Macu nesouhlasí.")
            }
        }

        override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
    }

    private fun open(host: String, path: String, method: String, timeoutMs: Int): HttpsURLConnection {
        val bracketed = if (host.contains(':')) "[$host]" else host
        val connection = URL("https://$bracketed:${config.port}$path").openConnection() as HttpsURLConnection
        connection.sslSocketFactory = socketFactory
        connection.hostnameVerifier = HostnameVerifier { _, _ -> true }   // ověřuje se otisk certifikátu
        connection.requestMethod = method
        connection.connectTimeout = timeoutMs
        connection.readTimeout = timeoutMs
        connection.useCaches = false
        connection.setRequestProperty("Authorization", "Bearer ${config.token}")
        return connection
    }

    /** Ověří, že na adrese odpovídá náš Mac a přijímá klíč. Blokuje, volat mimo hlavní vlákno. */
    fun ping(host: String, timeoutMs: Int = 5000) {
        val connection = open(host, "/v1/ping", "GET", timeoutMs)
        try {
            read(connection)
        } finally {
            connection.disconnect()
        }
    }

    /**
     * Zkusí všechny adresy Macu najednou a vrátí první, která odpoví. Když žádná, vyhodí chybu
     * certifikátu nebo klíče, pokud k nějaké došlo, jinak vrátí null. Na pomalé adresy nečeká.
     */
    suspend fun findHost(timeoutMs: Int = 5000): String? {
        certificateMismatch = false
        var unauthorized = false
        val winner = CompletableDeferred<String?>()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
        val jobs = config.hosts.map { host ->
            scope.launch {
                try {
                    ping(host, timeoutMs)
                    winner.complete(host)
                } catch (e: MacException) {
                    if (e.kind == MacException.Kind.UNAUTHORIZED) unauthorized = true
                } catch (e: Exception) {
                    // nedostupná adresa
                }
            }
        }
        scope.launch {
            jobs.joinAll()
            winner.complete(null)
        }
        val host = winner.await()
        scope.cancel()
        if (host == null) {
            if (certificateMismatch) throw MacException(MacException.Kind.WRONG_CERTIFICATE, "Certifikát Macu nesouhlasí.")
            if (unauthorized) throw MacException(MacException.Kind.UNAUTHORIZED, "Mac nepřijal klíč aplikace.")
        }
        return host
    }

    /** Změny na Macu od [since] (bez něj všechny nahrávky). Vrací nové pořadové číslo a nahrávky. Blokuje. */
    fun changes(since: Int?, host: String): Pair<Int, List<RemoteRecording>> {
        val connection = open(host, "/v1/recordings" + (since?.let { "?since=$it" } ?: ""), "GET", 20_000)
        try {
            val json = read(connection)
            val list = json.optJSONArray("recordings") ?: throw MacException(MacException.Kind.BAD_RESPONSE, "Mac odpověděl nesrozumitelně.")
            val items = (0 until list.length()).mapNotNull { list.optJSONObject(it)?.let(RemoteRecording::fromJson) }
            return json.getInt("rev") to items
        } finally {
            connection.disconnect()
        }
    }

    /** Stáhne zvuk nahrávky do [target] a ověří kontrolní součet. Blokuje. */
    fun download(id: String, sha: String, host: String, target: File) {
        val connection = open(host, "/v1/recordings/$id", "GET", 60_000)
        try {
            val status = try {
                connection.responseCode
            } catch (e: javax.net.ssl.SSLException) {
                if (certificateMismatch) throw MacException(MacException.Kind.WRONG_CERTIFICATE, "Certifikát Macu nesouhlasí.")
                throw e
            }
            if (status != 200) read(connection)   // vyhodí chybu podle odpovědi
            connection.inputStream.use { input -> target.outputStream().use { input.copyTo(it, 64 * 1024) } }
            if (sha256(target).first != sha) {
                target.delete()
                throw MacException(MacException.Kind.REJECTED, "Nahrávka z Macu dorazila poškozená.", 422)
            }
        } finally {
            connection.disconnect()
        }
    }

    /** Smazání v telefonu: Mac ji přesune do Smazané a druhý telefon ji smaže taky. 404 = Mac ji nezná. Blokuje. */
    fun delete(id: String, host: String) {
        val connection = open(host, "/v1/recordings/$id", "DELETE", 20_000)
        try {
            read(connection)
        } finally {
            connection.disconnect()
        }
    }

    /** Nahraje soubor. Vrací jméno, pod kterým ho Mac uložil, a jestli je pro Mac nový. Blokuje. */
    fun upload(file: File, recording: Recording, host: String, progress: (Double) -> Unit): UploadResult {
        val connection = open(host, "/v1/recordings/${recording.id}", "PUT", 60_000)
        try {
            val length = file.length()
            connection.doOutput = true
            connection.setFixedLengthStreamingMode(length)
            connection.setRequestProperty("Content-Type", "audio/mp4")
            connection.setRequestProperty("X-Recorder-SHA256", recording.sha256)
            connection.setRequestProperty("X-Recorder-Created", Instant.ofEpochMilli(recording.created).toString())
            connection.setRequestProperty("X-Recorder-Duration", String.format(Locale.ROOT, "%.3f", recording.duration))
            // Uri.encode kóduje mezeru jako %20 (ne „+“, to by Mac nepřevedl zpět).
            recording.title?.let { connection.setRequestProperty("X-Recorder-Title", Uri.encode(it)) }
            connection.outputStream.use { out ->
                file.inputStream().use { input ->
                    val buffer = ByteArray(64 * 1024)
                    var sent = 0L
                    while (true) {
                        val n = input.read(buffer)
                        if (n < 0) break
                        out.write(buffer, 0, n)
                        sent += n
                        progress(if (length > 0) sent.toDouble() / length else 1.0)
                    }
                }
            }
            val name = read(connection).optString("file").ifEmpty { throw MacException(MacException.Kind.BAD_RESPONSE, "Mac odpověděl nesrozumitelně.") }
            return UploadResult(name, isNew = connection.responseCode == 201)
        } finally {
            connection.disconnect()
        }
    }

    /**
     * Pošle na Mac název, poznámky a značky (POST, HttpURLConnection neumí PATCH).
     * Mac podle názvu přejmenuje soubor. Vrací jméno souboru; 404 = Mac nahrávku nezná.
     */
    fun updateMeta(id: String, meta: Meta, host: String): String {
        val connection = open(host, "/v1/recordings/$id", "POST", 20_000)
        try {
            val body = JSONObject()
                .put("title", meta.title ?: "")
                .put("notes", meta.notes)
                .put("marks", JSONArray(meta.marks))
                .toString().toByteArray(Charsets.UTF_8)
            connection.doOutput = true
            connection.setFixedLengthStreamingMode(body.size)
            connection.setRequestProperty("Content-Type", "application/json")
            connection.outputStream.use { it.write(body) }
            return read(connection).optString("file").ifEmpty { throw MacException(MacException.Kind.BAD_RESPONSE, "Mac odpověděl nesrozumitelně.") }
        } finally {
            connection.disconnect()
        }
    }

    private fun read(connection: HttpURLConnection): JSONObject {
        val status = try {
            connection.responseCode
        } catch (e: javax.net.ssl.SSLException) {
            if (certificateMismatch) throw MacException(MacException.Kind.WRONG_CERTIFICATE, "Certifikát Macu nesouhlasí.")
            throw e
        }
        val stream = if (status >= 400) connection.errorStream else connection.inputStream
        val text = stream?.bufferedReader()?.use { it.readText() } ?: ""
        val json = runCatching { JSONObject(text) }.getOrDefault(JSONObject())
        return when {
            status == 200 || status == 201 ->
                if (json.optBoolean("ok")) json else throw MacException(MacException.Kind.BAD_RESPONSE, "Mac odpověděl nesrozumitelně.")
            status == 401 -> throw MacException(MacException.Kind.UNAUTHORIZED, "Mac nepřijal klíč aplikace.", status)
            else -> throw MacException(MacException.Kind.REJECTED, json.optString("error").ifEmpty { "Mac odpověděl chybou $status." }, status)
        }
    }
}

/** Nahrávka, jak ji zná Mac (pro druhý telefon). */
data class RemoteRecording(
    val id: String,
    val created: Long,
    val duration: Double,
    val size: Long,
    val sha256: String,
    val meta: Meta,
    /** Smazaná v jiném telefonu. */
    val deleted: Boolean,
    /** Soubor na Macu je a jde stáhnout. */
    val available: Boolean,
    val file: String,
) {
    companion object {
        private val hex64 = Regex("[0-9a-f]{64}")

        /** Id i kontrolní součet se ověří: id je jméno souboru v telefonu, nic jiného než UUID projít nesmí. */
        fun fromJson(o: JSONObject): RemoteRecording? = runCatching {
            val id = java.util.UUID.fromString(o.getString("id")).toString().uppercase()
            require(id.equals(o.getString("id"), ignoreCase = true))
            require(hex64.matches(o.getString("sha256")))
            RemoteRecording(
                id = id,
                created = Instant.parse(o.getString("created")).toEpochMilli(),
                duration = o.optDouble("duration", 0.0),
                size = o.optLong("size", 0),
                sha256 = o.getString("sha256"),
                meta = Meta(
                    title = o.str("title")?.cleanTitle(),
                    notes = o.optString("notes", ""),
                    marks = Mark.ordered(o.optJSONArray("marks").strings()).map { it.id },
                ),
                deleted = o.optBoolean("deleted", false),
                available = o.optBoolean("available", false),
                file = o.optString("file", ""),
            )
        }.getOrNull()
    }
}

/** Výsledek nahrání: jméno souboru na Macu a jestli ji Mac dosud neměl (201). */
data class UploadResult(val file: String, val isNew: Boolean)

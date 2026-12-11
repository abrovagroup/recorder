package com.abrovagroup.recorder

import android.app.Application
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import java.io.File

/** Drží aplikaci naživu, dokud je nahrávka rozpracovaná, i se zhasnutou obrazovkou. Notifikace ji ovládá. */
class RecordingService : Service() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var watch: Job? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val app = application as RecorderApp
        when (intent?.action) {
            ACTION_PAUSE -> app.recorder.pause()
            ACTION_RESUME -> app.recorder.resume()
            ACTION_SAVE -> app.recorder.finish()
        }
        val ui = app.recorder.ui.value
        if (!ui.active) {
            stopSelf()
            return START_NOT_STICKY
        }
        ServiceCompat.startForeground(this, NOTIFICATION, notification(ui), ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
        if (watch == null) {
            watch = scope.launch {
                app.recorder.ui.map { it.state to it.appendingTo }.distinctUntilChanged().collect {
                    val now = app.recorder.ui.value
                    if (!now.active) {
                        ServiceCompat.stopForeground(this@RecordingService, ServiceCompat.STOP_FOREGROUND_REMOVE)
                        stopSelf()
                    } else {
                        getSystemService(NotificationManager::class.java).notify(NOTIFICATION, notification(now))
                    }
                }
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    private fun notification(ui: RecorderEngine.Ui): Notification {
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(
                when (ui.state) {
                    RecorderEngine.State.RECORDING -> if (ui.appendingTo != null) "Donahrávání" else "Nahrává se"
                    RecorderEngine.State.PAUSED -> "Pozastaveno"
                    else -> "Ukládám…"
                }
            )
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
        when (ui.state) {
            RecorderEngine.State.RECORDING -> builder.addAction(0, "Pozastavit", action(ACTION_PAUSE))
            RecorderEngine.State.PAUSED -> builder.addAction(0, "Pokračovat", action(ACTION_RESUME))
            else -> {}
        }
        if (ui.state != RecorderEngine.State.SAVING) builder.addAction(0, "Uložit", action(ACTION_SAVE))
        return builder.build()
    }

    private fun action(name: String) = PendingIntent.getService(
        this, name.hashCode(), Intent(this, RecordingService::class.java).setAction(name), PendingIntent.FLAG_IMMUTABLE,
    )

    companion object {
        private const val CHANNEL = "recording"
        private const val NOTIFICATION = 1
        private const val ACTION_PAUSE = "pause"
        private const val ACTION_RESUME = "resume"
        private const val ACTION_SAVE = "save"

        fun createChannel(context: Context) {
            val channel = NotificationChannel(CHANNEL, "Nahrávání", NotificationManager.IMPORTANCE_LOW)
            context.getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }

        fun start(context: Context) {
            runCatching { ContextCompat.startForegroundService(context, Intent(context, RecordingService::class.java)) }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, RecordingService::class.java))
        }
    }
}

/** Jedna instance všeho pro celou aplikaci: obrazovku, službu nahrávání i odesílání na pozadí. */
class RecorderApp : Application() {
    lateinit var library: Library
        private set
    lateinit var recorder: RecorderEngine
        private set
    lateinit var player: Player
        private set
    lateinit var sync: SyncEngine
        private set

    override fun onCreate() {
        super.onCreate()
        library = Library(File(filesDir, "recordings"))
        recorder = RecorderEngine(this, library, File(filesDir, "active"))
        player = Player(this)
        sync = SyncEngine(this, library)
        recorder.onSaved = { sync.kick() }
        sync.isBusy = { id -> recorder.ui.value.appendingTo == id }
        RecordingService.createChannel(this)
        recorder.restore()
        SyncEngine.schedulePeriodic(this)
    }
}

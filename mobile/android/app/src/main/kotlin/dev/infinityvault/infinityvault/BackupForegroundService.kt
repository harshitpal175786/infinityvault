package dev.infinityvault.infinityvault

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.os.IBinder
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

// User-started sessions keep the existing Flutter engine and TDLib owner.
// Scheduled work remains with WorkManager and never starts this service.
class BackupForegroundService : Service() {
    companion object {
        private const val CHANNEL = "infinityvault_backup"
        private const val ID = 4107
        private const val PAUSE = "pause"
        private const val RESUME = "resume"
        private var bridge: MethodChannel? = null
        private var running: BackupForegroundService? = null
        private var starting: MethodChannel.Result? = null

        fun attach(context: Context, messenger: BinaryMessenger) {
            val app = context.applicationContext
            bridge = MethodChannel(messenger, "dev.infinityvault/backup").apply {
                setMethodCallHandler { call, result ->
                    try {
                        when (call.method) {
                            "conditions" -> {
                                val network = requireNotNull(app.getSystemService(ConnectivityManager::class.java))
                                val caps = network.getNetworkCapabilities(network.activeNetwork)
                                val wifi = caps != null &&
                                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) &&
                                    (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                                     caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
                                val charging = app.getSystemService(BatteryManager::class.java)?.isCharging == true
                                result.success(when {
                                    caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) != true -> "Waiting for network"
                                    call.argument<Boolean>("wifi") == true && !wifi -> "Waiting for unmetered Wi-Fi"
                                    call.argument<Boolean>("charging") == true && !charging -> "Waiting for charging"
                                    else -> ""
                                })
                            }
                            "start" -> {
                                if (running != null) {
                                    result.success(true)
                                } else {
                                    check(starting == null)
                                    app.startForegroundService(Intent(app, BackupForegroundService::class.java))
                                    starting = result
                                }
                            }
                            "update" -> {
                                running?.publish(
                                    call.argument<String>("text") ?: "Checking queue…",
                                    call.argument<Int>("done") ?: 0,
                                    call.argument<Int>("total") ?: 0
                                )
                                result.success(null)
                            }
                            "finish" -> {
                                running?.finishSession(call.argument<Boolean>("paused") == true)
                                result.success(null)
                            }
                            else -> result.notImplemented()
                        }
                    } catch (e: Exception) {
                        result.error("BACKUP_SERVICE", e.message, null)
                    }
                }
            }
        }

        fun detach(context: Context) {
            bridge?.setMethodCallHandler(null)
            bridge = null
            starting?.success(false)
            starting = null
            running?.finishSession(false)
            context.getSystemService(NotificationManager::class.java)?.cancel(ID)
        }
    }

    private val notifications by lazy { requireNotNull(getSystemService(NotificationManager::class.java)) }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == PAUSE && running === this) {
            bridge?.invokeMethod(PAUSE, null)
            return START_NOT_STICKY
        }
        try {
            notifications.createNotificationChannel(
                NotificationChannel(CHANNEL, "Vault backup", NotificationManager.IMPORTANCE_LOW)
            )
            val initial = notification("Checking backup queue…")
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(ID, initial, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else startForeground(ID, initial)
            running = this
            starting?.success(true)
            starting = null
            if (bridge == null || intent?.action == PAUSE) {
                finishSession(false)
            } else if (intent?.action == RESUME) {
                bridge?.invokeMethod(RESUME, null, object : MethodChannel.Result {
                    override fun success(result: Any?) {}
                    override fun error(code: String, message: String?, details: Any?) = finishSession(false)
                    override fun notImplemented() = finishSession(false)
                })
            }
        } catch (e: Exception) {
            starting?.error("BACKUP_SERVICE", e.message, null)
            starting = null
            stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun notification(text: String, done: Int = 0, total: Int = 0, paused: Boolean = false): Notification {
        val intent = Intent(this, BackupForegroundService::class.java).setAction(if (paused) RESUME else PAUSE)
        val options = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        val action = PendingIntent.getForegroundService(this, 1, intent, options)
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP), options)
        val builder = Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle(if (paused) "Backup paused" else "InfinityVault backup")
            .setContentText(text)
            .setContentIntent(open)
            .setOnlyAlertOnce(true)
            .setOngoing(!paused)
            .addAction(Notification.Action.Builder(null, if (paused) "Resume" else "Pause", action).build())
        if (!paused) builder.setProgress(total, done.coerceIn(0, total), total == 0)
        return builder.build()
    }

    private fun publish(text: String, done: Int, total: Int) {
        notifications.notify(ID, notification(text, done, total))
    }

    private fun finishSession(paused: Boolean) {
        if (running !== this) return
        running = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
        if (paused && bridge != null) {
            notifications.notify(ID, notification("Remaining items are queued", paused = true))
        }
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        bridge?.invokeMethod(PAUSE, null)
        finishSession(false)
    }

    override fun onDestroy() {
        if (running === this) running = null
        super.onDestroy()
    }
}

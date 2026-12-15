package dev.infinityvault.infinityvault

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.media.MediaMetadataRetriever
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.roundToInt

class MainActivity : FlutterFragmentActivity() {
    private var videos: VideoBridge? = null
    private val workerExecutor = Executors.newFixedThreadPool(2)
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        videos = VideoBridge(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.infinityvault/media_tools"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "canPrefetchPhotos" -> {
                    val network = getSystemService(ConnectivityManager::class.java)
                    val caps = network.getNetworkCapabilities(network.activeNetwork)
                    result.success(
                        caps != null &&
                            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) &&
                            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) &&
                            (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
                    )
                }
                "createImageThumbnail" -> {
                    val sourcePath = call.argument<String>("sourcePath")
                    val thumbPath = call.argument<String>("thumbPath")
                    val microPath = call.argument<String>("microPath")
                    val maxEdge = call.argument<Int>("maxEdge") ?: 400
                    val microEdge = call.argument<Int>("microEdge") ?: 32
                    val thumbQuality = call.argument<Int>("thumbQuality") ?: 80
                    val microQuality = call.argument<Int>("microQuality") ?: 45

                    if (sourcePath.isNullOrEmpty() || thumbPath.isNullOrEmpty()) {
                        result.error("INVALID_ARGS", "Missing sourcePath or thumbPath", null)
                        return@setMethodCallHandler
                    }

                    workerExecutor.execute {
                        try {
                            val ok = generateImageThumbnails(
                                sourcePath = sourcePath,
                                thumbPath = thumbPath,
                                microPath = microPath,
                                maxEdge = maxEdge,
                                microEdge = microEdge,
                                thumbQuality = thumbQuality,
                                microQuality = microQuality
                            )
                            mainHandler.post { result.success(ok) }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error("THUMB_ERROR", t.message ?: "Failed to create thumbnail", null)
                            }
                        }
                    }
                }

                "createVideoThumbnail" -> {
                    val sourcePath = call.argument<String>("sourcePath")
                    val thumbPath = call.argument<String>("thumbPath")
                    val microPath = call.argument<String>("microPath")
                    val maxEdge = call.argument<Int>("maxEdge") ?: 400
                    val microEdge = call.argument<Int>("microEdge") ?: 32
                    val thumbQuality = call.argument<Int>("thumbQuality") ?: 80
                    val microQuality = call.argument<Int>("microQuality") ?: 45

                    if (sourcePath.isNullOrEmpty() || thumbPath.isNullOrEmpty()) {
                        result.error("INVALID_ARGS", "Missing sourcePath or thumbPath", null)
                        return@setMethodCallHandler
                    }

                    workerExecutor.execute {
                        try {
                            val ok = generateVideoThumbnails(
                                sourcePath = sourcePath,
                                thumbPath = thumbPath,
                                microPath = microPath,
                                maxEdge = maxEdge,
                                microEdge = microEdge,
                                thumbQuality = thumbQuality,
                                microQuality = microQuality
                            )
                            mainHandler.post { result.success(ok) }
                        } catch (t: Throwable) {
                            mainHandler.post {
                                result.error("VIDEO_THUMB_ERROR", t.message ?: "Failed to extract video frame", null)
                            }
                        }
                    }
                }

                "showBackupNotification" -> {
                    val title = call.argument<String>("title") ?: "InfinityVault Backup"
                    val body = call.argument<String>("body") ?: "Backing up media…"
                    val progress = call.argument<Int>("progress") ?: 0
                    val max = call.argument<Int>("max") ?: 0
                    val ongoing = call.argument<Boolean>("ongoing") ?: true
                    showBackupNotification(title, body, progress, max, ongoing)
                    result.success(true)
                }

                "dismissBackupNotification" -> {
                    dismissBackupNotification()
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun showBackupNotification(
        title: String,
        body: String,
        progress: Int,
        max: Int,
        ongoing: Boolean
    ) {
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val channelId = "infinityvault_backup"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                channelId,
                "Vault Backup Progress",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Shows progress while backing up photos and videos to Telegram."
                setShowBadge(false)
            }
            manager.createNotificationChannel(channel)
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        builder.setSmallIcon(applicationInfo.icon)
            .setContentTitle(title)
            .setContentText(body)
            .setOnlyAlertOnce(true)
            .setOngoing(ongoing)
            .setAutoCancel(!ongoing)
        if (ongoing && max > 0) {
            builder.setProgress(max, progress.coerceIn(0, max), false)
        } else if (ongoing) {
            builder.setProgress(0, 0, true)
        } else {
            builder.setProgress(0, 0, false)
        }
        manager.notify(BACKUP_NOTIFICATION_ID, builder.build())
    }

    private fun dismissBackupNotification() {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        manager.cancel(BACKUP_NOTIFICATION_ID)
    }

    companion object {
        private const val BACKUP_NOTIFICATION_ID = 4107
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        videos?.close()
        videos = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        workerExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun generateImageThumbnails(
        sourcePath: String,
        thumbPath: String,
        microPath: String?,
        maxEdge: Int,
        microEdge: Int,
        thumbQuality: Int,
        microQuality: Int
    ): Boolean {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(sourcePath, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return false

        var sampleSize = 1
        val longest = max(bounds.outWidth, bounds.outHeight)
        while ((longest / sampleSize) > maxEdge * 2) {
            sampleSize *= 2
        }

        val decodeOpts = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = BitmapFactory.decodeFile(sourcePath, decodeOpts) ?: return false
        val oriented = applyExifOrientation(decoded, sourcePath)
        if (oriented !== decoded) {
            decoded.recycle()
        }

        return try {
            writeScaledThumbnails(
                sourceBitmap = oriented,
                thumbPath = thumbPath,
                microPath = microPath,
                maxEdge = maxEdge,
                microEdge = microEdge,
                thumbQuality = thumbQuality,
                microQuality = microQuality
            )
            true
        } finally {
            oriented.recycle()
        }
    }

    private fun generateVideoThumbnails(
        sourcePath: String,
        thumbPath: String,
        microPath: String?,
        maxEdge: Int,
        microEdge: Int,
        thumbQuality: Int,
        microQuality: Int
    ): Boolean {
        val retriever = MediaMetadataRetriever()
        val frame: Bitmap = try {
            retriever.setDataSource(sourcePath)
            retriever.getFrameAtTime(1_000_000L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: retriever.getFrameAtTime(0L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: return false
        } finally {
            try {
                retriever.release()
            } catch (_: Throwable) {
            }
        }

        return try {
            writeScaledThumbnails(
                sourceBitmap = frame,
                thumbPath = thumbPath,
                microPath = microPath,
                maxEdge = maxEdge,
                microEdge = microEdge,
                thumbQuality = thumbQuality,
                microQuality = microQuality
            )
            true
        } finally {
            frame.recycle()
        }
    }

    private fun writeScaledThumbnails(
        sourceBitmap: Bitmap,
        thumbPath: String,
        microPath: String?,
        maxEdge: Int,
        microEdge: Int,
        thumbQuality: Int,
        microQuality: Int
    ) {
        val thumbBitmap = scaleDown(sourceBitmap, maxEdge)
        try {
            saveJpegAtomic(thumbBitmap, File(thumbPath), thumbQuality)
            if (!microPath.isNullOrEmpty()) {
                val microBitmap = scaleDown(thumbBitmap, microEdge)
                try {
                    saveJpegAtomic(microBitmap, File(microPath), microQuality)
                } finally {
                    if (microBitmap !== thumbBitmap) {
                        microBitmap.recycle()
                    }
                }
            }
        } finally {
            if (thumbBitmap !== sourceBitmap) {
                thumbBitmap.recycle()
            }
        }
    }

    private fun scaleDown(bitmap: Bitmap, maxEdge: Int): Bitmap {
        val w = bitmap.width
        val h = bitmap.height
        if (w <= maxEdge && h <= maxEdge) return bitmap
        val scale = maxEdge.toFloat() / max(w, h).toFloat()
        val targetW = max(1, (w * scale).roundToInt())
        val targetH = max(1, (h * scale).roundToInt())
        return Bitmap.createScaledBitmap(bitmap, targetW, targetH, true)
    }

    private fun applyExifOrientation(bitmap: Bitmap, path: String): Bitmap {
        val orientation = try {
            ExifInterface(path).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL
            )
        } catch (_: Throwable) {
            ExifInterface.ORIENTATION_NORMAL
        }
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f)
                matrix.postScale(-1f, 1f)
            }
            else -> return bitmap
        }
        return Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
    }

    private fun saveJpegAtomic(bitmap: Bitmap, target: File, quality: Int) {
        target.parentFile?.mkdirs()
        val part = File("${target.path}.part")
        if (part.exists()) part.delete()
        FileOutputStream(part).use { out ->
            bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
            out.flush()
        }
        if (target.exists()) target.delete()
        if (!part.renameTo(target)) {
            part.copyTo(target, overwrite = true)
            part.delete()
        }
    }
}

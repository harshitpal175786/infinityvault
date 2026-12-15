package dev.infinityvault.infinityvault

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.net.Uri
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.ProxyFileDescriptorCallback
import android.os.storage.StorageManager
import android.system.ErrnoException
import android.system.OsConstants
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.Presentation
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.Transformer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

// Only this application's player can open these short-lived, read-only URIs.
class VideoRangeProvider : ContentProvider() {
    companion object {
        internal val sources = ConcurrentHashMap<String, VideoSource>()
    }

    override fun onCreate() = true
    override fun getType(uri: Uri) = sources[uri.lastPathSegment ?: ""]?.mime
    override fun query(uri: Uri, projection: Array<out String>?, selection: String?,
                       selectionArgs: Array<out String>?, sortOrder: String?): Cursor? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?) = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?,
                        selectionArgs: Array<out String>?) = 0

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw FileNotFoundException()
        val source = sources[uri.lastPathSegment ?: ""] ?: throw FileNotFoundException()
        val storage = context?.getSystemService(StorageManager::class.java) ?: throw FileNotFoundException()
        return storage.openProxyFileDescriptor(ParcelFileDescriptor.MODE_READ_ONLY,
            object : ProxyFileDescriptorCallback() {
                override fun onGetSize() = source.length
                override fun onRead(offset: Long, size: Int, data: ByteArray) = source.read(offset, size, data)
                override fun onRelease() {}
            }, source.reader)
    }
}

internal class VideoSource(
    private val channel: MethodChannel,
    private val id: String,
    val length: Long,
    val mime: String
) {
    private val thread = HandlerThread("InfinityVaultVideo").apply { start() }
    val reader = Handler(thread.looper)
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var closed = false
    @Volatile private var pending: CompletableFuture<ByteArray>? = null
    private var start = -1L
    private var buffer = ByteArray(0)

    // ExoPlayer reads from a seekable descriptor. Block only its IO thread.
    fun read(offset: Long, size: Int, data: ByteArray): Int {
        if (closed || offset < 0) throw ErrnoException("read", OsConstants.EIO)
        if (offset >= length || size == 0) return 0
        if (offset < start || offset >= start + buffer.size) {
            val next = CompletableFuture<ByteArray>()
            pending = next
            main.post {
                if (closed || pending !== next) {
                    next.cancel(false)
                    return@post
                }
                channel.invokeMethod("read", mapOf("id" to id, "offset" to offset),
                    object : MethodChannel.Result {
                        override fun success(result: Any?) {
                            next.complete(result as? ByteArray ?: ByteArray(0))
                        }
                        override fun error(code: String, message: String?, details: Any?) { next.cancel(false) }
                        override fun notImplemented() { next.cancel(false) }
                    })
            }
            try {
                buffer = next.get(14, TimeUnit.SECONDS)
                start = offset
            } catch (_: Exception) {
                throw ErrnoException("read", OsConstants.EIO)
            } finally {
                pending = null
            }
        }
        val index = (offset - start).toInt()
        val count = minOf(size, data.size, buffer.size - index)
        if (closed || count <= 0) throw ErrnoException("read", OsConstants.EIO)
        buffer.copyInto(data, 0, index, index + count)
        return count
    }

    fun close() {
        closed = true
        pending?.cancel(false)
        thread.quitSafely()
    }
}

@androidx.annotation.OptIn(UnstableApi::class)
internal class VideoBridge(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "dev.infinityvault/video")
    private val ids = mutableSetOf<String>()
    private var exporter: Transformer? = null
    private var exporting: MethodChannel.Result? = null

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "open" -> {
                        val id = requireNotNull(call.argument<String>("id"))
                        val length = requireNotNull(call.argument<Number>("size")).toLong()
                        val mime = requireNotNull(call.argument<String>("mime"))
                        require(length > 0 && ids.add(id))
                        VideoRangeProvider.sources[id] = VideoSource(channel, id, length, mime)
                        result.success("content://${context.packageName}.video/$id")
                    }
                    "close" -> {
                        val id = requireNotNull(call.argument<String>("id"))
                        if (ids.remove(id)) VideoRangeProvider.sources.remove(id)?.close()
                        result.success(null)
                    }
                    "preview" -> export(
                        requireNotNull(call.argument<String>("source")),
                        requireNotNull(call.argument<String>("output")),
                        call.argument<Boolean>("portrait") == true, result)
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("VIDEO_ERROR", error.message, null)
            }
        }
    }

    private fun export(source: String, output: String, portrait: Boolean, reply: MethodChannel.Result) {
        check(exporter == null)
        val size = Presentation.createForWidthAndHeight(
            if (portrait) 720 else 1280, if (portrait) 1280 else 720, Presentation.LAYOUT_SCALE_TO_FIT)
        val item = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(File(source))))
            .setEffects(Effects(emptyList(), listOf(size))).build()
        val transformer = Transformer.Builder(context)
            .setVideoMimeType(MimeTypes.VIDEO_H264)
            .setAudioMimeType(MimeTypes.AUDIO_AAC)
            .addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                    finish(reply, true)
                }
                override fun onError(composition: Composition, exportResult: ExportResult,
                                     exportException: ExportException) {
                    finish(reply, false)
                }
            }).build()
        exporter = transformer
        exporting = reply
        try {
            transformer.start(item, output)
        } catch (_: Exception) {
            finish(reply, false)
        }
    }

    private fun finish(reply: MethodChannel.Result, ok: Boolean) {
        if (exporting !== reply) return
        exporting = null
        exporter = null
        reply.success(ok)
    }

    fun close() {
        ids.forEach { VideoRangeProvider.sources.remove(it)?.close() }
        ids.clear()
        exporter?.cancel()
        exporting?.let { finish(it, false) }
        channel.setMethodCallHandler(null)
    }
}

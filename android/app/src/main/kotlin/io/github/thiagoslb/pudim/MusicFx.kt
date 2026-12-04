package io.github.thiagoslb.pudim

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.audiofx.Visualizer
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.ByteArrayOutputStream
import java.nio.ByteOrder
import java.util.Collections
import java.util.concurrent.Executors
import kotlin.math.hypot
import kotlin.math.min

/**
 * Music-reactive visual effects (lib/audio/fx).
 *
 * "pudim/musicfx":
 *  - decode {id, path | url, rate, maxSeconds}: the track as mono 16-bit PCM at `rate` Hz, decoded
 *    with MediaExtractor/MediaCodec on a background thread (Dart computes the beat envelope).
 *    Nothing is played or recorded; the bytes stay in memory and go only to Dart.
 *  - cancel {id}; powerSave; hasPermission; requestPermission ("granted" | "denied" | "blocked");
 *    openSettings.
 * "pudim/musicfx/live" (opt-in): band levels of what this app's own player is playing, from
 *    android.media.audiofx.Visualizer on its audio session (needs RECORD_AUDIO, asked only when the
 *    user turns live effects on). Each event: FloatArray of 8 band magnitudes, ~20 per second.
 */
class MusicFxPlugin :
    FlutterPlugin,
    ActivityAware,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler,
    PluginRegistry.RequestPermissionsResultListener {

    private var channel: MethodChannel? = null
    private var events: EventChannel? = null
    private var context: Context? = null
    private var activity: ActivityPluginBinding? = null
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val cancelled = Collections.synchronizedSet(HashSet<Int>())
    private var pendingPermission: MethodChannel.Result? = null
    private var visualizer: Visualizer? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "pudim/musicfx").also {
            it.setMethodCallHandler(this)
        }
        events = EventChannel(binding.binaryMessenger, "pudim/musicfx/live").also {
            it.setStreamHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        stopLive()
        channel?.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        worker.shutdownNow()
        context = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivity() {
        activity?.removeRequestPermissionsResultListener(this)
        activity = null
        pendingPermission?.success("denied")
        pendingPermission = null
        stopLive() // the screen is gone: never keep listening without it
    }

    override fun onDetachedFromActivityForConfigChanges() {
        // Same screen coming back (rotation): keep the live stream, only drop the listener.
        activity?.removeRequestPermissionsResultListener(this)
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "decode" -> {
                val id = call.argument<Int>("id") ?: 0
                val path = call.argument<String>("path")
                val url = call.argument<String>("url")
                val rate = call.argument<Int>("rate") ?: 11025
                val maxSeconds = call.argument<Int>("maxSeconds") ?: 1200
                worker.execute {
                    try {
                        val pcm = decode(id, path, url, rate, maxSeconds)
                        main.post { result.success(pcm) }
                    } catch (e: Throwable) {
                        // No URL in the message: it carries the access token.
                        main.post { result.error("decode", e.javaClass.simpleName, null) }
                    } finally {
                        cancelled.remove(id)
                    }
                }
            }
            "cancel" -> {
                call.argument<Int>("id")?.let { cancelled.add(it) }
                result.success(null)
            }
            "powerSave" -> {
                val pm = context?.getSystemService(Context.POWER_SERVICE) as PowerManager?
                result.success(pm?.isPowerSaveMode == true)
            }
            "hasPermission" -> result.success(hasPermission())
            "requestPermission" -> requestPermission(result)
            "openSettings" -> {
                val ctx = activity?.activity ?: context
                if (ctx != null) {
                    val i = Intent(
                        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.fromParts("package", ctx.packageName, null),
                    )
                    if (ctx !is Activity) i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    ctx.startActivity(i)
                }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    // ---------- decoding ----------

    private fun decode(id: Int, path: String?, url: String?, rate: Int, maxSeconds: Int): ByteArray? {
        val ex = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            when {
                path != null -> ex.setDataSource(path)
                url != null -> ex.setDataSource(url, emptyMap<String, String>())
                else -> return null
            }
            var track = -1
            for (i in 0 until ex.trackCount) {
                val mime = ex.getTrackFormat(i).getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) { track = i; break }
            }
            if (track < 0) return null
            ex.selectTrack(track)
            val format = ex.getTrackFormat(track)
            if (format.containsKey(MediaFormat.KEY_DURATION) &&
                format.getLong(MediaFormat.KEY_DURATION) > maxSeconds * 1_000_000L
            ) return null // a long mix or audiobook: not worth it
            var srcRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            // Encoder priming (MP3/AAC) that the player trims: drop it too so beats line up.
            var skip = if (Build.VERSION.SDK_INT >= 30 && format.containsKey(MediaFormat.KEY_ENCODER_DELAY)) {
                format.getInteger(MediaFormat.KEY_ENCODER_DELAY).toLong() * channels
            } else 0L
            val c = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
            codec = c
            c.configure(format, null, null, 0)
            c.start()
            var float = false
            val out = ByteArrayOutputStream(maxSeconds.coerceAtMost(600) * rate)
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            // Downmix + box-filter resample to `rate` (plenty for loudness and attacks).
            var acc = 0.0
            var accN = 0
            var phase = 0L
            var mono = 0.0
            var ch = 0
            val limit = maxSeconds.toLong() * rate * 2
            while (true) {
                if (id in cancelled) return null
                if (!inputDone) {
                    val ii = c.dequeueInputBuffer(10_000)
                    if (ii >= 0) {
                        val buf = c.getInputBuffer(ii)!!
                        val n = ex.readSampleData(buf, 0)
                        if (n < 0) {
                            c.queueInputBuffer(ii, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            c.queueInputBuffer(ii, 0, n, ex.sampleTime, 0)
                            ex.advance()
                        }
                    }
                }
                val oi = c.dequeueOutputBuffer(info, 10_000)
                if (oi == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    val f = c.outputFormat
                    srcRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    float = Build.VERSION.SDK_INT >= 24 && f.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                        f.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                    continue
                }
                if (oi < 0) continue
                val buf = c.getOutputBuffer(oi)
                if (buf != null && info.size > 0) {
                    buf.position(info.offset)
                    buf.limit(info.offset + info.size)
                    buf.order(ByteOrder.nativeOrder())
                    val count = if (float) info.size / 4 else info.size / 2
                    for (k in 0 until count) {
                        val v = if (float) buf.float.toDouble() else buf.short / 32768.0
                        if (skip > 0) { skip--; continue }
                        mono += v
                        if (++ch < channels) continue
                        acc += mono / channels
                        mono = 0.0
                        ch = 0
                        accN++
                        phase += rate
                        if (phase >= srcRate) {
                            phase -= srcRate
                            val s = (acc / accN * 32767).toInt().coerceIn(-32768, 32767)
                            out.write(s and 0xff)
                            out.write((s shr 8) and 0xff)
                            acc = 0.0
                            accN = 0
                        }
                    }
                }
                c.releaseOutputBuffer(oi, false)
                if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                if (out.size() > limit) break
            }
            return out.toByteArray()
        } finally {
            try { codec?.stop() } catch (_: Throwable) {}
            try { codec?.release() } catch (_: Throwable) {}
            ex.release()
        }
    }

    // ---------- live (Visualizer) ----------

    private fun hasPermission(): Boolean {
        val ctx = context ?: return false
        return ctx.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun requestPermission(result: MethodChannel.Result) {
        if (hasPermission()) { result.success("granted"); return }
        val act = activity?.activity
        if (act == null || pendingPermission != null) { result.success("denied"); return }
        pendingPermission = result
        act.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQUEST)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST) return false
        val r = pendingPermission ?: return true
        pendingPermission = null
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        val act = activity?.activity
        r.success(
            when {
                granted -> "granted"
                // Denied with "don't ask again" (or twice): only the system settings can change it.
                act != null && !act.shouldShowRequestPermissionRationale(Manifest.permission.RECORD_AUDIO) -> "blocked"
                else -> "denied"
            },
        )
        return true
    }

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
        stopLive()
        val session = (arguments as? Map<*, *>)?.get("session") as? Int ?: 0
        // Session 0 would be the whole device's output mix: never. Only this app's player.
        if (session <= 0 || !hasPermission()) {
            sink.error("unavailable", null, null)
            return
        }
        try {
            val v = Visualizer(session)
            v.enabled = false
            val range = Visualizer.getCaptureSizeRange()
            v.captureSize = min(1024, range[1]).coerceAtLeast(range[0])
            v.scalingMode = Visualizer.SCALING_MODE_NORMALIZED // independent of the volume
            val bands = FloatArray(8)
            v.setDataCaptureListener(
                object : Visualizer.OnDataCaptureListener {
                    override fun onWaveFormDataCapture(vis: Visualizer?, w: ByteArray?, rate: Int) {}
                    override fun onFftDataCapture(vis: Visualizer?, fft: ByteArray?, rate: Int) {
                        if (fft == null) return
                        bandLevels(fft, rate / 1000.0, bands)
                        sink.success(bands.copyOf())
                    }
                },
                Visualizer.getMaxCaptureRate(),
                false,
                true,
            )
            v.enabled = true
            visualizer = v
        } catch (e: Throwable) {
            // Busy (another app holds it) or not supported on this device.
            sink.error("unavailable", e.javaClass.simpleName, null)
        }
    }

    override fun onCancel(arguments: Any?) = stopLive()

    private fun stopLive() {
        visualizer?.let {
            try { it.enabled = false } catch (_: Throwable) {}
            try { it.release() } catch (_: Throwable) {}
        }
        visualizer = null
    }

    companion object {
        private const val REQUEST = 0x5f1
        private val EDGES = doubleArrayOf(25.0, 60.0, 120.0, 250.0, 500.0, 1000.0, 2000.0, 3500.0, 16000.0)

        /** Mean magnitude per band from Visualizer FFT bytes (DC, Nyquist, then re/im pairs). */
        fun bandLevels(fft: ByteArray, sampleRate: Double, out: FloatArray) {
            val n = fft.size // = capture size
            val sum = DoubleArray(out.size)
            val cnt = IntArray(out.size)
            val binHz = sampleRate / n
            var b = 0
            for (k in 1 until n / 2) {
                val hz = k * binHz
                if (hz < EDGES[0]) continue
                while (b < out.size - 1 && hz >= EDGES[b + 1]) b++
                if (hz >= EDGES[out.size]) break
                sum[b] += hypot(fft[2 * k].toDouble(), fft[2 * k + 1].toDouble())
                cnt[b]++
            }
            for (i in out.indices) out[i] = if (cnt[i] == 0) 0f else (sum[i] / cnt[i]).toFloat()
        }
    }
}

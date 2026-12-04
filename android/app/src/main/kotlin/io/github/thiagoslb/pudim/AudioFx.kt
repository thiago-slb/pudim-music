package io.github.thiagoslb.pudim

import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.media.audiofx.BassBoost
import android.media.audiofx.Equalizer
import android.media.audiofx.LoudnessEnhancer
import android.media.audiofx.Virtualizer
import android.os.Build
import android.provider.Settings
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Bass boost and surround (virtualizer) on the player's audio session, plus what the device
 * offers (channel "pudim/audiofx"). The equalizer and the loudness enhancer belong to just_audio's
 * AudioPipeline; these two are not in just_audio, so they live here and follow the session id
 * Dart sends (it changes when the player is recreated).
 *
 * Every effect is optional: a device without one just reports it as unsupported and the setting
 * is hidden. Effects are plain framework classes (no reflection), so R8 needs no keep rules.
 */
object AudioFx {
    private const val TAG = "PudimAudioFx"

    private var session = 0
    private var bass: BassBoost? = null
    private var virt: Virtualizer? = null

    // Last values from Dart, re-applied when the session changes.
    private var bassOn = false
    private var bassStrength = 0
    private var virtOn = false
    private var virtStrength = 0

    fun handle(context: Context, call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "probe" -> result.success(probe(context))
                "attach" -> {
                    attach(call.argument<Int>("session") ?: 0)
                    result.success(state())
                }
                "release" -> { release(); result.success(null) }
                "set" -> {
                    bassOn = call.argument<Boolean>("bass") ?: false
                    bassStrength = (call.argument<Int>("bassStrength") ?: 0).coerceIn(0, 1000)
                    virtOn = call.argument<Boolean>("surround") ?: false
                    virtStrength = (call.argument<Int>("surroundStrength") ?: 0).coerceIn(0, 1000)
                    apply()
                    result.success(state())
                }
                "spatializer" -> result.success(spatializer(context))
                "openSoundSettings" -> {
                    val i = Intent(Settings.ACTION_SOUND_SETTINGS)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    context.startActivity(i)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("audiofx", e.message, null)
        }
    }

    /**
     * What this device supports, tested on a fresh audio session (so it works before anything
     * plays): equalizer bands and range, loudness enhancer, bass boost, virtualizer, spatializer.
     */
    private fun probe(context: Context): Map<String, Any?> {
        val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val s = am.generateAudioSessionId()
        val out = HashMap<String, Any?>()
        out["equalizer"] = try {
            val eq = Equalizer(0, s)
            val range = eq.bandLevelRange
            val centers = (0 until eq.numberOfBands).map { eq.getCenterFreq(it.toShort()) / 1000.0 }
            eq.release()
            mapOf("min" to range[0] / 100.0, "max" to range[1] / 100.0, "centers" to centers)
        } catch (e: Throwable) {
            Log.w(TAG, "no equalizer: $e"); null
        }
        out["loudness"] = tryCreate { LoudnessEnhancer(s).release() }
        out["bassBoost"] = try {
            val b = BassBoost(0, s)
            val ok = b.strengthSupported
            b.release()
            ok
        } catch (e: Throwable) {
            Log.w(TAG, "no bass boost: $e"); false
        }
        out["virtualizer"] = try {
            val v = Virtualizer(0, s)
            val ok = v.strengthSupported
            v.release()
            ok
        } catch (e: Throwable) {
            Log.w(TAG, "no virtualizer: $e"); false
        }
        out["spatializer"] = spatializer(context)
        return out
    }

    private fun tryCreate(f: () -> Unit): Boolean = try {
        f(); true
    } catch (e: Throwable) {
        Log.w(TAG, "effect unavailable: $e"); false
    }

    /** Android 13+: the system's spatial audio (head tracking etc.). Shown, never driven. */
    private fun spatializer(context: Context): Map<String, Any?>? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return null
        val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val sp = am.spatializer
        return mapOf(
            "level" to sp.immersiveAudioLevel,
            "available" to sp.isAvailable,
            "enabled" to sp.isEnabled,
        )
    }

    private fun attach(id: Int) {
        if (id == session && (bass != null || virt != null)) return
        release()
        session = id
        if (id == 0) return
        bass = try { BassBoost(0, id) } catch (e: Throwable) { Log.w(TAG, "bass: $e"); null }
        virt = try { Virtualizer(0, id) } catch (e: Throwable) { Log.w(TAG, "virt: $e"); null }
        apply()
    }

    private fun apply() {
        bass?.let {
            try {
                if (bassOn && bassStrength > 0) {
                    it.setStrength(bassStrength.toShort())
                    it.enabled = true
                } else {
                    it.enabled = false
                }
            } catch (e: Throwable) { Log.w(TAG, "bass set: $e") }
        }
        virt?.let {
            try {
                if (virtOn) {
                    it.setStrength(virtStrength.toShort())
                    it.enabled = true
                } else {
                    it.enabled = false
                }
            } catch (e: Throwable) { Log.w(TAG, "virt set: $e") }
        }
    }

    private fun state(): Map<String, Any?> = mapOf(
        "session" to session,
        "bass" to (bass?.enabled ?: false),
        "surround" to (virt?.enabled ?: false),
    )

    fun release() {
        try { bass?.release() } catch (_: Throwable) {}
        try { virt?.release() } catch (_: Throwable) {}
        bass = null
        virt = null
        session = 0
    }
}

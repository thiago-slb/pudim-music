package io.github.thiagoslb.pudim

import android.content.Context
import android.app.Application
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.github.thiagoslb.pudim.hook.EngineHookPlugin

/**
 * Registers the token and widget channels on every Flutter engine. When Android Auto starts the app in
 * the background, audio_service creates the engine without MainActivity; with the channels only in the
 * Activity, the token could not be read and the app came up signed out.
 */
class PudimApp : Application() {
    override fun onCreate() {
        super.onCreate()
        EngineHookPlugin.hook = EngineHookPlugin.Hook { b ->
            register(b.binaryMessenger, b.applicationContext)
        }
    }

    private fun register(messenger: BinaryMessenger, context: Context) {
        // Channel "pudim/token": encrypts the Jellyfin token with an AES-GCM key that never leaves
        // the Android Keystore.
        MethodChannel(messenger, "pudim/token").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "encrypt" -> result.success(TokenCrypto.encrypt(call.arguments as String))
                    "decrypt" -> result.success(TokenCrypto.decrypt(call.arguments as String))
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("crypto", e.message, null)
            }
        }
        // Background downloads (Downloads.kt): Dart hands over the queue and the settings.
        MethodChannel(messenger, "pudim/downloads").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "start" -> {
                        val args = call.arguments as Map<*, *>
                        Downloads.configure(context, args)
                        // resume=false (app launch): leave a pause from the notification alone.
                        val paused = Downloads.prefs(context).getBoolean("paused", false)
                        if (args["resume"] != false || !paused) {
                            Downloads.start(context, replace = args["replace"] == true)
                        }
                        result.success(null)
                    }
                    "pause" -> { Downloads.pause(context); result.success(null) }
                    "cancel" -> { Downloads.cancel(context); result.success(null) }
                    // Free space for the Storage screen (and the same check the worker makes).
                    "freeBytes" -> {
                        val dir = call.argument<String>("dir")
                        result.success(if (dir.isNullOrEmpty()) null else java.io.File(dir).usableSpace)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("downloads", e.message, null)
            }
        }
        // Sound settings: bass boost, surround and what the device supports (AudioFx).
        MethodChannel(messenger, "pudim/audiofx").setMethodCallHandler { call, result ->
            AudioFx.handle(context, call, result)
        }
        // Home screen widget (PudimWidget): track, artist, playing state and cover.
        MethodChannel(messenger, "pudim/widget").setMethodCallHandler { call, result ->
            if (call.method == "update") {
                PudimWidget.save(
                    context,
                    call.argument<String>("title") ?: "",
                    call.argument<String>("artist") ?: "",
                    call.argument<Boolean>("playing") ?: false,
                    call.argument<String>("cover"),
                )
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
    }
}

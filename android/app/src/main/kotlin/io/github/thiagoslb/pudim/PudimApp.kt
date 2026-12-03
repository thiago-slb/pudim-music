package io.github.thiagoslb.pudim

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.app.Application
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.github.thiagoslb.pudim.hook.EngineHookPlugin
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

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
                    "encrypt" -> result.success(encrypt(call.arguments as String))
                    "decrypt" -> result.success(decrypt(call.arguments as String))
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("crypto", e.message, null)
            }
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

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(
                ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build()
        )
        return gen.generateKey()
    }

    private fun encrypt(plain: String): String {
        val c = Cipher.getInstance(TRANSFORM)
        c.init(Cipher.ENCRYPT_MODE, key())
        val out = c.iv + c.doFinal(plain.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(out, Base64.NO_WRAP)
    }

    private fun decrypt(data: String): String {
        val raw = Base64.decode(data, Base64.NO_WRAP)
        val c = Cipher.getInstance(TRANSFORM)
        c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, raw, 0, IV_LEN))
        return String(c.doFinal(raw, IV_LEN, raw.size - IV_LEN), Charsets.UTF_8)
    }

    companion object {
        private const val ALIAS = "pudim_music_token"
        private const val TRANSFORM = "AES/GCM/NoPadding"
        private const val IV_LEN = 12
    }
}

package io.github.thiagoslb.pudim

import android.content.Intent
import com.google.firebase.FirebaseApp
import com.google.firebase.messaging.FirebaseMessaging
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * AudioServiceActivity: background playback and Android Auto (audio_service).
 * Push channel only; the token and widget channels live in PudimApp.
 */
class MainActivity : AudioServiceActivity() {
    private var push: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Push: device token for the extras server, and the screen a tapped notification opens
        // (Firebase puts the message's data, e.g. "route", in the launch intent).
        push = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pudim/push").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "token" -> {
                        if (FirebaseApp.getApps(applicationContext).isEmpty()) {
                            result.success(null) // build without the Firebase ids
                        } else {
                            FirebaseMessaging.getInstance().token.addOnCompleteListener { t ->
                                result.success(if (t.isSuccessful) t.result else null)
                            }
                        }
                    }
                    "initialRoute" -> result.success(routeOf(intent).also { intent?.removeExtra("route") })
                    else -> result.notImplemented()
                }
            }
        }
        // Token and widget channels: PudimApp registers them on every engine (Android Auto too).
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        routeOf(intent)?.let { push?.invokeMethod("open", it) }
    }

    private fun routeOf(i: Intent?): String? =
        i?.getStringExtra("route")?.takeIf { it.startsWith("/") }
}

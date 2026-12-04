package io.github.thiagoslb.pudim

import android.app.SearchManager
import android.content.ComponentName
import android.content.Intent
import android.media.browse.MediaBrowser
import android.media.session.MediaController
import android.os.Bundle
import android.os.Handler
import android.os.Looper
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
        // Music-reactive effects (AudioFx.kt): needs the Activity for the permission prompt.
        flutterEngine.plugins.add(AudioFxPlugin())
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) playFromSearch(intent, coldStart = true)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        routeOf(intent)?.let { push?.invokeMethod("open", it) }
        playFromSearch(intent)
    }

    /**
     * "Play X on Pudim" from Google Assistant on the phone arrives here as MEDIA_PLAY_FROM_SEARCH.
     * It goes to the player's media session (the same playFromSearch Android Auto calls).
     */
    private fun playFromSearch(i: Intent?, coldStart: Boolean = false) {
        if (i?.action != "android.media.action.MEDIA_PLAY_FROM_SEARCH") return
        val query = i.getStringExtra(SearchManager.QUERY) ?: ""
        val extras = Bundle(i.extras ?: Bundle())
        i.action = Intent.ACTION_MAIN // not again on rotation or return
        lateinit var browser: MediaBrowser
        browser = MediaBrowser(
            this,
            ComponentName(this, "com.ryanheise.audioservice.AudioService"),
            object : MediaBrowser.ConnectionCallback() {
                override fun onConnected() {
                    val b = browser
                    MediaController(this@MainActivity, b.sessionToken)
                        .transportControls.playFromSearch(query, extras)
                    b.disconnect()
                }
            },
            null,
        )
        // Cold start: give Dart time to set up the player first (a request before that is dropped).
        if (coldStart) Handler(Looper.getMainLooper()).postDelayed({ browser.connect() }, 2500)
        else browser.connect()
    }

    private fun routeOf(i: Intent?): String? =
        i?.getStringExtra("route")?.takeIf { it.startsWith("/") }
}

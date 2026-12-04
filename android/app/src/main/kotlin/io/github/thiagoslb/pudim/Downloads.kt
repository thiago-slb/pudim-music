package io.github.thiagoslb.pudim

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.TimeUnit

/**
 * Background downloads (the "download to the device" queue), done natively so they keep going
 * with the app closed, the screen off and after a reboot: WorkManager runs [DownloadWorker] as a
 * dataSync foreground service with a progress notification.
 *
 * Dart (lib/state/offline.dart) owns the library index. It writes the queue to
 * `<dir>/queue.json` and calls [start]; the worker downloads each track and `<cover>.jpg` into
 * the same folder, writes `dl_progress.json` and `dl_skipped.json`, and Dart picks the files up.
 *
 * Track files are named like lib/state/download_quality.dart: `<id>.<ext>` for the original,
 * `<id>.q<kbps>.<ext>` for a converted quality, the extension taken from the Content-Type
 * (older downloads are `<id>.audio`). Each queue entry carries the server path to fetch (`p`).
 */
object Downloads {
    const val WORK = "pudim-downloads"
    private const val PREFS = "pudim_downloads"
    const val CHANNEL = "downloads"
    const val ID_PROGRESS = 7101
    const val ID_DONE = 7102
    const val ID_ERROR = 7103
    const val ID_WAITING = 7104

    const val ACTION_PAUSE = "io.github.thiagoslb.pudim.dl.PAUSE"
    const val ACTION_RESUME = "io.github.thiagoslb.pudim.dl.RESUME"
    const val ACTION_CANCEL = "io.github.thiagoslb.pudim.dl.CANCEL"

    /** Low space: stop below this, with a notice. */
    const val MIN_FREE = 300L * 1024 * 1024

    fun prefs(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** Saves what the worker needs (no secrets: the token is read from its encrypted file). */
    fun configure(c: Context, args: Map<*, *>) {
        val strings = args["strings"] as? Map<*, *> ?: emptyMap<String, String>()
        prefs(c).edit()
            .putString("dir", args["dir"] as? String ?: "")
            .putString("lan", args["lan"] as? String ?: "")
            .putString("wan", args["wan"] as? String ?: "")
            .putString("account", args["account"] as? String ?: "")
            .putString("deviceId", args["deviceId"] as? String ?: "")
            .putBoolean("wifiOnly", args["wifiOnly"] as? Boolean ?: true)
            .putString("strings", JSONObject(strings.mapKeys { it.key.toString() }).toString())
            .apply()
    }

    fun str(c: Context, key: String): String =
        try {
            JSONObject(prefs(c).getString("strings", "{}") ?: "{}").optString(key, "")
        } catch (_: Exception) {
            ""
        }

    fun start(c: Context, replace: Boolean = false) {
        prefs(c).edit().putBoolean("paused", false).apply()
        val wifiOnly = prefs(c).getBoolean("wifiOnly", true)
        val req = OneTimeWorkRequestBuilder<DownloadWorker>()
            .setConstraints(
                Constraints.Builder()
                    .setRequiredNetworkType(if (wifiOnly) NetworkType.UNMETERED else NetworkType.CONNECTED)
                    .build()
            )
            .setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .build()
        WorkManager.getInstance(c).enqueueUniqueWork(
            WORK,
            if (replace) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.KEEP,
            req,
        )
        NotificationManagerCompat.from(c).cancel(ID_ERROR)
        // On mobile data with "Wi-Fi only": say why nothing is happening.
        if (wifiOnly && isMetered(c)) notifyWaiting(c, str(c, "waitingWifi"))
    }

    fun pause(c: Context) {
        prefs(c).edit().putBoolean("paused", true).apply()
        WorkManager.getInstance(c).cancelUniqueWork(WORK)
        writeProgress(c, "paused")
        notifyPaused(c)
    }

    /** Stops and empties the queue (Dart drops the pending tracks when it sees `dl_cancelled`). */
    fun cancel(c: Context) {
        prefs(c).edit().putBoolean("paused", false).apply()
        WorkManager.getInstance(c).cancelUniqueWork(WORK)
        dir(c)?.let {
            File(it, "dl_cancelled").writeText("1")
            File(it, "queue.json").delete()
        }
        writeProgress(c, "cancelled")
        NotificationManagerCompat.from(c).apply {
            cancel(ID_PROGRESS); cancel(ID_WAITING); cancel(ID_ERROR)
        }
    }

    private val AUDIO_EXTS = setOf("audio", "mp3", "aac", "m4a", "flac", "ogg", "opus", "webm", "wav")
    private val QUALITY_TAG = Regex("^(.+)\\.q(\\d+)$")

    /** Track id and quality of a finished track file; null for covers, `.part`, the index… */
    fun parseAudio(name: String): Pair<String, Int>? {
        val dot = name.lastIndexOf('.')
        if (dot <= 0 || name.substring(dot + 1).lowercase() !in AUDIO_EXTS) return null
        val base = name.substring(0, dot)
        QUALITY_TAG.matchEntire(base)?.let { return it.groupValues[1] to it.groupValues[2].toInt() }
        if (base.contains('.')) return null
        return base to 0
    }

    /** Same table as extForMime in download_quality.dart. */
    fun extForMime(contentType: String?): String =
        when ((contentType ?: "").substringBefore(';').trim().lowercase()) {
            "audio/mpeg", "audio/mp3", "audio/mpeg3" -> "mp3"
            "audio/aac", "audio/aacp", "audio/x-aac" -> "aac"
            "audio/mp4", "audio/x-m4a", "audio/m4a", "audio/m4b" -> "m4a"
            "audio/flac", "audio/x-flac" -> "flac"
            "audio/ogg", "application/ogg", "audio/vorbis" -> "ogg"
            "audio/opus" -> "opus"
            "audio/webm" -> "webm"
            "audio/wav", "audio/x-wav", "audio/wave", "audio/vnd.wave" -> "wav"
            else -> "audio"
        }

    /** Finished track files in the folder: id -> (quality, file name). */
    fun audioFiles(dir: File): Map<String, List<Pair<Int, String>>> {
        val out = HashMap<String, MutableList<Pair<Int, String>>>()
        dir.list()?.forEach { n ->
            parseAudio(n)?.let { (id, q) -> out.getOrPut(id) { mutableListOf() }.add(q to n) }
        }
        return out
    }

    fun dir(c: Context): File? =
        prefs(c).getString("dir", "")?.takeIf { it.isNotEmpty() }?.let { File(it) }

    private fun isMetered(c: Context): Boolean {
        val cm = c.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        return cm.isActiveNetworkMetered
    }

    // ---------- progress shared with Dart ----------

    fun writeProgress(
        c: Context,
        state: String,
        current: String? = null,
        fraction: Double = 0.0,
        done: Int = 0,
        total: Int = 0,
        error: String? = null,
    ) {
        val d = dir(c) ?: return
        val j = JSONObject()
            .put("state", state).put("current", current ?: JSONObject.NULL)
            .put("fraction", fraction).put("done", done).put("total", total)
            .put("error", error ?: JSONObject.NULL)
            .put("at", System.currentTimeMillis())
        atomicWrite(File(d, "dl_progress.json"), j.toString())
    }

    fun atomicWrite(f: File, text: String) {
        val tmp = File(f.parentFile, f.name + ".tmp")
        tmp.writeText(text)
        if (!tmp.renameTo(f)) {
            f.delete(); tmp.renameTo(f)
        }
    }

    // ---------- notifications ----------

    fun channel(c: Context) {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = c.getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL) == null) {
            nm.createNotificationChannel(
                NotificationChannel(
                    CHANNEL,
                    str(c, "channel").ifEmpty { "Downloads" },
                    NotificationManager.IMPORTANCE_LOW,
                )
            )
        }
    }

    /** Tapping a download notification opens the Downloaded screen. */
    private fun openApp(c: Context): PendingIntent {
        val i = Intent(c, MainActivity::class.java)
            .setFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra("route", "/collection/offline")
        return PendingIntent.getActivity(
            c, 7100, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun action(c: Context, action: String, code: Int): PendingIntent =
        PendingIntent.getBroadcast(
            c, code,
            Intent(c, DownloadActionReceiver::class.java).setAction(action),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    private fun base(c: Context) = NotificationCompat.Builder(c, CHANNEL)
        .setSmallIcon(R.drawable.ic_stat_pudim)
        .setContentIntent(openApp(c))
        .setOnlyAlertOnce(true)

    fun progressNotification(c: Context, done: Int, total: Int, name: String, fraction: Double) =
        base(c).also { channel(c) }
            .setContentTitle(str(c, "progressTitle").ifEmpty { "Downloading" })
            .setContentText(
                str(c, "progressBody").replace("111111", "${done + 1}")
                    .replace("222222", "$total").replace("§n", name)
            )
            .setProgress(1000, (((done + fraction) / total.coerceAtLeast(1)) * 1000).toInt(), false)
            .setOngoing(true)
            .addAction(0, str(c, "pause").ifEmpty { "Pause" }, action(c, ACTION_PAUSE, 1))
            .addAction(0, str(c, "cancel").ifEmpty { "Cancel" }, action(c, ACTION_CANCEL, 2))
            .build()

    fun foregroundInfo(c: Context, done: Int, total: Int, name: String, fraction: Double): ForegroundInfo {
        val n = progressNotification(c, done, total, name, fraction)
        return if (Build.VERSION.SDK_INT >= 29) {
            ForegroundInfo(ID_PROGRESS, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            ForegroundInfo(ID_PROGRESS, n)
        }
    }

    private fun post(c: Context, id: Int, n: android.app.Notification) {
        try {
            NotificationManagerCompat.from(c).notify(id, n)
        } catch (_: SecurityException) {
            // notifications not allowed: downloads carry on silently
        }
    }

    fun notifyDone(c: Context, count: Int) {
        channel(c)
        val body = if (count == 1) str(c, "doneOne") else str(c, "doneMany").replace("333333", "$count")
        post(c, ID_DONE, base(c).setContentTitle(str(c, "doneTitle")).setContentText(body)
            .setAutoCancel(true).build())
    }

    fun notifyError(c: Context, message: String) {
        channel(c)
        post(c, ID_ERROR, base(c).setContentTitle(str(c, "errorTitle")).setContentText(message)
            .setStyle(NotificationCompat.BigTextStyle().bigText(message))
            .setAutoCancel(true)
            .addAction(0, str(c, "retry").ifEmpty { "Retry" }, action(c, ACTION_RESUME, 3))
            .build())
    }

    fun notifyPaused(c: Context) {
        channel(c)
        post(c, ID_WAITING, base(c).setContentTitle(str(c, "progressTitle")).setContentText(str(c, "paused"))
            .addAction(0, str(c, "resume").ifEmpty { "Resume" }, action(c, ACTION_RESUME, 4))
            .addAction(0, str(c, "cancel").ifEmpty { "Cancel" }, action(c, ACTION_CANCEL, 5))
            .build())
    }

    private fun notifyWaiting(c: Context, text: String) {
        channel(c)
        post(c, ID_WAITING, base(c).setContentTitle(str(c, "progressTitle")).setContentText(text)
            .addAction(0, str(c, "cancel").ifEmpty { "Cancel" }, action(c, ACTION_CANCEL, 6))
            .build())
    }
}

/** Pause / Resume (also Retry) / Cancel buttons on the download notifications. */
class DownloadActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Downloads.ACTION_PAUSE -> Downloads.pause(context)
            Downloads.ACTION_RESUME -> {
                NotificationManagerCompat.from(context).cancel(Downloads.ID_WAITING)
                Downloads.start(context, replace = true)
            }
            Downloads.ACTION_CANCEL -> Downloads.cancel(context)
        }
    }
}

class DownloadWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    private enum class R { OK, NETWORK, DENIED, SERVER, GONE, STOPPED, REMOVED }

    /**
     * [q] quality (0 = original), [path] server path to fetch, [secs] duration (estimates the
     * progress of converted files, sent without a length), [redo] replaces a copy on the device.
     */
    private data class Track(
        val id: String,
        val name: String,
        val img: String?,
        val q: Int = 0,
        val path: String = "",
        val secs: Long = 0,
        val redo: Boolean = false,
    )

    /** Done when a copy is on the device (for a re-download: one in the requested quality). */
    private fun isDone(t: Track, files: List<Pair<Int, String>>?): Boolean {
        if (files.isNullOrEmpty()) return false
        return if (t.redo) files.any { it.first == t.q } else true
    }

    private var queueStamp = -1L
    private var queueIds: Set<String> = emptySet()

    /** Whether [id] is still in queue.json (the user may remove it while it downloads). */
    private fun stillQueued(dir: File, id: String): Boolean {
        val f = File(dir, "queue.json")
        val stamp = if (f.exists()) f.lastModified() else 0L
        if (stamp != queueStamp) {
            queueStamp = stamp
            queueIds = readQueue(dir).map { it.id }.toSet()
        }
        return id in queueIds
    }

    private val c get() = applicationContext

    override suspend fun getForegroundInfo(): ForegroundInfo =
        Downloads.foregroundInfo(c, 0, 1, "", 0.0)

    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val p = Downloads.prefs(c)
        if (p.getBoolean("paused", false)) return@withContext Result.success()
        val dir = Downloads.dir(c) ?: return@withContext Result.success()
        NotificationManagerCompat.from(c).cancel(Downloads.ID_WAITING)
        val token = TokenCrypto.readToken(c, p.getString("account", "") ?: "")
        if (token == null) {
            Downloads.writeProgress(c, "error", error = "signin")
            Downloads.notifyError(c, Downloads.str(c, "signIn"))
            return@withContext Result.failure()
        }
        val tries = loadTries(dir)
        val skipped = loadSkipped(dir)
        var base: String? = null
        var done = 0
        while (!isStopped) {
            val disk = Downloads.audioFiles(dir)
            val todo = readQueue(dir).filter {
                it.id !in skipped && !isDone(it, disk[it.id])
            }.sortedBy { tries[it.id] ?: 0 }
            if (todo.isEmpty()) break
            if (dir.usableSpace < Downloads.MIN_FREE) {
                Downloads.writeProgress(c, "error", error = "storage", done = done, total = done + todo.size)
                Downloads.notifyError(c, Downloads.str(c, "lowStorage"))
                return@withContext Result.failure()
            }
            if (base == null) base = pickBase(p.getString("lan", "")!!, p.getString("wan", "")!!)
            if (base == null) return@withContext Result.retry()
            val total = done + todo.size
            val t = todo.first()
            try {
                setForeground(Downloads.foregroundInfo(c, done, total, t.name, 0.0))
            } catch (_: Exception) {
                // Android 12+ may refuse a foreground start from the background: carry on as normal work.
            }
            var last = 0L
            val r = download(base, token, t, dir) { f ->
                val now = System.currentTimeMillis()
                if (now - last > 1000) {
                    last = now
                    Downloads.writeProgress(c, "running", t.id, f, done, total)
                    try {
                        NotificationManagerCompat.from(c).notify(
                            Downloads.ID_PROGRESS, Downloads.progressNotification(c, done, total, t.name, f)
                        )
                    } catch (_: SecurityException) {
                    }
                }
            }
            when (r) {
                R.OK -> {
                    done++
                    tries.remove(t.id)
                    t.img?.let { cover(base, token, it, dir) }
                }
                R.GONE -> skipped.add(t.id)
                R.SERVER -> {
                    val n = (tries[t.id] ?: 0) + 1
                    tries[t.id] = n
                    if (n >= 5) skipped.add(t.id)
                }
                R.DENIED -> {
                    saveTries(dir, tries); saveSkipped(dir, skipped)
                    Downloads.writeProgress(c, "error", error = "signin", done = done, total = total)
                    Downloads.notifyError(c, Downloads.str(c, "signIn"))
                    return@withContext Result.failure()
                }
                R.NETWORK -> {
                    // Maybe left the home Wi-Fi: pick the address again on the next run.
                    saveTries(dir, tries); saveSkipped(dir, skipped)
                    Downloads.writeProgress(c, "waiting", done = done, total = total)
                    return@withContext Result.retry()
                }
                R.STOPPED -> break
                // Taken off the device while downloading: nothing is kept, on to the next.
                R.REMOVED -> {}
            }
            saveTries(dir, tries)
            saveSkipped(dir, skipped)
        }
        if (isStopped) return@withContext Result.success()
        Downloads.writeProgress(c, "done", done = done, total = done)
        if (done > 0) Downloads.notifyDone(c, done)
        Result.success()
    }

    private fun readQueue(dir: File): List<Track> = try {
        val a = JSONArray(File(dir, "queue.json").readText())
        (0 until a.length()).map {
            val o = a.getJSONObject(it)
            Track(
                o.getString("id"),
                o.optString("n", ""),
                o.optString("img", "").ifEmpty { null },
                o.optInt("q", 0),
                o.optString("p", ""),
                o.optLong("d", 0),
                o.optBoolean("re", false),
            )
        }
    } catch (_: Exception) {
        emptyList()
    }

    private fun loadSkipped(dir: File): MutableSet<String> = try {
        val a = JSONArray(File(dir, "dl_skipped.json").readText())
        (0 until a.length()).map { a.getString(it) }.toMutableSet()
    } catch (_: Exception) {
        mutableSetOf()
    }

    private fun saveSkipped(dir: File, s: Set<String>) =
        Downloads.atomicWrite(File(dir, "dl_skipped.json"), JSONArray(s.toList()).toString())

    private fun loadTries(dir: File): MutableMap<String, Int> = try {
        val o = JSONObject(File(dir, "dl_tries.json").readText())
        o.keys().asSequence().associateWith { o.getInt(it) }.toMutableMap()
    } catch (_: Exception) {
        mutableMapOf()
    }

    private fun saveTries(dir: File, t: Map<String, Int>) =
        Downloads.atomicWrite(File(dir, "dl_tries.json"), JSONObject(t).toString())

    /** LAN address if it answers, otherwise the outside one (same rule as the app). */
    private fun pickBase(lan: String, wan: String): String? {
        for (b in listOf(lan, wan)) {
            if (b.isEmpty()) continue
            try {
                val conn = URL("$b/System/Info/Public").openConnection() as HttpURLConnection
                conn.connectTimeout = if (b == lan) 3000 else 10000
                conn.readTimeout = 10000
                val ok = conn.responseCode == 200
                conn.disconnect()
                if (ok) return b
            } catch (_: Exception) {
            }
        }
        return null
    }

    private fun download(base: String, token: String, t: Track, dir: File, progress: (Double) -> Unit): R {
        val tmp = File(dir, "${t.id}.part")
        var conn: HttpURLConnection? = null
        try {
            val dev = Downloads.prefs(c).getString("deviceId", "") ?: ""
            val url = if (t.path.startsWith("/")) "$base${t.path}"
            else "$base/Audio/${t.id}/stream?static=true&deviceId=$dev"
            conn = URL(url).openConnection() as HttpURLConnection
            conn.setRequestProperty("Authorization", "MediaBrowser Token=\"$token\"")
            conn.connectTimeout = 15000
            conn.readTimeout = 60000
            val code = conn.responseCode
            when {
                code == 404 || code == 400 || code == 410 -> return R.GONE
                code == 401 || code == 403 -> return R.DENIED
                code >= 500 -> return R.SERVER
                code !in 200..299 -> return R.SERVER
            }
            val total = conn.contentLengthLong
            // Converted files come without a length: estimate it from the duration and bitrate.
            val expected = if (total > 0) total else if (t.q > 0 && t.secs > 0) t.secs * t.q * 125 else -1L
            var got = 0L
            var checked = System.currentTimeMillis()
            conn.inputStream.use { input ->
                tmp.outputStream().use { out ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        if (isStopped) return R.STOPPED
                        val n = input.read(buf)
                        if (n < 0) break
                        out.write(buf, 0, n)
                        got += n
                        if (expected > 0) progress((got.toDouble() / expected).coerceAtMost(0.99))
                        val now = System.currentTimeMillis()
                        if (now - checked > 2000) {
                            checked = now
                            if (!stillQueued(dir, t.id)) return R.REMOVED
                        }
                    }
                }
            }
            if (total > 0 && got != total) return R.NETWORK
            // A conversion that ended early without an error: far shorter than the duration says.
            if (total <= 0 && expected > 0 && got < expected / 3) return R.SERVER
            if (!stillQueued(dir, t.id)) return R.REMOVED
            val ext = Downloads.extForMime(conn.contentType)
            val name = if (t.q > 0) "${t.id}.q${t.q}.$ext" else "${t.id}.$ext"
            if (!tmp.renameTo(File(dir, name))) return R.SERVER
            // Other copies of the track (old quality or format) give way to the new one, after it
            // is in place so the track never goes missing for the player.
            Downloads.audioFiles(dir)[t.id]?.forEach { (_, n) -> if (n != name) File(dir, n).delete() }
            return R.OK
        } catch (_: IOException) {
            return if (isStopped) R.STOPPED else R.NETWORK
        } catch (_: Exception) {
            return R.SERVER
        } finally {
            conn?.disconnect()
            if (tmp.exists()) tmp.delete()
        }
    }

    private fun cover(base: String, token: String, img: String, dir: File) {
        val f = File(dir, "$img.jpg")
        if (f.exists()) return
        try {
            val conn = URL("$base/Items/$img/Images/Primary?maxWidth=600&quality=90").openConnection() as HttpURLConnection
            conn.setRequestProperty("Authorization", "MediaBrowser Token=\"$token\"")
            conn.connectTimeout = 15000
            conn.readTimeout = 30000
            if (conn.responseCode == 200) {
                val tmp = File(dir, "$img.jpg.part")
                conn.inputStream.use { i -> tmp.outputStream().use { o -> i.copyTo(o) } }
                tmp.renameTo(f)
            }
            conn.disconnect()
        } catch (_: Exception) {
        }
    }
}

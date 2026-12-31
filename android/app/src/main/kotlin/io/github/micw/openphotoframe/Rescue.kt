package io.github.micw.openphotoframe

import android.app.AlarmManager
import android.app.PendingIntent
import android.app.admin.DevicePolicyManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import android.util.Log
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

/**
 * A second, independent way to fetch a fix from GitHub. The normal updater
 * lives in the slideshow code; if that code ever fails to start, this one
 * still runs, because it needs nothing but the app process itself.
 */
object RescueUpdater {
    private const val TAG = "RescueUpdater"
    private const val LATEST = "https://api.github.com/repos/davytr/OpenPhotoFrame/releases/latest"
    private const val FIRST_DELAY_MS = 5 * 60 * 1000L
    private const val INTERVAL_MS = 6 * 60 * 60 * 1000L
    @Volatile private var started = false

    fun schedule(context: Context) {
        if (started) return
        started = true
        val app = context.applicationContext
        Thread {
            try { Thread.sleep(FIRST_DELAY_MS) } catch (e: InterruptedException) { return@Thread }
            while (true) {
                try { check(app) } catch (e: Throwable) { Log.w(TAG, "Check failed: ${e.message}") }
                try { Thread.sleep(INTERVAL_MS) } catch (e: InterruptedException) { return@Thread }
            }
        }.apply { isDaemon = true; name = "rescue-updater" }.start()
    }

    private fun parts(v: String): List<Int> =
        v.removePrefix("v").split('+', '-', ' ')[0].split('.').map { it.trim().toIntOrNull() ?: 0 }

    private fun newer(a: String, b: String): Boolean {
        val x = parts(a); val y = parts(b)
        for (i in 0 until maxOf(x.size, y.size)) {
            val p = x.getOrElse(i) { 0 }; val q = y.getOrElse(i) { 0 }
            if (p != q) return p > q
        }
        return false
    }

    /** The family can switch updates off in Settings; respect that here too. */
    private fun updatesOff(app: Context): Boolean {
        return try {
            val dir = File(app.applicationInfo.dataDir, "app_flutter")
            (dir.listFiles() ?: emptyArray()).any {
                it.isFile && it.name.endsWith(".json") && it.length() < 1_000_000 &&
                    Regex("\"auto_update_enabled\"\\s*:\\s*false").containsMatchIn(it.readText())
            }
        } catch (e: Exception) { false }
    }

    private fun open(url: String): HttpURLConnection {
        val c = URL(url).openConnection() as HttpURLConnection
        c.connectTimeout = 20000
        c.readTimeout = 60000
        c.instanceFollowRedirects = true
        c.setRequestProperty("User-Agent", "OpenPhotoFrame-rescue")
        return c
    }

    private fun check(app: Context) {
        val dpm = app.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
        if (!dpm.isDeviceOwnerApp(app.packageName)) return // cannot install without asking
        if (updatesOff(app)) { Log.i(TAG, "Updates are switched off"); return }

        val mine = app.packageManager.getPackageInfo(app.packageName, 0).versionName ?: return
        val c = open(LATEST)
        c.setRequestProperty("Accept", "application/vnd.github+json")
        if (c.responseCode != 200) { Log.i(TAG, "GitHub answered ${c.responseCode}"); c.disconnect(); return }
        val json = JSONObject(c.inputStream.bufferedReader().readText())
        c.disconnect()
        val tag = json.optString("tag_name")
        if (tag.isEmpty() || !newer(tag, mine)) { Log.i(TAG, "Nothing newer than $mine"); return }

        val prefs = app.getSharedPreferences("rescue", Context.MODE_PRIVATE)
        val now = System.currentTimeMillis()
        if (prefs.getString("tried", "") == tag && now - prefs.getLong("at", 0) in 0 until INTERVAL_MS) return
        prefs.edit().putString("tried", tag).putLong("at", now).apply()

        val assets = json.optJSONArray("assets") ?: return
        var url: String? = null
        var size = 0L
        for (abi in Build.SUPPORTED_ABIS) {
            for (i in 0 until assets.length()) {
                val a = assets.getJSONObject(i)
                val name = a.optString("name").lowercase()
                if (url == null && name.endsWith(".apk") && name.contains(abi.lowercase())) {
                    url = a.optString("browser_download_url"); size = a.optLong("size")
                }
            }
        }
        if (url == null) { Log.w(TAG, "No file for this frame in $tag"); return }

        Log.i(TAG, "Fetching $tag (installed $mine)")
        val apk = File(app.cacheDir, "rescue-update.apk")
        val d = open(url)
        if (d.responseCode != 200) { Log.w(TAG, "Download answered ${d.responseCode}"); d.disconnect(); return }
        d.inputStream.use { input -> apk.outputStream().use { input.copyTo(it) } }
        d.disconnect()
        if (apk.length() < 5_000_000 || (size > 0 && apk.length() != size)) {
            Log.w(TAG, "Download incomplete (${apk.length()} of $size)"); apk.delete(); return
        }

        val installer = app.packageManager.packageInstaller
        val id = installer.createSession(PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL))
        installer.openSession(id).use { session ->
            session.openWrite("package", 0, apk.length()).use { out ->
                apk.inputStream().use { it.copyTo(out) }
                session.fsync(out)
            }
            val intent = Intent("io.github.micw.openphotoframe.RESCUE_STATUS").setPackage(app.packageName)
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)
                PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT else PendingIntent.FLAG_UPDATE_CURRENT
            session.commit(PendingIntent.getBroadcast(app, id, intent, flags).intentSender)
        }
        Log.i(TAG, "Install of $tag handed to the system")
    }
}

/**
 * A saved copy of the frame's setup (settings, calendar link, hidden photos),
 * kept on the frame itself. Photos are not part of it and are never touched.
 */
object SetupBackup {
    private const val TAG = "SetupBackup"

    private fun dir(app: Context) = File(app.filesDir, "setup_backup")

    /** Every small file that holds settings, as (file, name inside the backup). */
    private fun sources(app: Context): List<Pair<File, String>> {
        val data = File(app.applicationInfo.dataDir)
        val out = ArrayList<Pair<File, String>>()
        out.add(File(data, "shared_prefs/FlutterSharedPreferences.xml") to "shared_prefs__FlutterSharedPreferences.xml")
        (File(data, "app_flutter").listFiles() ?: emptyArray())
            .filter { it.isFile && it.name.endsWith(".json") && it.length() < 1_000_000 }
            .forEach { out.add(it to "app_flutter__${it.name}") }
        (app.filesDir.listFiles() ?: emptyArray())
            .filter { it.isFile && it.name.startsWith("calendar_") && it.name.endsWith(".ics") }
            .forEach { out.add(it to "files__${it.name}") }
        return out
    }

    fun savedAt(app: Context): Long {
        val stamp = File(dir(app), "saved")
        return if (stamp.exists()) stamp.lastModified() else 0L
    }

    fun save(app: Context): Boolean {
        return try {
            val tmp = File(app.filesDir, "setup_backup_new")
            tmp.deleteRecursively(); tmp.mkdirs()
            var n = 0
            for ((f, name) in sources(app)) if (f.exists()) { f.copyTo(File(tmp, name), true); n++ }
            if (n == 0) { tmp.deleteRecursively(); return false }
            File(tmp, "saved").writeText(System.currentTimeMillis().toString())
            val d = dir(app)
            d.deleteRecursively()
            if (!tmp.renameTo(d)) return false
            Log.i(TAG, "Setup saved ($n files)")
            true
        } catch (e: Exception) { Log.w(TAG, "Save failed: ${e.message}"); false }
    }

    /** Called once per start: keep a first copy so there is always something to go back to. */
    fun ensureFirst(app: Context) {
        try {
            if (savedAt(app) == 0L && File(app.applicationInfo.dataDir, "shared_prefs/FlutterSharedPreferences.xml").exists()) save(app)
        } catch (e: Exception) { }
    }

    /** Puts the saved setup back, then restarts the app so it is read afresh. */
    fun restore(app: Context): Boolean {
        val d = dir(app)
        if (savedAt(app) == 0L) return false
        return try {
            val data = File(app.applicationInfo.dataDir)
            for (f in d.listFiles() ?: emptyArray()) {
                if (f.name == "saved") continue
                val rel = f.name.replaceFirst("__", "/")
                val target = if (rel.startsWith("files/")) File(app.filesDir, rel.removePrefix("files/")) else File(data, rel)
                target.parentFile?.mkdirs()
                f.copyTo(target, true)
            }
            Log.i(TAG, "Setup restored, restarting")
            val start = Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M)
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT else PendingIntent.FLAG_UPDATE_CURRENT
            val pi = PendingIntent.getActivity(app, 7701, start, flags)
            (app.getSystemService(Context.ALARM_SERVICE) as AlarmManager)
                .set(AlarmManager.RTC, System.currentTimeMillis() + 1500, pi)
            // Stop at once so nothing in memory is written over the restored files.
            android.os.Process.killProcess(android.os.Process.myPid())
            true
        } catch (e: Exception) { Log.w(TAG, "Restore failed: ${e.message}"); false }
    }
}

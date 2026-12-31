package io.github.micw.openphotoframe

import android.content.Intent
import android.os.Bundle
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    companion object {
        private var startedCount = 0
        @Volatile
        var isRunning = false
            private set
        @Volatile
        var isCreated = false
            private set
    }

    private lateinit var screenControlHandler: ScreenControlHandler
    private lateinit var keepAliveHandler: KeepAliveHandler
    private lateinit var updaterHandler: UpdaterHandler

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        isCreated = true
        WifiWatchdog.start(this)
        RescueUpdater.schedule(this)
        Thread { SetupBackup.ensureFirst(applicationContext) }.start()
        // Full brightness from the first frame, whatever the system setting is
        try {
            val lp = window.attributes
            lp.screenBrightness = 1f
            window.attributes = lp
        } catch (e: Exception) { Log.w("MainActivity", "Brightness not set: ${e.message}") }
        try {
            val dpm = getSystemService(android.content.Context.DEVICE_POLICY_SERVICE) as android.app.admin.DevicePolicyManager
            if (dpm.isDeviceOwnerApp(packageName)) {
                val admin = android.content.ComponentName(this, ScreenAdminReceiver::class.java)
                val ok = dpm.setPermissionGrantState(admin, packageName,
                    android.Manifest.permission.READ_EXTERNAL_STORAGE,
                    android.app.admin.DevicePolicyManager.PERMISSION_GRANT_STATE_GRANTED)
                Log.i("MainActivity", "Photo access self-grant: $ok")
            }
        } catch (e: Exception) { Log.w("MainActivity", "Photo access self-grant failed: ${e.message}") }
        Thread {
            try {
                val pics = android.os.Environment.getExternalStoragePublicDirectory(android.os.Environment.DIRECTORY_PICTURES)
                val fixed = PhotoEnhancer.repairDates(pics)
                if (fixed.isNotEmpty()) android.media.MediaScannerConnection.scanFile(this, fixed.toTypedArray(), null, null)
            } catch (e: Exception) { android.util.Log.w("PhotoEnhancer", "Date repair failed: ${e.message}") }
        }.start()
        // Debug logging for screen size detection
        val display = windowManager.defaultDisplay
        val size = android.graphics.Point()
        display.getSize(size)
        Log.d("MainActivity", "Window size onCreate: ${size.x}x${size.y}")
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            // Debug logging for screen size detection
            val display = windowManager.defaultDisplay
            val size = android.graphics.Point()
            display.getSize(size)
            Log.d("MainActivity", "Window size onFocus: ${size.x}x${size.y}")
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        
        screenControlHandler = ScreenControlHandler(this)
        screenControlHandler.configureChannel(flutterEngine)
        
        keepAliveHandler = KeepAliveHandler(this)
        keepAliveHandler.configureChannel(flutterEngine)

        updaterHandler = UpdaterHandler(this)
        updaterHandler.configureChannel(flutterEngine)

        // Lets the family join a new Wi-Fi from the frame's own menu
        io.flutter.plugin.common.MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "frame/system")
            .setMethodCallHandler { call, result ->
                if (call.method == "openWifi") {
                    try {
                        startActivity(Intent(android.provider.Settings.ACTION_WIFI_SETTINGS))
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("WIFI", e.message, null)
                    }
                } else if (call.method == "backupInfo") {
                    result.success(SetupBackup.savedAt(applicationContext))
                } else if (call.method == "backupSave") {
                    Thread {
                        val ok = SetupBackup.save(applicationContext)
                        runOnUiThread { result.success(ok) }
                    }.start()
                } else if (call.method == "backupRestore") {
                    val ok = SetupBackup.savedAt(applicationContext) > 0
                    result.success(ok)
                    if (ok) android.os.Handler(mainLooper).postDelayed({ Thread { SetupBackup.restore(applicationContext) }.start() }, 400)
                } else if (call.method == "wifiConnected") {
                    try { result.success(WifiWatchdog.onWifi(applicationContext)) }
                    catch (e: Exception) { result.success(true) }
                } else if (call.method == "enhance") {
                    val raw = call.argument<String>("path")
                    val dir = call.argument<String>("dir")
                    if (raw == null || dir == null) { result.error("ARGS", "path and dir needed", null) }
                    else Thread {
                        val shown = PhotoEnhancer.process(raw, dir)
                        // Make sure Android's photo index lists it straight away
                        android.media.MediaScannerConnection.scanFile(this, arrayOf(shown), null, null)
                        runOnUiThread { result.success(shown) }
                    }.start()
                } else if (call.method == "rescanMedia") {
                    Thread {
                        val root = android.os.Environment.getExternalStoragePublicDirectory(android.os.Environment.DIRECTORY_PICTURES)
                        val exts = setOf("jpg", "jpeg", "png", "webp", "heic", "heif", "gif")
                        val paths = root.walkTopDown().onEnter { !it.name.startsWith(".") }
                            .filter { it.isFile && it.extension.lowercase() in exts }.map { it.path }.toList()
                        Log.i("MainActivity", "Re-indexing ${paths.size} photos")
                        if (paths.isNotEmpty()) android.media.MediaScannerConnection.scanFile(this, paths.toTypedArray(), null, null)
                    }.start()
                    result.success(true)
                } else {
                    result.notImplemented()
                }
            }
    }

    override fun onStart() {
        super.onStart()
        startedCount++
        isRunning = true
    }

    // ------------------------------------------------------------------
    // Startup logo: on these frames the system only removes its startup
    // logo after a screen of the vendor app has been drawn. Instead of
    // relying on timing, check the logo each time the slideshow comes to
    // the front; while it is still showing, open the vendor screen, wait
    // until the system reports the logo gone, then return to the slideshow.
    // ------------------------------------------------------------------
    @Volatile private var logoBusy = false
    @Volatile private var logoAttempts = 0
    @Volatile private var vendorOpens = 0

    private fun bootLogoRunning(): Boolean {
        return try {
            val p = Runtime.getRuntime().exec(arrayOf("getprop", "init.svc.bootanim"))
            val out = p.inputStream.bufferedReader().readText().trim()
            p.waitFor()
            out == "running"
        } catch (e: Exception) {
            false
        }
    }

    private fun openVendorScreen() {
        if (vendorOpens >= 12) return
        vendorOpens++
        try {
            val i = Intent().apply {
                setClassName("com.housebrain.album", "com.qiuzhimeng.photoframespad.modules.settings.SettingsActivity")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(i)
        } catch (e: Exception) {
            Log.w("BootLogo", "Vendor screen not available", e)
        }
    }

    private fun bringSelfToFront() {
        try {
            val i = Intent(applicationContext, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            applicationContext.startActivity(i)
        } catch (e: Exception) {
            Log.w("BootLogo", "Could not return to slideshow", e)
        }
    }

    private fun clearBootLogoIfNeeded() {
        if (logoBusy) {
            // Something put the slideshow back in front before the logo was
            // gone (for example another start request). Open the vendor
            // screen again so it gets its chance to be drawn.
            Thread {
                if (bootLogoRunning()) runOnUiThread { openVendorScreen() }
            }.start()
            return
        }
        if (logoAttempts >= 5) return
        logoBusy = true
        Thread {
            try {
                if (!bootLogoRunning()) return@Thread
                logoAttempts++
                Log.i("BootLogo", "Startup logo still showing, opening vendor screen (attempt $logoAttempts)")
                runOnUiThread { openVendorScreen() }
                var waited = 0
                while (waited < 45 && bootLogoRunning()) {
                    Thread.sleep(1000)
                    waited++
                }
                Thread.sleep(1500)
                Log.i("BootLogo", "Logo gone=${!bootLogoRunning()} after ${waited}s, returning to slideshow")
                logoBusy = false
                runOnUiThread { bringSelfToFront() }
            } catch (e: Exception) {
                Log.w("BootLogo", "Logo check failed", e)
            } finally {
                logoBusy = false
            }
        }.start()
    }

    override fun onResume() {
        super.onResume()
        clearBootLogoIfNeeded()
    }

    override fun onDestroy() {
        isCreated = false
        super.onDestroy()
    }

    override fun onStop() {
        super.onStop()
        // A second copy of the screen may already be showing (Home button):
        // only report "not running" when no copy is left.
        startedCount = maxOf(0, startedCount - 1)
        isRunning = startedCount > 0
    }
}

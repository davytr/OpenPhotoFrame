package io.github.micw.openphotoframe

import android.app.admin.DevicePolicyManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/**
 * Lets the maintainer remove this app's Device Owner role from a computer
 * (adb shell am broadcast -a io.github.micw.openphotoframe.RELEASE_OWNER
 *  -n io.github.micw.openphotoframe/.OwnerReleaseReceiver).
 * Protected by android.permission.DUMP, which only the adb shell holds.
 */
class OwnerReleaseReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != "io.github.micw.openphotoframe.RELEASE_OWNER") return
        val dpm = context.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
        if (dpm.isDeviceOwnerApp(context.packageName)) {
            dpm.clearDeviceOwnerApp(context.packageName)
            Log.i("OwnerRelease", "Device Owner role released")
        } else {
            Log.i("OwnerRelease", "Not Device Owner, nothing to release")
        }
    }
}

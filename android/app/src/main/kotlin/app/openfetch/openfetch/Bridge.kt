//    OpenFetch
//    Copyright (C) 2026 Saurabh Kumar Yadav
//
//    This program is free software: you can redistribute it and/or modify
//    it under the terms of the GNU General Public License as published by
//    the Free Software Foundation, either version 3 of the License, or
//    (at your option) any later version.
//
//    This program is distributed in the hope that it will be useful,
//    but WITHOUT ANY WARRANTY; without even the implied warranty of
//    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//    GNU General Public License for more details.
//
//    You should have received a copy of the GNU General Public License
//    along with this program.  If not, see <https://www.gnu.org/licenses/>.

package app.openfetch.openfetch

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// What the Dart side talks to. It belongs to the process and not to the window, so downloads go on
// after the app is swiped away, for as long as the notification of KeepAlive holds the process.
object Bridge {
    private var held: FlutterEngine? = null
    private var channel: MethodChannel? = null
    private lateinit var app: Context
    private val main = Handler(Looper.getMainLooper())
    private val seen = java.util.concurrent.ConcurrentHashMap<Network, Boolean>()
    private var watching: ConnectivityManager.NetworkCallback? = null
    private var mobile: ConnectivityManager.NetworkCallback? = null
    private var waiting: Map<String, Any?>? = null
    private var asked = false
    private var note = 100
    var activity: MainActivity? = null

    private val cm get() = app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager

    fun engine(c: Context): FlutterEngine {
        held?.let { return it }
        app = c.applicationContext
        val e = FlutterEngine(app)
        channel = MethodChannel(e.dartExecutor.binaryMessenger, "openfetch").also {
            it.setMethodCallHandler { call, r ->
                when (call.method) {
                    "networks" -> r.success(networks())
                    "watch" -> { watch(); r.success(null) }
                    "holdMobile" -> { holdMobile(call.arguments == true); r.success(null) }
                    "keepAlive" -> { keepAlive(call.argument<Boolean>("on") == true, call.argument<String>("text") ?: ""); r.success(null) }
                    "notify" -> { notify(call.argument<String>("title") ?: "", call.argument<String>("text") ?: ""); r.success(null) }
                    "link" -> { asked = true; r.success(waiting); waiting = null }
                    "downloads" -> r.success(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS).path)
                    "ownFiles" -> r.success(app.getExternalFilesDir(null)?.path)
                    "askRights" -> { activity?.askRights(); r.success(null) }
                    "install" -> { install(call.argument<String>("path") ?: ""); r.success(null) }
                    else -> r.notImplemented()
                }
            }
        }
        held = e
        return e
    }

    // Hands a downloaded update to the system's installer. Its answer comes to InstallResult.
    private fun install(path: String) {
        Thread {
            try {
                val file = java.io.File(path)
                val installer = app.packageManager.packageInstaller
                val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
                params.setAppPackageName(app.packageName)
                if (Build.VERSION.SDK_INT >= 31) params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
                val id = installer.createSession(params)
                installer.openSession(id).use { s ->
                    s.openWrite("openfetch", 0, file.length()).use { out ->
                        file.inputStream().use { it.copyTo(out) }
                        s.fsync(out)
                    }
                    val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
                    val result = PendingIntent.getBroadcast(app, id, Intent(app, InstallResult::class.java), flags)
                    s.commit(result.intentSender)
                }
            } catch (e: Exception) {
                installFailed(e.message ?: "The update could not be handed to Android")
            }
        }.start()
    }

    fun installFailed(why: String) {
        main.post { channel?.invokeMethod("installFailed", why) }
    }

    // A link that was opened or shared. Before the Dart side has asked for the first one it waits here.
    fun link(m: Map<String, Any?>?) {
        if (m == null) return
        if (asked) channel?.invokeMethod("link", m) else waiting = m
    }

    fun all(run: Boolean) {
        main.post { channel?.invokeMethod("all", run) }
    }

    private fun networks(): List<Map<String, Any?>> {
        val active = cm.activeNetwork
        val out = ArrayList<Map<String, Any?>>()
        for (n in seen.keys) {
            val caps = cm.getNetworkCapabilities(n) ?: continue
            val link = cm.getLinkProperties(n)
            if (!caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) continue
            val kind = when {
                caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> "vpn"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "mobile"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
                else -> "other"
            }
            out.add(mapOf(
                "id" to (link?.interfaceName ?: n.toString()),
                "name" to when (kind) { "wifi" -> "Wi-Fi"; "mobile" -> "Mobile data"; "ethernet" -> "Ethernet"; "vpn" -> "VPN"; else -> link?.interfaceName ?: "Network" },
                "kind" to kind,
                "metered" to !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED),
                "default" to (n == active),
                "handle" to n.networkHandle,
                "addresses" to (link?.linkAddresses?.map { it.address.hostAddress } ?: emptyList<String>()),
            ))
        }
        return out
    }

    private fun tell() {
        main.post { channel?.invokeMethod("networks", networks()) }
    }

    private fun callback() = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(n: Network) { seen[n] = true; tell() }
        override fun onLost(n: Network) { seen.remove(n); tell() }
        override fun onCapabilitiesChanged(n: Network, c: NetworkCapabilities) { seen[n] = true; tell() }
    }

    private fun watch() {
        if (watching != null) return
        val all = NetworkRequest.Builder().addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build()
        watching = callback().also { cm.registerNetworkCallback(all, it) }
        // a VPN is not among those unless asked for
        val vpn = NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_VPN)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN).build()
        cm.registerNetworkCallback(vpn, callback())
    }

    // Android switches mobile data off while Wi-Fi is on. Asking for it keeps both.
    private fun holdMobile(on: Boolean) {
        if (on == (mobile != null)) return
        if (on) {
            val want = NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build()
            mobile = callback().also {
                try { cm.requestNetwork(want, it) } catch (e: SecurityException) { mobile = null }
            }
        } else {
            mobile?.let { cm.unregisterNetworkCallback(it) }
            mobile = null
        }
    }

    private fun keepAlive(on: Boolean, text: String) {
        val i = Intent(app, KeepAlive::class.java).putExtra("text", text)
        try {
            if (!on) app.stopService(i)
            else if (Build.VERSION.SDK_INT >= 26) app.startForegroundService(i)
            else app.startService(i)
        } catch (e: Exception) {
            // not allowed from the background: the downloads still run while the app is open
        }
    }

    private fun notify(title: String, text: String) {
        val nm = app.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(NotificationChannel("finished", "Finished and failed downloads", NotificationManager.IMPORTANCE_DEFAULT))
        }
        val open = PendingIntent.getActivity(app, 0, Intent(app, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(app, "finished") else @Suppress("DEPRECATION") Notification.Builder(app)
        val n = b.setContentTitle(title).setContentText(text).setStyle(Notification.BigTextStyle().bigText(text))
            .setSmallIcon(android.R.drawable.stat_sys_download_done).setAutoCancel(true).setContentIntent(open).build()
        try {
            nm.notify(note++, n)
        } catch (e: SecurityException) {
            // the user said no to notifications
        }
    }
}

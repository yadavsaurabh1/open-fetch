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

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun provideFlutterEngine(context: Context): FlutterEngine = Bridge.engine(context)

    override fun onCreate(saved: Bundle?) {
        super.onCreate(saved)
        Bridge.activity = this
        // a window that is only being brought back has handed its link over before
        val again = saved != null || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (!again) Bridge.link(linkOf(intent))
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        Bridge.link(linkOf(intent))
    }

    override fun onDestroy() {
        if (Bridge.activity === this) Bridge.activity = null
        super.onDestroy()
    }

    private fun linkOf(i: Intent?): Map<String, Any?>? {
        if (i == null) return null
        if (i.action == Intent.ACTION_SEND) return i.getStringExtra(Intent.EXTRA_TEXT)?.let { mapOf("text" to it) }
        if (i.action != Intent.ACTION_VIEW) return null
        val uri = i.data ?: return null
        if (uri.scheme == "magnet") return mapOf("text" to uri.toString())
        return try {
            contentResolver.openInputStream(uri)?.use { s ->
                val b = s.readBytes()
                if (b.size > 20 shl 20) null else mapOf("torrent" to b)
            }
        } catch (e: Exception) {
            null
        }
    }

    fun askRights() {
        val want = ArrayList<String>()
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            want.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        if (Build.VERSION.SDK_INT < 30 && checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
            want.add(Manifest.permission.WRITE_EXTERNAL_STORAGE)
        }
        if (want.isNotEmpty()) requestPermissions(want.toTypedArray(), 1)
    }
}

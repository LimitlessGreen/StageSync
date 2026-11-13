package de.stagesync.app

import android.content.Context
import android.net.wifi.WifiManager
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    // Ohne diese Sperre verwirft Android im WLAN eingehende Multicast-Pakete –
    // dann findet die App den Show-Rechner (mDNS, _stagesync._tcp) nicht.
    private var multicast: WifiManager.MulticastLock? = null

    override fun onResume() {
        super.onResume()
        if (multicast == null) {
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            multicast = wifi?.createMulticastLock("stagesync-mdns")?.apply { setReferenceCounted(false) }
        }
        try { multicast?.acquire() } catch (_: Exception) {}
    }

    override fun onPause() {
        try { multicast?.release() } catch (_: Exception) {}
        super.onPause()
    }
}

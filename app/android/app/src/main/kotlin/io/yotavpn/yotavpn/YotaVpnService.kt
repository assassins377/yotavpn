package io.yotavpn.yotavpn

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import org.json.JSONObject
import kotlin.concurrent.thread

class YotaVpnService : VpnService(), CorePlatform {
    companion object {
        const val ACTION_START = "io.yotavpn.START"
        const val ACTION_STOP = "io.yotavpn.STOP"
        const val EXTRA_CONFIG = "config"
        private const val CHANNEL_ID = "vpn"
        private const val NOTIFICATION_ID = 1

        fun start(context: Context, config: String) {
            val i = Intent(context, YotaVpnService::class.java).setAction(ACTION_START).putExtra(EXTRA_CONFIG, config)
            if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(i) else context.startService(i)
        }

        fun stop(context: Context) {
            context.startService(Intent(context, YotaVpnService::class.java).setAction(ACTION_STOP))
        }
    }

    private val core: CoreBridge = GoCoreBridge
    private var tun: ParcelFileDescriptor? = null
    private val monitor by lazy {
        NetworkMonitor(this) { network ->
            // Keep Android's view of the VPN (metered state, etc.) in sync on Wi-Fi <-> mobile switches.
            runCatching { setUnderlyingNetworks(network?.let { arrayOf(it) }) }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> stopCore()
            ACTION_START -> {
                val config = intent.getStringExtra(EXTRA_CONFIG) ?: return START_NOT_STICKY
                startForegroundCompat()
                CoreEvents.status("starting")
                thread(name = "yota-core-start") {
                    try {
                        // Android's cwd is "/", which is read-only: put cache.db etc. in the app dirs.
                        core.setup(filesDir.absolutePath, java.io.File(filesDir, "sing-box").absolutePath, cacheDir.absolutePath)
                        core.start(config, this)
                        CoreEvents.status("running")
                    } catch (e: Throwable) {
                        CoreEvents.log("error", e.message ?: e.toString())
                        CoreEvents.status("error")
                        stopCore()
                    }
                }
            }
        }
        return START_NOT_STICKY
    }

    override fun onRevoke() = stopCore()

    override fun onDestroy() {
        runCatching { core.stop() }
        closeTun()
        monitor.shutdown()
        super.onDestroy()
    }

    private fun stopCore() {
        runCatching { core.stop() }.onFailure { CoreEvents.log("error", it.toString()) }
        closeTun()
        if (CoreEvents.lastStatus != "error") CoreEvents.status("stopped")
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun closeTun() {
        runCatching { tun?.close() }
        tun = null
    }

    // --- CorePlatform (called from Go threads) ---

    override fun openTun(configJson: String): Int {
        val cfg = JSONObject(configJson)
        val b = Builder().setSession("Yotavpn").setMtu(cfg.optInt("mtu", 9000))
        if (Build.VERSION.SDK_INT >= 29) b.setMetered(false)
        cfg.optJSONArray("addresses")?.let { a ->
            for (i in 0 until a.length()) {
                val (ip, prefix) = a.getString(i).split("/")
                b.addAddress(ip, prefix.toInt())
            }
        }
        cfg.optJSONArray("routes")?.let { a ->
            for (i in 0 until a.length()) {
                val (ip, prefix) = a.getString(i).split("/")
                b.addRoute(ip, prefix.toInt())
            }
        }
        if (Build.VERSION.SDK_INT >= 33) {
            cfg.optJSONArray("exclude_routes")?.let { a ->
                for (i in 0 until a.length()) {
                    val (ip, prefix) = a.getString(i).split("/")
                    runCatching { b.excludeRoute(android.net.IpPrefix(java.net.InetAddress.getByName(ip), prefix.toInt())) }
                }
            }
        }
        monitor.defaultNetwork?.let { b.setUnderlyingNetworks(arrayOf(it)) }
        cfg.optJSONArray("dns_servers")?.let { a -> for (i in 0 until a.length()) b.addDnsServer(a.getString(i)) }
        // Our own app is deliberately NOT excluded (same as sing-box-for-android):
        // core sockets bypass the tunnel via protect(), and excluding the app
        // would route replies of the TUN stack's own sockets past the VPN.
        cfg.optJSONArray("exclude_package")?.let { a ->
            for (i in 0 until a.length()) runCatching { b.addDisallowedApplication(a.getString(i)) }
        }
        val pfd = b.establish() ?: throw IllegalStateException("VPN permission revoked")
        tun = pfd
        return pfd.fd // Go dup()s this fd; we keep pfd open until stop.
    }

    override fun protectFd(fd: Int) {
        if (!protect(fd)) throw IllegalStateException("protect($fd) failed")
    }

    override fun log(level: String, message: String) = CoreEvents.log(level, message)

    override fun startDefaultInterfaceMonitor(listener: DefaultInterfaceListener) = monitor.start(listener)

    override fun closeDefaultInterfaceMonitor() = monitor.close()

    override fun getInterfaces(): String = monitor.interfacesJson()

    override fun lookupHost(network: String, domain: String): String = monitor.lookupHost(network, domain)

    override fun findConnectionOwnerUid(protocol: Int, srcAddr: String, srcPort: Int, dstAddr: String, dstPort: Int): Int =
        monitor.connectionOwnerUid(protocol, srcAddr, srcPort, dstAddr, dstPort)

    override fun packageNameByUid(uid: Int): String =
        packageManager.getPackagesForUid(uid)?.joinToString("\n") ?: ""

    private fun startForegroundCompat() {
        val nm = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL_ID, "VPN", NotificationManager.IMPORTANCE_LOW))
        }
        val open = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE,
        )
        val stop = PendingIntent.getService(
            this, 1, Intent(this, YotaVpnService::class.java).setAction(ACTION_STOP), PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL_ID) else @Suppress("DEPRECATION") Notification.Builder(this)
        val n = builder
            .setContentTitle("Yotavpn")
            .setContentText("VPN подключён")
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setContentIntent(open)
            .addAction(Notification.Action.Builder(null, "Отключить", stop).build())
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED)
        } else {
            startForeground(NOTIFICATION_ID, n)
        }
    }
}

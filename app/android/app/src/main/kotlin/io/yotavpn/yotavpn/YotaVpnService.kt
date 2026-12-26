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
import java.util.concurrent.TimeUnit
import java.util.concurrent.Executors

class YotaVpnService : VpnService(), CorePlatform {
    companion object {
        const val ACTION_START = "io.yotavpn.START"
        const val ACTION_STOP = "io.yotavpn.STOP"
        const val EXTRA_CONFIG = "config"

        /** Process-wide: a stop (or newer start) invalidates any start in flight. */
        private val guard = StartGuard()
        private val worker = Executors.newSingleThreadScheduledExecutor { r ->
            Thread(r, "yota-core").apply { isDaemon = true }
        }
        private const val CHANNEL_ID = "vpn"
        private const val NOTIFICATION_ID = 1

        fun startProbe(context: Context, id: String, config: String, done: (Int?) -> Unit) {
            worker.execute {
                val port = runCatching { ProfileProbe.start(context, id, config) }.getOrNull()
                // Also release the probe if its Flutter engine disappears.
                if (port != null) worker.schedule(Runnable { ProfileProbe.stop(id) }, 60, TimeUnit.SECONDS)
                done(port)
            }
        }

        fun stopProbe(id: String, done: (Boolean) -> Unit) {
            worker.execute { done(runCatching { ProfileProbe.stop(id) }.isSuccess) }
        }

        fun start(context: Context, config: String) {
            val i = Intent(context, YotaVpnService::class.java).setAction(ACTION_START).putExtra(EXTRA_CONFIG, config)
            if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(i) else context.startService(i)
        }

        fun stop(context: Context) {
            context.startService(Intent(context, YotaVpnService::class.java).setAction(ACTION_STOP))
        }
    }

    private val core: CoreBridge = GoCoreBridge
    @Volatile private var tun: ParcelFileDescriptor? = null
    private val monitorDelegate = lazy {
        NetworkMonitor(this) { network ->
            // null means "system default", which can be this VPN. An empty list means no upstream.
            val networks = if (network == null) emptyArray() else arrayOf(network)
            runCatching { setUnderlyingNetworks(networks) }
        }
    }
    private val monitor by monitorDelegate

    /** Generation of the start this instance is currently running (checked inside openTun & co). */
    @Volatile private var startGen = 0

    private val lifecycle = CoreLifecycle(guard, object : CoreLifecycle.Ops {
        override fun setup() {
            // Android's cwd is "/", which is read-only: put cache.db etc. in the app dirs.
            core.setup(filesDir.absolutePath, java.io.File(filesDir, "sing-box").absolutePath, cacheDir.absolutePath)
        }

        override fun startCore(config: String) = core.start(config, this@YotaVpnService)

        override fun hasTun(): Boolean = tun != null

        override fun stopCore() {
            // A late onDestroy from a previously stopped VPN must not kill a probe.
            if (!ProfileProbe.running) core.stop()
        }
        override fun closeTun() = this@YotaVpnService.closeTun()
        override fun closeMonitor() {
            if (monitorDelegate.isInitialized()) monitor.close()
        }

        override fun publishRunning() = CoreEvents.status("running", core.diagnosticsPort())
        override fun publishError(e: Throwable) {
            CoreEvents.log("error", e.message ?: e.toString())
            CoreEvents.status("error")
        }
    })

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> requestStop(startId)
            ACTION_START -> {
                val config = intent.getStringExtra(EXTRA_CONFIG) ?: return START_NOT_STICKY
                startForegroundCompat()
                val gen = guard.begin { CoreEvents.status("starting") }
                // One serial worker for every start and teardown: a stop that arrives
                // while Core.start is blocked is queued behind it, and the cancelled
                // start cleans up after itself as soon as it returns.
                worker.execute {
                    if (!guard.isCurrent(gen)) return@execute
                    ProfileProbe.stop()
                    startGen = gen
                    val outcome = lifecycle.runStart(gen, config)
                    if (outcome == CoreLifecycle.Outcome.FAILED) {
                        stopForeground(STOP_FOREGROUND_REMOVE)
                        stopSelf(startId)
                    }
                }
            }
        }
        return START_NOT_STICKY
    }

    override fun onRevoke() = requestStop(null)

    override fun onDestroy() {
        // Never block the main thread on a Core.start that is still running.
        guard.cancel()
        worker.execute {
            lifecycle.teardown()
            if (monitorDelegate.isInitialized()) monitor.shutdown()
        }
        super.onDestroy()
    }

    /**
     * Disconnect: invalidates any start in flight right away (so it can never
     * reach "running"), reports "stopped", removes the notification, and queues
     * the teardown. If Core.start is still blocked, the cancelled start cleans
     * up itself when it returns and the queued teardown then finds nothing to do.
     */
    private fun requestStop(startId: Int?) {
        guard.cancel { CoreEvents.status("stopped") }
        stopForeground(STOP_FOREGROUND_REMOVE)
        worker.execute {
            lifecycle.teardown()
            // stopSelf(startId) is a no-op when a newer start command arrived meanwhile.
            if (startId != null) stopSelf(startId) else stopSelf()
        }
    }

    private fun closeTun() {
        val t = tun
        tun = null
        runCatching { t?.close() }
    }

    // --- CorePlatform (called from Go threads) ---

    override fun openTun(configJson: String): Int {
        guard.checkpoint(startGen) // before opening the TUN
        val cfg = JSONObject(configJson)
        val b = Builder().setSession("Yotavpn").setMtu(cfg.optInt("mtu", 9000))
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
        // include_package and exclude_package cannot be combined on one Builder.
        val include = cfg.optJSONArray("include_package")
        if (include != null && include.length() > 0) {
            for (i in 0 until include.length()) {
                val pkg = include.getString(i)
                if (pkg != packageName) runCatching { b.addAllowedApplication(pkg) }
            }
        } else {
            cfg.optJSONArray("exclude_package")?.let { a ->
                for (i in 0 until a.length()) {
                    val pkg = a.getString(i)
                    if (pkg != packageName) runCatching { b.addDisallowedApplication(pkg) }
                }
            }
        }
        val pfd = b.establish() ?: throw IllegalStateException("VPN permission revoked")
        if (!guard.isCurrent(startGen)) {
            // Cancelled while establish() was running: do not keep the TUN.
            runCatching { pfd.close() }
            throw StartCancelledException()
        }
        tun = pfd
        return pfd.fd // Go dup()s this fd; we keep pfd open until stop.
    }

    override fun protectFd(fd: Int) {
        if (!protect(fd)) throw IllegalStateException("protect($fd) failed")
    }

    override fun log(level: String, message: String) = CoreEvents.log(level, message)

    override fun startDefaultInterfaceMonitor(listener: DefaultInterfaceListener) {
        guard.checkpoint(startGen)
        monitor.start(listener)
    }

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

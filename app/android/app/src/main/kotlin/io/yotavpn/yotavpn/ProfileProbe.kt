package io.yotavpn.yotavpn

import android.content.Context
import org.json.JSONObject

/**
 * Runs on the same serial worker as YotaVpnService. The probe never owns a
 * VpnService, never publishes a VPN status and may only stop its own instance.
 */
internal object ProfileProbe {
    private var owner: String? = null
    private var platform: ProbePlatform? = null
    val running: Boolean get() = owner != null

    fun start(context: Context, id: String, config: String): Int {
        val core = GoCoreBridge
        check(!running && core.status() in setOf("stopped", "error"))
        val document = JSONObject(config)
        require(!document.has("inbounds"))
        val clash = document.getJSONObject("experimental").getJSONObject("clash_api")
        require(clash.getString("external_controller") == "127.0.0.1:0" && clash.getString("secret").isNotBlank())
        core.setup(context.filesDir.absolutePath, java.io.File(context.filesDir, "sing-box").absolutePath,
            context.cacheDir.absolutePath)
        val callbacks = ProbePlatform(context)
        try {
            core.start(config, callbacks)
            owner = id
            platform = callbacks
            val port = core.diagnosticsPort()
            check(port in 1..65535)
            return port
        } catch (e: Throwable) {
            if (owner == id) stop(id) else callbacks.close()
            throw e
        }
    }

    fun stop(id: String? = owner) {
        if (id == null || owner != id) return
        try {
            GoCoreBridge.stop()
        } finally {
            owner = null
            platform?.close()
            platform = null
        }
    }
}

private class ProbePlatform(private val context: Context) : CorePlatform {
    private val monitor = NetworkMonitor(context) {}
    fun close() = monitor.shutdown()
    override fun openTun(configJson: String): Int = error("Unexpected TUN during a profile check")
    // There is no YotaVPN interface during an idle check. Use ordinary app sockets.
    override fun protectFd(fd: Int) = Unit
    override fun log(level: String, message: String) = Unit
    override fun startDefaultInterfaceMonitor(listener: DefaultInterfaceListener) = monitor.start(listener)
    override fun closeDefaultInterfaceMonitor() = monitor.close()
    override fun getInterfaces(): String = monitor.interfacesJson()
    override fun lookupHost(network: String, domain: String): String = monitor.lookupHost(network, domain)
    override fun findConnectionOwnerUid(protocol: Int, srcAddr: String, srcPort: Int, dstAddr: String, dstPort: Int) =
        monitor.connectionOwnerUid(protocol, srcAddr, srcPort, dstAddr, dstPort)
    override fun packageNameByUid(uid: Int) = context.packageManager.getPackagesForUid(uid)?.joinToString("\n") ?: ""
}

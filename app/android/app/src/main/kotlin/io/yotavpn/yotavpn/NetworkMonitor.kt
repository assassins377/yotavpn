package io.yotavpn.yotavpn

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import org.json.JSONArray
import org.json.JSONObject
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface

/**
 * Everything the core would otherwise read via netlink, implemented with
 * ConnectivityManager (modelled on sing-box-for-android's DefaultNetworkMonitor
 * and PlatformInterfaceWrapper).
 */
class NetworkMonitor(private val context: Context, private val onUnderlyingChanged: (Network?) -> Unit) {
    private val cm = context.getSystemService(ConnectivityManager::class.java)
    private val thread = HandlerThread("yota-network").apply { start() }
    private val handler = Handler(thread.looper)
    @Volatile private var listener: DefaultInterfaceListener? = null
    @Volatile var defaultNetwork: Network? = null
        private set
    private var lastReported: Pair<String, Int>? = null

    private val request: NetworkRequest = NetworkRequest.Builder()
        .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
        .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
        .build()

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = select(network)
        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
            if (network == defaultNetwork || defaultNetwork == null) select(network, force = true)
        }
        override fun onLinkPropertiesChanged(network: Network, lp: LinkProperties) {
            if (network == defaultNetwork || defaultNetwork == null) select(network, force = true)
        }
        override fun onLost(network: Network) {
            synchronized(this@NetworkMonitor) {
                if (network != defaultNetwork) return
                defaultNetwork = null
                lastReported = null
            }
            onUnderlyingChanged(null)
            listener?.update("", -1, false, false)
            // Another network (e.g. mobile data after Wi-Fi drops) may already be up.
            bestNetwork()?.let { select(it) }
        }
    }

    @Synchronized
    private fun select(network: Network, force: Boolean = false) {
        val caps = cm.getNetworkCapabilities(network) ?: return
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return
        val name = cm.getLinkProperties(network)?.interfaceName ?: return
        val index = interfaceIndex(name)
        if (index < 0) return
        val changed = network != defaultNetwork || lastReported != (name to index)
        defaultNetwork = network
        if (!changed && !force) return
        lastReported = name to index
        if (changed) onUnderlyingChanged(network)
        val expensive = !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
        listener?.update(name, index, expensive, false)
    }

    private fun bestNetwork(): Network? {
        val active = cm.activeNetwork
        if (active != null && cm.getNetworkCapabilities(active)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == false) {
            return active
        }
        @Suppress("DEPRECATION")
        val candidates = cm.allNetworks.filter { n ->
            val c = cm.getNetworkCapabilities(n) ?: return@filter false
            !c.hasTransport(NetworkCapabilities.TRANSPORT_VPN) && c.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        }
        // Prefer a validated network (e.g. mobile data over Wi-Fi without internet).
        return candidates.firstOrNull {
            cm.getNetworkCapabilities(it)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
        } ?: candidates.firstOrNull()
    }

    fun start(l: DefaultInterfaceListener) {
        listener = l
        // Report the current network synchronously so the core has a default interface at start.
        bestNetwork()?.let { select(it, force = true) }
        when {
            Build.VERSION.SDK_INT >= 31 -> cm.registerBestMatchingNetworkCallback(request, callback, handler)
            // REQUEST, not LISTEN: since the app itself is inside the VPN,
            // registerDefaultNetworkCallback would report the VPN network.
            Build.VERSION.SDK_INT >= 26 -> cm.requestNetwork(request, callback, handler)
            else -> cm.requestNetwork(request, callback)
        }
    }

    fun close() {
        listener = null
        runCatching { cm.unregisterNetworkCallback(callback) }
    }

    fun shutdown() {
        close()
        thread.quitSafely()
    }

    private fun interfaceIndex(name: String): Int =
        runCatching { NetworkInterface.getByName(name)?.index ?: -1 }.getOrDefault(-1)

    fun interfacesJson(): String {
        val out = JSONArray()
        @Suppress("DEPRECATION")
        for (network in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(network) ?: continue
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue
            val lp = cm.getLinkProperties(network) ?: continue
            val name = lp.interfaceName ?: continue
            val ni = runCatching { NetworkInterface.getByName(name) }.getOrNull() ?: continue
            val type = when {
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
                else -> "other"
            }
            out.put(JSONObject().apply {
                put("name", name)
                put("index", ni.index)
                put("mtu", runCatching { ni.mtu }.getOrDefault(1500))
                put("addresses", JSONArray(lp.linkAddresses.map { "${it.address.hostAddress}/${it.prefixLength}" }))
                put("type", type)
                put("dns", JSONArray(lp.dnsServers.mapNotNull { it.hostAddress }))
                put("gateways", JSONArray(lp.routes.filter { it.isDefaultRoute && it.gateway != null }.mapNotNull { it.gateway?.hostAddress }))
                put("metered", !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED))
                put("up", runCatching { ni.isUp }.getOrDefault(true))
                put("loopback", runCatching { ni.isLoopback }.getOrDefault(false))
                put("multicast", runCatching { ni.supportsMulticast() }.getOrDefault(false))
                put("p2p", runCatching { ni.isPointToPoint }.getOrDefault(false))
            })
        }
        return out.toString()
    }

    /** Resolves on the underlying network (never through our own tunnel). */
    fun lookupHost(network: String, domain: String): String {
        // Never fall back to InetAddress.getAllByName: with the VPN up that query
        // would enter our own TUN and be hijacked back into this resolver.
        val n = defaultNetwork ?: bestNetwork() ?: throw IllegalStateException("no underlying network")
        val all: Array<InetAddress> = n.getAllByName(domain)
        return all.filter { if (network == "ip6") it is Inet6Address else it is Inet4Address }
            .mapNotNull { it.hostAddress?.substringBefore('%') }
            .joinToString("\n")
    }

    fun connectionOwnerUid(protocol: Int, src: String, srcPort: Int, dst: String, dstPort: Int): Int {
        if (Build.VERSION.SDK_INT < 29) throw UnsupportedOperationException("getConnectionOwnerUid requires Android 10")
        val uid = cm.getConnectionOwnerUid(
            protocol,
            InetSocketAddress(InetAddress.getByName(src), srcPort),
            InetSocketAddress(InetAddress.getByName(dst), dstPort),
        )
        if (uid == android.os.Process.INVALID_UID) throw IllegalStateException("owner not found")
        return uid
    }
}

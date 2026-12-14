package io.yotavpn.yotavpn

/** Receives default (underlying, non-VPN) network changes for the core. */
fun interface DefaultInterfaceListener {
    /** [index] -1 means there is no network. */
    fun update(name: String, index: Int, expensive: Boolean, constrained: Boolean)
}

/**
 * Callbacks from the Go core into the app. Android forbids netlink for apps,
 * so the core learns everything about networks through this interface
 * (same design as sing-box's libbox / sing-box-for-android).
 */
interface CorePlatform {
    /** Builds the TUN interface from TunConfig JSON and returns its fd. */
    fun openTun(configJson: String): Int
    /** VpnService.protect(fd) for sockets created by the core. */
    fun protectFd(fd: Int)
    fun log(level: String, message: String)
    fun startDefaultInterfaceMonitor(listener: DefaultInterfaceListener)
    fun closeDefaultInterfaceMonitor()
    /** JSON array of interfaces (see core/mobile/interfaces.go). */
    fun getInterfaces(): String
    /** Newline separated addresses of [domain] resolved on the underlying network. */
    fun lookupHost(network: String, domain: String): String
    fun findConnectionOwnerUid(protocol: Int, srcAddr: String, srcPort: Int, dstAddr: String, dstPort: Int): Int
    fun packageNameByUid(uid: Int): String
}

/** Abstraction over the gomobile binding (see GoCoreBridge in withCore / noCore source sets). */
interface CoreBridge {
    /** Writable app directories (like libbox.Setup); must be called before [start]. */
    fun setup(basePath: String, workingPath: String, tempPath: String) {}
    fun start(config: String, platform: CorePlatform)
    fun stop()
    fun status(): String
    fun diagnosticsPort(): Int = 0
    fun version(): String
}

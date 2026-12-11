package io.yotavpn.yotavpn

/** Callbacks from the Go core into the VpnService. */
interface CorePlatform {
    /** Builds the TUN interface from TunConfig JSON and returns its detached fd. */
    fun openTun(configJson: String): Int
    /** VpnService.protect(fd) for sockets created by the core. */
    fun protectFd(fd: Int)
    fun log(level: String, message: String)
}

/** Abstraction over the gomobile binding (see GoCoreBridge in withCore / noCore source sets). */
interface CoreBridge {
    fun start(config: String, platform: CorePlatform)
    fun stop()
    fun status(): String
    fun version(): String
}

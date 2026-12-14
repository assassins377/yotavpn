package io.yotavpn.yotavpn

import io.yotavpn.core.mobile.InterfaceListener
import io.yotavpn.core.mobile.Mobile
import io.yotavpn.core.mobile.Platform

/** Real bridge: compiled only when app/libs/yotacore.aar exists (make -C core android). */
object GoCoreBridge : CoreBridge {
    override fun setup(basePath: String, workingPath: String, tempPath: String) =
        Mobile.setup(basePath, workingPath, tempPath)

    override fun start(config: String, platform: CorePlatform) {
        Mobile.start(config, object : Platform {
            override fun openTun(configJSON: String): Int = platform.openTun(configJSON)
            override fun protect(fd: Int) = platform.protectFd(fd)
            override fun writeLog(level: String, message: String) = platform.log(level, message)
            override fun startDefaultInterfaceMonitor(listener: InterfaceListener) =
                platform.startDefaultInterfaceMonitor { name, index, expensive, constrained ->
                    listener.updateDefaultInterface(name, index, expensive, constrained)
                }
            override fun closeDefaultInterfaceMonitor() = platform.closeDefaultInterfaceMonitor()
            override fun getInterfaces(): String = platform.getInterfaces()
            override fun lookupHost(network: String, domain: String): String = platform.lookupHost(network, domain)
            override fun findConnectionOwnerUid(
                ipProtocol: Int, sourceAddress: String, sourcePort: Int, destinationAddress: String, destinationPort: Int,
            ): Int = platform.findConnectionOwnerUid(ipProtocol, sourceAddress, sourcePort, destinationAddress, destinationPort)
            override fun packageNameByUid(uid: Int): String = platform.packageNameByUid(uid)
        })
    }

    override fun stop() = Mobile.stop()
    override fun status(): String = Mobile.status()
    override fun diagnosticsPort(): Int = Mobile.diagnosticsPort()
    override fun version(): String = Mobile.version()
}

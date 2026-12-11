package io.yotavpn.yotavpn

import io.yotavpn.core.mobile.Mobile
import io.yotavpn.core.mobile.Platform

/** Real bridge: compiled only when app/libs/yotacore.aar exists (make -C core android). */
object GoCoreBridge : CoreBridge {
    override fun start(config: String, platform: CorePlatform) {
        Mobile.start(config, object : Platform {
            override fun openTun(configJSON: String): Int = platform.openTun(configJSON)
            override fun protect(fd: Int) = platform.protectFd(fd)
            override fun writeLog(level: String, message: String) = platform.log(level, message)
        })
    }

    override fun stop() = Mobile.stop()
    override fun status(): String = Mobile.status()
    override fun version(): String = Mobile.version()
}

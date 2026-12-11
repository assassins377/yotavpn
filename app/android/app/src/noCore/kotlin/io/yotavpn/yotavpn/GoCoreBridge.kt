package io.yotavpn.yotavpn

/**
 * Stub used when app/libs/yotacore.aar is missing, so the APK still builds.
 * TODO: build the core with `make -C core android` to switch to the real bridge.
 */
object GoCoreBridge : CoreBridge {
    override fun start(config: String, platform: CorePlatform) {
        throw IllegalStateException("Ядро не собрано: нет app/libs/yotacore.aar (make -C core android)")
    }

    override fun stop() {}
    override fun status(): String = "stopped"
    override fun version(): String = "no-core"
}

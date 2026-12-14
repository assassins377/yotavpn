package io.yotavpn.yotavpn

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel

/** Delivers status/log events to Dart on the main thread. */
object CoreEvents : EventChannel.StreamHandler {
    private data class Status(val value: String, val diagnosticsPort: Int = 0)

    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    @Volatile private var lastStatus = Status("stopped")

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
        publishStatus(lastStatus)
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    fun status(value: String, diagnosticsPort: Int = 0) {
        val status = Status(value, diagnosticsPort)
        lastStatus = status
        android.util.Log.i("Yotavpn", "status: $value")
        publishStatus(status)
    }

    private fun publishStatus(status: Status) {
        main.post {
            sink?.success(mapOf("type" to "status", "value" to status.value, "diagnosticsPort" to status.diagnosticsPort))
        }
    }

    fun log(level: String, message: String) {
        // Mirror to logcat (`adb logcat -s Yotavpn`) for debugging without the UI.
        when (level) {
            "error", "fatal", "panic" -> android.util.Log.e("Yotavpn", message)
            "warn" -> android.util.Log.w("Yotavpn", message)
            else -> android.util.Log.i("Yotavpn", message)
        }
        main.post { sink?.success(mapOf("type" to "log", "level" to level, "message" to message)) }
    }
}

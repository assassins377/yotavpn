package io.yotavpn.yotavpn

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel

/** Delivers status/log events to Dart on the main thread. */
object CoreEvents : EventChannel.StreamHandler {
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    @Volatile var lastStatus: String = "stopped"
        private set

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
        status(lastStatus)
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    fun status(value: String) {
        lastStatus = value
        main.post { sink?.success(mapOf("type" to "status", "value" to value)) }
    }

    fun log(level: String, message: String) {
        main.post { sink?.success(mapOf("type" to "log", "level" to level, "message" to message)) }
    }
}

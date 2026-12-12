package io.yotavpn.yotavpn

/** Thrown (and handled internally) when a start was invalidated by a stop or a newer start. */
class StartCancelledException : RuntimeException("start cancelled")

/**
 * Generation counter shared by every start/stop request of the process.
 *
 * [begin] opens a new generation for a start, [cancel] (ACTION_STOP, revoke,
 * onDestroy) invalidates whatever start is in flight immediately — it does not
 * wait for a blocked Core.start. Everything is guarded by one lock so that
 * "check that the start is still current, then publish running" cannot
 * interleave with a cancel.
 */
class StartGuard {
    private val lock = Any()
    private var generation = 0

    /** Starts a new generation, invalidating older ones. [onBegin] runs atomically with it. */
    fun begin(onBegin: () -> Unit = {}): Int = synchronized(lock) {
        generation++
        onBegin()
        generation
    }

    /** Invalidates the current generation. [onCancel] runs atomically with it. */
    fun cancel(onCancel: () -> Unit = {}): Int = synchronized(lock) {
        generation++
        onCancel()
        generation
    }

    fun isCurrent(gen: Int): Boolean = synchronized(lock) { gen == generation }

    /** Throws [StartCancelledException] when [gen] is no longer current. */
    fun checkpoint(gen: Int) {
        if (!isCurrent(gen)) throw StartCancelledException()
    }

    /** Runs [block] only if [gen] is still current, atomically w.r.t. [cancel]. */
    fun runIfCurrent(gen: Int, block: () -> Unit): Boolean = synchronized(lock) {
        if (gen != generation) {
            false
        } else {
            block()
            true
        }
    }
}

/**
 * Orchestrates one core start with cancellation checkpoints, independent of
 * Android classes so it can be unit-tested on the JVM.
 *
 * All calls must run on the single serial worker that also performs
 * teardown, so a late-finishing start can never overlap with a teardown.
 */
class CoreLifecycle(private val guard: StartGuard, private val ops: Ops) {
    interface Ops {
        /** Cheap preparation (writable dirs). */
        fun setup()

        /** Blocking Core.start(...); may call back into openTun etc. */
        fun startCore(config: String)

        /** True when the core opened the VPN TUN (openTun succeeded and is still held). */
        fun hasTun(): Boolean

        fun stopCore()
        fun closeTun()
        fun closeMonitor()
        fun publishRunning()
        fun publishError(e: Throwable)
    }

    enum class Outcome { RUNNING, CANCELLED, FAILED }

    /**
     * Runs a start for generation [gen]. Checkpoints: before anything is
     * opened, before Core.start, and right after Core.start returns (the
     * TUN checkpoints live in openTun). After that the TUN must really be open
     * ([Ops.hasTun]), otherwise the start fails instead of publishing "running". A cancelled start tears everything it
     * opened down again (core, TUN, monitor) and never publishes "running".
     */
    fun runStart(gen: Int, config: String): Outcome {
        try {
            guard.checkpoint(gen)
            ops.setup()
            guard.checkpoint(gen)
            ops.startCore(config)
            guard.checkpoint(gen)
            // A core that started without a TUN (e.g. a proxy-only config) would report
            // "running" while no traffic is tunnelled: treat that as a failed start.
            if (!ops.hasTun()) throw IllegalStateException("VPN tunnel (TUN) was not opened")
            if (!guard.runIfCurrent(gen) { ops.publishRunning() }) throw StartCancelledException()
            return Outcome.RUNNING
        } catch (e: Throwable) {
            if (e is StartCancelledException || !guard.isCurrent(gen)) {
                // Cancelled (by stop / revoke / a newer start), possibly surfacing as a
                // start failure because openTun refused: clean up quietly.
                teardown()
                return Outcome.CANCELLED
            }
            guard.runIfCurrent(gen) { ops.publishError(e) }
            teardown()
            return Outcome.FAILED
        }
    }

    /** Idempotent: stops the core, closes the TUN and the network monitor. */
    fun teardown() {
        runCatching { ops.stopCore() }
        runCatching { ops.closeTun() }
        runCatching { ops.closeMonitor() }
    }
}

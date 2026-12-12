package io.yotavpn.yotavpn

import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Records every operation in order; hooks let a test block or fail a step. */
private class FakeOps(
    private val onStartCore: (FakeOps) -> Unit = {},
    private val onSetup: () -> Unit = {},
    private val opensTun: Boolean = true,
) : CoreLifecycle.Ops {
    val events = java.util.Collections.synchronizedList(mutableListOf<String>())
    override fun setup() {
        events += "setup"
        onSetup()
    }

    override fun startCore(config: String) {
        events += "start:$config"
        onStartCore(this)
        events += "start-returned"
    }

    override fun hasTun(): Boolean = opensTun

    override fun stopCore() { events += "stopCore" }
    override fun closeTun() { events += "closeTun" }
    override fun closeMonitor() { events += "closeMonitor" }
    override fun publishRunning() { events += "running" }
    override fun publishError(e: Throwable) { events += "error:${e.message}" }
}

class CoreLifecycleTest {
    private val cleanup = listOf("stopCore", "closeTun", "closeMonitor")

    @Test
    fun normalStartPublishesRunningOnly() {
        val guard = StartGuard()
        val ops = FakeOps()
        val gen = guard.begin()
        assertEquals(CoreLifecycle.Outcome.RUNNING, CoreLifecycle(guard, ops).runStart(gen, "cfg"))
        assertEquals(listOf("setup", "start:cfg", "start-returned", "running"), ops.events)
    }

    @Test
    fun coreStartedWithoutTunFailsPublishesErrorAndTearsDown() {
        val guard = StartGuard()
        val ops = FakeOps(opensTun = false)
        val gen = guard.begin()
        assertEquals(CoreLifecycle.Outcome.FAILED, CoreLifecycle(guard, ops).runStart(gen, "cfg"))
        assertEquals(
            listOf("setup", "start:cfg", "start-returned", "error:VPN tunnel (TUN) was not opened") + cleanup,
            ops.events,
        )
        assertFalse(ops.events.contains("running"))
    }

    @Test
    fun coreStartedWithTunPublishesRunning() {
        val guard = StartGuard()
        val ops = FakeOps(opensTun = true)
        val gen = guard.begin()
        assertEquals(CoreLifecycle.Outcome.RUNNING, CoreLifecycle(guard, ops).runStart(gen, "cfg"))
        assertEquals("running", ops.events.last())
        assertFalse(ops.events.any { it.startsWith("error:") || it == "stopCore" })
    }

    @Test
    fun cancelledStartWithoutTunIsQuietNotAnError() {
        val guard = StartGuard()
        val ops = FakeOps(opensTun = false, onStartCore = { guard.cancel() })
        val gen = guard.begin()
        assertEquals(CoreLifecycle.Outcome.CANCELLED, CoreLifecycle(guard, ops).runStart(gen, "cfg"))
        assertFalse(ops.events.any { it.startsWith("error:") || it == "running" })
    }

    @Test
    fun stopBeforeAnythingOpensNothingAndTearsDown() {
        val guard = StartGuard()
        val ops = FakeOps()
        val gen = guard.begin()
        guard.cancel()
        assertEquals(CoreLifecycle.Outcome.CANCELLED, CoreLifecycle(guard, ops).runStart(gen, "cfg"))
        assertEquals(cleanup, ops.events) // no setup, no core start, never "running"
    }

    @Test
    fun stopDuringSetupSkipsCoreStart() {
        val guard = StartGuard()
        val ops = FakeOps(onSetup = { guard.cancel() })
        val gen = guard.begin()
        assertEquals(CoreLifecycle.Outcome.CANCELLED, CoreLifecycle(guard, ops).runStart(gen, "cfg"))
        assertFalse(ops.events.any { it.startsWith("start:") })
        assertEquals(listOf("setup") + cleanup, ops.events)
    }

    @Test
    fun stopWhileCoreStartIsBlockedCleansUpWhenItReturnsAndNeverRuns() {
        val guard = StartGuard()
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val ops = FakeOps(onStartCore = {
            entered.countDown()
            assertTrue(release.await(5, TimeUnit.SECONDS))
        })
        val lifecycle = CoreLifecycle(guard, ops)
        val worker = Executors.newSingleThreadExecutor()
        val gen = guard.begin()
        val outcome = AtomicReference<CoreLifecycle.Outcome>()
        val done = CountDownLatch(1)
        worker.execute { outcome.set(lifecycle.runStart(gen, "cfg")); done.countDown() }
        assertTrue(entered.await(5, TimeUnit.SECONDS))

        // ACTION_STOP arrives while Core.start is still blocked: it must not wait for it,
        // and the queued teardown runs behind the blocked start on the same worker.
        val stopRequested = System.nanoTime()
        guard.cancel()
        worker.execute { lifecycle.teardown() }
        assertTrue("cancel() must not block", System.nanoTime() - stopRequested < 1_000_000_000L)

        release.countDown()
        assertTrue(done.await(5, TimeUnit.SECONDS))
        worker.shutdown()
        assertTrue(worker.awaitTermination(5, TimeUnit.SECONDS))

        assertEquals(CoreLifecycle.Outcome.CANCELLED, outcome.get())
        assertFalse("running must never be published", ops.events.contains("running"))
        // Core stopped right after the blocked start returned, then the queued teardown ran again (idempotent).
        val afterReturn = ops.events.drop(ops.events.indexOf("start-returned") + 1)
        assertEquals(cleanup + cleanup, afterReturn)
    }

    @Test
    fun stopAfterCoreStartReturnedButBeforeRunningStopsTheCore() {
        val guard = StartGuard()
        val ops = FakeOps(onStartCore = { guard.cancel() }) // stop lands just before the final checkpoint
        val gen = guard.begin()
        assertEquals(CoreLifecycle.Outcome.CANCELLED, CoreLifecycle(guard, ops).runStart(gen, "cfg"))
        assertFalse(ops.events.contains("running"))
        assertEquals(listOf("setup", "start:cfg", "start-returned") + cleanup, ops.events)
    }

    @Test
    fun startFailingBecauseOpenTunRefusedAfterCancelIsQuietNotAnError() {
        val guard = StartGuard()
        val ops = FakeOps(onStartCore = {
            guard.cancel()
            throw StartCancelledException() // what openTun throws after establish() when cancelled
        })
        val gen = guard.begin()
        assertEquals(CoreLifecycle.Outcome.CANCELLED, CoreLifecycle(guard, ops).runStart(gen, "cfg"))
        assertFalse(ops.events.any { it.startsWith("error") })
        assertTrue(ops.events.containsAll(cleanup))
    }

    @Test
    fun genuineFailureReportsErrorAndTearsDown() {
        val guard = StartGuard()
        val ops = FakeOps(onStartCore = { throw IllegalStateException("boom") })
        val gen = guard.begin()
        assertEquals(CoreLifecycle.Outcome.FAILED, CoreLifecycle(guard, ops).runStart(gen, "cfg"))
        assertEquals(listOf("setup", "start:cfg", "error:boom") + cleanup, ops.events)
    }

    @Test
    fun failureAfterCancelIsNotReportedAsError() {
        val guard = StartGuard()
        val ops = FakeOps(onStartCore = {
            guard.cancel()
            throw IllegalStateException("vpn revoked")
        })
        val gen = guard.begin()
        assertEquals(CoreLifecycle.Outcome.CANCELLED, CoreLifecycle(guard, ops).runStart(gen, "cfg"))
        assertFalse(ops.events.any { it.startsWith("error") })
    }

    @Test
    fun newerStartInvalidatesOlderOne() {
        val guard = StartGuard()
        val old = guard.begin()
        val newer = guard.begin()
        assertFalse(guard.isCurrent(old))
        assertTrue(guard.isCurrent(newer))
        try {
            guard.checkpoint(old)
            fail("expected cancellation")
        } catch (_: StartCancelledException) {
        }
        guard.checkpoint(newer)
    }

    @Test
    fun runIfCurrentIsAtomicWithCancel() {
        val guard = StartGuard()
        val gen = guard.begin()
        var ran = false
        assertTrue(guard.runIfCurrent(gen) { ran = true })
        assertTrue(ran)
        guard.cancel()
        ran = false
        assertFalse(guard.runIfCurrent(gen) { ran = true })
        assertFalse(ran)
    }

    @Test
    fun cancelAndBeginRunTheirHooksUnderTheLock() {
        val guard = StartGuard()
        val seen = mutableListOf<String>()
        val g = guard.begin { seen += "begin" }
        guard.cancel { seen += "cancel" }
        assertEquals(listOf("begin", "cancel"), seen)
        assertFalse(guard.isCurrent(g))
    }

    @Test
    fun stressStopNeverLeavesRunningAfterStopped() {
        // Hammer the "check current, publish running" vs "cancel, publish stopped" race.
        repeat(2000) {
            val guard = StartGuard()
            val statuses = java.util.Collections.synchronizedList(mutableListOf<String>())
            val ops = object : CoreLifecycle.Ops {
                override fun setup() {}
                override fun startCore(config: String) {}
                override fun hasTun(): Boolean = true
                override fun stopCore() {}
                override fun closeTun() {}
                override fun closeMonitor() {}
                override fun publishRunning() { statuses += "running" }
                override fun publishError(e: Throwable) {}
            }
            val gen = guard.begin()
            val go = CountDownLatch(1)
            val starter = Thread { go.await(); CoreLifecycle(guard, ops).runStart(gen, "cfg") }
            val stopper = Thread { go.await(); guard.cancel { statuses += "stopped" } }
            starter.start(); stopper.start()
            go.countDown()
            starter.join(); stopper.join()
            // "running" may precede "stopped" but must never follow it.
            val s = statuses.toList()
            val stoppedAt = s.indexOf("stopped")
            assertTrue(s.toString(), s.indexOf("running") < stoppedAt || !s.contains("running"))
        }
    }
}

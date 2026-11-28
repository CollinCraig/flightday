package app.flightday

import java.util.concurrent.Executors

/** Serializes submission with shutdown; queued and late callbacks cannot outlive the bridge. */
internal class BridgeWorker {
    private val executor = Executors.newSingleThreadExecutor()
    @Volatile var closed = false
        private set
    @Synchronized fun execute(task: () -> Unit) {
        if (!closed) executor.execute { if (!closed) task() }
    }
    @Synchronized fun close() { closed = true; executor.shutdown() }
}

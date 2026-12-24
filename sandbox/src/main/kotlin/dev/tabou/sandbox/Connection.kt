package dev.tabou.sandbox

import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingQueue
import kotlin.concurrent.thread

/** What the environment is doing, shared by all connections. */
class Manager(val environment: Environment) {
    private val listeners = ConcurrentHashMap.newKeySet<(Status) -> Unit>()

    @Volatile
    private var busy: Status? = null

    @Volatile
    private var failure: String? = null

    class Status(val phase: String, val message: String = "", val progress: Double = -1.0, val size: Long = -1)

    fun listen(listener: (Status) -> Unit) = listeners.add(listener)
    fun unlisten(listener: (Status) -> Unit) = listeners.remove(listener)

    fun status(): Status = busy
        ?: if (environment.isReady) Status("ready")
        else failure?.let { Status("failed", it) } ?: Status("notInstalled")

    /** Reports the state at once and, when Ubuntu is there, its size a moment later. */
    fun refresh() {
        val now = status()
        tell(now)
        if (now.phase == "ready") {
            thread {
                val size = environment.sizeBytes()
                if (status().phase == "ready") tell(Status("ready", size = size))
            }
        }
    }

    fun install() = work("Preparing") {
        var last = 0L
        var step = ""
        environment.install { message, progress ->
            val now = System.nanoTime()
            if (message != step || now - last > 200_000_000) {
                last = now
                step = message
                busy = Status("installing", message, progress ?: -1.0).also(::tell)
            }
        }
    }

    fun remove() = work("Removing") { environment.remove() }

    private fun work(step: String, action: () -> Unit) {
        synchronized(this) {
            if (busy != null) return
            busy = Status("installing", step)
        }
        failure = null
        tell(status())
        thread {
            try {
                action()
            } catch (e: EnvironmentException) {
                failure = e.message
            } catch (e: Exception) {
                failure = "It failed: ${e.message ?: e.javaClass.simpleName}"
            }
            busy = null
            refresh()
        }
    }

    private fun tell(status: Status) = listeners.forEach { it(status) }
}

/**
 * One client. A frame is: length of the rest (4 bytes), type (1), process
 * number chosen by the client (4), data. Strings are UTF-8 with their length
 * in front. When the client goes away, everything it started is killed.
 */
class Connection(
    private val manager: Manager,
    input: InputStream,
    output: OutputStream,
) {
    private val input = DataInputStream(input.buffered())
    private val output = DataOutputStream(output.buffered())
    private val tasks = ConcurrentHashMap<Int, Task>()

    @Volatile
    private var closed = false

    /** Returns when the client is gone. */
    fun serve() {
        val listener: (Manager.Status) -> Unit = ::sendStatus
        manager.listen(listener)
        try {
            while (true) {
                val length = input.readInt()
                if (length < 5 || length > MAX_FRAME) throw IOException("bad frame")
                val type = input.readByte().toInt()
                val id = input.readInt()
                val data = ByteArray(length - 5).also(input::readFully)
                handle(type, id, data)
            }
        } catch (_: IOException) {
            // The usual end.
        } finally {
            closed = true
            manager.unlisten(listener)
            tasks.values.forEach(Task::kill)
            try {
                output.close()
            } catch (_: IOException) {
            }
        }
    }

    private fun handle(type: Int, id: Int, data: ByteArray) {
        when (type) {
            START -> start(id, DataInputStream(data.inputStream()))
            STDIN -> tasks[id]?.write(data)
            CLOSE_STDIN -> tasks[id]?.write(null)
            KILL -> tasks[id]?.kill()
            REFRESH -> manager.refresh()
            INSTALL -> manager.install()
            REMOVE -> {
                tasks.values.forEach(Task::kill)
                manager.remove()
            }
        }
    }

    private fun start(id: Int, data: DataInputStream) {
        val command = data.string()
        val cwd = data.string()
        val env = HashMap<String, String>()
        repeat(data.readInt()) { env[data.string()] = data.string() }
        if (manager.status().phase != "ready") {
            return send(FAILED, id, "The environment is not ready.".toByteArray())
        }
        val task = Task(id)
        tasks[id] = task
        try {
            task.start(command, cwd, env)
        } catch (e: IOException) {
            tasks -= id
            send(FAILED, id, "Could not run the command: ${e.message}".toByteArray())
        }
    }

    private fun DataInputStream.string() = String(ByteArray(readInt()).also(::readFully))

    private fun sendStatus(s: Manager.Status) {
        val bytes = ByteArrayOutputStream()
        DataOutputStream(bytes).apply {
            for (text in listOf(s.phase, s.message)) text.toByteArray().let { writeInt(it.size); write(it) }
            writeDouble(s.progress)
            writeLong(s.size)
        }
        send(STATUS, 0, bytes.toByteArray())
    }

    private fun send(type: Int, id: Int, data: ByteArray, length: Int = data.size) {
        if (closed) return
        try {
            synchronized(output) {
                output.writeInt(length + 5)
                output.writeByte(type)
                output.writeInt(id)
                output.write(data, 0, length)
                output.flush()
            }
        } catch (_: IOException) {
            // serve() sees the same and cleans up.
        }
    }

    private inner class Task(private val id: Int) {
        private lateinit var process: Process
        private val exit = File.createTempFile("exit", "", manager.environment.shared)
        private val stdin = LinkedBlockingQueue<ByteArray>()

        /** When output last came. */
        @Volatile
        private var lastRead = System.nanoTime()

        @Volatile
        private var ended = false

        /**
         * proot ends only when the last background program does. So the outer
         * shell writes down how the command ended, and that file is watched.
         */
        fun start(command: String, cwd: String, env: Map<String, String>) {
            process = manager.environment.start(
                listOf(
                    "-c",
                    "cd -- \"\$2\" || exit 1; bash -lc \"\$1\"; printf '%s\\n' \$? > \"\$3\"",
                    "tabou", command, cwd, "/dev/shm/${exit.name}",
                ),
                env,
            )
            thread { feed() }
            val readers = listOf(
                thread { drain(process.inputStream, STDOUT) },
                thread { drain(process.errorStream, STDERR) },
            )
            thread { watch(readers) }
        }

        fun write(data: ByteArray?) = stdin.put(data ?: END)

        /** SIGKILL to proot; the kernel then kills all it traces. */
        fun kill() {
            process.destroyForcibly()
        }

        private fun feed() {
            try {
                process.outputStream.use {
                    while (true) {
                        val data = stdin.take()
                        if (data === END) return
                        it.write(data)
                        it.flush()
                    }
                }
            } catch (_: IOException) {
                // The program does not read any more.
            }
        }

        private fun drain(stream: InputStream, type: Int) {
            val buffer = ByteArray(32 * 1024)
            try {
                while (true) {
                    val n = stream.read(buffer)
                    if (n < 0) return
                    lastRead = System.nanoTime()
                    // Later output of background programs is dropped, but must
                    // be read, or they would get stuck.
                    if (!ended) send(type, id, buffer, n)
                    lastRead = System.nanoTime()
                }
            } catch (_: IOException) {
            }
        }

        private fun watch(readers: List<Thread>) {
            val started = System.nanoTime()
            while (process.isAlive && !exit.readText().endsWith("\n")) {
                Thread.sleep(if (System.nanoTime() - started < 3_000_000_000) 20 else 100)
            }
            // The rest of the output is in the pipes by now.
            val end = System.nanoTime()
            while (readers.any { it.isAlive } && System.nanoTime() - maxOf(end, lastRead) < 60_000_000) Thread.sleep(10)
            ended = true
            val written = exit.readText()
            val code = if (written.endsWith("\n")) written.trim().toInt() else process.waitFor()
            exit.delete()
            send(EXIT, id, ByteBuffer.allocate(4).putInt(code).array())
            stdin.put(END)
            process.waitFor()
            tasks -= id
        }
    }

    private companion object {
        const val MAX_FRAME = 32 shl 20
        val END = ByteArray(0)

        const val START = 1
        const val STDIN = 2
        const val CLOSE_STDIN = 3
        const val KILL = 4
        const val REFRESH = 5
        const val INSTALL = 6
        const val REMOVE = 7

        const val STATUS = 10
        const val STDOUT = 11
        const val STDERR = 12
        const val EXIT = 13
        const val FAILED = 14
    }
}

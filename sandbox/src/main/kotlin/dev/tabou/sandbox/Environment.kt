package dev.tabou.sandbox

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.nio.file.FileVisitResult
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.SimpleFileVisitor
import java.nio.file.attribute.BasicFileAttributes
import java.security.MessageDigest
import java.util.zip.GZIPInputStream

/** A file the installation downloads. The hash decides, not the server. */
class Download(val url: String, val sha256: String, val size: Long)

/** What differs between processors. */
class Distribution(val ubuntu: Download, val node: Download) {
    companion object {
        private const val UBUNTU = "https://cdimage.ubuntu.com/ubuntu-base/releases/24.04.5/release/ubuntu-base-24.04.5-base"
        private const val NODE = "https://nodejs.org/dist/v26.15.1/node-v26.15.1-linux"
        val ARM64 = Distribution(
            Download("$UBUNTU-arm64.tar.gz", "a91d5a93010193712d346d761372b7c9db6dfcf093893161c64ca107f05914f2", 29_000_000),
            Download("$NODE-arm64.tar.gz", "445cbe20f8dd106dabd470c81bcb0f7758684dac81dc2b68dffcb8af6de927b5", 58_000_000),
        )
        val X64 = Distribution(
            Download("$UBUNTU-amd64.tar.gz", "e77b6f10c2590cef872b33ee9f635a0e3fd1f57fb074c0e52b5c7f56147a0c86", 30_000_000),
            Download("$NODE-x64.tar.gz", "1866b4e5a0116e006cdffd40c32980429760613406df18fa5e8900efd0a662cd", 59_000_000),
        )
    }
}

/** An error with a text for the user. */
class EnvironmentException(message: String) : IOException(message)

/**
 * Ubuntu in a directory, run by proot: programs see it as "/" and themselves
 * as root. Nothing here depends on Android, so it is tested on a computer.
 */
class Environment(
    base: File,
    cache: File,
    private val proot: File,
    private val loader: File,
    private val distribution: Distribution,
    /** DNS servers of the current network. */
    private val nameServers: () -> List<String>,
) {
    // Android gives /data/user/0/..., which an app sees as a link to /data/data.
    // proot resolves its root, so its own links must hold the resolved path too.
    private val base = base.canonicalFile
    private val cache = cache.canonicalFile
    private val root = File(this.base, "ubuntu")
    private val marker = File(this.base, "ready")
    private val temp = File(this.cache, "proot")

    /** Seen inside as /dev/shm. */
    val shared = File(this.cache, "shm")

    init {
        shared.mkdirs()
    }

    val isReady: Boolean get() = marker.exists()

    fun sizeBytes(): Long {
        var sum = 0L
        walk(root) { _, attributes -> sum += attributes.size() }
        return sum
    }

    fun remove() {
        marker.delete()
        if (root.exists()) {
            walk(root, { it.toFile().setWritable(true); it.toFile().setExecutable(true) }) { path, _ -> Files.delete(path) }
        }
    }

    /** [report] gets the step and, when known, how much of everything is done. */
    fun install(report: (String, Double?) -> Unit) {
        base.mkdirs()
        if (base.usableSpace < NEEDED_SPACE) {
            throw EnvironmentException("Not enough space: about 1.5 GB must be free.")
        }
        // What an interrupted installation left behind cannot be trusted.
        report("Preparing", 0.0)
        remove()
        val ubuntu = fetch(distribution.ubuntu) { report("Downloading Ubuntu", it * 0.15) }
        val node = fetch(distribution.node) { report("Downloading Node.js", 0.15 + it * 0.25) }

        report("Unpacking", 0.4)
        root.mkdirs()
        unpack(ubuntu, TarExtractor(root) { if (it == "dev" || it.startsWith("dev/")) null else it })
        report("Unpacking", 0.5)
        val local = File(root, "usr/local")
        unpack(node, TarExtractor(local) { name ->
            // Without the top directory and the documents in it.
            name.substringAfter('/', "").takeIf { '/' in it || it in setOf("bin", "lib", "include", "share") }
        })
        configure()

        report("Installing programs", 0.6)
        val log = ArrayDeque<String>()
        var lines = 0
        val code = run("apt-get update && apt-get install -y --no-install-recommends $PACKAGES") { line ->
            if (line.isNotBlank()) log += line
            if (log.size > 8) log.removeFirst()
            // apt prints about this many lines for the packages above.
            lines++
            report("Installing programs", 0.6 + 0.39 * minOf(1.0, lines / 420.0))
        }
        if (code != 0) {
            throw EnvironmentException("Could not install the programs (code $code).\n${log.joinToString("\n")}")
        }
        File(root, "var/cache/apt/archives").listFiles()?.forEach { if (it.name.endsWith(".deb")) it.delete() }
        ubuntu.delete()
        node.delete()
        marker.writeText("1")
    }

    private fun configure() {
        for (dir in listOf("dev", "proc", "sys", "tmp", ".l2s", "root")) File(root, dir).mkdirs()
        write("etc/hosts", "127.0.0.1 localhost\n::1 localhost\n127.0.0.1 tabou\n")
        write("etc/hostname", "tabou\n")
        // Without real root apt cannot switch to its own user.
        write("etc/apt/apt.conf.d/99tabou", "APT::Sandbox::User \"root\";\nDpkg::Use-Pty \"0\";\n")
        write("etc/profile.d/tabou.sh", ENVIRONMENT.entries.joinToString("") { "export ${it.key}='${it.value}'\n" })
        // Ubuntu refuses pip outside a venv; here there is nothing to protect.
        write("etc/pip.conf", "[global]\nbreak-system-packages = true\n")
        val fake = File(base, "proc").apply { mkdirs() }
        File(fake, "loadavg").writeText("0.12 0.07 0.02 2/165 765\n")
        File(fake, "uptime").writeText("5400.00 8600.00\n")
        File(fake, "version").writeText("Linux version 6.6.0 (tabou) #1 SMP PREEMPT\n")
        File(fake, "vmstat").writeText("nr_free_pages 146031\n")
        File(fake, "stat").writeText(
            "cpu  1050008 127632 898432 43828767 37203 63 99244 0 0 0\n" +
                "cpu0 1050008 127632 898432 43828767 37203 63 99244 0 0 0\n" +
                "intr 0\nctxt 140223188\nbtime 1700000000\nprocesses 1500\nprocs_running 2\nprocs_blocked 0\n",
        )
    }

    private fun write(path: String, text: String) {
        val file = File(root, path)
        file.parentFile!!.mkdirs()
        // It may be a link to somewhere else.
        Files.deleteIfExists(file.toPath())
        file.writeText(text)
    }

    /** Starts bash with [arguments]; its environment is only what is given here. */
    fun start(arguments: List<String>, env: Map<String, String> = emptyMap()): Process {
        temp.mkdirs()
        val servers = nameServers().ifEmpty { listOf("1.1.1.1", "9.9.9.9") }
        write("etc/resolv.conf", servers.take(3).joinToString("") { "nameserver $it\n" })
        val command = mutableListOf(
            proot.path, "-0", "--link2symlink", "--sysvipc", "-L", "-r", root.path,
            "-b", "/dev", "-b", "/proc", "-b", "/sys", "-b", "${shared.path}:/dev/shm", "-b", "/proc/self/fd:/dev/fd",
        )
        // Android hides these from apps, and many programs stop without them.
        for (name in listOf("loadavg", "uptime", "version", "vmstat", "stat")) {
            if (!File("/proc/$name").canRead()) command += listOf("-b", "${File(base, "proc/$name").path}:/proc/$name")
        }
        command += listOf("-w", "/root", "/bin/bash")
        command += arguments
        val builder = ProcessBuilder(command)
        builder.environment().apply {
            clear()
            putAll(ENVIRONMENT)
            putAll(env)
            put("PROOT_LOADER", loader.path)
            put("PROOT_TMP_DIR", temp.path)
            put("PROOT_L2S_DIR", File(root, ".l2s").path)
        }
        return builder.start()
    }

    private fun run(command: String, onLine: (String) -> Unit): Int {
        val process = start(listOf("-c", "exec 2>&1 </dev/null; $command"))
        process.outputStream.close()
        try {
            process.inputStream.bufferedReader().forEachLine(onLine)
            return process.waitFor()
        } finally {
            process.destroyForcibly()
        }
    }

    private fun fetch(download: Download, progress: (Double) -> Unit): File {
        cache.mkdirs()
        val file = File(cache, download.url.substringAfterLast('/'))
        if (file.exists() && hash(file.inputStream()) == download.sha256) return file
        val connection = URL(download.url).openConnection() as HttpURLConnection
        connection.connectTimeout = 30_000
        connection.readTimeout = 60_000
        try {
            if (connection.responseCode != 200) {
                throw EnvironmentException("The server answered with code ${connection.responseCode}: ${download.url}")
            }
            val total = connection.contentLengthLong.takeIf { it > 0 } ?: download.size
            var done = 0L
            val sum = connection.inputStream.use { input ->
                file.outputStream().use { output ->
                    hash(input) { buffer, n ->
                        output.write(buffer, 0, n)
                        done += n
                        progress(minOf(1.0, done.toDouble() / total))
                    }
                }
            }
            if (sum != download.sha256) {
                file.delete()
                throw EnvironmentException("The downloaded file did not pass the check: ${download.url}")
            }
            return file
        } finally {
            connection.disconnect()
        }
    }

    private fun hash(input: InputStream, onChunk: (ByteArray, Int) -> Unit = { _, _ -> }): String = input.use {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val n = it.read(buffer)
            if (n < 0) break
            digest.update(buffer, 0, n)
            onChunk(buffer, n)
        }
        digest.digest().joinToString("") { b -> "%02x".format(b) }
    }

    private fun unpack(archive: File, extractor: TarExtractor) =
        GZIPInputStream(archive.inputStream().buffered(1 shl 16), 1 shl 16).use(extractor::extract)

    private fun walk(dir: File, before: (Path) -> Unit = {}, visit: (Path, BasicFileAttributes) -> Unit) {
        if (!dir.exists()) return
        Files.walkFileTree(dir.toPath(), object : SimpleFileVisitor<Path>() {
            override fun preVisitDirectory(path: Path, attributes: BasicFileAttributes): FileVisitResult {
                before(path)
                return FileVisitResult.CONTINUE
            }

            override fun visitFile(path: Path, attributes: BasicFileAttributes): FileVisitResult {
                visit(path, attributes)
                return FileVisitResult.CONTINUE
            }

            // Files come and go while the environment is in use.
            override fun visitFileFailed(path: Path, e: IOException) = FileVisitResult.CONTINUE

            override fun postVisitDirectory(path: Path, e: IOException?): FileVisitResult {
                visit(path, Files.readAttributes(path, BasicFileAttributes::class.java))
                return FileVisitResult.CONTINUE
            }
        })
    }

    companion object {
        private const val NEEDED_SPACE = 1_500_000_000L
        private const val PACKAGES =
            "ca-certificates curl git libatomic1 procps python3 python3-pip python3-venv ripgrep unzip xz-utils"
        private val ENVIRONMENT = mapOf(
            "HOME" to "/root",
            "USER" to "root",
            "PATH" to "/root/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
            "TMPDIR" to "/tmp",
            "LANG" to "C.UTF-8",
            "TERM" to "dumb",
            "DEBIAN_FRONTEND" to "noninteractive",
            // io_uring goes past proot, straight to the phone's own files.
            "UV_USE_IO_URING" to "0",
        )
    }
}

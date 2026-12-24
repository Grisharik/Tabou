package dev.tabou.sandbox

import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.attribute.PosixFilePermission

/**
 * Unpacks a tar stream into [target] without root: owners are ignored, device
 * nodes are left out, hard links become copies because Android forbids them.
 */
class TarExtractor(private val target: File, private val rename: (String) -> String? = { it }) {
    private val root: Path = target.toPath()

    fun extract(source: InputStream) {
        val input = DataInputStream(source)
        val header = ByteArray(BLOCK)
        var longName: String? = null
        var longLink: String? = null
        while (true) {
            input.readFully(header)
            if (header.all { it == 0.toByte() }) return
            val size = number(header, 124, 12)
            val type = header[156].toInt().toChar()
            when (type) {
                'L' -> { longName = text(input, size); continue }
                'K' -> { longLink = text(input, size); continue }
                'x' -> {
                    val pax = pax(input, size)
                    pax["path"]?.let { longName = it }
                    pax["linkpath"]?.let { longLink = it }
                    continue
                }
                'g' -> { skip(input, size); continue }
            }
            val prefix = if (string(header, 257, 5) == "ustar") string(header, 345, 155) else ""
            val short = string(header, 0, 100)
            val name = longName ?: if (prefix.isEmpty()) short else "$prefix/$short"
            val link = longLink ?: string(header, 157, 100)
            longName = null
            longLink = null
            val mode = number(header, 100, 8).toInt()
            val renamed = rename(name.removePrefix("./").trimEnd('/'))
            if (renamed.isNullOrEmpty()) {
                skip(input, size)
                continue
            }
            val path = resolve(renamed)
            when (type) {
                '0', '\u0000' -> {
                    prepare(path)
                    Files.newOutputStream(path).use { copy(input, it, size) }
                    skip(input, padding(size), false)
                    permissions(path, mode)
                }
                '5' -> {
                    if (!Files.isDirectory(path)) {
                        prepare(path)
                        Files.createDirectory(path)
                    }
                    // Always keep it open for ourselves: there is no root to get past this.
                    permissions(path, mode or 0b111_000_000)
                }
                '2' -> {
                    prepare(path)
                    Files.createSymbolicLink(path, File(link).toPath())
                }
                '1' -> {
                    val original = rename(link.removePrefix("./"))
                        ?: throw IOException("link to a skipped file: $name")
                    prepare(path)
                    Files.copy(resolve(original), path, StandardCopyOption.COPY_ATTRIBUTES, LinkOption.NOFOLLOW_LINKS)
                }
                else -> skip(input, size)
            }
        }
    }

    private fun resolve(name: String): Path {
        val path = root.resolve(name).normalize()
        if (!path.startsWith(root) || path == root) throw IOException("bad name in archive: $name")
        return path
    }

    private fun prepare(path: Path) {
        Files.createDirectories(path.parent)
        Files.deleteIfExists(path)
    }

    private fun permissions(path: Path, mode: Int) {
        val set = HashSet<PosixFilePermission>()
        // The enum goes from OWNER_READ to OTHERS_EXECUTE, like the bits.
        PosixFilePermission.entries.forEachIndexed { i, p -> if (mode shr (8 - i) and 1 == 1) set += p }
        set += PosixFilePermission.OWNER_READ
        set += PosixFilePermission.OWNER_WRITE
        Files.setPosixFilePermissions(path, set)
    }

    private fun text(input: DataInputStream, size: Long): String = String(bytes(input, size)).trimEnd('\u0000')

    private fun pax(input: DataInputStream, size: Long): Map<String, String> {
        val data = bytes(input, size)
        val result = HashMap<String, String>()
        var at = 0
        while (at < data.size && data[at] != 0.toByte()) {
            var space = at
            while (data[space] != ' '.code.toByte()) space++
            val end = at + String(data, at, space - at).toInt()
            val (key, value) = String(data, space + 1, end - space - 2).split("=", limit = 2)
            result[key] = value
            at = end
        }
        return result
    }

    private fun bytes(input: DataInputStream, size: Long): ByteArray {
        if (size > 1 shl 20) throw IOException("oversized header")
        return ByteArray(size.toInt()).also {
            input.readFully(it)
            skip(input, padding(size), false)
        }
    }

    private fun copy(input: InputStream, output: OutputStream, size: Long) {
        val buffer = ByteArray(64 * 1024)
        var left = size
        while (left > 0) {
            val n = input.read(buffer, 0, minOf(left, buffer.size.toLong()).toInt())
            if (n < 0) throw IOException("archive is cut off")
            output.write(buffer, 0, n)
            left -= n
        }
    }

    private fun skip(input: InputStream, size: Long, padded: Boolean = true) {
        val buffer = ByteArray(BLOCK)
        var left = if (padded) size + padding(size) else size
        while (left > 0) {
            val n = input.read(buffer, 0, minOf(left, buffer.size.toLong()).toInt())
            if (n < 0) throw IOException("archive is cut off")
            left -= n
        }
    }

    private fun padding(size: Long): Long = (BLOCK - size % BLOCK) % BLOCK

    private fun string(b: ByteArray, at: Int, length: Int): String {
        var end = at
        while (end < at + length && b[end] != 0.toByte()) end++
        return String(b, at, end - at)
    }

    private fun number(b: ByteArray, at: Int, length: Int): Long {
        if (b[at].toInt() and 0x80 != 0) { // Base 256, for large files.
            var value = 0L
            for (i in at + 1 until at + length) value = value shl 8 or (b[i].toLong() and 0xff)
            return value
        }
        return string(b, at, length).trim().ifEmpty { "0" }.toLong(8)
    }

    private companion object {
        const val BLOCK = 512
    }
}

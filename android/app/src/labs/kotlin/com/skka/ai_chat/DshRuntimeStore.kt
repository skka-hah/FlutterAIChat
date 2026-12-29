package com.skka.ai_chat

import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.DigestInputStream
import java.security.MessageDigest
import java.util.zip.ZipInputStream

/** Installs immutable, checksum-addressed runtimes without removing older versions. */
internal class DshRuntimeStore(private val root: File) {
    /** Only the reviewed mobile preset may be started or selected for fallback. */
    fun isReviewed(runtime: File): Boolean = runCatching {
        val base = File(runtime, "node_modules/@deepseek-ai/dsh-web-app/presets")
        val presets = listOf("standard", "ptc", "minimal", "cordis")
        val matches = presets.all { name ->
            File(base, "$name.patch.yml").readText() == """- insert:
    - id: preset-$name
      name: '@deepseek-ai/dsh-agent-preset'
      config:
        id: $name
        order: 1
        plugins:
          - id: persona
            name: '@deepseek-ai/dsh-persona'
            config:
              prefix: You are a helpful assistant powered by the {{model}} model.
          - id: time-context
            name: '@deepseek-ai/dsh-time-context'
          - id: tool-ask-user
            name: '@deepseek-ai/dsh-tool-ask-user'
          - id: tool-todo
            name: '@deepseek-ai/dsh-tool-todo'
            config:
              allowParallelInProgress: false
"""
        }
        val patch = File(runtime, "node_modules/@deepseek-ai/dsh-base/cordis.patch.yml").readText()
        matches && patch.contains("- id: plugin-manager\n      name: '@deepseek-ai/dsh-plugin-manager'\n      disabled: true")
    }.getOrDefault(false)

    fun existing(expected: String): File? {
        require(expected.matches(Regex("[a-f0-9]{64}")))
        val installed = File(File(root, "runtime-versions"), expected)
        val marker = File(installed, "bundle.sha256")
        return installed.takeIf { marker.isFile && marker.readText() == expected }
    }

    fun install(expected: String, isCurrent: () -> Boolean = { true }, openArchive: () -> InputStream): File {
        require(expected.matches(Regex("[a-f0-9]{64}")))
        val versions = File(root, "runtime-versions")
        check(versions.isDirectory || versions.mkdirs())
        val installed = File(versions, expected)
        val marker = File(installed, "bundle.sha256")
        if (marker.isFile && marker.readText() == expected) return installed

        // An incomplete directory is never selected as a runnable version.
        check(!installed.exists())
        versions.listFiles()?.filter { it.name.startsWith("staging-") }?.forEach {
            check(it.deleteRecursively())
        }
        val staging = Files.createTempDirectory(versions.toPath(), "staging-").toFile()
        val digest = MessageDigest.getInstance("SHA-256")
        try {
            openArchive().use { source ->
                val checked = DigestInputStream(source.buffered(), digest)
                ZipInputStream(checked).use { zip ->
                    while (true) {
                        val entry = zip.nextEntry ?: break
                        check(isCurrent())
                        val file = File(staging, entry.name).canonicalFile
                        check(file.path.startsWith(staging.canonicalPath + File.separator))
                        if (entry.isDirectory) {
                            check(file.isDirectory || file.mkdirs())
                        } else {
                            val parent = requireNotNull(file.parentFile)
                            check(parent.isDirectory || parent.mkdirs())
                            check(file.createNewFile())
                            file.outputStream().buffered().use { zip.copyTo(it) }
                        }
                    }
                    // Include the central directory in the archive digest.
                    val tail = ByteArray(8192)
                    while (checked.read(tail) != -1) Unit
                }
            }
            check(digest.digest().joinToString("") { "%02x".format(it) } == expected)
            check(isCurrent())
            FileOutputStream(File(staging, "bundle.sha256")).use {
                it.write(expected.toByteArray(Charsets.US_ASCII))
                it.fd.sync()
            }
            Files.move(staging.toPath(), installed.toPath(), StandardCopyOption.ATOMIC_MOVE)
            return installed
        } finally {
            staging.deleteRecursively()
        }
    }
}

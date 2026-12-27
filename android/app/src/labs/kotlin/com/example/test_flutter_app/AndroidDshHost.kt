package com.example.ai_chat

import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.zip.ZipInputStream

/** Owns the Labs app's single loopback DSH process. */
internal object AndroidDshHost {
    private const val asset = "dsh-android.zip"
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var process: Process? = null
    private var connection: Map<String, String>? = null

    fun handle(context: Context, call: MethodCall, result: MethodChannel.Result) {
        if (call.method !in setOf("status", "start", "stop")) {
            result.notImplemented()
            return
        }
        val key = if (call.method == "start") call.argument<String>("apiKey") else null
        worker.execute {
            try {
                val value = when (call.method) {
                    "status" -> status(context)
                    "start" -> start(context, key)
                    else -> {
                        stop()
                        null
                    }
                }
                main.post { result.success(value) }
            } catch (error: Exception) {
                val code = (error as? HostFailure)?.message ?: "startup_failed"
                main.post { result.error(code, null, null) }
            }
        }
    }

    private fun executable(context: Context) =
        File(context.applicationInfo.nativeLibraryDir, "libdsh_node.so")

    // Probe only installed files. Full digest verification happens during extraction.
    private fun status(context: Context): String {
        if (Build.VERSION.SDK_INT < 30 || "arm64-v8a" !in Build.SUPPORTED_ABIS ||
            !android.os.Process.is64Bit()
        ) return "unsupported"
        val node = executable(context)
        val archive = runCatching { context.assets.open(asset).use { it.read() != -1 } }.getOrNull()
        val digest = runCatching {
            context.assets.open("dsh-android.sha256").bufferedReader().use { it.readText().trim() }
        }.getOrNull()
        if (!node.exists() && archive == null && digest == null) return "missing"
        if (!node.isFile || !node.canExecute() || archive != true ||
            digest?.matches(Regex("[a-f0-9]{64}")) != true
        ) return "invalid"
        return "ready"
    }

    private fun start(context: Context, key: String?): Map<String, String> {
        if (status(context) != "ready") throw HostFailure("runtime_unavailable")
        if (process?.isAlive == true && key.isNullOrBlank()) {
            connection?.let { return it }
        }
        stop()
        val root = File(context.noBackupFilesDir, "dsh").apply { mkdirs() }
        val payload = installPayload(context, root)
        val home = File(root, "home").apply { mkdirs() }
        val workspace = File(root, "workspace").apply { mkdirs() }
        val hostId = context.getSharedPreferences("dsh_host", Context.MODE_PRIVATE).let {
            it.getString("identity", null) ?: UUID.randomUUID().toString().also { id ->
                check(it.edit().putString("identity", id).commit())
            }
        }
        val builder = ProcessBuilder(
            executable(context).absolutePath, "--expose-internals", "--use-bundled-ca",
            File(payload, "node_modules/@deepseek-ai/dsh/lib/bin.js").absolutePath,
            "web", "--no-open", "--host", "127.0.0.1", "--port", "0"
        ).directory(workspace).redirectErrorStream(true)
        builder.environment().apply {
            put("HOME", home.absolutePath)
            put("DSH_HOME", home.absolutePath)
            put("TMPDIR", context.cacheDir.absolutePath)
            put("LD_LIBRARY_PATH", File(payload, "node-libraries").absolutePath)
            if (!key.isNullOrBlank()) put("DEEPSEEK_API_KEY", key)
        }
        val child = builder.start()
        process = child
        val ready = CompletableFuture<String>()
        Thread({
            try {
                child.inputStream.bufferedReader().useLines { lines ->
                    for (line in lines) {
                        if (line.startsWith("dsh web: http://127.0.0.1:")) {
                            val url = line.removePrefix("dsh web: ").trim()
                            val uri = Uri.parse(url)
                            if (uri.host == "127.0.0.1" && uri.port > 0 &&
                                !uri.getQueryParameter("token").isNullOrEmpty()) {
                                ready.complete(url)
                            }
                        }
                    }
                }
            } catch (_: IOException) {
                // Android can close the process pipe while its reader is blocked.
            } finally {
                ready.completeExceptionally(HostFailure("startup_failed"))
            }
        }, "DSH gateway output").apply { isDaemon = true }.start()
        try {
            return mapOf(
                "launchUrl" to ready.get(30, TimeUnit.SECONDS),
                "hostId" to hostId
            ).also { connection = it }
        } catch (error: Exception) {
            stop()
            throw HostFailure(if (error is java.util.concurrent.TimeoutException)
                "startup_timeout" else "startup_failed")
        }
    }

    private fun stop() {
        val child = process ?: return
        connection = null
        child.destroy()
        if (!child.waitFor(5, TimeUnit.SECONDS)) {
            child.destroyForcibly()
            if (!child.waitFor(5, TimeUnit.SECONDS)) throw HostFailure("stop_timeout")
        }
        process = null
    }

    private fun installPayload(context: Context, root: File): File {
        val expected = context.assets.open("dsh-android.sha256").bufferedReader().use {
            it.readText().trim()
        }
        check(expected.matches(Regex("[a-f0-9]{64}")))
        val installed = File(root, "runtime")
        if (File(installed, "bundle.sha256").let { it.isFile && it.readText() == expected }) {
            return installed
        }
        val staging = File(root, "runtime-staging")
        staging.deleteRecursively()
        check(staging.mkdirs())
        val digest = MessageDigest.getInstance("SHA-256")
        try {
            context.assets.open(asset).use { source ->
                val checked = java.security.DigestInputStream(source.buffered(), digest)
                ZipInputStream(checked).use { zip ->
                    while (true) {
                        val entry = zip.nextEntry ?: break
                        val file = File(staging, entry.name).canonicalFile
                        check(file.path.startsWith(staging.canonicalPath + File.separator))
                        if (entry.isDirectory) {
                            file.mkdirs()
                        } else {
                            file.parentFile?.mkdirs()
                            file.outputStream().buffered().use { zip.copyTo(it) }
                        }
                    }
                    // ZipInputStream stops after the local entries. Hash the central directory too.
                    val tail = ByteArray(8192)
                    while (checked.read(tail) != -1) Unit
                }
            }
            check(digest.digest().joinToString("") { "%02x".format(it) } == expected)
            File(staging, "bundle.sha256").writeText(expected)
            check(installed.deleteRecursively() && staging.renameTo(installed))
            return installed
        } finally {
            staging.deleteRecursively()
        }
    }

    private class HostFailure(code: String) : Exception(code)
}

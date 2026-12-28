package com.skka.ai_chat

import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.security.NetworkSecurityPolicy
import android.os.SystemClock
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import org.json.JSONObject

/** Owns the Labs app's single loopback DSH process. */
internal object AndroidDshHost {
    private const val asset = "dsh-android.zip"
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var process: Process? = null
    private var connection: Map<String, String>? = null
    private var exitListener: ((String) -> Unit)? = null
    private val generation = AtomicLong()
    @Volatile private var pendingReady: CompletableFuture<String>? = null
    private var pendingHome: Pair<DshHomeStore, DshHomeStore.Version>? = null
    private var nodeDigest: String? = null

    fun handle(context: Context, call: MethodCall, result: MethodChannel.Result,
               onExit: (String) -> Unit) {
        if (call.method !in setOf("status", "start", "stop", "confirmRuntime", "readCredential", "writeCredential")) {
            result.notImplemented()
            return
        }
        val key = if (call.method == "start") call.argument<String>("apiKey") else null
        val ticket = when (call.method) {
            "start", "stop" -> generation.incrementAndGet()
            else -> generation.get()
        }
        if (call.method == "stop") pendingReady?.completeExceptionally(HostFailure("start_cancelled"))
        worker.execute {
            try {
                val value = when (call.method) {
                    "status" -> status(context)
                    "start" -> start(context, key, ticket, onExit)
                    "confirmRuntime" -> {
                        if (connection?.get("runId") != call.arguments || generation.get() != ticket) {
                            throw HostFailure("stale_runtime")
                        }
                        pendingHome?.let { (store, version) -> store.commit(version) }
                        pendingHome = null
                        null
                    }
                    "readCredential" -> DshCredentialStore(context).read()
                    "writeCredential" -> {
                        DshCredentialStore(context).write(requireNotNull(call.arguments as? String))
                        null
                    }
                    else -> {
                        stop()
                        null
                    }
                }
                main.post { result.success(value) }
            } catch (error: Exception) {
                val code = (error as? HostFailure)?.message ?: if (call.method.endsWith("Credential")) {
                    "credential_failed"
                } else "startup_failed"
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

    private fun start(context: Context, key: String?, ticket: Long, onExit: (String) -> Unit): Map<String, String> {
        val startedAt = SystemClock.elapsedRealtime()
        fun checkCurrent() {
            if (generation.get() != ticket) throw HostFailure("start_cancelled")
        }
        checkCurrent()
        if (status(context) != "ready") throw HostFailure("runtime_unavailable")
        if (process?.isAlive == true && key.isNullOrBlank()) {
            connection?.let {
                exitListener = onExit
                return it
            }
        }
        stop()
        val root = File(context.noBackupFilesDir, "dsh").apply { mkdirs() }
        val runtimeStore = DshRuntimeStore(root)
        val homeStore = DshHomeStore(root)
        val current = homeStore.active()
        val node = nodeDigest ?: executable(context).inputStream().use { input ->
            val digest = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(65536)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
            }
            digest.digest().joinToString("") { "%02x".format(it) }.also { nodeDigest = it }
        }
        val expected = context.assets.open("dsh-android.sha256").bufferedReader().use {
            it.readText().trim()
        }
        try {
            val payload = runtimeStore.install(expected, { generation.get() == ticket }) {
                context.assets.open(asset)
            }
            if (!runtimeStore.isReviewed(payload)) throw HostFailure("runtime_policy_invalid")
            checkCurrent()
            val installedAt = SystemClock.elapsedRealtime()
            val candidate = try {
                homeStore.prepare(expected, node, current) { generation.get() == ticket }
            } catch (error: Exception) {
                checkCurrent()
                throw HostFailure("home_prepare_failed")
            }
            pendingHome = homeStore to candidate
            checkCurrent()
            return launch(context, root, payload, homeStore.home(candidate), key, ticket, onExit,
                startedAt, installedAt, false)
        } catch (error: Exception) {
            stop()
            checkCurrent()
            // A previous runtime may only run with its matching Node binary.
            // Its home was never modified by the unverified candidate.
            val previous = current?.takeIf { it.node == node && it.bundle != expected }
            val previousPayload = previous?.let { runtimeStore.existing(it.bundle) }
            if (previous != null && previousPayload != null && runtimeStore.isReviewed(previousPayload)) {
                pendingHome = homeStore to previous
                try {
                    val restored = launch(context, root, previousPayload, homeStore.home(previous), key, ticket,
                        onExit, startedAt, SystemClock.elapsedRealtime(), true)
                    val reason = (error as? HostFailure)?.message ?: "runtime_install_failed"
                    return (restored + ("fallbackReason" to reason)).also { connection = it }
                } catch (fallbackError: Exception) {
                    stop()
                    throw fallbackError
                }
            }
            throw (error as? HostFailure ?: HostFailure("runtime_install_failed"))
        }
    }

    private fun launch(context: Context, root: File, payload: File, home: File, key: String?,
                       ticket: Long, onExit: (String) -> Unit, startedAt: Long,
                       installedAt: Long, fallback: Boolean): Map<String, String> {
        fun checkCurrent() {
            if (generation.get() != ticket) throw HostFailure("start_cancelled")
        }
        checkCurrent()
        if (!DshHomeStore(root).isRestrictedProfile(home)) throw HostFailure("runtime_policy_invalid")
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
        val runId = UUID.randomUUID().toString()
        process = child
        exitListener = onExit
        val ready = CompletableFuture<String>()
        pendingReady = ready
        if (generation.get() != ticket) ready.completeExceptionally(HostFailure("start_cancelled"))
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
                worker.execute {
                    // Ignore exits from a stopped or superseded process.
                    if (process === child && connection != null) {
                        val listener = exitListener
                        runCatching { stop() }
                        if (listener != null) main.post { listener(runId) }
                    }
                }
            }
        }, "DSH gateway output").apply { isDaemon = true }.start()
        try {
            val launchUrl = ready.get(30, TimeUnit.SECONDS)
            checkCurrent()
            verifyDefaultPreset(launchUrl)
            checkCurrent()
            val readyAt = SystemClock.elapsedRealtime()
            return mapOf(
                "launchUrl" to launchUrl,
                "hostId" to hostId,
                "runId" to runId,
                "installMs" to (installedAt - startedAt).toString(),
                "gatewayMs" to (readyAt - installedAt).toString(),
                "fallback" to fallback.toString()
            ).also { connection = it }
        } catch (error: Exception) {
            stop()
            checkCurrent()
            if (error is HostFailure) throw error
            throw HostFailure(if (error is java.util.concurrent.TimeoutException)
                "startup_timeout" else "startup_failed")
        } finally {
            pendingReady = null
        }
    }

    // A responding gateway can still have an unusable agent preset. Read the
    // roster before publishing the candidate or allowing a session to use it.
    private fun verifyDefaultPreset(launchUrl: String) {
        if (!NetworkSecurityPolicy.getInstance().isCleartextTrafficPermitted("127.0.0.1")) {
            throw HostFailure("preset_cleartext_blocked")
        }
        val launch = Uri.parse(launchUrl)
        val token = launch.getQueryParameter("token") ?: throw HostFailure("preset_invalid")
        val origin = "http://127.0.0.1:${launch.port}"
        val connectUrl = launch.buildUpon().path("/connect").clearQuery()
            .appendQueryParameter("token", token).appendQueryParameter("interactions", "answer")
            .build().toString()
        fun open(url: String) = (URL(url).openConnection() as HttpURLConnection).apply {
            instanceFollowRedirects = false
            connectTimeout = 15000
            readTimeout = 15000
        }
        try {
            val connect = open(connectUrl)
            val cookie = try {
                if (connect.responseCode !in setOf(302, 303)) throw HostFailure("preset_connect_failed")
                connect.getHeaderField("Set-Cookie")?.substringBefore(';')
                    ?: throw HostFailure("preset_connect_failed")
            } finally {
                connect.disconnect()
            }
            val request = open("$origin/api/agentPresets/list").apply {
                requestMethod = "POST"
                doOutput = true
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("Origin", origin)
                setRequestProperty("Cookie", cookie)
            }
            try {
                val rpcId = UUID.randomUUID().toString()
                val body = JSONObject().put("type", "client-request").put("rpcId", rpcId)
                    .put("method", "agentPresets/list")
                    .put("payload", JSONObject().put("args", JSONObject()))
                request.outputStream.use { it.write(body.toString().toByteArray()) }
                if (request.responseCode != 200) throw HostFailure("preset_rpc_failed")
                val response = request.inputStream.bufferedReader().use { JSONObject(it.readText()) }
                if (response.optString("rpcId") != rpcId) throw HostFailure("preset_invalid")
                val result = response.getJSONObject("result")
                if (!result.optBoolean("ok")) throw HostFailure("preset_invalid")
                val presets = result.getJSONObject("value").getJSONArray("presets")
                val valid = (0 until presets.length()).any { index ->
                    val preset = presets.getJSONObject(index)
                    preset.optBoolean("isDefault") &&
                        preset.optString("id") in setOf("standard", "ptc", "minimal", "cordis") &&
                        !preset.has("broken")
                }
                if (!valid) throw HostFailure("preset_invalid")
            } finally {
                request.disconnect()
            }
        } catch (error: HostFailure) {
            throw error
        } catch (_: Exception) {
            throw HostFailure("preset_transport_failed")
        }
    }

    private fun stop() {
        val child = process
        if (child != null) {
            connection = null
            exitListener = null
            child.destroy()
            if (!child.waitFor(5, TimeUnit.SECONDS)) {
                child.destroyForcibly()
                if (!child.waitFor(5, TimeUnit.SECONDS)) throw HostFailure("stop_timeout")
            }
            process = null
        }
        pendingHome?.let { (store, version) -> store.discard(version, store.active()) }
        pendingHome = null
    }

    private class HostFailure(code: String) : Exception(code)
}

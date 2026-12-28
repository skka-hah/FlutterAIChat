package com.skka.ai_chat

import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.Path
import java.nio.file.SimpleFileVisitor
import java.nio.file.FileVisitResult
import java.nio.file.StandardCopyOption
import java.nio.file.attribute.BasicFileAttributes
import java.util.UUID

/** Keeps the last verified runtime and its data intact while a new one starts. */
internal class DshHomeStore(private val root: File) {
    data class Version(val bundle: String, val node: String, val homeId: String)

    private val homes = File(root, "homes")
    private val state = File(root, "active-runtime")
    private val hash = Regex("[a-f0-9]{64}")
    private val id = Regex("[a-f0-9-]{36}")

    fun active(): Version? {
        if (!state.exists()) return null
        val parts = state.readLines()
        check(parts.size == 3 && hash.matches(parts[0]) && hash.matches(parts[1]) && id.matches(parts[2]))
        return Version(parts[0], parts[1], parts[2]).also { check(home(it).isDirectory) }
    }

    fun home(version: Version) = File(homes, version.homeId)

    /** User profile patches can override the reviewed bundled tool catalog. */
    fun isRestrictedProfile(home: File): Boolean = runCatching {
        val profile = File(home, "profiles/web")
        check(!Files.isSymbolicLink(home.toPath()) &&
            !Files.isSymbolicLink(File(home, "profiles").toPath()) &&
            !Files.isSymbolicLink(profile.toPath()))
        listOf("cordis.yml", "cordis.patch.yml").all { name ->
            val file = File(profile, name)
            !Files.isSymbolicLink(file.toPath()) && (!file.exists() ||
                file.readLines().map { it.substringBefore('#').trim() }
                    .filter { it.isNotEmpty() }.joinToString("\n") == "[]")
        }
    }.getOrDefault(false)

    fun prepare(bundle: String, node: String, current: Version?, isCurrent: () -> Boolean = { true }): Version {
        require(hash.matches(bundle) && hash.matches(node))
        if (current?.bundle == bundle && current.node == node) return current
        check(homes.isDirectory || homes.mkdirs())
        val next = Version(bundle, node, UUID.randomUUID().toString())
        val target = home(next)
        check(target.mkdir())
        val source = current?.let(::home) ?: File(root, "home")
        try {
            if (source.exists()) {
                val sourcePath = source.toPath()
                Files.walkFileTree(sourcePath, object : SimpleFileVisitor<Path>() {
                    override fun preVisitDirectory(dir: Path, attrs: BasicFileAttributes): FileVisitResult {
                        check(isCurrent())
                        check(!Files.isSymbolicLink(dir))
                        Files.createDirectories(target.toPath().resolve(sourcePath.relativize(dir)))
                        return FileVisitResult.CONTINUE
                    }

                    override fun visitFile(file: Path, attrs: BasicFileAttributes): FileVisitResult {
                        check(isCurrent())
                        check(attrs.isRegularFile && !Files.isSymbolicLink(file))
                        Files.copy(file, target.toPath().resolve(sourcePath.relativize(file)),
                            StandardCopyOption.COPY_ATTRIBUTES, LinkOption.NOFOLLOW_LINKS)
                        return FileVisitResult.CONTINUE
                    }
                })
            }
            check(isCurrent())
            return next
        } catch (error: Exception) {
            target.deleteRecursively()
            throw error
        }
    }

    fun commit(version: Version) {
        require(hash.matches(version.bundle) && hash.matches(version.node) && id.matches(version.homeId))
        check(home(version).isDirectory)
        val staged = File(root, "active-runtime-staging")
        FileOutputStream(staged).use {
            it.write("${version.bundle}\n${version.node}\n${version.homeId}\n".toByteArray())
            it.fd.sync()
        }
        Files.move(staged.toPath(), state.toPath(), StandardCopyOption.ATOMIC_MOVE,
            StandardCopyOption.REPLACE_EXISTING)
    }

    fun discard(version: Version, active: Version?) {
        if (version != active) home(version).deleteRecursively()
    }
}

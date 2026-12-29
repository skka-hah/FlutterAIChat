package com.skka.ai_chat

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class DshRuntimeStoreTest {
    private fun archive(name: String, contents: String): ByteArray {
        val bytes = ByteArrayOutputStream()
        ZipOutputStream(bytes).use {
            it.putNextEntry(ZipEntry(name))
            it.write(contents.toByteArray())
            it.closeEntry()
        }
        return bytes.toByteArray()
    }

    private fun digest(bytes: ByteArray) = MessageDigest.getInstance("SHA-256")
        .digest(bytes).joinToString("") { "%02x".format(it) }

    @Test fun failedUpgradePreservesPreviousRuntimeAndWorkspace() {
        val root = Files.createTempDirectory("dsh-store-test").toFile()
        try {
            val store = DshRuntimeStore(root)
            val first = archive("bin.js", "first")
            val old = store.install(digest(first)) { ByteArrayInputStream(first) }
            val workspace = File(root, "workspace/data").apply {
                parentFile!!.mkdirs()
                writeText("user data")
            }
            val second = archive("bin.js", "second")
            try {
                store.install("0".repeat(64)) { ByteArrayInputStream(second) }
                fail("Invalid digest must fail")
            } catch (_: IllegalStateException) { }
            assertEquals("first", File(old, "bin.js").readText())
            assertEquals("user data", workspace.readText())
            assertEquals(listOf(old.name), File(root, "runtime-versions").list()!!.toList())
            val next = store.install(digest(second)) { ByteArrayInputStream(second) }
            assertEquals("second", File(next, "bin.js").readText())
            assertTrue(old.isDirectory)
            assertEquals(old, store.install(digest(first)) { error("Unexpected extraction") })
        } finally {
            root.deleteRecursively()
        }
    }

    @Test fun rejectsTraversalAndDoesNotPublishPartialRuntime() {
        val root = Files.createTempDirectory("dsh-store-test").toFile()
        try {
            val bytes = archive("../outside", "bad")
            try {
                DshRuntimeStore(root).install(digest(bytes)) { ByteArrayInputStream(bytes) }
                fail("Traversal must fail")
            } catch (_: IllegalStateException) { }
            assertFalse(File(root, "runtime-versions/outside").exists())
            assertTrue(File(root, "runtime-versions").list()!!.isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }
}

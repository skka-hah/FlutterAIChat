package com.skka.ai_chat

import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class DshHomeStoreTest {
    @Test fun rejectsProfileOverrides() {
        val root = Files.createTempDirectory("dsh-profile-test").toFile()
        try {
            val store = DshHomeStore(root)
            val profile = File(root, "profiles/web").apply { mkdirs() }
            File(profile, "cordis.yml").writeText("# default\n[]\n")
            assertTrue(store.isRestrictedProfile(root))
            File(profile, "cordis.patch.yml").writeText("- insert: []\n")
            assertFalse(store.isRestrictedProfile(root))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test fun failedUpgradeDoesNotChangeVerifiedData() {
        val root = Files.createTempDirectory("dsh-home-test").toFile()
        try {
            val legacy = File(root, "home").apply { mkdir() }
            File(legacy, "session").writeText("legacy")
            val store = DshHomeStore(root)
            val first = store.prepare("a".repeat(64), "1".repeat(64), null)
            assertNull(store.active())
            assertEquals("legacy", File(store.home(first), "session").readText())
            store.commit(first)
            File(store.home(first), "session").writeText("verified")
            val candidate = store.prepare("b".repeat(64), "1".repeat(64), store.active())
            assertNotEquals(first.homeId, candidate.homeId)
            File(store.home(candidate), "session").writeText("migrated")
            store.discard(candidate, store.active())
            assertEquals(first, store.active())
            assertEquals("verified", File(store.home(first), "session").readText())
            assertFalse(store.home(candidate).exists())
            val next = store.prepare("b".repeat(64), "2".repeat(64), store.active())
            store.commit(next)
            assertEquals(next, store.active())
            assertTrue(store.home(first).isDirectory)
            assertEquals("legacy", File(legacy, "session").readText())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test fun refusesSymlinkedDataDuringUpgrade() {
        val root = Files.createTempDirectory("dsh-home-test").toFile()
        try {
            val legacy = File(root, "home").apply { mkdir() }
            val outside = File(root, "outside").apply { writeText("private") }
            Files.createSymbolicLink(File(legacy, "link").toPath(), outside.toPath())
            val store = DshHomeStore(root)
            try {
                store.prepare("a".repeat(64), "1".repeat(64), null)
                fail("Symlink must be rejected")
            } catch (_: IllegalStateException) { }
            assertNull(store.active())
            assertEquals("private", outside.readText())
            assertTrue(File(root, "homes").list()!!.isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }
}

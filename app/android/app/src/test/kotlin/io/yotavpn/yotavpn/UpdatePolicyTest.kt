package io.yotavpn.yotavpn

import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.File
import java.nio.file.Files

class UpdatePolicyTest {
    private val official = listOf(UpdatePolicy.signer)
    private fun validate(
        name: String = "io.yotavpn.yotavpn", version: String = "1.2.3",
        code: Long = 43, signers: List<String> = official, installed: List<String> = official,
    ) = UpdatePolicy.validate(name, version, code, signers, 42, installed, "1.2.3")

    @Test fun requiresANewerBuildOfTheSameApp() {
        validate()
        assertThrows(IllegalArgumentException::class.java) { validate(name = "other.app") }
        assertThrows(IllegalArgumentException::class.java) { validate(version = "1.2.4") }
        assertThrows(IllegalArgumentException::class.java) { validate(code = 41) }
        assertThrows(IllegalArgumentException::class.java) { validate(code = 42) }
    }

    @Test fun requiresExactlyOnePinnedSignerOnBothPackages() {
        assertThrows(IllegalArgumentException::class.java) { validate(signers = emptyList()) }
        assertThrows(IllegalArgumentException::class.java) { validate(signers = official + "other") }
        assertThrows(IllegalArgumentException::class.java) { validate(installed = listOf("debug")) }
        assertThrows(IllegalArgumentException::class.java) {
            validate(signers = listOf("debug"), installed = listOf("debug"))
        }
    }

    @Test fun verifiesBytesAndConfinesDownloadsToPrivateCache() {
        val root = Files.createTempDirectory("update").toFile()
        try {
            val dir = File(root, "YotaVPN-update-test").apply { mkdir() }
            val file = File(dir, "yotavpn-1.2.3-arm64-v8a.apk").apply { writeText("abc") }
            val hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
            fun check(f: File) = UpdatePolicy.checkedFile(root, f.path, "1.2.3", hash)
            assertEquals(file.canonicalFile, check(file))
            val outside = file.copyTo(File(root, file.name))
            assertThrows(IllegalArgumentException::class.java) { check(outside) }
            val renamed = file.copyTo(File(dir, "different.apk"))
            assertThrows(IllegalArgumentException::class.java) { check(renamed) }
            file.writeText("abd")
            assertThrows(IllegalArgumentException::class.java) { check(file) }
        } finally {
            root.deleteRecursively()
        }
    }
}

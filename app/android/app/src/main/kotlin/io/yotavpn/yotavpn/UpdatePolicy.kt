package io.yotavpn.yotavpn

import java.io.File
import java.security.MessageDigest

internal object UpdatePolicy {
    // The certificate pinned by the release workflow, never supplied by a feed.
    const val signer = "69cd2ac4a7f47b6db188c0b2190f088fb990d2a2d7eb86253faa898546d95dee"

    fun validate(
        packageName: String?,
        version: String?,
        code: Long,
        certificates: List<String>,
        installedCode: Long,
        installedCertificates: List<String>,
        expectedVersion: String,
    ) {
        require(packageName == "io.yotavpn.yotavpn" && version == expectedVersion)
        require(code > installedCode)
        require(certificates == listOf(signer) && installedCertificates == certificates)
    }

    fun checkedFile(root: File, path: String, version: String, expectedHash: String): File {
        require(Regex("""\d{1,6}\.\d{1,6}\.\d{1,6}""").matches(version))
        val file = File(path).canonicalFile
        val directory = requireNotNull(file.parentFile)
        require(directory.parentFile == root.canonicalFile && directory.name.startsWith("YotaVPN-update-"))
        require(file.name == "yotavpn-$version-arm64-v8a.apk" && file.isFile)
        require(file.length() in 1L..160L * 1024 * 1024)
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(65536)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                digest.update(buffer, 0, n)
            }
        }
        require(hex(digest.digest()) == expectedHash)
        return file
    }

    fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }
}

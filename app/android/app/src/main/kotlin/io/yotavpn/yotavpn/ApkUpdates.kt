package io.yotavpn.yotavpn

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors

internal object ApkUpdates {
    private val worker = Executors.newSingleThreadExecutor()

    fun handle(activity: Activity, call: MethodCall, result: MethodChannel.Result) {
        worker.execute {
            val root = File(activity.cacheDir, "updates")
            val checked = runCatching {
                if (call.method == "updateCache") {
                    check(root.isDirectory || root.mkdirs())
                    // Only remove stale private downloads, never a package currently handed to Android.
                    val cutoff = System.currentTimeMillis() - 86400000L
                    root.listFiles()?.filter {
                        it.name.startsWith("YotaVPN-update-") && it.lastModified() < cutoff &&
                            it.canonicalFile.parentFile == root.canonicalFile
                    }?.forEach { it.deleteRecursively() }
                    root
                } else {
                    val version = requireNotNull(call.argument<String>("version"))
                    val file = UpdatePolicy.checkedFile(
                        root, requireNotNull(call.argument<String>("path")), version,
                        requireNotNull(call.argument<String>("hash")),
                    )
                    verify(activity, file, version)
                    file
                }
            }
            activity.runOnUiThread {
                val file = checked.getOrNull()
                if (file == null || activity.isFinishing || activity.isDestroyed) {
                    result.error("INVALID_APK", "Update verification failed", null)
                } else if (call.method == "updateCache") {
                    result.success(file.absolutePath)
                } else if (call.method == "verifyUpdate") {
                    result.success("verified")
                } else {
                    runCatching { launch(activity, file) }.fold(
                        { result.success(it) },
                        { result.error("INSTALL", "Installer unavailable", null) },
                    )
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun verify(activity: Activity, file: File, version: String) {
        val pm = activity.packageManager
        val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES
            else PackageManager.GET_SIGNATURES
        val archive = requireNotNull(pm.getPackageArchiveInfo(file.absolutePath, flags))
        val installed = pm.getPackageInfo(activity.packageName, flags)
        fun code(info: PackageInfo) =
            if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
        fun signers(info: PackageInfo): List<String> {
            val signatures = if (Build.VERSION.SDK_INT >= 28) info.signingInfo?.apkContentsSigners else info.signatures
            return requireNotNull(signatures).map {
                UpdatePolicy.hex(MessageDigest.getInstance("SHA-256").digest(it.toByteArray()))
            }
        }
        UpdatePolicy.validate(
            archive.packageName, archive.versionName, code(archive), signers(archive),
            code(installed), signers(installed), version,
        )
    }

    private fun launch(activity: Activity, file: File): String {
        if (Build.VERSION.SDK_INT >= 26 && !activity.packageManager.canRequestPackageInstalls()) {
            activity.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${activity.packageName}")))
            return "permission"
        }
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", file)
        activity.startActivity(Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        })
        return "opened"
    }
}

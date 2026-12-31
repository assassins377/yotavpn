package io.yotavpn.yotavpn

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val vpnRequestCode = 0x59

    companion object {
        // The consent dialog can recreate this activity. The result has to
        // outlive that instance or Dart's prepare() never completes.
        private var pendingPrepare: MethodChannel.Result? = null
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        EventChannel(messenger, "io.yotavpn/core/events").setStreamHandler(CoreEvents)
        MethodChannel(messenger, "io.yotavpn/android").setMethodCallHandler { call, result ->
            when (call.method) {
                "listLaunchableApps" -> result.success(launchableApps())
                "updateCache", "verifyUpdate", "installUpdate" -> ApkUpdates.handle(this, call, result)
                "openReleases" -> {
                    val uri = android.net.Uri.parse("https://github.com/assassins377/yotavpn/releases")
                    result.success(runCatching { startActivity(Intent(Intent.ACTION_VIEW, uri)) }.isSuccess)
                }
                "vpnSettings" -> {
                    try {
                        startActivity(Intent(android.provider.Settings.ACTION_VPN_SETTINGS))
                        result.success(true)
                    } catch (_: android.content.ActivityNotFoundException) {
                        result.success(false)
                    } catch (_: SecurityException) {
                        result.success(false)
                    }
                }
                "filesDir" -> result.success(filesDir.absolutePath)
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "io.yotavpn/core").setMethodCallHandler { call, result ->
            when (call.method) {
                "startProbe" -> {
                    val config = call.argument<String>("config")
                    val id = call.argument<String>("id")
                    if (config == null || id.isNullOrBlank()) {
                        result.error("ARG", "Missing probe parameters", null)
                    } else {
                        YotaVpnService.startProbe(applicationContext, id, config) { port ->
                            if (port == null) result.error("PROBE", "Profile check unavailable", null)
                            else result.success(port)
                        }
                    }
                }
                "stopProbe" -> {
                    val id = call.argument<String>("id")
                    if (id.isNullOrBlank()) {
                        result.error("ARG", "Missing probe id", null)
                    } else {
                        YotaVpnService.stopProbe(id) { stopped ->
                            if (stopped) result.success(null)
                            else result.error("PROBE", "Cannot stop profile check", null)
                        }
                    }
                }
                "prepare" -> prepare(result)
                "start" -> {
                    val config = call.argument<String>("config")
                    if (config == null) {
                        result.error("ARG", "config is required", null)
                    } else if (call.argument<Boolean>("automatic") == true && VpnService.prepare(this) != null) {
                        result.error("VPN_PERMISSION_REQUIRED", "VPN permission is required", null)
                    } else {
                        YotaVpnService.start(this, config)
                        result.success(null)
                    }
                }
                "stop" -> {
                    YotaVpnService.stop(this)
                    result.success(null)
                }
                "version" -> result.success(GoCoreBridge.version())
                else -> result.notImplemented()
            }
        }
    }

    private fun launchableApps(): List<Map<String, String>> {
        val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val activities = if (Build.VERSION.SDK_INT >= 33) {
            packageManager.queryIntentActivities(
                intent,
                PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_ALL.toLong()),
            )
        } else {
            @Suppress("DEPRECATION")
            packageManager.queryIntentActivities(intent, 0)
        }
        val seen = linkedMapOf<String, String>()
        for (info in activities) {
            val pkg = info.activityInfo?.packageName ?: continue
            if (pkg == packageName) continue
            seen.putIfAbsent(pkg, info.loadLabel(packageManager).toString())
        }
        return seen.entries
            .sortedBy { it.value.lowercase() }
            .map { mapOf("packageName" to it.key, "label" to it.value) }
    }

    private fun prepare(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 0x5A)
        }
        val intent = VpnService.prepare(this)
        if (intent == null) {
            result.success(true)
            return
        }
        pendingPrepare = result
        @Suppress("DEPRECATION")
        startActivityForResult(intent, vpnRequestCode)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == vpnRequestCode) {
            pendingPrepare?.success(resultCode == RESULT_OK)
            pendingPrepare = null
        }
    }

    override fun onDestroy() {
        if (isFinishing) {
            pendingPrepare?.success(false)
            pendingPrepare = null
        }
        super.onDestroy()
    }
}

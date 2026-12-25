package city.the9.xilian_app_client

import android.app.Activity
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * 犀联出海 · 安卓主 Activity。
 *
 * MethodChannel "city.the9.xilian/kernel"：
 *  - startTun   → 确保 VpnService 授权（首次弹系统同意框）→ 启动隧道服务；
 *                 result 在 fd 就绪后以 fd(int) 返回，失败/取消以 error 返回；
 *  - stopTun    → 停止隧道服务；
 *  - isVpnRunning → 隧道是否运行中。
 *
 * MethodChannel "city.the9.xilian/kernel/fd"（Kotlin → Dart 推送）：
 *  - tunStopped：隧道被系统/用户外部终止，Dart 同步 UI 状态。
 */
class MainActivity : FlutterActivity() {

    companion object {
        private const val TAG = "XilianMainActivity"
        private const val CHANNEL_KERNEL = "city.the9.xilian/kernel"
        private const val CHANNEL_PUSH = "city.the9.xilian/kernel/fd"
        private const val REQ_VPN_CONSENT = 0x7E10
        private const val REQ_NOTIF_PERM = 0x7E12
    }

    /** 挂起的 startTun 请求（fd 就绪或失败时 resolve；跨 onActivityResult 持有） */
    private var pendingStartResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // Dart → Kotlin 控制通道
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_KERNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startTun" -> handleStartTun(result)
                    "stopTun" -> {
                        XilianVpnService.stop(this)
                        result.success(true)
                    }
                    "isVpnRunning" -> result.success(XilianVpnService.isRunning)
                    else -> result.notImplemented()
                }
            }

        // 隧道服务回调：fd 就绪 / 建立失败 → resolve 挂起的 startTun
        XilianVpnService.onTunEstablished = { fd ->
            runOnUiThread {
                pendingStartResult?.success(fd)
                pendingStartResult = null
            }
        }
        XilianVpnService.onTunFailed = { msg ->
            runOnUiThread {
                pendingStartResult?.error("vpn_failed", msg, null)
                pendingStartResult = null
            }
        }
        // 隧道被外部终止（系统回收等）→ 推送 Dart
        XilianVpnService.onTunStopped = {
            runOnUiThread {
                MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_PUSH)
                    .invokeMethod("tunStopped", null)
            }
        }
    }

    private fun handleStartTun(result: MethodChannel.Result) {
        if (pendingStartResult != null) {
            result.error("busy", "已有连接请求进行中", null)
            return
        }
        pendingStartResult = result

        // ★ Android 13+：通知权限（仅影响前台服务通知的显示，不影响隧道本身；
        //   拒绝后隧道照常运行，只是状态栏无通知）
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = checkSelfPermission(
                android.Manifest.permission.POST_NOTIFICATIONS
            ) == android.content.pm.PackageManager.PERMISSION_GRANTED
            if (!granted) {
                requestPermissions(
                    arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
                    REQ_NOTIF_PERM
                )
            }
        }

        val prepareIntent = VpnService.prepare(this)
        if (prepareIntent == null) {
            // 已授权：直接启动隧道服务
            XilianVpnService.start(this)
        } else {
            // 首次：弹系统 VPN 同意框
            try {
                startActivityForResult(prepareIntent, REQ_VPN_CONSENT)
            } catch (e: Exception) {
                Log.e(TAG, "prepare failed", e)
                pendingStartResult?.error("vpn_prepare_failed", e.message ?: "无法发起 VPN 授权", null)
                pendingStartResult = null
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_VPN_CONSENT) return

        if (resultCode == Activity.RESULT_OK) {
            // 用户已同意：启动隧道服务
            XilianVpnService.start(this)
        } else {
            // 用户拒绝/取消
            pendingStartResult?.error("vpn_denied", "用户取消了 VPN 授权", null)
            pendingStartResult = null
        }
    }
}
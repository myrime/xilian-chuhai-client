package city.the9.xilian_app_client

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.util.Log
import androidx.core.app.NotificationCompat

/**
 * 犀联出海 VPN 隧道服务（参数镜像 Clash for Android 的 TunService）：
 *
 *  - Builder：地址 172.19.0.1/30、路由 0.0.0.0/0、DNS 172.19.0.2、MTU 9000、
 *    setBlocking(false)、API 29+ setMetered(false)；
 *  - establish() 后 detachFd()，fd 经 MethodChannel 传给主进程内的 Go 内核
 *    （YAML tun.file-descriptor），内核只读写 fd，不做 netlink/路由操作（无 root 可工作）；
 *  - 环回：establish 前捕获底层网络并 bindProcessToNetwork，App 自身流量
 *    （含 127.0.0.1:9090 REST）不走隧道；NetworkCallback 监听底层网络变化重绑。
 *
 * ★ 断开顺序（Dart 侧保证）：先 XilianStop()（内核关 fd，隧道消亡）→ 再 stopTun。
 */
class XilianVpnService : VpnService() {

    companion object {
        private const val TAG = "XilianVpnService"
        private const val CHANNEL_ID = "xilian-vpn"
        private const val NOTIF_ID = 0x7E11

        @Volatile
        private var current: XilianVpnService? = null

        /** 隧道是否已建立（fd 已交给内核或正在移交） */
        val isRunning: Boolean
            get() = current?.tunInterface != null

        /** Dart 侧注册的 fd 送达回调（主线程） */
        var onTunEstablished: ((Int) -> Unit)? = null

        /** Dart 侧注册的隧道建立失败回调（主线程） */
        var onTunFailed: ((String) -> Unit)? = null

        /** Dart 侧注册的隧道终止回调（系统/用户断开时） */
        var onTunStopped: (() -> Unit)? = null

        fun start(context: Context) {
            val intent = Intent(context, XilianVpnService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, XilianVpnService::class.java))
        }
    }

    private var tunnel: ParcelFileDescriptor? = null
    private var tunInterface: String? = null
    private var connectivityManager: ConnectivityManager? = null
    private var boundNetwork: Network? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    override fun onCreate() {
        super.onCreate()
        current = this
        startInForeground()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // ★ 每次 startTun 都建立全新隧道（幂等：旧隧道包装器先关闭；
        //   旧 fd 已由 Dart 的 XilianStop 关闭）。START_NOT_STICKY：
        //   生命周期完全由 Dart 驱动，系统不自动重启。
        establishTunnel()
        return START_NOT_STICKY
    }

    private fun startInForeground() {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "犀联出海加速",
                NotificationManager.IMPORTANCE_LOW
            )
            channel.setShowBadge(false)
            manager.createNotificationChannel(channel)
        }

        val openIntent = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val notification: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("犀联出海")
            .setContentText("代理隧道运行中")
            .setSmallIcon(R.drawable.ic_vpn_status)
            .setContentIntent(openIntent)
            .setOngoing(true)
            .setSilent(true)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIF_ID, notification, android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIF_ID, notification)
        }
    }

    private fun establishTunnel() {
        // 幂等：重复 startTun 时先废弃旧隧道包装器
        try {
            tunnel?.close()
        } catch (_: Exception) {
        }
        tunnel = null

        val cm = getSystemService(ConnectivityManager::class.java)
        connectivityManager = cm

        // ★ 环回：establish 前捕获底层网络（此刻 activeNetwork 仍是物理网络）。
        //   bindProcessToNetwork 让本进程流量（含 127.0.0.1 REST）绕开隧道，
        //   无论系统是否已自动排除属主应用流量，这样做都安全（冗余无害）。
        val underlying = try {
            cm.activeNetwork
        } catch (e: Exception) {
            Log.w(TAG, "activeNetwork failed", e)
            null
        }

        val builder = Builder()
            .setSession("xilian-vpn")
            // ★ MTU 9000 / 网关 172.19.0.1/30 / DNS 172.19.0.2 —— 与 CFA TunService 一致
            .addAddress("172.19.0.1", 30)
            .addRoute("0.0.0.0", 0)
            .addDnsServer("172.19.0.2")
            .setMtu(9000)
            .setBlocking(false)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            builder.setMetered(false)
        }

        val protection = try {
            builder.establish()
        } catch (e: Exception) {
            Log.e(TAG, "establish failed", e)
            null
        }
        if (protection == null) {
            Log.e(TAG, "establish returned null — VPN 被系统拒绝")
            onTunFailed?.invoke("VPN 隧道建立失败（系统拒绝）")
            stopSelf()
            return
        }

        tunnel = protection
        // ParcelFileDescriptor 不暴露接口名（只有 fd）；tunInterface 仅作存活标记
        tunInterface = "tun"
        Log.i(TAG, "tunnel established")

        // ★ fd 移交：同进程内 fd 即普通 int，经 MethodChannel 传给 Dart → Go 内核
        val fd = protection.detachFd()
        onTunEstablished?.invoke(fd)

        // ★ 环回绑定 + 底层网络变化时重绑（过滤 VPN 网络本身，避免自绑自）
        underlying?.let { bindAndWatch(it) }

        // 服务被系统终止（进程被杀等）时通知 Dart 同步状态
    }

    private fun bindAndWatch(network: Network) {
        try {
            val bound = connectivityManager?.bindProcessToNetwork(network)
            Log.i(TAG, "bindProcessToNetwork -> $network (result=$bound)")
            boundNetwork = network
        } catch (e: Exception) {
            Log.w(TAG, "bindProcessToNetwork failed", e)
        }

        val cm = connectivityManager ?: return
        val request = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                val caps = connectivityManager?.getNetworkCapabilities(network) ?: return
                // 只跟物理/底层网络，VPN 网络本身不绑（否则自环）
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return
                try {
                    connectivityManager?.bindProcessToNetwork(network)
                    boundNetwork = network
                    Log.i(TAG, "rebind -> $network")
                } catch (e: Exception) {
                    Log.w(TAG, "rebind failed", e)
                }
            }

            override fun onLost(network: Network) {
                if (network != boundNetwork) return
                boundNetwork = null
                // 底层网络丢失：尝试绑到新的默认非 VPN 网络
                val active = try {
                    connectivityManager?.activeNetwork
                } catch (e: Exception) {
                    null
                }
                if (active != null) {
                    val caps = connectivityManager?.getNetworkCapabilities(active)
                    if (caps != null && !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) {
                        try {
                            connectivityManager?.bindProcessToNetwork(active)
                            boundNetwork = active
                            Log.i(TAG, "rebind on lost -> $active")
                        } catch (e: Exception) {
                            Log.w(TAG, "rebind on lost failed", e)
                        }
                    }
                }
            }
        }
        networkCallback = cb
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                // API 24+：监听默认网络变化
                cm.registerDefaultNetworkCallback(cb)
            } else {
                // API 23：无 registerDefaultNetworkCallback(NetworkRequest, cb)
                // 重载，用显式 NetworkRequest 注册（onAvailable 语义近似）
                cm.registerNetworkCallback(request, cb)
            }
        } catch (e: Exception) {
            Log.w(TAG, "network callback register failed", e)
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        current = null

        networkCallback?.let {
            try {
                connectivityManager?.unregisterNetworkCallback(it)
            } catch (_: Exception) {
            }
        }
        networkCallback = null

        // 解绑环回（恢复系统默认路由：进程流量回到系统默认网络）
        val bound = boundNetwork
        boundNetwork = null
        if (bound != null) {
            try {
                connectivityManager?.bindProcessToNetwork(null)
            } catch (_: Exception) {
            }
        }

        // 关闭隧道（内核侧 fd 已由 Dart 的 XilianStop 关闭；此处兜底关 ParcelFileDescriptor）
        try {
            tunnel?.close()
        } catch (_: Exception) {
        }
        tunnel = null
        tunInterface = null

        onTunStopped?.invoke()
    }
}
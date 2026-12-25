import 'dart:async';

import 'package:flutter/material.dart';

import '../proxy_service.dart';
import '../theme.dart';

/// 实时监测页：实时上下行速率 + 活动连接
class MonitorPage extends StatefulWidget {
  const MonitorPage({super.key});

  @override
  State<MonitorPage> createState() => _MonitorPageState();
}

class _MonitorPageState extends State<MonitorPage> {
  Timer? _timer;
  bool _connected = false;

  // 速率（bytes/s）
  int _upSpeed = 0;
  int _downSpeed = 0;
  // 累计（bytes）
  int _totalUp = 0;
  int _totalDown = 0;
  // 上次累计（用于差分算速率）
  int _lastUpTotal = -1;
  int _lastDownTotal = -1;
  // 活动连接
  List<dynamic> _connections = [];
  int _connCount = 0;

  @override
  void initState() {
    super.initState();
    _tick();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _tick() async {
    _connected = ProxyService.instance.connected;
    if (!_connected) {
      if (mounted) setState(() {});
      return;
    }
    try {
      final t = await ProxyService.instance.traffic();
      // mihomo /traffic：upTotal/downTotal = 累计字节，差分得每秒速率（稳定，不受秒边界影响）
      final upTotal = (t['upTotal'] as num?)?.toInt() ?? 0;
      final downTotal = (t['downTotal'] as num?)?.toInt() ?? 0;
      if (_lastUpTotal >= 0) {
        _upSpeed = (upTotal - _lastUpTotal).clamp(0, 1 << 40);
        _downSpeed = (downTotal - _lastDownTotal).clamp(0, 1 << 40);
      }
      _lastUpTotal = upTotal;
      _lastDownTotal = downTotal;
      _totalUp = upTotal;
      _totalDown = downTotal;

      final conns = await ProxyService.instance.connections();
      if (conns is List) {
        _connections = conns;
        _connCount = conns.length;
      }
      if (mounted) setState(() {});
    } catch (_) {
      // 忽略单次采样失败
    }
  }

  String _fmtSpeed(int bytes) {
    if (bytes < 1024) return '$bytes B/s';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB/s';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB/s';
  }

  String _fmtBytes(int bytes) {
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.speed, color: AppTheme.primaryLight, size: 22),
              const SizedBox(width: 8),
              const Text('实时监测',
                  style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: Colors.white)),
              const SizedBox(width: 10),
              const Text('活动连接 · 实时速率',
                  style:
                      TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: (_connected ? AppTheme.success : AppTheme.textMuted)
                      .withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(_connected ? '代理运行中' : '未连接',
                    style: TextStyle(
                        fontSize: 12,
                        color: _connected
                            ? AppTheme.success
                            : AppTheme.textMuted)),
              ),
            ],
          ),
          const SizedBox(height: 18),

          if (!_connected)
            const Padding(
              padding: EdgeInsets.only(top: 60),
              child: Center(
                child: Column(
                  children: [
                    Icon(Icons.power_settings_new,
                        size: 48, color: AppTheme.textMuted),
                    SizedBox(height: 12),
                    Text('请先连接代理',
                        style: TextStyle(
                            fontSize: 15, color: AppTheme.textSecondary)),
                  ],
                ),
              ),
            )
          else ...[
            // 速率数据卡（2×2）
            Row(
              children: [
                Expanded(
                    child: _statCard(Icons.arrow_upward, '上行',
                        _fmtSpeed(_upSpeed), AppTheme.primaryLight)),
                const SizedBox(width: 12),
                Expanded(
                    child: _statCard(Icons.arrow_downward, '下行',
                        _fmtSpeed(_downSpeed), AppTheme.success)),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                    child: _statCard(Icons.data_usage, '累计上行',
                        _fmtBytes(_totalUp), AppTheme.purple)),
                const SizedBox(width: 12),
                Expanded(
                    child: _statCard(Icons.download, '累计下行',
                        _fmtBytes(_totalDown), AppTheme.purple)),
              ],
            ),
            const SizedBox(height: 16),

            // 活动连接列表（标题固定，列表内部滚动）
            Expanded(
              child: DarkCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('活动连接（$_connCount）',
                        style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: Colors.white)),
                    const SizedBox(height: 8),
                    Expanded(
                      child: _connections.isEmpty
                          ? const Center(
                              child: Text('暂无活动连接',
                                  style: TextStyle(
                                      fontSize: 13,
                                      color: AppTheme.textSecondary)))
                          : ListView.builder(
                              itemCount: _connections.length,
                              itemBuilder: (context, i) =>
                                  _connTile(_connections[i]),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _connTile(dynamic c) {
    final m = c is Map ? c : const {};
    // ★ 只显示访问域名/IP，不显示 chains 链式路径（泄露内部节点/组名）
    final meta = m['metadata'] is Map ? m['metadata'] as Map : const {};
    final host = (meta['host'] as String?)?.isNotEmpty == true
        ? meta['host'] as String
        : ((meta['destinationIP'] as String?)?.isNotEmpty == true
            ? meta['destinationIP'] as String
            : '—');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          const Icon(Icons.swap_horiz, size: 16, color: AppTheme.textMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(host,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Colors.white)),
          ),
        ],
      ),
    );
  }

  Widget _statCard(IconData icon, String label, String value, Color color) {
    return DarkCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 6),
              Text(label,
                  style: const TextStyle(
                      fontSize: 12, color: AppTheme.textSecondary)),
            ],
          ),
          const SizedBox(height: 8),
          Text(value,
              style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: Colors.white)),
        ],
      ),
    );
  }
}

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../page_bus.dart';
import '../proxy_service.dart';
import '../theme.dart';

/// 合规页：实名 + 白名单 + 访问留痕 + 设备
class CompliancePage extends StatefulWidget {
  const CompliancePage({super.key});

  @override
  State<CompliancePage> createState() => _CompliancePageState();
}

class _CompliancePageState extends State<CompliancePage> {
  Map<String, dynamic>? _identity;
  Map<String, dynamic>? _soc;
  List<dynamic>? _whitelist;
  List<dynamic>? _devices;
  bool _loading = true;
  String? _error;
  String? _localIp;

  @override
  void initState() {
    super.initState();
    PageBus.register(AppPage.compliance, () => _load(silent: true));
    _load();
    _loadLocalIp();
  }

  @override
  void dispose() {
    PageBus.unregister(AppPage.compliance);
    super.dispose();
  }

  /// 本机公网 IP（走 myip.ipip.net，代理模式下靠 DIRECT 规则取真 IP）
  Future<void> _loadLocalIp() async {
    final ip = await ProxyService.instance.localPublicIp();
    if (!mounted) return;
    setState(() => _localIp = ip);
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    _loadLocalIp(); // 下拉刷新时顺带重取本机公网 IP
    try {
      final r = await Future.wait([
        ApiClient.instance.identityStatus(),
        ApiClient.instance.compliance(),
        ApiClient.instance.whitelistMine(),
        ApiClient.instance.deviceList(),
      ]);
      if (!mounted) return;
      setState(() {
        _identity = r[0];
        _soc = r[1];
        _whitelist = r[2]['requests'] as List?;
        _devices = r[3]['devices'] as List?;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      // 静默刷新失败时保留旧数据，不打断界面
      if (!silent) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  String _realnameLabel(String? s) {
    const m = {'none': '未实名', 'pending': '审核中', 'passed': '已通过', 'failed': '未通过'};
    return m[s] ?? (s ?? '未实名');
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(appSnackBar(msg));
  }

  /// 白名单申请（原「我的」页入口，合规域归入本页）
  Future<void> _requestWhitelist() async {
    final domainCtrl = TextEditingController();
    final purposeCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.card,
        title: const Text('申请白名单',
            style: TextStyle(color: Colors.white, fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: domainCtrl,
              decoration: const InputDecoration(labelText: '域名（如 example.com）'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: purposeCtrl,
              decoration: const InputDecoration(labelText: '用途说明'),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('提交')),
        ],
      ),
    );
    if (ok != true) return;
    if (domainCtrl.text.trim().isEmpty) {
      _toast('请输入域名');
      return;
    }
    try {
      final r = await ApiClient.instance.whitelistRequest(
        domainCtrl.text.trim(),
        '其他',
        purposeCtrl.text.trim(),
      );
      _toast('已提交，工单号：${r['request_no']}');
      _load();
    } catch (e) {
      _toast(e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      );
    }

    final identity = _identity ?? const {};
    final soc = _soc ?? const {};
    final whitelist = _whitelist ?? [];
    final devices = _devices ?? [];
    final realnamePassed = identity['status'] == 'passed';

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          DarkCard(
            child: Column(
              children: [
                _row(
                  Icons.verified_user,
                  '实名状态',
                  _realnameLabel(identity['status'] as String?),
                  trailingColor:
                      realnamePassed ? AppTheme.success : AppTheme.warn,
                  sub: identity['id_no_mask'] != null
                      ? '${identity['real_name']} · ${identity['id_no_mask']}'
                      : null,
                ),
                const Divider(height: 20),
                _row(
                  Icons.shield,
                  'SOC 绑定',
                  soc['soc_bound'] == true ? '已绑定' : '未绑定',
                  trailingColor: soc['soc_bound'] == true
                      ? AppTheme.success
                      : AppTheme.textMuted,
                ),
                const Divider(height: 20),
                _row(
                  Icons.public,
                  '本地IP',
                  _localIp ?? '获取中…',
                  trailingColor:
                      _localIp != null ? AppTheme.textSecondary : AppTheme.textMuted,
                ),
                const Divider(height: 20),
                _row(Icons.schedule, '访问留痕', '已记录',
                    trailingColor: AppTheme.success),
              ],
            ),
          ),
          const SizedBox(height: 14),
          DarkCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  onTap: _requestWhitelist,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: const Color(0xFF16161A),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(Icons.add_circle_outline,
                              size: 18, color: AppTheme.primaryLight),
                        ),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('申请白名单',
                                  style: TextStyle(
                                      fontSize: 14, color: Colors.white)),
                              Text('域名放行',
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: AppTheme.textMuted)),
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right,
                            size: 18, color: AppTheme.textMuted),
                      ],
                    ),
                  ),
                ),
                const Divider(height: 20),
                Text('白名单放行（${whitelist.length}）',
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(height: 10),
                if (whitelist.isEmpty)
                  const Text('暂无申请',
                      style: TextStyle(color: AppTheme.textMuted))
                else
                  for (final w in whitelist)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text('${w['domain']}',
                                style: const TextStyle(fontSize: 13)),
                          ),
                          Text('${w['status']}',
                              style: const TextStyle(
                                  fontSize: 12, color: AppTheme.textSecondary)),
                        ],
                      ),
                    ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          DarkCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('设备（${devices.length}）',
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(height: 10),
                if (devices.isEmpty)
                  const Text('暂无设备',
                      style: TextStyle(color: AppTheme.textMuted))
                else
                  for (final d in devices)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Icon(Icons.computer,
                              size: 16, color: AppTheme.primaryLight),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                                '${d['platform']} · ${d['device_name'] ?? d['device_id']}',
                                style: const TextStyle(fontSize: 13)),
                          ),
                          Text('${d['status']}',
                              style: TextStyle(
                                  fontSize: 12,
                                  color: d['status'] == 'active'
                                      ? AppTheme.success
                                      : AppTheme.textMuted)),
                        ],
                      ),
                    ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(IconData icon, String title, String value,
      {Color? trailingColor, String? sub}) {
    return Row(
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: const Color(0xFF16161A),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, size: 18, color: AppTheme.primaryLight),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 13)),
              if (sub != null)
                Text(sub,
                    style: const TextStyle(
                        fontSize: 11, color: AppTheme.textMuted)),
            ],
          ),
        ),
        Text(value,
            style: TextStyle(
                fontSize: 12,
                color: trailingColor ?? AppTheme.textSecondary,
                fontWeight: FontWeight.w600)),
      ],
    );
  }
}

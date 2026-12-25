import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api_client.dart';
import '../page_bus.dart';
import '../config.dart';
import '../pay_dialog.dart';
import '../proxy_service.dart';
import '../theme.dart';

/// 我的：账号 + 实名 + 最近登录设备 + 诊断 + 法务（隐私政策/服务条款）
class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  Map<String, dynamic>? _identity;
  List<dynamic>? _devices;
  int _balanceCents = 0;
  List<dynamic>? _transactions;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    PageBus.register(AppPage.profile, () => _load(silent: true));
    _load();
  }

  @override
  void dispose() {
    PageBus.unregister(AppPage.profile);
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final r = await Future.wait([
        ApiClient.instance.identityStatus(),
        ApiClient.instance.deviceList(),
        ApiClient.instance.walletInfo(),
      ]);
      if (!mounted) return;
      setState(() {
        _identity = r[0];
        _devices = r[1]['devices'] as List?;
        _balanceCents = (r[2]['balance_cents'] as num?)?.toInt() ?? 0;
        _transactions = r[2]['transactions'] as List?;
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

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(appSnackBar(msg));
  }

  Future<void> _submitRealname() async {
    final nameCtrl = TextEditingController();
    final idCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.card,
        title: const Text('提交实名认证',
            style: TextStyle(color: Colors.white, fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(labelText: '真实姓名'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: idCtrl,
              decoration: const InputDecoration(labelText: '身份证号（18 位）'),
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
    if (nameCtrl.text.trim().isEmpty ||
        !RegExp(r'^\d{17}[\dXx]$').hasMatch(idCtrl.text.trim())) {
      _toast('姓名或身份证号格式不正确');
      return;
    }
    try {
      final r = await ApiClient.instance.identityVerify({
        'real_name': nameCtrl.text.trim(),
        'id_no': idCtrl.text.trim(),
        'cert_type': 'personal',
      });
      _toast('提交结果：${r['status']} ${r['reason'] ?? ''}');
      _load();
    } catch (e) {
      _toast(e.toString());
    }
  }

  /// 打开隐私政策 / 服务条款（跳转服务端 Web 页，与登录页同一入口）
  Future<void> _openLegal(String url) async {
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {
      _toast('无法打开浏览器');
    }
  }

  Future<void> _diagnose() async {
    // 诊断：出口 IP + 连通性
    String? ip;
    String? latency;
    if (ProxyService.instance.connected) {
      ip = await ProxyService.instance.outboundIp();
    }
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.card,
        title: const Text('诊断设置',
            style: TextStyle(color: Colors.white, fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _diagRow('代理状态',
                ProxyService.instance.connected ? '已连接' : '未连接'),
            const SizedBox(height: 8),
            _diagRow('出站 IP', ip ?? '未连接代理'),
            const SizedBox(height: 8),
            _diagRow('连通性', ip != null ? '正常' : '—'),
            const SizedBox(height: 8),
            _diagRow('客户端版本', AppConfig.appVersion),
            const SizedBox(height: 8),
            _diagRow('服务器', AppConfig.baseUrl),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
        ],
      ),
    );
  }

  Future<void> _recharge() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.card,
        title: const Text('余额充值',
            style: TextStyle(color: Colors.white, fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: ctrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '充值金额（元）',
                prefixText: '¥ ',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('去支付')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final amount = double.tryParse(ctrl.text.trim()) ?? 0;
    if (amount <= 0) {
      _toast('请输入正确的充值金额');
      return;
    }
    try {
      final r = await ApiClient.instance.walletDeposit(amount);
      if (!mounted) return;
      final orderNo = r['order_no'] as String? ?? '';
      final payableCents = (r['payable_cents'] as num?)?.toInt() ?? 0;
      if (orderNo.isEmpty) {
        _toast('下单失败，请重试');
        return;
      }
      // ★ 复用统一支付流程：选支付方式 → 扫码/跳转/余额 → 轮询
      final paid = await runPay(context, orderNo, payableCents,
          excludeBalance: true);
      if (!mounted) return;
      if (paid) {
        _toast('充值成功');
        _load();
      }
    } catch (e) {
      if (!mounted) return;
      _toast('充值失败：$e');
    }
  }

  String _txnTypeLabel(String? t) {
    switch (t) {
      case 'deposit':
        return '充值';
      case 'payment':
        return '余额支付';
      case 'refund':
        return '退款';
      case 'auto_renew':
        return '自动续费';
      case 'ad_charge':
        return '广告扣费';
      case 'ad_refund':
        return '广告退款';
      case 'manual_adjust':
        return '手工调整';
      default:
        return t ?? '—';
    }
  }

  void _showTransactions() {
    final list = _transactions ?? [];
    showModalBottomSheet(
      context: context,
      backgroundColor: AppTheme.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Row(
                children: [
                  const Text('收支明细',
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Colors.white)),
                  const Spacer(),
                  Text('余额 ¥${(_balanceCents / 100).toStringAsFixed(2)}',
                      style: const TextStyle(
                          fontSize: 13, color: AppTheme.textSecondary)),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: list.isEmpty
                  ? const Center(
                      child: Text('暂无记录',
                          style: TextStyle(color: AppTheme.textMuted)))
                  : ListView.separated(
                      itemCount: list.length,
                      separatorBuilder: (_, __) =>
                          const Divider(height: 1, indent: 16, endIndent: 16),
                      itemBuilder: (_, i) {
                        final t = list[i] as Map;
                        final amount =
                            (t['amount_cents'] as num?)?.toInt() ?? 0;
                        final plus = amount >= 0;
                        final raw = t['created_at'] as String? ?? '';
                        final time = raw.length >= 16
                            ? raw.substring(0, 16)
                            : raw;
                        final remark = t['remark'] as String? ?? '';
                        return ListTile(
                          dense: true,
                          title: Text(_txnTypeLabel(t['type'] as String?),
                              style: const TextStyle(
                                  fontSize: 14, color: Colors.white)),
                          subtitle: Text(
                            remark.isEmpty ? time : '$remark · $time',
                            style: const TextStyle(
                                fontSize: 11, color: AppTheme.textMuted),
                          ),
                          trailing: Text(
                            '${plus ? '+' : ''}¥${(amount / 100).toStringAsFixed(2)}',
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: plus
                                    ? AppTheme.success
                                    : AppTheme.danger),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _diagRow(String k, String v) {
    return Row(
      children: [
        SizedBox(
          width: 90,
          child: Text(k,
              style: const TextStyle(
                  fontSize: 13, color: AppTheme.textSecondary)),
        ),
        Expanded(
            child: Text(v,
                style: const TextStyle(fontSize: 13, color: Colors.white))),
      ],
    );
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
    final devices = _devices ?? [];
    final username = ApiClient.instance.username ?? '—';
    final passed = identity['status'] == 'passed';

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // 账号卡
        DarkCard(
          child: Row(
            children: [
              CircleAvatar(
                radius: 24,
                backgroundColor: AppTheme.primary.withValues(alpha: 0.2),
                child: Text(
                  username.substring(0, 1),
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.primaryLight),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(username,
                        style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: Colors.white)),
                    const SizedBox(height: 2),
                    Text(
                        identity['id_no_mask'] != null
                            ? '${identity['real_name']} · ${identity['id_no_mask']}'
                            : '完成实名后可使用专线',
                        style: const TextStyle(
                            fontSize: 12, color: AppTheme.textSecondary)),
                  ],
                ),
              ),
              if (passed)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppTheme.success.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Text('已认证',
                      style:
                          TextStyle(fontSize: 11, color: AppTheme.success)),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        // 账户余额
        DarkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('账户余额',
                            style: TextStyle(
                                fontSize: 12, color: AppTheme.textSecondary)),
                        const SizedBox(height: 4),
                        Text('¥${(_balanceCents / 100).toStringAsFixed(2)}',
                            style: TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w800,
                                color: AppTheme.primaryLight)),
                      ],
                    ),
                  ),
                  FilledButton(
                    onPressed: _recharge,
                    style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 24, vertical: 12)),
                    child: const Text('充值'),
                  ),
                ],
              ),
              InkWell(
                onTap: _showTransactions,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: const [
                      Text('收支明细',
                          style: TextStyle(
                              fontSize: 12, color: AppTheme.textSecondary)),
                      Icon(Icons.chevron_right,
                          size: 16, color: AppTheme.textMuted),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        // 操作列表
        DarkCard(
          child: Column(
            children: [
              _actionTile(
                Icons.verified_user,
                '实名认证',
                passed ? '已通过' : '去认证',
                onTap: passed ? null : _submitRealname,
              ),
              const Divider(height: 20),
              _actionTile(
                Icons.troubleshoot,
                '诊断设置',
                '出口 IP / 连通性',
                onTap: _diagnose,
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        // 最近登录设备
        DarkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('最近登录设备（${devices.length}）',
                  style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Colors.white)),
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
                            '${d['platform'] ?? ''} · ${d['device_name'] ?? d['device_id'] ?? '—'}',
                            style: const TextStyle(fontSize: 13, color: Colors.white),
                          ),
                        ),
                        Text('${d['status'] ?? ''}',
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
        const SizedBox(height: 14),
        // 关于 + 法务
        DarkCard(
          child: Column(
            children: [
              _actionTile(
                Icons.info_outline,
                '关于犀联出海',
                '版本 ${AppConfig.appVersion}',
                onTap: null,
              ),
              const Divider(height: 20),
              _actionTile(
                Icons.privacy_tip_outlined,
                '隐私政策',
                '我们如何收集与使用您的信息',
                onTap: () => _openLegal(AppConfig.privacyUrl),
              ),
              const Divider(height: 20),
              _actionTile(
                Icons.description_outlined,
                '服务条款',
                '服务协议与使用规范',
                onTap: () => _openLegal(AppConfig.termsUrl),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _actionTile(IconData icon, String title, String sub,
      {VoidCallback? onTap}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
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
                  Text(title,
                      style: const TextStyle(
                          fontSize: 14, color: Colors.white)),
                  Text(sub,
                      style: const TextStyle(
                          fontSize: 11, color: AppTheme.textMuted)),
                ],
              ),
            ),
            const Icon(Icons.chevron_right,
                size: 18, color: AppTheme.textMuted),
          ],
        ),
      ),
    );
  }
}

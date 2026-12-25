import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api_client.dart';
import 'theme.dart';

/// 发起支付：先弹「选择支付方式」，再按所选渠道走余额/扫码/跳转。
/// 返回 true = 支付成功（订阅已开通）。
Future<bool> runPay(BuildContext context, String orderNo, int payableCents,
    {bool excludeBalance = false}) async {
  // 1. 拉可用支付方式（余额 + 后台启用的所有渠道）
  List<Map> channels = [];
  int balanceCents = 0;
  try {
    final r = await ApiClient.instance.payChannels();
    channels = (r['channels'] as List?)?.cast<Map>() ?? [];
    // ★ 充值等场景排除余额支付（用余额给余额充值 = 空转）
    if (excludeBalance) {
      channels = channels.where((c) => c['code'] != 'balance').toList();
    }
    balanceCents = (r['balance_cents'] as num?)?.toInt() ?? 0;
  } catch (_) {
    channels = [{'code': 'alipay', 'name': '支付宝'}];
  }

  // 2. 选择支付方式（可取消）
  if (!context.mounted) return false;
  final selected = await showDialog<String>(
    context: context,
    builder: (_) => _PayMethodDialog(
      channels: channels,
      balanceCents: balanceCents,
      payableCents: payableCents,
    ),
  );
  if (selected == null || !context.mounted) return false; // 用户取消

  // 3. 发起支付
  try {
    final pay = await ApiClient.instance.payOrder(orderNo, channel: selected);
    // 余额支付：接口内直接扣款履约，返回 paid
    if (selected == 'balance') {
      return pay['paid'] == true;
    }

    final payment = pay['payment'];
    if (payment is! Map) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(appSnackBar('支付信息异常，请重试'));
      }
      return false;
    }

    final type = payment['type'] as String? ?? '';

    if (type == 'redirect') {
      final url = payment['url'] as String? ?? '';
      if (url.isNotEmpty) {
        try {
          await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
        } catch (_) {}
      }
      return await _pollUntilPaid(orderNo);
    }

    if (type == 'form') {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(appSnackBar('该支付方式请在浏览器中完成'));
      }
      return false;
    }

    // 默认按二维码处理
    final qrUrl = payment['url'] as String? ?? '';
    if (qrUrl.isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(appSnackBar('支付信息异常，请重试'));
      }
      return false;
    }
    if (!context.mounted) return false;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PayQrDialog(orderNo: orderNo, qrUrl: qrUrl),
    );
    return ok ?? false;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(appSnackBar('支付失败：$e'));
    }
    return false;
  }
}

/// 轮询订单状态直至 paid/closed（外部跳转支付用）
Future<bool> _pollUntilPaid(String orderNo) async {
  for (var i = 0; i < 40; i++) {
    await Future.delayed(const Duration(seconds: 3));
    try {
      final st = await ApiClient.instance.orderStatus(orderNo);
      if (st['status'] == 'paid') return true;
      if (st['status'] == 'closed') return false;
    } catch (_) {}
  }
  return false;
}

/// 选择支付方式对话框：应付金额 + 渠道列表 + 取消按钮
class _PayMethodDialog extends StatelessWidget {
  final List<Map> channels;
  final int balanceCents;
  final int payableCents;

  const _PayMethodDialog({
    required this.channels,
    required this.balanceCents,
    required this.payableCents,
  });

  String get _amount => '¥${(payableCents / 100).toStringAsFixed(2)}';

  IconData _icon(String code) {
    switch (code) {
      case 'balance':
        return Icons.account_balance_wallet;
      case 'alipay':
        return Icons.account_balance;
      case 'wechat':
        return Icons.chat;
      default:
        return Icons.credit_card;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(
        children: [
          const Expanded(
            child: Text('选择支付方式',
                style: TextStyle(color: Colors.white, fontSize: 16)),
          ),
          IconButton(
            icon: const Icon(Icons.close, color: AppTheme.textSecondary, size: 20),
            onPressed: () => Navigator.pop(context),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 应付金额
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              const Text('应付 ',
                  style: TextStyle(color: AppTheme.textSecondary, fontSize: 13)),
              Text(_amount,
                  style: TextStyle(
                      color: AppTheme.primaryLight,
                      fontSize: 26,
                      fontWeight: FontWeight.w800)),
            ],
          ),
          const SizedBox(height: 14),
          // 渠道列表
          for (final c in channels) ...[
            _channelTile(context, c),
            const SizedBox(height: 8),
          ],
          const SizedBox(height: 6),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消',
                style: TextStyle(color: AppTheme.textSecondary)),
          ),
        ],
      ),
    );
  }

  Widget _channelTile(BuildContext context, Map c) {
    final code = c['code'] as String? ?? '';
    final name = c['name'] as String? ?? code;
    final isBalance = code == 'balance';
    final subtitle = isBalance
        ? '余额 ${(balanceCents / 100).toStringAsFixed(2)} 元'
        : null;
    return InkWell(
      onTap: () => Navigator.pop(context, code),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xFF16161A),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppTheme.cardBorder),
        ),
        child: Row(
          children: [
            Icon(_icon(code), color: AppTheme.primaryLight, size: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w600)),
                  if (subtitle != null)
                    Text(subtitle,
                        style: const TextStyle(
                            color: AppTheme.textSecondary, fontSize: 12)),
                ],
              ),
            ),
            const Icon(Icons.chevron_right,
                color: AppTheme.textMuted, size: 18),
          ],
        ),
      ),
    );
  }
}

/// 二维码支付对话框：展示二维码 + 每 3 秒轮询订单状态 + 取消按钮
class _PayQrDialog extends StatefulWidget {
  final String orderNo;
  final String qrUrl;
  const _PayQrDialog({required this.orderNo, required this.qrUrl});

  @override
  State<_PayQrDialog> createState() => _PayQrDialogState();
}

class _PayQrDialogState extends State<_PayQrDialog> {
  Timer? _timer;
  bool _paid = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _check());
  }

  Future<void> _check() async {
    try {
      final st = await ApiClient.instance.orderStatus(widget.orderNo);
      if (!mounted) return;
      final status = st['status'] as String? ?? '';
      if (status == 'paid') {
        _timer?.cancel();
        setState(() => _paid = true);
        Future.delayed(const Duration(milliseconds: 1200), () {
          if (mounted) Navigator.pop(context, true);
        });
      } else if (status == 'closed') {
        _timer?.cancel();
        if (mounted) Navigator.pop(context, false);
      }
    } catch (_) {
      // 网络抖动忽略，下轮继续轮询
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(
        children: [
          Expanded(
            child: Text(_paid ? '支付成功' : '扫码支付',
                style: const TextStyle(color: Colors.white, fontSize: 16)),
          ),
          if (!_paid)
            IconButton(
              icon: const Icon(Icons.close,
                  color: AppTheme.textSecondary, size: 20),
              onPressed: () => Navigator.pop(context, false),
            ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_paid)
            const Icon(Icons.check_circle, color: AppTheme.success, size: 48)
          else ...[
            Container(
              padding: const EdgeInsets.all(10),
              color: Colors.white,
              child: QrImageView(
                data: widget.qrUrl,
                version: QrVersions.auto,
                size: 200,
                gapless: false,
              ),
            ),
            const SizedBox(height: 14),
            const Text('请使用对应 App 扫码完成支付',
                style: TextStyle(color: AppTheme.textSecondary, fontSize: 13)),
            const SizedBox(height: 4),
            const Text('支付成功后订阅自动开通并刷新',
                style: TextStyle(color: AppTheme.textMuted, fontSize: 12)),
          ],
        ],
      ),
    );
  }
}

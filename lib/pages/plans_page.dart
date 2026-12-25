import 'package:flutter/material.dart';

import '../api_client.dart';
import '../page_bus.dart';
import '../pay_dialog.dart';
import '../theme.dart';

/// 套餐页：当前套餐（倒计时 + 流量 + 带宽）+ 可购套餐列表 + 下单
class PlansPage extends StatefulWidget {
  const PlansPage({super.key});

  @override
  State<PlansPage> createState() => _PlansPageState();
}

class _PlansPageState extends State<PlansPage> {
  Map<String, dynamic>? _overview;
  Map<String, dynamic>? _traffic;
  List<dynamic>? _plans;
  bool _loading = true;
  String? _error;
  int? _orderingId;

  @override
  void initState() {
    super.initState();
    PageBus.register(AppPage.plans, () => _load(silent: true));
    _load();
  }

  @override
  void dispose() {
    PageBus.unregister(AppPage.plans);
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
        ApiClient.instance.overview(),
        ApiClient.instance.plans(),
        ApiClient.instance.traffic(),
      ]);
      if (!mounted) return;
      setState(() {
        _overview = r[0];
        _plans = r[1]['plans'] as List?;
        _traffic = r[2];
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

  String _tierLabel(String? t) {
    const m = {'basic': '基础版', 'standard': '标准版', 'pro': '专业版', 'elite': '旗舰版'};
    return m[t] ?? (t ?? '—');
  }

  String _money(int cents) => '¥${(cents / 100).toStringAsFixed(2)}';

  String _fmtGb(dynamic bytes) {
    final b = (bytes is num) ? bytes.toDouble() : 0.0;
    if (b >= 1024 * 1024 * 1024 * 1024) {
      return '${(b / 1024 / 1024 / 1024 / 1024).toStringAsFixed(2)} TB';
    }
    return '${(b / 1024 / 1024 / 1024).toStringAsFixed(1)} GB';
  }

  int _daysLeft(String? expireAt) {
    try {
      final d = DateTime.parse(expireAt ?? '');
      return d.difference(DateTime.now()).inDays.clamp(0, 999);
    } catch (_) {
      return 0;
    }
  }

  Future<void> _order(Map<String, dynamic> plan) async {
    final id = plan['id'] as int;
    // ★ 弹规格选择框（含优惠码输入）：有选项则选国家/带宽/周期，无选项则只填优惠码
    final sel = await _showPlanOptions(plan);
    if (sel == null || !mounted) return; // 取消
    setState(() => _orderingId = id);
    try {
      final r = await ApiClient.instance.createOrder(
        id,
        options: (sel['options'] as Map?)?.cast<String, dynamic>() ?? const {},
        country: (sel['country'] as String?) ?? '',
        bandwidth: (sel['bandwidth'] as String?) ?? '',
        promoCode: (sel['promo_code'] as String?) ?? '',
      );
      if (!mounted) return;
      final orderNo = r['order_no'] as String? ?? '';
      final payableCents = (r['payable_cents'] as num?)?.toInt() ?? 0;
      // ★ 下单后弹「选择支付方式」并走支付，满足实名认证的前提下（后端已校验）
      final paid = await runPay(context, orderNo, payableCents);
      if (!mounted) return;
      if (paid) {
        final manual = plan['mode'] == 'manual';
        ScaffoldMessenger.of(context).showSnackBar(appSnackBar(
            manual ? '支付成功，正在为您开通，请稍候' : '支付成功，订阅已开通'));
        _load();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnackBar('下单失败：$e'));
    } finally {
      if (mounted) setState(() => _orderingId = null);
    }
  }

  /// 弹套餐规格选择框，返回 {'options': {...}, 'country': 'SG', 'bandwidth': '20m'}
  Future<Map<String, dynamic>?> _showPlanOptions(Map<String, dynamic> plan) {
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _PlanOptionsDialog(plan: plan),
    );
  }

  /// 续费：对当前订阅套餐再下一单并走支付（后端顺延到期时间）
  Future<void> _renew() async {
    final sub = _overview?['subscription'] as Map?;
    final planId = (sub?['plan_id'] as num?)?.toInt() ?? 0;
    if (planId <= 0) {
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnackBar('未找到当前套餐，请到「购买套餐」选择'));
      return;
    }
    final tier = _tierLabel(sub?['tier'] as String?);
    // ★ 续费确认弹窗：含优惠码输入（下单时后端算折扣，支付弹窗显示抵扣后金额）
    final promoCode = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final controller = TextEditingController();
        return AlertDialog(
          backgroundColor: AppTheme.card,
          title: const Text('确认续费',
              style: TextStyle(color: Colors.white, fontSize: 16)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('将为「$tier」续费一个周期，到期时间自动顺延。',
                  style: const TextStyle(color: Colors.white, fontSize: 14)),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                style: const TextStyle(color: Colors.white, fontSize: 14),
                textCapitalization: TextCapitalization.characters,
                decoration: InputDecoration(
                  hintText: '优惠码（可选）',
                  hintStyle: const TextStyle(
                      color: AppTheme.textMuted, fontSize: 13),
                  isDense: true,
                  filled: true,
                  fillColor: const Color(0xFF2A2A2E),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide.none),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消')),
            TextButton(
                onPressed: () =>
                    Navigator.pop(ctx, controller.text.trim().toUpperCase()),
                child: const Text('确认续费')),
          ],
        );
      },
    );
    if (promoCode == null || !mounted) return; // 取消
    try {
      final r = await ApiClient.instance.createOrder(planId, promoCode: promoCode);
      if (!mounted) return;
      final orderNo = r['order_no'] as String? ?? '';
      final payableCents = (r['payable_cents'] as num?)?.toInt() ?? 0;
      final paid = await runPay(context, orderNo, payableCents);
      if (!mounted) return;
      if (paid) {
        ScaffoldMessenger.of(context)
            .showSnackBar(appSnackBar('续费成功，到期时间已顺延'));
        _load();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnackBar('续费失败：$e'));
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

    final sub = _overview?['subscription'] as Map?;
    final plans = _plans ?? [];

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (sub != null) ...[
            _currentPlanCard(sub),
            const SizedBox(height: 20),
          ],
          Row(
            children: [
              const Text('购买套餐',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Colors.white)),
              const Spacer(),
            ],
          ),
          const SizedBox(height: 12),
          if (plans.isEmpty)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Text('暂无可购买的套餐',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppTheme.textMuted)),
            )
          else
            ...plans.map((p) => _planCard(p as Map<String, dynamic>)),
        ],
      ),
    );
  }

  // ── 当前套餐卡（对齐效果图：倒计时 + 流量 + 带宽）──────────────
  Widget _currentPlanCard(Map sub) {
    final days = _daysLeft(sub['expires_at'] as String?);
    final quota = (_traffic?['quota'] as num?) ?? 0;
    final totalBytes = (_traffic?['total'] as num?) ?? 0;
    // ★ 服务端 /traffic 的 used_pct 是 0-100 百分比，直接 clamp(0,1) 会恒等于满格（进度条失真）。
    //   这里改用 total/quota 直接算 0-1 小数，与「已用/总量」文案严格一致。
    final usedPct =
        quota > 0 ? (totalBytes / quota).toDouble().clamp(0.0, 1.0) : 0.0;
    final remaining = quota > 0 ? (quota - totalBytes).clamp(0, quota) : 0;
    final bandwidth =
        (sub['bandwidth'] as String?)?.isNotEmpty == true ? sub['bandwidth'] : '10M';

    return DarkCard(
      padding: const EdgeInsets.all(20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 倒计时圆环
          SizedBox(
            width: 90,
            height: 90,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 90,
                  height: 90,
                  child: CircularProgressIndicator(
                    value: (days / 365).clamp(0.05, 1.0),
                    strokeWidth: 6,
                    backgroundColor: const Color(0xFF2A2A2E),
                    color: AppTheme.primary,
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('$days',
                        style: const TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w700,
                            color: Colors.white)),
                    const Text('天',
                        style: TextStyle(
                            fontSize: 11, color: AppTheme.textSecondary)),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 20),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                    (sub['plan_name'] as String?)?.isNotEmpty == true
                        ? sub['plan_name'] as String
                        : '获客专线 · ${_tierLabel(sub['tier'] as String?)}',
                    style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: Colors.white)),
                const SizedBox(height: 4),
                Text('到期 ${sub['expires_at'] ?? '—'}',
                    style: const TextStyle(
                        fontSize: 12, color: AppTheme.textSecondary)),
                const SizedBox(height: 14),
                // 流量进度条
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: usedPct,
                    minHeight: 8,
                    backgroundColor: const Color(0xFF2A2A2E),
                    color: AppTheme.primary,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Text('已用 ${_fmtGb(totalBytes)}',
                        style: const TextStyle(
                            fontSize: 11, color: AppTheme.textSecondary)),
                    const Spacer(),
                    Text('总量 ${_fmtGb(quota)}',
                        style: const TextStyle(
                            fontSize: 11, color: AppTheme.textSecondary)),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    _statBlock('剩余流量', _fmtGb(remaining)),
                    const SizedBox(width: 12),
                    _statBlock('出口带宽', bandwidth),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Expanded(
                            child: FilledButton(
                              onPressed: _renew,
                              style: FilledButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 8)),
                              child: const Text('续费',
                                  style: TextStyle(fontSize: 13)),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () {
                                ScaffoldMessenger.of(context).showSnackBar(
                                    appSnackBar('升级带宽请联系客服处理'));
                              },
                              style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 8)),
                              child: const Text('升级带宽',
                                  style: TextStyle(fontSize: 13)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statBlock(String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF16161A),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary)),
          const SizedBox(height: 4),
          Text(value,
              style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Colors.white)),
        ],
      ),
    );
  }

  // ── 可购套餐卡片 ────────────────────────────────────────────
  Widget _planCard(Map<String, dynamic> p) {
    final soldOut = p['sold_out'] == true;
    final ordering = _orderingId == p['id'];
    // ★ App 一对一：已有生效订阅时，禁止另购新套餐（续费走顶部「续费」按钮，换套餐先结束当前套餐）
    final sub = _overview?['subscription'] as Map?;
    final hasActiveSub = sub != null &&
        (sub['status'] == 'active' || sub['status'] == 'grace');
    final bandwidth =
        (p['bandwidth'] as String?)?.isNotEmpty == true ? p['bandwidth'] : null;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.cardBorder),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        // ★ 用套餐名（如「共享10M-HK · 月付」）而非档位（专业版），否则都长一样。
                        //   name 已含周期（· 月付），不再额外拼 _periodLabel，避免重复。
                        (p['name'] as String?)?.isNotEmpty == true
                            ? p['name'] as String
                            : _tierLabel(p['tier'] as String?),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: Colors.white),
                      ),
                    ),
                    if (bandwidth != null) ...[
                      const SizedBox(width: 8),
                      Text('$bandwidth',
                          style: const TextStyle(
                              fontSize: 12, color: AppTheme.purple)),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  _money((p['price_cents'] as num).toInt()),
                  style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.primaryLight),
                ),
                Text(
                  p['mode'] == 'auto' ? '支付即开通' : '人工开通',
                  style: const TextStyle(
                      fontSize: 12, color: AppTheme.textMuted),
                ),
              ],
            ),
          ),
          FilledButton(
            onPressed: (soldOut || ordering || hasActiveSub) ? null : () => _order(p),
            child: ordering
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(soldOut
                    ? '已售罄'
                    : (hasActiveSub ? '已订阅' : '下单')),
          ),
        ],
      ),
    );
  }
}

/// 套餐规格选择对话框（国家/带宽/周期），实时算总价
class _PlanOptionsDialog extends StatefulWidget {
  final Map<String, dynamic> plan;
  const _PlanOptionsDialog({required this.plan});

  @override
  State<_PlanOptionsDialog> createState() => _PlanOptionsDialogState();
}

class _PlanOptionsDialogState extends State<_PlanOptionsDialog> {
  late final List<dynamic> _options;
  // select/radio → String；multiselect（出站国家）→ Set<String>
  final Map<int, dynamic> _selected = {};

  // ★ 优惠码
  final TextEditingController _promoController = TextEditingController();
  String _promoCode = '';
  int _promoDiscount = 0;
  String _promoMsg = '';
  bool _promoChecking = false;

  @override
  void initState() {
    super.initState();
    _options = (widget.plan['options'] as List?) ?? [];
    for (final o in _options) {
      final choices = (o['choices'] as List?) ?? [];
      if (o['type'] == 'multiselect') {
        _selected[(o['id'] as num).toInt()] = <String>{};
      } else if (choices.isNotEmpty) {
        _selected[(o['id'] as num).toInt()] = choices.first['value'] as String;
      }
    }
  }

  @override
  void dispose() {
    _promoController.dispose();
    super.dispose();
  }

  /// 应用优惠码：调后端试算折扣
  Future<void> _applyPromo() async {
    final code = _promoController.text.trim().toUpperCase();
    if (code.isEmpty) {
      setState(() { _promoCode = ''; _promoDiscount = 0; _promoMsg = ''; });
      return;
    }
    setState(() => _promoChecking = true);
    try {
      final r = await ApiClient.instance.promoCheck(code, _totalCents);
      if (!mounted) return;
      setState(() {
        if (r['valid'] == true) {
          _promoCode = (r['promo_code'] as String?) ?? code;
          _promoDiscount = (r['discount_cents'] as num?)?.toInt() ?? 0;
          _promoMsg = '已抵扣 ${_money(_promoDiscount)}';
        } else {
          _promoCode = '';
          _promoDiscount = 0;
          _promoMsg = (r['message'] as String?) ?? '优惠码无效';
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() { _promoCode = ''; _promoDiscount = 0; _promoMsg = '校验失败，请重试'; });
    } finally {
      if (mounted) setState(() => _promoChecking = false);
    }
  }

  /// 总价 =（套餐基础价 + 国家/带宽月价加价）× 周期月数
  int get _totalCents {
    var base = (widget.plan['price_cents'] as num?)?.toInt() ?? 0;
    var extra = 0;
    var months = 1;
    for (final o in _options) {
      final choices = (o['choices'] as List?) ?? [];
      final id = (o['id'] as num).toInt();
      // ★ 多选国家：累加所有已选国家的月价
      if (o['type'] == 'multiselect') {
        final sel = (_selected[id] as Set<String>?) ?? <String>{};
        for (final c in choices) {
          if (sel.contains(c['value'] as String)) {
            extra += (c['price_cents'] as num?)?.toInt() ?? 0;
          }
        }
        continue;
      }
      final val = _selected[id];
      for (final c in choices) {
        if (c['value'] == val) {
          final m = (c['months'] as num?)?.toInt() ?? 0;
          if (m > 0) {
            months = m;
          } else {
            extra += (c['price_cents'] as num?)?.toInt() ?? 0;
          }
          break;
        }
      }
    }
    return (base + extra) * months;
  }

  String _pickValue(String keyword) {
    for (final o in _options) {
      if ((o['name'] as String? ?? '').contains(keyword)) {
        final id = (o['id'] as num).toInt();
        final v = _selected[id];
        if (v is Set) return (v as Set<String>).join(',');
        return (v as String?) ?? '';
      }
    }
    return '';
  }

  String _money(int cents) => '¥${(cents / 100).toStringAsFixed(2)}';

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppTheme.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text('选择规格 · ${widget.plan['name'] ?? ''}',
          style: const TextStyle(color: Colors.white, fontSize: 16)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final o in _options) ...[
              _buildOption(o),
              const SizedBox(height: 14),
            ],
            const Divider(height: 1),
            const SizedBox(height: 12),
            // ★ 优惠码
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _promoController,
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                    textCapitalization: TextCapitalization.characters,
                    decoration: InputDecoration(
                      hintText: '优惠码（可选）',
                      hintStyle: const TextStyle(
                          color: AppTheme.textMuted, fontSize: 13),
                      isDense: true,
                      filled: true,
                      fillColor: const Color(0xFF2A2A2E),
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide.none),
                    ),
                    onChanged: (_) {
                      if (_promoDiscount > 0 || _promoMsg.isNotEmpty) {
                        setState(() {
                          _promoCode = '';
                          _promoDiscount = 0;
                          _promoMsg = '';
                        });
                      }
                    },
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _promoChecking ? null : _applyPromo,
                  style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 12)),
                  child: _promoChecking
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('应用', style: TextStyle(fontSize: 13)),
                ),
              ],
            ),
            if (_promoMsg.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(_promoMsg,
                  style: TextStyle(
                      fontSize: 12,
                      color: _promoDiscount > 0
                          ? AppTheme.success
                          : AppTheme.textSecondary)),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                const Text('合计 ',
                    style:
                        TextStyle(color: AppTheme.textSecondary, fontSize: 13)),
                Text(_money(_totalCents - _promoDiscount),
                    style: TextStyle(
                        color: AppTheme.primaryLight,
                        fontSize: 22,
                        fontWeight: FontWeight.w800)),
              ],
            ),
            if (_promoDiscount > 0) ...[
              const SizedBox(height: 2),
              Text('原价 ${_money(_totalCents)}，已减 ${_money(_promoDiscount)}',
                  style: const TextStyle(
                      fontSize: 12, color: AppTheme.textMuted)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(
          onPressed: () => Navigator.pop(context, {
            'options': _selected.map((k, v) => MapEntry('$k', v is Set ? v.toList() : v)),
            'country': _pickValue('国家'),
            'bandwidth': _pickValue('带宽'),
            'promo_code': _promoCode,
          }),
          child: const Text('下单'),
        ),
      ],
    );
  }

  Widget _buildOption(Map o) {
    final name = o['name'] as String? ?? '';
    final choices = (o['choices'] as List?) ?? [];
    final id = (o['id'] as num).toInt();
    final isMulti = o['type'] == 'multiselect';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(isMulti ? '$name（可多选，多国家叠加收费）' : name,
            style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final c in choices)
              Builder(builder: (_) {
                final priceCents = (c['price_cents'] as num?)?.toInt() ?? 0;
                return ChoiceChip(
                  label: Text(priceCents > 0
                      ? '${c['label']} +${_money(priceCents)}'
                      : '${c['label']}'),
                  selected: isMulti
                      ? ((_selected[id] as Set<String>?) ?? {}).contains(c['value'])
                      : _selected[id] == c['value'],
                  onSelected: (_) {
                    setState(() {
                      if (isMulti) {
                        final s = (_selected[id] as Set<String>?) ?? <String>{};
                        final v = c['value'] as String;
                        if (s.contains(v)) {
                          s.remove(v);
                        } else {
                          s.add(v);
                        }
                        _selected[id] = s;
                      } else {
                        _selected[id] = c['value'] as String;
                      }
                    });
                  },
                );
              }),
          ],
        ),
      ],
    );
  }
}

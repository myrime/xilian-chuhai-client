import 'dart:async';

import 'package:flutter/material.dart';

import '../api_client.dart';
import '../flag_util.dart';
import '../page_bus.dart';
import '../pay_dialog.dart';
import '../proxy_service.dart';
import '../theme.dart';

/// 加速页（首页）：连接开关 + 节点信息 + 业务场景 + 实时速率 + 当前套餐 + 合规
class OverviewPage extends StatefulWidget {
  const OverviewPage({super.key});

  @override
  State<OverviewPage> createState() => _OverviewPageState();
}

class _OverviewPageState extends State<OverviewPage> {
  Map<String, dynamic>? _data;
  Map<String, dynamic>? _traffic;
  bool _loading = true;
  String? _error;
  bool _connecting = false;

  // 实时速率
  Timer? _timer;
  int _upSpeed = 0;
  int _downSpeed = 0;
  int _connCount = 0;
  int _lastUpTotal = -1;
  int _lastDownTotal = -1;

  // 节点信息
  String _nodeName = '';
  int _nodeDelay = 0;

  // 业务场景：获客(rule=国内直连) / 直播(live=国内也走代理，rule 配置修改)
  String _scene = 'rule';

  @override
  void initState() {
    super.initState();
    // ★ 从全局真源恢复业务场景：页面切走重建后 _scene 局部状态会丢，
    //   但 ProxyService.scene（单例）与 AppTheme.liveNotifier（全局主题色）都保留，
    //   这里恢复 _scene，避免「按钮回到获客、颜色还是直播」的脱节。
    _scene = ProxyService.instance.scene;
    PageBus.register(AppPage.accel, () => _load(silent: true));
    _load();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  @override
  void dispose() {
    _timer?.cancel();
    PageBus.unregister(AppPage.accel);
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
      final d = await ApiClient.instance.overview();
      if (!mounted) return;
      setState(() {
        _data = d;
        _loading = false;
      });
      if (ProxyService.instance.connected) await _refreshNode();
      _loadTraffic();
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

  /// 拉流量数据（「当前套餐」卡进度条用），失败不阻断整页
  Future<void> _loadTraffic() async {
    try {
      final t = await ApiClient.instance.traffic();
      if (!mounted) return;
      setState(() => _traffic = t);
    } catch (_) {}
  }

  Future<void> _tick() async {
    if (!ProxyService.instance.connected) return;
    try {
      final t = await ProxyService.instance.traffic();
      // 用累计值差分算每秒速率（稳定）
      final upTotal = (t['upTotal'] as num?)?.toInt() ?? 0;
      final downTotal = (t['downTotal'] as num?)?.toInt() ?? 0;
      if (_lastUpTotal >= 0) {
        _upSpeed = (upTotal - _lastUpTotal).clamp(0, 1 << 40);
        _downSpeed = (downTotal - _lastDownTotal).clamp(0, 1 << 40);
      }
      _lastUpTotal = upTotal;
      _lastDownTotal = downTotal;
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _refreshNode() async {
    // ★ 首次连接竞态（实测）：内核启动初期 proxy-providers 未加载完成，
    //   out 组里是内置占位节点 'COMPATIBLE'（约 1 秒后才替换为真实节点）。
    //   立即读取会把占位名当节点显示（countryNameOf 兜底正则取出 "CO"，
    //   无国旗无国家名）。这里轮询等待真实节点出现（最多 8 秒）。
    String now = '';
    Map? info;
    final deadline = DateTime.now().add(const Duration(seconds: 8));
    while (mounted &&
        ProxyService.instance.connected &&
        DateTime.now().isBefore(deadline)) {
      try {
        final data = await ProxyService.instance.proxies();
        final proxies = (data['proxies'] as Map?) ?? {};
        // ★ 落地节点在「out」组（二级 Landing），不是 SD-WAN
        final out = proxies['out'] as Map?;
        now = out?['now'] as String? ?? '';
        if (now.isNotEmpty && !isPlaceholderNode(now)) {
          info = proxies[now] as Map?;
          break;
        }
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 400));
    }
    if (!mounted) return;
    if (now.isEmpty || isPlaceholderNode(now)) {
      // 真实节点还没出现：不显示占位文本，清空旧状态
      setState(() {
        _nodeName = '';
        _nodeDelay = 0;
      });
      return;
    }
    final history = (info?['history'] as List?) ?? [];
    var delay = 0;
    if (history.isNotEmpty) {
      final raw = ((history.last as Map)['delay'] as num?)?.toInt() ?? 0;
      // ★ 统一口径：history 是完整往返 RTT，÷2 取单向感知
      delay = raw > 0 ? (raw / 2).round() : 0;
    }
    if (!mounted) return;
    setState(() {
      _nodeName = now;
      _nodeDelay = delay;
      _connCount = 0; // 由 monitor 页单独维护
    });
  }

  /// ★ 在线设备显示值 = 原始值减半（向上取整）：链式代理（一级中转+二级
  ///   落地）让每台真实设备占 2 条记录，减半显示以隐藏该实现细节，
  ///   避免客户误会（老大 2026-12-24 定案）。
  static int _halveDeviceCount(dynamic v) {
    final n = (v is num) ? v.toInt() : 0;
    return (n + 1) ~/ 2;
  }

  Future<void> _toggleConnect() async {
    if (_connecting) return;
    setState(() => _connecting = true);
    try {
      if (ProxyService.instance.connected) {
        await ProxyService.instance.disconnect();
        setState(() {
          _nodeName = '';
          _nodeDelay = 0;
        });
      } else {
        await ProxyService.instance.connect();
        await _refreshNode();
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(appSnackBar(
            ProxyService.instance.connected ? '已连接代理' : '已断开代理'));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(appSnackBar('连接失败：$e'));
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _switchScene(String scene) async {
    if (scene == _scene) return;
    // ★ 直播 = rule 配置修改（国内也走代理），非 global；直接切换，主题蓝↔橘黄
    setState(() => _connecting = true);
    try {
      await ProxyService.instance.switchScene(scene);
      setState(() {
        _scene = scene;
        AppTheme.liveNotifier.value = scene == 'live';
      });
      await _refreshNode();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(appSnackBar('切换失败：$e'));
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  String _tierLabel(String? t) {
    const m = {'basic': '基础版', 'standard': '标准版', 'pro': '专业版', 'elite': '旗舰版'};
    return m[t] ?? (t ?? '未订阅');
  }

  String _fmtSpeed(int bytes) {
    if (bytes < 1024) return '$bytes B/s';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB/s';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB/s';
  }

  /// 续费：对当前订阅套餐再下一单并走支付（后端顺延到期时间）
  Future<void> _renew(Map sub) async {
    final planId = (sub['plan_id'] as num?)?.toInt() ?? 0;
    if (planId <= 0) {
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnackBar('未找到当前套餐，请到「我的套餐」续费'));
      return;
    }
    final tier = _tierLabel(sub['tier'] as String?);
    // ★ 续费确认弹窗：含优惠码输入（下单时后端算折扣）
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

    final user = (_data?['user'] as Map?) ?? const {};
    final sub = _data?['subscription'] as Map?;
    final pendingProvision = _data?['pending_provision'] == true;
    final devices = (_data?['devices'] as Map?) ?? const {};
    final whitelist = (_data?['whitelist'] as Map?) ?? const {};
    final cpeSubs = (_data?['cpe_subscriptions'] as List?) ?? const [];
    final connected = ProxyService.instance.connected;

    final isWide = MediaQuery.of(context).size.width > 920;

    return RefreshIndicator(
      onRefresh: _load,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: isWide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _connectCard(connected, sub, pendingProvision),
                  const SizedBox(width: 14),
                  Expanded(child: _middleColumn(user, connected)),
                  const SizedBox(width: 14),
                  SizedBox(
                    width: 270,
                    child: _rightColumn(user, sub, devices, whitelist, pendingProvision, cpeSubs),
                  ),
                ],
              )
            : Column(
                children: [
                  _connectCard(connected, sub, pendingProvision),
                  const SizedBox(height: 14),
                  _middleColumn(user, connected),
                  const SizedBox(height: 14),
                  _rightColumn(user, sub, devices, whitelist, pendingProvision, cpeSubs),
                ],
              ),
      ),
    );
  }

  // ── 左列：连接开关 ──────────────────────────────────────────
  Widget _connectCard(bool connected, Map? sub, bool pendingProvision) {
    final hasSub = sub != null;
    final bw = (sub?['bandwidth'] as String?)?.isNotEmpty == true
        ? sub!['bandwidth']
        : '10M';
    return SizedBox(
      width: 230,
      child: DarkCard(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            // 大电源按钮
            InkWell(
              onTap: hasSub && !_connecting ? _toggleConnect : null,
              borderRadius: BorderRadius.circular(60),
              child: Container(
                width: 110,
                height: 110,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFF16161A),
                  border: Border.all(
                    color: connected ? AppTheme.success : AppTheme.primaryLight,
                    width: 3,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: (connected ? AppTheme.success : AppTheme.primary)
                          .withValues(alpha: 0.35),
                      blurRadius: 20,
                    ),
                  ],
                ),
                child: _connecting
                    ? const Center(
                        child: SizedBox(
                          width: 30,
                          height: 30,
                          child: CircularProgressIndicator(strokeWidth: 3),
                        ),
                      )
                    : Icon(
                        Icons.power_settings_new,
                        size: 40,
                        color:
                            connected ? AppTheme.success : AppTheme.primaryLight,
                      ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              hasSub
                  ? (connected ? '已连接' : '点击连接')
                  : (pendingProvision ? '待开通' : '尚未订阅'),
              style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Colors.white),
            ),
            const SizedBox(height: 4),
            Text(
              hasSub
                  ? '专线 $bw'
                  : (pendingProvision ? '订单已提交，正在为您开通' : '请先购买套餐'),
              style: const TextStyle(
                  fontSize: 12, color: AppTheme.textSecondary),
            ),
            // 节点信息
            if (connected && _nodeName.isNotEmpty) ...[
              const SizedBox(height: 16),
              const Divider(height: 1),
              const SizedBox(height: 14),
              Row(
                children: [
                  if (flagEmojiOf(_nodeName).isNotEmpty) ...[
                    flagBadge(_nodeName, fontSize: 20),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: Text(countryNameOf(_nodeName),
                        style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: Colors.white)),
                  ),
                  if (_nodeDelay > 0)
                    Text('${_nodeDelay} ms',
                        style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.success)),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  // ── 中列 ────────────────────────────────────────────────────
  Widget _middleColumn(Map user, bool connected) {
    return Column(
      children: [
        // 业务场景
        DarkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('业务场景',
                  style: TextStyle(fontSize: 13, color: AppTheme.textSecondary)),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _sceneBtn('rule', '获客'),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _sceneBtn('live', '直播'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                _scene == 'rule'
                    ? '获客：国内站点直连，海外站点走代理出口'
                    : '直播：国内站点同样走代理出口，适合推流与多账号运营',
                style: const TextStyle(
                    fontSize: 11, color: AppTheme.textMuted),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        // 实时速率
        DarkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text('实时速率',
                      style: TextStyle(
                          fontSize: 13, color: AppTheme.textSecondary)),
                  const Spacer(),
                  Text('↑ ${_fmtSpeed(_upSpeed)}  ↓ ${_fmtSpeed(_downSpeed)}',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.primaryLight)),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                      child: _miniStat('上行', _fmtSpeed(_upSpeed),
                          Icons.arrow_upward, AppTheme.primaryLight)),
                  const SizedBox(width: 10),
                  Expanded(
                      child: _miniStat('下行', _fmtSpeed(_downSpeed),
                          Icons.arrow_downward, AppTheme.success)),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        // 账号信息
        DarkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _kv('账号', user['username'] ?? '—'),
              _kv('实名状态',
                  user['realname_status'] == 'passed' ? '已认证' : '未实名'),
              _kv('连接状态', connected ? '已连接' : '未连接'),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sceneBtn(String mode, String label) {
    final selected = _scene == mode;
    return InkWell(
      onTap: () => _switchScene(mode),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: selected ? AppTheme.primary : const Color(0xFF2A2A2E),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(label,
            textAlign: TextAlign.center,
            style: TextStyle(
                color: selected ? Colors.white : AppTheme.textMuted,
                fontSize: 14)),
      ),
    );
  }

  Widget _miniStat(String label, String value, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF16161A),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 6),
              Text(label,
                  style: const TextStyle(
                      fontSize: 11, color: AppTheme.textSecondary)),
            ],
          ),
          const SizedBox(height: 6),
          Text(value,
              style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Colors.white)),
        ],
      ),
    );
  }

  // ── 右列 ────────────────────────────────────────────────────
  Widget _rightColumn(Map user, Map? sub, Map devices, Map whitelist, bool pendingProvision, List cpeSubs) {
    return Column(
      children: [
        // 当前套餐
        DarkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('当前套餐',
                  style: TextStyle(fontSize: 13, color: AppTheme.textSecondary)),
              const SizedBox(height: 8),
              Text(
                sub == null
                    ? (pendingProvision ? '待开通' : '未订阅')
                    : ((sub['plan_name'] as String?)?.isNotEmpty == true
                        ? sub['plan_name'] as String
                        : _tierLabel(sub['tier'] as String?)),
                style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: Colors.white),
              ),
              if (sub != null) ...[
                const SizedBox(height: 4),
                Text(
                  '${(sub['bandwidth'] as String?)?.isNotEmpty == true ? sub['bandwidth'] : '10M'} · 独享出口',
                  style: const TextStyle(
                      fontSize: 12, color: AppTheme.textSecondary),
                ),
                const SizedBox(height: 12),
                // 流量进度条（本月已用 / 总量）
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: _trafficUsedPct(),
                    minHeight: 6,
                    backgroundColor: const Color(0xFF2A2A2E),
                    color: AppTheme.primary,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text(
                        '剩余流量 ${_trafficQuota() > 0 ? _fmtGb(_trafficRemaining()) : '不限量'}',
                        style: const TextStyle(
                            fontSize: 11, color: AppTheme.textSecondary)),
                    const Spacer(),
                    Text(
                      '${sub['expires_at'] ?? '—'} 到期',
                      style: const TextStyle(
                          fontSize: 11, color: AppTheme.textMuted),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        onPressed: () => _renew(sub),
                        style: FilledButton.styleFrom(
                            padding:
                                const EdgeInsets.symmetric(vertical: 8)),
                        child: const Text('续费', style: TextStyle(fontSize: 13)),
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
                            padding:
                                const EdgeInsets.symmetric(vertical: 8)),
                        child: const Text('升级带宽',
                            style: TextStyle(fontSize: 13)),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        // CPE 设备（App 端只显示「编号 + 到期时间」，完整信息走 Web）
        if (cpeSubs.isNotEmpty) ...[
          DarkCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('CPE 设备',
                    style: TextStyle(
                        fontSize: 13, color: AppTheme.textSecondary)),
                const SizedBox(height: 8),
                for (final d in cpeSubs)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${d['device_no'] ?? '—'}',
                            style: const TextStyle(
                                fontSize: 13, color: Colors.white),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Text(
                          '${d['expires_at'] ?? '—'} 到期',
                          style: const TextStyle(
                              fontSize: 11, color: AppTheme.textMuted),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],
        // 合规列表
        DarkCard(
          child: Column(
            children: [
              _listRow(Icons.verified_user, '实名状态',
                  user['realname_status'] == 'passed' ? '已认证' : '待认证',
                  iconColor: AppTheme.success),
              const Divider(height: 20),
              _listRow(Icons.rule, '白名单放行', '${whitelist['active'] ?? 0} 条',
                  iconColor: AppTheme.primary),
              const Divider(height: 20),
              _listRow(Icons.schedule, '访问留痕', '留存 180 天',
                  iconColor: AppTheme.purple),
              const Divider(height: 20),
              _listRow(Icons.devices, '在线设备',
                  '${_halveDeviceCount(devices['active'])}/${_halveDeviceCount(devices['total'])}',
                  iconColor: AppTheme.warn),
            ],
          ),
        ),
      ],
    );
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            SizedBox(
                width: 76,
                child: Text(k,
                    style: const TextStyle(
                        fontSize: 13, color: AppTheme.textSecondary))),
            Expanded(
                child: Text(v,
                    style: const TextStyle(fontSize: 13, color: Colors.white))),
          ],
        ),
      );

  Widget _listRow(IconData icon, String title, String value,
      {Color? iconColor, Color? trailingColor}) {
    return Row(
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: const Color(0xFF16161A),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, size: 18, color: iconColor ?? AppTheme.primaryLight),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(title,
              style: const TextStyle(fontSize: 13, color: Colors.white)),
        ),
        Text(value,
            style: TextStyle(
                fontSize: 12,
                color: trailingColor ?? AppTheme.textSecondary)),
      ],
    );
  }

  // ── 流量进度（「当前套餐」卡）：本月已用 / 总量 ──────────────
  num _trafficQuota() => (_traffic?['quota'] as num?) ?? 0;

  num _trafficTotal() => (_traffic?['total'] as num?) ?? 0;

  double _trafficUsedPct() {
    final q = _trafficQuota();
    if (q <= 0) return 0.0;
    return (_trafficTotal() / q).toDouble().clamp(0.0, 1.0);
  }

  num _trafficRemaining() {
    final q = _trafficQuota();
    if (q <= 0) return 0;
    return (q - _trafficTotal()).clamp(0, q);
  }

  String _fmtGb(dynamic bytes) {
    final b = (bytes is num) ? bytes.toDouble() : 0.0;
    if (b >= 1024 * 1024 * 1024 * 1024) {
      return '${(b / 1024 / 1024 / 1024 / 1024).toStringAsFixed(2)} TB';
    }
    return '${(b / 1024 / 1024 / 1024).toStringAsFixed(1)} GB';
  }
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api_client.dart';
import '../flag_util.dart';
import '../page_bus.dart';
import '../proxy_service.dart';
import '../theme.dart';

/// 出站线路页：国家/节点列表 + 延迟测试 + 出站 IP + 切换节点
class LinesPage extends StatefulWidget {
  const LinesPage({super.key});

  @override
  State<LinesPage> createState() => _LinesPageState();
}

class _Line {
  final String name;
  int delay;
  bool selected;
  bool testing;
  _Line(this.name, {this.delay = 0, this.selected = false, this.testing = false});
}

class _LinesPageState extends State<LinesPage> {
  List<_Line> _lines = [];
  bool _loading = true;
  bool _connected = false;
  String? _outboundIp;
  bool _testingAll = false;
  String _currentNode = '';
  int _emptyRetries = 0; // 首连 provider 未就绪导致空列表时的重试计数

  @override
  void initState() {
    super.initState();
    PageBus.register(AppPage.lines, () => _load(silent: true));
    _load();
  }

  @override
  void dispose() {
    PageBus.unregister(AppPage.lines);
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    setState(() {
      if (!silent) _loading = true;
      _connected = ProxyService.instance.connected;
    });
    try {
      if (ProxyService.instance.connected) {
        final data = await ProxyService.instance.proxies();
        final proxies = (data['proxies'] as Map?) ?? {};
        // ★ 用户可切换的落地节点在「out」组（二级 Landing），不是 SD-WAN
        final out = proxies['out'] as Map?;
        final all = (out?['all'] as List?)?.cast<String>() ?? [];
        final now = out?['now'] as String? ?? '';
        _currentNode = (now.isEmpty || isPlaceholderNode(now)) ? '' : now;

        final lines = <_Line>[];
        for (final name in all) {
          // ★ 跳过 mihomo 占位节点（provider 未加载完成时的 'COMPATIBLE'）
          if (isPlaceholderNode(name)) continue;
          final info = proxies[name] as Map?;
          final type = info?['type'] as String? ?? '';
          // 跳过策略组本身，只保留真实节点
          if (type == 'Selector' ||
              type == 'URLTest' ||
              type == 'Fallback' ||
              type == 'LoadBalance') {
            continue;
          }
          final history = (info?['history'] as List?) ?? [];
          var delay = 0;
          if (history.isNotEmpty) {
            final last = history.last as Map;
            final raw = (last['delay'] as num?)?.toInt() ?? 0;
            // ★ 统一口径：history 与 /delay 接口都是「完整往返 RTT」，这里也 ÷2 取单向感知
            delay = raw > 0 ? (raw / 2).round() : 0;
          }
          lines.add(_Line(name,
              delay: delay, selected: name == now || name == _currentNode));
        }
        _lines = lines;
        // ★ 首次连接竞态：provider 未加载完成时列表可能为空，延迟重试（最多 2 次）
        if (lines.isEmpty && ProxyService.instance.connected && _emptyRetries < 2) {
          _emptyRetries++;
          Future.delayed(const Duration(milliseconds: 1500), () {
            if (mounted) _load();
          });
        } else if (lines.isNotEmpty) {
          _emptyRetries = 0;
        }
        _outboundIp = await ProxyService.instance.outboundIp();
      } else {
        _lines = [];
        _outboundIp = null;
      }
    } catch (e) {
      // 未连接或无内核时静默
    } finally {
      if (mounted && !silent) setState(() => _loading = false);
    }
  }

  Future<void> _testOne(_Line line) async {
    if (line.testing) return;
    setState(() => line.testing = true);
    // ★ 单节点测速：一次只测一个节点。避免 /group/delay 并发测整组，
    //   多节点时并发请求挤在同一个一级中转抢带宽，导致每个节点延迟被抬高 2~3 倍。
    var d = await ProxyService.instance.testDelay(line.name);
    if (d <= 0) {
      // 单测失败（provider 动态节点 /proxies/{name}/delay 可能 404）→ 回退测整组单取
      final delays = await ProxyService.instance.testGroupDelay('out');
      d = delays[line.name] ?? 0;
    }
    if (!mounted) return;
    setState(() {
      if (d > 0) line.delay = d;
      line.testing = false;
    });
  }

  Future<void> _testAll() async {
    if (_testingAll) return;
    setState(() => _testingAll = true);
    // ★ 单节点测当前正在使用的节点
    var d = await ProxyService.instance.testDelay(_currentNode);
    if (d <= 0) {
      final delays = await ProxyService.instance.testGroupDelay('out');
      d = delays[_currentNode] ?? 0;
    }
    if (!mounted) return;
    setState(() {
      if (d > 0) {
        for (final line in _lines) {
          if (line.name == _currentNode) line.delay = d;
        }
      }
      _testingAll = false;
    });
  }

  Future<void> _select(_Line line) async {
    if (!_connected) return;
    try {
      await ProxyService.instance.switchNode('out', line.name);
      // ★ 切换节点后自动断开所有现有连接，让它们重连走新节点（获客/直播同一逻辑）
      await ProxyService.instance.closeAllConnections();
      if (!mounted) return;
      setState(() {
        _currentNode = line.name;
        for (final l in _lines) {
          l.selected = l.name == line.name;
        }
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnackBar('已切换线路：${line.name}，现有连接已刷新'));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(appSnackBar('切换失败：$e'));
      }
    }
  }

  /// 套餐更新：强制刷新订阅配置
  Future<void> _refreshPlan() async {
    try {
      await ApiClient.instance.subscription(refresh: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnackBar('套餐信息已刷新'));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnackBar('刷新失败：$e'));
    }
  }

  /// 新增国家：引导到白名单申请
  void _requestCountry() {
    ScaffoldMessenger.of(context)
        .showSnackBar(appSnackBar('多节点套餐可到「合规 → 申请白名单」开通新国家'));
  }

  /// 导出线路清单：复制到剪贴板
  Future<void> _exportLines() async {
    if (_lines.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnackBar('暂无线线路数据'));
      return;
    }
    final buf = StringBuffer();
    for (final l in _lines) {
      buf.writeln(
          '${flagEmojiOf(l.name)} ${countryNameOf(l.name)} | ${l.delay > 0 ? "${l.delay} ms" : "—"}${l.selected ? " | 当前" : ""}');
    }
    await Clipboard.setData(ClipboardData(text: buf.toString()));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(appSnackBar('线路清单已复制到剪贴板'));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: _mainList(),
    );
  }

  Widget _mainList() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 标题
          Row(
            children: [
              Icon(Icons.public, color: AppTheme.primaryLight, size: 22),
              const SizedBox(width: 8),
              const Text('出站线路',
                  style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: Colors.white)),
              const SizedBox(width: 10),
              const Text('仅显示国家与延迟',
                  style:
                      TextStyle(fontSize: 12, color: AppTheme.textSecondary)),
              const Spacer(),
              // 出站 IP 徽章
              if (_outboundIp != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.public,
                          size: 14, color: AppTheme.primaryLight),
                      const SizedBox(width: 6),
                      Text('出站 $ipLabel',
                          style: TextStyle(
                              fontSize: 12, color: AppTheme.primaryLight)),
                      const SizedBox(width: 6),
                      Text(_outboundIp!,
                          style: const TextStyle(
                              fontSize: 12,
                              color: Colors.white,
                              fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: '刷新',
                onPressed: _load,
                icon: const Icon(Icons.refresh, color: AppTheme.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 18),

          if (_loading)
            const Center(
                child: Padding(
                    padding: EdgeInsets.all(40),
                    child: CircularProgressIndicator()))
          else if (!_connected)
            _emptyHint()
          else ...[
            // 节点列表
            DarkCard(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  for (var i = 0; i < _lines.length; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    _lineTile(_lines[i]),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
            // 功能卡片
            DarkCard(
              child: Column(
                children: [
                  _funcTile(
                    Icons.speed,
                    AppTheme.primary,
                    '测当前节点',
                    '仅测正在使用的线路延迟',
                    onTap: _testAll,
                    trailing: _testingAll
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : null,
                  ),
                  const Divider(height: 1),
                  _funcTile(Icons.sync, AppTheme.purple, '套餐更新',
                      '每 4 小时自动比对，也可手动刷新', onTap: _refreshPlan),
                  const Divider(height: 1),
                  _funcTile(Icons.add_circle_outline, AppTheme.textMuted,
                      '新增国家', '多节点套餐可申请开通', onTap: _requestCountry),
                  const Divider(height: 1),
                  _funcTile(Icons.download, AppTheme.textMuted, '导出线路清单',
                      '排查问题用', onTap: _exportLines),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  String get ipLabel => 'IP';

  Widget _lineTile(_Line line) {
    return InkWell(
      onTap: () => _select(line),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            // 国旗（Windows 用代码徽章，其它平台用 emoji）
            if (flagEmojiOf(line.name).isNotEmpty) ...[
              flagBadge(line.name, fontSize: 22),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(countryNameOf(line.name),
                      style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: Colors.white)),
                  const SizedBox(height: 2),
                  Text('独享出口${line.delay > 0 ? ' · ${line.delay} ms' : ''}',
                      style: const TextStyle(
                          fontSize: 12, color: AppTheme.textSecondary)),
                ],
              ),
            ),
            // 延迟数值
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: _delayColor(line.delay).withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                line.testing
                    ? '测速中…'
                    : (line.delay > 0 ? '${line.delay} ms' : '—'),
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _delayColor(line.delay)),
              ),
            ),
            const SizedBox(width: 8),
            // 测速按钮
            InkWell(
              onTap: () => _testOne(line),
              borderRadius: BorderRadius.circular(6),
              child: Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: line.testing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(Icons.speed,
                        size: 14, color: AppTheme.primaryLight),
              ),
            ),
            const SizedBox(width: 8),
            // 选中标记
            if (line.selected)
              Icon(Icons.check_circle,
                  color: AppTheme.primaryLight, size: 18)
            else
              const Icon(Icons.chevron_right,
                  color: AppTheme.textMuted, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _funcTile(IconData icon, Color color, String title, String sub,
      {VoidCallback? onTap, Widget? trailing}) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(icon, size: 18, color: color),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: Colors.white)),
                  const SizedBox(height: 1),
                  Text(sub,
                      style: const TextStyle(
                          fontSize: 12, color: AppTheme.textSecondary)),
                ],
              ),
            ),
            trailing ??
                const Icon(Icons.chevron_right,
                    color: AppTheme.textMuted, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _emptyHint() {
    return const Padding(
      padding: EdgeInsets.only(top: 60),
      child: Center(
        child: Column(
          children: [
            Icon(Icons.power_settings_new, size: 48, color: AppTheme.textMuted),
            SizedBox(height: 12),
            Text('请先连接代理，再查看线路',
                style: TextStyle(fontSize: 15, color: AppTheme.textSecondary)),
          ],
        ),
      ),
    );
  }

  /// 延迟颜色分级：≤300ms 绿色（正常），>300ms 红色（异常），与 OpenClash 一致
  Color _delayColor(int delay) {
    if (delay <= 0) return AppTheme.textMuted;
    if (delay <= 300) return AppTheme.success;
    return AppTheme.danger;
  }
}

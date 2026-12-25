import 'package:flutter/material.dart';

import '../api_client.dart';
import '../page_bus.dart';
import '../proxy_service.dart';
import '../theme.dart';
import 'compliance_page.dart';
import 'lines_page.dart';
import 'login_page.dart';
import 'monitor_page.dart';
import 'overview_page.dart';
import 'plans_page.dart';
import 'profile_page.dart';

/// 主框架：左侧竖向导航栏 + 中间内容区 + 底部胶囊 Tab（对齐 UI 效果图）
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  AppPage _page = AppPage.accel;
  int _tab = 0;
  // ★ 保活开关：页面首次创建后 State 常驻（IndexedStack），切 Tab 零等待
  final List<bool> _seen = List.filled(AppPage.values.length, false);

  @override
  void initState() {
    super.initState();
    // 监听业务场景切换（获客蓝 ↔ 直播橘黄），触发侧边栏/底部 Tab 重建变色
    AppTheme.liveNotifier.addListener(_onThemeChanged);
    _seen[AppPage.accel.index] = true; // 加速为初始页，常驻保活
  }

  @override
  void dispose() {
    AppTheme.liveNotifier.removeListener(_onThemeChanged);
    super.dispose();
  }

  void _onThemeChanged() {
    if (mounted) setState(() {});
  }

  int _tabFor(AppPage p) {
    switch (p) {
      case AppPage.accel:
      case AppPage.lines:
      case AppPage.monitor:
        return 0;
      case AppPage.plans:
      case AppPage.orders:
        return 1;
      case AppPage.compliance:
        return 2;
      case AppPage.profile:
        return 3;
    }
  }

  void _go(AppPage p) {
    final wasSeen = _seen[p.index];
    setState(() {
      _seen[p.index] = true;
      _page = p;
      _tab = _tabFor(p);
    });
    // ★ 已保活页面重入时静默后台刷新（界面保留旧数据，不弹全屏 spinner）；
    //   首访页面自己的 initState 做全量加载，不在此重复触发。
    if (wasSeen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => PageBus.visit(p));
    }
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.of(context).size.width > 920;
    return Scaffold(
      body: SafeArea(
        child: Row(
          children: [
            if (isWide) _sidebar(),
            Expanded(child: _content()),
          ],
        ),
      ),
      bottomNavigationBar: _bottomBar(),
    );
  }

  // ── 左侧竖向导航栏 ─────────────────────────────────────────
  Widget _sidebar() {
    return Container(
      width: 200,
      margin: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 14),
            child: Row(
              children: [
                Image.asset('assets/logo.png', width: 26, height: 26),
                const SizedBox(width: 8),
                const Text('犀联出海',
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: Colors.white)),
              ],
            ),
          ),
          const Divider(height: 1),
          const SizedBox(height: 8),
          _navItem(AppPage.accel, Icons.bolt, '加速'),
          _navItem(AppPage.lines, Icons.public, '出站线路'),
          _navItem(AppPage.monitor, Icons.speed, '实时监测'),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Text('服务',
                style: TextStyle(fontSize: 11, color: AppTheme.textMuted)),
          ),
          _navItem(AppPage.plans, Icons.widgets, '我的套餐'),
          _navItem(AppPage.orders, Icons.receipt_long, '订单记录'),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 14,
                  backgroundColor: AppTheme.primary.withValues(alpha: 0.2),
                  child: Text(
                    (ApiClient.instance.username ?? '客').substring(0, 1),
                    style: TextStyle(
                        fontSize: 13, color: AppTheme.primaryLight),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    ApiClient.instance.username ?? '未登录',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 12, color: AppTheme.textSecondary),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: _logout,
                  icon: const Icon(Icons.logout,
                      size: 16, color: AppTheme.textMuted),
                  tooltip: '退出登录',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _navItem(AppPage page, IconData icon, String label) {
    final selected = _page == page;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: InkWell(
        onTap: () => _go(page),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? AppTheme.primary.withValues(alpha: 0.18) : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(icon,
                  size: 18,
                  color: selected ? AppTheme.primaryLight : AppTheme.textMuted),
              const SizedBox(width: 10),
              Text(label,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight:
                          selected ? FontWeight.w600 : FontWeight.w400,
                      color:
                          selected ? Colors.white : AppTheme.textSecondary)),
            ],
          ),
        ),
      ),
    );
  }

  // ── 主内容区 ──────────────────────────────────────────────
  Widget _content() {
    // ★ IndexedStack 保活：访问过的页面常驻 mounted，切换零等待；
    //   未访问槽位用占位，不触发其 API 加载（懒加载，启动不被拖慢）。
    return IndexedStack(
      index: _page.index,
      children: [
        for (final p in AppPage.values)
          _seen[p.index] ? _buildPage(p) : const SizedBox.shrink(),
      ],
    );
  }

  Widget _buildPage(AppPage p) => switch (p) {
        AppPage.accel => const OverviewPage(),
        AppPage.lines => const LinesPage(),
        AppPage.monitor => const MonitorPage(),
        AppPage.plans => const PlansPage(),
        AppPage.orders => const OrdersPlaceholder(),
        AppPage.compliance => const CompliancePage(),
        AppPage.profile => const ProfilePage(),
      };

  // ── 底部胶囊 Tab ──────────────────────────────────────────
  Widget _bottomBar() {
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.card,
        border: Border(top: BorderSide(color: AppTheme.cardBorder)),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _tabItem(0, Icons.bolt, '加速', '出站国家与速率'),
            _tabItem(1, Icons.widgets, '套餐', '流量带宽与到期'),
            _tabItem(2, Icons.verified, '合规', '实名放行与留痕'),
            _tabItem(3, Icons.person, '我的', '账户与设置'),
          ],
        ),
      ),
    );
  }

  Widget _tabItem(int index, IconData icon, String label, String sub) {
    final selected = _tab == index;
    return InkWell(
      onTap: () => _go(switch (index) {
        0 => AppPage.accel,
        1 => AppPage.plans,
        2 => AppPage.compliance,
        _ => AppPage.profile,
      }),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? AppTheme.primary.withValues(alpha: 0.18) : null,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 20,
                color: selected ? AppTheme.primaryLight : AppTheme.textMuted),
            const SizedBox(height: 2),
            Text(label,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected ? Colors.white : AppTheme.textSecondary)),
            Text(sub,
                style: const TextStyle(fontSize: 9, color: AppTheme.textMuted)),
          ],
        ),
      ),
    );
  }

  Future<void> _logout() async {
    await ProxyService.instance.disconnect();
    await ApiClient.instance.logout();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const LoginPage()),
    );
  }
}

/// 订单记录占位页（后续接入订单列表）
class OrdersPlaceholder extends StatelessWidget {
  const OrdersPlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.receipt_long, size: 48, color: AppTheme.textMuted),
          SizedBox(height: 12),
          Text('订单记录',
              style: TextStyle(fontSize: 16, color: AppTheme.textSecondary)),
        ],
      ),
    );
  }
}

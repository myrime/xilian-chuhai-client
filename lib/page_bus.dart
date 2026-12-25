import 'package:flutter/foundation.dart';

/// 主框架页面枚举：底部 Tab 与左侧导航共用（索引即 IndexedStack 槽位）
enum AppPage { accel, lines, monitor, plans, orders, compliance, profile }

/// 页面保活刷新总线。
///
/// ★ 壳层用 IndexedStack 让「已访问过的页面」保活（切 Tab 零等待、不重建不转圈）；
///   每次切入已保活的页面时，壳层经 [PageBus.visit] 触发该页静默刷新
///   （stale-while-revalidate：界面保留旧数据，后台拉新，失败不打断）。
class PageBus {
  static final Map<AppPage, VoidCallback> _refreshers = {};

  static void register(AppPage p, VoidCallback fn) => _refreshers[p] = fn;

  static void unregister(AppPage p) => _refreshers.remove(p);

  /// 壳层切入页面后调用；仅当目标页已保活（已注册）时生效。
  /// 首访页面自己的 initState 会做全量加载，无需在此重复触发。
  static void visit(AppPage p) => _refreshers[p]?.call();
}
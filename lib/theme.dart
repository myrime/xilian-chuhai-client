import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

/// 犀联出海 · 深色科技风主题（对齐 UI 效果图）
class AppTheme {
  // 背景
  static const Color bg = Color(0xFF0A0A0C);

  // 卡片
  static const Color card = Color(0xFF1C1C20);
  static const Color cardBorder = Color(0x14FFFFFF); // rgba(255,255,255,0.08)

  // 品牌色：蓝 + 紫渐变
  // ★ 业务场景主题：获客=蓝 / 直播=橘黄（切换时动态切换，客户一眼区分状态）
  static final ValueNotifier<bool> liveNotifier = ValueNotifier<bool>(false);
  static bool get isLive => liveNotifier.value;
  static const Color _primaryRule = Color(0xFF3B82F6); // 获客·蓝
  static const Color _primaryLightRule = Color(0xFF4A9EFF);
  static const Color _primaryLive = Color(0xFFF97316); // 直播·橘黄
  static const Color _primaryLightLive = Color(0xFFFB923C); // 浅橘黄
  static Color get primary =>
      liveNotifier.value ? _primaryLive : _primaryRule;
  static Color get primaryLight =>
      liveNotifier.value ? _primaryLightLive : _primaryLightRule;
  static const Color purple = Color(0xFF8B5CF6);

  // 文字
  static const Color textPrimary = Colors.white;
  static const Color textSecondary = Color(0xFFA8AFB8); // 调亮，深色背景小字更清晰
  static const Color textMuted = Color(0xFF7D8490);

  // 状态色
  static const Color success = Color(0xFF22C55E);
  static const Color warn = Color(0xFFF59E0B);
  static const Color danger = Color(0xFFEF4444);

  static ThemeData dark() {
    final scheme = ColorScheme.dark(
      primary: primary,
      secondary: purple,
      surface: card,
      onPrimary: Colors.white,
      onSurface: textPrimary,
      onBackground: textPrimary,
      error: danger,
    );
    return ThemeData(
      useMaterial3: true,
      // ★ 显式指定微软雅黑，避免 Flutter Windows 中文 fallback 发虚模糊（已知 bug #63043）
      fontFamily: 'Microsoft YaHei',
      colorScheme: scheme,
      scaffoldBackgroundColor: bg,
      splashFactory: InkSparkle.splashFactory,
      appBarTheme: const AppBarTheme(
        backgroundColor: bg,
        elevation: 0,
        foregroundColor: textPrimary,
        centerTitle: false,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: card,
        elevation: 0,
        height: 64,
        indicatorColor: primary.withValues(alpha: 0.16),
        labelTextStyle: WidgetStatePropertyAll(
          TextStyle(fontSize: 12, color: textPrimary),
        ),
        iconTheme: WidgetStatePropertyAll(
          IconThemeData(color: textSecondary, size: 22),
        ),
      ),
      cardTheme: const CardThemeData(color: card, elevation: 0),
      dividerTheme: DividerThemeData(color: Colors.white.withValues(alpha: 0.06)),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primary,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: primaryLight,
          side: BorderSide(color: Colors.white.withValues(alpha: 0.15)),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0xFF16161A),
        hintStyle: const TextStyle(color: textMuted),
        labelStyle: const TextStyle(color: textSecondary),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: cardBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: cardBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: primaryLight),
        ),
      ),
    );
  }
}

/// 深色卡片容器（对齐效果图的玻璃拟态卡片）
class DarkCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;

  const DarkCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin = EdgeInsets.zero,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: margin,
      padding: padding,
      decoration: BoxDecoration(
        color: AppTheme.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.cardBorder),
      ),
      child: child,
    );
  }
}

/// 全局毛玻璃提示条（深色半透明 + 背景高斯模糊），替代默认白底 SnackBar
SnackBar appSnackBar(String message) {
  return SnackBar(
    backgroundColor: Colors.transparent,
    elevation: 0,
    behavior: SnackBarBehavior.floating,
    margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    content: ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          decoration: BoxDecoration(
            color: const Color(0xB31C1C20), // 深色半透明
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0x1AFFFFFF)),
          ),
          child: Text(message,
              style: const TextStyle(color: Colors.white, fontSize: 13)),
        ),
      ),
    ),
  );
}

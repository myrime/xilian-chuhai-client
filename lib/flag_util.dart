import 'package:country_flags/country_flags.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// 节点名 → 国旗/国家解析工具。
///
/// 节点名格式固定为「🇸🇬 SG Landing-SG 新加坡」——开头第一个 emoji 一定是国旗。
/// Windows 上 emoji 国旗（区域指示符）可能渲染不出来，故用 country_flags 包的
/// SVG 矢量国旗兜底；iOS/Android 可直接显示 emoji 国旗。

bool _isRegional(int r) => r >= 0x1F1E6 && r <= 0x1F1FF;

/// ★ mihomo 内置占位节点名：proxy-providers 尚未加载完成时，select 组
///   （use: provider + proxies: []）会临时塞入占位节点 'COMPATIBLE'
///   （实测内核启动后约 1 秒才被真实节点替换）。此时 countryNameOf 的
///   `^([A-Z]{2})` 兜底正则会取出无意义的 "CO"。UI 侧须过滤这类占位名。
const Set<String> _placeholderNodeNames = {'COMPATIBLE'};

/// 是否为 mihomo 占位节点名（provider 未加载完成时的临时产物）
bool isPlaceholderNode(String name) => _placeholderNodeNames.contains(name.trim());

/// 提取节点名开头的 emoji 国旗（一对区域指示符），没有则返回 ''。
String flagEmojiOf(String name) {
  final runes = name.runes.toList();
  if (runes.length >= 2 && _isRegional(runes[0]) && _isRegional(runes[1])) {
    return String.fromCharCodes(runes.sublist(0, 2));
  }
  return '';
}

/// emoji 国旗 → ISO 3166-1 alpha-2 国家代码（如 🇸🇬 → 'SG'），非法返回 ''。
String flagCodeOf(String name) {
  final emoji = flagEmojiOf(name);
  if (emoji.isEmpty) return '';
  final runes = emoji.runes.toList();
  if (runes.length != 2 || !_isRegional(runes[0]) || !_isRegional(runes[1])) {
    return '';
  }
  final a = String.fromCharCode(0x41 + (runes[0] - 0x1F1E6));
  final b = String.fromCharCode(0x41 + (runes[1] - 0x1F1E6));
  return a + b;
}

/// 去掉开头的国旗后，提取可读名称（中文国家名优先，其次英文缩写）。
String countryNameOf(String name) {
  final flag = flagEmojiOf(name);
  var s = flag.isNotEmpty ? name.substring(flag.length) : name;
  s = s.trim();
  final cn = RegExp(r'[\u4e00-\u9fa5]{2,}').firstMatch(s);
  if (cn != null) return cn.group(0)!;
  final m = RegExp(r'^([A-Z]{2})').firstMatch(s);
  if (m != null) return m.group(1)!;
  return s.isEmpty ? name : s;
}

/// Windows 不渲染 emoji 国旗 → 用 SVG 矢量国旗；iOS/Android 直接显示 emoji。
bool get useFlagCodeBadge => defaultTargetPlatform == TargetPlatform.windows;

/// 国旗展示控件：Windows 显示 SVG 矢量国旗，其它平台显示 emoji 国旗。
Widget flagBadge(String name, {double fontSize = 22}) {
  final code = flagCodeOf(name);
  if (code.isEmpty) return const SizedBox.shrink();
  if (!useFlagCodeBadge) {
    return Text(flagEmojiOf(name), style: TextStyle(fontSize: fontSize));
  }
  // Windows：country_flags 内置 SVG 国旗（不依赖 emoji 字体，也不依赖 flutter_svg）
  return CountryFlag.fromCountryCode(
    code,
    theme: const ImageTheme(
      width: 26,
      height: 19,
      shape: RoundedRectangle(4),
    ),
  );
}

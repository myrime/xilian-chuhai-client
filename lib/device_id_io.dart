import 'dart:io';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:win32_registry/win32_registry.dart';

/// 获取设备硬件指纹
///
/// Windows：用机器码 MachineGuid（同一台机器稳定不变，可准确识别「换设备」）。
/// 其他桌面/移动端：随机 ID 存本地（降级）。
Future<String> getDeviceId() async {
  if (Platform.isWindows) {
    final guid = _windowsMachineGuid();
    if (guid != null && guid.isNotEmpty) {
      return 'win-$guid';
    }
  }
  final sp = await SharedPreferences.getInstance();
  var id = sp.getString('device_id');
  if (id == null || id.isEmpty) {
    id = 'dev-${DateTime.now().millisecondsSinceEpoch}-${Random().nextInt(9999)}';
    await sp.setString('device_id', id);
  }
  return id;
}

String? _windowsMachineGuid() {
  try {
    final key = Registry.openPath(
      RegistryHive.localMachine,
      path: r'SOFTWARE\Microsoft\Cryptography',
    );
    final v = key.getValueAsString('MachineGuid');
    key.close();
    return v;
  } catch (_) {
    return null;
  }
}

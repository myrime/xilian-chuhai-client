import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// Web 降级：随机 ID 存本地（Web 拿不到 MachineGuid）
Future<String> getDeviceId() async {
  final sp = await SharedPreferences.getInstance();
  var id = sp.getString('device_id');
  if (id == null || id.isEmpty) {
    id = 'dev-${DateTime.now().millisecondsSinceEpoch}-${Random().nextInt(9999)}';
    await sp.setString('device_id', id);
  }
  return id;
}

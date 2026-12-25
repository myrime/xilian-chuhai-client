import 'device_id_io.dart' if (dart.library.html) 'device_id_web.dart' as impl;

/// 跨平台设备硬件指纹（Windows 用 MachineGuid，Web 降级随机 ID）
Future<String> getDeviceId() => impl.getDeviceId();

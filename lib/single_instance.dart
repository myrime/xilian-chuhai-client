import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

/// 单实例控制：同一时间只允许一个 App 实例运行。
///
/// 场景：客户联网后把 App 最小化到后台，再点快捷方式会启动第二个实例，
/// 导致「两个 App + 新实例显示未联网」。本模块用 Windows 命名互斥量检测，
/// 已有实例时激活其窗口（带回前台，仍显示已联网），调用方退出本实例。
class SingleInstance {
  SingleInstance._();

  static const String _mutexName = 'XilianApp_SingleInstance_Mutex';
  static const String _windowClass = 'FLUTTER_RUNNER_WIN32_WINDOW';
  static const String _windowTitle = 'xilian_app_client';

  static const int _errorAlreadyExists = 183;

  static int? _mutexHandle;

  static final DynamicLibrary _kernel32 =
      DynamicLibrary.open('kernel32.dll');
  static final int Function(Pointer<Void>, int, Pointer<Utf16>) _createMutexW =
      _kernel32.lookupFunction<
          IntPtr Function(Pointer<Void>, Int32, Pointer<Utf16>),
          int Function(Pointer<Void>, int, Pointer<Utf16>)>('CreateMutexW');

  /// 尝试获取单实例锁。
  /// 返回 true = 本实例是第一个（继续启动）；
  /// 返回 false = 已有实例（已激活其窗口，调用方应立即退出）。
  static bool tryAcquire() {
    final namePtr = _mutexName.toNativeUtf16();
    final handle = _createMutexW(nullptr, 1, namePtr);
    malloc.free(namePtr);

    if (GetLastError() == _errorAlreadyExists) {
      if (handle != 0) CloseHandle(handle);
      _activateExistingWindow();
      return false;
    }
    _mutexHandle = handle;
    return true;
  }

  /// 释放单实例锁（进程退出时 OS 自动清理；显式关闭更干净）
  static void release() {
    final h = _mutexHandle;
    if (h != null && h != 0) {
      CloseHandle(h);
      _mutexHandle = null;
    }
  }

  /// 找到已有实例的窗口并激活（最小化则恢复，再带到前台）
  static void _activateExistingWindow() {
    final cls = _windowClass.toNativeUtf16();
    final title = _windowTitle.toNativeUtf16();
    final hwnd = FindWindow(cls, title);
    malloc.free(cls);
    malloc.free(title);

    if (hwnd == 0) return;
    if (IsIconic(hwnd) != 0) {
      ShowWindow(hwnd, SW_RESTORE);
    } else {
      ShowWindow(hwnd, SW_SHOW);
    }
    SetForegroundWindow(hwnd);
  }
}

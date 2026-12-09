/// The few window moves the UI makes itself (user32 through dart:ffi; no window plugin needed).
///
/// The runner (windows/runner/main.cpp) makes the bar window frameless, on top and placed before its first frame;
/// this file hides it, shows it again on the monitor with the mouse, grows it to the result rows, and brings the
/// main window to the front. Calls that move or show the window are asynchronous (SWP_ASYNCWINDOWPOS,
/// ShowWindowAsync) so the UI thread never waits on the window's thread.
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io' show File, Platform, Process, ProcessStartMode;

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart' show SystemChannels;

import '../app/theme/glass.dart';

abstract class WindowControl {
  void hide();
  void showBar();
  void fitBar(int rows);
  void front();

  /// Dark or light title bar, Acrylic (or Mica) glass on or off. True when Windows took the glass.
  bool look({required bool dark, required bool glass, required int canvasRgb});

  /// Close the window, which ends this UI process (the engine keeps running).
  void close();

  /// This window's handle (0 in tests), as the owner of dialogs.
  int get handle;
}

/// Tests and non-Windows: does nothing.
class NoWindow implements WindowControl {
  const NoWindow();
  @override
  void hide() {}
  @override
  void showBar() {}
  @override
  void fitBar(int rows) {}
  @override
  void front() {}
  @override
  bool look({required bool dark, required bool glass, required int canvasRgb}) => false;
  @override
  void close() {}
  @override
  int get handle => 0;
}

/// Bar geometry in logical pixels (the 0.7.0 quick find bar had the same WIDTH, HEIGHT, ROW, MAX_ROWS).
abstract final class BarSize {
  static const radius = 44.0; // Keep in sync with the native popup region.
  /// 0.9.5: 840 wide, the list keeps its old 600 and the preview of the selected result takes the rest.
  static const width = 840;
  static const preview = 240;
  static const field = 52;
  static const row = 38;
  static const maxRows = 8;

  /// With results on show the window is at least this many rows tall, so the preview has room.
  static const previewRows = 5;

  /// Window height for [rows] result rows (one more pixel for the line above the list).
  static int height(int rows) => rows <= 0 ? field : field + 1 + rows.clamp(0, maxRows) * row;

  /// Top-left for a window of w x h in the work area: centered, a third of the way down (bar.place).
  static (int, int) place(int left, int top, int right, int bottom, int w, int h) =>
      (left + (right - left - w) ~/ 2, top + (bottom - top) ~/ 3 - h ~/ 2);
}

final class _POINT extends Struct {
  @Int32()
  external int x;
  @Int32()
  external int y;
}

final class _RECT extends Struct {
  @Int32()
  external int left;
  @Int32()
  external int top;
  @Int32()
  external int right;
  @Int32()
  external int bottom;
}

final class _MONITORINFO extends Struct {
  @Uint32()
  external int cbSize;
  external _RECT rcMonitor;
  external _RECT rcWork;
  @Uint32()
  external int dwFlags;
}

class Win32Window implements WindowControl {
  Win32Window._();

  Timer? _restoreGpuCache;
  Timer? _trimWorkingSet;

  static WindowControl create() => Platform.isWindows ? Win32Window._() : const NoWindow();

  static final _u32 = DynamicLibrary.open('user32.dll');
  static final _k32 = DynamicLibrary.open('kernel32.dll');
  static final _shcore = DynamicLibrary.open('shcore.dll');
  static final _findWindowEx = _u32
      .lookupFunction<
        IntPtr Function(IntPtr, IntPtr, Pointer<Utf16>, Pointer<Utf16>),
        int Function(int, int, Pointer<Utf16>, Pointer<Utf16>)
      >('FindWindowExW');
  static final _windowPid = _u32
      .lookupFunction<Uint32 Function(IntPtr, Pointer<Uint32>), int Function(int, Pointer<Uint32>)>(
        'GetWindowThreadProcessId',
      );
  static final _pid = _k32.lookupFunction<Uint32 Function(), int Function()>('GetCurrentProcessId');
  static final _showAsync = _u32.lookupFunction<Int32 Function(IntPtr, Int32), int Function(int, int)>(
    'ShowWindowAsync',
  );
  static final _setPos = _u32
      .lookupFunction<
        Int32 Function(IntPtr, IntPtr, Int32, Int32, Int32, Int32, Uint32),
        int Function(int, int, int, int, int, int, int)
      >('SetWindowPos');
  static final _dpiForWindow = _u32.lookupFunction<Uint32 Function(IntPtr), int Function(int)>('GetDpiForWindow');
  static final _cursor = _u32.lookupFunction<Int32 Function(Pointer<_POINT>), int Function(Pointer<_POINT>)>(
    'GetCursorPos',
  );
  static final _monitorFromPoint = _u32.lookupFunction<IntPtr Function(_POINT, Uint32), int Function(_POINT, int)>(
    'MonitorFromPoint',
  );
  static final _monitorInfo = _u32
      .lookupFunction<Int32 Function(IntPtr, Pointer<_MONITORINFO>), int Function(int, Pointer<_MONITORINFO>)>(
        'GetMonitorInfoW',
      );
  static final _dpiForMonitor = _shcore
      .lookupFunction<
        Int32 Function(IntPtr, Int32, Pointer<Uint32>, Pointer<Uint32>),
        int Function(int, int, Pointer<Uint32>, Pointer<Uint32>)
      >('GetDpiForMonitor');
  static final _setForeground = _u32.lookupFunction<Int32 Function(IntPtr), int Function(int)>('SetForegroundWindow');
  static final _currentProcess = _k32.lookupFunction<IntPtr Function(), int Function()>('GetCurrentProcess');
  static final _emptyWorkingSet = _k32.lookupFunction<Int32 Function(IntPtr), int Function(int)>('K32EmptyWorkingSet');

  static const _swHide = 0, _swRestore = 9;
  static const _noSize = 0x1, _noMove = 0x2, _noZOrder = 0x4, _noActivate = 0x10, _showWindow = 0x40;
  static const _async = 0x4000;
  static const _topmost = -1;

  int _hwnd = 0;

  /// This process's top-level Flutter window (the runner's window class).
  int get hwnd {
    if (_hwnd != 0) return _hwnd;
    final cls = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16();
    final pid = calloc<Uint32>();
    try {
      final me = _pid();
      var h = 0;
      while ((h = _findWindowEx(0, h, cls, nullptr)) != 0) {
        _windowPid(h, pid);
        if (pid.value == me) return _hwnd = h;
      }
      return 0;
    } finally {
      calloc.free(cls);
      calloc.free(pid);
    }
  }

  double get _scale {
    final dpi = hwnd == 0 ? 96 : _dpiForWindow(hwnd);
    return (dpi == 0 ? 96 : dpi) / 96;
  }

  /// Hide, then hand this process's working set back to Windows: a hidden bar needs next to no RAM, and the
  /// pages come back on their own when it's shown. Only ever this process.
  /// Skia's GPU cache while shown (main.dart sets it at start); hidden, it's emptied.
  static int shownCacheBytes = 12 << 20;

  static void _gpuCache(int bytes) =>
      SystemChannels.skia.invokeMethod<void>('Skia.setResourceCacheMaxBytes', bytes).catchError((Object _) {});

  @override
  void hide() {
    if (hwnd == 0) return;
    _showAsync(hwnd, _swHide);
    _gpuCache(0); // nothing to draw while hidden: give the GPU memory back
    _restoreGpuCache?.cancel();
    _trimWorkingSet?.cancel();
    _restoreGpuCache = Timer(const Duration(milliseconds: 120), () => _gpuCache(shownCacheBytes));
    _trimWorkingSet = Timer(const Duration(milliseconds: 300), () => _emptyWorkingSet(_currentProcess()));
  }

  void _restoreAfterHide() {
    if (_restoreGpuCache?.isActive ?? false) _gpuCache(shownCacheBytes);
    _restoreGpuCache?.cancel();
    _trimWorkingSet?.cancel();
  }

  @override
  void fitBar(int rows) {
    if (hwnd == 0) return;
    final s = _scale;
    _setPos(
      hwnd,
      0,
      0,
      0,
      (BarSize.width * s).round(),
      (BarSize.height(rows) * s).round(),
      _noMove | _noZOrder | _noActivate | _async,
    );
  }

  @override
  void showBar() {
    if (hwnd == 0) return;
    _restoreAfterHide();
    using((arena) {
      final pt = arena<_POINT>();
      _cursor(pt);
      final mon = _monitorFromPoint(pt.ref, 2); // MONITOR_DEFAULTTONEAREST
      final info = arena<_MONITORINFO>()..ref.cbSize = sizeOf<_MONITORINFO>();
      final dx = arena<Uint32>(), dy = arena<Uint32>();
      var scale = 1.0;
      if (mon != 0 && _dpiForMonitor(mon, 0, dx, dy) == 0 && dx.value != 0) scale = dx.value / 96;
      final (l, t, r, b) = mon != 0 && _monitorInfo(mon, info) != 0
          ? (info.ref.rcWork.left, info.ref.rcWork.top, info.ref.rcWork.right, info.ref.rcWork.bottom)
          : (0, 0, 1920, 1040);
      final w = (BarSize.width * scale).round(), h = (BarSize.field * scale).round();
      final (x, y) = BarSize.place(l, t, r, b, w, h);
      _setPos(hwnd, _topmost, x, y, w, h, _showWindow | _async);
    });
    _setForeground(hwnd); // allowed: the engine passed on its hotkey's right to take the front
  }

  @override
  void front() {
    if (hwnd == 0) return;
    _restoreAfterHide();
    _showAsync(hwnd, _swRestore);
    _setPos(hwnd, 0, 0, 0, 0, 0, _noMove | _noSize | _noZOrder | _showWindow | _async);
    _setForeground(hwnd);
  }

  @override
  bool look({required bool dark, required bool glass, required int canvasRgb}) {
    final h = hwnd;
    if (shortcut) {
      if (h != 0) _postMessage(h, 0x8000 + 42, canvasRgb, glass ? 1 : 0); // WM_APP + 42
      return false;
    }
    return WindowLook.apply(h, dark: dark, glass: glass, canvasRgb: canvasRgb);
  }

  /// The shortcut uses a custom native window region.
  static bool shortcut = false;

  static final _postMessage = _u32
      .lookupFunction<Int32 Function(IntPtr, Uint32, IntPtr, IntPtr), int Function(int, int, int, int)>('PostMessageW');

  @override
  void close() {
    if (hwnd != 0) _postMessage(hwnd, 0x0010, 0, 0); // WM_CLOSE: the runner quits when its window closes
  }

  @override
  int get handle => hwnd;
}

/// Lets the engine's process bring its own dialog (folder picker, Windows' permission prompt) to the front.
void allowSetForeground(int pid) {
  if (!Platform.isWindows || pid <= 0) return;
  try {
    final u32 = DynamicLibrary.open('user32.dll');
    u32.lookupFunction<Int32 Function(Uint32), int Function(int)>('AllowSetForegroundWindow')(pid);
  } on Object {
    // best effort: the dialog still opens, maybe behind this window
  }
}

/// Tests: the same answer on every PC (test/flutter_test_config.dart), instead of this PC's Windows setting.
bool? debugAnimationsOff;

/// Windows' Settings > Accessibility > Visual effects > "Animation effects" (SPI_GETCLIENTAREAANIMATION): true when
/// it is off, so the UI shows changes at once. False off Windows or if Windows can't say.
bool systemAnimationsOff() {
  final forced = debugAnimationsOff;
  if (forced != null) return forced;
  if (!Platform.isWindows) return false;
  try {
    final u32 = DynamicLibrary.open('user32.dll');
    final spi = u32
        .lookupFunction<
          Int32 Function(Uint32, Uint32, Pointer<Int32>, Uint32),
          int Function(int, int, Pointer<Int32>, int)
        >('SystemParametersInfoW');
    return using((a) {
      final v = a<Int32>();
      if (spi(0x1042, 0, v, 0) == 0) return false; // SPI_GETCLIENTAREAANIMATION
      return v.value == 0;
    });
  } on Object {
    return false;
  }
}

/// Tests: the same answer on every PC, instead of this PC's Transparency effects switch.
bool? debugTransparencyOff;

/// Windows' Settings > Personalization > Colors > "Transparency effects" (HKCU\Software\Microsoft\Windows\
/// CurrentVersion\Themes\Personalize, EnableTransparency = 0): true when it is off, so the window draws solid even
/// with the See-through window setting on. False off Windows, or when Windows doesn't say (its default is on).
bool systemTransparencyOff() {
  final forced = debugTransparencyOff;
  if (forced != null) return forced;
  if (!Platform.isWindows) return false;
  try {
    final adv = DynamicLibrary.open('advapi32.dll');
    final get = adv
        .lookupFunction<
          Int32 Function(
            IntPtr,
            Pointer<Utf16>,
            Pointer<Utf16>,
            Uint32,
            Pointer<Uint32>,
            Pointer<Uint32>,
            Pointer<Uint32>,
          ),
          int Function(int, Pointer<Utf16>, Pointer<Utf16>, int, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint32>)
        >('RegGetValueW');
    return using((a) {
      final v = a<Uint32>();
      final n = a<Uint32>()..value = 4;
      final r = get(
        -0x7FFFFFFF, // HKEY_CURRENT_USER (0x80000001, sign-extended like the Windows headers)
        r'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'.toNativeUtf16(allocator: a),
        'EnableTransparency'.toNativeUtf16(allocator: a),
        0x10, // RRF_RT_REG_DWORD
        nullptr,
        v,
        n,
      );
      return r == 0 && v.value == 0;
    });
  } on Object {
    return false;
  }
}

/// Starts this app's main window on [page] (`--page settings|index|search`). Only ever this program.
void openMainPage(String page) {
  if (!Platform.isWindows) return;
  try {
    unawaited(
      Process.start(Platform.resolvedExecutable, [
        '--page',
        page,
      ], mode: ProcessStartMode.detached).then((_) {}, onError: (Object _) {}),
    );
  } on Object {
    // nothing to show
  }
}

/// Start the installed sibling engine. The existing pipe reconnect validates its identity.
Future<bool> restartFindEngine() async {
  if (!Platform.isWindows) return false;
  final executable = File(Platform.resolvedExecutable);
  if (executable.uri.pathSegments.last.toLowerCase() != 'nobad_find.exe') return false;
  final engine = executable.uri.resolve('NobadFind.exe').toFilePath();
  try {
    await Process.start(engine, ['--background'], mode: ProcessStartMode.detached);
    return true;
  } on Object {
    return false;
  }
}

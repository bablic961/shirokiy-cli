import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'win_console.dart';

typedef _GetStdHandleNative = IntPtr Function(Int32 nStdHandle);
typedef _GetStdHandle = int Function(int nStdHandle);
typedef _GetConsoleModeNative = Int32 Function(
  IntPtr hConsoleHandle,
  Pointer<Uint32> lpMode,
);
typedef _GetConsoleMode = int Function(
  int hConsoleHandle,
  Pointer<Uint32> lpMode,
);
typedef _SetConsoleModeNative = Int32 Function(
  IntPtr hConsoleHandle,
  Uint32 dwMode,
);
typedef _SetConsoleMode = int Function(int hConsoleHandle, int dwMode);
typedef _GetNumEventsNative = Int32 Function(
  IntPtr hConsoleInput,
  Pointer<Uint32> lpcNumberOfEvents,
);
typedef _GetNumEvents = int Function(
  int hConsoleInput,
  Pointer<Uint32> lpcNumberOfEvents,
);
typedef _ReadConsoleInputNative = Int32 Function(
  IntPtr hConsoleInput,
  Pointer<Uint8> lpBuffer,
  Uint32 nLength,
  Pointer<Uint32> lpNumberOfEventsRead,
);
typedef _ReadConsoleInput = int Function(
  int hConsoleInput,
  Pointer<Uint8> lpBuffer,
  int nLength,
  Pointer<Uint32> lpNumberOfEventsRead,
);

enum TuiKey {
  up,
  down,
  left,
  right,
  pageUp,
  pageDown,
  enter,
  escape,
  backspace,
  tab,
  delete,
  ctrlC,
  f1,
  f2,
  f3,
  f4,
  f5,
  mouseClick,
  mouseWheelUp,
  mouseWheelDown,
  char,
}

class TuiKeyEvent {
  const TuiKeyEvent(
    this.key, {
    this.char,
    this.mouseX,
    this.mouseY,
    this.mouseButton,
  });

  final TuiKey key;
  final String? char;
  final int? mouseX;
  final int? mouseY;
  final int? mouseButton;
}

/// Non-blocking Win32 `ReadConsoleInputW` raw keyboard + mouse reader
/// supporting UTF-16 Cyrillic input, ЙЦУКЕН hotkey normalization, F1..F5,
/// mouse clicks/wheel, and clean console mode restore across `cmd.exe` & `PowerShell`.
class WinTuiInput {
  WinTuiInput();

  static const int _stdInputHandle = -10;
  static const int _keyEventType = 0x0001;
  static const int _mouseEventType = 0x0002;
  static const int _windowBufferSizeEvent = 0x0004;
  static const int _inputRecordBytes = 20;

  // Flags to toggle in STD_INPUT_HANDLE: disable ECHO/LINE/PROCESSED/QUICK_EDIT,
  // enable WINDOW_INPUT, MOUSE_INPUT, and EXTENDED_FLAGS.
  static const int _enableProcessedInput = 0x0001;
  static const int _enableLineInput = 0x0002;
  static const int _enableEchoInput = 0x0004;
  static const int _enableWindowInput = 0x0008;
  static const int _enableMouseInput = 0x0010;
  static const int _enableQuickEditMode = 0x0040;
  static const int _enableExtendedFlags = 0x0080;

  static const Map<String, String> _ruToEnMap = {
    'й': 'q', 'ц': 'w', 'у': 'e', 'к': 'r', 'е': 't', 'н': 'y', 'г': 'u',
    'ш': 'i', 'щ': 'o', 'з': 'p', 'х': '[', 'ъ': ']',
    'ф': 'a', 'ы': 's', 'в': 'd', 'а': 'f', 'п': 'g', 'р': 'h', 'о': 'j',
    'л': 'k', 'д': 'l', 'ж': ';', 'э': "'",
    'я': 'z', 'ч': 'x', 'с': 'c', 'м': 'v', 'и': 'b', 'т': 'n', 'ь': 'm',
    'б': ',', 'ю': '.',
    'Й': 'Q', 'Ц': 'W', 'У': 'E', 'К': 'R', 'Е': 'T', 'Н': 'Y', 'Г': 'U',
    'Ш': 'I', 'Щ': 'O', 'З': 'P', 'Х': '[', 'Ъ': ']',
    'Ф': 'A', 'Ы': 'S', 'В': 'D', 'А': 'F', 'П': 'G', 'Р': 'H', 'О': 'J',
    'Л': 'K', 'Д': 'L',
    'Я': 'Z', 'Ч': 'X', 'С': 'C', 'М': 'V', 'И': 'B', 'Т': 'N', 'Ь': 'M',
    'Б': ',', 'Ю': '.',
  };

  /// Maps Russian ЙЦУКЕН letters to QWERTY so single-key hotkeys work without switching OS layout.
  static String normalizeHotkeyRuToEn(String ch) => _ruToEnMap[ch] ?? ch;

  static bool get isInteractiveTty {
    try {
      return stdout.hasTerminal && stdin.hasTerminal;
    } catch (_) {
      return false;
    }
  }

  int _handle = -1;
  int? _savedMode;
  bool windowResized = false;

  _GetNumEvents? _getNumEvents;
  _ReadConsoleInput? _readInput;
  _SetConsoleMode? _setMode;

  bool attach() {
    if (!Platform.isWindows) return false;
    try {
      final k32 = DynamicLibrary.open('kernel32.dll');
      final getStd =
          k32.lookupFunction<_GetStdHandleNative, _GetStdHandle>('GetStdHandle');
      final getMode = k32
          .lookupFunction<_GetConsoleModeNative, _GetConsoleMode>('GetConsoleMode');
      _setMode = k32
          .lookupFunction<_SetConsoleModeNative, _SetConsoleMode>('SetConsoleMode');
      _getNumEvents = k32.lookupFunction<_GetNumEventsNative, _GetNumEvents>(
        'GetNumberOfConsoleInputEvents',
      );
      _readInput = k32.lookupFunction<_ReadConsoleInputNative, _ReadConsoleInput>(
        'ReadConsoleInputW',
      );

      _handle = getStd(_stdInputHandle);
      if (_handle == 0 || _handle == -1) return false;

      final modePtr = calloc<Uint32>();
      try {
        if (_getModeOk(getMode, _handle, modePtr)) {
          _savedMode = modePtr.value;
          final rawMode = (modePtr.value &
                  ~(_enableLineInput |
                      _enableEchoInput |
                      _enableProcessedInput |
                      _enableQuickEditMode)) |
              _enableWindowInput |
              _enableMouseInput |
              _enableExtendedFlags;
          _setMode!(_handle, rawMode);
          return true;
        }
      } finally {
        calloc.free(modePtr);
      }
    } catch (_) {}
    return false;
  }

  bool _getModeOk(_GetConsoleMode fn, int h, Pointer<Uint32> out) =>
      fn(h, out) != 0;

  void detach() {
    final mode = _savedMode;
    if (mode != null && _setMode != null && _handle != -1 && _handle != 0) {
      try {
        _setMode!(_handle, mode | _enableExtendedFlags);
      } catch (_) {}
    }
    _savedMode = null;
  }

  List<TuiKeyEvent> pollKeys() {
    if (_handle == -1 || _getNumEvents == null || _readInput == null) {
      return const [];
    }

    final countPtr = calloc<Uint32>();
    try {
      if (_getNumEvents!(_handle, countPtr) == 0 || countPtr.value == 0) {
        return const [];
      }
      final toRead = countPtr.value.clamp(1, 32);
      final buf = calloc<Uint8>(toRead * _inputRecordBytes);
      final readPtr = calloc<Uint32>();
      try {
        if (_readInput!(_handle, buf, toRead, readPtr) == 0) return const [];
        final n = readPtr.value;
        final events = <TuiKeyEvent>[];
        for (var i = 0; i < n; i++) {
          final byteData = buf
              .asTypedList(n * _inputRecordBytes)
              .buffer
              .asByteData(i * _inputRecordBytes, _inputRecordBytes);
          final eventType = byteData.getUint16(0, Endian.little);
          if (eventType == _windowBufferSizeEvent) {
            windowResized = true;
            continue;
          }
          if (eventType == _mouseEventType) {
            final mx = byteData.getInt16(4, Endian.little);
            final my = byteData.getInt16(6, Endian.little);
            final btnState = byteData.getUint32(8, Endian.little);
            final evtFlags = byteData.getUint32(16, Endian.little);
            if ((evtFlags & 0x0004) != 0) {
              final delta = (btnState >> 16).toSigned(16);
              events.add(
                TuiKeyEvent(
                  delta > 0 ? TuiKey.mouseWheelUp : TuiKey.mouseWheelDown,
                  mouseX: mx,
                  mouseY: my,
                ),
              );
            } else if (evtFlags == 0 && (btnState & 0x0001) != 0) {
              events.add(
                TuiKeyEvent(
                  TuiKey.mouseClick,
                  mouseX: mx,
                  mouseY: my,
                  mouseButton: 1,
                ),
              );
            }
            continue;
          }
          if (eventType != _keyEventType) continue;

          final keyDown = byteData.getInt32(4, Endian.little) != 0;
          if (!keyDown) continue;

          final vk = byteData.getUint16(10, Endian.little);
          final uChar = byteData.getUint16(14, Endian.little);
          final ctrlState = byteData.getUint32(16, Endian.little);
          final ctrlPressed = (ctrlState & 0x000C) != 0;

          if (uChar == 3 || (ctrlPressed && vk == 0x43)) {
            events.add(const TuiKeyEvent(TuiKey.ctrlC));
            continue;
          }

          final mapped = switch (vk) {
            0x26 => const TuiKeyEvent(TuiKey.up),
            0x28 => const TuiKeyEvent(TuiKey.down),
            0x25 => const TuiKeyEvent(TuiKey.left),
            0x27 => const TuiKeyEvent(TuiKey.right),
            0x21 => const TuiKeyEvent(TuiKey.pageUp),
            0x22 => const TuiKeyEvent(TuiKey.pageDown),
            0x0D => const TuiKeyEvent(TuiKey.enter),
            0x1B => const TuiKeyEvent(TuiKey.escape),
            0x08 => const TuiKeyEvent(TuiKey.backspace),
            0x09 => const TuiKeyEvent(TuiKey.tab),
            0x2E => const TuiKeyEvent(TuiKey.delete),
            0x70 => const TuiKeyEvent(TuiKey.f1),
            0x71 => const TuiKeyEvent(TuiKey.f2),
            0x72 => const TuiKeyEvent(TuiKey.f3),
            0x73 => const TuiKeyEvent(TuiKey.f4),
            0x74 => const TuiKeyEvent(TuiKey.f5),
            _ => null,
          };
          if (mapped != null) {
            events.add(mapped);
            continue;
          }
          if (uChar >= 32) {
            events.add(
              TuiKeyEvent(TuiKey.char, char: String.fromCharCode(uChar)),
            );
          }
        }
        return events;
      } finally {
        calloc.free(buf);
        calloc.free(readPtr);
      }
    } finally {
      calloc.free(countPtr);
    }
  }

  /// Queries terminal cell pixel dimensions once via XTWINOPS (`CSI 16 t`)
  /// so HD Sixel and cover aspect ratios match the active Windows Terminal font.
  Future<void> probeCellPixelSize() async {
    if (!Platform.isWindows ||
        _handle == -1 ||
        _readInput == null ||
        _getNumEvents == null ||
        !CliConsole.ansi) {
      return;
    }
    try {
      stdout.write('\x1B[16t');
      final buf = StringBuffer();
      final countPtr = calloc<Uint32>();
      final readPtr = calloc<Uint32>();
      final recBuf = calloc<Uint8>(32 * _inputRecordBytes);
      try {
        for (var attempt = 0; attempt < 8; attempt++) {
          if (_getNumEvents!(_handle, countPtr) != 0 && countPtr.value > 0) {
            final toRead = countPtr.value.clamp(1, 32);
            if (_readInput!(_handle, recBuf, toRead, readPtr) != 0) {
              final n = readPtr.value;
              for (var i = 0; i < n; i++) {
                final byteData = recBuf
                    .asTypedList(n * _inputRecordBytes)
                    .buffer
                    .asByteData(i * _inputRecordBytes, _inputRecordBytes);
                final eventType = byteData.getUint16(0, Endian.little);
                if (eventType != _keyEventType) continue;
                final keyDown = byteData.getInt32(4, Endian.little) != 0;
                if (!keyDown) continue;
                final uChar = byteData.getUint16(14, Endian.little);
                if (uChar > 0 && uChar < 128) {
                  buf.writeCharCode(uChar);
                }
              }
            }
            if (buf.toString().contains('t')) break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      } finally {
        calloc.free(countPtr);
        calloc.free(readPtr);
        calloc.free(recBuf);
      }
      final raw = buf.toString();
      final m = RegExp(r'\x1B\[6;(\d+);(\d+)t').firstMatch(raw) ??
          RegExp(r'\[6;(\d+);(\d+)t').firstMatch(raw);
      if (m != null) {
        final h = int.tryParse(m.group(1) ?? '');
        final w = int.tryParse(m.group(2) ?? '');
        if (h != null &&
            w != null &&
            h >= 8 &&
            h <= 64 &&
            w >= 4 &&
            w <= 40) {
          CliConsole.cellPixelHeight = h;
          CliConsole.cellPixelWidth = w;
        }
      }
    } catch (_) {}
  }
}

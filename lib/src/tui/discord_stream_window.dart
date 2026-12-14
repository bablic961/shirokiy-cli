import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../terminal/win_tui_input.dart';

// ==================== WIN32 FFI TYPEDEFS & STRUCTS ====================

typedef _WndProcNative = IntPtr Function(
  IntPtr hwnd,
  Uint32 msg,
  IntPtr wParam,
  IntPtr lParam,
);

typedef _DefWindowProcNative = IntPtr Function(
  IntPtr hwnd,
  Uint32 msg,
  IntPtr wParam,
  IntPtr lParam,
);
typedef _DefWindowProc = int Function(int hwnd, int msg, int wParam, int lParam);

typedef _GetModuleHandleNative = IntPtr Function(Pointer<Utf16> lpModuleName);
typedef _GetModuleHandle = int Function(Pointer<Utf16> lpModuleName);

typedef _LoadCursorNative = IntPtr Function(IntPtr hInstance, Pointer<Void> name);
typedef _LoadCursor = int Function(int hInstance, Pointer<Void> name);

typedef _LoadIconNative = IntPtr Function(IntPtr hInstance, Pointer<Void> name);
typedef _LoadIcon = int Function(int hInstance, Pointer<Void> name);

typedef _RegisterClassExNative = Uint16 Function(Pointer<_WndClassExW> wc);
typedef _RegisterClassEx = int Function(Pointer<_WndClassExW> wc);

typedef _UnregisterClassNative = Int32 Function(
  Pointer<Utf16> lpClassName,
  IntPtr hInstance,
);
typedef _UnregisterClass = int Function(Pointer<Utf16> lpClassName, int hInstance);

typedef _CreateWindowExNative = IntPtr Function(
  Uint32 dwExStyle,
  Pointer<Utf16> lpClassName,
  Pointer<Utf16> lpWindowName,
  Uint32 dwStyle,
  Int32 x,
  Int32 y,
  Int32 nWidth,
  Int32 nHeight,
  IntPtr hWndParent,
  IntPtr hMenu,
  IntPtr hInstance,
  Pointer<Void> lpParam,
);
typedef _CreateWindowEx = int Function(
  int dwExStyle,
  Pointer<Utf16> lpClassName,
  Pointer<Utf16> lpWindowName,
  int dwStyle,
  int x,
  int y,
  int nWidth,
  int nHeight,
  int hWndParent,
  int hMenu,
  int hInstance,
  Pointer<Void> lpParam,
);

typedef _ShowWindowNative = Int32 Function(IntPtr hwnd, Int32 nCmdShow);
typedef _ShowWindow = int Function(int hwnd, int nCmdShow);

typedef _UpdateWindowNative = Int32 Function(IntPtr hwnd);
typedef _UpdateWindow = int Function(int hwnd);

typedef _DestroyWindowNative = Int32 Function(IntPtr hwnd);
typedef _DestroyWindow = int Function(int hwnd);

typedef _PostQuitMessageNative = Void Function(Int32 nExitCode);
typedef _PostQuitMessage = void Function(int nExitCode);

typedef _PeekMessageNative = Int32 Function(
  Pointer<_Msg> lpMsg,
  IntPtr hwnd,
  Uint32 wMsgFilterMin,
  Uint32 wMsgFilterMax,
  Uint32 wRemoveMsg,
);
typedef _PeekMessage = int Function(
  Pointer<_Msg> lpMsg,
  int hwnd,
  int wMsgFilterMin,
  int wMsgFilterMax,
  int wRemoveMsg,
);

typedef _TranslateMessageNative = Int32 Function(Pointer<_Msg> lpMsg);
typedef _TranslateMessage = int Function(Pointer<_Msg> lpMsg);

typedef _DispatchMessageNative = IntPtr Function(Pointer<_Msg> lpMsg);
typedef _DispatchMessage = int Function(Pointer<_Msg> lpMsg);

typedef _InvalidateRectNative = Int32 Function(
  IntPtr hwnd,
  Pointer<_Rect> lpRect,
  Int32 bErase,
);
typedef _InvalidateRect = int Function(
  int hwnd,
  Pointer<_Rect> lpRect,
  int bErase,
);

typedef _GetClientRectNative = Int32 Function(IntPtr hwnd, Pointer<_Rect> lpRect);
typedef _GetClientRect = int Function(int hwnd, Pointer<_Rect> lpRect);

typedef _GetDcNative = IntPtr Function(IntPtr hwnd);
typedef _GetDc = int Function(int hwnd);

typedef _ReleaseDcNative = Int32 Function(IntPtr hwnd, IntPtr hdc);
typedef _ReleaseDc = int Function(int hwnd, int hdc);

typedef _GetKeyStateNative = Int16 Function(Int32 nVirtKey);
typedef _GetKeyState = int Function(int nVirtKey);

typedef _BeginPaintNative = IntPtr Function(
  IntPtr hwnd,
  Pointer<_PaintStruct> lpPaint,
);
typedef _BeginPaint = int Function(int hwnd, Pointer<_PaintStruct> lpPaint);

typedef _EndPaintNative = Int32 Function(
  IntPtr hwnd,
  Pointer<_PaintStruct> lpPaint,
);
typedef _EndPaint = int Function(int hwnd, Pointer<_PaintStruct> lpPaint);

typedef _CreateCompatibleDcNative = IntPtr Function(IntPtr hdc);
typedef _CreateCompatibleDc = int Function(int hdc);

typedef _DeleteDcNative = Int32 Function(IntPtr hdc);
typedef _DeleteDc = int Function(int hdc);

typedef _CreateCompatibleBitmapNative = IntPtr Function(
  IntPtr hdc,
  Int32 cx,
  Int32 cy,
);
typedef _CreateCompatibleBitmap = int Function(int hdc, int cx, int cy);

typedef _SelectObjectNative = IntPtr Function(IntPtr hdc, IntPtr h);
typedef _SelectObject = int Function(int hdc, int h);

typedef _DeleteObjectNative = Int32 Function(IntPtr ho);
typedef _DeleteObject = int Function(int ho);

typedef _BitBltNative = Int32 Function(
  IntPtr hdc,
  Int32 x,
  Int32 y,
  Int32 cx,
  Int32 cy,
  IntPtr hdcSrc,
  Int32 x1,
  Int32 y1,
  Uint32 rop,
);
typedef _BitBlt = int Function(
  int hdc,
  int x,
  int y,
  int cx,
  int cy,
  int hdcSrc,
  int x1,
  int y1,
  int rop,
);

typedef _CreateSolidBrushNative = IntPtr Function(Uint32 color);
typedef _CreateSolidBrush = int Function(int color);

typedef _FillRectNative = Int32 Function(
  IntPtr hdc,
  Pointer<_Rect> lprc,
  IntPtr hbr,
);
typedef _FillRect = int Function(int hdc, Pointer<_Rect> lprc, int hbr);

typedef _CreateFontWNative = IntPtr Function(
  Int32 cHeight,
  Int32 cWidth,
  Int32 cEscapement,
  Int32 cOrientation,
  Int32 cWeight,
  Uint32 bItalic,
  Uint32 bUnderline,
  Uint32 bStrikeOut,
  Uint32 iCharSet,
  Uint32 iOutPrecision,
  Uint32 iClipPrecision,
  Uint32 iQuality,
  Uint32 iPitchAndFamily,
  Pointer<Utf16> pszFaceName,
);
typedef _CreateFontW = int Function(
  int cHeight,
  int cWidth,
  int cEscapement,
  int cOrientation,
  int cWeight,
  int bItalic,
  int bUnderline,
  int bStrikeOut,
  int iCharSet,
  int iOutPrecision,
  int iClipPrecision,
  int iQuality,
  int iPitchAndFamily,
  Pointer<Utf16> pszFaceName,
);

typedef _SetBkModeNative = Int32 Function(IntPtr hdc, Int32 mode);
typedef _SetBkMode = int Function(int hdc, int mode);

typedef _SetTextColorNative = Uint32 Function(IntPtr hdc, Uint32 color);
typedef _SetTextColor = int Function(int hdc, int color);

typedef _GetTextExtentPoint32WNative = Int32 Function(
  IntPtr hdc,
  Pointer<Utf16> lpString,
  Int32 c,
  Pointer<_Size> psizl,
);
typedef _GetTextExtentPoint32W = int Function(
  int hdc,
  Pointer<Utf16> lpString,
  int c,
  Pointer<_Size> psizl,
);

typedef _ExtTextOutWNative = Int32 Function(
  IntPtr hdc,
  Int32 x,
  Int32 y,
  Uint32 options,
  Pointer<_Rect> lprect,
  Pointer<Uint16> lpString,
  Uint32 c,
  Pointer<Int32> lpDx,
);
typedef _ExtTextOutW = int Function(
  int hdc,
  int x,
  int y,
  int options,
  Pointer<_Rect> lprect,
  Pointer<Uint16> lpString,
  int c,
  Pointer<Int32> lpDx,
);

typedef _GetWindowThreadProcessIdNative = Uint32 Function(
  IntPtr hwnd,
  Pointer<Uint32> lpdwProcessId,
);
typedef _GetWindowThreadProcessId = int Function(
  int hwnd,
  Pointer<Uint32> lpdwProcessId,
);

typedef _SleepNative = Void Function(Uint32 dwMilliseconds);
typedef _Sleep = void Function(int dwMilliseconds);

typedef _DwmSetWindowAttributeNative = Int32 Function(
  IntPtr hwnd,
  Uint32 dwAttribute,
  Pointer<Int32> pvAttribute,
  Uint32 cbAttribute,
);
typedef _DwmSetWindowAttribute = int Function(
  int hwnd,
  int dwAttribute,
  Pointer<Int32> pvAttribute,
  int cbAttribute,
);

final class _WndClassExW extends Struct {
  @Uint32()
  external int cbSize;
  @Uint32()
  external int style;
  external Pointer<NativeFunction<_WndProcNative>> lpfnWndProc;
  @Int32()
  external int cbClsExtra;
  @Int32()
  external int cbWndExtra;
  @IntPtr()
  external int hInstance;
  @IntPtr()
  external int hIcon;
  @IntPtr()
  external int hCursor;
  @IntPtr()
  external int hbrBackground;
  external Pointer<Utf16> lpszMenuName;
  external Pointer<Utf16> lpszClassName;
  @IntPtr()
  external int hIconSm;
}

final class _Msg extends Struct {
  @IntPtr()
  external int hwnd;
  @Uint32()
  external int message;
  @IntPtr()
  external int wParam;
  @IntPtr()
  external int lParam;
  @Uint32()
  external int time;
  @Int32()
  external int ptX;
  @Int32()
  external int ptY;
  @Uint32()
  external int lPrivate;
}

final class _Rect extends Struct {
  @Int32()
  external int left;
  @Int32()
  external int top;
  @Int32()
  external int right;
  @Int32()
  external int bottom;
}

final class _Size extends Struct {
  @Int32()
  external int cx;
  @Int32()
  external int cy;
}

final class _PaintStruct extends Struct {
  @IntPtr()
  external int hdc;
  @Int32()
  external int fErase;
  @Int32()
  external int rcLeft;
  @Int32()
  external int rcTop;
  @Int32()
  external int rcRight;
  @Int32()
  external int rcBottom;
  @Int32()
  external int fRestore;
  @Int32()
  external int fIncUpdate;
  @Array(32)
  external Array<Uint8> rgbReserved;
}

final class _SharedBridge extends Struct {
  @Int32()
  external int seq;
  @Int32()
  external int dirty;
  @Int32()
  external int closeRequested;
  @Int32()
  external int windowAlive;
  @Int32()
  external int exited;
  @Int32()
  external int termCols;
  @Int32()
  external int termRows;
  @Int32()
  external int frameCols;
  @Int32()
  external int frameRows;
  @Int32()
  external int evHead;
  @Int32()
  external int evTail;
  @Int32()
  external int reserved;
  @Int64()
  external int hwnd;
  @Int64()
  external int cellsAddr;
  @Int64()
  external int eventsAddr;
}

// Terminal grid & Win32 constants
const int _maxCols = 220;
const int _maxRows = 80;
const int _maxCells = _maxCols * _maxRows;
const int _maxInputEvents = 32;

const int _defaultFgRgb = 0x00D8E0F0;
const int _defaultBgRgb = 0x000C101A;
const int _boldFlag = 0x01000000;
const int _underlineFlag = 0x02000000;

const int _padX = 4;
const int _padY = 4;

const int _wsOverlappedWindow = 0x00CF0000;
const int _wsVisible = 0x10000000;
const int _cwUseDefault = -2147483648;
const int _swShow = 5;
const int _pmRemove = 0x0001;
const int _wmDestroy = 0x0002;
const int _wmSize = 0x0005;
const int _wmPaint = 0x000F;
const int _wmClose = 0x0010;
const int _wmQuit = 0x0012;
const int _wmEraseBkgnd = 0x0014;
const int _wmKeyDown = 0x0100;
const int _wmChar = 0x0102;
const int _wmLButtonDown = 0x0201;
const int _wmMouseWheel = 0x020A;
const int _srccopy = 0x00CC0020;
const int _transparent = 1;

const int _evChar = 1;
const int _evSpecialKey = 2;
const int _evMouseClick = 3;
const int _evWheelUp = 4;
const int _evWheelDown = 5;

int _colorRefFromRgb(int rgb) {
  final r = (rgb >> 16) & 0xFF;
  final g = (rgb >> 8) & 0xFF;
  final b = rgb & 0xFF;
  return (b << 16) | (g << 8) | r;
}

/// Interactive TrueColor ANSI terminal window (`Shirokiy Terminal`) hosted
/// natively inside `shirokiy.exe`'s own OS PID so streaming the terminal window
/// in Discord captures 100% of `libmpv` WASAPI/OpenAL audio cleanly.
class DiscordStreamWindow {
  Pointer<_SharedBridge>? _header;
  Pointer<Uint32>? _cellsBuf;
  Pointer<Int32>? _eventsBuf;
  int _seq = 0;
  int _lastFrameHash = 0;
  bool _closing = false;

  bool get isOpen {
    final h = _header;
    return h != null && h.ref.windowAlive != 0 && h.ref.exited == 0;
  }

  int get hwnd => _header?.ref.hwnd ?? 0;

  int get termCols => (_header?.ref.termCols ?? 120).clamp(76, _maxCols);

  int get termRows => (_header?.ref.termRows ?? 34).clamp(16, _maxRows);

  static int windowProcessId(int hwnd) {
    if (!Platform.isWindows || hwnd == 0) return 0;
    try {
      final user32 = DynamicLibrary.open('user32.dll');
      final getTid = user32.lookupFunction<_GetWindowThreadProcessIdNative,
          _GetWindowThreadProcessId>('GetWindowThreadProcessId');
      final pidPtr = calloc<Uint32>();
      try {
        getTid(hwnd, pidPtr);
        return pidPtr.value;
      } finally {
        calloc.free(pidPtr);
      }
    } catch (_) {
      return 0;
    }
  }

  bool open() {
    if (!Platform.isWindows) return false;
    if (isOpen) return true;
    _freeBuffers();

    final header = calloc<_SharedBridge>();
    final cells = calloc<Uint32>(_maxCells * 3);
    final events = calloc<Int32>(_maxInputEvents * 4);

    header.ref.seq = 0;
    header.ref.dirty = 1;
    header.ref.closeRequested = 0;
    header.ref.windowAlive = 1;
    header.ref.exited = 0;
    header.ref.termCols = 120;
    header.ref.termRows = 34;
    header.ref.frameCols = 0;
    header.ref.frameRows = 0;
    header.ref.evHead = 0;
    header.ref.evTail = 0;
    header.ref.reserved = 0;
    header.ref.hwnd = 0;
    header.ref.cellsAddr = cells.address;
    header.ref.eventsAddr = events.address;

    _header = header;
    _cellsBuf = cells;
    _eventsBuf = events;
    _seq = 0;
    _lastFrameHash = 0;
    _closing = false;

    unawaited(Isolate.spawn(_terminalWindowEntry, header.address));
    return true;
  }

  List<TuiKeyEvent> pollInputEvents() {
    final h = _header;
    final evBuf = _eventsBuf;
    if (h == null || evBuf == null) return const [];

    final out = <TuiKeyEvent>[];
    var tail = h.ref.evTail;
    final head = h.ref.evHead;
    while (tail != head) {
      final slot = (tail % _maxInputEvents) * 4;
      final kind = evBuf[slot];
      final code = evBuf[slot + 1];
      final mx = evBuf[slot + 2];
      final my = evBuf[slot + 3];
      tail = (tail + 1) % (_maxInputEvents * 1024);

      switch (kind) {
        case _evChar:
          out.add(TuiKeyEvent(TuiKey.char, char: String.fromCharCode(code)));
        case _evSpecialKey:
          if (code >= 0 && code < TuiKey.values.length) {
            out.add(TuiKeyEvent(TuiKey.values[code]));
          }
        case _evMouseClick:
          out.add(
            TuiKeyEvent(
              TuiKey.mouseClick,
              mouseX: mx,
              mouseY: my,
              mouseButton: 1,
            ),
          );
        case _evWheelUp:
          out.add(TuiKeyEvent(TuiKey.mouseWheelUp, mouseX: mx, mouseY: my));
        case _evWheelDown:
          out.add(TuiKeyEvent(TuiKey.mouseWheelDown, mouseX: mx, mouseY: my));
      }
    }
    h.ref.evTail = tail;
    return out;
  }

  /// Parses TrueColor ANSI frame from `ShirokiyTui.renderFrameString` into the
  /// shared cell grid for zero-flicker GDI rendering.
  void updateTerminalFrame(String ansiFrame, int cols, int rows) {
    final h = _header;
    final cells = _cellsBuf;
    if (h == null ||
        cells == null ||
        h.ref.windowAlive == 0 ||
        h.ref.exited != 0) {
      return;
    }

    final c = cols.clamp(40, _maxCols);
    final r = rows.clamp(3, _maxRows);
    final frameHash = Object.hash(c, r, ansiFrame);
    if (frameHash == _lastFrameHash) return;
    _lastFrameHash = frameHash;

    _seq += 2;
    h.ref.seq = _seq - 1; // odd = write in progress

    h.ref.frameCols = c;
    h.ref.frameRows = r;

    final buf = cells.asTypedList(_maxCells * 3);
    final lines = ansiFrame.split('\n');

    for (var row = 0; row < r; row++) {
      final rowBase = row * _maxCols * 3;
      // Clear row to default space before parsing
      for (var col = 0; col < c; col++) {
        final idx = rowBase + col * 3;
        buf[idx] = 0x20;
        buf[idx + 1] = _defaultFgRgb;
        buf[idx + 2] = _defaultBgRgb;
      }

      if (row >= lines.length) continue;
      final line = lines[row];

      var col = 0;
      var fg = _defaultFgRgb;
      var bg = _defaultBgRgb;
      var bold = false;
      var underline = false;
      var i = 0;
      final len = line.length;

      while (i < len) {
        final cu = line.codeUnitAt(i);
        if (cu == 0x0D) {
          i++;
          continue;
        }
        if (cu == 0x1B && i + 1 < len && line.codeUnitAt(i + 1) == 0x5B) {
          // Parse CSI sequence ESC [ ... <finalByte>
          var end = i + 2;
          while (end < len) {
            final b = line.codeUnitAt(end);
            if (b >= 0x40 && b <= 0x7E) break;
            end++;
          }
          if (end >= len) break;
          final finalByte = line.codeUnitAt(end);
          if (finalByte == 0x6D /* 'm' */) {
            final paramStr = line.substring(i + 2, end);
            if (paramStr.isEmpty) {
              fg = _defaultFgRgb;
              bg = _defaultBgRgb;
              bold = false;
              underline = false;
            } else {
              final parts = paramStr.split(';');
              var p = 0;
              while (p < parts.length) {
                final v = int.tryParse(parts[p]) ?? 0;
                if (v == 0) {
                  fg = _defaultFgRgb;
                  bg = _defaultBgRgb;
                  bold = false;
                  underline = false;
                } else if (v == 1) {
                  bold = true;
                } else if (v == 4) {
                  underline = true;
                } else if (v == 22) {
                  bold = false;
                } else if (v == 24) {
                  underline = false;
                } else if (v == 39) {
                  fg = _defaultFgRgb;
                } else if (v == 49) {
                  bg = _defaultBgRgb;
                } else if (v == 38 && p + 1 < parts.length) {
                  final mode = int.tryParse(parts[p + 1]) ?? 0;
                  if (mode == 2 && p + 4 < parts.length) {
                    final rr = (int.tryParse(parts[p + 2]) ?? 0).clamp(0, 255);
                    final gg = (int.tryParse(parts[p + 3]) ?? 0).clamp(0, 255);
                    final bb = (int.tryParse(parts[p + 4]) ?? 0).clamp(0, 255);
                    fg = (rr << 16) | (gg << 8) | bb;
                    p += 4;
                  } else if (mode == 5 && p + 2 < parts.length) {
                    p += 2;
                  }
                } else if (v == 48 && p + 1 < parts.length) {
                  final mode = int.tryParse(parts[p + 1]) ?? 0;
                  if (mode == 2 && p + 4 < parts.length) {
                    final rr = (int.tryParse(parts[p + 2]) ?? 0).clamp(0, 255);
                    final gg = (int.tryParse(parts[p + 3]) ?? 0).clamp(0, 255);
                    final bb = (int.tryParse(parts[p + 4]) ?? 0).clamp(0, 255);
                    bg = (rr << 16) | (gg << 8) | bb;
                    p += 4;
                  } else if (mode == 5 && p + 2 < parts.length) {
                    p += 2;
                  }
                }
                p++;
              }
            }
          }
          i = end + 1;
          continue;
        }

        // Skip stray non-CSI ESC or control chars
        if (cu < 0x20) {
          i++;
          continue;
        }

        var cp = cu;
        if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len) {
          // Consume surrogate pair cleanly as a single glyph fallback
          i += 2;
          cp = 0x25A1;
        } else {
          i++;
        }

        if (col < c) {
          final idx = rowBase + col * 3;
          buf[idx] = cp;
          buf[idx + 1] =
              fg | (bold ? _boldFlag : 0) | (underline ? _underlineFlag : 0);
          buf[idx + 2] = bg;
          col++;
        }
      }
    }

    h.ref.seq = _seq;
    h.ref.dirty = 1;
  }

  Future<void> close() async {
    final h = _header;
    if (h == null || _closing) return;
    _closing = true;
    h.ref.closeRequested = 1;
    h.ref.windowAlive = 0;

    for (var i = 0; i < 40; i++) {
      if (h.ref.exited != 0) break;
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
    if (h.ref.exited != 0) {
      _freeBuffers();
    } else {
      _header = null;
      _cellsBuf = null;
      _eventsBuf = null;
    }
    _closing = false;
  }

  void _freeBuffers() {
    if (_cellsBuf != null) calloc.free(_cellsBuf!);
    if (_eventsBuf != null) calloc.free(_eventsBuf!);
    if (_header != null) calloc.free(_header!);
    _cellsBuf = null;
    _eventsBuf = null;
    _header = null;
  }
}

// ==================== PINNED TERMINAL ISOLATE IMPLEMENTATION ====================

class _TerminalIsoState {
  _TerminalIsoState({
    required this.header,
    required this.user32,
    required this.gdi32,
    required this.defWindowProc,
    required this.destroyWindow,
    required this.postQuitMessage,
    required this.invalidateRect,
    required this.getClientRect,
    required this.getKeyState,
    required this.beginPaint,
    required this.endPaint,
    required this.createCompatibleDc,
    required this.deleteDc,
    required this.createCompatibleBitmap,
    required this.selectObject,
    required this.deleteObject,
    required this.bitBlt,
    required this.createSolidBrush,
    required this.fillRect,
    required this.setBkMode,
    required this.setTextColor,
    required this.extTextOutW,
    required this.fontNormal,
    required this.fontBold,
    required this.cellW,
    required this.cellH,
    required this.textScratch,
    required this.dxScratch,
  });

  final Pointer<_SharedBridge> header;
  final DynamicLibrary user32;
  final DynamicLibrary gdi32;
  final _DefWindowProc defWindowProc;
  final _DestroyWindow destroyWindow;
  final _PostQuitMessage postQuitMessage;
  final _InvalidateRect invalidateRect;
  final _GetClientRect getClientRect;
  final _GetKeyState getKeyState;
  final _BeginPaint beginPaint;
  final _EndPaint endPaint;
  final _CreateCompatibleDc createCompatibleDc;
  final _DeleteDc deleteDc;
  final _CreateCompatibleBitmap createCompatibleBitmap;
  final _SelectObject selectObject;
  final _DeleteObject deleteObject;
  final _BitBlt bitBlt;
  final _CreateSolidBrush createSolidBrush;
  final _FillRect fillRect;
  final _SetBkMode setBkMode;
  final _SetTextColor setTextColor;
  final _ExtTextOutW extTextOutW;
  final int fontNormal;
  final int fontBold;
  final int cellW;
  final int cellH;
  final Pointer<Uint16> textScratch;
  final Pointer<Int32> dxScratch;

  final Uint32List localCells = Uint32List(_maxCells * 3);
  int localFrameCols = 0;
  int localFrameRows = 0;
}

_TerminalIsoState? _isoTermState;

void _pushInputEvent(_TerminalIsoState st, int kind, int code, int mx, int my) {
  final h = st.header;
  if (h.ref.eventsAddr == 0) return;
  final nextHead = h.ref.evHead + 1;
  if (nextHead - h.ref.evTail > _maxInputEvents) return; // ring full
  final slot = (h.ref.evHead % _maxInputEvents) * 4;
  final evBuf = Pointer<Int32>.fromAddress(h.ref.eventsAddr);
  evBuf[slot] = kind;
  evBuf[slot + 1] = code;
  evBuf[slot + 2] = mx;
  evBuf[slot + 3] = my;
  h.ref.evHead = nextHead;
}

void _updateTermDimensions(int hwnd, _TerminalIsoState st) {
  final rc = calloc<_Rect>();
  try {
    st.getClientRect(hwnd, rc);
    final w = max(200, rc.ref.right - rc.ref.left);
    final h = max(100, rc.ref.bottom - rc.ref.top);
    st.header.ref.termCols =
        ((w - _padX * 2) ~/ st.cellW).clamp(76, _maxCols).toInt();
    st.header.ref.termRows =
        ((h - _padY * 2) ~/ st.cellH).clamp(16, _maxRows).toInt();
  } finally {
    calloc.free(rc);
  }
}

int _terminalWndProc(int hwnd, int msg, int wParam, int lParam) {
  final st = _isoTermState;
  if (st == null) return 0;

  switch (msg) {
    case _wmEraseBkgnd:
      return 1;
    case _wmSize:
      _updateTermDimensions(hwnd, st);
      st.invalidateRect(hwnd, nullptr, 0);
      return 0;
    case _wmChar:
      if (wParam >= 0x20) {
        _pushInputEvent(st, _evChar, wParam, 0, 0);
      }
      return 0;
    case _wmKeyDown:
      final ctrlDown = (st.getKeyState(0x11 /* VK_CONTROL */) & 0x8000) != 0;
      if (ctrlDown && wParam == 0x43 /* 'C' */) {
        _pushInputEvent(st, _evSpecialKey, TuiKey.ctrlC.index, 0, 0);
        return 0;
      }
      final TuiKey? mapped = switch (wParam) {
        0x26 => TuiKey.up,
        0x28 => TuiKey.down,
        0x25 => TuiKey.left,
        0x27 => TuiKey.right,
        0x21 => TuiKey.pageUp,
        0x22 => TuiKey.pageDown,
        0x0D => TuiKey.enter,
        0x1B => TuiKey.escape,
        0x08 => TuiKey.backspace,
        0x09 => TuiKey.tab,
        0x2E => TuiKey.delete,
        0x70 => TuiKey.f1,
        0x71 => TuiKey.f2,
        0x72 => TuiKey.f3,
        0x73 => TuiKey.f4,
        0x74 => TuiKey.f5,
        _ => null,
      };
      if (mapped != null) {
        _pushInputEvent(st, _evSpecialKey, mapped.index, 0, 0);
        return 0;
      }
      return 0;
    case _wmLButtonDown:
      final xPx = (lParam & 0xFFFF).toSigned(16);
      final yPx = ((lParam >> 16) & 0xFFFF).toSigned(16);
      final gx = ((xPx - _padX) ~/ st.cellW).clamp(0, _maxCols - 1).toInt();
      final gy = ((yPx - _padY) ~/ st.cellH).clamp(0, _maxRows - 1).toInt();
      _pushInputEvent(st, _evMouseClick, 1, gx, gy);
      return 0;
    case _wmMouseWheel:
      final delta = ((wParam >> 16) & 0xFFFF).toSigned(16);
      final kind = delta > 0 ? _evWheelUp : _evWheelDown;
      _pushInputEvent(st, kind, 0, 0, 0);
      return 0;
    case _wmClose:
      st.header.ref.windowAlive = 0;
      st.destroyWindow(hwnd);
      return 0;
    case _wmDestroy:
      st.header.ref.windowAlive = 0;
      st.postQuitMessage(0);
      return 0;
    case _wmPaint:
      _paintTerminal(hwnd, st);
      return 0;
  }
  return st.defWindowProc(hwnd, msg, wParam, lParam);
}

void _captureCellsSnapshot(_TerminalIsoState st) {
  final h = st.header;
  if (h.ref.cellsAddr == 0) return;
  for (var attempt = 0; attempt < 4; attempt++) {
    final s1 = h.ref.seq;
    if ((s1 & 1) != 0) continue;
    final fc = h.ref.frameCols.clamp(0, _maxCols);
    final fr = h.ref.frameRows.clamp(0, _maxRows);
    if (fc > 0 && fr > 0) {
      final src = Pointer<Uint32>.fromAddress(h.ref.cellsAddr)
          .asTypedList(_maxCells * 3);
      for (var row = 0; row < fr; row++) {
        final start = row * _maxCols * 3;
        final end = start + fc * 3;
        st.localCells.setRange(start, end, src, start);
      }
    }
    final s2 = h.ref.seq;
    if (s1 == s2 && (s2 & 1) == 0) {
      st.localFrameCols = fc;
      st.localFrameRows = fr;
      return;
    }
  }
}

void _paintTerminal(int hwnd, _TerminalIsoState st) {
  _captureCellsSnapshot(st);

  final ps = calloc<_PaintStruct>();
  final rc = calloc<_Rect>();
  final hdc = st.beginPaint(hwnd, ps);

  var memDc = 0;
  var memBmp = 0;
  var prevBmp = 0;
  var prevFont = 0;
  final brushCache = <int, int>{};

  try {
    st.getClientRect(hwnd, rc);
    final w = max(200, rc.ref.right - rc.ref.left);
    final h = max(100, rc.ref.bottom - rc.ref.top);

    memDc = st.createCompatibleDc(hdc);
    memBmp = st.createCompatibleBitmap(hdc, w, h);
    prevBmp = st.selectObject(memDc, memBmp);

    int brushFor(int rgb) {
      return brushCache.putIfAbsent(
        rgb,
        () => st.createSolidBrush(_colorRefFromRgb(rgb)),
      );
    }

    void fillBox(int x1, int y1, int x2, int y2, int rgb) {
      rc.ref.left = x1;
      rc.ref.top = y1;
      rc.ref.right = x2;
      rc.ref.bottom = y2;
      st.fillRect(memDc, rc, brushFor(rgb));
    }

    fillBox(0, 0, w, h, _defaultBgRgb);

    final rows = st.localFrameRows;
    final cols = st.localFrameCols;
    final cw = st.cellW;
    final ch = st.cellH;
    final halfH = ch ~/ 2;

    if (rows > 0 && cols > 0) {
      st.setBkMode(memDc, _transparent);
      prevFont = st.selectObject(memDc, st.fontNormal);
      var curBold = false;
      var curFgRgb = -1;

      final textPtr = st.textScratch;
      final dxPtr = st.dxScratch;
      final textList = textPtr.asTypedList(_maxCols);

      for (var row = 0; row < rows; row++) {
        final py = _padY + row * ch;
        final rowBase = row * _maxCols * 3;

        // Pass 1: Background fills & gapless pixel rendering for half/full block glyphs
        for (var col = 0; col < cols; col++) {
          final idx = rowBase + col * 3;
          final cp = st.localCells[idx];
          final fgMeta = st.localCells[idx + 1];
          final fgRgb = fgMeta & 0x00FFFFFF;
          final bgRgb = st.localCells[idx + 2];
          final px = _padX + col * cw;

          if (cp == 0x2580 /* '▀' */) {
            fillBox(px, py, px + cw, py + halfH, fgRgb);
            if (bgRgb != _defaultBgRgb) {
              fillBox(px, py + halfH, px + cw, py + ch, bgRgb);
            }
          } else if (cp == 0x2584 /* '▄' */) {
            if (bgRgb != _defaultBgRgb) {
              fillBox(px, py, px + cw, py + halfH, bgRgb);
            }
            fillBox(px, py + halfH, px + cw, py + ch, fgRgb);
          } else if (cp == 0x2588 /* '█' */) {
            fillBox(px, py, px + cw, py + ch, fgRgb);
          } else if (bgRgb != _defaultBgRgb) {
            fillBox(px, py, px + cw, py + ch, bgRgb);
          }
        }

        // Pass 2: Batched ClearType ExtTextOutW per contiguous (fg, bold) text run
        var col = 0;
        while (col < cols) {
          final idx = rowBase + col * 3;
          final cp = st.localCells[idx];
          if (cp == 0x20 ||
              cp == 0x2580 ||
              cp == 0x2584 ||
              cp == 0x2588) {
            col++;
            continue;
          }

          final runStart = col;
          final runFgMeta = st.localCells[idx + 1];
          final runFg = runFgMeta & 0x00FFFFFF;
          final runBold = (runFgMeta & _boldFlag) != 0;

          var runLen = 0;
          while (col < cols && runLen < _maxCols) {
            final cIdx = rowBase + col * 3;
            final cCp = st.localCells[cIdx];
            if (cCp == 0x2580 || cCp == 0x2584 || cCp == 0x2588) break;
            if (cCp != 0x20 && st.localCells[cIdx + 1] != runFgMeta) break;
            // Include interior single spaces in the same ExtTextOutW run if followed by matching style
            if (cCp == 0x20) {
              final nextOk = col + 1 < cols &&
                  st.localCells[rowBase + (col + 1) * 3] != 0x20 &&
                  st.localCells[rowBase + (col + 1) * 3] != 0x2580 &&
                  st.localCells[rowBase + (col + 1) * 3] != 0x2584 &&
                  st.localCells[rowBase + (col + 1) * 3] != 0x2588 &&
                  st.localCells[rowBase + (col + 1) * 3 + 1] == runFgMeta;
              if (!nextOk) break;
            }
            textList[runLen++] = cCp;
            col++;
          }

          if (runLen > 0) {
            if (runBold != curBold) {
              st.selectObject(memDc, runBold ? st.fontBold : st.fontNormal);
              curBold = runBold;
            }
            if (runFg != curFgRgb) {
              st.setTextColor(memDc, _colorRefFromRgb(runFg));
              curFgRgb = runFg;
            }
            st.extTextOutW(
              memDc,
              _padX + runStart * cw,
              py,
              0,
              nullptr,
              textPtr,
              runLen,
              dxPtr,
            );
          }
        }

        // Pass 3: SGR 4 underlines (coalesced per contiguous fgRgb run)
        final ulTop = (py + ch - max<int>(2, ch ~/ 8)).toInt();
        final ulBot = min<int>(py + ch, ulTop + max<int>(1, ch ~/ 14)).toInt();
        var ulCol = 0;
        while (ulCol < cols) {
          final idx = rowBase + ulCol * 3;
          final cp = st.localCells[idx];
          final meta = st.localCells[idx + 1];
          if ((meta & _underlineFlag) == 0 ||
              cp == 0x2580 ||
              cp == 0x2584 ||
              cp == 0x2588) {
            ulCol++;
            continue;
          }
          final ulStart = ulCol;
          final ulFg = meta & 0x00FFFFFF;
          while (ulCol < cols) {
            final cIdx = rowBase + ulCol * 3;
            final cCp = st.localCells[cIdx];
            final cMeta = st.localCells[cIdx + 1];
            if ((cMeta & _underlineFlag) == 0 ||
                (cMeta & 0x00FFFFFF) != ulFg ||
                cCp == 0x2580 ||
                cCp == 0x2584 ||
                cCp == 0x2588) {
              break;
            }
            ulCol++;
          }
          fillBox(
            _padX + ulStart * cw,
            ulTop,
            _padX + ulCol * cw,
            ulBot,
            ulFg,
          );
        }
      }
    }

    st.bitBlt(hdc, 0, 0, w, h, memDc, 0, 0, _srccopy);
  } finally {
    if (prevFont != 0 && memDc != 0) {
      st.selectObject(memDc, prevFont);
    }
    if (prevBmp != 0 && memDc != 0) {
      st.selectObject(memDc, prevBmp);
    }
    for (final b in brushCache.values) {
      if (b != 0) st.deleteObject(b);
    }
    if (memBmp != 0) st.deleteObject(memBmp);
    if (memDc != 0) st.deleteDc(memDc);
    st.endPaint(hwnd, ps);
    calloc.free(rc);
    calloc.free(ps);
  }
}

int _createMonoFont(
  _CreateFontW createFontW,
  String family,
  int pxHeight, {
  bool bold = false,
}) {
  final face = family.toNativeUtf16();
  try {
    return createFontW(
      -pxHeight,
      0,
      0,
      0,
      bold ? 700 : 400,
      0,
      0,
      0,
      1, // DEFAULT_CHARSET
      0,
      0,
      5, // CLEARTYPE_QUALITY
      0x31, // FIXED_PITCH | FF_MODERN
      face,
    );
  } finally {
    calloc.free(face);
  }
}

/// Entrypoint of pinned OS thread isolate hosting the interactive `Shirokiy Terminal`.
/// Zero `await` calls so the isolate remains bound to the HWND's OS thread.
void _terminalWindowEntry(int headerAddress) {
  final header = Pointer<_SharedBridge>.fromAddress(headerAddress);
  final user32 = DynamicLibrary.open('user32.dll');
  final gdi32 = DynamicLibrary.open('gdi32.dll');
  final kernel32 = DynamicLibrary.open('kernel32.dll');

  final getModuleHandle = kernel32.lookupFunction<_GetModuleHandleNative,
      _GetModuleHandle>('GetModuleHandleW');
  final sleep = kernel32.lookupFunction<_SleepNative, _Sleep>('Sleep');
  final loadCursor =
      user32.lookupFunction<_LoadCursorNative, _LoadCursor>('LoadCursorW');
  final loadIcon =
      user32.lookupFunction<_LoadIconNative, _LoadIcon>('LoadIconW');
  final registerClass =
      user32.lookupFunction<_RegisterClassExNative, _RegisterClassEx>(
          'RegisterClassExW');
  final unregisterClass =
      user32.lookupFunction<_UnregisterClassNative, _UnregisterClass>(
          'UnregisterClassW');
  final createWindowEx =
      user32.lookupFunction<_CreateWindowExNative, _CreateWindowEx>(
          'CreateWindowExW');
  final showWindow =
      user32.lookupFunction<_ShowWindowNative, _ShowWindow>('ShowWindow');
  final updateWindow =
      user32.lookupFunction<_UpdateWindowNative, _UpdateWindow>('UpdateWindow');
  final destroyWindow =
      user32.lookupFunction<_DestroyWindowNative, _DestroyWindow>(
          'DestroyWindow');
  final postQuitMessage =
      user32.lookupFunction<_PostQuitMessageNative, _PostQuitMessage>(
          'PostQuitMessage');
  final peekMessage =
      user32.lookupFunction<_PeekMessageNative, _PeekMessage>('PeekMessageW');
  final translateMessage =
      user32.lookupFunction<_TranslateMessageNative, _TranslateMessage>(
          'TranslateMessage');
  final dispatchMessage =
      user32.lookupFunction<_DispatchMessageNative, _DispatchMessage>(
          'DispatchMessageW');
  final invalidateRect =
      user32.lookupFunction<_InvalidateRectNative, _InvalidateRect>(
          'InvalidateRect');
  final getClientRect =
      user32.lookupFunction<_GetClientRectNative, _GetClientRect>(
          'GetClientRect');
  final getDc = user32.lookupFunction<_GetDcNative, _GetDc>('GetDC');
  final releaseDc =
      user32.lookupFunction<_ReleaseDcNative, _ReleaseDc>('ReleaseDC');
  final selectObject =
      gdi32.lookupFunction<_SelectObjectNative, _SelectObject>('SelectObject');
  final deleteObject =
      gdi32.lookupFunction<_DeleteObjectNative, _DeleteObject>('DeleteObject');
  final createFontW =
      gdi32.lookupFunction<_CreateFontWNative, _CreateFontW>('CreateFontW');
  final getTextExtent = gdi32.lookupFunction<_GetTextExtentPoint32WNative,
      _GetTextExtentPoint32W>('GetTextExtentPoint32W');

  var fontNormal = _createMonoFont(createFontW, 'Cascadia Mono', 16);
  if (fontNormal == 0) {
    fontNormal = _createMonoFont(createFontW, 'Consolas', 16);
  }
  var fontBold = _createMonoFont(createFontW, 'Cascadia Mono', 16, bold: true);
  if (fontBold == 0) {
    fontBold = _createMonoFont(createFontW, 'Consolas', 16, bold: true);
  }

  var cellW = 9;
  var cellH = 19;
  final screenDc = getDc(0);
  if (screenDc != 0) {
    final prev = selectObject(screenDc, fontNormal);
    final mStr = 'M'.toNativeUtf16();
    final sz = calloc<_Size>();
    try {
      if (getTextExtent(screenDc, mStr, 1, sz) != 0) {
        cellW = sz.ref.cx.clamp(7, 16).toInt();
        cellH = sz.ref.cy.clamp(14, 28).toInt();
      }
    } finally {
      calloc.free(sz);
      calloc.free(mStr);
      selectObject(screenDc, prev);
      releaseDc(0, screenDc);
    }
  }

  final textScratch = calloc<Uint16>(_maxCols);
  final dxScratch = calloc<Int32>(_maxCols);
  for (var i = 0; i < _maxCols; i++) {
    dxScratch[i] = cellW;
  }

  _isoTermState = _TerminalIsoState(
    header: header,
    user32: user32,
    gdi32: gdi32,
    defWindowProc: user32.lookupFunction<_DefWindowProcNative, _DefWindowProc>(
        'DefWindowProcW'),
    destroyWindow: destroyWindow,
    postQuitMessage: postQuitMessage,
    invalidateRect: invalidateRect,
    getClientRect: getClientRect,
    getKeyState:
        user32.lookupFunction<_GetKeyStateNative, _GetKeyState>('GetKeyState'),
    beginPaint:
        user32.lookupFunction<_BeginPaintNative, _BeginPaint>('BeginPaint'),
    endPaint: user32.lookupFunction<_EndPaintNative, _EndPaint>('EndPaint'),
    createCompatibleDc:
        gdi32.lookupFunction<_CreateCompatibleDcNative, _CreateCompatibleDc>(
            'CreateCompatibleDC'),
    deleteDc: gdi32.lookupFunction<_DeleteDcNative, _DeleteDc>('DeleteDC'),
    createCompatibleBitmap: gdi32.lookupFunction<_CreateCompatibleBitmapNative,
        _CreateCompatibleBitmap>('CreateCompatibleBitmap'),
    selectObject: selectObject,
    deleteObject: deleteObject,
    bitBlt: gdi32.lookupFunction<_BitBltNative, _BitBlt>('BitBlt'),
    createSolidBrush:
        gdi32.lookupFunction<_CreateSolidBrushNative, _CreateSolidBrush>(
            'CreateSolidBrush'),
    fillRect: user32.lookupFunction<_FillRectNative, _FillRect>('FillRect'),
    setBkMode:
        gdi32.lookupFunction<_SetBkModeNative, _SetBkMode>('SetBkMode'),
    setTextColor:
        gdi32.lookupFunction<_SetTextColorNative, _SetTextColor>('SetTextColor'),
    extTextOutW:
        gdi32.lookupFunction<_ExtTextOutWNative, _ExtTextOutW>('ExtTextOutW'),
    fontNormal: fontNormal,
    fontBold: fontBold,
    cellW: cellW,
    cellH: cellH,
    textScratch: textScratch,
    dxScratch: dxScratch,
  );

  final wndProcCallable = NativeCallable<_WndProcNative>.isolateLocal(
    _terminalWndProc,
    exceptionalReturn: 0,
  );
  final hInstance = getModuleHandle(nullptr);
  final className = 'ShirokiyTermWnd_$headerAddress'.toNativeUtf16();
  final windowTitle = 'Shirokiy Terminal'.toNativeUtf16();
  final wc = calloc<_WndClassExW>();
  final msg = calloc<_Msg>();
  var hwnd = 0;

  try {
    final appIcon = loadIcon(0, Pointer.fromAddress(32512)); // IDI_APPLICATION
    wc.ref.cbSize = sizeOf<_WndClassExW>();
    wc.ref.style = 0x0003; // CS_HREDRAW | CS_VREDRAW
    wc.ref.lpfnWndProc = wndProcCallable.nativeFunction;
    wc.ref.cbClsExtra = 0;
    wc.ref.cbWndExtra = 0;
    wc.ref.hInstance = hInstance;
    wc.ref.hIcon = appIcon;
    wc.ref.hCursor = loadCursor(0, Pointer.fromAddress(32512)); // IDC_ARROW
    wc.ref.hbrBackground = 0;
    wc.ref.lpszMenuName = nullptr;
    wc.ref.lpszClassName = className;
    wc.ref.hIconSm = appIcon;

    final atom = registerClass(wc);
    if (atom == 0) {
      header.ref.windowAlive = 0;
      header.ref.exited = 1;
      return;
    }

    hwnd = createWindowEx(
      0,
      className,
      windowTitle,
      _wsOverlappedWindow | _wsVisible,
      _cwUseDefault,
      _cwUseDefault,
      1140,
      680,
      0,
      0,
      hInstance,
      nullptr,
    );

    if (hwnd == 0) {
      header.ref.windowAlive = 0;
      unregisterClass(className, hInstance);
      header.ref.exited = 1;
      return;
    }

    try {
      final dwm = DynamicLibrary.open('dwmapi.dll');
      final setAttr = dwm.lookupFunction<_DwmSetWindowAttributeNative,
          _DwmSetWindowAttribute>('DwmSetWindowAttribute');
      final one = calloc<Int32>()..value = 1;
      try {
        setAttr(hwnd, 20, one, 4);
      } finally {
        calloc.free(one);
      }
    } catch (_) {}

    _updateTermDimensions(hwnd, _isoTermState!);
    header.ref.hwnd = hwnd;
    header.ref.windowAlive = 1;
    showWindow(hwnd, _swShow);
    updateWindow(hwnd);

    var running = true;
    while (running) {
      if (header.ref.closeRequested != 0 && hwnd != 0) {
        destroyWindow(hwnd);
        hwnd = 0;
      }

      while (peekMessage(msg, 0, 0, 0, _pmRemove) != 0) {
        if (msg.ref.message == _wmQuit) {
          running = false;
          break;
        }
        translateMessage(msg);
        dispatchMessage(msg);
      }
      if (!running) break;

      if (hwnd != 0 && header.ref.dirty != 0 && (header.ref.seq & 1) == 0) {
        header.ref.dirty = 0;
        invalidateRect(hwnd, nullptr, 0);
      }

      sleep(16);
    }

    unregisterClass(className, hInstance);
  } finally {
    header.ref.windowAlive = 0;
    header.ref.hwnd = 0;
    header.ref.exited = 1;
    _isoTermState = null;
    wndProcCallable.close();
    if (fontNormal != 0) deleteObject(fontNormal);
    if (fontBold != 0) deleteObject(fontBold);
    calloc.free(textScratch);
    calloc.free(dxScratch);
    calloc.free(wc);
    calloc.free(msg);
    calloc.free(className);
    calloc.free(windowTitle);
  }
}

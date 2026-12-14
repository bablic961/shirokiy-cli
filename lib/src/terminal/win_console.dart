import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:ffi/ffi.dart';

import '../core/models.dart';

typedef _SetConsoleCPNative = Int32 Function(Uint32 wCodePageID);
typedef _SetConsoleCP = int Function(int wCodePageID);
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
typedef _TimePeriodNative = Uint32 Function(Uint32 uPeriod);
typedef _TimePeriod = int Function(int uPeriod);

/// Initializes Windows `cmd.exe` and `PowerShell` terminals for UTF-8
/// Cyrillic output and 24-bit TrueColor ANSI escape sequences, and exposes
/// Claude Code / Antigravity CLI inspired palette & formatting helpers.
class CliConsole {
  CliConsole._();

  static bool _initialized = false;
  static bool _ansiEnabled = true;
  static bool _highResTimerActive = false;
  static _TimePeriod? _timeEndPeriod;

  /// Requests 1ms Windows multimedia timer resolution (`timeBeginPeriod(1)`)
  /// so `Future.delayed` wakes accurately at 16.6ms (60 FPS) instead of Windows'
  /// default 15.625ms tick granularity (which caps frame rates to ~42-50 FPS!).
  static void enableHighResTimer() {
    if (!Platform.isWindows || _highResTimerActive) return;
    try {
      final winmm = DynamicLibrary.open('winmm.dll');
      final begin = winmm.lookupFunction<_TimePeriodNative, _TimePeriod>('timeBeginPeriod');
      _timeEndPeriod = winmm.lookupFunction<_TimePeriodNative, _TimePeriod>('timeEndPeriod');
      if (begin(1) == 0) {
        _highResTimerActive = true;
      }
    } catch (_) {}
  }

  /// Releases the 1ms Windows timer request cleanly on exit.
  static void disableHighResTimer() {
    if (!Platform.isWindows || !_highResTimerActive) return;
    try {
      _timeEndPeriod?.call(1);
    } catch (_) {}
    _highResTimerActive = false;
  }

  static const int _stdOutputHandle = -11;
  static const int _enableVirtualTerminalProcessing = 0x0004;

  static void init() {
    if (_initialized) return;
    _initialized = true;
    if (!Platform.isWindows) {
      _ansiEnabled = stdout.supportsAnsiEscapes;
      return;
    }

    try {
      final k32 = DynamicLibrary.open('kernel32.dll');
      final setOutCp =
          k32.lookupFunction<_SetConsoleCPNative, _SetConsoleCP>('SetConsoleOutputCP');
      final setInCp =
          k32.lookupFunction<_SetConsoleCPNative, _SetConsoleCP>('SetConsoleCP');
      setOutCp(65001);
      setInCp(65001);

      final getStd =
          k32.lookupFunction<_GetStdHandleNative, _GetStdHandle>('GetStdHandle');
      final getMode =
          k32.lookupFunction<_GetConsoleModeNative, _GetConsoleMode>('GetConsoleMode');
      final setMode =
          k32.lookupFunction<_SetConsoleModeNative, _SetConsoleMode>('SetConsoleMode');

      final handle = getStd(_stdOutputHandle);
      if (handle != 0 && handle != -1) {
        final modePtr = calloc<Uint32>();
        try {
          if (getMode(handle, modePtr) != 0) {
            final newMode = modePtr.value | _enableVirtualTerminalProcessing;
            _ansiEnabled = setMode(handle, newMode) != 0 || stdout.supportsAnsiEscapes;
          }
        } finally {
          calloc.free(modePtr);
        }
      }
    } catch (_) {
      _ansiEnabled = stdout.supportsAnsiEscapes;
    }
  }

  static bool get ansi => _ansiEnabled;

  static bool cellPixelSizeProbed = false;
  static int cellPixelWidth = 8;
  static int cellPixelHeight = 16;
  static double get cellAspect =>
      (cellPixelHeight / max(1, cellPixelWidth)).clamp(1.4, 2.8);

  /// Optional test overrides for terminal graphics protocol capabilities.
  static bool? debugKittyGraphicsOverride;
  static bool? debugSixelGraphicsOverride;

  /// True ONLY when running inside a terminal that natively renders Kitty
  /// Graphics Protocol APC sequences (`\x1B_G...`), e.g. Kitty, Ghostty, WezTerm.
  /// Windows Terminal does NOT support Kitty APC (it silently ignores it!).
  static bool get supportsKittyGraphics {
    if (debugKittyGraphicsOverride != null) return debugKittyGraphicsOverride!;
    final env = Platform.environment;
    final termProg = (env['TERM_PROGRAM'] ?? '').toLowerCase();
    final term = (env['TERM'] ?? '').toLowerCase();
    return env.containsKey('KITTY_WINDOW_ID') ||
        env.containsKey('GHOSTTY_RESOURCES_DIR') ||
        env.containsKey('WEZTERM_EXECUTABLE') ||
        env.containsKey('WEZTERM_PANE') ||
        termProg == 'ghostty' ||
        termProg == 'wezterm' ||
        termProg == 'kitty' ||
        term.contains('kitty') ||
        term.contains('ghostty');
  }

  /// True when running inside a Sixel-capable terminal (Windows Terminal,
  /// Mintty, Foot, WezTerm, Contour, mlterm, etc.), or headless test runners.
  static bool get supportsSixelGraphics {
    if (debugSixelGraphicsOverride != null) return debugSixelGraphicsOverride!;
    final env = Platform.environment;
    final termProg = (env['TERM_PROGRAM'] ?? '').toLowerCase();
    final term = (env['TERM'] ?? '').toLowerCase();
    if (env.containsKey('WT_SESSION') ||
        env.containsKey('WEZTERM_EXECUTABLE') ||
        env.containsKey('WEZTERM_PANE') ||
        termProg.contains('mintty') ||
        termProg.contains('wezterm') ||
        termProg.contains('foot') ||
        termProg.contains('contour') ||
        term.contains('sixel') ||
        term.contains('mlterm') ||
        term.contains('foot')) {
      return true;
    }
    try {
      if (!stdout.hasTerminal) return true;
    } catch (_) {
      return true;
    }
    return false;
  }

  static int get width {
    try {
      if (stdout.hasTerminal) {
        return stdout.terminalColumns.clamp(40, 400);
      }
    } catch (_) {}
    return 100;
  }

  static int get height {
    try {
      if (stdout.hasTerminal) {
        return stdout.terminalLines.clamp(3, 160);
      }
    } catch (_) {}
    return 30;
  }

  static void enterAltScreen() {
    if (_ansiEnabled) {
      stdout.write('\x1B[?1049h\x1B[?25l\x1B[2J\x1B[H');
    }
  }

  static void leaveAltScreen() {
    if (_ansiEnabled) {
      stdout.write('\x1B[0m\x1B[?25h\x1B[?1049l');
    }
  }

  static String bgRgb(
    int r,
    int g,
    int b,
    String text, {
    int fr = 240,
    int fg = 245,
    int fb = 255,
    bool isBold = false,
  }) {
    if (!_ansiEnabled) return text;
    final w = isBold ? '1;' : '';
    return '\x1B[${w}38;2;$fr;$fg;${fb};48;2;$r;$g;${b}m$text\x1B[0m';
  }

  static void clearScreen() {
    if (_ansiEnabled) {
      stdout.write('\x1B[2J\x1B[H');
    } else {
      stdout.writeln('\n' * 4);
    }
  }

  static String reset() => _ansiEnabled ? '\x1B[0m' : '';
  static String bold([String? text]) => text == null
      ? (_ansiEnabled ? '\x1B[1m' : '')
      : (_ansiEnabled ? '\x1B[1m$text\x1B[0m' : text);
  static String dim(String text) =>
      _ansiEnabled ? '\x1B[38;2;140;148;172m$text\x1B[0m' : text;
  static String rgb(int r, int g, int b, String text, {bool isBold = false}) {
    if (!_ansiEnabled) return text;
    final prefix = isBold ? '\x1B[1;38;2;$r;$g;${b}m' : '\x1B[38;2;$r;$g;${b}m';
    return '$prefix$text\x1B[0m';
  }

  static CliPalette paletteFor(
    CliDesignTheme theme, {
    (int, int, int)? dynamicAccent,
  }) {
    return switch (theme) {
      CliDesignTheme.liquidGlass => CliPalette.liquidGlass,
      CliDesignTheme.synthwave => CliPalette.synthwave,
      CliDesignTheme.oledMidnight => CliPalette.oledMidnight,
      CliDesignTheme.amberHifi => CliPalette.amberHifi,
      CliDesignTheme.chameleon => dynamicAccent != null
          ? CliPalette.fromAccentRgb(
              dynamicAccent.$1,
              dynamicAccent.$2,
              dynamicAccent.$3,
            )
          : const CliPalette(
              name: 'Chameleon',
              pr: 172, pg: 230, pb: 255,
              sr: 144, sg: 168, sb: 255,
              ar: 96, ag: 238, ab: 255,
              br: 118, bg: 148, bb: 182,
            ),
    };
  }

  static String _lastWindowTitle = '';

  static void setWindowTitle(String title) {
    if (!_ansiEnabled) return;
    try {
      if (!stdout.hasTerminal) return;
    } catch (_) {
      return;
    }
    final clean = title
        .replaceAll(RegExp(r'[\x00-\x1F\x7F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (clean.isEmpty || clean == _lastWindowTitle) return;
    _lastWindowTitle = clean;
    final clipped = truncate(clean, 120);
    stdout.write('\x1B]0;$clipped\x07');
  }

  static String qualityBadge(AudioQualityMode mode, CliPalette pal) {
    return switch (mode) {
      AudioQualityMode.ldac => rgb(255, 213, 79, '[LDAC]', isBold: true),
      AudioQualityMode.ldacPlus => rgb(255, 179, 0, '[LDAC+]', isBold: true),
      AudioQualityMode.noCensure => rgb(255, 77, 109, '[NO CEN]', isBold: true),
      AudioQualityMode.standard => pal.muted('[320K]'),
    };
  }

  static final RegExp _csiRegex = RegExp(r'\x1B\[[0-9;?]*[A-Za-z]');

  static int runeDisplayWidth(int rune) {
    if (rune < 0x20 || (rune >= 0x7F && rune <= 0x9F)) return 0;

    // Combining marks, zero-width joiners, and variation selectors.
    if ((rune >= 0x0300 && rune <= 0x036F) ||
        (rune >= 0x0483 && rune <= 0x0489) ||
        (rune >= 0x0591 && rune <= 0x05BD) ||
        rune == 0x05BF ||
        rune == 0x05C1 ||
        rune == 0x05C2 ||
        rune == 0x05C4 ||
        rune == 0x05C5 ||
        rune == 0x05C7 ||
        (rune >= 0x0610 && rune <= 0x061A) ||
        (rune >= 0x064B && rune <= 0x065F) ||
        rune == 0x0670 ||
        (rune >= 0x06D6 && rune <= 0x06DC) ||
        (rune >= 0x06DF && rune <= 0x06E4) ||
        rune == 0x06E7 ||
        rune == 0x06E8 ||
        (rune >= 0x06EA && rune <= 0x06ED) ||
        (rune >= 0x1AB0 && rune <= 0x1AFF) ||
        (rune >= 0x1DC0 && rune <= 0x1DFF) ||
        (rune >= 0x200B && rune <= 0x200F) ||
        (rune >= 0x202A && rune <= 0x202E) ||
        (rune >= 0x2060 && rune <= 0x206F) ||
        (rune >= 0x20D0 && rune <= 0x20FF) ||
        (rune >= 0xFE00 && rune <= 0xFE0F) ||
        (rune >= 0xFE20 && rune <= 0xFE2F) ||
        rune == 0xFEFF ||
        (rune >= 0xE0100 && rune <= 0xE01EF)) {
      return 0;
    }

    // East Asian Wide / CJK / Fullwidth / Emoji.
    if ((rune >= 0x1100 && rune <= 0x115F) ||
        rune == 0x231A ||
        rune == 0x231B ||
        rune == 0x2329 ||
        rune == 0x232A ||
        (rune >= 0x23E9 && rune <= 0x23EC) ||
        rune == 0x23F0 ||
        rune == 0x23F3 ||
        rune == 0x25FD ||
        rune == 0x25FE ||
        rune == 0x2614 ||
        rune == 0x2615 ||
        (rune >= 0x2648 && rune <= 0x2653) ||
        rune == 0x267F ||
        rune == 0x2693 ||
        rune == 0x26A1 ||
        rune == 0x26AA ||
        rune == 0x26AB ||
        rune == 0x26BD ||
        rune == 0x26BE ||
        rune == 0x26C4 ||
        rune == 0x26C5 ||
        rune == 0x26CE ||
        rune == 0x26D4 ||
        rune == 0x26EA ||
        rune == 0x26F2 ||
        rune == 0x26F3 ||
        rune == 0x26F5 ||
        rune == 0x26FA ||
        rune == 0x26FD ||
        rune == 0x2705 ||
        rune == 0x270A ||
        rune == 0x270B ||
        rune == 0x2728 ||
        rune == 0x274C ||
        rune == 0x274E ||
        (rune >= 0x2753 && rune <= 0x2755) ||
        rune == 0x2757 ||
        (rune >= 0x2795 && rune <= 0x2797) ||
        rune == 0x27B0 ||
        rune == 0x27BF ||
        rune == 0x2B1B ||
        rune == 0x2B1C ||
        rune == 0x2B50 ||
        rune == 0x2B55 ||
        (rune >= 0x2E80 && rune <= 0x303E) ||
        (rune >= 0x3040 && rune <= 0x3247) ||
        (rune >= 0x3250 && rune <= 0x4DBF) ||
        (rune >= 0x4E00 && rune <= 0xA4CF) ||
        (rune >= 0xA960 && rune <= 0xA97F) ||
        (rune >= 0xAC00 && rune <= 0xD7A3) ||
        (rune >= 0xF900 && rune <= 0xFAFF) ||
        (rune >= 0xFE10 && rune <= 0xFE19) ||
        (rune >= 0xFE30 && rune <= 0xFE6F) ||
        (rune >= 0xFF01 && rune <= 0xFF60) ||
        (rune >= 0xFFE0 && rune <= 0xFFE6) ||
        (rune >= 0x1B000 && rune <= 0x1B2FF) ||
        rune == 0x1F004 ||
        rune == 0x1F0CF ||
        rune == 0x1F18E ||
        (rune >= 0x1F191 && rune <= 0x1F19A) ||
        (rune >= 0x1F200 && rune <= 0x1F2FF) ||
        (rune >= 0x1F300 && rune <= 0x1F64F) ||
        (rune >= 0x1F680 && rune <= 0x1F6FF) ||
        (rune >= 0x1F900 && rune <= 0x1FAFF) ||
        (rune >= 0x20000 && rune <= 0x2FFFD) ||
        (rune >= 0x30000 && rune <= 0x3FFFD)) {
      return 2;
    }

    return 1;
  }

  static int displayWidth(String s) {
    if (s.isEmpty) return 0;
    final stripped = s.contains('\x1B') ? s.replaceAll(_csiRegex, '') : s;
    var total = 0;
    for (final rune in stripped.runes) {
      total += runeDisplayWidth(rune);
    }
    return total;
  }

  static String padRightVisible(String s, int targetWidth) {
    final len = visibleLength(s);
    if (len >= targetWidth) return s;
    return '$s${' ' * (targetWidth - len)}';
  }

  static int visibleLength(String s) => displayWidth(s);

  static String truncate(String s, int maxLen) {
    if (maxLen <= 1 || s.length <= maxLen) return s;
    return '${s.substring(0, maxLen - 1)}…';
  }

  static String progressBar(
    int posMs,
    int durMs,
    CliPalette pal, {
    int width = 32,
  }) {
    final ratio = durMs > 0 ? (posMs / durMs).clamp(0.0, 1.0) : 0.0;
    final filled = (ratio * width).round().clamp(0, width);
    final left = filled > 0 ? '━' * filled : '';
    final right = width - filled > 0 ? '─' * (width - filled) : '';
    return '${pal.accent(left)}${pal.bright('●')}${pal.dim(right)}';
  }

  static const List<String> _spinnerFrames = [
    '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏',
  ];

  static const List<String> _meterGlyphs = [
    '▁', '▂', '▃', '▄', '▅', '▆', '▇', '█',
  ];

  static String spinnerFrame(int tick) =>
      _spinnerFrames[((tick % _spinnerFrames.length) + _spinnerFrames.length) %
          _spinnerFrames.length];

  static String gradientProgressBar(
    int posMs,
    int durMs,
    CliPalette pal, {
    int width = 32,
    int bufferedMs = 0,
    bool live = false,
    int frameTick = 0,
  }) {
    if (width <= 0) return '';
    final w = width.clamp(1, 200);
    final sb = StringBuffer();
    int? prevR, prevG, prevB;
    bool prevBold = false;

    void writeCell(int r, int g, int b, String ch, {bool isBold = false}) {
      if (!_ansiEnabled) {
        sb.write(ch);
        return;
      }
      if (prevR != r || prevG != g || prevB != b || prevBold != isBold) {
        if (prevBold && !isBold) {
          sb.write('\x1B[22;38;2;$r;$g;${b}m');
        } else {
          final prefix = isBold ? '\x1B[1;38;2;' : '\x1B[38;2;';
          sb.write('$prefix$r;$g;${b}m');
        }
        prevR = r;
        prevG = g;
        prevB = b;
        prevBold = isBold;
      }
      sb.write(ch);
    }

    final isLiquidGlass = pal.name == 'Liquid Glass';
    final (unfilledR, unfilledG, unfilledB) =
        isLiquidGlass ? (78, 94, 122) : (90, 98, 118);

    if (live) {
      final period = max(1, (w - 1) * 2);
      final rawPhase = w <= 1 ? 0 : (frameTick.abs() % period);
      final center = w <= 1
          ? 0.0
          : (rawPhase <= w - 1 ? rawPhase : period - rawPhase).toDouble();
      final centerIdx = center.round().clamp(0, w - 1);

      for (var i = 0; i < w; i++) {
        if (i == centerIdx) {
          writeCell(
            isLiquidGlass ? 250 : 245,
            isLiquidGlass ? 253 : 250,
            255,
            '◉',
            isBold: true,
          );
          continue;
        }
        final dist = (i - center).abs();
        final wave = 0.5 + 0.5 * sin(frameTick * 0.35 - i * 0.42);
        if (dist <= 2.5 || wave > 0.72) {
          final mix = (i / max(1, w - 1)).clamp(0.0, 1.0);
          final (r, g, b) = isLiquidGlass
              ? _multiStopRgb(_liquidPrismBarStops, mix)
              : (
                  (pal.pr + (pal.ar - pal.pr) * mix).round().clamp(0, 255),
                  (pal.pg + (pal.ag - pal.pg) * mix).round().clamp(0, 255),
                  (pal.pb + (pal.ab - pal.pb) * mix).round().clamp(0, 255),
                );
          writeCell(r, g, b, '━');
        } else if (dist <= 5.2 || wave > 0.42) {
          final r = isLiquidGlass
              ? 144
              : (pal.sr * 0.65 + pal.br * 0.35).round().clamp(50, 255);
          final g = isLiquidGlass
              ? 182
              : (pal.sg * 0.65 + pal.bg * 0.35).round().clamp(50, 255);
          final b = isLiquidGlass
              ? 234
              : (pal.sb * 0.65 + pal.bb * 0.35).round().clamp(60, 255);
          writeCell(r, g, b, '╍');
        } else {
          writeCell(unfilledR, unfilledG, unfilledB, '─');
        }
      }
      if (_ansiEnabled) sb.write('\x1B[0m');
      return sb.toString();
    }

    if (w == 1) {
      return isLiquidGlass
          ? rgb(250, 253, 255, '◉', isBold: true)
          : pal.bright('◉', bold: true);
    }

    final ratio = durMs > 0 ? (posMs / durMs).clamp(0.0, 1.0) : 0.0;
    final thumbIdx = (ratio * (w - 1)).round().clamp(0, w - 1);
    final bufEndMs = durMs > 0
        ? (posMs.clamp(0, durMs) + max(0, bufferedMs)).clamp(0, durMs)
        : 0;
    final bufIdx = durMs > 0
        ? ((bufEndMs / durMs) * (w - 1)).round().clamp(thumbIdx, w - 1)
        : thumbIdx;

    for (var i = 0; i < w; i++) {
      if (i < thumbIdx) {
        final t = thumbIdx <= 1 ? 1.0 : i / (thumbIdx - 1);
        final (r, g, b) = isLiquidGlass
            ? _multiStopRgb(_liquidPrismBarStops, t)
            : (
                (pal.pr + (pal.ar - pal.pr) * t).round().clamp(0, 255),
                (pal.pg + (pal.ag - pal.pg) * t).round().clamp(0, 255),
                (pal.pb + (pal.ab - pal.pb) * t).round().clamp(0, 255),
              );
        writeCell(r, g, b, '━');
      } else if (i == thumbIdx) {
        final (tr, tg, tb) = isLiquidGlass
            ? (250, 253, 255)
            : (
                min(255, (pal.ar * 0.35 + 245 * 0.65).round()),
                min(255, (pal.ag * 0.35 + 250 * 0.65).round()),
                min(255, (pal.ab * 0.35 + 255 * 0.65).round()),
              );
        writeCell(tr, tg, tb, '◉', isBold: true);
      } else if (bufferedMs > 0 && i <= bufIdx) {
        final shimmer =
            0.88 + 0.28 * (0.5 + 0.5 * sin(frameTick * 0.42 - i * 0.55));
        final r = isLiquidGlass
            ? (118 * shimmer + 32).round().clamp(90, 238)
            : (pal.br * shimmer + 24).round().clamp(72, 235);
        final g = isLiquidGlass
            ? (162 * shimmer + 36).round().clamp(110, 245)
            : (pal.bg * shimmer + 28).round().clamp(76, 238);
        final b = isLiquidGlass
            ? (204 * shimmer + 42).round().clamp(140, 255)
            : (pal.bb * shimmer + 34).round().clamp(88, 245);
        writeCell(r, g, b, '╍');
      } else {
        writeCell(unfilledR, unfilledG, unfilledB, '─');
      }
    }
    if (_ansiEnabled) sb.write('\x1B[0m');
    return sb.toString();
  }

  static const List<(double, (int, int, int))> _liquidPrismBarStops = [
    (0.00, (110, 238, 255)), // Ice-cyan
    (0.36, (232, 246, 255)), // Pearl sheen
    (0.72, (172, 168, 255)), // Iridescent lavender
    (1.00, (255, 188, 170)), // Rose-amber caustic glint
  ];

  static const List<(double, (int, int, int))> _fresnelTopStops = [
    (0.00, (240, 250, 255)), // Luminous ice-white left catchlight
    (0.22, (148, 224, 252)), // Optical ice-cyan
    (0.56, (110, 158, 208)), // Frosted steel-cyan rim
    (0.84, (154, 172, 246)), // Subtle violet dispersion
    (1.00, (188, 226, 255)), // Right cyan glint
  ];

  static const List<(double, (int, int, int))> _fresnelBottomStops = [
    (0.00, (118, 152, 200)), // Cool steel-indigo left edge
    (0.34, (112, 166, 214)), // Frosted glass bevel
    (0.72, (156, 214, 248)), // Specular cyan bloom
    (0.90, (202, 234, 255)), // Luminous right catchlight
    (1.00, (190, 184, 246)), // Subtle lavender prism tip
  ];

  static const List<(double, (int, int, int))> _crimsonBorderStops = [
    (0.00, (255, 134, 156)),
    (0.45, (255, 77, 109)),
    (1.00, (226, 60, 96)),
  ];

  static (int, int, int) _multiStopRgb(
    List<(double, (int, int, int))> stops,
    double t,
  ) {
    final k = t.clamp(0.0, 1.0);
    for (var i = 1; i < stops.length; i++) {
      if (k <= stops[i].$1) {
        final (t0, c0) = stops[i - 1];
        final (t1, c1) = stops[i];
        final span = max(1e-6, t1 - t0);
        final f = ((k - t0) / span).clamp(0.0, 1.0);
        return (
          (c0.$1 + (c1.$1 - c0.$1) * f).round().clamp(0, 255),
          (c0.$2 + (c1.$2 - c0.$2) * f).round().clamp(0, 255),
          (c0.$3 + (c1.$3 - c0.$3) * f).round().clamp(0, 255),
        );
      }
    }
    return stops.last.$2;
  }

  static void _writeBorderSpan(
    StringBuffer sb,
    String text,
    int startCol,
    int totalWidth,
    CliPalette pal, {
    required bool isTop,
    required bool crimson,
  }) {
    if (text.isEmpty) return;
    if (!_ansiEnabled) {
      sb.write(text);
      return;
    }
    if (!crimson && pal.name != 'Liquid Glass') {
      sb.write(pal.border(text));
      return;
    }
    final stops = crimson
        ? _crimsonBorderStops
        : (isTop ? _fresnelTopStops : _fresnelBottomStops);
    int? prevR, prevG, prevB;
    final denom = max(1, totalWidth - 1);
    for (var i = 0; i < text.length; i++) {
      final t = totalWidth <= 1 ? 0.0 : (startCol + i) / denom;
      final (r, g, b) = _multiStopRgb(stops, t);
      if (prevR != r || prevG != g || prevB != b) {
        sb.write('\x1B[38;2;$r;$g;${b}m');
        prevR = r;
        prevG = g;
        prevB = b;
      }
      sb.write(text[i]);
    }
    sb.write('\x1B[0m');
  }

  static String _styleBorderLabel(
    String label,
    CliPalette pal, {
    required bool crimson,
    required bool isPrimary,
    bool isMutedFooter = false,
  }) {
    if (label.contains('\x1B[')) {
      return (_ansiEnabled && !label.endsWith('\x1B[0m'))
          ? '$label\x1B[0m'
          : label;
    }
    if (crimson) {
      return isMutedFooter ? pal.crimson(label) : pal.crimson(label, bold: isPrimary);
    }
    if (isMutedFooter) {
      return pal.name == 'Liquid Glass'
          ? rgb(150, 174, 206, label)
          : pal.dim(label);
    }
    if (isPrimary) {
      return pal.name == 'Liquid Glass'
          ? rgb(240, 248, 255, label, isBold: true)
          : pal.primary(label, bold: true);
    }
    return pal.name == 'Liquid Glass'
        ? rgb(146, 230, 255, label)
        : pal.accent(label);
  }

  /// Renders a Liquid Glass 2.0 top box border (`╭...╮`) with a smooth
  /// horizontal Fresnel specular gradient (or palette/crimson border),
  /// guaranteeing exact visible width [width].
  static String glassBorderTop(
    int width,
    CliPalette pal, {
    String? title,
    String? rightBadge,
    bool crimson = false,
  }) =>
      _glassHorizontalBorder(
        width,
        pal,
        leftCap: '╭',
        rightCap: '╮',
        isTop: true,
        leftLabel: title,
        rightLabel: rightBadge,
        crimson: crimson,
      );

  /// Renders a Liquid Glass 2.0 bottom box border (`╰...╯`) with a matching
  /// bottom specular bevel, guaranteeing exact visible width [width].
  static String glassBorderBottom(
    int width,
    CliPalette pal, {
    String? footer,
    bool crimson = false,
  }) =>
      _glassHorizontalBorder(
        width,
        pal,
        leftCap: '╰',
        rightCap: '╯',
        isTop: false,
        leftLabel: footer,
        rightLabel: null,
        crimson: crimson,
      );

  static String _glassHorizontalBorder(
    int width,
    CliPalette pal, {
    required String leftCap,
    required String rightCap,
    required bool isTop,
    String? leftLabel,
    String? rightLabel,
    required bool crimson,
  }) {
    if (width <= 0) return '';
    final sb = StringBuffer();
    if (width == 1) {
      _writeBorderSpan(sb, leftCap, 0, 1, pal, isTop: isTop, crimson: crimson);
      return sb.toString();
    }
    if (width == 2) {
      _writeBorderSpan(
        sb,
        '$leftCap$rightCap',
        0,
        2,
        pal,
        isTop: isTop,
        crimson: crimson,
      );
      return sb.toString();
    }

    final innerW = width - 2;
    var left = leftLabel != null && visibleLength(leftLabel.trim()) > 0
        ? leftLabel.trim()
        : null;
    var right = rightLabel != null && visibleLength(rightLabel.trim()) > 0
        ? rightLabel.trim()
        : null;

    if (innerW < 6 || (left == null && right == null)) {
      _writeBorderSpan(
        sb,
        '$leftCap${'─' * innerW}$rightCap',
        0,
        width,
        pal,
        isTop: isTop,
        crimson: crimson,
      );
      return sb.toString();
    }

    if (left != null && right != null) {
      final rVis0 = visibleLength(right);
      if (innerW < rVis0 + 9) {
        right = null;
      }
    }

    if (left != null && right != null) {
      final rVis = visibleLength(right);
      final maxLeft = max(2, innerW - rVis - 7);
      if (visibleLength(left) > maxLeft) {
        left = truncateVisible(left, maxLeft);
      }
      final lVis = visibleLength(left);
      final midDashes = max(1, innerW - 6 - lVis - rVis);

      _writeBorderSpan(sb, '$leftCap─', 0, width, pal, isTop: isTop, crimson: crimson);
      sb.write(' ');
      sb.write(
        _styleBorderLabel(
          left,
          pal,
          crimson: crimson,
          isPrimary: isTop,
          isMutedFooter: !isTop,
        ),
      );
      sb.write(' ');
      _writeBorderSpan(
        sb,
        '─' * midDashes,
        4 + lVis,
        width,
        pal,
        isTop: isTop,
        crimson: crimson,
      );
      sb.write(' ');
      sb.write(
        _styleBorderLabel(
          right,
          pal,
          crimson: crimson,
          isPrimary: false,
        ),
      );
      sb.write(' ');
      _writeBorderSpan(
        sb,
        '─$rightCap',
        width - 2,
        width,
        pal,
        isTop: isTop,
        crimson: crimson,
      );
      return sb.toString();
    }

    if (left != null) {
      final maxLeft = max(2, innerW - 4);
      if (visibleLength(left) > maxLeft) {
        left = truncateVisible(left, maxLeft);
      }
      final lVis = visibleLength(left);
      final rightDashes = max(1, innerW - 3 - lVis);

      _writeBorderSpan(sb, '$leftCap─', 0, width, pal, isTop: isTop, crimson: crimson);
      sb.write(' ');
      sb.write(
        _styleBorderLabel(
          left,
          pal,
          crimson: crimson,
          isPrimary: isTop,
          isMutedFooter: !isTop,
        ),
      );
      sb.write(' ');
      _writeBorderSpan(
        sb,
        '${'─' * rightDashes}$rightCap',
        4 + lVis,
        width,
        pal,
        isTop: isTop,
        crimson: crimson,
      );
      return sb.toString();
    }

    final rb = right!;
    final maxRight = max(2, innerW - 4);
    final clippedRight =
        visibleLength(rb) > maxRight ? truncateVisible(rb, maxRight) : rb;
    final rVis = visibleLength(clippedRight);
    final leftDashes = max(1, innerW - 3 - rVis);

    _writeBorderSpan(
      sb,
      '$leftCap${'─' * leftDashes}',
      0,
      width,
      pal,
      isTop: isTop,
      crimson: crimson,
    );
    sb.write(' ');
    sb.write(
      _styleBorderLabel(
        clippedRight,
        pal,
        crimson: crimson,
        isPrimary: false,
      ),
    );
    sb.write(' ');
    _writeBorderSpan(
      sb,
      '─$rightCap',
      width - 2,
      width,
      pal,
      isTop: isTop,
      crimson: crimson,
    );
    return sb.toString();
  }

  /// Renders a frosted optical Liquid Glass capsule pill.
  /// Inactive uses `bgRgb(24, 30, 44)`; active uses `bgRgb(54, 74, 106)`
  /// with crisp white bold text; [prismatic] adds cyan/lavender rim accents.
  static String glassPill(
    String text,
    CliPalette pal, {
    bool active = false,
    bool prismatic = false,
  }) {
    final clean = text.trim();
    if (clean.isEmpty) return '';
    if (!_ansiEnabled) {
      return active ? '[$clean]' : ' $clean ';
    }

    final (bgR, bgG, bgB) = active ? (54, 74, 106) : (24, 30, 44);
    final (fgR, fgG, fgB) = active
        ? (255, 255, 255)
        : (pal.name == 'Liquid Glass' ? (184, 204, 232) : (pal.pr, pal.pg, pal.pb));

    if (!prismatic) {
      return bgRgb(
        bgR,
        bgG,
        bgB,
        ' $clean ',
        fr: fgR,
        fg: fgG,
        fb: fgB,
        isBold: active,
      );
    }

    final (lr, lg, lb) = active ? (164, 244, 255) : (116, 214, 246);
    final (rr, rg, rb) = active ? (206, 198, 255) : (152, 162, 234);
    final boldPrefix = active ? '1;' : '';
    return '\x1B[38;2;$lr;$lg;$lb;48;2;$bgR;$bgG;${bgB}m▏'
        '\x1B[${boldPrefix}38;2;$fgR;$fgG;${fgB}m$clean'
        '\x1B[22;38;2;$rr;$rg;$rb;48;2;$bgR;$bgG;${bgB}m▕\x1B[0m';
  }

  /// Renders a frosted translucent dark-glass surface row padded/clipped
  /// to exact visible [width] for floating docks and modal overlays.
  static String glassSurfaceRow(
    String content,
    int width,
    CliPalette pal, {
    bool highlighted = false,
    bool topMeniscus = false,
  }) {
    if (width <= 0) return '';
    final fitted = fitVisible(content, width);
    if (!_ansiEnabled) return fitted;

    final (int bgR, int bgG, int bgB) = switch (pal.name) {
      'Liquid Glass' => highlighted
          ? (34, 52, 78)
          : (topMeniscus ? (20, 30, 48) : (14, 20, 32)),
      'OLED Midnight' => highlighted
          ? (26, 38, 58)
          : (topMeniscus ? (10, 14, 24) : (5, 7, 12)),
      'Neon Synthwave' => highlighted
          ? (48, 20, 74)
          : (topMeniscus ? (28, 12, 44) : (20, 10, 32)),
      'Amber Hi-Fi' => highlighted
          ? (52, 34, 18)
          : (topMeniscus ? (32, 20, 12) : (22, 15, 10)),
      _ => () {
          final scale = highlighted ? 0.24 : (topMeniscus ? 0.14 : 0.10);
          return (
            (pal.pr * scale).round().clamp(8, 64),
            (pal.pg * scale).round().clamp(8, 64),
            (pal.pb * scale).round().clamp(12, 78),
          );
        }(),
    };
    final (fgR, fgG, fgB) = highlighted
        ? (246, 250, 255)
        : (topMeniscus ? (230, 240, 252) : (218, 228, 244));
    final boldPrefix = highlighted ? '1;' : '';
    final baseSeq =
        '\x1B[${boldPrefix}38;2;$fgR;$fgG;$fgB;48;2;$bgR;$bgG;${bgB}m';
    final bgOnly = '48;2;$bgR;$bgG;$bgB';

    final rebased = fitted
        .replaceAll('\x1B[0m', '\x1B[0m$baseSeq')
        .replaceAll('\x1B[m', '\x1B[m$baseSeq')
        .replaceAll('\x1B[0;', '\x1B[0;$bgOnly;');
    return '$baseSeq$rebased\x1B[0m';
  }

  static String volumeMeter(
    double volume,
    CliPalette pal, {
    bool muted = false,
    int bars = 8,
  }) {
    final count = bars.clamp(1, 32);
    final v = volume.clamp(0.0, 1.0);
    final active = muted || v <= 0.001
        ? 0
        : (v * count).round().clamp(1, count);
    final sb = StringBuffer();
    for (var i = 0; i < count; i++) {
      final glyphIdx = (((i + 1) * _meterGlyphs.length) / count)
              .ceil()
              .clamp(1, _meterGlyphs.length) -
          1;
      final glyph = _meterGlyphs[glyphIdx];
      if (i < active) {
        final ratio = count <= 1 ? 1.0 : i / (count - 1);
        if (ratio > 0.85) {
          sb.write(rgb(255, 92, 118, glyph));
        } else if (ratio > 0.68) {
          sb.write(rgb(255, 204, 80, glyph));
        } else {
          final t = (ratio / 0.68).clamp(0.0, 1.0);
          final r = (pal.pr + (pal.ar - pal.pr) * t).round().clamp(0, 255);
          final g = (pal.pg + (pal.ag - pal.pg) * t).round().clamp(0, 255);
          final b = (pal.pb + (pal.ab - pal.pb) * t).round().clamp(0, 255);
          sb.write(rgb(r, g, b, glyph));
        }
      } else {
        sb.write(pal.dim(glyph));
      }
    }
    if (muted) {
      sb.write(' ${pal.crimson('[MUTE]', bold: true)}');
    }
    return sb.toString();
  }

  static void box(
    List<String> lines, {
    required CliPalette palette,
    String? title,
    bool crimsonBorder = false,
  }) {
    final w = (width - 2).clamp(64, 112);
    final inner = w - 2;
    String border(String s) => crimsonBorder
        ? rgb(255, 77, 109, s)
        : palette.border(s);

    if (title != null && title.isNotEmpty) {
      final cleanTitle = ' $title ';
      final visLen = visibleLength(cleanTitle);
      final dashCount = (inner - visLen - 1).clamp(1, inner);
      stdout.writeln(
        '${border('╭─')}${palette.primary(cleanTitle, bold: true)}${border('${'─' * dashCount}╮')}',
      );
    } else {
      stdout.writeln(border('╭${'─' * inner}╮'));
    }

    for (final rawLine in lines) {
      final clipped = visibleLength(rawLine) > inner - 2
          ? truncateVisible(rawLine, inner - 2)
          : rawLine;
      final padded = padRightVisible(clipped, inner - 2);
      stdout.writeln('${border('│')} $padded ${border('│')}');
    }
    stdout.writeln(border('╰${'─' * inner}╯'));
  }

  static String fitVisible(String s, int targetWidth) {
    if (targetWidth <= 0) return '';
    final vis = visibleLength(s);
    if (vis == targetWidth) return s;
    if (vis < targetWidth) {
      final resetTail =
          (_ansiEnabled && s.contains('\x1B[') && !s.endsWith('\x1B[0m'))
              ? '\x1B[0m'
              : '';
      return '$s$resetTail${' ' * (targetWidth - vis)}';
    }
    final clipped = truncateVisible(s, targetWidth);
    final clippedVis = visibleLength(clipped);
    return clippedVis < targetWidth
        ? '$clipped${' ' * (targetWidth - clippedVis)}'
        : clipped;
  }

  static String truncateVisible(String s, int maxVisible) {
    if (maxVisible <= 0) return '';
    if (displayWidth(s) <= maxVisible) return s;
    if (maxVisible == 1) return '…';
    final limit = maxVisible - 1;
    final buf = StringBuffer();
    var vis = 0;
    var i = 0;
    var hasAnsi = false;
    while (i < s.length) {
      final m = _csiRegex.matchAsPrefix(s, i);
      if (m != null) {
        buf.write(m.group(0));
        hasAnsi = true;
        i = m.end;
        continue;
      }
      final cu = s.codeUnitAt(i);
      int rune;
      int charLen;
      if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < s.length) {
        final nextCu = s.codeUnitAt(i + 1);
        if (nextCu >= 0xDC00 && nextCu <= 0xDFFF) {
          rune = 0x10000 + ((cu - 0xD800) << 10) + (nextCu - 0xDC00);
          charLen = 2;
        } else {
          rune = cu;
          charLen = 1;
        }
      } else {
        rune = cu;
        charLen = 1;
      }

      final w = runeDisplayWidth(rune);
      if (w == 0) {
        buf.write(s.substring(i, i + charLen));
        i += charLen;
        continue;
      }
      if (vis + w > limit) {
        buf.write('…');
        if (_ansiEnabled && (hasAnsi || s.contains('\x1B['))) {
          buf.write('\x1B[0m');
        }
        break;
      }
      buf.write(s.substring(i, i + charLen));
      vis += w;
      i += charLen;
    }
    return buf.toString();
  }
}

class CliPalette {
  const CliPalette({
    required this.name,
    required this.pr,
    required this.pg,
    required this.pb,
    required this.sr,
    required this.sg,
    required this.sb,
    required this.ar,
    required this.ag,
    required this.ab,
    required this.br,
    required this.bg,
    required this.bb,
  });

  final String name;
  final int pr, pg, pb;
  final int sr, sg, sb;
  final int ar, ag, ab;
  final int br, bg, bb;

  static const liquidGlass = CliPalette(
    name: 'Liquid Glass',
    pr: 172, pg: 230, pb: 255,
    sr: 144, sg: 168, sb: 255,
    ar: 96, ag: 238, ab: 255,
    br: 118, bg: 148, bb: 182,
  );

  static const synthwave = CliPalette(
    name: 'Neon Synthwave',
    pr: 255, pg: 62, pb: 207,
    sr: 0, sg: 245, sb: 255,
    ar: 255, ag: 140, ab: 66,
    br: 155, bg: 66, bb: 214,
  );

  static const oledMidnight = CliPalette(
    name: 'OLED Midnight',
    pr: 220, pg: 236, pb: 255,
    sr: 72, sg: 148, sb: 255,
    ar: 90, ag: 215, ab: 255,
    br: 56, bg: 84, bb: 128,
  );

  static const amberHifi = CliPalette(
    name: 'Amber Hi-Fi',
    pr: 255, pg: 190, pb: 70,
    sr: 255, sg: 138, sb: 64,
    ar: 255, ag: 224, ab: 122,
    br: 152, bg: 106, bb: 52,
  );

  static CliPalette fromAccentRgb(
    int r,
    int g,
    int b, {
    String name = 'Chameleon',
  }) {
    final cr = r.clamp(0, 255);
    final cg = g.clamp(0, 255);
    final cb = b.clamp(0, 255);
    final (hRaw, sRaw, lRaw) = _rgbToHsl(cr, cg, cb);

    final monochrome = sRaw < 0.14;
    final h = monochrome ? 204.0 : hRaw;
    final baseS = monochrome ? 0.34 : sRaw.clamp(0.48, 0.92);
    final baseL = lRaw.clamp(0.62, 0.78);

    final (pr, pg, pb) = _ensureReadableRgb(
      _hslToRgb(h, baseS, baseL),
      minLuma: 150,
    );
    final (sr, sg, sb) = _ensureReadableRgb(
      _hslToRgb(
        (h + 40.0) % 360.0,
        (baseS * 0.95).clamp(0.42, 0.90),
        (baseL + 0.03).clamp(0.60, 0.80),
      ),
      minLuma: 144,
    );
    final (ar, ag, ab) = _ensureReadableRgb(
      _hslToRgb(
        (h - 28.0 + 360.0) % 360.0,
        (baseS + 0.12).clamp(0.54, 0.96),
        (baseL + 0.08).clamp(0.66, 0.84),
      ),
      minLuma: 162,
    );
    final (br, bg, bb) = _clampLumaRange(
      _hslToRgb(h, (baseS * 0.58).clamp(0.20, 0.65), 0.48),
      minLuma: 92,
      maxLuma: 170,
    );

    return CliPalette(
      name: name,
      pr: pr, pg: pg, pb: pb,
      sr: sr, sg: sg, sb: sb,
      ar: ar, ag: ag, ab: ab,
      br: br, bg: bg, bb: bb,
    );
  }

  static double _luma(int r, int g, int b) => 0.299 * r + 0.587 * g + 0.114 * b;

  static (int, int, int) _ensureReadableRgb(
    (int, int, int) c, {
    required double minLuma,
  }) {
    var (r, g, b) = c;
    final l = _luma(r, g, b);
    if (l >= minLuma) {
      return (r.clamp(0, 255), g.clamp(0, 255), b.clamp(0, 255));
    }
    final denom = max(1.0, 250.0 - l);
    final t = ((minLuma - l) / denom).clamp(0.0, 1.0);
    r = (r + (248 - r) * t).round().clamp(0, 255);
    g = (g + (250 - g) * t).round().clamp(0, 255);
    b = (b + (255 - b) * t).round().clamp(0, 255);
    return (r, g, b);
  }

  static (int, int, int) _clampLumaRange(
    (int, int, int) c, {
    required double minLuma,
    required double maxLuma,
  }) {
    final (r0, g0, b0) = _ensureReadableRgb(c, minLuma: minLuma);
    final l = _luma(r0, g0, b0);
    if (l <= maxLuma) return (r0, g0, b0);
    final scale = maxLuma / max(1.0, l);
    return (
      (r0 * scale).round().clamp(0, 255),
      (g0 * scale).round().clamp(0, 255),
      (b0 * scale).round().clamp(0, 255),
    );
  }

  static (double, double, double) _rgbToHsl(int r, int g, int b) {
    final rf = r / 255.0;
    final gf = g / 255.0;
    final bf = b / 255.0;
    final maxC = max(rf, max(gf, bf));
    final minC = min(rf, min(gf, bf));
    final l = (maxC + minC) * 0.5;
    final d = maxC - minC;
    if (d < 1e-6) return (0.0, 0.0, l);
    final s = l > 0.5 ? d / (2.0 - maxC - minC) : d / (maxC + minC);
    double h;
    if (maxC == rf) {
      h = 60.0 * (((gf - bf) / d) % 6.0);
    } else if (maxC == gf) {
      h = 60.0 * (((bf - rf) / d) + 2.0);
    } else {
      h = 60.0 * (((rf - gf) / d) + 4.0);
    }
    if (h < 0) h += 360.0;
    return (h, s.clamp(0.0, 1.0), l.clamp(0.0, 1.0));
  }

  static (int, int, int) _hslToRgb(double h, double s, double l) {
    final c = (1.0 - (2.0 * l - 1.0).abs()) * s;
    final hp = (h % 360.0) / 60.0;
    final x = c * (1.0 - ((hp % 2.0) - 1.0).abs());
    final m = l - c * 0.5;
    double rf = 0, gf = 0, bf = 0;
    if (hp < 1.0) {
      rf = c;
      gf = x;
    } else if (hp < 2.0) {
      rf = x;
      gf = c;
    } else if (hp < 3.0) {
      gf = c;
      bf = x;
    } else if (hp < 4.0) {
      gf = x;
      bf = c;
    } else if (hp < 5.0) {
      rf = x;
      bf = c;
    } else {
      rf = c;
      bf = x;
    }
    return (
      ((rf + m) * 255.0).round().clamp(0, 255),
      ((gf + m) * 255.0).round().clamp(0, 255),
      ((bf + m) * 255.0).round().clamp(0, 255),
    );
  }

  String primary(String s, {bool bold = false}) =>
      CliConsole.rgb(pr, pg, pb, s, isBold: bold);
  String secondary(String s, {bool bold = false}) =>
      CliConsole.rgb(sr, sg, sb, s, isBold: bold);
  String accent(String s, {bool bold = false}) =>
      CliConsole.rgb(ar, ag, ab, s, isBold: bold);
  String border(String s) => CliConsole.rgb(br, bg, bb, s);
  String bright(String s, {bool bold = false}) =>
      CliConsole.rgb(240, 245, 255, s, isBold: bold);
  String muted(String s) => CliConsole.rgb(138, 148, 168, s);
  String dim(String s) => CliConsole.rgb(90, 98, 118, s);
  String ok(String s) => CliConsole.rgb(80, 227, 164, s);
  String warn(String s) => CliConsole.rgb(255, 204, 80, s);
  String err(String s) => CliConsole.rgb(255, 92, 118, s);
  String crimson(String s, {bool bold = false}) =>
      CliConsole.rgb(255, 77, 109, s, isBold: bold);
}

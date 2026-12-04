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

/// Initializes Windows `cmd.exe` and `PowerShell` terminals for UTF-8
/// Cyrillic output and 24-bit TrueColor ANSI escape sequences, and exposes
/// Claude Code / Antigravity CLI inspired palette & formatting helpers.
class CliConsole {
  CliConsole._();

  static bool _initialized = false;
  static bool _ansiEnabled = true;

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

  static int cellPixelWidth =
      Platform.environment.containsKey('WT_SESSION') ? 10 : 8;
  static int cellPixelHeight =
      Platform.environment.containsKey('WT_SESSION') ? 20 : 16;
  static double get cellAspect =>
      (cellPixelHeight / max(1, cellPixelWidth)).clamp(1.4, 2.8);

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

  static CliPalette paletteFor(CliDesignTheme theme) =>
      theme == CliDesignTheme.synthwave
          ? CliPalette.synthwave
          : CliPalette.liquidGlass;

  static String qualityBadge(AudioQualityMode mode, CliPalette pal) {
    return switch (mode) {
      AudioQualityMode.ldac => rgb(255, 213, 79, '[LDAC]', isBold: true),
      AudioQualityMode.ldacPlus => rgb(255, 179, 0, '[LDAC+]', isBold: true),
      AudioQualityMode.noCensure => rgb(255, 77, 109, '[NO CEN]', isBold: true),
      AudioQualityMode.standard => pal.muted('[320K]'),
    };
  }

  static String padRightVisible(String s, int targetWidth) {
    final len = visibleLength(s);
    if (len >= targetWidth) return s;
    return '$s${' ' * (targetWidth - len)}';
  }

  static int visibleLength(String s) {
    return s.replaceAll(RegExp(r'\x1B\[[0-9;?]*[A-Za-z]'), '').length;
  }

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
    if (maxVisible == 1) return s.isNotEmpty ? '…' : '';
    final buf = StringBuffer();
    var vis = 0;
    var i = 0;
    final ansiRe = RegExp(r'\x1B\[[0-9;?]*[A-Za-z]');
    while (i < s.length) {
      final m = ansiRe.matchAsPrefix(s, i);
      if (m != null) {
        buf.write(m.group(0));
        i = m.end;
        continue;
      }
      if (vis >= maxVisible - 1) {
        buf.write('…');
        if (_ansiEnabled) buf.write('\x1B[0m');
        break;
      }
      buf.write(s[i]);
      vis++;
      i++;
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
    pr: 112, pg: 214, pb: 255,
    sr: 162, sg: 155, sb: 254,
    ar: 86, ag: 227, ab: 245,
    br: 74, bg: 112, bb: 148,
  );

  static const synthwave = CliPalette(
    name: 'Neon Synthwave',
    pr: 255, pg: 62, pb: 207,
    sr: 0, sg: 245, sb: 255,
    ar: 255, ag: 140, ab: 66,
    br: 155, bg: 66, bb: 214,
  );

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

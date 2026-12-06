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
          sb.write('\x1B[0;38;2;$r;$g;${b}m');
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

    if (live) {
      final period = max(1, (w - 1) * 2);
      final rawPhase = w <= 1 ? 0 : (frameTick.abs() % period);
      final center = w <= 1
          ? 0.0
          : (rawPhase <= w - 1 ? rawPhase : period - rawPhase).toDouble();
      final centerIdx = center.round().clamp(0, w - 1);

      for (var i = 0; i < w; i++) {
        if (i == centerIdx) {
          writeCell(245, 250, 255, '◉', isBold: true);
          continue;
        }
        final dist = (i - center).abs();
        final wave = 0.5 + 0.5 * sin(frameTick * 0.35 - i * 0.42);
        if (dist <= 2.5 || wave > 0.72) {
          final mix = (i / max(1, w - 1)).clamp(0.0, 1.0);
          final r = (pal.pr + (pal.ar - pal.pr) * mix).round().clamp(0, 255);
          final g = (pal.pg + (pal.ag - pal.pg) * mix).round().clamp(0, 255);
          final b = (pal.pb + (pal.ab - pal.pb) * mix).round().clamp(0, 255);
          writeCell(r, g, b, '━');
        } else if (dist <= 5.2 || wave > 0.42) {
          final r = (pal.sr * 0.65 + pal.br * 0.35).round().clamp(50, 255);
          final g = (pal.sg * 0.65 + pal.bg * 0.35).round().clamp(50, 255);
          final b = (pal.sb * 0.65 + pal.bb * 0.35).round().clamp(60, 255);
          writeCell(r, g, b, '╍');
        } else {
          writeCell(90, 98, 118, '─');
        }
      }
      if (_ansiEnabled) sb.write('\x1B[0m');
      return sb.toString();
    }

    if (w == 1) {
      return pal.bright('◉', bold: true);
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
        final r = (pal.pr + (pal.ar - pal.pr) * t).round().clamp(0, 255);
        final g = (pal.pg + (pal.ag - pal.pg) * t).round().clamp(0, 255);
        final b = (pal.pb + (pal.ab - pal.pb) * t).round().clamp(0, 255);
        writeCell(r, g, b, '━');
      } else if (i == thumbIdx) {
        final tr = min(255, (pal.ar * 0.35 + 245 * 0.65).round());
        final tg = min(255, (pal.ag * 0.35 + 250 * 0.65).round());
        final tb = min(255, (pal.ab * 0.35 + 255 * 0.65).round());
        writeCell(tr, tg, tb, '◉', isBold: true);
      } else if (bufferedMs > 0 && i <= bufIdx) {
        final shimmer =
            0.88 + 0.28 * (0.5 + 0.5 * sin(frameTick * 0.42 - i * 0.55));
        final r = (pal.br * shimmer + 24).round().clamp(72, 235);
        final g = (pal.bg * shimmer + 28).round().clamp(76, 238);
        final b = (pal.bb * shimmer + 34).round().clamp(88, 245);
        writeCell(r, g, b, '╍');
      } else {
        writeCell(90, 98, 118, '─');
      }
    }
    if (_ansiEnabled) sb.write('\x1B[0m');
    return sb.toString();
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

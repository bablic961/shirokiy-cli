import 'dart:math';

import '../cli/player_controller.dart';
import '../terminal/win_console.dart';

enum VisualizerMode {
  horizonPulse,
  synthGrid,
  liquidPrism,
  dualVu,
  crimsonPulse,
  minimalSpecs,
  mirrorWave,
  starfieldPrism;

  String get label => switch (this) {
        VisualizerMode.horizonPulse => 'Horizon Pulse',
        VisualizerMode.synthGrid => 'Synth Grid',
        VisualizerMode.liquidPrism => 'Liquid Prism',
        VisualizerMode.dualVu => 'Dual VU Studio',
        VisualizerMode.crimsonPulse => 'Crimson Pulse',
        VisualizerMode.minimalSpecs => 'Studio Telemetry',
        VisualizerMode.mirrorWave => 'Mirror Wave',
        VisualizerMode.starfieldPrism => 'Starfield Prism',
      };

  VisualizerMode get next =>
      VisualizerMode.values[(index + 1) % VisualizerMode.values.length];

  static VisualizerMode fromStorage(String? raw) {
    final n = raw?.trim().toLowerCase() ?? '';
    for (final m in VisualizerMode.values) {
      if (m.name.toLowerCase() == n) return m;
    }
    return VisualizerMode.horizonPulse;
  }
}

/// 8-mode real-time terminal visualizer tuned for Shirokiy Studio 4.0 TUI.
class StudioVisualizer {
  static const _blocks = [' ', '▁', '▂', '▃', '▄', '▅', '▆', '▇', '█'];
  static const _brailleDots = [
    [0x01, 0x08],
    [0x02, 0x10],
    [0x04, 0x20],
    [0x40, 0x80],
  ];

  final List<double> _levels = List<double>.filled(64, 0.08);
  final List<double> _peaks = List<double>.filled(64, 0.10);
  double _vuL = 0.05;
  double _vuR = 0.05;
  int _frame = 0;

  List<String> renderLines({
    required VisualizerMode mode,
    required PlayerController controller,
    required CliPalette pal,
    required int innerWidth,
    required int rows,
  }) {
    _frame++;
    _stepEnergies(controller);

    final w = innerWidth.clamp(8, 160);
    final h = rows.clamp(1, 24);

    return switch (mode) {
      VisualizerMode.horizonPulse => _renderBars(w, h, controller, pal, crimson: false),
      VisualizerMode.synthGrid => _renderSynthGrid(w, h, controller, pal),
      VisualizerMode.liquidPrism => _renderLiquidBraille(w, h, controller, pal),
      VisualizerMode.dualVu => _renderDualVu(w, h, controller, pal),
      VisualizerMode.crimsonPulse => _renderBars(w, h, controller, pal, crimson: true),
      VisualizerMode.minimalSpecs => _renderTelemetry(w, h, controller, pal),
      VisualizerMode.mirrorWave => _renderMirrorWave(w, h, controller, pal),
      VisualizerMode.starfieldPrism => _renderStarfieldPrism(w, h, controller, pal),
    };
  }

  void _stepEnergies(PlayerController c) {
    final playing = c.isPlaying && c.currentTrack != null && !c.isResolving;
    final t = (c.positionMs / 1000.0) + _frame * 0.065;
    final bitrateFactor = c.currentTrack?.isCdLdac == true ? 1.08 : 0.94;
    final volFactor = (0.35 + c.volume * 0.65).clamp(0.15, 1.0);
    final seed = (c.currentTrack?.title.hashCode ?? 42) & 0xFF;

    for (var i = 0; i < _levels.length; i++) {
      final norm = i / (_levels.length - 1);
      final eqIdx = (norm * 9).round().clamp(0, 9);
      final eqBoost = c.eqEnabled
          ? (1.0 + c.eqGains[eqIdx] / 28.0).clamp(0.55, 1.45)
          : 1.0;

      double target;
      if (!playing) {
        target = 0.05 + 0.03 * sin(_frame * 0.08 + i * 0.3);
      } else {
        final bassBeat = pow((sin(t * 4.2 + seed * 0.05) + 1) * 0.5, 2.2) *
            exp(-norm * 3.0) *
            0.78;
        final midHarmonic =
            (sin(t * 7.1 + i * 0.42 + seed) * 0.5 + 0.5) * 0.46;
        final hiAir =
            (sin(t * 13.7 - i * 0.85) * 0.5 + 0.5) * (0.18 + norm * 0.35);
        target = ((bassBeat + midHarmonic + hiAir) * bitrateFactor * volFactor * eqBoost)
            .clamp(0.06, 0.99);
      }

      final cur = _levels[i];
      _levels[i] = target > cur
          ? cur + (target - cur) * 0.52
          : cur + (target - cur) * 0.24;

      if (_levels[i] >= _peaks[i]) {
        _peaks[i] = _levels[i];
      } else {
        _peaks[i] = (_peaks[i] - 0.025).clamp(0.05, 1.0);
      }
    }

    final avgL = _levels.take(18).fold(0.0, (a, b) => a + b) / 18.0;
    final avgR = _levels.skip(12).take(22).fold(0.0, (a, b) => a + b) / 22.0;
    _vuL = _vuL * 0.55 + avgL * 0.45;
    _vuR = _vuR * 0.55 + avgR * 0.45;
  }

  List<String> _renderBars(
    int w,
    int h,
    PlayerController c,
    CliPalette pal, {
    required bool crimson,
  }) {
    final step = _levels.length / w;
    final out = <String>[];

    for (var row = h - 1; row >= 0; row--) {
      final sb = StringBuffer();
      final rowLow = row / h;
      final rowHigh = (row + 1) / h;

      for (var x = 0; x < w; x++) {
        final idx = (x * step).floor().clamp(0, _levels.length - 1);
        final lvl = _levels[idx];
        final pk = _peaks[idx];

        final (r, g, b) = crimson
            ? (
                255,
                (70 + (1.0 - rowLow) * 90).round().clamp(0, 255),
                (110 - rowLow * 40).round().clamp(0, 255),
              )
            : _gradColor(pal, rowLow, x / w);

        if (pk >= rowLow && pk < rowHigh && pk > lvl + 0.04) {
          sb.write(CliConsole.rgb(255, 226, 128, '▀'));
        } else if (lvl >= rowHigh) {
          sb.write(CliConsole.rgb(r, g, b, '█'));
        } else if (lvl > rowLow) {
          final frac = ((lvl - rowLow) / (rowHigh - rowLow)).clamp(0.0, 1.0);
          final chIdx = (frac * (_blocks.length - 1)).round().clamp(1, 8);
          sb.write(CliConsole.rgb(r, g, b, _blocks[chIdx]));
        } else {
          sb.write(' ');
        }
      }
      out.add(sb.toString());
    }
    return out;
  }

  List<String> _renderSynthGrid(
    int w,
    int h,
    PlayerController c,
    CliPalette pal,
  ) {
    final mid = h ~/ 2;
    final step = _levels.length / w;
    final out = <String>[];

    for (var row = 0; row < h; row++) {
      final sb = StringBuffer();
      final dist = (row - mid).abs();
      for (var x = 0; x < w; x++) {
        final idx = (x * step).floor().clamp(0, _levels.length - 1);
        final ampRows = (_levels[idx] * mid).clamp(0.0, mid.toDouble());
        if (row == mid) {
          sb.write(pal.secondary('━'));
        } else if (dist <= ampRows) {
          final isTip = dist + 1 > ampRows;
          final (r, g, b) = _gradColor(pal, dist / max(1, mid), x / w);
          sb.write(CliConsole.rgb(r, g, b, isTip ? '◆' : '┃'));
        } else {
          sb.write(x % 6 == 0 ? pal.dim('·') : ' ');
        }
      }
      out.add(sb.toString());
    }
    return out;
  }

  List<String> _renderLiquidBraille(
    int w,
    int h,
    PlayerController c,
    CliPalette pal,
  ) {
    final isLiquidGlass = pal.name == 'Liquid Glass';
    final totalSubRows = h * 4;
    final midSub = totalSubRows / 2.0;
    final t = (c.positionMs / 1000.0) + _frame * 0.08;
    final ampScale = c.isPlaying ? (0.4 + c.volume * 0.55) : 0.14;
    final out = <String>[];

    for (var row = 0; row < h; row++) {
      final sb = StringBuffer();
      for (var x = 0; x < w; x++) {
        var mask = 0;
        var dotHits = 0;
        for (var dx = 0; dx < 2; dx++) {
          final px = x * 2 + dx;
          final n = px / (w * 2);
          final yFloat = midSub +
              (sin(t * 4.5 + n * 9.0) * 0.55 +
                      sin(t * 8.2 - n * 16.0) * 0.35 +
                      cos(t * 2.1 + n * 4.0) * 0.15) *
                  midSub *
                  ampScale;
          final targetY = yFloat.round().clamp(0, totalSubRows - 1);
          final localDy = targetY - row * 4;
          if (localDy >= 0 && localDy < 4) {
            mask |= _brailleDots[localDy][dx];
            dotHits++;
          }
          final mirrorY = (totalSubRows - 1 - targetY) - row * 4;
          if (mirrorY >= 0 && mirrorY < 4) {
            mask |= _brailleDots[mirrorY][dx];
            dotHits++;
          }
        }
        final ch = String.fromCharCode(0x2800 + mask);
        final (r, g, b) = isLiquidGlass
            ? _liquidPrismColor(
                row / max(1, h),
                x / max(1, w),
                radialGlow: (dotHits / 4.0) * 0.28,
              )
            : _gradColor(pal, row / max(1, h), x / w);
        sb.write(mask == 0 ? ' ' : CliConsole.rgb(r, g, b, ch));
      }
      out.add(sb.toString());
    }
    return out;
  }

  List<String> _renderDualVu(
    int w,
    int h,
    PlayerController c,
    CliPalette pal,
  ) {
    final meterW = max(3, (w - 11).clamp(3, 90));
    String buildBar(String chLabel, double val) {
      final filled = (val.clamp(0.0, 1.0) * meterW).round();
      final db = val <= 0.01 ? -48.0 : (20 * log(val) / ln10).clamp(-48.0, 0.0);
      final sb = StringBuffer('${pal.bright(chLabel, bold: true)} ');
      for (var i = 0; i < meterW; i++) {
        final ratio = i / meterW;
        if (i < filled) {
          if (ratio > 0.85) {
            sb.write(pal.crimson('▮'));
          } else if (ratio > 0.65) {
            sb.write(pal.warn('▮'));
          } else {
            sb.write(pal.ok('▮'));
          }
        } else {
          sb.write(pal.dim('▯'));
        }
      }
      sb.write(' ${pal.muted('${db.toStringAsFixed(0).padLeft(3)} dB')}');
      final raw = sb.toString();
      return CliConsole.visibleLength(raw) > w
          ? CliConsole.truncateVisible(raw, w)
          : raw;
    }

    final lines = <String>[
      buildBar('L', _vuL),
      buildBar('R', _vuR),
      pal.dim('─' * w),
      if (h > 3)
        ..._renderBars(
          w,
          h - 3,
          c,
          pal,
          crimson: c.qualityMode.isNoCensure,
        ),
    ];
    while (lines.length < h) {
      lines.add('');
    }
    return lines.take(h).toList();
  }

  List<String> _renderTelemetry(
    int w,
    int h,
    PlayerController c,
    CliPalette pal,
  ) {
    final t = c.currentTrack;
    final snap = c.readLiveSpecs();
    final qualityBadge = CliConsole.qualityBadge(c.qualityMode, pal);
    final lines = <String>[
      '${pal.muted('Режим:')}   $qualityBadge ${pal.bright(c.qualityMode.label)}',
      '${pal.muted('Поток:')}   ${pal.accent(c.currentStreamLabel ?? 'ожидание')}',
      '${pal.muted('Аудио:')}   ${snap?.codec ?? '—'} • ${snap?.sampleRateHz != null ? "${snap!.sampleRateHz} Hz" : "—"} • ${snap?.bitrateKbps ?? t?.bitrateKbps ?? "—"} kbps',
      '${pal.muted('EQ:')}      ${c.eqEnabled ? pal.ok('ВКЛ (${c.eqPresetId})') : pal.muted('ВЫКЛ')} • Preamp ${c.eqPreampDb.toStringAsFixed(1)} dB',
      '${pal.muted('Обраб.:')}  Norm=${c.normalizeLoudness ? "ВКЛ" : "ВЫКЛ"} • Trim=${c.trimSilence ? "ВКЛ" : "ВЫКЛ"} • Fade=${c.crossfadeSec}s',
      '${pal.muted('Тема:')}    ${pal.secondary(pal.name)} • Профиль: ${c.profile.label}',
    ];
    while (lines.length < h) {
      lines.add('');
    }
    return lines
        .take(h)
        .map(
          (l) => CliConsole.visibleLength(l) > w
              ? CliConsole.truncateVisible(l, w)
              : l,
        )
        .toList();
  }

  List<String> _renderMirrorWave(
    int w,
    int h,
    PlayerController c,
    CliPalette pal,
  ) {
    final totalSubH = h * 2;
    final centerSub = totalSubH / 2.0;
    final playing = c.isPlaying && c.currentTrack != null && !c.isResolving;
    final t = (c.positionMs / 1000.0) + _frame * 0.11;
    final amps = List<double>.filled(w, 0.0);
    final peaks = List<double>.filled(w, 0.0);

    for (var x = 0; x < w; x++) {
      final symNorm = w <= 1
          ? 0.0
          : ((x - (w - 1) * 0.5).abs() / max(1.0, w * 0.5)).clamp(0.0, 1.0);
      final idx = (symNorm * (_levels.length * 0.8)).floor().clamp(0, _levels.length - 1);
      final ripple = playing
          ? 0.74 + 0.26 * sin(t * 5.2 - symNorm * 8.4)
          : 0.65 + 0.35 * sin(_frame * 0.10 - x * 0.22);
      final amp = (_levels[idx] * ripple).clamp(0.04, 1.0);
      amps[x] = amp;
      peaks[x] = (_peaks[idx] * 0.96).clamp(amp, 1.0);
    }

    final out = <String>[];
    final maxHalf = max(0.5, centerSub - 0.12);
    for (var row = 0; row < h; row++) {
      final sb = StringBuffer();
      int? prevR, prevG, prevB;

      void writeCell(int r, int g, int b, String ch) {
        if (!CliConsole.ansi) {
          sb.write(ch);
          return;
        }
        if (prevR != r || prevG != g || prevB != b) {
          sb.write('\x1B[38;2;$r;$g;${b}m');
          prevR = r;
          prevG = g;
          prevB = b;
        }
        sb.write(ch);
      }

      for (var x = 0; x < w; x++) {
        final halfSub = amps[x] * maxHalf;
        final peakSub = peaks[x] * maxHalf;
        final topDist = ((row * 2 + 0.5) - centerSub).abs();
        final botDist = ((row * 2 + 1.5) - centerSub).abs();
        final topOn = topDist <= halfSub;
        final botOn = botDist <= halfSub;
        final topPeak = !topOn &&
            peaks[x] > amps[x] + 0.05 &&
            (topDist - peakSub).abs() <= 0.6;
        final botPeak = !botOn &&
            peaks[x] > amps[x] + 0.05 &&
            (botDist - peakSub).abs() <= 0.6;

        if (topOn || botOn) {
          final ch = (topOn && botOn) ? '█' : (topOn ? '▀' : '▄');
          final radial = ((min(topDist, botDist)) / max(1.0, centerSub)).clamp(0.0, 1.0);
          if (pal.name == 'Liquid Glass') {
            final coreMix = (1.0 - radial) * 0.48;
            final (r, g, b) = _liquidPrismColor(
              radial,
              x / max(1, w - 1),
              radialGlow: coreMix,
            );
            writeCell(r, g, b, ch);
          } else {
            final (r0, g0, b0) = _gradColor(pal, radial, x / max(1, w - 1));
            // Core glow toward accent/bright near center axis.
            final coreMix = (1.0 - radial) * 0.42;
            final r = (r0 + (pal.ar - r0) * coreMix).round().clamp(0, 255);
            final g = (g0 + (pal.ag - g0) * coreMix).round().clamp(0, 255);
            final b = (b0 + (pal.ab - b0) * coreMix).round().clamp(0, 255);
            writeCell(r, g, b, ch);
          }
        } else if (topPeak || botPeak) {
          if (pal.name == 'Liquid Glass') {
            final hot = peaks[x] > 0.72;
            writeCell(
              hot ? 255 : 242,
              hot ? 212 : 248,
              hot ? 196 : 255,
              topPeak ? '▀' : '▄',
            );
          } else {
            writeCell(255, 228, 138, topPeak ? '▀' : '▄');
          }
        } else if (((row * 2 + 1.0) - centerSub).abs() < 1.05) {
          if (pal.name == 'Liquid Glass') {
            writeCell(118, 168, 216, '─');
          } else {
            writeCell(pal.br, pal.bg, pal.bb, '─');
          }
        } else {
          if (prevR != null) {
            sb.write('\x1B[0m');
            prevR = prevG = prevB = null;
          }
          sb.write(' ');
        }
      }
      if (CliConsole.ansi && prevR != null) {
        sb.write('\x1B[0m');
      }
      out.add(sb.toString());
    }
    return out;
  }

  List<String> _renderStarfieldPrism(
    int w,
    int h,
    PlayerController c,
    CliPalette pal,
  ) {
    final glyphs = List.generate(h, (_) => List<String>.filled(w, ' '));
    final colors = List.generate(h, (_) => List<(int, int, int)?>.filled(w, null));

    final cx = (w - 1) / 2.0;
    final cy = (h - 1) / 2.0;
    final energy = ((_vuL + _vuR) * 0.5).clamp(0.04, 1.0);
    final playing = c.isPlaying && c.currentTrack != null && !c.isResolving;
    final speedMult = playing ? (0.45 + 1.35 * energy) : 0.20;

    // Layer 1: 3D parallax starfield
    const starCount = 36;
    for (var s = 0; s < starCount; s++) {
      final angle = s * 2.399963 + sin(s * 1.7) * 0.3;
      final starSpeed = 0.018 + (s % 5) * 0.006;
      final z = 1.0 - (((_frame * starSpeed * speedMult) + (s * 0.137)) % 1.0);
      final proj = (1.0 - z) / max(0.14, z);
      final sx = (cx + cos(angle) * proj * (w * 0.28)).round();
      final sy = (cy + sin(angle) * proj * (h * 0.26)).round();
      if (sx < 0 || sx >= w || sy < 0 || sy >= h) continue;

      final prox = (1.0 - z).clamp(0.0, 1.0);
      final String ch;
      final (int, int, int) rgb;
      if (z < 0.24) {
        ch = '✦';
        rgb = (
          min(255, (pal.ar * 0.4 + 245 * 0.6).round()),
          min(255, (pal.ag * 0.4 + 248 * 0.6).round()),
          min(255, (pal.ab * 0.4 + 255 * 0.6).round()),
        );
      } else if (z < 0.52) {
        ch = '✧';
        rgb = _gradColor(pal, prox, (s % 7) / 6.0);
      } else {
        ch = '·';
        rgb = (
          (pal.br * 0.85).round().clamp(55, 220),
          (pal.bg * 0.85).round().clamp(55, 220),
          (pal.bb * 0.95).round().clamp(65, 235),
        );
      }
      glyphs[sy][sx] = ch;
      colors[sy][sx] = rgb;
    }

    // Layer 2: Audio-reactive crystalline prism perimeter
    const ringPoints = 48;
    final rot = _frame * (playing ? 0.055 : 0.015);
    for (var i = 0; i < ringPoints; i++) {
      final theta = (i / ringPoints) * 2.0 * pi + rot;
      final lvlIdx = (i * _levels.length ~/ ringPoints).clamp(0, _levels.length - 1);
      final lvl = _levels[lvlIdx];
      final sectorAngle = ((theta % (pi * 0.5)) - pi * 0.25).abs();
      final octMod = 1.0 / cos(sectorAngle).clamp(0.68, 1.0);
      final radNorm = (0.28 + 0.56 * lvl) * octMod * 0.72;
      final px = (cx + cos(theta) * radNorm * (w * 0.36)).round();
      final py = (cy + sin(theta) * radNorm * (h * 0.46)).round();
      if (px < 0 || px >= w || py < 0 || py >= h) continue;

      glyphs[py][px] = lvl > 0.54 ? '◆' : '◇';
      final (r0, g0, b0) = _gradColor(pal, i / ringPoints, lvl);
      final boost = lvl > 0.54 ? 1.15 : 0.95;
      colors[py][px] = (
        (r0 * boost).round().clamp(40, 255),
        (g0 * boost).round().clamp(40, 255),
        (b0 * boost).round().clamp(50, 255),
      );
    }

    // Center prism core
    final coreX = cx.round().clamp(0, w - 1);
    final coreY = cy.round().clamp(0, h - 1);
    glyphs[coreY][coreX] = (playing && energy > 0.32) ? '◈' : '◇';
    colors[coreY][coreX] = (pal.ar, pal.ag, pal.ab);

    final out = <String>[];
    for (var row = 0; row < h; row++) {
      final sb = StringBuffer();
      int? prevR, prevG, prevB;
      for (var col = 0; col < w; col++) {
        final ch = glyphs[row][col];
        final rgb = colors[row][col];
        if (!CliConsole.ansi || rgb == null) {
          if (CliConsole.ansi && prevR != null) {
            sb.write('\x1B[0m');
            prevR = prevG = prevB = null;
          }
          sb.write(ch);
        } else {
          final (r, g, b) = rgb;
          if (prevR != r || prevG != g || prevB != b) {
            sb.write('\x1B[38;2;$r;$g;${b}m');
            prevR = r;
            prevG = g;
            prevB = b;
          }
          sb.write(ch);
        }
      }
      if (CliConsole.ansi && prevR != null) {
        sb.write('\x1B[0m');
      }
      out.add(sb.toString());
    }
    return out;
  }

  static const List<(double, (int, int, int))> _liquidPrismStops = [
    (0.00, (118, 240, 255)), // Luminous ice-cyan refraction
    (0.34, (234, 246, 255)), // Specular pearl crest
    (0.68, (164, 168, 255)), // Iridescent lavender dispersion
    (1.00, (255, 188, 174)), // Warm rose-amber caustic
  ];

  (int, int, int) _liquidPrismColor(
    double yNorm,
    double xNorm, {
    double radialGlow = 0.0,
  }) {
    final caustic =
        0.5 + 0.5 * sin(_frame * 0.085 + xNorm * 4.8 - yNorm * 2.4);
    final phase = (xNorm * 0.58 + yNorm * 0.28 + caustic * 0.24).clamp(0.0, 1.0);
    var r = 164;
    var g = 216;
    var b = 255;
    for (var i = 1; i < _liquidPrismStops.length; i++) {
      if (phase <= _liquidPrismStops[i].$1) {
        final (t0, c0) = _liquidPrismStops[i - 1];
        final (t1, c1) = _liquidPrismStops[i];
        final f = ((phase - t0) / max(1e-6, t1 - t0)).clamp(0.0, 1.0);
        r = (c0.$1 + (c1.$1 - c0.$1) * f).round().clamp(0, 255);
        g = (c0.$2 + (c1.$2 - c0.$2) * f).round().clamp(0, 255);
        b = (c0.$3 + (c1.$3 - c0.$3) * f).round().clamp(0, 255);
        break;
      }
    }
    if (radialGlow > 0.01) {
      final k = radialGlow.clamp(0.0, 0.75);
      r = (r + (246 - r) * k).round().clamp(0, 255);
      g = (g + (251 - g) * k).round().clamp(0, 255);
      b = (b + (255 - b) * k).round().clamp(0, 255);
    }
    return (r, g, b);
  }

  (int, int, int) _gradColor(CliPalette pal, double yNorm, double xNorm) {
    final mix = ((yNorm * 0.65) + (xNorm * 0.35)).clamp(0.0, 1.0);
    final r = (pal.pr + (pal.sr - pal.pr) * mix).round().clamp(0, 255);
    final g = (pal.pg + (pal.sg - pal.pg) * mix).round().clamp(0, 255);
    final b = (pal.pb + (pal.sb - pal.pb) * mix).round().clamp(0, 255);
    return (r, g, b);
  }
}

import 'dart:math';

import '../cli/player_controller.dart';
import '../terminal/win_console.dart';

enum VisualizerMode {
  horizonPulse,
  synthGrid,
  liquidPrism,
  dualVu,
  crimsonPulse,
  minimalSpecs;

  String get label => switch (this) {
        VisualizerMode.horizonPulse => 'Horizon Pulse',
        VisualizerMode.synthGrid => 'Synth Grid',
        VisualizerMode.liquidPrism => 'Liquid Prism',
        VisualizerMode.dualVu => 'Dual VU Studio',
        VisualizerMode.crimsonPulse => 'Crimson Pulse',
        VisualizerMode.minimalSpecs => 'Studio Telemetry',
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

/// Original 6-mode real-time terminal visualizer tuned for Shirokiy Studio TUI.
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

    final w = innerWidth.clamp(20, 120);
    final h = rows.clamp(4, 16);

    return switch (mode) {
      VisualizerMode.horizonPulse => _renderBars(w, h, controller, pal, crimson: false),
      VisualizerMode.synthGrid => _renderSynthGrid(w, h, controller, pal),
      VisualizerMode.liquidPrism => _renderLiquidBraille(w, h, controller, pal),
      VisualizerMode.dualVu => _renderDualVu(w, h, controller, pal),
      VisualizerMode.crimsonPulse => _renderBars(w, h, controller, pal, crimson: true),
      VisualizerMode.minimalSpecs => _renderTelemetry(w, h, controller, pal),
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
    final totalSubRows = h * 4;
    final midSub = totalSubRows / 2.0;
    final t = (c.positionMs / 1000.0) + _frame * 0.08;
    final ampScale = c.isPlaying ? (0.4 + c.volume * 0.55) : 0.14;
    final out = <String>[];

    for (var row = 0; row < h; row++) {
      final sb = StringBuffer();
      for (var x = 0; x < w; x++) {
        var mask = 0;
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
          }
          final mirrorY = (totalSubRows - 1 - targetY) - row * 4;
          if (mirrorY >= 0 && mirrorY < 4) {
            mask |= _brailleDots[mirrorY][dx];
          }
        }
        final ch = String.fromCharCode(0x2800 + mask);
        final (r, g, b) = _gradColor(pal, row / max(1, h), x / w);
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
    final meterW = (w - 14).clamp(10, 90);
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
      return sb.toString();
    }

    final lines = <String>[
      buildBar('L', _vuL),
      buildBar('R', _vuR),
      pal.dim('─' * w),
      ..._renderBars(w, max(1, h - 3), c, pal, crimson: c.qualityMode.isNoCensure),
    ];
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
    return lines.take(h).toList();
  }

  (int, int, int) _gradColor(CliPalette pal, double yNorm, double xNorm) {
    final mix = ((yNorm * 0.65) + (xNorm * 0.35)).clamp(0.0, 1.0);
    final r = (pal.pr + (pal.sr - pal.pr) * mix).round().clamp(0, 255);
    final g = (pal.pg + (pal.sg - pal.pg) * mix).round().clamp(0, 255);
    final b = (pal.pb + (pal.sb - pal.pb) * mix).round().clamp(0, 255);
    return (r, g, b);
  }
}

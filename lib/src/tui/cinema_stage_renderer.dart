import 'dart:math';

import '../audio/audio_spectrum_service.dart';
import '../services/lyrics_service.dart';
import '../terminal/win_console.dart';
import 'terminal_cover_art.dart';

class CinemaDiscState {
  double angleRad = 0.0;
  double angularVelocity = 0.0;
  List<double> smoothedBands = const [];
}

class _TimedWord {
  const _TimedWord({
    required this.text,
    required this.startMs,
    required this.endMs,
    this.joinWithPrevious = false,
  });

  final String text;
  final int startMs;
  final int endMs;
  final bool joinWithPrevious;
}

class CinemaStageRenderer {
  static const (int, int, int) _canvasBg = (8, 10, 16);
  static final RegExp _controlCharRegex = RegExp(r'[\x00-\x1F\x7F\u0080-\u009F]');

  static double _sanitizeUnit(double v) => v.isFinite ? v.clamp(0.0, 1.0) : 0.0;

  static AudioSpectrumSnapshot _sanitizeSpectrum(AudioSpectrumSnapshot s) {
    return AudioSpectrumSnapshot(
      bands: [for (final v in s.bands) _sanitizeUnit(v)],
      rms: _sanitizeUnit(s.rms),
      bass: _sanitizeUnit(s.bass),
      mid: _sanitizeUnit(s.mid),
      treble: _sanitizeUnit(s.treble),
      isRealTelemetry: s.isRealTelemetry,
      sourceLabel: s.sourceLabel,
    );
  }

  static String _sanitizeText(String? input) {
    if (input == null || input.isEmpty) return '';
    return input
        .replaceAll(_controlCharRegex, ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static List<String> renderFrame({
    required int innerW,
    required int bodyH,
    required CoverBitmap? cover,
    required CoverAdaptivePalette palette,
    required AudioSpectrumSnapshot spectrum,
    required LyricsResult? lyrics,
    required bool isLyricsLoading,
    required bool isLiveStream,
    required String? trackTitle,
    required String? trackArtist,
    required String? liveIcyTitle,
    required int positionMs,
    required int durationMs,
    required int lyricsOffsetMs,
    required bool isPlaying,
    required int frameTick,
    required CinemaDiscState discState,
    required double cellAspect,
    bool isNoCensure = false,
  }) {
    final safeW = max(16, innerW);
    final safeH = max(5, bodyH);
    final safeSpectrum = _sanitizeSpectrum(spectrum);
    final safeTitle = _sanitizeText(trackTitle);
    final safeArtist = _sanitizeText(trackArtist);
    final safeIcy = _sanitizeText(liveIcyTitle);
    final safeAspect = cellAspect.isFinite ? cellAspect : 2.0;

    _advanceDiscState(
      discState: discState,
      spectrum: safeSpectrum,
      isPlaying: isPlaying,
    );

    final effectivePalette = isNoCensure
        ? CoverAdaptivePalette(
            primary: const (244, 76, 110),
            secondary: palette.secondary,
            glow: const (236, 48, 86),
            highlight: const (255, 224, 232),
            muted: const (148, 88, 106),
          )
        : palette;

    // Very narrow terminal fallback (< 52 columns): stacked compact layout
    if (safeW < 52) {
      return _renderCompactStacked(
        innerW: safeW,
        bodyH: safeH,
        cover: cover,
        palette: effectivePalette,
        spectrum: safeSpectrum,
        lyrics: lyrics,
        isLyricsLoading: isLyricsLoading,
        isLiveStream: isLiveStream,
        trackTitle: safeTitle,
        trackArtist: safeArtist,
        liveIcyTitle: safeIcy,
        positionMs: positionMs,
        durationMs: durationMs,
        lyricsOffsetMs: lyricsOffsetMs,
        isPlaying: isPlaying,
        frameTick: frameTick,
        discState: discState,
        cellAspect: safeAspect,
      );
    }

    final leftW = (safeW * 0.44).round().clamp(24, max<int>(24, safeW - 26)).toInt();
    final rightW = max<int>(12, safeW - leftW - 1);

    final leftLines = _renderLeftDiscPane(
      paneW: leftW,
      paneH: safeH,
      cover: cover,
      palette: effectivePalette,
      spectrum: safeSpectrum,
      isLiveStream: isLiveStream,
      trackTitle: safeTitle,
      trackArtist: safeArtist,
      liveIcyTitle: safeIcy,
      positionMs: positionMs,
      durationMs: durationMs,
      isPlaying: isPlaying,
      frameTick: frameTick,
      discState: discState,
      cellAspect: safeAspect,
    );

    final rightLines = _renderRightLyricsPane(
      paneW: rightW,
      paneH: safeH,
      palette: effectivePalette,
      spectrum: safeSpectrum,
      lyrics: lyrics,
      isLyricsLoading: isLyricsLoading,
      isLiveStream: isLiveStream,
      trackTitle: safeTitle,
      trackArtist: safeArtist,
      liveIcyTitle: safeIcy,
      positionMs: positionMs,
      durationMs: durationMs,
      lyricsOffsetMs: lyricsOffsetMs,
      frameTick: frameTick,
    );

    final divR = (_canvasBg.$1 * 0.45 + effectivePalette.muted.$1 * 0.55)
        .round()
        .clamp(28, 130);
    final divG = (_canvasBg.$2 * 0.45 + effectivePalette.muted.$2 * 0.55)
        .round()
        .clamp(32, 136);
    final divB = (_canvasBg.$3 * 0.45 + effectivePalette.muted.$3 * 0.55)
        .round()
        .clamp(40, 152);
    final divider =
        '\x1B[38;2;$divR;$divG;${divB};48;2;${_canvasBg.$1};${_canvasBg.$2};${_canvasBg.$3}m│\x1B[0m';

    final out = <String>[];
    for (var i = 0; i < safeH; i++) {
      final l = _fitDarkBg(leftLines[i], leftW);
      final r = _fitDarkBg(rightLines[i], rightW);
      final row = '$l$divider$r';
      out.add(_ensureExactRow(row, safeW));
    }
    return out;
  }

  static List<String> _renderCompactStacked({
    required int innerW,
    required int bodyH,
    required CoverBitmap? cover,
    required CoverAdaptivePalette palette,
    required AudioSpectrumSnapshot spectrum,
    required LyricsResult? lyrics,
    required bool isLyricsLoading,
    required bool isLiveStream,
    required String? trackTitle,
    required String? trackArtist,
    required String? liveIcyTitle,
    required int positionMs,
    required int durationMs,
    required int lyricsOffsetMs,
    required bool isPlaying,
    required int frameTick,
    required CinemaDiscState discState,
    required double cellAspect,
  }) {
    final maxTop = max(1, bodyH - 2);
    final minTop = min(3, maxTop);
    final topH = (bodyH * 0.56).round().clamp(minTop, maxTop);
    final botH = max(1, bodyH - topH);
    final topLines = _renderLeftDiscPane(
      paneW: innerW,
      paneH: topH,
      cover: cover,
      palette: palette,
      spectrum: spectrum,
      isLiveStream: isLiveStream,
      trackTitle: trackTitle,
      trackArtist: trackArtist,
      liveIcyTitle: liveIcyTitle,
      positionMs: positionMs,
      durationMs: durationMs,
      isPlaying: isPlaying,
      frameTick: frameTick,
      discState: discState,
      cellAspect: cellAspect,
    );
    final botLines = _renderRightLyricsPane(
      paneW: innerW,
      paneH: botH,
      palette: palette,
      spectrum: spectrum,
      lyrics: lyrics,
      isLyricsLoading: isLyricsLoading,
      isLiveStream: isLiveStream,
      trackTitle: trackTitle,
      trackArtist: trackArtist,
      liveIcyTitle: liveIcyTitle,
      positionMs: positionMs,
      durationMs: durationMs,
      lyricsOffsetMs: lyricsOffsetMs,
      frameTick: frameTick,
    );
    return [
      for (final l in topLines) _ensureExactRow(_fitDarkBg(l, innerW), innerW),
      for (final l in botLines) _ensureExactRow(_fitDarkBg(l, innerW), innerW),
    ];
  }

  static void _advanceDiscState({
    required CinemaDiscState discState,
    required AudioSpectrumSnapshot spectrum,
    required bool isPlaying,
  }) {
    const targetVel = 0.145;
    if (!discState.angularVelocity.isFinite) {
      discState.angularVelocity = 0.0;
    }
    if (!discState.angleRad.isFinite) {
      discState.angleRad = 0.0;
    }
    if (isPlaying) {
      if (discState.angularVelocity <= 0.001) {
        discState.angularVelocity = 0.095;
      } else {
        discState.angularVelocity =
            discState.angularVelocity + (targetVel - discState.angularVelocity) * 0.42;
      }
    } else {
      discState.angularVelocity *= 0.62;
      if (discState.angularVelocity.abs() < 0.002) {
        discState.angularVelocity = 0.0;
      }
    }
    discState.angleRad = (discState.angleRad + discState.angularVelocity) % (2.0 * pi);
    if (!discState.angleRad.isFinite) {
      discState.angleRad = 0.0;
    }

    final rawTarget = spectrum.bands.isNotEmpty
        ? spectrum.bands
        : List<double>.filled(32, 0.04, growable: false);
    final target = List<double>.generate(
      rawTarget.length,
      (i) => _sanitizeUnit(rawTarget[i]),
      growable: false,
    );
    if (discState.smoothedBands.length != target.length) {
      discState.smoothedBands = target;
    } else {
      final prev = discState.smoothedBands;
      final next = List<double>.filled(target.length, 0.0, growable: false);
      for (var i = 0; i < target.length; i++) {
        final p = _sanitizeUnit(prev[i]);
        final tv = target[i];
        final alpha = tv >= p ? 0.65 : 0.30;
        next[i] = _sanitizeUnit(p + (tv - p) * alpha);
      }
      discState.smoothedBands = next;
    }
  }

  static List<String> _renderLeftDiscPane({
    required int paneW,
    required int paneH,
    required CoverBitmap? cover,
    required CoverAdaptivePalette palette,
    required AudioSpectrumSnapshot spectrum,
    required bool isLiveStream,
    required String? trackTitle,
    required String? trackArtist,
    required String? liveIcyTitle,
    required int positionMs,
    required int durationMs,
    required bool isPlaying,
    required int frameTick,
    required CinemaDiscState discState,
    required double cellAspect,
  }) {
    final metaRows = paneH >= 12 ? 2 : (paneH >= 7 ? 1 : 0);
    final discRows = max(3, paneH - metaRows);
    final subW = paneW;
    final subH = discRows * 2;
    final safeAspect = (cellAspect.isFinite ? cellAspect : 2.0).clamp(1.4, 2.8);
    final subYScale = safeAspect / 2.0; // physical height per subpixel vs width=1.0
    final safeRms = _sanitizeUnit(spectrum.rms);

    final cx = (subW - 1) * 0.5;
    final cy = (subH - 1) * 0.5;
    final maxRx = max(3.5, (subW - 2) * 0.5);
    final maxRy = max(3.5, ((subH - 1.5) * 0.5) * subYScale);
    final outerAuraR = min(maxRx, maxRy);
    final discR = max(2.8, outerAuraR * 0.72);
    final holeR = max(1.15, discR * 0.145);
    final ringR = max(holeR + 0.9, discR * 0.235);
    final artR = discR * 0.955;
    final maxReach = max(1.4, outerAuraR - discR);

    final cosA = cos(-discState.angleRad);
    final sinA = sin(-discState.angleRad);
    final bands = discState.smoothedBands;
    final bandCount = max(1, bands.length);
    final activeTelemetry = isPlaying && spectrum.isRealTelemetry;

    (int, int, int) samplePixel(int sx, int sy) {
      final dx = sx - cx;
      final dy = (sy - cy) * subYScale;
      final dist = sqrt(dx * dx + dy * dy);
      final theta = atan2(dy, dx);

      // Inside spinning disc
      if (dist <= discR + 0.35) {
        if (dist < holeR) {
          return _canvasBg;
        }
        if (dist < ringR) {
          final sheen = 0.72 + 0.28 * cos(theta - discState.angleRad);
          final rr = (158 * (1.0 - 0.35) + palette.primary.$1 * 0.35) * sheen;
          final gg = (168 * (1.0 - 0.35) + palette.primary.$2 * 0.35) * sheen;
          final bb = (186 * (1.0 - 0.35) + palette.primary.$3 * 0.35) * sheen;
          return (
            rr.round().clamp(40, 248),
            gg.round().clamp(40, 248),
            bb.round().clamp(48, 255),
          );
        }

        final normR = (dist / discR).clamp(0.0, 1.0);
        final ux = dx / discR;
        final uy = dy / discR;
        final rx = ux * cosA - uy * sinA;
        final ry = ux * sinA + uy * cosA;

        int r;
        int g;
        int b;
        if (cover != null && cover.width > 0 && cover.height > 0) {
          final nx = (0.5 + rx * 0.5).clamp(0.0, 1.0);
          final ny = (0.5 + ry * 0.5).clamp(0.0, 1.0);
          final px = _sampleCoverBilinear(cover, nx, ny);
          r = px.$1;
          g = px.$2;
          b = px.$3;
        } else {
          final rotTheta = atan2(ry, rx);
          final swirl = 0.5 + 0.5 * sin(rotTheta * 2.0 + normR * 3.5);
          final radial = (1.0 - normR * 0.35);
          r = ((palette.primary.$1 * (1.0 - swirl) + palette.secondary.$1 * swirl) * radial)
              .round();
          g = ((palette.primary.$2 * (1.0 - swirl) + palette.secondary.$2 * swirl) * radial)
              .round();
          b = ((palette.primary.$3 * (1.0 - swirl) + palette.secondary.$3 * swirl) * radial)
              .round();
        }

        // Subtle concentric vinyl/CD grooves
        final groove = 1.0 - 0.065 * (0.5 + 0.5 * sin(normR * 38.0));
        final ringDip = ((normR - 0.54).abs() < 0.022 || (normR - 0.78).abs() < 0.020)
            ? 0.84
            : 1.0;
        // Stationary diagonal studio specular glare
        final diag = ux * 0.72 + uy * 0.69;
        final glare = exp(-diag * diag * 16.0) * 0.17 * (1.0 - (normR - 0.55).abs() * 0.6);

        var dr = (r * groove * ringDip + (246 - r) * glare).round();
        var dg = (g * groove * ringDip + (250 - g) * glare).round();
        var db = (b * groove * ringDip + (255 - b) * glare).round();

        // Outer rim bezel & anti-aliased edge
        if (dist > artR) {
          final edgeT = ((dist - artR) / max(0.35, discR - artR)).clamp(0.0, 1.0);
          final bezelGlow = 0.38 + (activeTelemetry ? 0.52 * safeRms : 0.10);
          final br = (palette.primary.$1 * bezelGlow + palette.glow.$1 * (1.0 - bezelGlow)).round();
          final bg = (palette.primary.$2 * bezelGlow + palette.glow.$2 * (1.0 - bezelGlow)).round();
          final bb = (palette.primary.$3 * bezelGlow + palette.glow.$3 * (1.0 - bezelGlow)).round();
          dr = (dr * (1.0 - edgeT * 0.75) + br * (edgeT * 0.75)).round();
          dg = (dg * (1.0 - edgeT * 0.75) + bg * (edgeT * 0.75)).round();
          db = (db * (1.0 - edgeT * 0.75) + bb * (edgeT * 0.75)).round();
        }
        return (dr.clamp(0, 255), dg.clamp(0, 255), db.clamp(0, 255));
      }

      // Radial audio-reactive perimeter glow / spectrum
      final dFromRim = dist - discR;
      if (dFromRim > maxReach + 1.5) {
        return _canvasBg;
      }

      // Mirror bands symmetrically around vertical axis for balanced studio halo
      final symU = (theta.abs() / pi).clamp(0.0, 0.9999);
      final fIdx = symU * (bandCount - 1);
      final i0 = fIdx.floor().clamp(0, bandCount - 1);
      final i1 = (i0 + 1).clamp(0, bandCount - 1);
      final frac = fIdx - i0;
      final rawBand = bands[i0] * (1.0 - frac) + bands[i1] * frac;
      final bandVal = _sanitizeUnit(rawBand);

      final double eff;
      if (activeTelemetry) {
        final rawEff = bandVal * 0.86 + safeRms * 0.22;
        eff = rawEff.isFinite ? rawEff.clamp(0.05, 1.0) : 0.05;
      } else {
        final breath = 0.04 + 0.045 * (0.5 + 0.5 * sin(frameTick * 0.14 + theta * 2.0));
        final rawIdleEff = bandVal * 0.30 + breath;
        eff = rawIdleEff.isFinite ? min(0.18, rawIdleEff) : 0.04;
      }

      final barLen = maxReach * (0.06 + 0.94 * eff);
      // Crisp blocky radial rays when disc is wide enough
      final spokePhase = ((theta + pi) / (2.0 * pi) * 36.0) % 1.0;
      final spokeMask = (discR >= 11.0 && (spokePhase < 0.14 || spokePhase > 0.86))
          ? 0.58
          : 1.0;

      if (dFromRim <= barLen) {
        final t = (dFromRim / max(0.4, barLen)).clamp(0.0, 1.0);
        final falloff = (1.0 - t * 0.30) * spokeMask;
        final intensity = activeTelemetry ? (0.45 + 0.55 * eff) : 0.28;
        final mix = (t < 0.55)
            ? _lerpRgb(palette.glow, palette.primary, t / 0.55)
            : _lerpRgb(palette.primary, palette.secondary, (t - 0.55) / 0.45);
        final hiMix = eff > 0.72
            ? _lerpRgb(mix, palette.highlight, ((eff - 0.72) / 0.28) * 0.45)
            : mix;
        return _lerpRgb(_canvasBg, hiMix, (intensity * falloff).clamp(0.0, 1.0));
      }

      // Soft outer aura / particle falloff
      final tailDist = dFromRim - barLen;
      final aura = exp(-tailDist * 0.65) *
          (activeTelemetry ? (0.20 + 0.42 * safeRms) : 0.06) *
          spokeMask;
      if (aura <= 0.015) return _canvasBg;
      return _lerpRgb(_canvasBg, palette.glow, aura.clamp(0.0, 0.85));
    }

    final rows = <String>[];
    for (var r = 0; r < discRows; r++) {
      final syTop = r * 2;
      final syBot = r * 2 + 1;
      final sb = StringBuffer();
      var prevFg = -1;
      var prevBg = -1;
      for (var c = 0; c < paneW; c++) {
        final top = samplePixel(c, syTop);
        final bot = samplePixel(c, syBot);
        final topKey = (top.$1 << 16) | (top.$2 << 8) | top.$3;
        final botKey = (bot.$1 << 16) | (bot.$2 << 8) | bot.$3;
        if (topKey == botKey) {
          // Uniform color cell: emit space with bg = topKey
          if (prevBg != topKey) {
            sb.write('\x1B[48;2;${top.$1};${top.$2};${top.$3}m');
            prevBg = topKey;
          }
          sb.write(' ');
        } else {
          if (prevFg != topKey || prevBg != botKey) {
            sb.write(
              '\x1B[38;2;${top.$1};${top.$2};${top.$3};48;2;${bot.$1};${bot.$2};${bot.$3}m',
            );
            prevFg = topKey;
            prevBg = botKey;
          }
          sb.write('▀');
        }
      }
      sb.write('\x1B[0m');
      rows.add(sb.toString());
    }

    if (metaRows >= 2) {
      rows.add(_renderLeftTitleRow(
        paneW: paneW,
        palette: palette,
        isLiveStream: isLiveStream,
        trackTitle: trackTitle,
        trackArtist: trackArtist,
        liveIcyTitle: liveIcyTitle,
        isPlaying: isPlaying,
      ));
    }
    if (metaRows >= 1) {
      rows.add(_renderLeftProgressRow(
        paneW: paneW,
        palette: palette,
        spectrum: spectrum,
        isLiveStream: isLiveStream,
        positionMs: positionMs,
        durationMs: durationMs,
        isPlaying: isPlaying,
      ));
    }
    return rows;
  }

  static String _renderLeftTitleRow({
    required int paneW,
    required CoverAdaptivePalette palette,
    required bool isLiveStream,
    required String? trackTitle,
    required String? trackArtist,
    required String? liveIcyTitle,
    required bool isPlaying,
  }) {
    final avail = max(6, paneW - 2);
    final icon = isPlaying ? '▶' : '⏸';
    final title = _sanitizeText(trackTitle);
    final artist = _sanitizeText(trackArtist);
    final icyClean = _sanitizeText(liveIcyTitle);
    String content;
    if (title.isEmpty) {
      content = _fgBg(palette.muted, _canvasBg, '♪ Cinema Stage');
    } else if (isLiveStream) {
      final icy = icyClean.isNotEmpty ? ' ▸ $icyClean' : '';
      final full = CliConsole.truncateVisible(
        '● LIVE $title$icy',
        avail,
      );
      content = _fgBg(palette.highlight, _canvasBg, full, bold: true);
    } else {
      final fullPlain = artist.isNotEmpty ? '$icon $title — $artist' : '$icon $title';
      final clipped = CliConsole.truncateVisible(fullPlain, avail);
      final sepIdx = clipped.indexOf(' — ');
      if (sepIdx > 0) {
        final head = clipped.substring(0, sepIdx);
        final tail = clipped.substring(sepIdx);
        content =
            '${_fgBg(palette.highlight, _canvasBg, head, bold: true)}${_fgBg(palette.muted, _canvasBg, tail)}';
      } else {
        content = _fgBg(palette.highlight, _canvasBg, clipped, bold: true);
      }
    }
    return _centerDarkBg(content, paneW);
  }

  static String _renderLeftProgressRow({
    required int paneW,
    required CoverAdaptivePalette palette,
    required AudioSpectrumSnapshot spectrum,
    required bool isLiveStream,
    required int positionMs,
    required int durationMs,
    required bool isPlaying,
  }) {
    if (isLiveStream) {
      final badge = spectrum.isRealTelemetry ? '● LIVE • AUDIO FFT' : '● LIVE';
      return _centerDarkBg(
        _fgBg(palette.primary, _canvasBg, CliConsole.truncateVisible(badge, paneW - 2), bold: true),
        paneW,
      );
    }
    final cur = _fmtMs(positionMs);
    final tot = durationMs > 0 ? _fmtMs(durationMs) : '--:--';
    final leftLbl = '$cur ';
    final rightLbl = ' $tot';
    final barW = paneW - leftLbl.length - rightLbl.length - 4;
    if (barW < 5) {
      final shortTxt = '$cur / $tot';
      return _centerDarkBg(
        _fgBg(palette.muted, _canvasBg, CliConsole.truncateVisible(shortTxt, paneW - 2)),
        paneW,
      );
    }
    final ratio = durationMs > 0
        ? (positionMs / durationMs).clamp(0.0, 1.0)
        : (isPlaying ? 0.15 : 0.0);
    final filled = (ratio * barW).round().clamp(0, barW);
    final sb = StringBuffer()
      ..write(_fgBg(palette.muted, _canvasBg, leftLbl));
    for (var i = 0; i < barW; i++) {
      if (i < filled) {
        sb.write(_fgBg(palette.primary, _canvasBg, '━'));
      } else if (i == filled && durationMs > 0) {
        sb.write(_fgBg(palette.highlight, _canvasBg, '●'));
      } else {
        sb.write(_fgBg(palette.muted, _canvasBg, '─'));
      }
    }
    sb.write(_fgBg(palette.muted, _canvasBg, rightLbl));
    return _centerDarkBg(sb.toString(), paneW);
  }

  static List<String> _renderRightLyricsPane({
    required int paneW,
    required int paneH,
    required CoverAdaptivePalette palette,
    required AudioSpectrumSnapshot spectrum,
    required LyricsResult? lyrics,
    required bool isLyricsLoading,
    required bool isLiveStream,
    required String? trackTitle,
    required String? trackArtist,
    required String? liveIcyTitle,
    required int positionMs,
    required int durationMs,
    required int lyricsOffsetMs,
    required int frameTick,
  }) {
    final maxTextW = max(8, paneW - 4);
    final blank = _centerDarkBg('', paneW);
    final out = List<String>.filled(paneH, blank, growable: true);

    List<String> centeredBlock(List<String> lines) {
      final res = List<String>.filled(paneH, blank);
      final take = min(paneH, lines.length);
      final topPad = max(0, (paneH - take) ~/ 2);
      for (var i = 0; i < take; i++) {
        res[topPad + i] = _centerDarkBg(lines[i], paneW);
      }
      return res;
    }

    final cleanTitle = _sanitizeText(trackTitle);
    final cleanArtist = _sanitizeText(trackArtist);
    final cleanIcy = _sanitizeText(liveIcyTitle);
    final safeRms = _sanitizeUnit(spectrum.rms);

    if (cleanTitle.isEmpty) {
      return centeredBlock([
        _fgBg(palette.primary, _canvasBg, '◈ CINEMA STAGE', bold: true),
        _fgBg(palette.muted, _canvasBg, CliConsole.truncateVisible('Select a track to start', maxTextW)),
      ]);
    }

    if (isLiveStream) {
      final lines = <String>[
        _fgBg(palette.primary, _canvasBg, '● LIVE STREAM', bold: true),
        _fgBg(
          palette.highlight,
          _canvasBg,
          CliConsole.truncateVisible(cleanTitle, maxTextW),
          bold: true,
        ),
        if (cleanIcy.isNotEmpty)
          _fgBg(
            palette.secondary,
            _canvasBg,
            CliConsole.truncateVisible('♫ $cleanIcy', maxTextW),
          ),
      ];
      return centeredBlock(lines);
    }

    if (isLyricsLoading) {
      final dots = '.' * ((frameTick ~/ 4) % 4);
      return centeredBlock([
        _fgBg(
          palette.primary,
          _canvasBg,
          CliConsole.truncateVisible('⟳ Loading synced lyrics$dots', maxTextW),
        ),
      ]);
    }

    if (lyrics == null || !lyrics.hasAny) {
      return centeredBlock([
        _fgBg(
          palette.highlight,
          _canvasBg,
          CliConsole.truncateVisible(cleanTitle, maxTextW),
          bold: true,
        ),
        if (cleanArtist.isNotEmpty)
          _fgBg(
            palette.secondary,
            _canvasBg,
            CliConsole.truncateVisible(cleanArtist, maxTextW),
          ),
        _fgBg(
          palette.muted,
          _canvasBg,
          CliConsole.truncateVisible('♪ Lyrics unavailable', maxTextW),
        ),
      ]);
    }

    if (!lyrics.hasSynced) {
      final plainLines = <String>[];
      for (final raw in lyrics.plainLyrics!.split(RegExp(r'\r?\n'))) {
        final t = _sanitizeText(raw);
        if (t.isEmpty) continue;
        plainLines.addAll(_wrapPlainText(t, maxTextW));
      }
      if (plainLines.isEmpty) {
        return centeredBlock([
          _fgBg(palette.muted, _canvasBg, '♪ Lyrics unavailable'),
        ]);
      }
      final scrollRatio = durationMs > 0 ? (positionMs / durationMs).clamp(0.0, 1.0) : 0.0;
      final maxStart = max(0, plainLines.length - paneH);
      final start = (scrollRatio * maxStart).round().clamp(0, maxStart);
      final visible = plainLines.skip(start).take(paneH).toList();
      final centerIdx = visible.length ~/ 2;
      return centeredBlock([
        for (var i = 0; i < visible.length; i++)
          _fgBg(
            i == centerIdx ? palette.highlight : palette.muted,
            _canvasBg,
            visible[i],
            bold: i == centerIdx,
          ),
      ]);
    }

    // Synced karaoke lyrics
    final synced = lyrics.syncedLines;
    final posMs = max(0, positionMs + lyricsOffsetMs);

    var activeIdx = -1;
    for (var i = 0; i < synced.length; i++) {
      if (synced[i].timestampMs <= posMs) {
        activeIdx = i;
      } else {
        break;
      }
    }

    final bool inGap;
    if (activeIdx < 0) {
      inGap = true;
    } else {
      final endTs = synced[activeIdx].endTimestampMs;
      inGap = endTs != null && posMs >= endTs;
    }

    final centerRow = paneH ~/ 2;

    if (inGap) {
      final pulseIdx = (frameTick ~/ 4) % 3;
      final dotChars = [
        for (var d = 0; d < 3; d++) d == pulseIdx ? '●' : '•',
      ].join('  ');
      final gapLine = _fgBg(
        palette.secondary,
        _canvasBg,
        '♪  $dotChars',
        bold: safeRms > 0.35,
      );
      out[centerRow] = _centerDarkBg(gapLine, paneW);

      // Past context above gap
      var rowUp = centerRow - 2;
      for (var i = activeIdx; i >= 0 && rowUp >= 0; i--) {
        final wrapped = _wrapPlainText(_sanitizeText(synced[i].text), maxTextW);
        for (var w = wrapped.length - 1; w >= 0 && rowUp >= 0; w--) {
          out[rowUp--] = _centerDarkBg(
            _fgBg(_dimmedContext(palette.muted, centerRow - rowUp), _canvasBg, wrapped[w]),
            paneW,
          );
        }
        rowUp--;
      }

      // Upcoming context below gap
      var rowDn = centerRow + 2;
      for (var i = activeIdx + 1; i < synced.length && rowDn < paneH; i++) {
        final wrapped = _wrapPlainText(_sanitizeText(synced[i].text), maxTextW);
        for (var w = 0; w < wrapped.length && rowDn < paneH; w++) {
          out[rowDn] = _centerDarkBg(
            _fgBg(_dimmedContext(palette.muted, rowDn - centerRow), _canvasBg, wrapped[w]),
            paneW,
          );
          rowDn++;
        }
        rowDn++;
      }
      return out;
    }

    // Active synced line with word-by-word & sub-word karaoke sweep
    final activeLine = synced[activeIdx];
    final nextTs = activeIdx + 1 < synced.length
        ? synced[activeIdx + 1].timestampMs
        : null;
    final activeWrapped = _renderActiveKaraokeLines(
      line: activeLine,
      nextLineTimestampMs: nextTs,
      durationMs: durationMs,
      posMs: posMs,
      maxTextW: maxTextW,
      palette: palette,
    );

    final activeStartRow = (centerRow - (activeWrapped.length ~/ 2))
        .clamp(0, max<int>(0, paneH - activeWrapped.length))
        .toInt();
    for (var i = 0; i < activeWrapped.length && activeStartRow + i < paneH; i++) {
      out[activeStartRow + i] = _centerDarkBg(activeWrapped[i], paneW);
    }

    // Past lines above
    var rowUp = activeStartRow - 2;
    for (var i = activeIdx - 1; i >= 0 && rowUp >= 0; i--) {
      final wrapped = _wrapPlainText(_sanitizeText(synced[i].text), maxTextW);
      for (var w = wrapped.length - 1; w >= 0 && rowUp >= 0; w--) {
        final dist = activeStartRow - rowUp;
        out[rowUp] = _centerDarkBg(
          _fgBg(_dimmedContext(palette.muted, dist), _canvasBg, wrapped[w]),
          paneW,
        );
        rowUp--;
      }
      rowUp--;
    }

    // Upcoming lines below
    var rowDn = activeStartRow + activeWrapped.length + 1;
    for (var i = activeIdx + 1; i < synced.length && rowDn < paneH; i++) {
      final wrapped = _wrapPlainText(_sanitizeText(synced[i].text), maxTextW);
      for (var w = 0; w < wrapped.length && rowDn < paneH; w++) {
        final dist = rowDn - (activeStartRow + activeWrapped.length - 1);
        out[rowDn] = _centerDarkBg(
          _fgBg(_dimmedContext(palette.muted, dist), _canvasBg, wrapped[w]),
          paneW,
        );
        rowDn++;
      }
      rowDn++;
    }

    return out;
  }

  static List<String> _renderActiveKaraokeLines({
    required LyricLine line,
    required int? nextLineTimestampMs,
    required int durationMs,
    required int posMs,
    required int maxTextW,
    required CoverAdaptivePalette palette,
  }) {
    final timedWords = _buildTimedWords(
      line,
      nextLineTimestampMs,
      durationMs: durationMs,
    );
    if (timedWords.isEmpty) {
      return [
        for (final row in _wrapPlainText(_sanitizeText(line.text), maxTextW))
          _fgBg(palette.highlight, _canvasBg, row, bold: true),
      ];
    }

    // Wrap timed words into visual rows respecting CliConsole.displayWidth
    final rows = _wrapWords(timedWords, maxTextW);

    final unsungColor = _lerpRgb(palette.muted, palette.highlight, 0.42);
    final renderedRows = <String>[];

    for (final row in rows) {
      final sb = StringBuffer();
      for (var i = 0; i < row.length; i++) {
        final w = row[i];
        if (i > 0 && !w.joinWithPrevious) {
          final prevSung = posMs >= row[i - 1].endMs;
          sb.write(_fgBg(prevSung ? palette.highlight : unsungColor, _canvasBg, ' '));
        }

        final holdFinalWord = durationMs > 0 &&
            posMs >= durationMs &&
            identical(w, timedWords.last) &&
            nextLineTimestampMs == null &&
            line.endTimestampMs == null;
        if (posMs >= w.endMs && !holdFinalWord) {
          // Already sung word
          sb.write(_fgBg(palette.highlight, _canvasBg, w.text, bold: true));
        } else if (posMs >= w.startMs) {
          // Currently singing word: sub-word sweep + bold + SGR underline (\x1B[4m...\x1B[24m)
          final span = max(1, w.endMs - w.startMs);
          final progress = ((posMs - w.startMs) / span).clamp(0.0, 1.0);
          final units = _splitGraphemeUnits(w.text);
          if (units.length <= 1) {
            sb.write(
              _fgBg(
                palette.highlight,
                _canvasBg,
                w.text,
                bold: true,
                underline: true,
              ),
            );
          } else {
            final litCount = (units.length * progress).ceil().clamp(1, units.length);
            final litPart = units.take(litCount).join();
            final tailPart = units.skip(litCount).join();
            sb.write(
              _fgBg(
                palette.highlight,
                _canvasBg,
                litPart,
                bold: true,
                underline: true,
              ),
            );
            if (tailPart.isNotEmpty) {
              sb.write(
                _fgBg(
                  palette.primary,
                  _canvasBg,
                  tailPart,
                  bold: true,
                  underline: true,
                ),
              );
            }
          }
        } else {
          // Upcoming word in active line
          sb.write(_fgBg(unsungColor, _canvasBg, w.text));
        }
      }
      renderedRows.add(sb.toString());
    }
    return renderedRows;
  }

  static List<_TimedWord> _buildTimedWords(
    LyricLine line,
    int? nextLineTimestampMs, {
    int durationMs = 0,
  }) {
    final cleanLineText = _sanitizeText(line.text);
    final estimatedEnd = line.timestampMs +
        max<int>(1800, CliConsole.displayWidth(cleanLineText) * 95);
    final trackCappedEnd = durationMs > line.timestampMs + 300
        ? min<int>(durationMs, estimatedEnd)
        : estimatedEnd;
    final fallbackEnd =
        line.endTimestampMs ?? nextLineTimestampMs ?? trackCappedEnd;
    final safeEnd = max<int>(line.timestampMs + 300, fallbackEnd);

    if (line.hasWordTimestamps) {
      final raw = <_TimedWord>[];
      final words = line.words;
      for (var i = 0; i < words.length; i++) {
        final w = words[i];
        final nextStart = i + 1 < words.length ? words[i + 1].startMs : safeEnd;
        final wEnd = max(w.startMs + 60, w.endMs ?? nextStart);
        final wClean = _sanitizeText(w.text);
        final parts = wClean.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
        if (parts.length <= 1) {
          if (wClean.isNotEmpty) {
            raw.add(_TimedWord(text: wClean, startMs: w.startMs, endMs: wEnd));
          }
        } else {
          raw.addAll(_distributeWords(parts, w.startMs, wEnd));
        }
      }
      if (raw.isNotEmpty) return raw;
    }

    final clean = cleanLineText;
    if (clean.isEmpty) return const [];
    final spaceTokens =
        clean.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    if (spaceTokens.length > 1) {
      return _distributeWords(spaceTokens, line.timestampMs, safeEnd);
    }

    // Single token without spaces (e.g. CJK): split into smooth syllable/char chunks
    final units = _splitGraphemeUnits(clean);
    if (units.length <= 2) {
      return [_TimedWord(text: clean, startMs: line.timestampMs, endMs: safeEnd)];
    }
    final step = CliConsole.displayWidth(clean) > units.length ? 2 : 3;
    final chunks = <String>[];
    for (var i = 0; i < units.length; i += step) {
      chunks.add(units.skip(i).take(step).join());
    }
    return _distributeWords(chunks, line.timestampMs, safeEnd, joinChunks: true);
  }

  static List<List<_TimedWord>> _wrapWords(
    List<_TimedWord> timedWords,
    int maxTextW,
  ) {
    if (timedWords.isEmpty) return const [];
    final safeMaxW = max(1, maxTextW);

    // Keep syllable/char chunks of the same word grouped together so wrapping
    // never breaks inside a single word unless that word itself exceeds safeMaxW.
    final groups = <List<_TimedWord>>[];
    for (final w in timedWords) {
      if (groups.isEmpty || !w.joinWithPrevious) {
        groups.add([w]);
      } else {
        groups.last.add(w);
      }
    }

    final rows = <List<_TimedWord>>[];
    var curRow = <_TimedWord>[];
    var curW = 0;

    void flushRow() {
      if (curRow.isNotEmpty) {
        rows.add(curRow);
        curRow = <_TimedWord>[];
        curW = 0;
      }
    }

    for (final group in groups) {
      var groupW = 0;
      for (final w in group) {
        groupW += CliConsole.displayWidth(w.text);
      }

      if (groupW <= safeMaxW) {
        final sepW = curRow.isEmpty ? 0 : 1;
        if (curW + sepW + groupW > safeMaxW) {
          flushRow();
        }
        final actualSep = curRow.isEmpty ? 0 : 1;
        curRow.addAll(group);
        curW += actualSep + groupW;
        continue;
      }

      flushRow();
      for (final w in group) {
        final wWidth = CliConsole.displayWidth(w.text);
        if (wWidth > safeMaxW) {
          flushRow();
          final chunks = _wrapPlainText(w.text, safeMaxW);
          final totalLen = max(1, chunks.fold<int>(0, (s, c) => s + c.length));
          var tCursor = w.startMs;
          final dur = max(60, w.endMs - w.startMs);
          for (var ci = 0; ci < chunks.length; ci++) {
            final cText = chunks[ci];
            final cDur = ci == chunks.length - 1
                ? max(40, w.endMs - tCursor)
                : max(40, (dur * cText.length / totalLen).round());
            rows.add([
              _TimedWord(
                text: cText,
                startMs: tCursor,
                endMs: tCursor + cDur,
              ),
            ]);
            tCursor += cDur;
          }
          continue;
        }
        if (curW + wWidth > safeMaxW) {
          flushRow();
        }
        curRow.add(w);
        curW += wWidth;
      }
      flushRow();
    }
    flushRow();
    return rows;
  }

  static List<_TimedWord> _distributeWords(
    List<String> tokens,
    int startMs,
    int endMs, {
    bool joinChunks = false,
  }) {
    final totalSpan = max(120, endMs - startMs);
    final weights = <double>[];
    var weightSum = 0.0;
    for (final t in tokens) {
      final base = max(1, CliConsole.displayWidth(t)).toDouble();
      final punct = RegExp(r'[,.!?;:—–-]$').hasMatch(t) ? 1.2 : 0.0;
      final w = base + punct;
      weights.add(w);
      weightSum += w;
    }

    final out = <_TimedWord>[];
    var cursor = startMs.toDouble();
    for (var i = 0; i < tokens.length; i++) {
      final share = totalSpan * (weights[i] / max(1.0, weightSum));
      final wStart = cursor.round();
      cursor += share;
      final wEnd = i == tokens.length - 1
          ? max(wStart + 60, endMs)
          : max(wStart + 60, cursor.round());
      out.add(
        _TimedWord(
          text: tokens[i],
          startMs: wStart,
          endMs: wEnd,
          joinWithPrevious: joinChunks && i > 0,
        ),
      );
    }
    return out;
  }

  static List<String> _wrapPlainText(String text, int maxW) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return const [''];
    if (CliConsole.displayWidth(trimmed) <= maxW) return [trimmed];

    final words = trimmed.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    final rows = <String>[];
    final cur = StringBuffer();
    var curW = 0;

    void flush() {
      if (cur.isNotEmpty) {
        rows.add(cur.toString());
        cur.clear();
        curW = 0;
      }
    }

    for (final word in words) {
      final wW = CliConsole.displayWidth(word);
      if (wW > maxW) {
        flush();
        final units = _splitGraphemeUnits(word);
        final chunk = StringBuffer();
        var chunkW = 0;
        for (final u in units) {
          final uW = CliConsole.displayWidth(u);
          if (chunkW + uW > maxW && chunk.isNotEmpty) {
            rows.add(chunk.toString());
            chunk.clear();
            chunkW = 0;
          }
          chunk.write(u);
          chunkW += uW;
        }
        if (chunk.isNotEmpty) {
          rows.add(chunk.toString());
        }
        continue;
      }
      final sep = curW == 0 ? 0 : 1;
      if (curW + sep + wW > maxW) {
        flush();
      }
      if (curW > 0) {
        cur.write(' ');
        curW += 1;
      }
      cur.write(word);
      curW += wW;
    }
    flush();
    return rows.isEmpty ? const [''] : rows;
  }

  static List<String> _splitGraphemeUnits(String text) {
    if (text.isEmpty) return const [];
    final units = <String>[];
    final sb = StringBuffer();
    for (final rune in text.runes) {
      final w = CliConsole.runeDisplayWidth(rune);
      if (w == 0 && sb.isNotEmpty) {
        sb.writeCharCode(rune);
      } else {
        if (sb.isNotEmpty) {
          units.add(sb.toString());
          sb.clear();
        }
        sb.writeCharCode(rune);
      }
    }
    if (sb.isNotEmpty) {
      units.add(sb.toString());
    }
    return units;
  }

  static (int, int, int) _sampleCoverBilinear(
    CoverBitmap cover,
    double nx,
    double ny,
  ) {
    final maxX = cover.width - 1;
    final maxY = cover.height - 1;
    final fx = (nx.clamp(0.0, 1.0) * maxX);
    final fy = (ny.clamp(0.0, 1.0) * maxY);
    final x0 = fx.floor().clamp(0, maxX);
    final y0 = fy.floor().clamp(0, maxY);
    final x1 = min(maxX, x0 + 1);
    final y1 = min(maxY, y0 + 1);
    final tx = fx - x0;
    final ty = fy - y0;

    final p00 = cover.sample(x0, y0);
    final p10 = cover.sample(x1, y0);
    final p01 = cover.sample(x0, y1);
    final p11 = cover.sample(x1, y1);

    final w00 = (1.0 - tx) * (1.0 - ty);
    final w10 = tx * (1.0 - ty);
    final w01 = (1.0 - tx) * ty;
    final w11 = tx * ty;

    return (
      (p00.r * w00 + p10.r * w10 + p01.r * w01 + p11.r * w11).round().clamp(0, 255),
      (p00.g * w00 + p10.g * w10 + p01.g * w01 + p11.g * w11).round().clamp(0, 255),
      (p00.b * w00 + p10.b * w10 + p01.b * w01 + p11.b * w11).round().clamp(0, 255),
    );
  }

  static (int, int, int) _dimmedContext((int, int, int) muted, int distance) {
    final fade = (1.0 - (distance - 1) * 0.10).clamp(0.55, 1.0);
    return _lerpRgb(_canvasBg, muted, fade);
  }

  static (int, int, int) _lerpRgb(
    (int, int, int) a,
    (int, int, int) b,
    double t,
  ) {
    final ct = t.isFinite ? t.clamp(0.0, 1.0) : 0.0;
    return (
      (a.$1 + (b.$1 - a.$1) * ct).round().clamp(0, 255),
      (a.$2 + (b.$2 - a.$2) * ct).round().clamp(0, 255),
      (a.$3 + (b.$3 - a.$3) * ct).round().clamp(0, 255),
    );
  }

  static String _fgBg(
    (int, int, int) fg,
    (int, int, int) bg,
    String text, {
    bool bold = false,
    bool underline = false,
  }) {
    if (text.isEmpty) return '';
    final bPrefix = bold ? '1;' : '';
    final uStart = underline ? '\x1B[4m' : '';
    final uTail = underline ? '\x1B[24m' : '';
    return '\x1B[${bPrefix}38;2;${fg.$1};${fg.$2};${fg.$3};48;2;${bg.$1};${bg.$2};${bg.$3}m$uStart$text$uTail\x1B[0m';
  }

  static String _darkSpaces(int count) {
    if (count <= 0) return '';
    return '\x1B[48;2;${_canvasBg.$1};${_canvasBg.$2};${_canvasBg.$3}m${' ' * count}\x1B[0m';
  }

  static String _centerDarkBg(String content, int width) {
    final vis = CliConsole.displayWidth(content);
    if (vis >= width) {
      return _fitDarkBg(content, width);
    }
    final totalPad = width - vis;
    final leftPad = totalPad ~/ 2;
    final rightPad = totalPad - leftPad;
    return '${_darkSpaces(leftPad)}$content${_darkSpaces(rightPad)}';
  }

  static String _fitDarkBg(String content, int width) {
    final vis = CliConsole.displayWidth(content);
    if (vis == width) {
      return content.endsWith('\x1B[0m') ? content : '$content\x1B[0m';
    }
    if (vis < width) {
      final clean = content.endsWith('\x1B[0m') ? content : '$content\x1B[0m';
      return '$clean${_darkSpaces(width - vis)}';
    }
    final clipped = CliConsole.truncateVisible(content, width);
    final cVis = CliConsole.displayWidth(clipped);
    final tail = cVis < width ? _darkSpaces(width - cVis) : '';
    final out = '$clipped$tail';
    return out.endsWith('\x1B[0m') ? out : '$out\x1B[0m';
  }

  static String _ensureExactRow(String row, int innerW) {
    final vis = CliConsole.displayWidth(row);
    if (vis == innerW) {
      return row.endsWith('\x1B[0m') ? row : '$row\x1B[0m';
    }
    return _fitDarkBg(row, innerW);
  }

  static String _fmtMs(int ms) {
    final totalSec = max(0, ms ~/ 1000);
    final m = totalSec ~/ 60;
    final s = totalSec % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}

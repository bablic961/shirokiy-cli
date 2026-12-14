import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:shirokiy_cli/src/audio/audio_spectrum_service.dart';
import 'package:shirokiy_cli/src/audio/mpv_ffi_engine.dart';
import 'package:shirokiy_cli/src/cli/player_controller.dart';
import 'package:shirokiy_cli/src/cli/repl_shell.dart';
import 'package:shirokiy_cli/src/core/binary_locator.dart';
import 'package:shirokiy_cli/src/core/models.dart';
import 'package:shirokiy_cli/src/services/lyrics_service.dart';
import 'package:shirokiy_cli/src/terminal/win_console.dart';
import 'package:shirokiy_cli/src/terminal/win_tui_input.dart';
import 'package:shirokiy_cli/src/tui/cinema_stage_renderer.dart';
import 'package:shirokiy_cli/src/tui/shirokiy_tui.dart';
import 'package:shirokiy_cli/src/tui/terminal_cover_art.dart';
import 'package:test/test.dart';

class _ControllableFakeMpvEngine implements MpvFfiEngine {
  final List<String> openedSources = [];
  int currentPosMs = 0;
  int currentDurMs = 0;
  bool paused = false;
  bool idle = false;
  bool eof = false;
  String? icyTitle;

  @override
  String get dllPath => 'fake_mpv.dll';

  @override
  void open(String source, {bool autoPlay = true}) {
    openedSources.add(source);
    paused = !autoPlay;
    idle = false;
    eof = false;
  }

  @override
  void play() => paused = false;

  @override
  void pause() => paused = true;

  @override
  void stop() {
    paused = true;
    idle = true;
    currentPosMs = 0;
  }

  @override
  void seekMs(int ms) {
    currentPosMs = ms;
  }

  @override
  void setVolume(double volume01) {}

  @override
  void setMuted(bool muted) {}

  @override
  void setSpeed(double speed) {}

  @override
  void setEqualizer({
    required bool enabled,
    required List<double> bandGainsDb,
    double preampDb = 0.0,
    bool normalizeLoudness = false,
    bool trimSilence = false,
  }) {}

  @override
  void setAudioDevice(String deviceName) {}

  @override
  void setAudioBackend(String backend) {}

  @override
  void setWasapiExclusive(bool enabled) {}

  @override
  void setPropertyString(String name, String value) {}

  @override
  String? getPropertyString(String name) {
    if (name == 'metadata/by-key/icy-title' || name == 'media-title') {
      return icyTitle;
    }
    return null;
  }

  @override
  void setFlag(String name, bool value) {}

  @override
  bool getFlag(String name) => false;

  @override
  void setDouble(String name, double value) {}

  @override
  double? getDouble(String name) => null;

  @override
  int command(List<String> args) => 0;

  @override
  List<({String name, String description})> listAudioDevices() => const [];

  @override
  int? get positionMsOrNull => currentPosMs;

  @override
  int get positionMs => currentPosMs;

  @override
  int get durationMs => currentDurMs;

  @override
  bool get isPaused => paused;

  @override
  bool get isIdle => idle;

  @override
  bool get isEof => eof;

  @override
  bool get isBuffering => false;

  @override
  int get cacheDurationMs => 0;

  @override
  double? get audioBitrateKbps => 990.0;

  @override
  int? get sampleRateHz => 44100;

  @override
  String? get audioCodec => 'pcm';

  @override
  String? get fileFormat => 'wav';

  @override
  int? get bitrateKbps => 990;

  @override
  AudioSpecsSnapshot readSpecs() => const AudioSpecsSnapshot();

  @override
  void dispose() {}
}

String _stripAnsi(String s) =>
    s.replaceAll(RegExp(r'\x1B\[[0-9;?]*[A-Za-z]'), '');

List<String> _extractFrameLines(String frame) => frame
    .replaceFirst(RegExp(r'^\x1B\[H(?:\x1B\[\?25l)?'), '')
    .split(RegExp(r'\r?\n'));

final _underlineSpanRegex = RegExp(r'\x1B\[4m([^\x1B]+)\x1B\[24m');
final _fgRgbRegex = RegExp(r'\x1B\[(?:1;)?38;2;(\d+);(\d+);(\d+)');
final _bgRgbRegex = RegExp(r'\x1B\[(?:[0-9;]*;)?48;2;(\d+);(\d+);(\d+)');

String _underlinedText(List<String> lines) {
  final sb = StringBuffer();
  for (final l in lines) {
    for (final m in _underlineSpanRegex.allMatches(l)) {
      sb.write(m.group(1));
    }
  }
  return sb.toString();
}

List<({int r, int g, int b})> _extractAllFgRgbs(String ansi) => [
      for (final m in _fgRgbRegex.allMatches(ansi))
        (
          r: int.parse(m.group(1)!),
          g: int.parse(m.group(2)!),
          b: int.parse(m.group(3)!),
        ),
    ];

List<({int r, int g, int b})> _extractAllBgRgbs(String ansi) => [
      for (final m in _bgRgbRegex.allMatches(ansi))
        (
          r: int.parse(m.group(1)!),
          g: int.parse(m.group(2)!),
          b: int.parse(m.group(3)!),
        ),
    ];

int _maxSgrColorDistance(
  List<({int r, int g, int b})> colors,
  (int, int, int) ref,
) {
  var best = 9999;
  for (final c in colors) {
    final d = (c.r - ref.$1).abs() + (c.g - ref.$2).abs() + (c.b - ref.$3).abs();
    if (d < best) best = d;
  }
  return best;
}

({int r, int g, int b}) _bgAtColumn(String line, int targetCol) {
  var curBg = (r: 8, g: 10, b: 16);
  var col = 0;
  var i = 0;
  while (i < line.length) {
    if (line.codeUnitAt(i) == 0x1B &&
        i + 1 < line.length &&
        line.codeUnitAt(i + 1) == 0x5B) {
      final m = RegExp(r'\x1B\[([0-9;]*)m').matchAsPrefix(line, i);
      if (m != null) {
        final params = m.group(1)!.split(';').map((s) => int.tryParse(s) ?? 0).toList();
        var pi = 0;
        while (pi < params.length) {
          final p0 = params[pi];
          if (p0 == 0) {
            curBg = (r: 8, g: 10, b: 16);
            pi++;
          } else if (p0 == 48 && pi + 4 < params.length && params[pi + 1] == 2) {
            curBg = (r: params[pi + 2], g: params[pi + 3], b: params[pi + 4]);
            pi += 5;
          } else if (p0 == 38 && pi + 4 < params.length && params[pi + 1] == 2) {
            pi += 5;
          } else {
            pi++;
          }
        }
        i = m.end;
        continue;
      }
    }
    final rune = line.runes.skipWhile((_) => false).first;
    final rs = String.fromCharCode(rune);
    final w = CliConsole.runeDisplayWidth(rune);
    if (w > 0 && col == targetCol) {
      return curBg;
    }
    col += w;
    i += rs.length;
  }
  return curBg;
}

CoverBitmap _vividQuadrantBitmap(int w, int h) {
  final rgb = Uint8List(w * h * 3);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 3;
      if (x < w ~/ 2 && y < h ~/ 2) {
        rgb[i] = 245;
        rgb[i + 1] = 35;
        rgb[i + 2] = 75;
      } else if (x >= w ~/ 2 && y < h ~/ 2) {
        rgb[i] = 20;
        rgb[i + 1] = 215;
        rgb[i + 2] = 250;
      } else if (x < w ~/ 2 && y >= h ~/ 2) {
        rgb[i] = 250;
        rgb[i + 1] = 195;
        rgb[i + 2] = 25;
      } else {
        rgb[i] = 160;
        rgb[i + 1] = 55;
        rgb[i + 2] = 245;
      }
    }
  }
  return CoverBitmap(w, h, rgb);
}

CoverBitmap _solidBitmap(int w, int h, int r, int g, int b) {
  final rgb = Uint8List(w * h * 3);
  for (var i = 0; i < rgb.length; i += 3) {
    rgb[i] = r;
    rgb[i + 1] = g;
    rgb[i + 2] = b;
  }
  return CoverBitmap(w, h, rgb);
}

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final b in bytes) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : (crc >> 1);
    }
  }
  return crc ^ 0xFFFFFFFF;
}

List<int> _pngChunk(String type, List<int> data) {
  final typeBytes = type.codeUnits;
  final body = [...typeBytes, ...data];
  final crc = _crc32(body);
  final out = BytesBuilder();
  final lenBd = ByteData(4)..setUint32(0, data.length, Endian.big);
  out.add(lenBd.buffer.asUint8List());
  out.add(body);
  final crcBd = ByteData(4)..setUint32(0, crc, Endian.big);
  out.add(crcBd.buffer.asUint8List());
  return out.takeBytes();
}

File _writeTestPng(Directory dir, String name, CoverBitmap bmp) {
  final rawRows = BytesBuilder();
  for (var y = 0; y < bmp.height; y++) {
    rawRows.addByte(0); // filter type 0
    for (var x = 0; x < bmp.width; x++) {
      final px = bmp.sample(x, y);
      rawRows
        ..addByte(px.r)
        ..addByte(px.g)
        ..addByte(px.b);
    }
  }
  final ihdr = ByteData(13)
    ..setUint32(0, bmp.width, Endian.big)
    ..setUint32(4, bmp.height, Endian.big)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 2) // RGB
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  final compressed = ZLibCodec().encode(rawRows.takeBytes());
  final out = BytesBuilder()
    ..add([137, 80, 78, 71, 13, 10, 26, 10])
    ..add(_pngChunk('IHDR', ihdr.buffer.asUint8List()))
    ..add(_pngChunk('IDAT', compressed))
    ..add(_pngChunk('IEND', const []));
  final f = File(p.join(dir.path, name));
  f.writeAsBytesSync(out.takeBytes(), flush: true);
  return f;
}

/// Writes a multi-segment mono 16-bit PCM WAV file:
/// - [0..700ms): loud 85 Hz bass (amp 0.90)
/// - [700..1400ms): loud 1000 Hz mid (amp 0.90)
/// - [1400..2100ms): silence (amp 0.0)
File _writeMultiSegmentWav(
  Directory dir,
  String name, {
  int sampleRate = 22050,
}) {
  const totalMs = 2100;
  final numSamples = (sampleRate * totalMs) ~/ 1000;
  final dataBytes = numSamples * 2;
  final bd = ByteData(44 + dataBytes);

  void ascii(int off, String s) {
    for (var i = 0; i < s.length; i++) {
      bd.setUint8(off + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  bd.setUint32(4, 36 + dataBytes, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  bd.setUint32(16, 16, Endian.little);
  bd.setUint16(20, 1, Endian.little);
  bd.setUint16(22, 1, Endian.little);
  bd.setUint32(24, sampleRate, Endian.little);
  bd.setUint32(28, sampleRate * 2, Endian.little);
  bd.setUint16(32, 2, Endian.little);
  bd.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  bd.setUint32(40, dataBytes, Endian.little);

  for (var i = 0; i < numSamples; i++) {
    final tMs = (i * 1000) / sampleRate;
    final double val;
    if (tMs < 700.0) {
      val = 0.90 * sin(2.0 * pi * 85.0 * i / sampleRate);
    } else if (tMs < 1400.0) {
      val = 0.90 * sin(2.0 * pi * 1000.0 * i / sampleRate);
    } else {
      val = 0.0;
    }
    bd.setInt16(44 + i * 2, (val * 32767.0).round().clamp(-32768, 32767), Endian.little);
  }

  final f = File(p.join(dir.path, name));
  f.writeAsBytesSync(bd.buffer.asUint8List(), flush: true);
  return f;
}

void _assertExactFrameGeometry(List<String> lines, int w, int h, {String? reason}) {
  expect(lines.length, h, reason: reason);
  for (var i = 0; i < lines.length; i++) {
    expect(
      CliConsole.displayWidth(lines[i]),
      w,
      reason: '${reason ?? 'frame'} row $i width mismatch',
    );
  }
}

void main() {
  group('Tier 1 — Feature Coverage (R1–R3 & Stage Preservation)', () {
    test('All 5 StudioStageView modes remain intact, distinct, and free of graphics leaks in cinemaStage', () {
      expect(StudioStageView.values, [
        StudioStageView.split,
        StudioStageView.zenStage,
        StudioStageView.cinemaLyrics,
        StudioStageView.cinemaStage,
        StudioStageView.miniBar,
      ]);
      expect(
        StudioStageView.values.map((v) => v.label).toList(),
        ['Studio Split', 'Zen Обложка', 'Cinema Текст', 'Cinema Stage', 'Mini-Bar'],
      );

      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
        engine: _ControllableFakeMpvEngine(),
      );
      addTearDown(controller.dispose);
      controller.db.setSetting('cli_cover_style', CoverRenderStyle.hdSixel.name);

      final tui = ShirokiyTui(controller, ReplShell(controller));
      final renderedByMode = <StudioStageView, String>{};
      for (final mode in StudioStageView.values) {
        tui.stageView = mode;
        final textFrame = tui.renderFrameString(120, 35);
        renderedByMode[mode] = textFrame;
        final lines = _extractFrameLines(textFrame);
        _assertExactFrameGeometry(lines, 120, 35, reason: 'mode ${mode.name}');
        expect(_stripAnsi(textFrame).trim(), isNotEmpty);
      }

      // Every stage view renders a visibly distinct layout
      expect(renderedByMode.values.toSet().length, 5);
      // Cinema Stage emits no Sixel/Kitty raw protocol graphics overlays even in renderFrameWithGraphics
      tui.stageView = StudioStageView.cinemaStage;
      final gfxCinema = tui.renderFrameWithGraphics(120, 35);
      expect(gfxCinema.contains('\x1BP'), isFalse);
      expect(gfxCinema.contains('\x1B_G'), isFalse);
      final cleanCinema = gfxCinema
          .replaceAll('\x1B[?2026h', '')
          .replaceAll('\x1B[?2026l', '')
          .replaceAll(TerminalCoverRenderer.clearKittyGraphics, '');
      _assertExactFrameGeometry(
        _extractFrameLines(cleanCinema),
        120,
        35,
        reason: 'cinemaStage renderFrameWithGraphics',
      );
    });

    test('R1: Dark split-screen canvas, vertical divider, and cover-adaptive palette application', () {
      final redCover = _solidBitmap(48, 48, 235, 38, 62);
      final cyanCover = _solidBitmap(48, 48, 22, 204, 245);
      final redPal = TerminalCoverRenderer.extractAdaptivePalette(redCover);
      final cyanPal = TerminalCoverRenderer.extractAdaptivePalette(cyanCover);

      expect(redPal.primary, isNot(equals(cyanPal.primary)));
      expect(redPal.glow, isNot(equals(cyanPal.glow)));
      expect(redPal.highlight, isNot(equals(cyanPal.highlight)));

      final hotSpectrum = AudioSpectrumSnapshot.fromBands(
        List<double>.filled(32, 0.85),
        isRealTelemetry: true,
        sourceLabel: 'test',
      );
      final lyrics = LyricsResult(
        syncedLines: LyricsService.parseLrc('[00:01.00]<00:01.00>Red <00:02.00>Night\n'),
      );

      final redFrame = CinemaStageRenderer.renderFrame(
        innerW: 118,
        bodyH: 28,
        cover: redCover,
        palette: redPal,
        spectrum: hotSpectrum,
        lyrics: lyrics,
        isLyricsLoading: false,
        isLiveStream: false,
        trackTitle: 'Crimson',
        trackArtist: 'Artist',
        liveIcyTitle: null,
        positionMs: 1200,
        durationMs: 60000,
        lyricsOffsetMs: 0,
        isPlaying: true,
        frameTick: 3,
        discState: CinemaDiscState(),
        cellAspect: 2.0,
      );
      final cyanFrame = CinemaStageRenderer.renderFrame(
        innerW: 118,
        bodyH: 28,
        cover: cyanCover,
        palette: cyanPal,
        spectrum: hotSpectrum,
        lyrics: lyrics,
        isLyricsLoading: false,
        isLiveStream: false,
        trackTitle: 'Cyan',
        trackArtist: 'Artist',
        liveIcyTitle: null,
        positionMs: 1200,
        durationMs: 60000,
        lyricsOffsetMs: 0,
        isPlaying: true,
        frameTick: 3,
        discState: CinemaDiscState(),
        cellAspect: 2.0,
      );

      final leftW = (118 * 0.44).round();
      for (final row in redFrame) {
        final stripped = _stripAnsi(row);
        expect(stripped[leftW], '│');
        expect(row.contains('\x1B[48;2;8;10;16m'), isTrue);
      }
      final redFgs = _extractAllFgRgbs(redFrame.join('\n'));
      final cyanFgs = _extractAllFgRgbs(cyanFrame.join('\n'));
      final redBgs = _extractAllBgRgbs(redFrame.join('\n'));
      final cyanBgs = _extractAllBgRgbs(cyanFrame.join('\n'));
      expect(_maxSgrColorDistance(redFgs, redPal.highlight), lessThan(4));
      expect(_maxSgrColorDistance(cyanFgs, cyanPal.highlight), lessThan(4));
      expect(_maxSgrColorDistance(redBgs, (8, 10, 16)), 0);
      expect(redBgs, isNot(equals(cyanBgs)));
      expect(redFrame, isNot(equals(cyanFrame)));
    });

    test('R2: Circular cover masking, center spindle hole, rotation across frames, and real FFT radial spectrum reactivity', () async {
      final tmpDir = await Directory.systemTemp.createTemp('shirokiy_e2e_r2_');
      Future<void> cleanupR2() async {
        for (var attempt = 0; attempt < 20; attempt++) {
          if (!await tmpDir.exists()) return;
          try {
            await tmpDir.delete(recursive: true);
            return;
          } catch (_) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }
      }
      addTearDown(cleanupR2);
      final wav = _writeMultiSegmentWav(tmpDir, 'multi_tone.wav');
      final cover = _vividQuadrantBitmap(64, 64);
      final pal = TerminalCoverRenderer.extractAdaptivePalette(cover);

      final spectrumSvc = AudioSpectrumService(
        bandCount: 32,
        enableFfmpeg: true,
        enableWasapiLoopback: false,
      );
      addTearDown(spectrumSvc.dispose);

      final ffmpeg = await CliBinaryLocator.find('ffmpeg');
      AudioSpectrumSnapshot? bassSnap;
      if (ffmpeg != null) {
        spectrumSvc.onTrackLoaded(trackKey: 'e2e_tone', localOrStreamSource: wav.path);
        for (var i = 0; i < 45; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          final s = spectrumSvc.sample(
            positionMs: 250,
            isPlaying: true,
            isStream: false,
            frameTick: i,
          );
          if (s.isRealTelemetry && s.rms > 0.25) {
            bassSnap = s;
            break;
          }
        }
        expect(bassSnap, isNotNull);
        expect(bassSnap!.sourceLabel, 'ffmpeg-fft');
      } else {
        spectrumSvc.seedTimelineForTest({
          250: AudioSpectrumSnapshot.fromBands(
            List<double>.filled(32, 0.88),
            isRealTelemetry: true,
            sourceLabel: 'seeded-fallback',
          ),
        });
        bassSnap = spectrumSvc.sample(
          positionMs: 250,
          isPlaying: true,
          isStream: false,
          frameTick: 1,
        );
      }

      // Paused fallback decays and has isRealTelemetry == false
      final pausedSnap = spectrumSvc.sample(
        positionMs: 250,
        isPlaying: false,
        isStream: false,
        frameTick: 2,
      );
      expect(pausedSnap.isRealTelemetry, isFalse);

      final discState = CinemaDiscState();
      final pausedFrame = CinemaStageRenderer.renderFrame(
        innerW: 118,
        bodyH: 28,
        cover: cover,
        palette: pal,
        spectrum: pausedSnap,
        lyrics: null,
        isLyricsLoading: false,
        isLiveStream: false,
        trackTitle: 'Audio Test',
        trackArtist: 'Band',
        liveIcyTitle: null,
        positionMs: 250,
        durationMs: 2100,
        lyricsOffsetMs: 0,
        isPlaying: false,
        frameTick: 1,
        discState: discState,
        cellAspect: 2.0,
      );

      // Center spindle hole at center of left disc pane must be dark canvas (8,10,16)
      final leftW = (118 * 0.44).round();
      final discCenterRow = (28 - 2) ~/ 2;
      final discCenterCol = leftW ~/ 2;
      final holeBg = _bgAtColumn(pausedFrame[discCenterRow], discCenterCol);
      expect(holeBg, (r: 8, g: 10, b: 16));
      // Corners of left pane outside the circle must also stay dark canvas (circular masking)
      expect(_bgAtColumn(pausedFrame[0], 0), (r: 8, g: 10, b: 16));
      expect(_bgAtColumn(pausedFrame[0], leftW - 1), (r: 8, g: 10, b: 16));
      expect(discState.angleRad, 0.0);

      // Consecutive playing frames with real bass spectrum rotate and light up perimeter
      final playDisc = CinemaDiscState();
      final playFrames = <List<String>>[];
      final angles = <double>[];
      for (var f = 1; f <= 4; f++) {
        final frame = CinemaStageRenderer.renderFrame(
          innerW: 118,
          bodyH: 28,
          cover: cover,
          palette: pal,
          spectrum: bassSnap,
          lyrics: null,
          isLyricsLoading: false,
          isLiveStream: false,
          trackTitle: 'Audio Test',
          trackArtist: 'Band',
          liveIcyTitle: null,
          positionMs: 250 + f * 60,
          durationMs: 2100,
          lyricsOffsetMs: 0,
          isPlaying: true,
          frameTick: f,
          discState: playDisc,
          cellAspect: 2.0,
        );
        playFrames.add(frame);
        angles.add(playDisc.angleRad);
      }

      for (var i = 1; i < angles.length; i++) {
        expect(angles[i], greaterThan(angles[i - 1]));
        expect(playFrames[i], isNot(equals(playFrames[i - 1])));
      }

      final pausedHalfBlocks = '▀'.allMatches(pausedFrame.join()).length;
      final hotHalfBlocks = '▀'.allMatches(playFrames.last.join()).length;
      expect(hotHalfBlocks, greaterThan(pausedHalfBlocks));
    });

    test('R3: Synced word-by-word karaoke highlighting for Enhanced LRC and interpolated LRCLIB', () {
      final pal = TerminalCoverRenderer.extractAdaptivePalette(_vividQuadrantBitmap(24, 24));
      final spec = AudioSpectrumSnapshot.idle();
      final state = CinemaDiscState();

      final parsed = LyricsService.parseLrc(
        '[00:01.00]<00:01.00>First <00:01.60>Second <00:02.20>Third\n'
        '[00:04.00]Plain interpolated line here\n'
        '[00:07.00]Final chorus\n',
      );
      final lyrics = LyricsResult(syncedLines: parsed);

      final t1 = CinemaStageRenderer.renderFrame(
        innerW: 118,
        bodyH: 28,
        cover: null,
        palette: pal,
        spectrum: spec,
        lyrics: lyrics,
        isLyricsLoading: false,
        isLiveStream: false,
        trackTitle: 'Karaoke Song',
        trackArtist: 'Singer',
        liveIcyTitle: null,
        positionMs: 1150,
        durationMs: 10000,
        lyricsOffsetMs: 0,
        isPlaying: true,
        frameTick: 1,
        discState: state,
        cellAspect: 2.0,
      );
      final t2 = CinemaStageRenderer.renderFrame(
        innerW: 118,
        bodyH: 28,
        cover: null,
        palette: pal,
        spectrum: spec,
        lyrics: lyrics,
        isLyricsLoading: false,
        isLiveStream: false,
        trackTitle: 'Karaoke Song',
        trackArtist: 'Singer',
        liveIcyTitle: null,
        positionMs: 1800,
        durationMs: 10000,
        lyricsOffsetMs: 0,
        isPlaying: true,
        frameTick: 2,
        discState: state,
        cellAspect: 2.0,
      );
      final t3 = CinemaStageRenderer.renderFrame(
        innerW: 118,
        bodyH: 28,
        cover: null,
        palette: pal,
        spectrum: spec,
        lyrics: lyrics,
        isLyricsLoading: false,
        isLiveStream: false,
        trackTitle: 'Karaoke Song',
        trackArtist: 'Singer',
        liveIcyTitle: null,
        positionMs: 2450,
        durationMs: 10000,
        lyricsOffsetMs: 0,
        isPlaying: true,
        frameTick: 3,
        discState: state,
        cellAspect: 2.0,
      );

      expect(_underlinedText(t1), contains('First'));
      expect(_underlinedText(t2), contains('Second'));
      expect(_underlinedText(t3), contains('Third'));

      // Context upcoming line also visible in right pane
      expect(_stripAnsi(t1.join('\n')), contains('Plain interpolated line here'));

      // Interpolated LRCLIB line (no explicit word tags) advances from early to late words
      final interpStart = CinemaStageRenderer.renderFrame(
        innerW: 118,
        bodyH: 28,
        cover: null,
        palette: pal,
        spectrum: spec,
        lyrics: lyrics,
        isLyricsLoading: false,
        isLiveStream: false,
        trackTitle: 'Karaoke Song',
        trackArtist: 'Singer',
        liveIcyTitle: null,
        positionMs: 4100,
        durationMs: 10000,
        lyricsOffsetMs: 0,
        isPlaying: true,
        frameTick: 4,
        discState: state,
        cellAspect: 2.0,
      );
      final interpEnd = CinemaStageRenderer.renderFrame(
        innerW: 118,
        bodyH: 28,
        cover: null,
        palette: pal,
        spectrum: spec,
        lyrics: lyrics,
        isLyricsLoading: false,
        isLiveStream: false,
        trackTitle: 'Karaoke Song',
        trackArtist: 'Singer',
        liveIcyTitle: null,
        positionMs: 6600,
        durationMs: 10000,
        lyricsOffsetMs: 0,
        isPlaying: true,
        frameTick: 5,
        discState: state,
        cellAspect: 2.0,
      );
      expect(_underlinedText(interpStart), contains('Plain'));
      expect(_underlinedText(interpEnd), contains('here'));
      // Past line remains visible as context
      expect(_stripAnsi(interpStart.join('\n')), contains('First Second Third'));
    });
  });

  group('Tier 2 — Boundary & Corner Cases', () {
    test('Responsive dimensions (80x24, 120x35, 160x45, 76x22) and compact narrow fallback (48x18) have zero overflow', () {
      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
        engine: _ControllableFakeMpvEngine(),
      );
      addTearDown(controller.dispose);
      final tui = ShirokiyTui(controller, ReplShell(controller))
        ..stageView = StudioStageView.cinemaStage;

      for (final (w, h) in [(76, 22), (80, 24), (120, 35), (160, 45)]) {
        final frame = tui.renderFrameString(w, h);
        final lines = _extractFrameLines(frame);
        _assertExactFrameGeometry(lines, w, h, reason: 'TUI cinemaStage ${w}x$h');
      }

      // Very narrow terminal (< 52 columns) hits compact stacked fallback cleanly
      final pal = TerminalCoverRenderer.extractAdaptivePalette(null);
      final compact = CinemaStageRenderer.renderFrame(
        innerW: 48,
        bodyH: 18,
        cover: _vividQuadrantBitmap(16, 16),
        palette: pal,
        spectrum: AudioSpectrumSnapshot.idle(),
        lyrics: LyricsResult(
          syncedLines: LyricsService.parseLrc('[00:00.00]<00:00.00>Compact <00:01.00>Stage\n'),
        ),
        isLyricsLoading: false,
        isLiveStream: false,
        trackTitle: 'Compact Track Title Exceeding 48 Cols',
        trackArtist: 'Long Artist Name',
        liveIcyTitle: null,
        positionMs: 300,
        durationMs: 10000,
        lyricsOffsetMs: 0,
        isPlaying: true,
        frameTick: 2,
        discState: CinemaDiscState(),
        cellAspect: 2.0,
      );
      _assertExactFrameGeometry(compact, 48, 18, reason: 'Compact stacked 48x18');
      for (final line in compact) {
        expect(line.endsWith('\x1B[0m'), isTrue);
      }
      expect(_stripAnsi(compact.join('\n')), contains('Compact'));
    });

    test('Null, 1x1, pure black, pure white, and grayscale covers degrade gracefully with readable contrast', () {
      final covers = <String, CoverBitmap?>{
        'null': null,
        '1x1': _solidBitmap(1, 1, 200, 40, 180),
        'black': _solidBitmap(16, 16, 0, 0, 0),
        'white': _solidBitmap(16, 16, 255, 255, 255),
        'gray': _solidBitmap(24, 24, 128, 128, 128),
      };

      for (final entry in covers.entries) {
        final pal = TerminalCoverRenderer.extractAdaptivePalette(entry.value);
        final hiLuma =
            0.299 * pal.highlight.$1 + 0.587 * pal.highlight.$2 + 0.114 * pal.highlight.$3;
        expect(hiLuma, greaterThan(175), reason: 'highlight readable for ${entry.key}');

        final rows = CinemaStageRenderer.renderFrame(
          innerW: 90,
          bodyH: 22,
          cover: entry.value,
          palette: pal,
          spectrum: AudioSpectrumSnapshot.idle(),
          lyrics: const LyricsResult(
            syncedLines: [LyricLine(timestampMs: 0, text: 'Fallback contrast check')],
          ),
          isLyricsLoading: false,
          isLiveStream: false,
          trackTitle: 'Cover ${entry.key}',
          trackArtist: 'Tester',
          liveIcyTitle: null,
          positionMs: 200,
          durationMs: 5000,
          lyricsOffsetMs: 0,
          isPlaying: true,
          frameTick: 1,
          discState: CinemaDiscState(),
          cellAspect: 2.0,
        );
        _assertExactFrameGeometry(rows, 90, 22, reason: 'cover ${entry.key}');
      }
    });

    test('Degenerate spectrum states (empty bands, zero, saturated 1.0, NaN) and lyrics states render safely', () {
      final pal = TerminalCoverRenderer.extractAdaptivePalette(null);
      final spectra = [
        AudioSpectrumSnapshot.fromBands(const [], isRealTelemetry: false, sourceLabel: 'empty'),
        AudioSpectrumSnapshot.fromBands(List<double>.filled(32, 0.0), isRealTelemetry: true, sourceLabel: 'zero'),
        AudioSpectrumSnapshot.fromBands(List<double>.filled(32, 1.0), isRealTelemetry: true, sourceLabel: 'peak'),
        AudioSpectrumSnapshot.fromBands([double.nan, double.infinity, -1.0, 2.5], isRealTelemetry: true, sourceLabel: 'dirty'),
      ];

      for (final sp in spectra) {
        final rows = CinemaStageRenderer.renderFrame(
          innerW: 84,
          bodyH: 20,
          cover: null,
          palette: pal,
          spectrum: sp,
          lyrics: null,
          isLyricsLoading: false,
          isLiveStream: false,
          trackTitle: null,
          trackArtist: null,
          liveIcyTitle: null,
          positionMs: 0,
          durationMs: 0,
          lyricsOffsetMs: 0,
          isPlaying: true,
          frameTick: 3,
          discState: CinemaDiscState(),
          cellAspect: 2.0,
        );
        _assertExactFrameGeometry(rows, 84, 20, reason: 'spectrum ${sp.sourceLabel}');
        expect(_stripAnsi(rows.join('\n')), contains('CINEMA STAGE'));
      }
    });

    test('Long Cyrillic, CJK wide glyphs, and combining marks maintain exact terminal column width', () {
      final pal = TerminalCoverRenderer.extractAdaptivePalette(_vividQuadrantBitmap(20, 20));
      final unicodeLyrics = LyricsResult(
        syncedLines: LyricsService.parseLrc(
          '[00:00.00]Предыдущая русская строка для контекста\n'
          '[00:01.00]<00:01.00>東京タワー <00:01.50>e\u0301clair <00:02.00>Сверхдлинная_русская_фраза_караоке_без_обрезания\n'
          '[00:05.00]日本語テスト café\u0301 следующая\n',
        ),
      );

      for (final pos in [1150, 1650, 2200]) {
        final rows = CinemaStageRenderer.renderFrame(
          innerW: 78,
          bodyH: 17,
          cover: _vividQuadrantBitmap(20, 20),
          palette: pal,
          spectrum: AudioSpectrumSnapshot.idle(),
          lyrics: unicodeLyrics,
          isLyricsLoading: false,
          isLiveStream: false,
          trackTitle: '東京 • Широкий E2E café\u0301',
          trackArtist: 'Артист 日本語',
          liveIcyTitle: null,
          positionMs: pos,
          durationMs: 9000,
          lyricsOffsetMs: 0,
          isPlaying: true,
          frameTick: pos ~/ 200,
          discState: CinemaDiscState(),
          cellAspect: 2.0,
        );
        _assertExactFrameGeometry(rows, 78, 17, reason: 'unicode @$pos');
        for (final r in rows) {
          expect(r.endsWith('\x1B[0m'), isTrue);
        }
      }
    });
  });

  group('Tier 3 — Cross-Feature Combinations', () {
    test('Full stack: PlayerController + LyricsService + real AudioSpectrumService (ffmpeg) + real PNG cover + ShirokiyTui', () async {
      final tmpDir = await Directory.systemTemp.createTemp('shirokiy_e2e_t3_');
      Future<void> cleanupDir() async {
        for (var attempt = 0; attempt < 20; attempt++) {
          if (!await tmpDir.exists()) return;
          try {
            await tmpDir.delete(recursive: true);
            return;
          } catch (_) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }
      }

      final wav = _writeMultiSegmentWav(tmpDir, 'full_track.wav');
      final png = _writeTestPng(tmpDir, 'cover.png', _vividQuadrantBitmap(64, 64));

      final lyrics = LyricsService()
        ..seedCacheForTest(
          artist: 'E2E Band',
          title: 'Full Pipeline',
          result: LyricsResult(
            syncedLines: LyricsService.parseLrc(
              '[00:00.00]<00:00.00>Neon <00:00.75>Pulse <00:01.50>Waves\n'
              '[00:02.00]Second verse line\n',
            ),
          ),
        );

      final spectrum = AudioSpectrumService(
        bandCount: 32,
        enableFfmpeg: true,
        enableWasapiLoopback: false,
      );
      final engine = _ControllableFakeMpvEngine()..currentDurMs = 2100;
      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
        engine: engine,
        lyricsService: lyrics,
        spectrumService: spectrum,
      );

      addTearDown(() async {
        controller.dispose();
        await cleanupDir();
      });

      final track = Track(
        id: 'e2e_full_1',
        title: 'Full Pipeline',
        artist: 'E2E Band',
        filePath: wav.path,
        artworkPath: png.path,
        durationMs: 2100,
        bitrateKbps: 990,
        addedAt: DateTime.now(),
      );

      await controller.playTracks([track]);
      final tui = ShirokiyTui(controller, ReplShell(controller))
        ..stageView = StudioStageView.cinemaStage;

      // Trigger cover prefetch + ffmpeg audio spectrum decode
      tui.renderFrameString(120, 35);
      final ffmpeg = await CliBinaryLocator.find('ffmpeg');
      if (ffmpeg != null) {
        var ready = false;
        for (var i = 0; i < 45; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          tui.renderFrameString(120, 35, advanceTick: false);
          final snap = spectrum.sample(
            positionMs: 200,
            isPlaying: true,
            isStream: false,
            frameTick: i,
          );
          if (snap.isRealTelemetry) {
            ready = true;
            break;
          }
        }
        expect(ready, isTrue);
      }

      controller.seekMs(100);
      final frameA = tui.renderFrameString(120, 35);
      _assertExactFrameGeometry(_extractFrameLines(frameA), 120, 35);
      expect(_underlinedText(_extractFrameLines(frameA)), contains('Neon'));

      controller.seekMs(850);
      final frameB = tui.renderFrameString(120, 35);
      _assertExactFrameGeometry(_extractFrameLines(frameB), 120, 35);
      expect(_underlinedText(_extractFrameLines(frameB)), contains('Pulse'));
      expect(frameA, isNot(equals(frameB)));
    });

    test('Stage cycling via s, Esc, Command Palette (Ctrl+K), stage badge mouse click, and queue focus reset', () async {
      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
        engine: _ControllableFakeMpvEngine(),
      );
      addTearDown(controller.dispose);
      final tui = ShirokiyTui(controller, ReplShell(controller));

      // Cycle via 's': split -> zenStage -> cinemaLyrics -> cinemaStage -> miniBar -> split
      expect(tui.stageView, StudioStageView.split);
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 's'));
      expect(tui.stageView, StudioStageView.zenStage);
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 's'));
      expect(tui.stageView, StudioStageView.cinemaLyrics);
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 's'));
      expect(tui.stageView, StudioStageView.cinemaStage);
      expect(controller.db.getSetting('cli_stage_view'), 'cinemaStage');

      // Esc from cinemaStage returns to split
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.escape));
      expect(tui.stageView, StudioStageView.split);

      // Ctrl+K Command Palette -> type 'Cinema Stage' -> Enter selects cinemaStage
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.ctrlK));
      for (final ch in 'Cinema Stage'.split('')) {
        await tui.dispatchEvent(TuiKeyEvent(TuiKey.char, char: ch));
      }
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.enter));
      expect(tui.stageView, StudioStageView.cinemaStage);

      // Stage badge mouse click on row 0 advances cinemaStage -> miniBar
      final frame = tui.renderFrameString(120, 35);
      final topRowPlain = _stripAnsi(_extractFrameLines(frame).first);
      final badgeCol = topRowPlain.indexOf('[Cinema Stage]');
      expect(badgeCol, greaterThan(0));
      await tui.dispatchEvent(
        TuiKeyEvent(TuiKey.mouseClick, mouseX: badgeCol + 2, mouseY: 0),
      );
      expect(tui.stageView, StudioStageView.miniBar);

      // Queue focus resets when cycling into cinemaStage via 's'
      tui.stageView = StudioStageView.split;
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'q'));
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 's')); // zenStage
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 's')); // cinemaLyrics
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 's')); // cinemaStage
      expect(tui.stageView, StudioStageView.cinemaStage);
      // Pressing Esc now exits cinemaStage rather than closing stale queue focus
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.escape));
      expect(tui.stageView, StudioStageView.split);
    });

    test('Pause/resume (Space), lyrics offset ([ / ] / \\), theme (T), and No Censure (m) interact cleanly', () async {
      final tmpDir = await Directory.systemTemp.createTemp('shirokiy_e2e_controls_');
      addTearDown(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
      final wav = _writeMultiSegmentWav(tmpDir, 'ctrl.wav');

      final lyrics = LyricsService()
        ..seedCacheForTest(
          artist: 'Sync Artist',
          title: 'Sync Song',
          result: LyricsResult(
            syncedLines: LyricsService.parseLrc(
              '[00:00.50]<00:00.50>Early <00:03.00>Middle <00:06.00>Late\n'
              '[00:08.00]Outro\n',
            ),
          ),
        );
      final spectrum = AudioSpectrumService(
        enableFfmpeg: false,
        enableWasapiLoopback: false,
      )..injectSnapshotForTest(
          AudioSpectrumSnapshot.fromBands(
            List<double>.filled(32, 0.90),
            isRealTelemetry: true,
            sourceLabel: 'injected',
          ),
        );

      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
        engine: _ControllableFakeMpvEngine()..currentDurMs = 10000,
        lyricsService: lyrics,
        spectrumService: spectrum,
      );
      addTearDown(controller.dispose);

      await controller.playTracks([
        Track(
          id: 'trk_sync',
          title: 'Sync Song',
          artist: 'Sync Artist',
          filePath: wav.path,
          durationMs: 10000,
          addedAt: DateTime.now(),
        ),
      ]);

      final tui = ShirokiyTui(controller, ReplShell(controller))
        ..stageView = StudioStageView.cinemaStage;

      // At 1500ms with 0ms offset -> 'Early' is active (>= 1000ms margin from 500ms and 3000ms even with +450ms _posSyncWatch cap)
      controller.seekMs(1500);
      final f0 = tui.renderFrameString(120, 35);
      expect(_underlinedText(_extractFrameLines(f0)), contains('Early'));

      // Press ']' 10 times -> +2500ms offset -> effective 4000..4450ms -> 'Middle' is active (>= 1000ms margin from 3000ms and 6000ms)
      for (var i = 0; i < 10; i++) {
        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: ']'));
      }
      expect(controller.lyricsOffsetMs, 2500);
      final fPlus = tui.renderFrameString(120, 35);
      expect(_underlinedText(_extractFrameLines(fPlus)), contains('Middle'));

      // Press '\' -> reset to 0ms -> back to 'Early' (effective 1500..1950ms, >= 1000ms margin from 3000ms)
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: r'\'));
      expect(controller.lyricsOffsetMs, 0);
      final fReset = tui.renderFrameString(120, 35);
      expect(_underlinedText(_extractFrameLines(fReset)), contains('Early'));

      // Space pauses playback and decays spectrum
      expect(controller.isPlaying, isTrue);
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: ' '));
      expect(controller.isPlaying, isFalse);
      final pausedFrame = tui.renderFrameString(120, 35);
      expect(_stripAnsi(pausedFrame), contains('⏸'));

      // Space resumes playback
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: ' '));
      expect(controller.isPlaying, isTrue);
      final resumedFrame = tui.renderFrameString(120, 35);
      expect(_stripAnsi(resumedFrame), contains('▶'));

      // Theme cycling (T) and No Censure (m) keep geometry intact
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'T'));
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'm'));
      final styledFrame = tui.renderFrameString(120, 35);
      _assertExactFrameGeometry(_extractFrameLines(styledFrame), 120, 35);
    });
  });

  group('Tier 4 — Real-World Application Scenarios', () {
    test('Multi-frame song playback with Russian LRCLIB + multi-color cover + dynamic spectrum', () async {
      final tmpDir = await Directory.systemTemp.createTemp('shirokiy_e2e_t4_ru_');
      addTearDown(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
      final wav = _writeMultiSegmentWav(tmpDir, 'ru_song.wav');

      final lyrics = LyricsService()
        ..seedCacheForTest(
          artist: 'Кишлак',
          title: 'Ночной город',
          result: LyricsResult(
            syncedLines: LyricsService.parseLrc(
              '[00:00.50]Первый свет горит в окне\n'
              '[00:05.50]Второй такт звучит сильней\n'
              '[00:10.50]\n'
              '[00:12.50]Финал\n',
            ),
          ),
        );
      final spectrum = AudioSpectrumService(
        bandCount: 32,
        enableFfmpeg: false,
        enableWasapiLoopback: false,
      )..seedTimelineForTest({
          500: AudioSpectrumSnapshot.fromBands(
            List<double>.generate(32, (i) => i < 8 ? 0.92 : 0.25),
            isRealTelemetry: true,
            sourceLabel: 'bass-hit',
          ),
          5600: AudioSpectrumSnapshot.fromBands(
            List<double>.generate(32, (i) => i >= 8 && i < 20 ? 0.88 : 0.20),
            isRealTelemetry: true,
            sourceLabel: 'mid-hit',
          ),
          10600: AudioSpectrumSnapshot.fromBands(
            List<double>.filled(32, 0.12),
            isRealTelemetry: true,
            sourceLabel: 'quiet-gap',
          ),
        });

      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
        engine: _ControllableFakeMpvEngine()..currentDurMs = 14000,
        lyricsService: lyrics,
        spectrumService: spectrum,
      );
      addTearDown(controller.dispose);

      await controller.playTracks([
        Track(
          id: 'ru_1',
          title: 'Ночной город',
          artist: 'Кишлак',
          filePath: wav.path,
          durationMs: 14000,
          addedAt: DateTime.now(),
        ),
      ]);

      final tui = ShirokiyTui(controller, ReplShell(controller))
        ..stageView = StudioStageView.cinemaStage;

      final frames = <String>[];
      final positions = [650, 2500, 4600, 5650, 7300, 9100, 11000, 12650, 14200];
      for (final pos in positions) {
        controller.seekMs(pos);
        final f = tui.renderFrameString(120, 35);
        _assertExactFrameGeometry(_extractFrameLines(f), 120, 35, reason: 'pos $pos');
        frames.add(f);
      }

      // First verse early -> late word sweep in Russian
      expect(_underlinedText(_extractFrameLines(frames[0])), contains('Первый'));
      expect(_underlinedText(_extractFrameLines(frames[2])), contains('окне'));
      // Second verse
      expect(_underlinedText(_extractFrameLines(frames[3])), contains('Второй'));
      expect(_underlinedText(_extractFrameLines(frames[5])), contains('сильней'));
      // Instrumental gap at 11000ms displays ♪ indicator
      expect(_stripAnsi(frames[6]), contains('♪'));
      // Final single-word line sweeps across syllable chunks ('Фин' -> 'ал')
      expect(_stripAnsi(frames[7]), contains('Финал'));
      expect(_underlinedText(_extractFrameLines(frames[7])), contains('Фин'));
      expect(_underlinedText(_extractFrameLines(frames[8])), contains('ал'));
      // Every consecutive frame differs due to disc rotation / spectrum / karaoke sweep
      for (var i = 1; i < frames.length; i++) {
        expect(frames[i], isNot(equals(frames[i - 1])));
      }
    });

    test('Live radio ICY metadata stream renders LIVE indicator and dynamic ICY title', () async {
      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
        engine: _ControllableFakeMpvEngine(),
      );
      addTearDown(controller.dispose);

      await controller.playLiveStream(
        id: 'rp_flac',
        title: 'Radio Paradise',
        genre: 'Eclectic',
        streamUrl: 'https://stream.radioparadise.com/flacm',
        bitrateLabel: 'FLAC',
      );
      controller.liveIcyTitle = 'Daft Punk - Giorgio by Moroder';

      final tui = ShirokiyTui(controller, ReplShell(controller))
        ..stageView = StudioStageView.cinemaStage;

      final f1 = tui.renderFrameString(120, 35);
      _assertExactFrameGeometry(_extractFrameLines(f1), 120, 35);
      final plain1 = _stripAnsi(f1);
      expect(plain1, contains('LIVE'));
      expect(plain1, contains('Radio Paradise'));
      expect(plain1, contains('Daft Punk - Giorgio by Moroder'));

      controller.liveIcyTitle = 'Massive Attack - Teardrop';
      final f2 = tui.renderFrameString(120, 35);
      _assertExactFrameGeometry(_extractFrameLines(f2), 120, 35);
      expect(_stripAnsi(f2), contains('Massive Attack - Teardrop'));
    });

    test('Dynamic terminal resize sequence 80x24 -> 120x35 -> 160x45 -> 80x24 mid-playback', () async {
      final tmpDir = await Directory.systemTemp.createTemp('shirokiy_e2e_resize_');
      addTearDown(() async {
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });
      final wav = _writeMultiSegmentWav(tmpDir, 'resize.wav');

      final lyrics = LyricsService()
        ..seedCacheForTest(
          artist: 'Resize Band',
          title: 'Adaptive Screen',
          result: LyricsResult(
            syncedLines: LyricsService.parseLrc(
              '[00:00.00]<00:00.00>Small <00:01.50>Medium <00:03.00>Large\n'
              '[00:05.00]End\n',
            ),
          ),
        );
      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
        engine: _ControllableFakeMpvEngine()..currentDurMs = 6000,
        lyricsService: lyrics,
      );
      addTearDown(controller.dispose);

      await controller.playTracks([
        Track(
          id: 'res_1',
          title: 'Adaptive Screen',
          artist: 'Resize Band',
          filePath: wav.path,
          durationMs: 6000,
          addedAt: DateTime.now(),
        ),
      ]);

      final tui = ShirokiyTui(controller, ReplShell(controller))
        ..stageView = StudioStageView.cinemaStage;

      final sizes = [(80, 24), (120, 35), (160, 45), (80, 24)];
      final positions = [200, 1700, 3200, 3500];
      final expectedWords = ['Small', 'Medium', 'Large', 'Large'];

      for (var i = 0; i < sizes.length; i++) {
        final (w, h) = sizes[i];
        controller.seekMs(positions[i]);
        final frame = tui.renderFrameString(w, h);
        final lines = _extractFrameLines(frame);
        _assertExactFrameGeometry(lines, w, h, reason: 'resize step $i (${w}x$h)');
        expect(_underlinedText(lines), contains(expectedWords[i]));
      }
    });
  });
}

import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:shirokiy_cli/src/audio/audio_spectrum_service.dart';
import 'package:shirokiy_cli/src/audio/mpv_ffi_engine.dart';
import 'package:shirokiy_cli/src/cli/player_controller.dart';
import 'package:shirokiy_cli/src/cli/repl_shell.dart';
import 'package:shirokiy_cli/src/core/models.dart';
import 'package:shirokiy_cli/src/services/lyrics_service.dart';
import 'package:shirokiy_cli/src/terminal/win_console.dart';
import 'package:shirokiy_cli/src/terminal/win_tui_input.dart';
import 'package:shirokiy_cli/src/tui/cinema_stage_renderer.dart';
import 'package:shirokiy_cli/src/tui/shirokiy_tui.dart';
import 'package:shirokiy_cli/src/tui/terminal_cover_art.dart';
import 'package:test/test.dart';

class _FakeSpectrumSource implements AudioSpectrumSource {
  int loadCalls = 0;
  int sampleCalls = 0;
  int disposeCalls = 0;
  String? lastTrackKey;
  String? lastSource;
  bool? lastIsStream;
  AudioSpectrumSnapshot nextSnapshot = AudioSpectrumSnapshot.idle();

  @override
  void onTrackLoaded({
    required String trackKey,
    String? localOrStreamSource,
    bool isStream = false,
  }) {
    loadCalls++;
    lastTrackKey = trackKey;
    lastSource = localOrStreamSource;
    lastIsStream = isStream;
  }

  @override
  AudioSpectrumSnapshot sample({
    required int positionMs,
    required bool isPlaying,
    required bool isStream,
    required int frameTick,
    double volume = 1.0,
  }) {
    sampleCalls++;
    return nextSnapshot;
  }

  @override
  void dispose() {
    disposeCalls++;
  }
}

class _FakeMpvEngine implements MpvFfiEngine {
  final List<String> openedSources = [];

  @override
  String get dllPath => 'fake_mpv.dll';

  @override
  void open(String source, {bool autoPlay = true}) {
    openedSources.add(source);
  }

  @override
  void play() {}

  @override
  void pause() {}

  @override
  void stop() {}

  @override
  void seekMs(int ms) {}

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
  String? getPropertyString(String name) => null;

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
  int? get positionMsOrNull => 0;

  @override
  int get positionMs => 0;

  @override
  int get durationMs => 0;

  @override
  bool get isPaused => false;

  @override
  bool get isIdle => false;

  @override
  bool get isEof => false;

  @override
  bool get isBuffering => false;

  @override
  int get cacheDurationMs => 0;

  @override
  double? get audioBitrateKbps => 320.0;

  @override
  int? get sampleRateHz => 44100;

  @override
  String? get audioCodec => 'pcm';

  @override
  String? get fileFormat => 'wav';

  @override
  int? get bitrateKbps => 320;

  @override
  AudioSpecsSnapshot readSpecs() => const AudioSpecsSnapshot();

  @override
  void dispose() {}
}

CoverBitmap _quadrantBitmap(int w, int h) {
  final rgb = Uint8List(w * h * 3);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 3;
      if (x < w ~/ 2 && y < h ~/ 2) {
        rgb[i] = 240;
        rgb[i + 1] = 40;
        rgb[i + 2] = 60;
      } else if (x >= w ~/ 2 && y < h ~/ 2) {
        rgb[i] = 30;
        rgb[i + 1] = 210;
        rgb[i + 2] = 245;
      } else if (x < w ~/ 2 && y >= h ~/ 2) {
        rgb[i] = 250;
        rgb[i + 1] = 200;
        rgb[i + 2] = 40;
      } else {
        rgb[i] = 60;
        rgb[i + 1] = 230;
        rgb[i + 2] = 110;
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

String _stripAnsi(String s) =>
    s.replaceAll(RegExp(r'\x1B\[[0-9;?]*[A-Za-z]'), '');

List<String> _extractFrameLines(String frame) => frame
    .replaceFirst(RegExp(r'^\x1B\[H(?:\x1B\[\?25l)?'), '')
    .split(RegExp(r'\r?\n'));

File _writeSilentWav(Directory dir, String name, {int durationMs = 200}) {
  final samples = (8000 * durationMs) ~/ 1000;
  final dataBytes = samples * 2;
  final bytes = Uint8List(44 + dataBytes);
  final bd = ByteData.view(bytes.buffer);
  bytes.setRange(0, 4, 'RIFF'.codeUnits);
  bd.setUint32(4, 36 + dataBytes, Endian.little);
  bytes.setRange(8, 12, 'WAVE'.codeUnits);
  bytes.setRange(12, 16, 'fmt '.codeUnits);
  bd.setUint32(16, 16, Endian.little);
  bd.setUint16(20, 1, Endian.little);
  bd.setUint16(22, 1, Endian.little);
  bd.setUint32(24, 8000, Endian.little);
  bd.setUint32(28, 16000, Endian.little);
  bd.setUint16(32, 2, Endian.little);
  bd.setUint16(34, 16, Endian.little);
  bytes.setRange(36, 40, 'data'.codeUnits);
  bd.setUint32(40, dataBytes, Endian.little);
  final f = File(p.join(dir.path, name));
  f.writeAsBytesSync(bytes, flush: true);
  return f;
}

final _underlineSpanRegex = RegExp(r'\x1B\[4m([^\x1B]+)\x1B\[24m');

String _underlinedText(List<String> lines) {
  final sb = StringBuffer();
  for (final l in lines) {
    for (final m in _underlineSpanRegex.allMatches(l)) {
      sb.write(m.group(1));
    }
  }
  return sb.toString();
}

void main() {
  test('StudioStageView includes cinemaStage while preserving existing 4 modes and sizes', () {
    expect(StudioStageView.values.length, 5);
    expect(StudioStageView.split.next, StudioStageView.zenStage);
    expect(StudioStageView.zenStage.next, StudioStageView.cinemaLyrics);
    expect(StudioStageView.cinemaLyrics.next, StudioStageView.cinemaStage);
    expect(StudioStageView.cinemaStage.next, StudioStageView.miniBar);
    expect(StudioStageView.miniBar.next, StudioStageView.split);

    expect(StudioStageView.cinemaStage.label, 'Cinema Stage');
    expect(StudioStageView.fromStorage('cinemaStage'), StudioStageView.cinemaStage);
    expect(StudioStageView.fromStorage('split'), StudioStageView.split);
    expect(StudioStageView.fromStorage('zenStage'), StudioStageView.zenStage);
    expect(StudioStageView.fromStorage('cinemaLyrics'), StudioStageView.cinemaLyrics);
    expect(StudioStageView.fromStorage('miniBar'), StudioStageView.miniBar);

    final controller = PlayerController(
      initialProfile: LibraryProfile.cli,
      overrideDbPath: ':memory:',
    );
    addTearDown(controller.dispose);
    final tui = ShirokiyTui(controller, ReplShell(controller));

    for (final size in [(80, 24), (120, 35), (160, 45)]) {
      for (final view in StudioStageView.values) {
        tui.stageView = view;
        final frame = tui.renderFrameString(size.$1, size.$2);
        final lines = _extractFrameLines(frame);
        expect(lines.length, size.$2, reason: '${view.name} @${size.$1}x${size.$2}');
        for (var i = 0; i < lines.length; i++) {
          expect(
            CliConsole.displayWidth(lines[i]),
            size.$1,
            reason: '${view.name} @${size.$1}x${size.$2} row $i',
          );
        }
      }
    }

    // Even when cover style is HD Sixel/Kitty, cinemaStage emits no graphics overlay.
    controller.db.setSetting('cli_cover_style', CoverRenderStyle.hdKitty.name);
    final kittyTui = ShirokiyTui(controller, ReplShell(controller));
    kittyTui.stageView = StudioStageView.cinemaStage;
    final gfxFrame = kittyTui.renderFrameWithGraphics(120, 35);
    expect(gfxFrame.contains('\x1B_G'), isFalse);
  });

  test('CoverAdaptivePalette extracts distinct cover colors and falls back gracefully', () {
    final redCover = _solidBitmap(32, 32, 230, 36, 48);
    final cyanCover = _solidBitmap(32, 32, 28, 196, 240);
    final grayCover = _solidBitmap(32, 32, 128, 128, 128);

    final redPal = TerminalCoverRenderer.extractAdaptivePalette(redCover);
    final cyanPal = TerminalCoverRenderer.extractAdaptivePalette(cyanCover);
    final grayPal = TerminalCoverRenderer.extractAdaptivePalette(grayCover);
    final nullPal = TerminalCoverRenderer.extractAdaptivePalette(
      null,
      fallback: CliPalette.amberHifi,
    );

    expect(redPal.primary.$1, greaterThan(redPal.primary.$3 + 40));
    expect(cyanPal.primary.$3, greaterThan(cyanPal.primary.$1 + 40));
    expect(redPal.primary, isNot(equals(redPal.secondary)));
    expect(redPal.highlight.$1 + redPal.highlight.$2 + redPal.highlight.$3, greaterThan(500));
    expect(redPal.glow, isNot(equals(cyanPal.glow)));
    expect(grayPal.highlight.$1, greaterThan(180));
    expect(nullPal.primary, (CliPalette.amberHifi.pr, CliPalette.amberHifi.pg, CliPalette.amberHifi.pb));
  });

  test('CinemaStageRenderer renders circular disc, spindle hole, rotation inertia, and radial spectrum', () {
    final cover = _quadrantBitmap(48, 48);
    final pal = TerminalCoverRenderer.extractAdaptivePalette(cover);
    final state = CinemaDiscState();

    final idleSpectrum = AudioSpectrumSnapshot.idle(bandCount: 32, ambientLevel: 0.04);
    final hotSpectrum = AudioSpectrumSnapshot.fromBands(
      List<double>.filled(32, 0.92),
      isRealTelemetry: true,
      sourceLabel: 'test-fft',
    );

    // Paused initial frames remain deterministic and stationary
    final paused1 = CinemaStageRenderer.renderFrame(
      innerW: 118,
      bodyH: 28,
      cover: cover,
      palette: pal,
      spectrum: idleSpectrum,
      lyrics: null,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Spin Test',
      trackArtist: 'Artist',
      liveIcyTitle: null,
      positionMs: 12000,
      durationMs: 180000,
      lyricsOffsetMs: 0,
      isPlaying: false,
      frameTick: 1,
      discState: state,
      cellAspect: 2.0,
    );
    final paused2 = CinemaStageRenderer.renderFrame(
      innerW: 118,
      bodyH: 28,
      cover: cover,
      palette: pal,
      spectrum: idleSpectrum,
      lyrics: null,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Spin Test',
      trackArtist: 'Artist',
      liveIcyTitle: null,
      positionMs: 12000,
      durationMs: 180000,
      lyricsOffsetMs: 0,
      isPlaying: false,
      frameTick: 1,
      discState: state,
      cellAspect: 2.0,
    );
    expect(state.angleRad, 0.0);
    expect(paused1, equals(paused2));

    // Verify center spindle hole is dark canvas (8,10,16) and divider is present
    final leftW = (118 * 0.44).round();
    final midRow = paused1[13];
    final midStrip = _stripAnsi(midRow);
    expect(midStrip[leftW], '│');
    expect(midRow.contains('\x1B[48;2;8;10;16m'), isTrue);

    // Playing frames rotate the disc and produce distinct rotated pixel patterns
    final play1 = CinemaStageRenderer.renderFrame(
      innerW: 118,
      bodyH: 28,
      cover: cover,
      palette: pal,
      spectrum: idleSpectrum,
      lyrics: null,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Spin Test',
      trackArtist: 'Artist',
      liveIcyTitle: null,
      positionMs: 12000,
      durationMs: 180000,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 2,
      discState: state,
      cellAspect: 2.0,
    );
    final angleAfter1 = state.angleRad;
    final play2 = CinemaStageRenderer.renderFrame(
      innerW: 118,
      bodyH: 28,
      cover: cover,
      palette: pal,
      spectrum: idleSpectrum,
      lyrics: null,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Spin Test',
      trackArtist: 'Artist',
      liveIcyTitle: null,
      positionMs: 12100,
      durationMs: 180000,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 3,
      discState: state,
      cellAspect: 2.0,
    );
    expect(angleAfter1, greaterThan(0.05));
    expect(state.angleRad, greaterThan(angleAfter1));
    expect(play1, isNot(equals(play2)));

    // Radial spectrum response: real hot telemetry lights up perimeter vs idle
    final reactiveState = CinemaDiscState();
    final idleFrame = CinemaStageRenderer.renderFrame(
      innerW: 118,
      bodyH: 28,
      cover: cover,
      palette: pal,
      spectrum: idleSpectrum,
      lyrics: null,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Spectrum Test',
      trackArtist: 'Artist',
      liveIcyTitle: null,
      positionMs: 5000,
      durationMs: 180000,
      lyricsOffsetMs: 0,
      isPlaying: false,
      frameTick: 5,
      discState: reactiveState,
      cellAspect: 2.0,
    );
    final hotFrame = CinemaStageRenderer.renderFrame(
      innerW: 118,
      bodyH: 28,
      cover: cover,
      palette: pal,
      spectrum: hotSpectrum,
      lyrics: null,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Spectrum Test',
      trackArtist: 'Artist',
      liveIcyTitle: null,
      positionMs: 5000,
      durationMs: 180000,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 5,
      discState: reactiveState,
      cellAspect: 2.0,
    );
    expect(hotFrame, isNot(equals(idleFrame)));
    // Hot frame should contain more colored block cells than idle frame
    final blockCountIdle = '▀'.allMatches(idleFrame.join()).length;
    final blockCountHot = '▀'.allMatches(hotFrame.join()).length;
    expect(blockCountHot, greaterThan(blockCountIdle));
  });

  test('CinemaStageRenderer word-by-word karaoke works for Enhanced LRC, interpolated LRCLIB, CJK/Cyrillic, and fallbacks', () {
    final pal = TerminalCoverRenderer.extractAdaptivePalette(null);
    final state = CinemaDiscState();
    final spectrum = AudioSpectrumSnapshot.idle();

    // 1. Explicit Enhanced LRC word timestamps
    final enhancedLines = LyricsService.parseLrc(
      '[00:01.00]<00:01.00>Alpha <00:01.50>Bravo <00:02.00>Charlie\n'
      '[00:03.00]Delta Echo\n'
      '[00:04.50]\n',
    );
    final enhancedLyrics = LyricsResult(syncedLines: enhancedLines);

    final fWord1 = CinemaStageRenderer.renderFrame(
      innerW: 100,
      bodyH: 22,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: enhancedLyrics,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Karaoke',
      trackArtist: 'Band',
      liveIcyTitle: null,
      positionMs: 1150,
      durationMs: 10000,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 1,
      discState: state,
      cellAspect: 2.0,
    );
    final fWord2 = CinemaStageRenderer.renderFrame(
      innerW: 100,
      bodyH: 22,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: enhancedLyrics,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Karaoke',
      trackArtist: 'Band',
      liveIcyTitle: null,
      positionMs: 1650,
      durationMs: 10000,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 2,
      discState: state,
      cellAspect: 2.0,
    );
    expect(_underlinedText(fWord1), contains('Alpha'));
    expect(_underlinedText(fWord2), contains('Bravo'));

    // 2. Interpolated LRCLIB line without word tags
    final fInterpEarly = CinemaStageRenderer.renderFrame(
      innerW: 100,
      bodyH: 22,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: enhancedLyrics,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Karaoke',
      trackArtist: 'Band',
      liveIcyTitle: null,
      positionMs: 3100,
      durationMs: 10000,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 3,
      discState: state,
      cellAspect: 2.0,
    );
    final fInterpLate = CinemaStageRenderer.renderFrame(
      innerW: 100,
      bodyH: 22,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: enhancedLyrics,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Karaoke',
      trackArtist: 'Band',
      liveIcyTitle: null,
      positionMs: 4200,
      durationMs: 10000,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 4,
      discState: state,
      cellAspect: 2.0,
    );
    expect(_underlinedText(fInterpEarly), contains('Delta'));
    expect(_underlinedText(fInterpLate), contains('Echo'));

    // 3. Instrumental gap after endTimestampMs (4500ms)
    final fGap = CinemaStageRenderer.renderFrame(
      innerW: 100,
      bodyH: 22,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: enhancedLyrics,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Karaoke',
      trackArtist: 'Band',
      liveIcyTitle: null,
      positionMs: 5000,
      durationMs: 10000,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 5,
      discState: state,
      cellAspect: 2.0,
    );
    expect(_stripAnsi(fGap.join('\n')), contains('♪'));

    // 4. CJK + Cyrillic + combining marks exact column alignment
    final unicodeLyrics = LyricsResult(
      syncedLines: [
        const LyricLine(
          timestampMs: 0,
          text: 'Привет мир 日本語テスト café\u0301 Широкий плеер супер длинная строка караоке',
        ),
      ],
    );
    final fUnicode = CinemaStageRenderer.renderFrame(
      innerW: 78,
      bodyH: 17,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: unicodeLyrics,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: '日本語タイトル',
      trackArtist: 'Исполнитель',
      liveIcyTitle: null,
      positionMs: 500,
      durationMs: 8000,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 6,
      discState: state,
      cellAspect: 2.0,
    );
    expect(fUnicode.length, 17);
    for (final line in fUnicode) {
      expect(CliConsole.displayWidth(line), 78);
      expect(line.endsWith('\x1B[0m'), isTrue);
    }

    // 5. Loading, live stream, plain lyrics, and missing lyrics fallbacks
    final fLoading = CinemaStageRenderer.renderFrame(
      innerW: 80,
      bodyH: 18,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: null,
      isLyricsLoading: true,
      isLiveStream: false,
      trackTitle: 'Track',
      trackArtist: 'Artist',
      liveIcyTitle: null,
      positionMs: 0,
      durationMs: 0,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 4,
      discState: state,
      cellAspect: 2.0,
    );
    expect(_stripAnsi(fLoading.join('\n')), contains('Loading synced lyrics'));

    final fLive = CinemaStageRenderer.renderFrame(
      innerW: 80,
      bodyH: 18,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: null,
      isLyricsLoading: false,
      isLiveStream: true,
      trackTitle: 'Radio Paradise',
      trackArtist: 'Eclectic',
      liveIcyTitle: 'M83 - Midnight City',
      positionMs: 0,
      durationMs: 0,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 4,
      discState: state,
      cellAspect: 2.0,
    );
    expect(_stripAnsi(fLive.join('\n')), contains('M83 - Midnight City'));

    final fPlain = CinemaStageRenderer.renderFrame(
      innerW: 80,
      bodyH: 18,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: const LyricsResult(plainLyrics: 'Verse one line\nChorus line'),
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Plain',
      trackArtist: 'Artist',
      liveIcyTitle: null,
      positionMs: 1000,
      durationMs: 4000,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 4,
      discState: state,
      cellAspect: 2.0,
    );
    expect(_stripAnsi(fPlain.join('\n')), contains('Verse one line'));

    final fMissing = CinemaStageRenderer.renderFrame(
      innerW: 80,
      bodyH: 18,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: const LyricsResult(),
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Instrumental',
      trackArtist: 'Artist',
      liveIcyTitle: null,
      positionMs: 0,
      durationMs: 10000,
      lyricsOffsetMs: 0,
      isPlaying: false,
      frameTick: 0,
      discState: state,
      cellAspect: 2.0,
    );
    expect(_stripAnsi(fMissing.join('\n')), contains('Lyrics unavailable'));
  });

  test('CinemaStageRenderer preserves single-word and CJK lines without spurious chunk spaces', () {
    final pal = TerminalCoverRenderer.extractAdaptivePalette(null);
    final state = CinemaDiscState();
    final spectrum = AudioSpectrumSnapshot.idle();

    final lyrics = LyricsResult(
      syncedLines: LyricsService.parseLrc(
        '[00:02.00]Финал\n'
        '[00:04.00]あいうえおかきくけこ\n',
      ),
    );

    final fEarly = CinemaStageRenderer.renderFrame(
      innerW: 90,
      bodyH: 20,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: lyrics,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Single Word',
      trackArtist: 'Artist',
      liveIcyTitle: null,
      positionMs: 2150,
      durationMs: 8000,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 1,
      discState: state,
      cellAspect: 2.0,
    );
    final fLate = CinemaStageRenderer.renderFrame(
      innerW: 90,
      bodyH: 20,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: lyrics,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Single Word',
      trackArtist: 'Artist',
      liveIcyTitle: null,
      positionMs: 3400,
      durationMs: 8000,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 2,
      discState: state,
      cellAspect: 2.0,
    );

    final strippedEarly = _stripAnsi(fEarly.join('\n'));
    final strippedLate = _stripAnsi(fLate.join('\n'));
    expect(strippedEarly, contains('Финал'));
    expect(strippedEarly, isNot(contains('Фин ал')));
    expect(strippedLate, contains('Финал'));
    expect(strippedLate, isNot(contains('Фин ал')));
    expect(_underlinedText(fEarly), contains('Фин'));
    expect(_underlinedText(fLate), contains('ал'));

    // Pure CJK line without spaces: no spaces between chunks even when wrapped narrowly
    final fCjk = CinemaStageRenderer.renderFrame(
      innerW: 48,
      bodyH: 16,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: lyrics,
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'CJK',
      trackArtist: 'Artist',
      liveIcyTitle: null,
      positionMs: 4200,
      durationMs: 8000,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 3,
      discState: state,
      cellAspect: 2.0,
    );
    expect(fCjk.length, 16);
    for (final line in fCjk) {
      expect(CliConsole.displayWidth(line), 48);
    }
    final cjkJoined = _stripAnsi(fCjk.join('\n')).replaceAll(RegExp(r'\s+'), '');
    expect(cjkJoined, contains('あいうえおかきくけこ'));
    expect(_stripAnsi(fCjk.join('\n')), isNot(contains('あい うえ')));
  });

  test('PlayerController DI + ShirokiyTui syncLyricsFromCache + queue focus guard', () async {
    final tempDir = Directory.systemTemp.createTempSync('shirokiy_cinema_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final wav = _writeSilentWav(tempDir, 'sample.wav');

    final lyrics = LyricsService();
    lyrics.seedCacheForTest(
      artist: 'Test Artist',
      title: 'Cinema Track',
      result: LyricsResult(
        syncedLines: LyricsService.parseLrc(
          '[00:00.00]<00:00.00>Hello <00:01.00>Cinema\n',
        ),
      ),
    );
    final spectrum = _FakeSpectrumSource()
      ..nextSnapshot = AudioSpectrumSnapshot.fromBands(
        List<double>.filled(32, 0.78),
        isRealTelemetry: true,
        sourceLabel: 'fake-fft',
      );
    final engine = _FakeMpvEngine();

    final controller = PlayerController(
      initialProfile: LibraryProfile.cli,
      overrideDbPath: ':memory:',
      engine: engine,
      lyricsService: lyrics,
      spectrumService: spectrum,
    );
    final track = Track(
      id: 'trk_1',
      title: 'Cinema Track',
      artist: 'Test Artist',
      filePath: wav.path,
      durationMs: 60000,
      addedAt: DateTime.now(),
    );

    await controller.playTracks([track]);
    expect(controller.lastResolvedStreamUrl, wav.path);
    expect(spectrum.loadCalls, 1);
    expect(spectrum.lastSource, wav.path);
    expect(spectrum.lastIsStream, isFalse);

    final tui = ShirokiyTui(controller, ReplShell(controller));
    tui.stageView = StudioStageView.cinemaStage;
    final frame = tui.renderFrameString(120, 35);
    expect(spectrum.sampleCalls, greaterThanOrEqualTo(1));
    expect(_stripAnsi(frame), contains('Hello'));
    expect(_stripAnsi(frame), contains('Cinema'));
    expect(frame.contains('\x1B[4m'), isTrue);

    // Queue focus resets when clicking stage badge into cinemaStage
    tui.stageView = StudioStageView.split;
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'q'));
    tui.renderFrameString(120, 35);
    // Cycle via 's' from split -> zenStage -> cinemaLyrics -> cinemaStage
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 's'));
    expect(tui.stageView, StudioStageView.zenStage);
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 's'));
    expect(tui.stageView, StudioStageView.cinemaLyrics);
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 's'));
    expect(tui.stageView, StudioStageView.cinemaStage);

    controller.dispose();
    expect(spectrum.disposeCalls, 1);
  });

  test('CinemaStageRenderer handles compact stacked tiny dimensions (16x5, 51x5) without ArgumentError', () {
    final pal = TerminalCoverRenderer.extractAdaptivePalette(null);
    final cover = _quadrantBitmap(16, 16);
    final spectrum = AudioSpectrumSnapshot.idle();

    for (final dims in [(16, 5), (51, 5), (51, 6), (20, 7)]) {
      final state = CinemaDiscState();
      final rows = CinemaStageRenderer.renderFrame(
        innerW: dims.$1,
        bodyH: dims.$2,
        cover: cover,
        palette: pal,
        spectrum: spectrum,
        lyrics: const LyricsResult(
          syncedLines: [LyricLine(timestampMs: 0, text: 'Tiny stacked test')],
        ),
        isLyricsLoading: false,
        isLiveStream: false,
        trackTitle: 'Tiny',
        trackArtist: 'Artist',
        liveIcyTitle: null,
        positionMs: 500,
        durationMs: 5000,
        lyricsOffsetMs: 0,
        isPlaying: true,
        frameTick: 1,
        discState: state,
        cellAspect: 2.0,
      );
      expect(rows.length, dims.$2, reason: 'dims=${dims.$1}x${dims.$2}');
      for (var i = 0; i < rows.length; i++) {
        expect(
          CliConsole.displayWidth(rows[i]),
          dims.$1,
          reason: 'dims=${dims.$1}x${dims.$2} row=$i',
        );
        expect(rows[i].endsWith('\x1B[0m'), isTrue);
      }
    }
  });

  test('CinemaStageRenderer sanitizes non-finite AudioSpectrumSnapshot (NaN/Inf) across frames', () {
    final pal = TerminalCoverRenderer.extractAdaptivePalette(null);
    final cover = _quadrantBitmap(24, 24);
    final state = CinemaDiscState();
    const badSpectrum = AudioSpectrumSnapshot(
      bands: [double.nan, double.infinity, -1.0],
      rms: double.nan,
      bass: double.infinity,
      mid: double.nan,
      treble: double.negativeInfinity,
      isRealTelemetry: true,
      sourceLabel: 'nan',
    );

    for (var tick = 1; tick <= 3; tick++) {
      final rows = CinemaStageRenderer.renderFrame(
        innerW: 100,
        bodyH: 22,
        cover: tick == 1 ? cover : null,
        palette: pal,
        spectrum: badSpectrum,
        lyrics: null,
        isLyricsLoading: false,
        isLiveStream: false,
        trackTitle: 'NaN Guard',
        trackArtist: 'Band',
        liveIcyTitle: null,
        positionMs: 1000 * tick,
        durationMs: 10000,
        lyricsOffsetMs: 0,
        isPlaying: true,
        frameTick: tick,
        discState: state,
        cellAspect: 2.0,
      );
      expect(rows.length, 22);
      for (final row in rows) {
        expect(CliConsole.displayWidth(row), 100);
        expect(row.endsWith('\x1B[0m'), isTrue);
      }
      expect(state.angleRad.isFinite, isTrue);
      expect(state.angularVelocity.isFinite, isTrue);
      expect(state.smoothedBands.every((v) => v.isFinite && v >= 0.0 && v <= 1.0), isTrue);
    }
  });

  test('CinemaStageRenderer strips control characters from metadata and lyrics without leaking', () {
    final pal = TerminalCoverRenderer.extractAdaptivePalette(null);
    final state = CinemaDiscState();
    final spectrum = AudioSpectrumSnapshot.idle();
    final ctrlRegex = RegExp(r'[\x00-\x1F\x7F\u0080-\u009F]');

    final normalRows = CinemaStageRenderer.renderFrame(
      innerW: 118,
      bodyH: 24,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: const LyricsResult(
        syncedLines: [LyricLine(timestampMs: 0, text: 'Lyric\nWith\tCtrl\x1B[31mSeq')],
      ),
      isLyricsLoading: false,
      isLiveStream: false,
      trackTitle: 'Line1\nLine2\tTabbed\r\x1B[31mRed',
      trackArtist: 'Art\nist',
      liveIcyTitle: 'ICY\nTitle',
      positionMs: 200,
      durationMs: 5000,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 1,
      discState: state,
      cellAspect: 2.0,
    );
    expect(normalRows.length, 24);
    for (final row in normalRows) {
      expect(CliConsole.displayWidth(row), 118);
      expect(row.contains('\x1B[31m'), isFalse);
      final stripped = _stripAnsi(row);
      expect(ctrlRegex.hasMatch(stripped), isFalse, reason: 'row leaked control char: $stripped');
    }

    final liveRows = CinemaStageRenderer.renderFrame(
      innerW: 118,
      bodyH: 24,
      cover: null,
      palette: pal,
      spectrum: spectrum,
      lyrics: null,
      isLyricsLoading: false,
      isLiveStream: true,
      trackTitle: 'Line1\nLine2\tTabbed\r\x1B[31mRed',
      trackArtist: 'Art\nist',
      liveIcyTitle: 'ICY\nTitle',
      positionMs: 200,
      durationMs: 0,
      lyricsOffsetMs: 0,
      isPlaying: true,
      frameTick: 2,
      discState: state,
      cellAspect: 2.0,
    );
    expect(liveRows.length, 24);
    for (final row in liveRows) {
      expect(CliConsole.displayWidth(row), 118);
      expect(row.contains('\x1B[31m'), isFalse);
      final stripped = _stripAnsi(row);
      expect(ctrlRegex.hasMatch(stripped), isFalse, reason: 'live row leaked control char: $stripped');
    }
    expect(_stripAnsi(liveRows.join('\n')), contains('ICY Title'));
  });
}

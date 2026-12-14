import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:shirokiy_cli/src/audio/audio_spectrum_service.dart';
import 'package:shirokiy_cli/src/core/binary_locator.dart';
import 'package:shirokiy_cli/src/services/lyrics_service.dart';
import 'package:shirokiy_cli/src/terminal/win_console.dart';
import 'package:test/test.dart';

Float64List _sineWave({
  required double freqHz,
  int sampleRate = 44100,
  int length = 2048,
  double amplitude = 0.9,
}) {
  final out = Float64List(length);
  for (var i = 0; i < length; i++) {
    out[i] = amplitude * sin(2.0 * pi * freqHz * i / sampleRate);
  }
  return out;
}

Future<void> _writeToneWav(
  String path, {
  double freqHz = 440.0,
  int sampleRate = 22050,
  int durationMs = 600,
}) async {
  final numSamples = (sampleRate * durationMs) ~/ 1000;
  final dataSize = numSamples * 2;
  final bd = ByteData(44 + dataSize);
  void writeAscii(int offset, String s) {
    for (var i = 0; i < s.length; i++) {
      bd.setUint8(offset + i, s.codeUnitAt(i));
    }
  }

  writeAscii(0, 'RIFF');
  bd.setUint32(4, 36 + dataSize, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  bd.setUint32(16, 16, Endian.little);
  bd.setUint16(20, 1, Endian.little); // PCM
  bd.setUint16(22, 1, Endian.little); // mono
  bd.setUint32(24, sampleRate, Endian.little);
  bd.setUint32(28, sampleRate * 2, Endian.little);
  bd.setUint16(32, 2, Endian.little);
  bd.setUint16(34, 16, Endian.little);
  writeAscii(36, 'data');
  bd.setUint32(40, dataSize, Endian.little);

  for (var i = 0; i < numSamples; i++) {
    final s = (0.75 * sin(2.0 * pi * freqHz * i / sampleRate) * 32767.0)
        .round()
        .clamp(-32768, 32767);
    bd.setInt16(44 + i * 2, s, Endian.little);
  }

  await File(path).writeAsBytes(bd.buffer.asUint8List(), flush: true);
}

int _argmax(List<double> values) {
  var bestIdx = 0;
  var bestVal = -1.0;
  for (var i = 0; i < values.length; i++) {
    if (values[i] > bestVal) {
      bestVal = values[i];
      bestIdx = i;
    }
  }
  return bestIdx;
}

void main() {
  group('FftProcessor & AudioSpectrumSnapshot', () {
    const fft = FftProcessor();

    test('silence yields all-zero spectrum bands', () {
      final bands = fft.computeMagnitudeSpectrum(Float64List(2048));
      expect(bands.length, 32);
      expect(bands.every((b) => b == 0.0), isTrue);
    });

    test('distinct sine frequencies peak in distinct low/mid/high bands', () {
      final bassBands = fft.computeMagnitudeSpectrum(
        _sineWave(freqHz: 85.0),
        bandCount: 32,
        sampleRate: 44100,
      );
      final midBands = fft.computeMagnitudeSpectrum(
        _sineWave(freqHz: 1000.0),
        bandCount: 32,
        sampleRate: 44100,
      );
      final trebleBands = fft.computeMagnitudeSpectrum(
        _sineWave(freqHz: 8500.0),
        bandCount: 32,
        sampleRate: 44100,
      );

      final bassPeak = _argmax(bassBands);
      final midPeak = _argmax(midBands);
      final treblePeak = _argmax(trebleBands);

      expect(bassPeak, lessThan(8));
      expect(midPeak, inInclusiveRange(12, 22));
      expect(treblePeak, greaterThanOrEqualTo(24));

      expect(bassBands[bassPeak], greaterThan(0.7));
      expect(midBands[midPeak], greaterThan(0.7));
      expect(trebleBands[treblePeak], greaterThan(0.7));

      // Distant bands remain near zero due to Hann sidelobe suppression.
      expect(bassBands[treblePeak], lessThan(0.15));
      expect(trebleBands[bassPeak], lessThan(0.15));

      for (final b in [...bassBands, ...midBands, ...trebleBands]) {
        expect(b, inInclusiveRange(0.0, 1.0));
      }
    });

    test('AudioSpectrumSnapshot.idle constructs deterministic ambient snapshot', () {
      final snap = AudioSpectrumSnapshot.idle(bandCount: 16, ambientLevel: 0.08);
      expect(snap.bands.length, 16);
      expect(snap.bands.every((b) => (b - 0.08).abs() < 1e-6), isTrue);
      expect(snap.rms, closeTo(0.08, 1e-6));
      expect(snap.isRealTelemetry, isFalse);
      expect(snap.sourceLabel, 'idle');
    });
  });

  group('TrackSpectrumTimeline & AudioSpectrumService', () {
    test('timeline interpolates linearly between adjacent snapshots', () {
      final timeline = TrackSpectrumTimeline();
      timeline.appendFrame(
        1000,
        AudioSpectrumSnapshot.fromBands(
          List<double>.filled(8, 0.2),
          isRealTelemetry: true,
          sourceLabel: 'test',
        ),
      );
      timeline.appendFrame(
        2000,
        AudioSpectrumSnapshot.fromBands(
          List<double>.filled(8, 0.8),
          isRealTelemetry: true,
          sourceLabel: 'test',
        ),
      );

      final mid = timeline.sampleAt(1500);
      expect(mid, isNotNull);
      expect(mid!.bands.first, closeTo(0.5, 1e-6));
      expect(mid.rms, closeTo(0.5, 1e-6));
      expect(mid.isRealTelemetry, isTrue);
    });

    test('injectSnapshotForTest drives playing state and smoothly decays on pause', () {
      final svc = AudioSpectrumService(
        bandCount: 16,
        enableFfmpeg: false,
        enableWasapiLoopback: false,
      );
      addTearDown(svc.dispose);

      final hot = AudioSpectrumSnapshot.fromBands(
        List<double>.filled(16, 0.92),
        isRealTelemetry: true,
        sourceLabel: 'injected-test',
      );
      svc.injectSnapshotForTest(hot);

      final playing = svc.sample(
        positionMs: 1200,
        isPlaying: true,
        isStream: false,
        frameTick: 1,
      );
      expect(playing.isRealTelemetry, isTrue);
      expect(playing.sourceLabel, 'injected-test');
      expect(playing.bass, closeTo(0.92, 1e-6));

      final paused1 = svc.sample(
        positionMs: 1200,
        isPlaying: false,
        isStream: false,
        frameTick: 2,
      );
      final paused2 = svc.sample(
        positionMs: 1200,
        isPlaying: false,
        isStream: false,
        frameTick: 3,
      );
      expect(paused1.isRealTelemetry, isFalse);
      expect(paused2.isRealTelemetry, isFalse);
      expect(paused1.rms, lessThan(playing.rms));
      expect(paused1.rms, greaterThan(0.2));
      expect(paused2.rms, lessThan(paused1.rms));
    });

    test('seedTimelineForTest, track switch clearing, and dispose safety', () {
      final svc = AudioSpectrumService(
        bandCount: 16,
        enableFfmpeg: false,
        enableWasapiLoopback: false,
      );
      addTearDown(svc.dispose);

      svc.onTrackLoaded(trackKey: 'track-a');
      svc.seedTimelineForTest({
        0: AudioSpectrumSnapshot.fromBands(
          List<double>.filled(16, 0.8),
          isRealTelemetry: true,
          sourceLabel: 'seeded',
        ),
        500: AudioSpectrumSnapshot.fromBands(
          List<double>.filled(16, 0.4),
          isRealTelemetry: true,
          sourceLabel: 'seeded',
        ),
      });

      final at250 = svc.sample(
        positionMs: 250,
        isPlaying: true,
        isStream: false,
        frameTick: 4,
        volume: 0.5,
      );
      expect(at250.isRealTelemetry, isTrue);
      expect(at250.rms, greaterThan(0.15));

      // Switching track clears seeded timeline and falls back cleanly.
      svc.onTrackLoaded(trackKey: 'track-b');
      for (var t = 0; t < 15; t++) {
        svc.sample(
          positionMs: 250,
          isPlaying: true,
          isStream: false,
          frameTick: 10 + t,
        );
      }
      final fallback = svc.sample(
        positionMs: 250,
        isPlaying: true,
        isStream: false,
        frameTick: 30,
      );
      expect(fallback.isRealTelemetry, isFalse);
      expect(fallback.sourceLabel, 'ambient-fallback');

      svc.dispose();
      final afterDispose = svc.sample(
        positionMs: 250,
        isPlaying: true,
        isStream: false,
        frameTick: 31,
      );
      expect(afterDispose.isRealTelemetry, isFalse);
      expect(afterDispose.sourceLabel, 'idle');
    });

    test('ffmpeg PCM decode populates real FFT timeline when ffmpeg is available', () async {
      final ffmpeg = await CliBinaryLocator.find('ffmpeg');
      if (ffmpeg == null) return;

      final tmpDir = await Directory.systemTemp.createTemp('shirokiy_fft_test_');
      final wavPath = '${tmpDir.path}${Platform.pathSeparator}tone.wav';
      await _writeToneWav(wavPath, freqHz: 1000.0, durationMs: 650);

      final svc = AudioSpectrumService(
        bandCount: 32,
        enableFfmpeg: true,
        enableWasapiLoopback: false,
      );
      try {
        svc.onTrackLoaded(trackKey: 'tone-1k', localOrStreamSource: wavPath);
        AudioSpectrumSnapshot? sampled;
        for (var attempt = 0; attempt < 40; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          final snap = svc.sample(
            positionMs: 200,
            isPlaying: true,
            isStream: false,
            frameTick: attempt,
          );
          if (snap.isRealTelemetry) {
            sampled = snap;
            break;
          }
        }
        expect(sampled, isNotNull);
        expect(sampled!.isRealTelemetry, isTrue);
        expect(sampled.sourceLabel, 'ffmpeg-fft');
        final peakIdx = _argmax(sampled.bands);
        expect(peakIdx, inInclusiveRange(12, 23));
        expect(sampled.bands[peakIdx], greaterThan(0.6));
        expect(sampled.mid, greaterThan(0.10));
        expect(sampled.mid, greaterThan(sampled.bass));
        expect(sampled.mid, greaterThan(sampled.treble));
      } finally {
        svc.dispose();
        if (await tmpDir.exists()) {
          await tmpDir.delete(recursive: true);
        }
      }
    });
  });

  group('LyricsService Enhanced LRC & Cache', () {
    test('parses standard LRC with CRLF, sorting, multi-timestamps, and [offset:]', () {
      const raw =
          '[ar:Test Artist]\r\n'
          '[offset:+500]\r\n'
          '[00:20.00] Second\r\n'
          '[00:10.00][00:30.50] Chorus\r\n';
      final lines = LyricsService.parseLrc(raw);
      expect(lines.length, 3);
      expect(lines[0].timestampMs, 10500);
      expect(lines[0].text, 'Chorus');
      expect(lines[1].timestampMs, 20500);
      expect(lines[1].text, 'Second');
      expect(lines[2].timestampMs, 31000);
      expect(lines[2].text, 'Chorus');
    });

    test('negative [offset:] clamps timestamps at zero and preserves instrumental gaps', () {
      const raw =
          '[offset:-1000]\n'
          '[00:00.50] Intro\n'
          '[00:12.00] First\n'
          '[00:16.25]\n'
          '[00:28.00] After gap\n';
      final lines = LyricsService.parseLrc(raw);
      expect(lines.length, 3);
      expect(lines[0].timestampMs, 0);
      expect(lines[0].text, 'Intro');
      expect(lines[1].timestampMs, 11000);
      expect(lines[1].endTimestampMs, 15250);
      expect(lines[2].timestampMs, 27000);
      expect(lines[2].endTimestampMs, isNull);
    });

    test('parses Enhanced LRC <mm:ss.xx> inline word tags into LyricWord list', () {
      const raw =
          '[00:12.00] <00:12.00>Hello <00:12.50>world <00:13.20>today <00:14.00>\n'
          '[00:15.00] Plain <00:15.40>hybrid\n';
      final lines = LyricsService.parseLrc(raw);
      expect(lines.length, 2);

      final first = lines[0];
      expect(first.text, 'Hello world today');
      expect(first.hasWordTimestamps, isTrue);
      expect(first.endTimestampMs, 14000);
      expect(first.words.length, 3);
      expect(first.words[0].text, 'Hello');
      expect(first.words[0].startMs, 12000);
      expect(first.words[0].endMs, 12500);
      expect(first.words[1].text, 'world');
      expect(first.words[1].startMs, 12500);
      expect(first.words[1].endMs, 13200);
      expect(first.words[2].text, 'today');
      expect(first.words[2].startMs, 13200);
      expect(first.words[2].endMs, 14000);

      final second = lines[1];
      expect(second.text, 'Plain hybrid');
      expect(second.hasWordTimestamps, isTrue);
      expect(second.words.length, 2);
      expect(second.words[0].text, 'Plain');
      expect(second.words[0].startMs, 15000);
      expect(second.words[0].endMs, 15400);
      expect(second.words[1].text, 'hybrid');
      expect(second.words[1].startMs, 15400);
      expect(second.words[1].endMs, isNull);
    });

    test('seedCacheForTest & getCached share sanitized cache keys', () {
      final svc = LyricsService();
      expect(svc.getCached(artist: 'Кишлак', title: 'Музыка'), isNull);

      const seeded = LyricsResult(
        syncedLines: [LyricLine(timestampMs: 1000, text: 'Строка')],
      );
      svc.seedCacheForTest(
        artist: 'Кишлак (Official)',
        title: 'Музыка [Audio]',
        result: seeded,
      );

      final fetched = svc.getCached(artist: 'кишлак', title: 'музыка');
      expect(fetched, isNotNull);
      expect(fetched!.syncedLines.single.text, 'Строка');
    });
  });

  group('CliConsole Display Width & Truncation', () {
    test('runeDisplayWidth distinguishes combining marks, ASCII/Cyrillic, and CJK/emoji', () {
      expect(CliConsole.runeDisplayWidth('A'.runes.first), 1);
      expect(CliConsole.runeDisplayWidth('Я'.runes.first), 1);
      expect(CliConsole.runeDisplayWidth('█'.runes.first), 1);
      expect(CliConsole.runeDisplayWidth(0x0301), 0); // combining acute accent
      expect(CliConsole.runeDisplayWidth(0x200D), 0); // ZWJ
      expect(CliConsole.runeDisplayWidth(0xFE0F), 0); // VS16
      expect(CliConsole.runeDisplayWidth('東'.runes.first), 2);
      expect(CliConsole.runeDisplayWidth('Ａ'.runes.first), 2);
      expect(CliConsole.runeDisplayWidth('🎵'.runes.first), 2);
    });

    test('displayWidth & visibleLength strip ANSI CSI and sum terminal columns', () {
      const colored = '\x1B[38;2;96;238;255m東京\x1B[0m e\u0301clair 🎵';
      // 東(2) + 京(2) + ' '(1) + e(1) + combining(0) + clair(5) + ' '(1) + 🎵(2) = 14
      expect(CliConsole.displayWidth(colored), 14);
      expect(CliConsole.visibleLength(colored), 14);
    });

    test('truncateVisible & fitVisible respect CJK wide chars and combining marks', () {
      const cjk = '\x1B[38;2;255;200;100m東京タワー\x1B[0m';
      final cut5 = CliConsole.truncateVisible(cjk, 5);
      expect(CliConsole.displayWidth(cut5), 5);
      expect(cut5.contains('東京…'), isTrue);

      final fit4 = CliConsole.fitVisible(cjk, 4);
      expect(CliConsole.displayWidth(fit4), 4);
      expect(fit4.endsWith('\x1B[0m '), isTrue);

      final combinedFit = CliConsole.fitVisible('e\u0301clair', 4);
      expect(CliConsole.displayWidth(combinedFit), 4);
      expect(combinedFit, 'e\u0301cl…');

      final paddedWide = CliConsole.fitVisible('東京', 6);
      expect(CliConsole.displayWidth(paddedWide), 6);
      expect(paddedWide, '東京  ');
    });
  });
}

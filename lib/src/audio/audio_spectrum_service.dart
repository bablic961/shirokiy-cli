import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../core/binary_locator.dart';

class AudioSpectrumSnapshot {
  const AudioSpectrumSnapshot({
    required this.bands,
    required this.rms,
    required this.bass,
    required this.mid,
    required this.treble,
    required this.isRealTelemetry,
    required this.sourceLabel,
  });

  final List<double> bands;
  final double rms;
  final double bass;
  final double mid;
  final double treble;
  final bool isRealTelemetry;
  final String sourceLabel;

  static AudioSpectrumSnapshot idle({
    int bandCount = 32,
    double ambientLevel = 0.06,
  }) {
    final count = bandCount.clamp(1, 256);
    final level = ambientLevel.clamp(0.0, 1.0);
    return AudioSpectrumSnapshot(
      bands: List<double>.filled(count, level, growable: false),
      rms: level,
      bass: level,
      mid: level,
      treble: level,
      isRealTelemetry: false,
      sourceLabel: 'idle',
    );
  }

  static AudioSpectrumSnapshot fromBands(
    List<double> rawBands, {
    required bool isRealTelemetry,
    required String sourceLabel,
  }) {
    if (rawBands.isEmpty) {
      return AudioSpectrumSnapshot(
        bands: const [],
        rms: 0.0,
        bass: 0.0,
        mid: 0.0,
        treble: 0.0,
        isRealTelemetry: isRealTelemetry,
        sourceLabel: sourceLabel,
      );
    }
    final n = rawBands.length;
    final clamped = List<double>.generate(
      n,
      (i) => rawBands[i].isFinite ? rawBands[i].clamp(0.0, 1.0) : 0.0,
      growable: false,
    );

    var sqSum = 0.0;
    for (final v in clamped) {
      sqSum += v * v;
    }
    final rms = sqrt(sqSum / n).clamp(0.0, 1.0);

    final bassEnd = max(1, (n * 0.25).round());
    final midEnd = max(bassEnd + 1, (n * 0.65).round()).clamp(1, n);

    double avgSlice(int start, int end) {
      if (end <= start) return 0.0;
      var sum = 0.0;
      for (var i = start; i < end; i++) {
        sum += clamped[i];
      }
      return (sum / (end - start)).clamp(0.0, 1.0);
    }

    return AudioSpectrumSnapshot(
      bands: clamped,
      rms: rms,
      bass: avgSlice(0, bassEnd),
      mid: avgSlice(bassEnd, midEnd),
      treble: avgSlice(midEnd, n),
      isRealTelemetry: isRealTelemetry,
      sourceLabel: sourceLabel,
    );
  }

  AudioSpectrumSnapshot scaledBy(double gain) {
    final g = gain.clamp(0.0, 1.0);
    if ((g - 1.0).abs() < 1e-6) return this;
    return AudioSpectrumSnapshot(
      bands: List<double>.generate(
        bands.length,
        (i) => (bands[i] * g).clamp(0.0, 1.0),
        growable: false,
      ),
      rms: (rms * g).clamp(0.0, 1.0),
      bass: (bass * g).clamp(0.0, 1.0),
      mid: (mid * g).clamp(0.0, 1.0),
      treble: (treble * g).clamp(0.0, 1.0),
      isRealTelemetry: isRealTelemetry,
      sourceLabel: sourceLabel,
    );
  }
}

abstract interface class AudioSpectrumSource {
  AudioSpectrumSnapshot sample({
    required int positionMs,
    required bool isPlaying,
    required bool isStream,
    required int frameTick,
    double volume = 1.0,
  });

  void onTrackLoaded({
    required String trackKey,
    String? localOrStreamSource,
    bool isStream = false,
  });

  void dispose();
}

/// Pure-Dart radix-2 Hann-windowed FFT processor producing log-spaced
/// normalized [0.0, 1.0] magnitude bands.
class FftProcessor {
  const FftProcessor();

  List<double> computeMagnitudeSpectrum(
    Float64List samples, {
    int bandCount = 32,
    int sampleRate = 44100,
  }) {
    final outCount = bandCount.clamp(1, 256);
    if (samples.isEmpty || sampleRate <= 0) {
      return List<double>.filled(outCount, 0.0, growable: false);
    }

    var peakSample = 0.0;
    for (var i = 0; i < samples.length; i++) {
      final a = samples[i].abs();
      if (a > peakSample) peakSample = a;
    }
    if (!peakSample.isFinite || peakSample < 1e-8) {
      return List<double>.filled(outCount, 0.0, growable: false);
    }

    final n = _chooseFftSize(samples.length);
    final re = Float64List(n);
    final im = Float64List(n);

    final copyLen = min(samples.length, n);
    final denom = max(1, copyLen - 1);
    for (var i = 0; i < copyLen; i++) {
      final s = samples[i];
      final hann = 0.5 * (1.0 - cos((2.0 * pi * i) / denom));
      re[i] = (s.isFinite ? s : 0.0) * hann;
    }

    _fftInPlace(re, im);

    final halfN = n ~/ 2;
    final magnitudes = Float64List(halfN);
    // Coherent gain of Hann window is 0.5; single-sided scaling adds another 2x.
    final scale = 4.0 / n;
    for (var k = 1; k < halfN; k++) {
      final mag = sqrt(re[k] * re[k] + im[k] * im[k]) * scale;
      magnitudes[k] = mag;
    }

    const minFreq = 35.0;
    final maxFreq = min(16000.0, sampleRate * 0.46).clamp(minFreq * 2.0, 20000.0);
    final ratio = maxFreq / minFreq;
    final hzPerBin = sampleRate / n;

    const minDb = -56.0;
    const maxDb = -2.0;
    const dbSpan = maxDb - minDb;

    final bands = List<double>.filled(outCount, 0.0, growable: false);
    for (var b = 0; b < outCount; b++) {
      final fLow = minFreq * pow(ratio, b / outCount);
      final fHigh = minFreq * pow(ratio, (b + 1) / outCount);
      final fCenter = sqrt(fLow * fHigh);

      var binLow = (fLow / hzPerBin).floor().clamp(1, halfN - 1);
      var binHigh = (fHigh / hzPerBin).ceil().clamp(1, halfN - 1);
      if (binHigh < binLow) {
        final centerBin = (fCenter / hzPerBin).round().clamp(1, halfN - 1);
        binLow = centerBin;
        binHigh = centerBin;
      }

      var energySum = 0.0;
      var count = 0;
      var peak = 0.0;
      for (var k = binLow; k <= binHigh; k++) {
        final m = magnitudes[k];
        if (m > peak) peak = m;
        energySum += m * m;
        count++;
      }

      final rmsMag = count > 0 ? sqrt(energySum / count) : 0.0;
      final blended = max(peak * 0.65, rmsMag);
      if (blended <= 1e-8) {
        bands[b] = 0.0;
      } else {
        final db = 20.0 * log(blended) / ln10;
        bands[b] = ((db - minDb) / dbSpan).clamp(0.0, 1.0);
      }
    }
    return bands;
  }

  static int _chooseFftSize(int sampleCount) {
    if (sampleCount >= 4096) return 4096;
    var p = 64;
    while (p < sampleCount && p < 4096) {
      p <<= 1;
    }
    return p;
  }

  static void _fftInPlace(Float64List re, Float64List im) {
    final n = re.length;
    var j = 0;
    for (var i = 1; i < n; i++) {
      var bit = n >> 1;
      while ((j & bit) != 0) {
        j ^= bit;
        bit >>= 1;
      }
      j ^= bit;
      if (i < j) {
        final tr = re[i];
        re[i] = re[j];
        re[j] = tr;
        final ti = im[i];
        im[i] = im[j];
        im[j] = ti;
      }
    }

    for (var len = 2; len <= n; len <<= 1) {
      final halfLen = len >> 1;
      final angle = -2.0 * pi / len;
      final wLenR = cos(angle);
      final wLenI = sin(angle);
      for (var i = 0; i < n; i += len) {
        var wR = 1.0;
        var wI = 0.0;
        for (var k = 0; k < halfLen; k++) {
          final evenIdx = i + k;
          final oddIdx = evenIdx + halfLen;
          final uR = re[evenIdx];
          final uI = im[evenIdx];
          final vR = re[oddIdx] * wR - im[oddIdx] * wI;
          final vI = re[oddIdx] * wI + im[oddIdx] * wR;

          re[evenIdx] = uR + vR;
          im[evenIdx] = uI + vI;
          re[oddIdx] = uR - vR;
          im[oddIdx] = uI - vI;

          final nextWR = wR * wLenR - wI * wLenI;
          wI = wR * wLenI + wI * wLenR;
          wR = nextWR;
        }
      }
    }
  }
}

class _TimelineFrame {
  const _TimelineFrame(this.positionMs, this.snapshot);

  final int positionMs;
  final AudioSpectrumSnapshot snapshot;
}

class TrackSpectrumTimeline {
  final List<_TimelineFrame> _frames = [];

  bool get isEmpty => _frames.isEmpty;
  bool get isNotEmpty => _frames.isNotEmpty;
  int get length => _frames.length;

  void clear() => _frames.clear();

  void appendFrame(int positionMs, AudioSpectrumSnapshot snapshot) {
    if (_frames.isEmpty || positionMs >= _frames.last.positionMs) {
      if (_frames.isNotEmpty && _frames.last.positionMs == positionMs) {
        _frames[_frames.length - 1] = _TimelineFrame(positionMs, snapshot);
      } else {
        _frames.add(_TimelineFrame(positionMs, snapshot));
      }
      return;
    }
    final idx = _lowerBound(positionMs);
    if (idx < _frames.length && _frames[idx].positionMs == positionMs) {
      _frames[idx] = _TimelineFrame(positionMs, snapshot);
    } else {
      _frames.insert(idx, _TimelineFrame(positionMs, snapshot));
    }
  }

  AudioSpectrumSnapshot? sampleAt(int positionMs, {int maxGapMs = 1500}) {
    if (_frames.isEmpty) return null;
    if (positionMs <= _frames.first.positionMs) {
      if (_frames.first.positionMs - positionMs <= maxGapMs) {
        return _frames.first.snapshot;
      }
      return null;
    }
    if (positionMs >= _frames.last.positionMs) {
      if (positionMs - _frames.last.positionMs <= maxGapMs) {
        return _frames.last.snapshot;
      }
      return null;
    }

    final idx = _lowerBound(positionMs);
    if (idx < _frames.length && _frames[idx].positionMs == positionMs) {
      return _frames[idx].snapshot;
    }
    final prev = _frames[idx - 1];
    final next = _frames[idx];
    final span = next.positionMs - prev.positionMs;
    if (span <= 0) return prev.snapshot;
    if (span > maxGapMs) {
      return (positionMs - prev.positionMs) <= (next.positionMs - positionMs)
          ? prev.snapshot
          : next.snapshot;
    }
    final t = ((positionMs - prev.positionMs) / span).clamp(0.0, 1.0);
    return _lerpSnapshot(prev.snapshot, next.snapshot, t);
  }

  int _lowerBound(int positionMs) {
    var low = 0;
    var high = _frames.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_frames[mid].positionMs < positionMs) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  static AudioSpectrumSnapshot _lerpSnapshot(
    AudioSpectrumSnapshot a,
    AudioSpectrumSnapshot b,
    double t,
  ) {
    final len = min(a.bands.length, b.bands.length);
    final bands = List<double>.generate(
      len,
      (i) => (a.bands[i] + (b.bands[i] - a.bands[i]) * t).clamp(0.0, 1.0),
      growable: false,
    );
    return AudioSpectrumSnapshot(
      bands: bands,
      rms: (a.rms + (b.rms - a.rms) * t).clamp(0.0, 1.0),
      bass: (a.bass + (b.bass - a.bass) * t).clamp(0.0, 1.0),
      mid: (a.mid + (b.mid - a.mid) * t).clamp(0.0, 1.0),
      treble: (a.treble + (b.treble - a.treble) * t).clamp(0.0, 1.0),
      isRealTelemetry: a.isRealTelemetry || b.isRealTelemetry,
      sourceLabel: b.sourceLabel,
    );
  }
}

class AudioSpectrumService implements AudioSpectrumSource {
  AudioSpectrumService({
    this.bandCount = 32,
    this.enableFfmpeg = true,
    this.enableWasapiLoopback = true,
    FftProcessor? fftProcessor,
  })  : _fft = fftProcessor ?? const FftProcessor(),
        _smoothedBands = List<double>.filled(bandCount.clamp(1, 256), 0.06);

  final int bandCount;
  final bool enableFfmpeg;
  final bool enableWasapiLoopback;
  final FftProcessor _fft;

  final TrackSpectrumTimeline _timeline = TrackSpectrumTimeline();
  final List<double> _smoothedBands;

  String? _currentTrackKey;
  String? _currentSource;
  int _loadGeneration = 0;
  bool _disposed = false;

  Process? _ffmpegProcess;
  StreamSubscription<List<int>>? _stdoutSub;
  StreamSubscription<List<int>>? _stderrSub;

  AudioSpectrumSnapshot? _injectedSnapshot;
  _WasapiLoopbackClient? _wasapiClient;
  bool _wasapiFailed = false;

  static const int _pcmSampleRate = 22050;
  static const int _fftWindowSamples = 1024;
  static const int _fftHopSamples = 1024;
  static const int _maxDecodeSeconds = 20 * 60;

  @override
  void onTrackLoaded({
    required String trackKey,
    String? localOrStreamSource,
    bool isStream = false,
  }) {
    if (_disposed) return;
    if (trackKey == _currentTrackKey &&
        localOrStreamSource == _currentSource) {
      return;
    }

    _cancelFfmpeg();
    _timeline.clear();
    _injectedSnapshot = null;
    _currentTrackKey = trackKey;
    _currentSource = localOrStreamSource;
    _loadGeneration++;

    final src = localOrStreamSource?.trim() ?? '';
    if (!enableFfmpeg || src.isEmpty || isStream) {
      return;
    }

    final isHttp =
        src.startsWith('http://') || src.startsWith('https://');
    if (!isHttp && !File(src).existsSync()) {
      return;
    }

    final gen = _loadGeneration;
    unawaited(_startFfmpegDecode(src, gen));
  }

  Future<void> _startFfmpegDecode(String source, int generation) async {
    try {
      final ffmpeg = await CliBinaryLocator.find('ffmpeg');
      if (ffmpeg == null || _disposed || generation != _loadGeneration) {
        return;
      }

      final proc = await Process.start(
        ffmpeg,
        [
          '-loglevel',
          'error',
          '-nostdin',
          '-vn',
          '-t',
          '$_maxDecodeSeconds',
          '-i',
          source,
          '-f',
          's16le',
          '-ac',
          '1',
          '-ar',
          '$_pcmSampleRate',
          'pipe:1',
        ],
      );

      if (_disposed || generation != _loadGeneration) {
        proc.kill();
        return;
      }
      _ffmpegProcess = proc;

      final pendingBytes = <int>[];
      final sampleBuffer = <double>[];
      var totalFramesSamples = 0;

      _stderrSub = proc.stderr.listen((_) {}, onError: (_) {});
      _stdoutSub = proc.stdout.listen(
        (chunk) {
          if (_disposed || generation != _loadGeneration) return;
          pendingBytes.addAll(chunk);
          final usableBytes = pendingBytes.length & ~1;
          if (usableBytes >= 2) {
            for (var i = 0; i < usableBytes; i += 2) {
              var raw = pendingBytes[i] | (pendingBytes[i + 1] << 8);
              if (raw >= 0x8000) raw -= 0x10000;
              sampleBuffer.add(raw / 32768.0);
            }
            pendingBytes.removeRange(0, usableBytes);
          }

          while (sampleBuffer.length >= _fftWindowSamples) {
            final window = Float64List(_fftWindowSamples);
            for (var i = 0; i < _fftWindowSamples; i++) {
              window[i] = sampleBuffer[i];
            }
            final bands = _fft.computeMagnitudeSpectrum(
              window,
              bandCount: bandCount,
              sampleRate: _pcmSampleRate,
            );
            final posMs = (totalFramesSamples * 1000) ~/ _pcmSampleRate;
            _timeline.appendFrame(
              posMs,
              AudioSpectrumSnapshot.fromBands(
                bands,
                isRealTelemetry: true,
                sourceLabel: 'ffmpeg-fft',
              ),
            );
            sampleBuffer.removeRange(0, _fftHopSamples);
            totalFramesSamples += _fftHopSamples;
          }
        },
        onDone: () {
          if (_disposed || generation != _loadGeneration) return;
          if (sampleBuffer.isNotEmpty) {
            final window = Float64List(_fftWindowSamples);
            final copyLen = min(sampleBuffer.length, _fftWindowSamples);
            for (var i = 0; i < copyLen; i++) {
              window[i] = sampleBuffer[i];
            }
            final bands = _fft.computeMagnitudeSpectrum(
              window,
              bandCount: bandCount,
              sampleRate: _pcmSampleRate,
            );
            final posMs = (totalFramesSamples * 1000) ~/ _pcmSampleRate;
            _timeline.appendFrame(
              posMs,
              AudioSpectrumSnapshot.fromBands(
                bands,
                isRealTelemetry: true,
                sourceLabel: 'ffmpeg-fft',
              ),
            );
          }
        },
        onError: (_) {},
        cancelOnError: true,
      );

      unawaited(
        proc.exitCode.then((_) {
          if (identical(_ffmpegProcess, proc)) {
            _ffmpegProcess = null;
          }
        }).catchError((_) {}),
      );
    } catch (_) {
      // Safe fallback when ffmpeg cannot start or decode.
    }
  }

  void _cancelFfmpeg() {
    final subOut = _stdoutSub;
    _stdoutSub = null;
    if (subOut != null) {
      unawaited(subOut.cancel().catchError((_) {}));
    }
    final subErr = _stderrSub;
    _stderrSub = null;
    if (subErr != null) {
      unawaited(subErr.cancel().catchError((_) {}));
    }
    final proc = _ffmpegProcess;
    _ffmpegProcess = null;
    if (proc != null) {
      try {
        proc.kill();
      } catch (_) {}
    }
  }

  void seedTimelineForTest(Map<int, AudioSpectrumSnapshot> frames) {
    _timeline.clear();
    final sortedKeys = frames.keys.toList()..sort();
    for (final k in sortedKeys) {
      _timeline.appendFrame(k, frames[k]!);
    }
  }

  void injectSnapshotForTest(AudioSpectrumSnapshot? snapshot) {
    _injectedSnapshot = snapshot;
  }

  @override
  AudioSpectrumSnapshot sample({
    required int positionMs,
    required bool isPlaying,
    required bool isStream,
    required int frameTick,
    double volume = 1.0,
  }) {
    final count = bandCount.clamp(1, 256);
    if (_disposed) {
      return AudioSpectrumSnapshot.idle(bandCount: count);
    }

    final vol = volume.clamp(0.0, 1.0);

    if (isPlaying) {
      final injected = _injectedSnapshot;
      if (injected != null) {
        final scaled = injected.scaledBy(vol);
        _adoptBands(scaled.bands);
        return scaled;
      }

      final timelineSnap = _timeline.sampleAt(positionMs);
      if (timelineSnap != null) {
        final scaled = timelineSnap.scaledBy(vol);
        final smoothed = _smoothToward(
          scaled.bands,
          attack: 0.72,
          release: 0.36,
        );
        return AudioSpectrumSnapshot.fromBands(
          smoothed,
          isRealTelemetry: scaled.isRealTelemetry,
          sourceLabel: scaled.sourceLabel,
        );
      }

      if (isStream && enableWasapiLoopback && Platform.isWindows && !_wasapiFailed) {
        final wasapiSnap = _pollWasapiLoopback(vol);
        if (wasapiSnap != null) {
          final smoothed = _smoothToward(
            wasapiSnap.bands,
            attack: 0.72,
            release: 0.38,
          );
          return AudioSpectrumSnapshot.fromBands(
            smoothed,
            isRealTelemetry: true,
            sourceLabel: 'wasapi-loopback',
          );
        }
      }
    }

    // Paused, idle, or telemetry unavailable: smooth exponential decay toward
    // a subtle breathing ambient floor with isRealTelemetry == false.
    final ambient = _buildAmbientBands(
      count: count,
      frameTick: frameTick,
      isPlaying: isPlaying,
    );
    final decayed = _smoothToward(
      ambient,
      attack: 0.24,
      release: 0.28,
    );
    return AudioSpectrumSnapshot.fromBands(
      decayed,
      isRealTelemetry: false,
      sourceLabel: isPlaying ? 'ambient-fallback' : 'paused-ambient',
    );
  }

  AudioSpectrumSnapshot? _pollWasapiLoopback(double volume) {
    try {
      _wasapiClient ??= _WasapiLoopbackClient.tryCreate();
      final client = _wasapiClient;
      if (client == null) {
        _wasapiFailed = true;
        return null;
      }
      final pcm = client.pollSamples(maxSamples: 1024);
      if (pcm == null || pcm.isEmpty) return null;

      var peak = 0.0;
      for (var i = 0; i < pcm.length; i++) {
        final a = pcm[i].abs();
        if (a > peak) peak = a;
      }
      if (peak < 1e-5) return null;

      final bands = _fft.computeMagnitudeSpectrum(
        pcm,
        bandCount: bandCount,
        sampleRate: client.sampleRate,
      );
      return AudioSpectrumSnapshot.fromBands(
        bands,
        isRealTelemetry: true,
        sourceLabel: 'wasapi-loopback',
      ).scaledBy(volume);
    } catch (_) {
      _wasapiFailed = true;
      _wasapiClient?.dispose();
      _wasapiClient = null;
      return null;
    }
  }

  void _adoptBands(List<double> target) {
    final len = min(_smoothedBands.length, target.length);
    for (var i = 0; i < len; i++) {
      _smoothedBands[i] = target[i].clamp(0.0, 1.0);
    }
  }

  List<double> _smoothToward(
    List<double> target, {
    required double attack,
    required double release,
  }) {
    final count = _smoothedBands.length;
    final out = List<double>.filled(count, 0.0, growable: false);
    for (var i = 0; i < count; i++) {
      final t = i < target.length ? target[i].clamp(0.0, 1.0) : 0.0;
      final cur = _smoothedBands[i];
      final alpha = t >= cur ? attack : release;
      final next = (cur + (t - cur) * alpha).clamp(0.0, 1.0);
      _smoothedBands[i] = next;
      out[i] = next;
    }
    return out;
  }

  static List<double> _buildAmbientBands({
    required int count,
    required int frameTick,
    required bool isPlaying,
  }) {
    final base = isPlaying ? 0.08 : 0.045;
    final amp = isPlaying ? 0.045 : 0.02;
    final phase = frameTick * 0.18;
    return List<double>.generate(count, (i) {
      final norm = count > 1 ? i / (count - 1) : 0.0;
      final wave = 0.5 + 0.5 * sin(phase + norm * pi * 2.5);
      final tilt = 1.0 - norm * 0.35;
      return (base + amp * wave * tilt).clamp(0.0, 1.0);
    }, growable: false);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _loadGeneration++;
    _cancelFfmpeg();
    _timeline.clear();
    _injectedSnapshot = null;
    _wasapiClient?.dispose();
    _wasapiClient = null;
  }
}

// ---------------------------------------------------------------------------
// Optional Windows WASAPI Shared Loopback Capture (cleanly guarded COM FFI)
// ---------------------------------------------------------------------------

typedef _CoInitializeExNative = Int32 Function(Pointer<Void> pvReserved, Uint32 dwCoInit);
typedef _CoInitializeEx = int Function(Pointer<Void> pvReserved, int dwCoInit);
typedef _CoUninitializeNative = Void Function();
typedef _CoUninitialize = void Function();
typedef _CoCreateInstanceNative = Int32 Function(
  Pointer<Uint8> rclsid,
  Pointer<Void> pUnkOuter,
  Uint32 dwClsContext,
  Pointer<Uint8> riid,
  Pointer<Pointer<Void>> ppv,
);
typedef _CoCreateInstance = int Function(
  Pointer<Uint8> rclsid,
  Pointer<Void> pUnkOuter,
  int dwClsContext,
  Pointer<Uint8> riid,
  Pointer<Pointer<Void>> ppv,
);
typedef _CoTaskMemFreeNative = Void Function(Pointer<Void> pv);
typedef _CoTaskMemFree = void Function(Pointer<Void> pv);

typedef _ComReleaseNative = Uint32 Function(Pointer<Void> self);
typedef _ComRelease = int Function(Pointer<Void> self);

typedef _GetDefaultAudioEndpointNative = Int32 Function(
  Pointer<Void> self,
  Int32 dataFlow,
  Int32 role,
  Pointer<Pointer<Void>> ppEndpoint,
);
typedef _GetDefaultAudioEndpoint = int Function(
  Pointer<Void> self,
  int dataFlow,
  int role,
  Pointer<Pointer<Void>> ppEndpoint,
);

typedef _DeviceActivateNative = Int32 Function(
  Pointer<Void> self,
  Pointer<Uint8> iid,
  Uint32 dwClsCtx,
  Pointer<Void> pActivationParams,
  Pointer<Pointer<Void>> ppInterface,
);
typedef _DeviceActivate = int Function(
  Pointer<Void> self,
  Pointer<Uint8> iid,
  int dwClsCtx,
  Pointer<Void> pActivationParams,
  Pointer<Pointer<Void>> ppInterface,
);

typedef _AudioClientGetMixFormatNative = Int32 Function(
  Pointer<Void> self,
  Pointer<Pointer<Uint8>> ppDeviceFormat,
);
typedef _AudioClientGetMixFormat = int Function(
  Pointer<Void> self,
  Pointer<Pointer<Uint8>> ppDeviceFormat,
);

typedef _AudioClientInitializeNative = Int32 Function(
  Pointer<Void> self,
  Int32 shareMode,
  Uint32 streamFlags,
  Int64 hnsBufferDuration,
  Int64 hnsPeriodicity,
  Pointer<Uint8> pFormat,
  Pointer<Void> audioSessionGuid,
);
typedef _AudioClientInitialize = int Function(
  Pointer<Void> self,
  int shareMode,
  int streamFlags,
  int hnsBufferDuration,
  int hnsPeriodicity,
  Pointer<Uint8> pFormat,
  Pointer<Void> audioSessionGuid,
);

typedef _AudioClientStartNative = Int32 Function(Pointer<Void> self);
typedef _AudioClientStart = int Function(Pointer<Void> self);

typedef _AudioClientStopNative = Int32 Function(Pointer<Void> self);
typedef _AudioClientStop = int Function(Pointer<Void> self);

typedef _AudioClientGetServiceNative = Int32 Function(
  Pointer<Void> self,
  Pointer<Uint8> riid,
  Pointer<Pointer<Void>> ppv,
);
typedef _AudioClientGetService = int Function(
  Pointer<Void> self,
  Pointer<Uint8> riid,
  Pointer<Pointer<Void>> ppv,
);

typedef _CaptureGetNextPacketSizeNative = Int32 Function(
  Pointer<Void> self,
  Pointer<Uint32> pNumFramesInNextPacket,
);
typedef _CaptureGetNextPacketSize = int Function(
  Pointer<Void> self,
  Pointer<Uint32> pNumFramesInNextPacket,
);

typedef _CaptureGetBufferNative = Int32 Function(
  Pointer<Void> self,
  Pointer<Pointer<Uint8>> ppData,
  Pointer<Uint32> pNumFramesToRead,
  Pointer<Uint32> pdwFlags,
  Pointer<Uint64> pu64DevicePosition,
  Pointer<Uint64> pu64QPCPosition,
);
typedef _CaptureGetBuffer = int Function(
  Pointer<Void> self,
  Pointer<Pointer<Uint8>> ppData,
  Pointer<Uint32> pNumFramesToRead,
  Pointer<Uint32> pdwFlags,
  Pointer<Uint64> pu64DevicePosition,
  Pointer<Uint64> pu64QPCPosition,
);

typedef _CaptureReleaseBufferNative = Int32 Function(
  Pointer<Void> self,
  Uint32 numFramesRead,
);
typedef _CaptureReleaseBuffer = int Function(
  Pointer<Void> self,
  int numFramesRead,
);

class _WasapiLoopbackClient {
  _WasapiLoopbackClient._({
    required this.sampleRate,
    required int channels,
    required int blockAlign,
    required int bitsPerSample,
    required bool isFloat,
    required Pointer<Void> audioClient,
    required Pointer<Void> captureClient,
    required bool coInitializedByUs,
    required _CoUninitialize coUninitialize,
  })  : _channels = channels,
        _blockAlign = blockAlign,
        _bitsPerSample = bitsPerSample,
        _isFloat = isFloat,
        _audioClient = audioClient,
        _captureClient = captureClient,
        _coInitializedByUs = coInitializedByUs,
        _coUninitialize = coUninitialize;

  final int sampleRate;
  final int _channels;
  final int _blockAlign;
  final int _bitsPerSample;
  final bool _isFloat;
  Pointer<Void>? _audioClient;
  Pointer<Void>? _captureClient;
  final bool _coInitializedByUs;
  final _CoUninitialize _coUninitialize;
  bool _disposed = false;

  static const int _clsCtxAll = 0x17;
  static const int _coinitMultithreaded = 0x0;
  static const int _eRender = 0;
  static const int _eConsole = 0;
  static const int _audClntShareModeShared = 0;
  static const int _audClntStreamFlagsLoopback = 0x00020000;
  static const int _audClntBufferFlagsSilent = 0x2;

  // CLSID_MMDeviceEnumerator = {BCDE0395-E52F-467C-8E3D-C4579291692E}
  static const List<int> _clsidMmDeviceEnumerator = [
    0x95, 0x03, 0xDE, 0xBC, 0x2F, 0xE5, 0x7C, 0x46,
    0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E,
  ];
  // IID_IMMDeviceEnumerator = {A95664D2-9614-4F35-A746-DE8DB63617E6}
  static const List<int> _iidImmDeviceEnumerator = [
    0xD2, 0x64, 0x56, 0xA9, 0x14, 0x96, 0x35, 0x4F,
    0xA7, 0x46, 0xDE, 0x8D, 0xB6, 0x36, 0x17, 0xE6,
  ];
  // IID_IAudioClient = {1CB9AD4C-DBFA-4C32-B178-C2F568A703B2}
  static const List<int> _iidIAudioClient = [
    0x4C, 0xAD, 0xB9, 0x1C, 0xFA, 0xDB, 0x32, 0x4C,
    0xB1, 0x78, 0xC2, 0xF5, 0x68, 0xA7, 0x03, 0xB2,
  ];
  // IID_IAudioCaptureClient = {C8ADBD64-E71E-48A0-A4DE-185C395CD317}
  static const List<int> _iidIAudioCaptureClient = [
    0x64, 0xBD, 0xAD, 0xC8, 0x1E, 0xE7, 0xA0, 0x48,
    0xA4, 0xDE, 0x18, 0x5C, 0x39, 0x5C, 0xD3, 0x17,
  ];

  static Pointer<Uint8> _allocGuid(List<int> bytes) {
    final ptr = calloc<Uint8>(16);
    for (var i = 0; i < 16; i++) {
      ptr[i] = bytes[i];
    }
    return ptr;
  }

  static Pointer<Void> _vtableSlot(Pointer<Void> comObj, int index) {
    final vtable = comObj.cast<Pointer<Pointer<Void>>>().value;
    return vtable[index];
  }

  static void _release(Pointer<Void>? comObj) {
    if (comObj == null || comObj == nullptr) return;
    final fn = _vtableSlot(comObj, 2)
        .cast<NativeFunction<_ComReleaseNative>>()
        .asFunction<_ComRelease>();
    fn(comObj);
  }

  static _WasapiLoopbackClient? tryCreate() {
    if (!Platform.isWindows) return null;
    try {
      final ole32 = DynamicLibrary.open('ole32.dll');
      final coInit = ole32.lookupFunction<_CoInitializeExNative, _CoInitializeEx>(
        'CoInitializeEx',
      );
      final coUninit =
          ole32.lookupFunction<_CoUninitializeNative, _CoUninitialize>(
        'CoUninitialize',
      );
      final coCreate =
          ole32.lookupFunction<_CoCreateInstanceNative, _CoCreateInstance>(
        'CoCreateInstance',
      );
      final coTaskMemFree =
          ole32.lookupFunction<_CoTaskMemFreeNative, _CoTaskMemFree>(
        'CoTaskMemFree',
      );

      final initHr = coInit(nullptr, _coinitMultithreaded);
      final coInitByUs = initHr == 0 || initHr == 1;
      // S_OK (0), S_FALSE (1), or RPC_E_CHANGED_MODE (0x80010106 -> signed -2147417850)
      if (initHr < 0 && initHr != -2147417850) {
        return null;
      }

      final clsidPtr = _allocGuid(_clsidMmDeviceEnumerator);
      final iidEnumPtr = _allocGuid(_iidImmDeviceEnumerator);
      final iidClientPtr = _allocGuid(_iidIAudioClient);
      final iidCapturePtr = _allocGuid(_iidIAudioCaptureClient);
      final enumOut = calloc<Pointer<Void>>();
      final devOut = calloc<Pointer<Void>>();
      final clientOut = calloc<Pointer<Void>>();
      final captureOut = calloc<Pointer<Void>>();
      final fmtOut = calloc<Pointer<Uint8>>();

      Pointer<Void>? enumerator;
      Pointer<Void>? device;
      Pointer<Void>? audioClient;
      Pointer<Void>? captureClient;
      Pointer<Uint8> mixFormat = nullptr;

      try {
        var hr = coCreate(clsidPtr, nullptr, _clsCtxAll, iidEnumPtr, enumOut);
        if (hr < 0 || enumOut.value == nullptr) {
          if (coInitByUs) coUninit();
          return null;
        }
        enumerator = enumOut.value;

        final getEndpoint = _vtableSlot(enumerator, 4)
            .cast<NativeFunction<_GetDefaultAudioEndpointNative>>()
            .asFunction<_GetDefaultAudioEndpoint>();
        hr = getEndpoint(enumerator, _eRender, _eConsole, devOut);
        if (hr < 0 || devOut.value == nullptr) {
          _release(enumerator);
          if (coInitByUs) coUninit();
          return null;
        }
        device = devOut.value;

        final activate = _vtableSlot(device, 3)
            .cast<NativeFunction<_DeviceActivateNative>>()
            .asFunction<_DeviceActivate>();
        hr = activate(device, iidClientPtr, _clsCtxAll, nullptr, clientOut);
        if (hr < 0 || clientOut.value == nullptr) {
          _release(device);
          _release(enumerator);
          if (coInitByUs) coUninit();
          return null;
        }
        audioClient = clientOut.value;

        final getMixFormat = _vtableSlot(audioClient, 8)
            .cast<NativeFunction<_AudioClientGetMixFormatNative>>()
            .asFunction<_AudioClientGetMixFormat>();
        hr = getMixFormat(audioClient, fmtOut);
        if (hr < 0 || fmtOut.value == nullptr) {
          _release(audioClient);
          _release(device);
          _release(enumerator);
          if (coInitByUs) coUninit();
          return null;
        }
        mixFormat = fmtOut.value;

        final byteData = mixFormat.cast<Uint8>().asTypedList(40);
        final bd = ByteData.sublistView(byteData);
        final formatTag = bd.getUint16(0, Endian.little);
        final channels = bd.getUint16(2, Endian.little);
        final sampleRate = bd.getUint32(4, Endian.little);
        final blockAlign = bd.getUint16(12, Endian.little);
        final bitsPerSample = bd.getUint16(14, Endian.little);
        final isFloat = formatTag == 3 ||
            (formatTag == 0xFFFE && bitsPerSample == 32);

        if (channels <= 0 || sampleRate <= 0 || blockAlign <= 0) {
          coTaskMemFree(mixFormat.cast());
          _release(audioClient);
          _release(device);
          _release(enumerator);
          if (coInitByUs) coUninit();
          return null;
        }

        final initClient = _vtableSlot(audioClient, 3)
            .cast<NativeFunction<_AudioClientInitializeNative>>()
            .asFunction<_AudioClientInitialize>();
        // 100ms buffer = 1,000,000 * 100ns units
        hr = initClient(
          audioClient,
          _audClntShareModeShared,
          _audClntStreamFlagsLoopback,
          1000000,
          0,
          mixFormat,
          nullptr,
        );
        coTaskMemFree(mixFormat.cast());
        mixFormat = nullptr;
        if (hr < 0) {
          _release(audioClient);
          _release(device);
          _release(enumerator);
          if (coInitByUs) coUninit();
          return null;
        }

        final getService = _vtableSlot(audioClient, 14)
            .cast<NativeFunction<_AudioClientGetServiceNative>>()
            .asFunction<_AudioClientGetService>();
        hr = getService(audioClient, iidCapturePtr, captureOut);
        if (hr < 0 || captureOut.value == nullptr) {
          _release(audioClient);
          _release(device);
          _release(enumerator);
          if (coInitByUs) coUninit();
          return null;
        }
        captureClient = captureOut.value;

        final startFn = _vtableSlot(audioClient, 10)
            .cast<NativeFunction<_AudioClientStartNative>>()
            .asFunction<_AudioClientStart>();
        hr = startFn(audioClient);
        if (hr < 0) {
          _release(captureClient);
          _release(audioClient);
          _release(device);
          _release(enumerator);
          if (coInitByUs) coUninit();
          return null;
        }

        _release(device);
        _release(enumerator);

        return _WasapiLoopbackClient._(
          sampleRate: sampleRate,
          channels: channels,
          blockAlign: blockAlign,
          bitsPerSample: bitsPerSample,
          isFloat: isFloat,
          audioClient: audioClient,
          captureClient: captureClient,
          coInitializedByUs: coInitByUs,
          coUninitialize: coUninit,
        );
      } finally {
        calloc.free(clsidPtr);
        calloc.free(iidEnumPtr);
        calloc.free(iidClientPtr);
        calloc.free(iidCapturePtr);
        calloc.free(enumOut);
        calloc.free(devOut);
        calloc.free(clientOut);
        calloc.free(captureOut);
        calloc.free(fmtOut);
      }
    } catch (_) {
      return null;
    }
  }

  Float64List? pollSamples({int maxSamples = 1024}) {
    final capture = _captureClient;
    if (_disposed || capture == null || capture == nullptr) return null;

    final nextPacketFn = _vtableSlot(capture, 5)
        .cast<NativeFunction<_CaptureGetNextPacketSizeNative>>()
        .asFunction<_CaptureGetNextPacketSize>();
    final getBufFn = _vtableSlot(capture, 3)
        .cast<NativeFunction<_CaptureGetBufferNative>>()
        .asFunction<_CaptureGetBuffer>();
    final relBufFn = _vtableSlot(capture, 4)
        .cast<NativeFunction<_CaptureReleaseBufferNative>>()
        .asFunction<_CaptureReleaseBuffer>();

    final packetSizePtr = calloc<Uint32>();
    final dataPtr = calloc<Pointer<Uint8>>();
    final framesPtr = calloc<Uint32>();
    final flagsPtr = calloc<Uint32>();
    final devPosPtr = calloc<Uint64>();
    final qpcPosPtr = calloc<Uint64>();

    try {
      final collected = <double>[];
      while (collected.length < maxSamples) {
        final hrNext = nextPacketFn(capture, packetSizePtr);
        if (hrNext < 0 || packetSizePtr.value == 0) break;

        final hrGet = getBufFn(
          capture,
          dataPtr,
          framesPtr,
          flagsPtr,
          devPosPtr,
          qpcPosPtr,
        );
        if (hrGet < 0) break;

        final frames = framesPtr.value;
        final flags = flagsPtr.value;
        final buf = dataPtr.value;

        if (frames > 0 &&
            buf != nullptr &&
            (flags & _audClntBufferFlagsSilent) == 0) {
          final bytes = buf.asTypedList(frames * _blockAlign);
          final bd = ByteData.sublistView(bytes);
          for (var f = 0; f < frames && collected.length < maxSamples; f++) {
            var mono = 0.0;
            final frameBase = f * _blockAlign;
            if (_isFloat && _bitsPerSample == 32) {
              for (var c = 0; c < _channels; c++) {
                mono += bd.getFloat32(frameBase + c * 4, Endian.little);
              }
              mono /= _channels;
            } else if (_bitsPerSample == 16) {
              for (var c = 0; c < _channels; c++) {
                mono +=
                    bd.getInt16(frameBase + c * 2, Endian.little) / 32768.0;
              }
              mono /= _channels;
            }
            collected.add(mono.clamp(-1.0, 1.0));
          }
        }
        relBufFn(capture, frames);
      }

      if (collected.isEmpty) return null;
      return Float64List.fromList(collected);
    } finally {
      calloc.free(packetSizePtr);
      calloc.free(dataPtr);
      calloc.free(framesPtr);
      calloc.free(flagsPtr);
      calloc.free(devPosPtr);
      calloc.free(qpcPosPtr);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final client = _audioClient;
    if (client != null && client != nullptr) {
      try {
        final stopFn = _vtableSlot(client, 11)
            .cast<NativeFunction<_AudioClientStopNative>>()
            .asFunction<_AudioClientStop>();
        stopFn(client);
      } catch (_) {}
    }
    _release(_captureClient);
    _captureClient = null;
    _release(_audioClient);
    _audioClient = null;
    if (_coInitializedByUs) {
      try {
        _coUninitialize();
      } catch (_) {}
    }
  }
}

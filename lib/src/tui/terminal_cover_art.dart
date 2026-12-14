import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../core/binary_locator.dart';
import '../terminal/win_console.dart';

enum CoverRenderStyle {
  hdSixel,
  hdKitty,
  pixelHd,
  neonBraille,
  colorAscii;

  bool get isGraphicsProtocol =>
      this == CoverRenderStyle.hdSixel || this == CoverRenderStyle.hdKitty;

  String get label => switch (this) {
        CoverRenderStyle.hdSixel => 'HD Sixel',
        CoverRenderStyle.hdKitty => 'HD Kitty',
        CoverRenderStyle.pixelHd => 'Pixel HD ▀',
        CoverRenderStyle.neonBraille => 'Neon Braille ⣿',
        CoverRenderStyle.colorAscii => 'Color ASCII',
      };

  CoverRenderStyle get next =>
      CoverRenderStyle.values[(index + 1) % CoverRenderStyle.values.length];

  static CoverRenderStyle defaultForEnvironment() => CoverRenderStyle.pixelHd;

  static CoverRenderStyle fromStorage(String? raw) {
    final s = raw?.trim().toLowerCase() ?? '';
    if (s.isEmpty) return defaultForEnvironment();
    for (final v in CoverRenderStyle.values) {
      if (v.name.toLowerCase() == s) return v;
    }
    return defaultForEnvironment();
  }
}

enum CoverMotionFx {
  slab3d,
  audioHalo,
  holoGlass,
  prismAssemble,
  cleanStudio;

  String get label => switch (this) {
        CoverMotionFx.slab3d => '3D Ось',
        CoverMotionFx.audioHalo => 'Audio Halo',
        CoverMotionFx.holoGlass => 'Holo Glass',
        CoverMotionFx.prismAssemble => 'Prism Assemble',
        CoverMotionFx.cleanStudio => 'Clean Studio',
      };

  CoverMotionFx get next =>
      CoverMotionFx.values[(index + 1) % CoverMotionFx.values.length];

  static CoverMotionFx fromStorage(String? raw) {
    final s = raw?.trim().toLowerCase() ?? '';
    for (final v in CoverMotionFx.values) {
      if (v.name.toLowerCase() == s) return v;
    }
    return CoverMotionFx.audioHalo;
  }
}

enum ZenBackdrop {
  prismWings,
  synthHorizon,
  vinylPulse,
  none;

  String get label => switch (this) {
        ZenBackdrop.prismWings => 'Prism Wings',
        ZenBackdrop.synthHorizon => 'Synth Horizon',
        ZenBackdrop.vinylPulse => 'Vinyl Pulse',
        ZenBackdrop.none => 'Minimal',
      };

  ZenBackdrop get next =>
      ZenBackdrop.values[(index + 1) % ZenBackdrop.values.length];

  static ZenBackdrop fromStorage(String? raw) {
    final s = raw?.trim().toLowerCase() ?? '';
    for (final v in ZenBackdrop.values) {
      if (v.name.toLowerCase() == s) return v;
    }
    return ZenBackdrop.prismWings;
  }
}

class CoverBitmap {
  factory CoverBitmap(int width, int height, Uint8List rgb) {
    var sumR = 0;
    var sumG = 0;
    var sumB = 0;
    final pxCount = max(1, width * height);
    for (var i = 0; i < pxCount; i++) {
      final base = i * 3;
      if (base + 2 >= rgb.length) break;
      sumR += rgb[base];
      sumG += rgb[base + 1];
      sumB += rgb[base + 2];
    }
    return CoverBitmap._(
      width: width,
      height: height,
      rgb: rgb,
      avgR: (sumR ~/ pxCount).clamp(55, 245),
      avgG: (sumG ~/ pxCount).clamp(55, 245),
      avgB: (sumB ~/ pxCount).clamp(55, 245),
    );
  }

  const CoverBitmap._({
    required this.width,
    required this.height,
    required this.rgb,
    required this.avgR,
    required this.avgG,
    required this.avgB,
  });

  final int width;
  final int height;
  final Uint8List rgb;
  final int avgR;
  final int avgG;
  final int avgB;

  ({int r, int g, int b}) sample(int x, int y) {
    final cx = x.clamp(0, width - 1);
    final cy = y.clamp(0, height - 1);
    final idx = (cy * width + cx) * 3;
    if (idx + 2 >= rgb.length) return (r: avgR, g: avgG, b: avgB);
    return (r: rgb[idx], g: rgb[idx + 1], b: rgb[idx + 2]);
  }

  ({int r, int g, int b}) sampleNormalized(double nx, double ny) {
    final fx = (nx.clamp(0.0, 0.9999) * width).floor();
    final fy = (ny.clamp(0.0, 0.9999) * height).floor();
    return sample(fx, fy);
  }

  /// Center-crops non-square terminal regions instead of stretching square artwork.
  ({int r, int g, int b}) sampleCoverCrop(
    double nx,
    double ny,
    double targetAspect,
  ) {
    if ((targetAspect - 1.0).abs() <= 0.05) {
      return sampleNormalized(nx, ny);
    }
    var sx = nx;
    var sy = ny;
    if (targetAspect > 1.0) {
      final scaleY = (1.0 / targetAspect).clamp(0.2, 1.0);
      sy = 0.5 + (ny - 0.5) * scaleY;
    } else {
      final scaleX = targetAspect.clamp(0.2, 1.0);
      sx = 0.5 + (nx - 0.5) * scaleX;
    }
    return sampleNormalized(sx, sy);
  }

  CoverBitmap resize(int targetW, int targetH) {
    final w = targetW.clamp(4, 480);
    final h = targetH.clamp(4, 480);
    if (w == width && h == height) return this;
    final out = Uint8List(w * h * 3);
    for (var y = 0; y < h; y++) {
      final sy0 = (y * height) ~/ h;
      final sy1 = max(sy0 + 1, ((y + 1) * height) ~/ h).clamp(1, height);
      for (var x = 0; x < w; x++) {
        final sx0 = (x * width) ~/ w;
        final sx1 = max(sx0 + 1, ((x + 1) * width) ~/ w).clamp(1, width);
        var sr = 0;
        var sg = 0;
        var sb = 0;
        var cnt = 0;
        for (var sy = sy0; sy < sy1; sy++) {
          for (var sx = sx0; sx < sx1; sx++) {
            final p = sample(sx, sy);
            sr += p.r;
            sg += p.g;
            sb += p.b;
            cnt++;
          }
        }
        final di = (y * w + x) * 3;
        out[di] = cnt > 0 ? sr ~/ cnt : avgR;
        out[di + 1] = cnt > 0 ? sg ~/ cnt : avgG;
        out[di + 2] = cnt > 0 ? sb ~/ cnt : avgB;
      }
    }
    return CoverBitmap(w, h, out);
  }
}

/// Asynchronous non-blocking 320x320 TrueColor artwork cache backed by `ffmpeg.exe`
/// plus deterministic procedural liquid-glass / synthwave cover synthesis.
class TerminalCoverCache {
  TerminalCoverCache({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 15),
                headers: const {
                  'User-Agent':
                      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
                  'Accept': 'image/*,*/*;q=0.8',
                },
              ),
            );

  static const int _baseDecodePx = 320;
  static const int _maxConcurrentDecodes = 2;
  static const int _maxSizedEntries = 48;
  static const int _maxBaseEntries = 32;
  static const int _maxProceduralEntries = 64;

  final Dio _dio;
  final LinkedHashMap<String, CoverBitmap> _cache = LinkedHashMap();
  final LinkedHashMap<String, CoverBitmap> _baseCache = LinkedHashMap();
  final LinkedHashMap<String, CoverBitmap> _proceduralCache = LinkedHashMap();
  final Set<String> _inFlight = {};
  final List<({String src, int pxW, int pxH})> _queue = [];
  final Map<String, DateTime> _retryAfter = {};
  int _activeDecodes = 0;
  bool _disposed = false;

  /// True while any artwork download/ffmpeg decode is queued or in-flight.
  bool get hasActiveWork => _inFlight.isNotEmpty || _queue.isNotEmpty;

  CoverBitmap? getBaseCached(String? source) {
    final src = source?.trim() ?? '';
    if (src.isEmpty) return null;
    final base = _baseCache.remove(src);
    if (base != null) {
      _baseCache[src] = base;
    }
    return base;
  }

  CoverBitmap? getCached(String? source, int pxW, int pxH) {
    final src = source?.trim() ?? '';
    if (src.isEmpty) return null;
    final key = '$src|$pxW|$pxH';
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit;
      return hit;
    }
    final base = _baseCache.remove(src);
    if (base != null) {
      _baseCache[src] = base;
      final resized = base.resize(pxW, pxH);
      _putBounded(_cache, key, resized, _maxSizedEntries);
      return resized;
    }
    return null;
  }

  void prefetch(
    String? source,
    int pxW,
    int pxH, {
    bool highPriority = false,
  }) {
    if (_disposed) return;
    final src = source?.trim() ?? '';
    if (src.isEmpty) return;
    if (getCached(src, pxW, pxH) != null) return;
    if (_inFlight.contains(src)) return;
    final retryAt = _retryAfter[src];
    if (retryAt != null && DateTime.now().isBefore(retryAt)) return;

    final existingIdx = _queue.indexWhere((e) => e.src == src);
    if (existingIdx >= 0) {
      if (highPriority && existingIdx > 0) {
        final item = _queue.removeAt(existingIdx);
        _queue.insert(0, (
          src: item.src,
          pxW: max(item.pxW, pxW),
          pxH: max(item.pxH, pxH),
        ));
      }
      return;
    }

    final job = (src: src, pxW: pxW, pxH: pxH);
    if (highPriority) {
      _queue.insert(0, job);
    } else {
      _queue.add(job);
    }
    _pumpQueue();
  }

  void _pumpQueue() {
    while (!_disposed &&
        _activeDecodes < _maxConcurrentDecodes &&
        _queue.isNotEmpty) {
      final job = _queue.removeAt(0);
      if (_inFlight.contains(job.src)) continue;
      _inFlight.add(job.src);
      _activeDecodes++;
      unawaited(
        _fetchAndDecodeBase(job.src, job.pxW, job.pxH).whenComplete(() {
          _inFlight.remove(job.src);
          _activeDecodes = max(0, _activeDecodes - 1);
          _pumpQueue();
        }),
      );
    }
  }

  Future<void> _fetchAndDecodeBase(String src, int pxW, int pxH) async {
    File? tempFile;
    try {
      String? inputPath;
      final isRemote = src.startsWith('http://') || src.startsWith('https://');
      if (isRemote) {
        final resp = await _dio.get<List<int>>(
          src,
          options: Options(responseType: ResponseType.bytes),
        );
        final data = resp.data;
        if (data == null || data.length < 32) {
          _retryAfter[src] = DateTime.now().add(const Duration(seconds: 15));
          return;
        }
        tempFile = File(
          '${Directory.systemTemp.path}${Platform.pathSeparator}shirokiy_art_${DateTime.now().microsecondsSinceEpoch}_${src.hashCode & 0x7FFFFFFF}.img',
        );
        await tempFile.writeAsBytes(data, flush: true);
        inputPath = tempFile.path;
      } else {
        final file = File(src);
        if (!file.existsSync()) {
          _retryAfter[src] = DateTime.now().add(const Duration(seconds: 15));
          return;
        }
        inputPath = src;
      }

      if (_disposed) return;
      final ffmpeg = await CliBinaryLocator.find('ffmpeg');
      if (ffmpeg == null) {
        _retryAfter[src] = DateTime.now().add(const Duration(seconds: 15));
        return;
      }

      final proc = await Process.start(
        ffmpeg,
        [
          '-loglevel',
          'error',
          '-nostdin',
          '-i',
          inputPath,
          '-frames:v',
          '1',
          '-vf',
          'scale=$_baseDecodePx:$_baseDecodePx:force_original_aspect_ratio=increase,crop=$_baseDecodePx:$_baseDecodePx',
          '-f',
          'rawvideo',
          '-pix_fmt',
          'rgb24',
          'pipe:1',
        ],
      );

      final outFuture = proc.stdout.fold<BytesBuilder>(
        BytesBuilder(copy: false),
        (b, chunk) => b..add(chunk),
      );
      final errDrain = proc.stderr.drain<void>();

      final builder = await outFuture.timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          proc.kill();
          return BytesBuilder();
        },
      );
      await errDrain.catchError((_) {});
      await proc.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          proc.kill();
          return -1;
        },
      );

      final decoded = builder.takeBytes();
      const expected = _baseDecodePx * _baseDecodePx * 3;
      if (decoded.length < expected) {
        _retryAfter[src] = DateTime.now().add(const Duration(seconds: 15));
        return;
      }

      _retryAfter.remove(src);
      final baseBmp = CoverBitmap(
        _baseDecodePx,
        _baseDecodePx,
        Uint8List.sublistView(decoded, 0, expected),
      );
      _putBounded(_baseCache, src, baseBmp, _maxBaseEntries);
      _putBounded(
        _cache,
        '$src|$pxW|$pxH',
        baseBmp.resize(pxW, pxH),
        _maxSizedEntries,
      );
    } catch (_) {
      _retryAfter[src] = DateTime.now().add(const Duration(seconds: 15));
    } finally {
      try {
        tempFile?.deleteSync();
      } catch (_) {}
    }
  }

  CoverBitmap proceduralFallback(
    String seedKey,
    CliPalette pal,
    int pxW,
    int pxH, {
    bool crimson = false,
  }) {
    final w = pxW.clamp(4, 480);
    final h = pxH.clamp(4, 480);
    final key = '$seedKey|${pal.name}|$crimson|$w|$h';
    final cached = _proceduralCache.remove(key);
    if (cached != null) {
      _proceduralCache[key] = cached;
      return cached;
    }

    final hash = seedKey.hashCode;
    final rng = Random(hash);
    final phaseA = rng.nextDouble() * pi * 2;
    final phaseB = rng.nextDouble() * pi * 2;
    final ringScale = 3.2 + rng.nextDouble() * 2.5;
    final cxOff = (rng.nextDouble() - 0.5) * 0.25;
    final cyOff = (rng.nextDouble() - 0.5) * 0.25;

    final rgb = Uint8List(w * h * 3);
    for (var y = 0; y < h; y++) {
      final ny = (y / max(1, h - 1)) * 2.0 - 1.0;
      for (var x = 0; x < w; x++) {
        final nx = (x / max(1, w - 1)) * 2.0 - 1.0;
        final dx = nx - cxOff;
        final dy = ny - cyOff;
        final dist = sqrt(dx * dx + dy * dy);
        final angle = atan2(dy, dx);

        final tMix = ((nx * 0.35 + ny * 0.35 + 0.5) +
                0.22 * sin(angle * 2 + phaseA))
            .clamp(0.0, 1.0);
        final ring = 0.5 + 0.5 * cos(dist * pi * ringScale - phaseB);
        final core = exp(-dist * dist * 3.0);

        int r;
        int g;
        int b;
        if (crimson) {
          r = (58 + 188 * (0.55 * core + 0.45 * ring)).round();
          g = (14 + 62 * tMix + 55 * core).round();
          b = (28 + 88 * (1.0 - tMix) + 60 * ring * core).round();
          if (y % 5 == 0) {
            r = (r * 0.85 + 32).round();
          }
        } else {
          final baseR = pal.pr * (1.0 - tMix) + pal.sr * tMix;
          final baseG = pal.pg * (1.0 - tMix) + pal.sg * tMix;
          final baseB = pal.pb * (1.0 - tMix) + pal.sb * tMix;
          final prism = 0.48 + 0.38 * ring + 0.42 * core;
          r = (baseR * prism + pal.ar * core * 0.35).round();
          g = (baseG * prism + pal.ag * core * 0.35).round();
          b = (baseB * prism + pal.ab * core * 0.35).round();
        }

        final di = (y * w + x) * 3;
        rgb[di] = r.clamp(12, 250);
        rgb[di + 1] = g.clamp(12, 250);
        rgb[di + 2] = b.clamp(18, 255);
      }
    }

    final bmp = CoverBitmap(w, h, rgb);
    _putBounded(_proceduralCache, key, bmp, _maxProceduralEntries);
    return bmp;
  }

  static void _putBounded<K, V>(LinkedHashMap<K, V> map, K key, V value, int maxLen) {
    map.remove(key);
    map[key] = value;
    while (map.length > maxLen) {
      map.remove(map.keys.first);
    }
  }

  void dispose() {
    _disposed = true;
    _queue.clear();
    _dio.close();
  }
}

class CoverAdaptivePalette {
  const CoverAdaptivePalette({
    required this.primary,
    required this.secondary,
    required this.glow,
    required this.highlight,
    required this.muted,
  });

  final (int, int, int) primary;
  final (int, int, int) secondary;
  final (int, int, int) glow;
  final (int, int, int) highlight;
  final (int, int, int) muted;
}

/// Renders TrueColor & HD Sixel/Kitty cover art stages (`Pixel HD ▀`,
/// `HD Sixel`, `HD Kitty`, `Neon Braille ⣿`, `Color ASCII`) with Shirokiy's
/// `Audio Halo`, `3D Ось`, `Holo Glass`, `Prism Assemble`, mini cover cards,
/// and original `ZenBackdrop` stage wings.
class TerminalCoverRenderer {
  static const _asciiRamp = ' .:-=+*#%@';
  static const _haloBars = ['▁', '▂', '▃', '▄', '▅', '▆', '▇', '█'];
  static const _brailleMatrix = [
    [0x01, 0x08],
    [0x02, 0x10],
    [0x04, 0x20],
    [0x40, 0x80],
  ];
  static const String clearKittyGraphics = '\x1B_Ga=d,d=A,q=2\x1B\\';

  /// Samples vibrant pixels from [bmp] weighted by saturation and luminance
  /// using a 24-bin hue histogram, with a bright harmonic fallback when
  /// the artwork is grayscale or dark.
  static (int, int, int) extractAccentRgb(CoverBitmap bmp) {
    if (bmp.width <= 0 || bmp.height <= 0 || bmp.rgb.length < 3) {
      return (148, 206, 250);
    }

    const bins = 24;
    final binW = List<double>.filled(bins, 0.0);
    final binR = List<double>.filled(bins, 0.0);
    final binG = List<double>.filled(bins, 0.0);
    final binB = List<double>.filled(bins, 0.0);

    final stepX = max(1, bmp.width ~/ 48);
    final stepY = max(1, bmp.height ~/ 48);

    for (var y = 0; y < bmp.height; y += stepY) {
      for (var x = 0; x < bmp.width; x += stepX) {
        final px = bmp.sample(x, y);
        final r = px.r;
        final g = px.g;
        final b = px.b;
        final maxC = max(r, max(g, b));
        final minC = min(r, min(g, b));
        final delta = maxC - minC;
        if (maxC < 24 || delta == 0) continue;

        final sat = delta / maxC;
        final luma = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0;
        if (sat < 0.14 || luma < 0.08 || luma > 0.96) continue;

        double hue;
        if (maxC == r) {
          hue = 60.0 * (((g - b) / delta) % 6.0);
        } else if (maxC == g) {
          hue = 60.0 * (((b - r) / delta) + 2.0);
        } else {
          hue = 60.0 * (((r - g) / delta) + 4.0);
        }
        if (hue < 0) hue += 360.0;

        final bin = (hue / 15.0).floor().clamp(0, bins - 1);
        final lumScore = (1.0 - (luma - 0.54).abs() * 1.45).clamp(0.12, 1.0);
        final w = pow(sat, 1.6) * lumScore;

        binW[bin] += w;
        binR[bin] += r * w;
        binG[bin] += g * w;
        binB[bin] += b * w;
      }
    }

    var bestBin = -1;
    var bestWeight = 0.2;
    for (var i = 0; i < bins; i++) {
      if (binW[i] > bestWeight) {
        bestWeight = binW[i];
        bestBin = i;
      }
    }

    if (bestBin < 0) {
      final avg = (bmp.avgR + bmp.avgG + bmp.avgB) / 3.0;
      final shift = ((avg - 128.0) * 0.14).round();
      return (
        (148 + shift).clamp(124, 192),
        (206 + shift).clamp(180, 232),
        252,
      );
    }

    final prevBin = (bestBin - 1 + bins) % bins;
    final nextBin = (bestBin + 1) % bins;
    var totalW = binW[bestBin];
    var sumR = binR[bestBin];
    var sumG = binG[bestBin];
    var sumB = binB[bestBin];
    for (final nb in [prevBin, nextBin]) {
      if (binW[nb] > 0.0) {
        const nbFactor = 0.35;
        totalW += binW[nb] * nbFactor;
        sumR += binR[nb] * nbFactor;
        sumG += binG[nb] * nbFactor;
        sumB += binB[nb] * nbFactor;
      }
    }

    var rr = (sumR / totalW).round().clamp(0, 255);
    var gg = (sumG / totalW).round().clamp(0, 255);
    var bb = (sumB / totalW).round().clamp(0, 255);

    final maxOut = max(rr, max(gg, bb));
    if (maxOut < 135 && maxOut > 0) {
      final scale = 155.0 / maxOut;
      rr = (rr * scale).round().clamp(0, 255);
      gg = (gg * scale).round().clamp(0, 255);
      bb = (bb * scale).round().clamp(0, 255);
    }
    final outLuma = 0.299 * rr + 0.587 * gg + 0.114 * bb;
    if (outLuma < 105) {
      final lift = ((105.0 - outLuma) / max(1.0, 240.0 - outLuma)).clamp(0.0, 0.7);
      rr = (rr + (240 - rr) * lift).round().clamp(0, 255);
      gg = (gg + (244 - gg) * lift).round().clamp(0, 255);
      bb = (bb + (252 - bb) * lift).round().clamp(0, 255);
    }
    return (rr, gg, bb);
  }

  /// Extracts a multi-stop cover-derived palette for Cinema Stage (dominant
  /// primary, distinct harmonic secondary, saturated radial glow, crisp
  /// high-contrast karaoke highlight, and subtle context muted tint).
  static CoverAdaptivePalette extractAdaptivePalette(
    CoverBitmap? bmp, {
    CliPalette? fallback,
  }) {
    final fb = fallback ?? CliPalette.liquidGlass;
    if (bmp == null || bmp.width <= 0 || bmp.height <= 0 || bmp.rgb.length < 3) {
      final p = (fb.pr, fb.pg, fb.pb);
      final s = (fb.sr, fb.sg, fb.sb);
      final g = _boostRgbVibrance((fb.ar, fb.ag, fb.ab), minSat: 0.65, targetL: 0.56);
      final hi = _liftForHighlight(p);
      final mu = _tintMuted(p);
      return CoverAdaptivePalette(
        primary: p,
        secondary: s,
        glow: g,
        highlight: hi,
        muted: mu,
      );
    }

    const bins = 24;
    final binW = List<double>.filled(bins, 0.0);
    final binR = List<double>.filled(bins, 0.0);
    final binG = List<double>.filled(bins, 0.0);
    final binB = List<double>.filled(bins, 0.0);

    final stepX = max(1, bmp.width ~/ 48);
    final stepY = max(1, bmp.height ~/ 48);

    for (var y = 0; y < bmp.height; y += stepY) {
      for (var x = 0; x < bmp.width; x += stepX) {
        final px = bmp.sample(x, y);
        final r = px.r;
        final g = px.g;
        final b = px.b;
        final maxC = max(r, max(g, b));
        final minC = min(r, min(g, b));
        final delta = maxC - minC;
        if (maxC < 24 || delta == 0) continue;

        final sat = delta / maxC;
        final luma = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0;
        if (sat < 0.14 || luma < 0.08 || luma > 0.96) continue;

        double hue;
        if (maxC == r) {
          hue = 60.0 * (((g - b) / delta) % 6.0);
        } else if (maxC == g) {
          hue = 60.0 * (((b - r) / delta) + 2.0);
        } else {
          hue = 60.0 * (((r - g) / delta) + 4.0);
        }
        if (hue < 0) hue += 360.0;

        final bin = (hue / 15.0).floor().clamp(0, bins - 1);
        final lumScore = (1.0 - (luma - 0.54).abs() * 1.45).clamp(0.12, 1.0);
        final w = pow(sat, 1.6) * lumScore;

        binW[bin] += w;
        binR[bin] += r * w;
        binG[bin] += g * w;
        binB[bin] += b * w;
      }
    }

    var bestBin = -1;
    var bestWeight = 0.2;
    for (var i = 0; i < bins; i++) {
      if (binW[i] > bestWeight) {
        bestWeight = binW[i];
        bestBin = i;
      }
    }

    if (bestBin < 0) {
      // Grayscale or very dark cover: crisp neutral silver/slate aesthetic
      // subtly influenced by cover average brightness and fallback palette.
      final avg = (bmp.avgR + bmp.avgG + bmp.avgB) / 3.0;
      final shift = ((avg - 128.0) * 0.12).round();
      final primary = fallback != null
          ? (
              ((172 + shift) * 0.65 + fb.pr * 0.35).round().clamp(120, 225),
              ((192 + shift) * 0.65 + fb.pg * 0.35).round().clamp(135, 232),
              ((218 + shift) * 0.65 + fb.pb * 0.35).round().clamp(160, 245),
            )
          : (
              (176 + shift).clamp(132, 220),
              (194 + shift).clamp(148, 230),
              (216 + shift).clamp(170, 244),
            );
      final secondary = fallback != null
          ? (
              ((132 + shift) * 0.6 + fb.sr * 0.4).round().clamp(100, 210),
              ((152 + shift) * 0.6 + fb.sg * 0.4).round().clamp(115, 220),
              ((188 + shift) * 0.6 + fb.sb * 0.4).round().clamp(140, 235),
            )
          : (132, 154, 194);
      final glow = _boostRgbVibrance(primary, minSat: 0.38, targetL: 0.56);
      final highlight = _liftForHighlight(primary);
      final muted = _tintMuted(primary);
      return CoverAdaptivePalette(
        primary: primary,
        secondary: secondary,
        glow: glow,
        highlight: highlight,
        muted: muted,
      );
    }

    (int, int, int) binAverage(int centerBin) {
      final prevBin = (centerBin - 1 + bins) % bins;
      final nextBin = (centerBin + 1) % bins;
      var totalW = binW[centerBin];
      var sumR = binR[centerBin];
      var sumG = binG[centerBin];
      var sumB = binB[centerBin];
      for (final nb in [prevBin, nextBin]) {
        if (binW[nb] > 0.0) {
          const nbFactor = 0.35;
          totalW += binW[nb] * nbFactor;
          sumR += binR[nb] * nbFactor;
          sumG += binG[nb] * nbFactor;
          sumB += binB[nb] * nbFactor;
        }
      }
      if (totalW <= 1e-6) return (fb.pr, fb.pg, fb.pb);
      return (
        (sumR / totalW).round().clamp(0, 255),
        (sumG / totalW).round().clamp(0, 255),
        (sumB / totalW).round().clamp(0, 255),
      );
    }

    final primaryRaw = binAverage(bestBin);
    final primary = _ensureReadableDarkBg(primaryRaw, minLuma: 128.0);

    var secBin = -1;
    var secScore = bestWeight * 0.12;
    for (var i = 0; i < bins; i++) {
      final dist = min((i - bestBin).abs(), bins - (i - bestBin).abs());
      if (dist < 3) continue;
      final score = binW[i] * (0.72 + 0.28 * min(dist, 8) / 8.0);
      if (score > secScore) {
        secScore = score;
        secBin = i;
      }
    }

    (int, int, int) secondary;
    if (secBin >= 0) {
      secondary = _ensureReadableDarkBg(binAverage(secBin), minLuma: 118.0);
    } else {
      final (ph, ps, pl) = _rgbToHslTuple(primary.$1, primary.$2, primary.$3);
      secondary = _ensureReadableDarkBg(
        _hslToRgbTuple((ph + 58.0) % 360.0, max(0.55, ps), pl.clamp(0.52, 0.72)),
        minLuma: 118.0,
      );
    }
    final distRgb = (primary.$1 - secondary.$1).abs() +
        (primary.$2 - secondary.$2).abs() +
        (primary.$3 - secondary.$3).abs();
    if (distRgb < 45) {
      final (ph, ps, pl) = _rgbToHslTuple(primary.$1, primary.$2, primary.$3);
      secondary = _ensureReadableDarkBg(
        _hslToRgbTuple((ph + 72.0) % 360.0, max(0.58, ps), pl.clamp(0.54, 0.72)),
        minLuma: 118.0,
      );
    }

    final glow = _boostRgbVibrance(primaryRaw, minSat: 0.72, targetL: 0.56);
    final highlight = _liftForHighlight(primary);
    final muted = _tintMuted(primary);

    return CoverAdaptivePalette(
      primary: primary,
      secondary: secondary,
      glow: glow,
      highlight: highlight,
      muted: muted,
    );
  }

  static (int, int, int) _ensureReadableDarkBg(
    (int, int, int) rgb, {
    required double minLuma,
  }) {
    var (r, g, b) = rgb;
    final maxOut = max(r, max(g, b));
    if (maxOut > 0 && maxOut < 145) {
      final scale = 165.0 / maxOut;
      r = (r * scale).round().clamp(0, 255);
      g = (g * scale).round().clamp(0, 255);
      b = (b * scale).round().clamp(0, 255);
    }
    final luma = 0.299 * r + 0.587 * g + 0.114 * b;
    if (luma < minLuma) {
      final lift = ((minLuma - luma) / max(1.0, 242.0 - luma)).clamp(0.0, 0.72);
      r = (r + (242 - r) * lift).round().clamp(0, 255);
      g = (g + (245 - g) * lift).round().clamp(0, 255);
      b = (b + (252 - b) * lift).round().clamp(0, 255);
    }
    return (r, g, b);
  }

  static (int, int, int) _boostRgbVibrance(
    (int, int, int) rgb, {
    required double minSat,
    required double targetL,
  }) {
    final (h, s, l) = _rgbToHslTuple(rgb.$1, rgb.$2, rgb.$3);
    return _hslToRgbTuple(
      h,
      max(s, minSat).clamp(0.0, 0.96),
      ((l * 0.35 + targetL * 0.65)).clamp(0.46, 0.68),
    );
  }

  static (int, int, int) _liftForHighlight((int, int, int) primary) {
    var r = (primary.$1 * 0.42 + 248 * 0.58).round().clamp(0, 255);
    var g = (primary.$2 * 0.42 + 250 * 0.58).round().clamp(0, 255);
    var b = (primary.$3 * 0.42 + 255 * 0.58).round().clamp(0, 255);
    final luma = 0.299 * r + 0.587 * g + 0.114 * b;
    if (luma < 208.0) {
      final t = ((208.0 - luma) / max(1.0, 255.0 - luma)).clamp(0.0, 0.8);
      r = (r + (255 - r) * t).round().clamp(0, 255);
      g = (g + (255 - g) * t).round().clamp(0, 255);
      b = (b + (255 - b) * t).round().clamp(0, 255);
    }
    return (r, g, b);
  }

  static (int, int, int) _tintMuted((int, int, int) primary) {
    return (
      (primary.$1 * 0.24 + 94 * 0.76).round().clamp(72, 155),
      (primary.$2 * 0.24 + 102 * 0.76).round().clamp(78, 162),
      (primary.$3 * 0.24 + 122 * 0.76).round().clamp(90, 180),
    );
  }

  static (double, double, double) _rgbToHslTuple(int r, int g, int b) {
    final rf = r / 255.0;
    final gf = g / 255.0;
    final bf = b / 255.0;
    final maxC = max(rf, max(gf, bf));
    final minC = min(rf, min(gf, bf));
    final l = (maxC + minC) * 0.5;
    final delta = maxC - minC;
    if (delta < 1e-6) return (0.0, 0.0, l);
    final s = l > 0.5 ? delta / (2.0 - maxC - minC) : delta / (maxC + minC);
    double h;
    if (maxC == rf) {
      h = ((gf - bf) / delta + (gf < bf ? 6.0 : 0.0)) * 60.0;
    } else if (maxC == gf) {
      h = ((bf - rf) / delta + 2.0) * 60.0;
    } else {
      h = ((rf - gf) / delta + 4.0) * 60.0;
    }
    return (h, s.clamp(0.0, 1.0), l.clamp(0.0, 1.0));
  }

  static (int, int, int) _hslToRgbTuple(double hDeg, double s, double l) {
    final h = ((hDeg % 360.0) + 360.0) % 360.0 / 360.0;
    if (s <= 1e-6) {
      final v = (l * 255.0).round().clamp(0, 255);
      return (v, v, v);
    }
    double hue2rgb(double p, double q, double t) {
      var tt = t;
      if (tt < 0.0) tt += 1.0;
      if (tt > 1.0) tt -= 1.0;
      if (tt < 1.0 / 6.0) return p + (q - p) * 6.0 * tt;
      if (tt < 1.0 / 2.0) return q;
      if (tt < 2.0 / 3.0) return p + (q - p) * (2.0 / 3.0 - tt) * 6.0;
      return p;
    }

    final q = l < 0.5 ? l * (1.0 + s) : l + s - l * s;
    final p = 2.0 * l - q;
    return (
      (hue2rgb(p, q, h + 1.0 / 3.0) * 255.0).round().clamp(0, 255),
      (hue2rgb(p, q, h) * 255.0).round().clamp(0, 255),
      (hue2rgb(p, q, h - 1.0 / 3.0) * 255.0).round().clamp(0, 255),
    );
  }

  String _lastSeed = '';
  int _assembleStep = 18;
  String _lastSixelKey = '';
  String _lastSixelData = '';

  /// Projects [src] onto an oscillating 3D Y-axis rotating glass/metallic slab.
  /// Pixels outside the rotating slab remain `(0, 0, 0)` for borderless transparency.
  CoverBitmap projectSlab3d({
    required CoverBitmap src,
    required int outW,
    required int outH,
    required int frameTick,
    required double energy,
    required CliPalette pal,
    required bool isNoCensure,
  }) {
    final w = outW.clamp(8, 480);
    final h = outH.clamp(8, 480);
    final isSmall = w < 28;
    final angle = isSmall
        ? sin(frameTick * 0.055) * 0.58
        : sin(frameTick * 0.065) * 0.92;
    final cosA = cos(angle).abs().clamp(isSmall ? 0.55 : 0.18, 1.0);
    final sinA = sin(angle);

    final frontHalfW = (isSmall ? 0.84 : 0.72) * cosA;
    final spineW = 0.11 * sinA.abs();
    final isRightSpine = sinA >= 0;

    final frontLeft = isRightSpine
        ? -(frontHalfW + spineW * 0.5)
        : -(frontHalfW - spineW * 0.5);
    final frontRight = frontLeft + frontHalfW * 2.0;
    final spineLeft = isRightSpine ? frontRight : frontLeft - spineW;
    final spineRight = isRightSpine ? frontRight + spineW : frontLeft;

    final out = Uint8List(w * h * 3);
    for (var y = 0; y < h; y++) {
      final py = (y / max(1, h - 1)) * 2.0 - 1.0; // -1..1
      for (var x = 0; x < w; x++) {
        final px = (x / max(1, w - 1)) * 2.0 - 1.0; // -1..1
        final di = (y * w + x) * 3;

        if (px >= frontLeft && px <= frontRight) {
          final u = ((px - frontLeft) / max(0.001, frontRight - frontLeft)) * 2.0 - 1.0;
          final z = u * sinA;
          final perspY = (0.86 / (1.0 - z * 0.20)).clamp(0.58, 1.08);
          if (py.abs() <= perspY) {
            final tx = ((u + 1.0) * 0.5).clamp(0.0, 0.9999);
            final ty = ((py / perspY + 1.0) * 0.5).clamp(0.0, 0.9999);
            final sample = src.sampleNormalized(tx, ty);
            final shade = (0.78 + 0.22 * cosA - 0.12 * u * sinA).clamp(0.48, 1.08);
            final glassRim = (u.abs() > 0.95 || (py / perspY).abs() > 0.95) ? 24.0 : 0.0;
            final sheenDist = (tx + ty * 0.7 - ((frameTick * 0.05) % 2.2 - 0.1)).abs();
            final sheen = sheenDist < 0.10 ? (1.0 - sheenDist / 0.10) * 36.0 : 0.0;
            out[di] = (sample.r * shade + glassRim + sheen).round().clamp(6, 255);
            out[di + 1] = (sample.g * shade + glassRim * (isNoCensure ? 0.3 : 1.0) + sheen)
                .round()
                .clamp(6, 255);
            out[di + 2] = (sample.b * shade + glassRim * (isNoCensure ? 0.5 : 1.1) + sheen)
                .round()
                .clamp(6, 255);
            continue;
          }
        }

        if (spineW > 0.008 && px >= spineLeft && px <= spineRight) {
          final edgeZ = (isRightSpine ? 1.0 : -1.0) * sinA;
          final perspSpineY = (0.86 / (1.0 - edgeZ * 0.20)).clamp(0.58, 1.08);
          if (py.abs() <= perspSpineY) {
            final sv = ((py / perspSpineY + 1.0) * 0.5).clamp(0.0, 1.0);
            final bevel = ((px - spineLeft) / max(0.001, spineRight - spineLeft));
            final groove = ((sv - 0.5).abs() < 0.03) ? 1.35 : 0.95;
            final baseR = isNoCensure ? 215 : ((pal.pr * 0.55 + src.avgR * 0.45));
            final baseG = isNoCensure ? 58 : ((pal.pg * 0.55 + src.avgG * 0.45));
            final baseB = isNoCensure ? 88 : ((pal.pb * 0.55 + src.avgB * 0.45));
            final sideLight = (0.38 + 0.48 * bevel) * groove;
            out[di] = (baseR * sideLight).round().clamp(16, 255);
            out[di + 1] = (baseG * sideLight).round().clamp(14, 255);
            out[di + 2] = (baseB * sideLight).round().clamp(20, 255);
            continue;
          }
        }
      }
    }
    return CoverBitmap(w, h, out);
  }

  CoverBitmap _applyHoloBitmapFx(
    CoverBitmap src,
    int frameTick,
    double energy,
    CliPalette pal,
    bool isNoCensure,
  ) {
    final w = src.width;
    final h = src.height;
    final out = Uint8List.fromList(src.rgb);
    final sheenPos = ((frameTick * 0.065) % 2.4) - 0.2;
    final scanPos = (frameTick * 0.045) % 1.0;

    for (var y = 0; y < h; y++) {
      final ny = y / max(1, h - 1);
      final isScan = isNoCensure && (ny - scanPos).abs() < 0.05;
      for (var x = 0; x < w; x++) {
        final nx = x / max(1, w - 1);
        final dist = ((nx + ny * 0.8) - sheenPos).abs();
        if (dist < 0.14 || isScan) {
          final di = (y * w + x) * 3;
          var r = out[di].toDouble();
          var g = out[di + 1].toDouble();
          var b = out[di + 2].toDouble();
          if (dist < 0.14) {
            final boost = (1.0 - dist / 0.14) * (54.0 + 32.0 * energy);
            r += boost * 0.85 + pal.pr * 0.16;
            g += boost * 0.90 + pal.pg * 0.16;
            b += boost + pal.pb * 0.20;
          }
          if (isScan) {
            r = r * 0.68 + 105;
            g = g * 0.38;
            b = b * 0.48 + 24;
          }
          out[di] = r.round().clamp(0, 255);
          out[di + 1] = g.round().clamp(0, 255);
          out[di + 2] = b.round().clamp(0, 255);
        }
      }
    }
    return CoverBitmap(w, h, out);
  }

  /// Pure-Dart 216-color (6x6x6) RLE Sixel encoder with 2x2 Bayer dithering
  /// and optional transparency for borderless 3D slabs (`P2=1`).
  static String encodeSixel(CoverBitmap bmp, {bool transparentBlack = false}) {
    final w = bmp.width;
    final h = bmp.height;
    final quantized = Uint8List(w * h);
    final used = Uint8List(216);
    const bayer = [0, 2, 3, 1];

    for (var y = 0; y < h; y++) {
      final rowOff = y * w;
      final bayerRow = (y & 1) << 1;
      for (var x = 0; x < w; x++) {
        final idx = rowOff + x;
        final base = idx * 3;
        final r = bmp.rgb[base];
        final g = bmp.rgb[base + 1];
        final b = bmp.rgb[base + 2];
        if (transparentBlack && r == 0 && g == 0 && b == 0) {
          quantized[idx] = 255;
          continue;
        }
        final dither = (bayer[bayerRow | (x & 1)] - 1.5) * 14.0;
        final r6 =
            (((r + dither).clamp(0.0, 255.0) * 5.0 + 127.5) ~/ 255.0)
                .clamp(0, 5);
        final g6 =
            (((g + dither).clamp(0.0, 255.0) * 5.0 + 127.5) ~/ 255.0)
                .clamp(0, 5);
        final b6 =
            (((b + dither).clamp(0.0, 255.0) * 5.0 + 127.5) ~/ 255.0)
                .clamp(0, 5);
        final ci = r6 * 36 + g6 * 6 + b6;
        quantized[idx] = ci;
        used[ci] = 1;
      }
    }

    final p2 = transparentBlack ? 1 : 0;
    final sb = StringBuffer('\x1BP0;$p2;0q"1;1;$w;$h');
    for (var ci = 0; ci < 216; ci++) {
      if (used[ci] == 0) continue;
      final rPct = (ci ~/ 36) * 20;
      final gPct = ((ci ~/ 6) % 6) * 20;
      final bPct = (ci % 6) * 20;
      sb.write('#$ci;2;$rPct;$gPct;$bPct');
    }

    final rowColors = Uint8List(216);
    final sixels = Uint8List(w);

    for (var bandY = 0; bandY < h; bandY += 6) {
      rowColors.fillRange(0, 216, 0);
      final bandRows = min(6, h - bandY);
      for (var dy = 0; dy < bandRows; dy++) {
        final rowOffset = (bandY + dy) * w;
        for (var x = 0; x < w; x++) {
          final ci = quantized[rowOffset + x];
          if (ci < 216) rowColors[ci] = 1;
        }
      }

      var firstColor = true;
      for (var ci = 0; ci < 216; ci++) {
        if (rowColors[ci] == 0) continue;
        var lastActive = -1;
        for (var x = 0; x < w; x++) {
          var mask = 0;
          for (var dy = 0; dy < bandRows; dy++) {
            if (quantized[(bandY + dy) * w + x] == ci) {
              mask |= (1 << dy);
            }
          }
          sixels[x] = mask;
          if (mask != 0) lastActive = x;
        }
        if (lastActive < 0) continue;

        if (!firstColor) sb.write(r'$');
        firstColor = false;
        sb.write('#$ci');

        var x = 0;
        while (x <= lastActive) {
          final val = sixels[x];
          var run = 1;
          while (x + run <= lastActive && sixels[x + run] == val && run < 255) {
            run++;
          }
          final ch = String.fromCharCode(63 + val);
          if (run > 3) {
            sb.write('!$run$ch');
          } else {
            for (var k = 0; k < run; k++) {
              sb.write(ch);
            }
          }
          x += run;
        }
      }
      if (bandY + 6 < h) sb.write('-');
    }

    sb.write('\x1B\\');
    return sb.toString();
  }

  /// Pure-Dart chunked Kitty Graphics Protocol RGB24 encoder.
  /// Supports optional zlib compression (`o=z`) + in-place image ID (`i=`)
  /// for flicker-free 60 FPS updates on Kitty, Ghostty, and WezTerm.
  static String encodeKittyRgb(
    CoverBitmap bmp, {
    required int cols,
    required int rows,
    bool compress = false,
    int? imageId,
  }) {
    final payloadBytes = compress ? zlib.encode(bmp.rgb) : bmp.rgb;
    final b64 = base64Encode(payloadBytes);
    final sb = StringBuffer();
    const chunkSize = 4096;
    final extraFlags =
        '${imageId != null ? ',i=$imageId' : ''}${compress ? ',o=z' : ''}';
    for (var i = 0; i < b64.length; i += chunkSize) {
      final end = min(b64.length, i + chunkSize);
      final more = end < b64.length ? 1 : 0;
      final chunk = b64.substring(i, end);
      if (i == 0) {
        sb.write(
          '\x1B_Ga=T,f=24,s=${bmp.width},v=${bmp.height},c=$cols,r=$rows,q=2$extraFlags,m=$more;$chunk\x1B\\',
        );
      } else {
        sb.write('\x1B_Gm=$more;$chunk\x1B\\');
      }
    }
    return sb.toString();
  }

  List<String> renderCoverStage({
    required CoverBitmap bitmap,
    required CoverRenderStyle style,
    required CoverMotionFx fx,
    required CliPalette pal,
    required int cols,
    required int rows,
    required int frameTick,
    required double energy,
    required String trackSeed,
    bool isNoCensure = false,
  }) {
    return renderCoverStageWithGraphics(
      bitmap: bitmap,
      style: style,
      fx: fx,
      pal: pal,
      cols: cols,
      rows: rows,
      frameTick: frameTick,
      energy: energy,
      trackSeed: trackSeed,
      isNoCensure: isNoCensure,
    ).lines;
  }

  ({List<String> lines, String? graphicsOverlay}) renderCoverStageWithGraphics({
    required CoverBitmap bitmap,
    required CoverRenderStyle style,
    required CoverMotionFx fx,
    required CliPalette pal,
    required int cols,
    required int rows,
    required int frameTick,
    required double energy,
    required String trackSeed,
    bool isNoCensure = false,
    int overlayRow = 1,
    int overlayCol = 1,
  }) {
    final w = cols.clamp(4, 140);
    final h = rows.clamp(2, 60);

    if (trackSeed != _lastSeed) {
      _lastSeed = trackSeed;
      _assembleStep = 0;
    } else if (_assembleStep < 18) {
      _assembleStep++;
    }

    final useHaloFrame = fx == CoverMotionFx.audioHalo && w >= 14 && h >= 7;
    final useSimpleFrame =
        !useHaloFrame && fx != CoverMotionFx.slab3d && w >= 8 && h >= 4;
    final framed = useHaloFrame || useSimpleFrame;
    final innerCols = framed ? w - 2 : w;
    final innerRows = framed ? h - 2 : h;

    List<String> inner;
    String? overlay;

    // Resolve unsupported graphics protocols cleanly so HD Kitty NEVER renders
    // a blank black box on Windows Terminal, VS Code, or legacy conhost!
    var effectiveStyle = style;
    if (effectiveStyle == CoverRenderStyle.hdKitty &&
        !CliConsole.supportsKittyGraphics) {
      effectiveStyle = CliConsole.supportsSixelGraphics
          ? CoverRenderStyle.hdSixel
          : CoverRenderStyle.pixelHd;
    } else if (effectiveStyle == CoverRenderStyle.hdSixel &&
        !CliConsole.supportsSixelGraphics) {
      effectiveStyle = CoverRenderStyle.pixelHd;
    }

    if (effectiveStyle.isGraphicsProtocol && CliConsole.ansi) {
      inner = [for (var r = 0; r < innerRows; r++) ' ' * innerCols];
      final cellW = CliConsole.cellPixelWidth;
      final cellH = CliConsole.cellPixelHeight;
      final rawSide = min(innerCols * cellW, innerRows * cellH);
      final sixelSide = ((rawSide ~/ 6) * 6).clamp(48, 480);
      final pxW = effectiveStyle == CoverRenderStyle.hdSixel
          ? sixelSide
          : (innerCols * cellW).clamp(48, 480);
      final pxH = effectiveStyle == CoverRenderStyle.hdSixel
          ? sixelSide
          : (innerRows * cellH).clamp(48, 480);
      final usedCols = effectiveStyle == CoverRenderStyle.hdSixel
          ? (pxW / cellW).ceil().clamp(1, innerCols)
          : innerCols;
      final usedRows = effectiveStyle == CoverRenderStyle.hdSixel
          ? (pxH / cellH).ceil().clamp(1, innerRows)
          : innerRows;
      final padCols = effectiveStyle == CoverRenderStyle.hdSixel
          ? max(0, (innerCols - usedCols) ~/ 2)
          : 0;
      final padRows = effectiveStyle == CoverRenderStyle.hdSixel
          ? max(0, (innerRows - usedRows) ~/ 2)
          : 0;

      final targetRow = (framed ? overlayRow + 1 : overlayRow) + padRows;
      final targetCol = (framed ? overlayCol + 1 : overlayCol) + padCols;

      if (effectiveStyle == CoverRenderStyle.hdSixel) {
        final animStep =
            (fx == CoverMotionFx.slab3d || fx == CoverMotionFx.holoGlass)
                ? (frameTick ~/ 2)
                : 0;
        final mid = bitmap.sample(bitmap.width ~/ 2, bitmap.height ~/ 2);
        final sixelKey =
            '$trackSeed|${bitmap.width}x${bitmap.height}|${bitmap.avgR}_${bitmap.avgG}_${bitmap.avgB}|${mid.r}_${mid.g}_${mid.b}|$pxW|$pxH|${fx.name}|$isNoCensure|$animStep';
        if (sixelKey != _lastSixelKey) {
          var hdBmp = fx == CoverMotionFx.slab3d
              ? projectSlab3d(
                  src: bitmap,
                  outW: pxW,
                  outH: pxH,
                  frameTick: animStep * 2,
                  energy: energy.clamp(0.0, 1.0),
                  pal: pal,
                  isNoCensure: isNoCensure,
                )
              : bitmap.resize(pxW, pxH);
          if (fx == CoverMotionFx.holoGlass) {
            hdBmp = _applyHoloBitmapFx(
              hdBmp,
              animStep * 2,
              energy.clamp(0.0, 1.0),
              pal,
              isNoCensure,
            );
          }
          _lastSixelData = encodeSixel(
            hdBmp,
            transparentBlack: fx == CoverMotionFx.slab3d,
          );
          _lastSixelKey = sixelKey;
        }
        overlay = '\x1B[$targetRow;${targetCol}H$_lastSixelData';
      } else {
        var hdBmp = fx == CoverMotionFx.slab3d
            ? projectSlab3d(
                src: bitmap,
                outW: pxW,
                outH: pxH,
                frameTick: frameTick,
                energy: energy.clamp(0.0, 1.0),
                pal: pal,
                isNoCensure: isNoCensure,
              )
            : bitmap.resize(pxW, pxH);
        if (fx == CoverMotionFx.holoGlass) {
          hdBmp = _applyHoloBitmapFx(
            hdBmp,
            frameTick,
            energy.clamp(0.0, 1.0),
            pal,
            isNoCensure,
          );
        }
        final encoded = encodeKittyRgb(
          hdBmp,
          cols: innerCols,
          rows: innerRows,
          compress: true,
          imageId: 41,
        );
        overlay = '\x1B[$targetRow;${targetCol}H$encoded';
      }
    } else {
      final effectiveBmp = fx == CoverMotionFx.slab3d
          ? projectSlab3d(
              src: bitmap,
              outW: effectiveStyle == CoverRenderStyle.neonBraille ? innerCols * 2 : innerCols,
              outH: effectiveStyle == CoverRenderStyle.neonBraille ? innerRows * 4 : innerRows * 2,
              frameTick: frameTick,
              energy: energy.clamp(0.0, 1.0),
              pal: pal,
              isNoCensure: isNoCensure,
            )
          : bitmap;
      final effectiveFx = fx == CoverMotionFx.slab3d ? CoverMotionFx.cleanStudio : fx;
      inner = _renderInner(
        bitmap: effectiveBmp,
        style: effectiveStyle.isGraphicsProtocol ? CoverRenderStyle.pixelHd : effectiveStyle,
        fx: effectiveFx,
        pal: pal,
        cols: innerCols,
        rows: innerRows,
        frameTick: frameTick,
        energy: energy.clamp(0.0, 1.0),
        isNoCensure: isNoCensure,
        transparentBlack: fx == CoverMotionFx.slab3d,
      );
    }

    if (!framed) {
      return (
        lines: [
          for (var i = 0; i < h; i++)
            CliConsole.fitVisible(i < inner.length ? inner[i] : '', w),
        ],
        graphicsOverlay: overlay,
      );
    }

    if (useHaloFrame) {
      return (
        lines: _wrapWithAudioHalo(
          inner: inner,
          bitmap: bitmap,
          pal: pal,
          w: w,
          h: h,
          frameTick: frameTick,
          energy: energy.clamp(0.0, 1.0),
          isNoCensure: isNoCensure,
        ),
        graphicsOverlay: overlay,
      );
    }

    final borderR = isNoCensure
        ? 255
        : ((bitmap.avgR * 0.55 + pal.pr * 0.45).round()).clamp(70, 255);
    final borderG = isNoCensure
        ? 77
        : ((bitmap.avgG * 0.55 + pal.pg * 0.45).round()).clamp(70, 255);
    final borderB = isNoCensure
        ? 109
        : ((bitmap.avgB * 0.55 + pal.pb * 0.45).round()).clamp(80, 255);

    String bdr(String s) => CliConsole.rgb(borderR, borderG, borderB, s);
    return (
      lines: [
        CliConsole.fitVisible('${bdr('╭')}${bdr('─' * innerCols)}${bdr('╮')}', w),
        for (var r = 0; r < innerRows; r++)
          CliConsole.fitVisible(
            '${bdr('│')}${CliConsole.fitVisible(inner[r], innerCols)}${bdr('│')}',
            w,
          ),
        CliConsole.fitVisible('${bdr('╰')}${bdr('─' * innerCols)}${bdr('╯')}', w),
      ],
      graphicsOverlay: overlay,
    );
  }

  /// Renders original artistic left/right flanks for Zen Stage (`H`).
  List<String> renderZenBackdropFlank({
    required ZenBackdrop backdrop,
    required bool isLeft,
    required int cols,
    required int rows,
    required int frameTick,
    required double energy,
    required CliPalette pal,
    required bool isNoCensure,
  }) {
    final w = cols.clamp(4, 60);
    final h = rows.clamp(3, 40);
    if (backdrop == ZenBackdrop.none) {
      return [for (var r = 0; r < h; r++) ' ' * w];
    }

    final rPri = isNoCensure ? 255 : pal.pr;
    final gPri = isNoCensure ? 68 : pal.pg;
    final bPri = isNoCensure ? 105 : pal.pb;
    final rSec = isNoCensure ? 255 : pal.sr;
    final gSec = isNoCensure ? 150 : pal.sg;
    final bSec = isNoCensure ? 120 : pal.sb;

    final out = <String>[];
    final midY = (h - 1) / 2.0;

    for (var row = 0; row < h; row++) {
      final dy = (row - midY) / max(1.0, midY);
      final sb = StringBuffer();
      for (var col = 0; col < w; col++) {
        final dist = isLeft ? (w - 1 - col) / max(1, w - 1) : col / max(1, w - 1);
        var ch = ' ';
        var bright = 0.0;

        if (backdrop == ZenBackdrop.prismWings) {
          final wave = sin(frameTick * 0.14 - dist * 5.2 + dy.abs() * 1.6);
          final arc = (dy.abs() * 0.78 - dist * 0.82).abs();
          if (arc < 0.14 && wave > -0.25) {
            ch = isLeft ? (dy < 0 ? '╱' : '╲') : (dy < 0 ? '╲' : '╱');
            bright = (1.0 - dist * 0.65) * (0.55 + 0.45 * energy);
          } else if ((row == (h ~/ 2)) && dist < 0.72 * (0.4 + 0.6 * energy)) {
            ch = dist < 0.25 ? '━' : (dist < 0.5 ? '─' : '·');
            bright = 1.0 - dist;
          } else if (wave > 0.72 && dist < 0.85) {
            ch = '✦';
            bright = 0.8 * energy;
          }
        } else if (backdrop == ZenBackdrop.synthHorizon) {
          final raySlope = (dy * 0.9 - (dist - 0.1) * (dy >= 0 ? 0.8 : -0.8)).abs();
          final horizonRow = (h * 0.62).round();
          if (row == horizonRow) {
            ch = '─';
            bright = (1.0 - dist * 0.5) * (0.5 + 0.5 * energy);
          } else if (row > horizonRow && (col % 4 == 0 || row % 2 == 0)) {
            ch = row % 2 == 0 ? '·' : (isLeft ? '╱' : '╲');
            bright = (0.4 + 0.6 * energy) * (1.0 - dist * 0.7);
          } else if (raySlope < 0.12 && dist < 0.9) {
            ch = '·';
            bright = 0.55 + 0.45 * energy;
          }
        } else if (backdrop == ZenBackdrop.vinylPulse) {
          final pulse = 0.45 + 0.55 * energy;
          final rNorm = sqrt(dist * dist * 1.4 + dy * dy);
          final ring = (rNorm * 3.8 - frameTick * 0.12) % 1.0;
          if (ring < 0.20 && rNorm < 1.15) {
            ch = isLeft
                ? (dy.abs() < 0.35 ? '┃' : (dy < 0 ? '╭' : '╰'))
                : (dy.abs() < 0.35 ? '┃' : (dy < 0 ? '╮' : '╯'));
            bright = ((1.0 - rNorm * 0.65) * pulse).clamp(0.2, 1.0);
          }
        }

        if (ch == ' ' || !CliConsole.ansi) {
          sb.write(ch);
        } else {
          final mix = dist.clamp(0.0, 1.0);
          final rr = ((rPri * (1 - mix) + rSec * mix) * bright.clamp(0.3, 1.0))
              .round()
              .clamp(40, 255);
          final gg = ((gPri * (1 - mix) + gSec * mix) * bright.clamp(0.3, 1.0))
              .round()
              .clamp(35, 255);
          final bb = ((bPri * (1 - mix) + bSec * mix) * bright.clamp(0.3, 1.0))
              .round()
              .clamp(45, 255);
          sb.write(CliConsole.rgb(rr, gg, bb, ch));
        }
      }
      out.add(CliConsole.fitVisible(sb.toString(), w));
    }
    return out;
  }

  List<String> _wrapWithAudioHalo({
    required List<String> inner,
    required CoverBitmap bitmap,
    required CliPalette pal,
    required int w,
    required int h,
    required int frameTick,
    required double energy,
    required bool isNoCensure,
  }) {
    final innerCols = w - 2;
    final innerRows = h - 2;
    final t = frameTick * 0.22;

    String haloGlyphColor(double ratio, String glyph) {
      final r1 = isNoCensure ? 255 : bitmap.avgR;
      final g1 = isNoCensure ? 62 : bitmap.avgG;
      final b1 = isNoCensure ? 105 : bitmap.avgB;
      final r2 = isNoCensure ? 255 : pal.ar;
      final g2 = isNoCensure ? 155 : pal.ag;
      final b2 = isNoCensure ? 110 : pal.ab;
      final r = (r1 * (1 - ratio) + r2 * ratio).round().clamp(50, 255);
      final g = (g1 * (1 - ratio) + g2 * ratio).round().clamp(40, 255);
      final b = (b1 * (1 - ratio) + b2 * ratio).round().clamp(55, 255);
      return CliConsole.rgb(r, g, b, glyph);
    }

    final topBuf = StringBuffer(haloGlyphColor(0.2, '╭'));
    final botBuf = StringBuffer(haloGlyphColor(0.2, '╰'));
    for (var x = 0; x < innerCols; x++) {
      final norm = innerCols > 1 ? x / (innerCols - 1) : 0.5;
      final waveT = (0.5 + 0.5 * sin(t + norm * 6.28)) * (0.28 + 0.72 * energy);
      final waveB =
          (0.5 + 0.5 * cos(t * 1.15 - norm * 5.8)) * (0.28 + 0.72 * energy);
      final idxT = (waveT * 7).round().clamp(0, 7);
      final idxB = (waveB * 7).round().clamp(0, 7);
      topBuf.write(haloGlyphColor(norm, _haloBars[idxT]));
      botBuf.write(haloGlyphColor(1.0 - norm, _haloBars[idxB]));
    }
    topBuf.write(haloGlyphColor(0.8, '╮'));
    botBuf.write(haloGlyphColor(0.8, '╯'));

    final out = <String>[CliConsole.fitVisible(topBuf.toString(), w)];
    for (var r = 0; r < innerRows; r++) {
      final norm = innerRows > 1 ? r / (innerRows - 1) : 0.5;
      final sideL = (0.5 + 0.5 * sin(t * 1.3 + r * 0.9)) * (0.3 + 0.7 * energy);
      final sideR = (0.5 + 0.5 * cos(t * 1.3 - r * 0.9)) * (0.3 + 0.7 * energy);
      final glyphL = sideL > 0.72
          ? '█'
          : (sideL > 0.45 ? '▌' : (sideL > 0.22 ? '▏' : '│'));
      final glyphR = sideR > 0.72
          ? '█'
          : (sideR > 0.45 ? '▐' : (sideR > 0.22 ? '▕' : '│'));
      final leftEdge = haloGlyphColor(norm, glyphL);
      final rightEdge = haloGlyphColor(1.0 - norm, glyphR);
      out.add(
        CliConsole.fitVisible(
          '$leftEdge${CliConsole.fitVisible(inner[r], innerCols)}$rightEdge',
          w,
        ),
      );
    }
    out.add(CliConsole.fitVisible(botBuf.toString(), w));
    return out;
  }

  List<String> _renderInner({
    required CoverBitmap bitmap,
    required CoverRenderStyle style,
    required CoverMotionFx fx,
    required CliPalette pal,
    required int cols,
    required int rows,
    required int frameTick,
    required double energy,
    required bool isNoCensure,
    bool transparentBlack = false,
  }) {
    final targetAspect = cols / (rows * CliConsole.cellAspect);
    if (!CliConsole.ansi) {
      return _renderAsciiNoAnsi(bitmap, cols, rows, targetAspect);
    }

    return switch (style) {
      CoverRenderStyle.pixelHd => _renderPixelHd(
          bitmap: bitmap,
          fx: fx,
          pal: pal,
          cols: cols,
          rows: rows,
          targetAspect: targetAspect,
          frameTick: frameTick,
          energy: energy,
          isNoCensure: isNoCensure,
          transparentBlack: transparentBlack,
        ),
      CoverRenderStyle.neonBraille => _renderNeonBraille(
          bitmap: bitmap,
          fx: fx,
          pal: pal,
          cols: cols,
          rows: rows,
          targetAspect: targetAspect,
          frameTick: frameTick,
          energy: energy,
          isNoCensure: isNoCensure,
        ),
      CoverRenderStyle.colorAscii => _renderColorAscii(
          bitmap: bitmap,
          fx: fx,
          pal: pal,
          cols: cols,
          rows: rows,
          targetAspect: targetAspect,
          frameTick: frameTick,
          energy: energy,
          isNoCensure: isNoCensure,
          transparentBlack: transparentBlack,
        ),
      CoverRenderStyle.hdSixel || CoverRenderStyle.hdKitty => _renderPixelHd(
          bitmap: bitmap,
          fx: fx,
          pal: pal,
          cols: cols,
          rows: rows,
          targetAspect: targetAspect,
          frameTick: frameTick,
          energy: energy,
          isNoCensure: isNoCensure,
          transparentBlack: transparentBlack,
        ),
    };
  }

  ({int r, int g, int b, bool hidden, bool shardEdge}) _sampleFx({
    required CoverBitmap bitmap,
    required CoverMotionFx fx,
    required CliPalette pal,
    required double nx,
    required double ny,
    required double targetAspect,
    required int tileX,
    required int tileY,
    required int frameTick,
    required double energy,
    required bool isNoCensure,
  }) {
    if (fx == CoverMotionFx.prismAssemble && _assembleStep < 18) {
      final hash = ((tileX * 73856093) ^ (tileY * 19349663) ^ 0x5A17) & 15;
      final threshold = (_assembleStep * 16) ~/ 18;
      if (hash > threshold) {
        return (r: 14, g: 18, b: 28, hidden: true, shardEdge: hash == threshold + 1);
      }
    }

    var sx = nx;
    final sy = ny;
    if (fx == CoverMotionFx.holoGlass) {
      final wave = sin(frameTick * 0.14 + ny * 4.4) * 0.032 * (0.35 + energy);
      sx = (nx + wave).clamp(0.0, 0.999);
    }

    final raw = bitmap.sampleCoverCrop(sx, sy, targetAspect);
    var r = raw.r.toDouble();
    var g = raw.g.toDouble();
    var b = raw.b.toDouble();

    if (fx == CoverMotionFx.holoGlass) {
      final sheenPos = ((frameTick * 0.065) % 2.4) - 0.2;
      final distSheen = ((nx + ny * 0.8) - sheenPos).abs();
      if (distSheen < 0.15) {
        final boost = (1.0 - distSheen / 0.15) * (58.0 + 36.0 * energy);
        r += boost * 0.85 + pal.pr * 0.18;
        g += boost * 0.90 + pal.pg * 0.18;
        b += boost + pal.pb * 0.22;
      }
      if (isNoCensure) {
        final scanPos = (frameTick * 0.045) % 1.0;
        if ((ny - scanPos).abs() < 0.065) {
          r = r * 0.65 + 110;
          g = g * 0.35;
          b = b * 0.45 + 24;
        }
      }
    } else if (fx == CoverMotionFx.audioHalo) {
      final edgeDist = max((nx - 0.5).abs(), (ny - 0.5).abs()) * 2.0;
      if (edgeDist > 0.65) {
        final pulse = (edgeDist - 0.65) * energy * 55.0;
        r += (isNoCensure ? 255 : pal.ar) * (pulse / 255.0);
        g += (isNoCensure ? 64 : pal.ag) * (pulse / 255.0);
        b += (isNoCensure ? 102 : pal.ab) * (pulse / 255.0);
      }
    }

    return (
      r: r.round().clamp(0, 255),
      g: g.round().clamp(0, 255),
      b: b.round().clamp(0, 255),
      hidden: false,
      shardEdge: false,
    );
  }

  List<String> _renderPixelHd({
    required CoverBitmap bitmap,
    required CoverMotionFx fx,
    required CliPalette pal,
    required int cols,
    required int rows,
    required double targetAspect,
    required int frameTick,
    required double energy,
    required bool isNoCensure,
    bool transparentBlack = false,
  }) {
    final out = <String>[];
    final totalPxH = rows * 2;
    for (var row = 0; row < rows; row++) {
      final nyTop = (row * 2 + 0.5) / totalPxH;
      final nyBot = (row * 2 + 1.5) / totalPxH;
      final sb = StringBuffer();
      int? prevTr, prevTg, prevTb, prevBr, prevBg, prevBb;

      for (var col = 0; col < cols; col++) {
        final nx = (col + 0.5) / cols;
        final top = _sampleFx(
          bitmap: bitmap,
          fx: fx,
          pal: pal,
          nx: nx,
          ny: nyTop,
          targetAspect: targetAspect,
          tileX: col ~/ 2,
          tileY: row,
          frameTick: frameTick,
          energy: energy,
          isNoCensure: isNoCensure,
        );
        final bot = _sampleFx(
          bitmap: bitmap,
          fx: fx,
          pal: pal,
          nx: nx,
          ny: nyBot,
          targetAspect: targetAspect,
          tileX: col ~/ 2,
          tileY: row,
          frameTick: frameTick,
          energy: energy,
          isNoCensure: isNoCensure,
        );

        final topTrans = transparentBlack &&
            !top.hidden &&
            !top.shardEdge &&
            top.r == 0 &&
            top.g == 0 &&
            top.b == 0;
        final botTrans = transparentBlack &&
            !bot.hidden &&
            !bot.shardEdge &&
            bot.r == 0 &&
            bot.g == 0 &&
            bot.b == 0;

        if ((top.hidden && bot.hidden) || (topTrans && botTrans)) {
          if (prevTr != null || prevBr != null) {
            sb.write('\x1B[0m');
            prevTr = prevTg = prevTb = prevBr = prevBg = prevBb = null;
          }
          sb.write(' ');
          continue;
        }

        final tr = top.shardEdge ? pal.pr : top.r;
        final tg = top.shardEdge ? pal.pg : top.g;
        final tb = top.shardEdge ? pal.pb : top.b;
        final br = bot.shardEdge ? pal.sr : bot.r;
        final bg = bot.shardEdge ? pal.sg : bot.g;
        final bb = bot.shardEdge ? pal.sb : bot.b;

        if (!topTrans && botTrans) {
          if (prevTr != tr ||
              prevTg != tg ||
              prevTb != tb ||
              prevBr != -1) {
            sb.write('\x1B[38;2;$tr;$tg;${tb};49m');
            prevTr = tr;
            prevTg = tg;
            prevTb = tb;
            prevBr = prevBg = prevBb = -1;
          }
          sb.write('▀');
        } else if (topTrans && !botTrans) {
          if (prevTr != br ||
              prevTg != bg ||
              prevTb != bb ||
              prevBr != -1) {
            sb.write('\x1B[38;2;$br;$bg;${bb};49m');
            prevTr = br;
            prevTg = bg;
            prevTb = bb;
            prevBr = prevBg = prevBb = -1;
          }
          sb.write('▄');
        } else {
          if (tr != prevTr ||
              tg != prevTg ||
              tb != prevTb ||
              br != prevBr ||
              bg != prevBg ||
              bb != prevBb) {
            sb.write('\x1B[38;2;$tr;$tg;${tb};48;2;$br;$bg;${bb}m');
            prevTr = tr;
            prevTg = tg;
            prevTb = tb;
            prevBr = br;
            prevBg = bg;
            prevBb = bb;
          }
          sb.write('▀');
        }
      }
      if (prevTr != null || prevBr != null) {
        sb.write('\x1B[0m');
      }
      out.add(sb.toString());
    }
    return out;
  }

  List<String> _renderNeonBraille({
    required CoverBitmap bitmap,
    required CoverMotionFx fx,
    required CliPalette pal,
    required int cols,
    required int rows,
    required double targetAspect,
    required int frameTick,
    required double energy,
    required bool isNoCensure,
  }) {
    final out = <String>[];
    final subW = cols * 2;
    final subH = rows * 4;
    for (var row = 0; row < rows; row++) {
      final sb = StringBuffer();
      for (var col = 0; col < cols; col++) {
        var mask = 0;
        var sumR = 0;
        var sumG = 0;
        var sumB = 0;
        var activeDots = 0;
        for (var dy = 0; dy < 4; dy++) {
          for (var dx = 0; dx < 2; dx++) {
            final nx = (col * 2 + dx + 0.5) / subW;
            final ny = (row * 4 + dy + 0.5) / subH;
            final s = _sampleFx(
              bitmap: bitmap,
              fx: fx,
              pal: pal,
              nx: nx,
              ny: ny,
              targetAspect: targetAspect,
              tileX: col ~/ 2,
              tileY: row,
              frameTick: frameTick,
              energy: energy,
              isNoCensure: isNoCensure,
            );
            final luma = 0.299 * s.r + 0.587 * s.g + 0.114 * s.b;
            if (!s.hidden && luma > 46) {
              mask |= _brailleMatrix[dy][dx];
              sumR += s.r;
              sumG += s.g;
              sumB += s.b;
              activeDots++;
            } else if (s.shardEdge) {
              mask |= _brailleMatrix[dy][dx];
              sumR += pal.pr;
              sumG += pal.pg;
              sumB += pal.pb;
              activeDots++;
            }
          }
        }
        if (activeDots == 0) {
          sb.write(' ');
        } else {
          final r = ((sumR ~/ activeDots) * 1.15).round().clamp(50, 255);
          final g = ((sumG ~/ activeDots) * 1.15).round().clamp(50, 255);
          final b = ((sumB ~/ activeDots) * 1.15).round().clamp(60, 255);
          final glyph = String.fromCharCode(0x2800 | mask);
          sb.write('\x1B[38;2;$r;$g;${b}m$glyph');
        }
      }
      sb.write('\x1B[0m');
      out.add(sb.toString());
    }
    return out;
  }

  List<String> _renderColorAscii({
    required CoverBitmap bitmap,
    required CoverMotionFx fx,
    required CliPalette pal,
    required int cols,
    required int rows,
    required double targetAspect,
    required int frameTick,
    required double energy,
    required bool isNoCensure,
    bool transparentBlack = false,
  }) {
    final out = <String>[];
    for (var row = 0; row < rows; row++) {
      final ny = (row + 0.5) / rows;
      final sb = StringBuffer();
      for (var col = 0; col < cols; col++) {
        final nx = (col + 0.5) / cols;
        final s = _sampleFx(
          bitmap: bitmap,
          fx: fx,
          pal: pal,
          nx: nx,
          ny: ny,
          targetAspect: targetAspect,
          tileX: col ~/ 2,
          tileY: row,
          frameTick: frameTick,
          energy: energy,
          isNoCensure: isNoCensure,
        );
        if (s.hidden) {
          sb.write(s.shardEdge ? CliConsole.rgb(pal.pr, pal.pg, pal.pb, '+') : ' ');
          continue;
        }
        if (transparentBlack && s.r == 0 && s.g == 0 && s.b == 0) {
          sb.write(' ');
          continue;
        }
        final luma = (0.299 * s.r + 0.587 * s.g + 0.114 * s.b) / 255.0;
        final idx = (luma * (_asciiRamp.length - 1)).round().clamp(0, _asciiRamp.length - 1);
        final ch = _asciiRamp[idx];
        sb.write('\x1B[38;2;${s.r};${s.g};${s.b}m$ch');
      }
      sb.write('\x1B[0m');
      out.add(sb.toString());
    }
    return out;
  }

  List<String> _renderAsciiNoAnsi(
    CoverBitmap bitmap,
    int cols,
    int rows,
    double targetAspect,
  ) {
    final out = <String>[];
    for (var row = 0; row < rows; row++) {
      final ny = (row + 0.5) / rows;
      final sb = StringBuffer();
      for (var col = 0; col < cols; col++) {
        final nx = (col + 0.5) / cols;
        final s = bitmap.sampleCoverCrop(nx, ny, targetAspect);
        final luma = (0.299 * s.r + 0.587 * s.g + 0.114 * s.b) / 255.0;
        final idx = (luma * (_asciiRamp.length - 1)).round().clamp(0, _asciiRamp.length - 1);
        sb.write(_asciiRamp[idx]);
      }
      out.add(sb.toString());
    }
    return out;
  }

  List<String> renderMiniCard({
    required String title,
    required String subtitle,
    required CoverBitmap bitmap,
    required CliPalette pal,
    required int cardWidth,
    required int artRows,
    required bool selected,
    bool crimson = false,
    String? badge,
  }) {
    final w = cardWidth.clamp(12, 42);
    final innerW = w - 2;
    final rows = artRows.clamp(2, 10);

    String bdr(String s) {
      if (crimson) return pal.crimson(s, bold: selected);
      if (selected) return pal.primary(s, bold: true);
      return pal.border(s);
    }

    final artLines = _renderInner(
      bitmap: bitmap,
      style: CoverRenderStyle.pixelHd,
      fx: CoverMotionFx.cleanStudio,
      pal: pal,
      cols: innerW,
      rows: rows,
      frameTick: 0,
      energy: 0.0,
      isNoCensure: crimson,
    );

    final prefix = selected ? '▸ ' : ' ';
    final titleTxt = selected
        ? pal.bright('$prefix$title', bold: true)
        : (crimson ? pal.crimson('$prefix$title') : pal.bright('$prefix$title'));

    final subText = badge != null && badge.isNotEmpty
        ? (crimson ? pal.crimson('$badge $subtitle') : pal.accent('$badge $subtitle'))
        : pal.muted(' $subtitle');

    return [
      CliConsole.fitVisible('${bdr('╭')}${bdr('─' * innerW)}${bdr('╮')}', w),
      for (var r = 0; r < rows; r++)
        CliConsole.fitVisible(
          '${bdr('│')}${CliConsole.fitVisible(artLines[r], innerW)}${bdr('│')}',
          w,
        ),
      CliConsole.fitVisible(
        '${bdr('│')}${CliConsole.fitVisible(titleTxt, innerW)}${bdr('│')}',
        w,
      ),
      CliConsole.fitVisible(
        '${bdr('│')}${CliConsole.fitVisible(subText, innerW)}${bdr('│')}',
        w,
      ),
      CliConsole.fitVisible('${bdr('╰')}${bdr('─' * innerW)}${bdr('╯')}', w),
    ];
  }
}

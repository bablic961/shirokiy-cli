import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../terminal_cover_art.dart';

/// Compact 3x5 bitmap pixel font (Latin, digits, punctuation, and Cyrillic)
/// used for PS1 procedural cover art and the 3D CD player's mini LCD screen.
class PsxBitmapFont {
  PsxBitmapFont._();

  // Each glyph is 5 rows of 3-bit masks (MSB = leftmost pixel).
  static const Map<String, List<int>> _glyphs = {
    'A': [0x2, 0x5, 0x7, 0x5, 0x5],
    'B': [0x6, 0x5, 0x6, 0x5, 0x6],
    'C': [0x3, 0x4, 0x4, 0x4, 0x3],
    'D': [0x6, 0x5, 0x5, 0x5, 0x6],
    'E': [0x7, 0x4, 0x6, 0x4, 0x7],
    'F': [0x7, 0x4, 0x6, 0x4, 0x4],
    'G': [0x3, 0x4, 0x5, 0x5, 0x3],
    'H': [0x5, 0x5, 0x7, 0x5, 0x5],
    'I': [0x7, 0x2, 0x2, 0x2, 0x7],
    'J': [0x1, 0x1, 0x1, 0x5, 0x2],
    'K': [0x5, 0x5, 0x6, 0x5, 0x5],
    'L': [0x4, 0x4, 0x4, 0x4, 0x7],
    'M': [0x5, 0x7, 0x7, 0x5, 0x5],
    'N': [0x5, 0x7, 0x7, 0x7, 0x5],
    'O': [0x2, 0x5, 0x5, 0x5, 0x2],
    'P': [0x6, 0x5, 0x6, 0x4, 0x4],
    'Q': [0x2, 0x5, 0x5, 0x6, 0x3],
    'R': [0x6, 0x5, 0x6, 0x5, 0x5],
    'S': [0x3, 0x4, 0x2, 0x1, 0x6],
    'T': [0x7, 0x2, 0x2, 0x2, 0x2],
    'U': [0x5, 0x5, 0x5, 0x5, 0x7],
    'V': [0x5, 0x5, 0x5, 0x2, 0x2],
    'W': [0x5, 0x5, 0x7, 0x7, 0x5],
    'X': [0x5, 0x5, 0x2, 0x5, 0x5],
    'Y': [0x5, 0x5, 0x2, 0x2, 0x2],
    'Z': [0x7, 0x1, 0x2, 0x4, 0x7],
    '0': [0x7, 0x5, 0x5, 0x5, 0x7],
    '1': [0x2, 0x6, 0x2, 0x2, 0x7],
    '2': [0x6, 0x1, 0x2, 0x4, 0x7],
    '3': [0x6, 0x1, 0x6, 0x1, 0x6],
    '4': [0x5, 0x5, 0x7, 0x1, 0x1],
    '5': [0x7, 0x4, 0x6, 0x1, 0x6],
    '6': [0x3, 0x4, 0x7, 0x5, 0x7],
    '7': [0x7, 0x1, 0x2, 0x2, 0x2],
    '8': [0x7, 0x5, 0x7, 0x5, 0x7],
    '9': [0x7, 0x5, 0x7, 0x1, 0x6],
    ':': [0x0, 0x2, 0x0, 0x2, 0x0],
    '-': [0x0, 0x0, 0x7, 0x0, 0x0],
    '/': [0x1, 0x1, 0x2, 0x4, 0x4],
    '.': [0x0, 0x0, 0x0, 0x0, 0x2],
    '!': [0x2, 0x2, 0x2, 0x0, 0x2],
    '+': [0x0, 0x2, 0x7, 0x2, 0x0],
    '>': [0x4, 0x6, 0x7, 0x6, 0x4],
    '|': [0x5, 0x5, 0x5, 0x5, 0x5],
    '^': [0x2, 0x7, 0x0, 0x7, 0x0],
    ' ': [0x0, 0x0, 0x0, 0x0, 0x0],
    // Cyrillic compact 3x5 glyphs
    'А': [0x2, 0x5, 0x7, 0x5, 0x5],
    'Б': [0x7, 0x4, 0x6, 0x5, 0x6],
    'В': [0x6, 0x5, 0x6, 0x5, 0x6],
    'Г': [0x7, 0x4, 0x4, 0x4, 0x4],
    'Д': [0x3, 0x5, 0x5, 0x7, 0x5],
    'Е': [0x7, 0x4, 0x6, 0x4, 0x7],
    'Ё': [0x5, 0x7, 0x6, 0x4, 0x7],
    'Ж': [0x5, 0x7, 0x2, 0x7, 0x5],
    'З': [0x6, 0x1, 0x2, 0x1, 0x6],
    'И': [0x5, 0x5, 0x7, 0x7, 0x5],
    'Й': [0x2, 0x5, 0x7, 0x7, 0x5],
    'К': [0x5, 0x5, 0x6, 0x5, 0x5],
    'Л': [0x3, 0x5, 0x5, 0x5, 0x5],
    'М': [0x5, 0x7, 0x7, 0x5, 0x5],
    'Н': [0x5, 0x5, 0x7, 0x5, 0x5],
    'О': [0x2, 0x5, 0x5, 0x5, 0x2],
    'П': [0x7, 0x5, 0x5, 0x5, 0x5],
    'Р': [0x6, 0x5, 0x6, 0x4, 0x4],
    'С': [0x3, 0x4, 0x4, 0x4, 0x3],
    'Т': [0x7, 0x2, 0x2, 0x2, 0x2],
    'У': [0x5, 0x5, 0x3, 0x1, 0x6],
    'Ф': [0x2, 0x7, 0x7, 0x2, 0x2],
    'Х': [0x5, 0x5, 0x2, 0x5, 0x5],
    'Ц': [0x5, 0x5, 0x5, 0x7, 0x1],
    'Ч': [0x5, 0x5, 0x7, 0x1, 0x1],
    'Ш': [0x5, 0x5, 0x7, 0x7, 0x7],
    'Щ': [0x5, 0x7, 0x7, 0x7, 0x1],
    'Ъ': [0x6, 0x2, 0x3, 0x3, 0x3],
    'Ы': [0x5, 0x5, 0x7, 0x7, 0x7],
    'Ь': [0x4, 0x4, 0x6, 0x5, 0x6],
    'Э': [0x6, 0x1, 0x3, 0x1, 0x6],
    'Ю': [0x5, 0x7, 0x7, 0x5, 0x5],
    'Я': [0x3, 0x5, 0x3, 0x5, 0x5],
  };

  /// Draws crisp pixel text directly into an ARGB `Uint32List` framebuffer.
  static void drawText(
    Uint32List pixels,
    int fbW,
    int fbH,
    int startX,
    int startY,
    String text,
    int color, {
    int scale = 1,
    int? maxRight,
  }) {
    final upper = text.toUpperCase();
    final step = 4 * scale;
    final limitX = maxRight ?? fbW;
    var cursorX = startX;

    for (final rune in upper.runes) {
      if (cursorX + 3 * scale > limitX) break;
      final ch = String.fromCharCode(rune);
      final rows = _glyphs[ch] ?? _glyphs[' ']!;
      for (var gy = 0; gy < 5; gy++) {
        final bits = rows[gy];
        for (var gx = 0; gx < 3; gx++) {
          if ((bits & (1 << (2 - gx))) == 0) continue;
          for (var sy = 0; sy < scale; sy++) {
            final py = startY + gy * scale + sy;
            if (py < 0 || py >= fbH) continue;
            final rowOff = py * fbW;
            for (var sx = 0; sx < scale; sx++) {
              final px = cursorX + gx * scale + sx;
              if (px >= 0 && px < fbW && px < limitX) {
                pixels[rowOff + px] = color;
              }
            }
          }
        }
      }
      cursorX += step;
    }
  }
}

/// Low-resolution PSX-style RGBA texture quantized to 15-bit RGB555 with
/// 4x4 Bayer ordered dithering.
class PsxTexture {
  PsxTexture._({
    required this.width,
    required this.height,
    required this.pixels,
    required this.avgR,
    required this.avgG,
    required this.avgB,
    required this.accentR,
    required this.accentG,
    required this.accentB,
    required this.isProcedural,
  });

  final int width;
  final int height;
  final Uint32List pixels;
  final int avgR;
  final int avgG;
  final int avgB;
  final int accentR;
  final int accentG;
  final int accentB;
  final bool isProcedural;

  List<({int w, int h, Uint32List px})>? _mips;

  void _ensureMips() {
    if (_mips != null) return;
    final chain = <({int w, int h, Uint32List px})>[
      (w: width, h: height, px: pixels),
    ];
    var curW = width;
    var curH = height;
    var curPx = pixels;
    while (curW > 8 && curH > 8) {
      final nw = max(1, curW >> 1);
      final nh = max(1, curH >> 1);
      final next = Uint32List(nw * nh);
      for (var y = 0; y < nh; y++) {
        final sy0 = y * 2;
        final sy1 = min(curH - 1, sy0 + 1);
        for (var x = 0; x < nw; x++) {
          final sx0 = x * 2;
          final sx1 = min(curW - 1, sx0 + 1);
          final p00 = curPx[sy0 * curW + sx0];
          final p10 = curPx[sy0 * curW + sx1];
          final p01 = curPx[sy1 * curW + sx0];
          final p11 = curPx[sy1 * curW + sx1];
          final r = (unpackR(p00) + unpackR(p10) + unpackR(p01) + unpackR(p11) + 2) >> 2;
          final g = (unpackG(p00) + unpackG(p10) + unpackG(p01) + unpackG(p11) + 2) >> 2;
          final b = (unpackB(p00) + unpackB(p10) + unpackB(p01) + unpackB(p11) + 2) >> 2;
          next[y * nw + x] = packArgb(r, g, b);
        }
      }
      chain.add((w: nw, h: nh, px: next));
      curW = nw;
      curH = nh;
      curPx = next;
    }
    _mips = chain;
  }

  /// Number of prefiltered mipmap levels available for anti-aliased minification.
  int get mipLevelCount {
    _ensureMips();
    return _mips!.length;
  }

  /// Classic 4x4 Bayer ordered dithering matrix (values 0..15).
  static const List<int> bayer4x4 = <int>[
    0, 8, 2, 10,
    12, 4, 14, 6,
    3, 11, 1, 9,
    15, 7, 13, 5,
  ];

  static int packArgb(int r, int g, int b, [int a = 255]) =>
      ((a & 0xFF) << 24) |
      ((r.clamp(0, 255) & 0xFF) << 16) |
      ((g.clamp(0, 255) & 0xFF) << 8) |
      (b.clamp(0, 255) & 0xFF);

  static int unpackR(int argb) => (argb >> 16) & 0xFF;
  static int unpackG(int argb) => (argb >> 8) & 0xFF;
  static int unpackB(int argb) => argb & 0xFF;
  static int unpackA(int argb) => (argb >> 24) & 0xFF;

  /// Applies subtle PSX-style 4x4 Bayer dithering and 6-bit per channel
  /// quantization (smooth enough for crisp album art while keeping retro feel).
  static int quantizePsxChannel(
    int value,
    int x,
    int y, {
    double ditherStrength = 0.35,
  }) {
    final bayer = bayer4x4[((y & 3) << 2) | (x & 3)];
    final offset = (bayer - 7.5) * 0.35 * ditherStrength;
    final adjusted = (value + offset).round().clamp(0, 255);
    return adjusted & 0xFC;
  }

  /// Nearest-neighbor texture fetch (authentic PSX point filtering).
  int sampleNearest(double u, double v) {
    final cu = u.isFinite ? u.clamp(0.0, 0.9999) : 0.0;
    final cv = v.isFinite ? v.clamp(0.0, 0.9999) : 0.0;
    final tx = (cu * width).floor().clamp(0, width - 1);
    final ty = (cv * height).floor().clamp(0, height - 1);
    return pixels[ty * width + tx];
  }

  /// Light 2x2 bilinear texture fetch to prevent spinning-CD pixel soup while
  /// preserving PSX color quantization downstream in the rasterizer.
  int sampleFiltered(double u, double v) =>
      _sampleLevelBilinear(pixels, width, height, u, v);

  /// Selects the optimal prefiltered mipmap level ONCE per triangle (avoiding
  /// per-pixel `log()` and 8-tap trilinear overhead inside rasterizer loops!).
  ({int w, int h, Uint32List px}) selectMipLevel(double texelsPerPixel) {
    _ensureMips();
    final chain = _mips!;
    if (chain.length <= 1 || !texelsPerPixel.isFinite || texelsPerPixel <= 1.35) {
      return chain[0];
    }
    final lod = (log(texelsPerPixel) / ln2).round().clamp(0, chain.length - 1);
    return chain[lod];
  }

  /// Ultra-fast integer fixed-point 2x2 bilinear fetch on a pre-selected mip level.
  static int sampleLevelBilinearFast(
    Uint32List buf,
    int w,
    int h,
    double u,
    double v,
  ) {
    final cu = u <= 0.0 ? 0.0 : (u >= 0.9999 ? 0.9999 : u);
    final cv = v <= 0.0 ? 0.0 : (v >= 0.9999 ? 0.9999 : v);
    final fx = cu * (w - 1);
    final fy = cv * (h - 1);
    final x0 = fx.toInt();
    final y0 = fy.toInt();
    final x1 = x0 + 1 < w ? x0 + 1 : x0;
    final y1 = y0 + 1 < h ? y0 + 1 : y0;
    final tx = ((fx - x0) * 256.0).toInt();
    final ty = ((fy - y0) * 256.0).toInt();
    final itx = 256 - tx;
    final ity = 256 - ty;

    final w00 = itx * ity;
    final w10 = tx * ity;
    final w01 = itx * ty;
    final w11 = tx * ty;

    final row0 = y0 * w;
    final row1 = y1 * w;
    final p00 = buf[row0 + x0];
    final p10 = buf[row0 + x1];
    final p01 = buf[row1 + x0];
    final p11 = buf[row1 + x1];

    final r = (((p00 >> 16) & 0xFF) * w00 +
            ((p10 >> 16) & 0xFF) * w10 +
            ((p01 >> 16) & 0xFF) * w01 +
            ((p11 >> 16) & 0xFF) * w11) >>
        16;
    final g = (((p00 >> 8) & 0xFF) * w00 +
            ((p10 >> 8) & 0xFF) * w10 +
            ((p01 >> 8) & 0xFF) * w01 +
            ((p11 >> 8) & 0xFF) * w11) >>
        16;
    final b = ((p00 & 0xFF) * w00 +
            (p10 & 0xFF) * w10 +
            (p01 & 0xFF) * w01 +
            (p11 & 0xFF) * w11) >>
        16;
    return 0xFF000000 | (r << 16) | (g << 8) | b;
  }

  /// Mipmap-filtered texture fetch using screen-space footprint [texelsPerPixel]
  /// (`>= 1.0` during minification) to eliminate shimmering pixel mush on small
  /// spinning CDs, vinyl center labels, and angled shelf covers while keeping
  /// full crispness up close.
  int sampleMipFiltered(double u, double v, double texelsPerPixel) {
    final mip = selectMipLevel(texelsPerPixel);
    return sampleLevelBilinearFast(mip.px, mip.w, mip.h, u, v);
  }

  static int _sampleLevelBilinear(
    Uint32List buf,
    int w,
    int h,
    double u,
    double v,
  ) {
    final cu = u.isFinite ? u.clamp(0.0, 0.9999) : 0.0;
    final cv = v.isFinite ? v.clamp(0.0, 0.9999) : 0.0;
    final fx = cu * (w - 1);
    final fy = cv * (h - 1);
    final x0 = fx.floor().clamp(0, w - 1);
    final y0 = fy.floor().clamp(0, h - 1);
    final x1 = (x0 + 1).clamp(0, w - 1);
    final y1 = (y0 + 1).clamp(0, h - 1);
    final tx = fx - x0;
    final ty = fy - y0;

    final p00 = buf[y0 * w + x0];
    final p10 = buf[y0 * w + x1];
    final p01 = buf[y1 * w + x0];
    final p11 = buf[y1 * w + x1];

    final w00 = (1.0 - tx) * (1.0 - ty);
    final w10 = tx * (1.0 - ty);
    final w01 = (1.0 - tx) * ty;
    final w11 = tx * ty;

    final r = (unpackR(p00) * w00 +
            unpackR(p10) * w10 +
            unpackR(p01) * w01 +
            unpackR(p11) * w11)
        .round();
    final g = (unpackG(p00) * w00 +
            unpackG(p10) * w10 +
            unpackG(p01) * w01 +
            unpackG(p11) * w11)
        .round();
    final b = (unpackB(p00) * w00 +
            unpackB(p10) * w10 +
            unpackB(p01) * w01 +
            unpackB(p11) * w11)
        .round();
    return packArgb(r, g, b);
  }

  /// Wraps an already-packed ARGB pixel buffer (e.g. dynamic LCD screen) as a
  /// [PsxTexture] with zero extra copy.
  factory PsxTexture.fromArgbPixels(int width, int height, Uint32List pixels) {
    return PsxTexture._(
      width: width,
      height: height,
      pixels: pixels,
      avgR: 80,
      avgG: 192,
      avgB: 144,
      accentR: 136,
      accentG: 248,
      accentB: 184,
      isProcedural: true,
    );
  }

  /// Converts a decoded [CoverBitmap] to a pixel texture.
  ///
  /// When [hd] is `false` (CD PSX mode), applies 4x4 Bayer ordered dithering
  /// and 6-bit RGB666 color depth up to `128x128`. When [hd] is `true`
  /// (Vinyl HD mode), preserves full 24-bit TrueColor RGB888 up to `256x256`
  /// with zero quantization noise so LP sleeves and vinyl center labels stay
  /// razor-sharp.
  factory PsxTexture.fromCoverBitmap(
    CoverBitmap bmp, {
    int size = 64,
    bool hd = false,
  }) {
    final dim = size.clamp(16, hd ? 256 : 128);
    final out = Uint32List(dim * dim);
    var sumR = 0;
    var sumG = 0;
    var sumB = 0;
    var bestSat = -1.0;
    var accR = bmp.avgR;
    var accG = bmp.avgG;
    var accB = bmp.avgB;

    final scaleX = bmp.width / dim;
    final scaleY = bmp.height / dim;

    for (var y = 0; y < dim; y++) {
      final sy0 = (y * scaleY).floor().clamp(0, bmp.height - 1);
      final sy1 = ((y + 1) * scaleY).ceil().clamp(sy0 + 1, bmp.height);
      for (var x = 0; x < dim; x++) {
        final sx0 = (x * scaleX).floor().clamp(0, bmp.width - 1);
        final sx1 = ((x + 1) * scaleX).ceil().clamp(sx0 + 1, bmp.width);

        var rAcc = 0;
        var gAcc = 0;
        var bAcc = 0;
        var count = 0;
        for (var sy = sy0; sy < sy1; sy++) {
          for (var sx = sx0; sx < sx1; sx++) {
            final c = bmp.sample(sx, sy);
            rAcc += c.r;
            gAcc += c.g;
            bAcc += c.b;
            count++;
          }
        }
        final inv = count > 0 ? count : 1;
        final rawR = (rAcc ~/ inv).clamp(0, 255);
        final rawG = (gAcc ~/ inv).clamp(0, 255);
        final rawB = (bAcc ~/ inv).clamp(0, 255);
        final r = hd ? rawR : quantizePsxChannel(rawR, x, y);
        final g = hd ? rawG : quantizePsxChannel(rawG, x, y);
        final b = hd ? rawB : quantizePsxChannel(rawB, x, y);

        out[y * dim + x] = packArgb(r, g, b);
        sumR += r;
        sumG += g;
        sumB += b;

        final maxC = max(r, max(g, b));
        final minC = min(r, min(g, b));
        final sat = (maxC - minC) * (maxC / 255.0);
        if (sat > bestSat && maxC > 72) {
          bestSat = sat;
          accR = r;
          accG = g;
          accB = b;
        }
      }
    }

    final total = max(1, dim * dim);
    return PsxTexture._(
      width: dim,
      height: dim,
      pixels: out,
      avgR: (sumR ~/ total).clamp(48, 240),
      avgG: (sumG ~/ total).clamp(48, 240),
      avgB: (sumB ~/ total).clamp(48, 240),
      accentR: accR.clamp(70, 248),
      accentG: accG.clamp(70, 248),
      accentB: accB.clamp(70, 248),
      isProcedural: false,
    );
  }

  /// Generates a detailed 3D album BACK cover texture with tracklist lines,
  /// album accent stripe, format badge, and classic UPC barcode (visible when
  /// rotating a held CD box or Vinyl cardboard sleeve in your hands!).
  factory PsxTexture.backCover({
    required String title,
    required String artist,
    required List<String> trackTitles,
    required int accentR,
    required int accentG,
    required int accentB,
    required bool isVinyl,
    int size = 128,
    bool hd = false,
  }) {
    final dim = size.clamp(64, hd ? 256 : 128);
    final out = Uint32List(dim * dim);
    final bgBaseR = isVinyl ? 28 : 22;
    final bgBaseG = isVinyl ? 24 : 24;
    final bgBaseB = isVinyl ? 22 : 34;

    for (var y = 0; y < dim; y++) {
      final ny = y / max(1, dim - 1);
      for (var x = 0; x < dim; x++) {
        final tint = (1.0 - ny) * 0.16;
        final rawR = (bgBaseR + accentR * tint).round().clamp(0, 255);
        final rawG = (bgBaseG + accentG * tint).round().clamp(0, 255);
        final rawB = (bgBaseB + accentB * tint).round().clamp(0, 255);
        final r = hd ? rawR : quantizePsxChannel(rawR, x, y);
        final g = hd ? rawG : quantizePsxChannel(rawG, x, y);
        final b = hd ? rawB : quantizePsxChannel(rawB, x, y);
        out[y * dim + x] = packArgb(r, g, b);
      }
    }

    // Top accent bar + crisp border
    final accCol = packArgb(accentR, accentG, accentB);
    final creamCol = packArgb(236, 232, 224);
    final dimText = packArgb(184, 190, 204);
    final barH = max<int>(4, (dim * 0.06).round());
    for (var y = 0; y < barH; y++) {
      for (var x = 0; x < dim; x++) {
        out[y * dim + x] = accCol;
      }
    }

    final textScale = dim >= 192 ? 2 : 1;
    final margin = max<int>(6, (dim * 0.07).round());
    int curY = barH + max<int>(5, (dim * 0.05).round());

    // Album header & artist
    PsxBitmapFont.drawText(
      out,
      dim,
      dim,
      margin,
      curY,
      title.trim().isEmpty ? 'SHIROKIY LP' : title.trim(),
      creamCol,
      scale: textScale,
      maxRight: dim - margin,
    );
    curY += 8 * textScale;
    PsxBitmapFont.drawText(
      out,
      dim,
      dim,
      margin,
      curY,
      artist.trim().isEmpty ? 'STUDIO EDITION' : artist.trim(),
      accCol,
      scale: textScale,
      maxRight: dim - margin,
    );
    curY += 10 * textScale;

    // Divider line
    if (curY < dim - 4) {
      for (var x = margin; x < dim - margin; x++) {
        out[curY * dim + x] = accCol;
      }
    }
    curY += 4 * textScale;

    // Tracklist rows
    final maxLines = min<int>(trackTitles.length, isVinyl ? 8 : 7);
    final lineStep = max<int>(7 * textScale, ((dim * 0.50) / max<int>(1, maxLines)).floor());
    for (var i = 0; i < maxLines && curY + 6 * textScale < dim - (dim * 0.22); i++) {
      final numStr = (i + 1).toString().padLeft(2, '0');
      final trName = trackTitles[i].trim();
      PsxBitmapFont.drawText(
        out,
        dim,
        dim,
        margin,
        curY,
        '$numStr $trName',
        dimText,
        scale: textScale,
        maxRight: dim - margin,
      );
      curY += lineStep;
    }

    // Bottom-left format stamp
    final footY = dim - max<int>(12, (dim * 0.14).round());
    PsxBitmapFont.drawText(
      out,
      dim,
      dim,
      margin,
      footY,
      isVinyl ? '33 RPM STEREO' : 'PSX DIGITAL CD',
      accCol,
      scale: textScale,
      maxRight: (dim * 0.64).round(),
    );

    // Bottom-right white UPC barcode box with deterministic bars
    final bcW = (dim * 0.26).round();
    final bcH = (dim * 0.14).round();
    final bcX0 = dim - margin - bcW;
    final bcY0 = dim - margin - bcH;
    final white = packArgb(244, 244, 240);
    final black = packArgb(18, 18, 22);
    final seed = _fnv1a32('$artist|$title');
    for (var y = bcY0; y < bcY0 + bcH && y < dim; y++) {
      for (var x = bcX0; x < bcX0 + bcW && x < dim; x++) {
        final inPad = x >= bcX0 + 2 &&
            x < bcX0 + bcW - 2 &&
            y >= bcY0 + 2 &&
            y < bcY0 + bcH - 2;
        final barBit = (((seed >> ((x - bcX0) % 24)) ^ (x * 7)) & 1) == 0;
        out[y * dim + x] = (inPad && barBit) ? black : white;
      }
    }

    return PsxTexture._(
      width: dim,
      height: dim,
      pixels: out,
      avgR: bgBaseR,
      avgG: bgBaseG,
      avgB: bgBaseB,
      accentR: accentR,
      accentG: accentG,
      accentB: accentB,
      isProcedural: true,
    );
  }

  /// Generates a deterministic PS1-era procedural cover texture when an album
  /// has no cover file: dithered gradient + PSX grain noise + concentric
  /// geometric rings + pixel-font title & artist imprint.
  factory PsxTexture.procedural({
    required String title,
    required String artist,
    int size = 64,
  }) {
    final dim = size.clamp(16, 128);
    final out = Uint32List(dim * dim);
    final seed = _fnv1a32('${artist.toLowerCase()}|${title.toLowerCase()}');

    // Curated PlayStation 1 era palettes (primary, secondary, accent)
    const palettes = <((int, int, int), (int, int, int), (int, int, int))>[
      ((28, 66, 124), (16, 24, 52), (104, 216, 248)), // PSX Cyber Teal
      ((122, 34, 78), (28, 16, 46), (248, 168, 96)), // Ridge Sunset
      ((34, 98, 76), (14, 32, 34), (152, 240, 168)), // Wipeout Jade
      ((118, 56, 28), (34, 18, 22), (248, 208, 112)), // Amber Studio
      ((70, 44, 132), (20, 14, 48), (192, 136, 248)), // Vapor Indigo
      ((136, 36, 42), (32, 14, 20), (248, 120, 136)), // Crimson Disc
    ];
    final pal = palettes[seed % palettes.length];
    final p1 = pal.$1;
    final p2 = pal.$2;
    final acc = pal.$3;

    var sumR = 0;
    var sumG = 0;
    var sumB = 0;
    final cx = (dim - 1) * 0.5;
    final cy = (dim - 1) * 0.5;
    final maxR = dim * 0.5;

    for (var y = 0; y < dim; y++) {
      for (var x = 0; x < dim; x++) {
        final nx = x / max(1, dim - 1);
        final ny = y / max(1, dim - 1);
        final diag = (nx * 0.62 + ny * 0.38).clamp(0.0, 1.0);

        // Deterministic PS1 grain noise
        final nHash = _mix32(seed ^ (x * 73856093) ^ (y * 19349663));
        final grain = ((nHash & 0x1F) - 16) * 0.85;

        var r = (p1.$1 * (1.0 - diag) + p2.$1 * diag + grain).round();
        var g = (p1.$2 * (1.0 - diag) + p2.$2 * diag + grain).round();
        var b = (p1.$3 * (1.0 - diag) + p2.$3 * diag + grain).round();

        // Retro concentric optical rings & diagonal glossy band
        final dx = x - cx;
        final dy = y - cy;
        final dist = sqrt(dx * dx + dy * dy) / maxR;
        if ((dist > 0.72 && dist < 0.78) || (dist > 0.34 && dist < 0.39)) {
          r = ((r + acc.$1) >> 1);
          g = ((g + acc.$2) >> 1);
          b = ((b + acc.$3) >> 1);
        }
        final band = (nx - ny).abs();
        if (band < 0.08) {
          r += 24;
          g += 24;
          b += 28;
        }
        // Dark crisp inner frame edge
        if (x < 2 || y < 2 || x >= dim - 2 || y >= dim - 2) {
          r = (r * 0.45).round();
          g = (g * 0.45).round();
          b = (b * 0.45).round();
        }

        final qr = quantizePsxChannel(r, x, y);
        final qg = quantizePsxChannel(g, x, y);
        final qb = quantizePsxChannel(b, x, y);
        out[y * dim + x] = packArgb(qr, qg, qb);
        sumR += qr;
        sumG += qg;
        sumB += qb;
      }
    }

    // Draw retro top/bottom stripes and pixel-font album title + artist
    final darkBar = packArgb(16, 16, 24);
    final textLight = packArgb(240, 240, 248);
    final textAccent = packArgb(acc.$1, acc.$2, acc.$3);
    final topBannerY = (dim * 0.14).round();
    final botBannerY = (dim * 0.72).round();
    for (var y = topBannerY - 2; y < min(dim - 2, topBannerY + 9); y++) {
      for (var x = 3; x < dim - 3; x++) {
        out[y * dim + x] = darkBar;
      }
    }
    for (var y = botBannerY - 2; y < min(dim - 2, botBannerY + 9); y++) {
      for (var x = 3; x < dim - 3; x++) {
        out[y * dim + x] = darkBar;
      }
    }

    final cleanTitle = title.trim().isEmpty ? 'SHIROKIY CD' : title.trim();
    final cleanArtist = artist.trim().isEmpty ? 'PSX AUDIO' : artist.trim();
    PsxBitmapFont.drawText(
      out,
      dim,
      dim,
      5,
      topBannerY,
      cleanTitle,
      textLight,
      scale: 1,
      maxRight: dim - 4,
    );
    PsxBitmapFont.drawText(
      out,
      dim,
      dim,
      5,
      botBannerY,
      cleanArtist,
      textAccent,
      scale: 1,
      maxRight: dim - 4,
    );

    final total = max(1, dim * dim);
    return PsxTexture._(
      width: dim,
      height: dim,
      pixels: out,
      avgR: (sumR ~/ total).clamp(48, 240),
      avgG: (sumG ~/ total).clamp(48, 240),
      avgB: (sumB ~/ total).clamp(48, 240),
      accentR: acc.$1,
      accentG: acc.$2,
      accentB: acc.$3,
      isProcedural: true,
    );
  }

  static int _fnv1a32(String input) {
    var hash = 0x811c9dc5;
    for (final unit in input.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    return hash;
  }

  static int _mix32(int v) {
    var x = v & 0x7FFFFFFF;
    x ^= (x >> 16);
    x = (x * 0x45d9f3b) & 0x7FFFFFFF;
    x ^= (x >> 16);
    return x;
  }
}

/// Manages PSX-quantized album textures with local folder cover discovery
/// (`cover.jpg`, `cover.png`, `folder.jpg`, `front.jpg`), non-blocking cache
/// lookup via [TerminalCoverCache], and automatic PS1 procedural fallbacks.
class PsxTextureLoader {
  PsxTextureLoader({
    TerminalCoverCache? coverCache,
    this.textureSize = 128,
  }) : _coverCache = coverCache ?? TerminalCoverCache();

  final TerminalCoverCache _coverCache;
  final int textureSize;

  final Map<String, PsxTexture> _realCache = {};
  final Map<String, PsxTexture> _proceduralCache = {};
  final Map<String, PsxTexture> _backCoverCache = {};
  final Map<String, CoverBitmap> _injectedBitmaps = {};
  final Map<String, String?> _folderCoverLookupCache = {};
  final Set<String> _pendingSources = {};
  int _textureVersion = 0;

  /// True while at least one real album cover is still decoding asynchronously
  /// so the TUI keeps refreshing until real album art appears on the shelf.
  bool get hasPendingDecodes =>
      _pendingSources.isNotEmpty && _coverCache.hasActiveWork;

  /// Increments whenever a real album cover replaces a procedural placeholder.
  int get textureVersion => _textureVersion;

  static const List<String> _folderCoverNames = <String>[
    'cover.jpg',
    'cover.png',
    'cover.jpeg',
    'cover.webp',
    'folder.jpg',
    'folder.png',
    'front.jpg',
    'front.png',
    'album.jpg',
    'album.png',
  ];

  /// Injects a decoded [CoverBitmap] directly (useful for deterministic tests
  /// or pre-decoded artwork without spawning ffmpeg).
  void injectBitmap(String key, CoverBitmap bitmap) {
    _injectedBitmaps[key] = bitmap;
    _realCache[key] = PsxTexture.fromCoverBitmap(bitmap, size: textureSize);
  }

  /// Resolves the best artwork path/URL for an album: prefers explicit
  /// [artworkSource], then probes the track directory for `cover.jpg`/`png`.
  String? resolveCoverSource({
    String? artworkSource,
    String? sampleTrackFilePath,
  }) {
    final trimmed = artworkSource?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
        return trimmed;
      }
      if (File(trimmed).existsSync()) return trimmed;
    }
    final trackPath = sampleTrackFilePath?.trim();
    if (trackPath == null ||
        trackPath.isEmpty ||
        trackPath.startsWith('http://') ||
        trackPath.startsWith('https://')) {
      return null;
    }
    final dirPath = p.dirname(trackPath);
    if (_folderCoverLookupCache.containsKey(dirPath)) {
      final cached = _folderCoverLookupCache[dirPath];
      if (cached != null) return cached;
      return File(trackPath).existsSync() ? trackPath : null;
    }
    String? found;
    try {
      final dir = Directory(dirPath);
      if (dir.existsSync()) {
        for (final name in _folderCoverNames) {
          final candidate = File(p.join(dirPath, name));
          if (candidate.existsSync()) {
            found = candidate.path;
            break;
          }
        }
      }
    } catch (_) {
      found = null;
    }
    _folderCoverLookupCache[dirPath] = found;
    if (found != null) return found;
    return File(trackPath).existsSync() ? trackPath : null;
  }

  /// Returns a ready-to-render [PsxTexture] immediately (never blocks the
  /// render loop). When [hd] is `true` (Vinyl mode), loads crisp 256x256
  /// TrueColor RGB888 textures without PSX quantization.
  PsxTexture getTexture({
    required String cacheKey,
    required String title,
    required String artist,
    String? artworkSource,
    String? sampleTrackFilePath,
    bool highPriority = false,
    bool hd = false,
  }) {
    final effKey = hd ? 'hd:$cacheKey' : cacheKey;
    final targetDim = hd ? 256 : textureSize;

    final cachedReal = _realCache[effKey];
    if (cachedReal != null) return cachedReal;

    final injected = _injectedBitmaps[cacheKey];
    if (injected != null) {
      final tex = PsxTexture.fromCoverBitmap(injected, size: targetDim, hd: hd);
      _realCache[effKey] = tex;
      _pendingSources.remove(effKey);
      _textureVersion++;
      return tex;
    }

    final source = resolveCoverSource(
      artworkSource: artworkSource,
      sampleTrackFilePath: sampleTrackFilePath,
    );
    if (source != null) {
      final bmp = hd
          ? (_coverCache.getBaseCached(source) ??
              _coverCache.getCached(source, targetDim, targetDim))
          : (_coverCache.getCached(source, targetDim, targetDim) ??
              _coverCache.getBaseCached(source));
      if (bmp != null) {
        final tex = PsxTexture.fromCoverBitmap(bmp, size: targetDim, hd: hd);
        _realCache[effKey] = tex;
        _pendingSources.remove(effKey);
        _textureVersion++;
        return tex;
      }
      _pendingSources.add(effKey);
      _coverCache.prefetch(
        source,
        targetDim,
        targetDim,
        highPriority: highPriority,
      );
    } else {
      _pendingSources.remove(effKey);
    }

    return _proceduralCache.putIfAbsent(
      '$effKey|$title|$artist',
      () => PsxTexture.procedural(
        title: title,
        artist: artist,
        size: hd ? 128 : textureSize,
      ),
    );
  }

  /// Returns a cached 3D back-cover texture with tracklist & UPC barcode.
  PsxTexture getBackCoverTexture({
    required String cacheKey,
    required String title,
    required String artist,
    required List<String> trackTitles,
    required int accentR,
    required int accentG,
    required int accentB,
    required bool isVinyl,
    bool hd = false,
  }) {
    final key = '${hd ? 'hd' : 'psx'}:${isVinyl ? 'lp' : 'cd'}:$cacheKey:${trackTitles.length}';
    return _backCoverCache.putIfAbsent(
      key,
      () => PsxTexture.backCover(
        title: title,
        artist: artist,
        trackTitles: trackTitles,
        accentR: accentR,
        accentG: accentG,
        accentB: accentB,
        isVinyl: isVinyl,
        size: hd ? 192 : 128,
        hd: hd,
      ),
    );
  }

  void clear() {
    _realCache.clear();
    _proceduralCache.clear();
    _backCoverCache.clear();
    _injectedBitmaps.clear();
    _folderCoverLookupCache.clear();
    _pendingSources.clear();
  }
}

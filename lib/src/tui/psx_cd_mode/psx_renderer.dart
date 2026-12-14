import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'psx_textures.dart';

/// Immutable 3D vector for PSX software geometry math.
class Vec3 {
  const Vec3(this.x, this.y, this.z);

  final double x;
  final double y;
  final double z;

  static const Vec3 zero = Vec3(0, 0, 0);

  Vec3 operator +(Vec3 o) => Vec3(x + o.x, y + o.y, z + o.z);
  Vec3 operator -(Vec3 o) => Vec3(x - o.x, y - o.y, z - o.z);
  Vec3 operator *(double s) => Vec3(x * s, y * s, z * s);

  double dot(Vec3 o) => x * o.x + y * o.y + z * o.z;

  Vec3 cross(Vec3 o) => Vec3(
        y * o.z - z * o.y,
        z * o.x - x * o.z,
        x * o.y - y * o.x,
      );

  double get length => sqrt(x * x + y * y + z * z);

  Vec3 normalized() {
    final len = length;
    if (len < 1e-8) return const Vec3(0, 1, 0);
    return Vec3(x / len, y / len, z / len);
  }

  static Vec3 lerp(Vec3 a, Vec3 b, double t) => Vec3(
        a.x + (b.x - a.x) * t,
        a.y + (b.y - a.y) * t,
        a.z + (b.z - a.z) * t,
      );
}

/// Column-major 4x4 transformation matrix for software 3D projection.
class Mat4 {
  Mat4(this.m);

  final Float64List m;

  factory Mat4.identity() {
    final d = Float64List(16);
    d[0] = 1;
    d[5] = 1;
    d[10] = 1;
    d[15] = 1;
    return Mat4(d);
  }

  factory Mat4.translation(double tx, double ty, double tz) {
    final d = Mat4.identity().m;
    d[12] = tx;
    d[13] = ty;
    d[14] = tz;
    return Mat4(d);
  }

  factory Mat4.scale(double sx, double sy, double sz) {
    final d = Float64List(16);
    d[0] = sx;
    d[5] = sy;
    d[10] = sz;
    d[15] = 1;
    return Mat4(d);
  }

  factory Mat4.rotationX(double rad) {
    final d = Mat4.identity().m;
    final c = cos(rad);
    final s = sin(rad);
    d[5] = c;
    d[6] = s;
    d[9] = -s;
    d[10] = c;
    return Mat4(d);
  }

  factory Mat4.rotationY(double rad) {
    final d = Mat4.identity().m;
    final c = cos(rad);
    final s = sin(rad);
    d[0] = c;
    d[2] = -s;
    d[8] = s;
    d[10] = c;
    return Mat4(d);
  }

  factory Mat4.rotationZ(double rad) {
    final d = Mat4.identity().m;
    final c = cos(rad);
    final s = sin(rad);
    d[0] = c;
    d[1] = s;
    d[4] = -s;
    d[5] = c;
    return Mat4(d);
  }

  factory Mat4.perspective(
    double fovYRad,
    double aspect,
    double zNear,
    double zFar,
  ) {
    final d = Float64List(16);
    final f = 1.0 / tan(fovYRad * 0.5);
    d[0] = f / max(0.1, aspect);
    d[5] = f;
    d[10] = (zFar + zNear) / (zNear - zFar);
    d[11] = -1.0;
    d[14] = (2.0 * zFar * zNear) / (zNear - zFar);
    return Mat4(d);
  }

  factory Mat4.lookAt(Vec3 eye, Vec3 target, Vec3 up) {
    final f = (target - eye).normalized();
    final s = f.cross(up).normalized();
    final u = s.cross(f);
    final d = Mat4.identity().m;
    d[0] = s.x;
    d[4] = s.y;
    d[8] = s.z;
    d[12] = -s.dot(eye);
    d[1] = u.x;
    d[5] = u.y;
    d[9] = u.z;
    d[13] = -u.dot(eye);
    d[2] = -f.x;
    d[6] = -f.y;
    d[10] = -f.z;
    d[14] = f.dot(eye);
    return Mat4(d);
  }

  Mat4 operator *(Mat4 o) {
    final out = Float64List(16);
    final a = m;
    final b = o.m;
    for (var col = 0; col < 4; col++) {
      final cOff = col * 4;
      for (var row = 0; row < 4; row++) {
        out[cOff + row] = a[row] * b[cOff] +
            a[4 + row] * b[cOff + 1] +
            a[8 + row] * b[cOff + 2] +
            a[12 + row] * b[cOff + 3];
      }
    }
    return Mat4(out);
  }

  ({double x, double y, double z, double w}) transformPoint(Vec3 v) {
    final x = m[0] * v.x + m[4] * v.y + m[8] * v.z + m[12];
    final y = m[1] * v.x + m[5] * v.y + m[9] * v.z + m[13];
    final z = m[2] * v.x + m[6] * v.y + m[10] * v.z + m[14];
    final w = m[3] * v.x + m[7] * v.y + m[11] * v.z + m[15];
    return (x: x, y: y, z: z, w: w);
  }

  Vec3 transformVector(Vec3 v) => Vec3(
        m[0] * v.x + m[4] * v.y + m[8] * v.z,
        m[1] * v.x + m[5] * v.y + m[9] * v.z,
        m[2] * v.x + m[6] * v.y + m[10] * v.z,
      );
}

/// Vertex with local position, normal, affine UV, and base RGB color.
class PsxVertex {
  const PsxVertex({
    required this.pos,
    this.normal = const Vec3(0, 1, 0),
    this.u = 0.0,
    this.v = 0.0,
    this.r = 220,
    this.g = 220,
    this.b = 220,
  });

  final Vec3 pos;
  final Vec3 normal;
  final double u;
  final double v;
  final int r;
  final int g;
  final int b;
}

/// Triangle primitive referencing 3 vertices in a [PsxMesh].
class PsxTriangle {
  const PsxTriangle(
    this.i0,
    this.i1,
    this.i2, {
    this.textured = false,
    this.doubleSided = false,
    this.unlit = false,
  });

  final int i0;
  final int i1;
  final int i2;
  final bool textured;
  final bool doubleSided;
  final bool unlit;
}

/// Low-poly mesh container.
class PsxMesh {
  const PsxMesh(this.vertices, this.triangles);

  final List<PsxVertex> vertices;
  final List<PsxTriangle> triangles;
}

/// Terminal graphics output backend for the 3D PSX CD / Vinyl viewport.
enum PsxGraphicsBackend {
  /// True-pixel RLE Sixel graphics (Windows Terminal 1.22+, Mintty, foot, etc.)
  /// delivering ~20x-50x higher pixel density than Unicode half-blocks!
  sixel,

  /// True-pixel 24-bit RGB24 Kitty Graphics Protocol (Kitty, Ghostty, WezTerm).
  kitty,

  /// Universal TrueColor Unicode half-block (`▀`) renderer (works everywhere).
  halfBlock;

  String get label => switch (this) {
        PsxGraphicsBackend.sixel => 'HD Sixel',
        PsxGraphicsBackend.kitty => 'HD Kitty',
        PsxGraphicsBackend.halfBlock => 'Блоки ▀',
      };

  PsxGraphicsBackend get next =>
      PsxGraphicsBackend.values[(index + 1) % PsxGraphicsBackend.values.length];

  bool get isPixelGraphics =>
      this == PsxGraphicsBackend.sixel || this == PsxGraphicsBackend.kitty;

  static PsxGraphicsBackend detectDefault() {
    final env = Platform.environment;
    final termProg = (env['TERM_PROGRAM'] ?? '').toLowerCase();
    final term = (env['TERM'] ?? '').toLowerCase();
    if (env.containsKey('KITTY_WINDOW_ID') ||
        termProg == 'ghostty' ||
        termProg == 'wezterm' ||
        term.contains('kitty')) {
      return PsxGraphicsBackend.kitty;
    }
    if (env.containsKey('WT_SESSION') ||
        termProg.contains('mintty') ||
        term.contains('foot') ||
        term.contains('sixel')) {
      return PsxGraphicsBackend.sixel;
    }
    return PsxGraphicsBackend.halfBlock;
  }
}

/// Physical deck visual style inside the 3D PSX Audio Studio.
enum PsxDeckMode {
  cd,
  vinyl;

  String get shortLabel => switch (this) {
        PsxDeckMode.cd => 'CD',
        PsxDeckMode.vinyl => 'ВИНИЛ',
      };

  String get modelName => switch (this) {
        PsxDeckMode.cd => 'SHIROKIY PSX-1000',
        PsxDeckMode.vinyl => 'SHIROKIY SL-1200X',
      };

  String get subtitle => switch (this) {
        PsxDeckMode.cd => '3D CD PLAYER',
        PsxDeckMode.vinyl => '3D VINYL TURNTABLE',
      };
}

/// Physical button identifiers on the 3D PSX CD / Vinyl Player casing.
enum PsxButtonId {
  none,
  prev,
  play,
  pause,
  stop,
  next,
  eject,
}

/// Interactive 3D target categories for mouse hit-testing inside the viewport.
enum PsxHitKind {
  shelfCase,
  heldCase,
  caseDisc,
  heldDisc,
  playerBay,
  button,
}

/// Projected 0-based viewport hitbox for a 3D object rendered in the last frame.
class PsxHitRegion {
  const PsxHitRegion({
    required this.kind,
    required this.minCol,
    required this.maxCol,
    required this.minRow,
    required this.maxRow,
    required this.depth,
    this.albumIndex,
    this.button,
  });

  final PsxHitKind kind;
  final int minCol;
  final int maxCol;
  final int minRow;
  final int maxRow;
  final double depth;
  final int? albumIndex;
  final PsxButtonId? button;

  bool contains(int col, int row) =>
      col >= minCol && col <= maxCol && row >= minRow && row <= maxRow;
}

/// Immutable per-frame snapshot of a shelf jewel case to draw in 3D.
class PsxShelfCaseVisual {
  const PsxShelfCaseVisual({
    this.albumIndex = -1,
    required this.slotOffset,
    required this.pullOut,
    required this.pivotRad,
    this.caseOpenProgress = 0.0,
    required this.selected,
    required this.discInside,
    required this.texture,
    this.backTexture,
    required this.spineR,
    required this.spineG,
    required this.spineB,
  });

  /// Index into [PsxCdController.albums], or `-1` for an empty placeholder case.
  final int albumIndex;

  /// Offset from the center shelf slot (e.g. -2, -1, 0, +1, +2).
  final double slotOffset;

  /// Forward slide amount toward camera (`0.0..1.0`).
  final double pullOut;

  /// Y-axis rotation angling front cover toward camera (radians).
  final double pivotRad;

  /// Hinged jewel-case front cover open angle progress (`0.0 = closed`, `1.0 = wide open`).
  final double caseOpenProgress;

  final bool selected;
  final bool discInside;
  final PsxTexture texture;
  final PsxTexture? backTexture;
  final int spineR;
  final int spineG;
  final int spineB;
}

/// Immutable per-frame snapshot of a CD jewel case or Vinyl cardboard sleeve
/// held in front of the camera for 360° interactive rotation & disc extraction.
class PsxHeldCaseVisual {
  const PsxHeldCaseVisual({
    required this.albumIndex,
    required this.position,
    required this.yaw,
    required this.pitch,
    required this.roll,
    required this.scale,
    required this.openProgress,
    required this.discInside,
    required this.frontTexture,
    required this.backTexture,
    required this.spineR,
    required this.spineG,
    required this.spineB,
  });

  final int albumIndex;
  final Vec3 position;
  final double yaw;
  final double pitch;
  final double roll;
  final double scale;
  final double openProgress;
  final bool discInside;
  final PsxTexture frontTexture;
  final PsxTexture backTexture;
  final int spineR;
  final int spineG;
  final int spineB;
}

/// Complete scene parameters passed into [PsxRenderer.renderScene] each frame.
class PsxSceneSnapshot {
  const PsxSceneSnapshot({
    this.deckMode = PsxDeckMode.cd,
    required this.lidOpenProgress,
    this.tonearmProgress = 0.0,
    this.trackProgress = 0.0,
    required this.discVisible,
    required this.discPosition,
    required this.discTiltX,
    required this.discTiltZ,
    required this.discSpinRad,
    this.discScale = 1.0,
    this.discSeatedOnSpindle = false,
    this.isInspectingDisc = false,
    this.heldCase,
    required this.spindleSpinRad,
    required this.discTexture,
    required this.shelfCases,
    required this.isPlaying,
    required this.isPaused,
    required this.isSeeking,
    required this.activeButton,
    required this.lcdLine1,
    required this.lcdLine2,
    required this.audioEnergy,
    required this.frameTick,
    this.snapToGrid = true,
  });

  final PsxDeckMode deckMode;
  final double lidOpenProgress;
  final double tonearmProgress;
  final double trackProgress;
  final bool discVisible;
  final Vec3 discPosition;
  final double discTiltX;
  final double discTiltZ;
  final double discSpinRad;
  final double discScale;
  final bool discSeatedOnSpindle;
  final bool isInspectingDisc;
  final PsxHeldCaseVisual? heldCase;
  final double spindleSpinRad;
  final PsxTexture? discTexture;
  final List<PsxShelfCaseVisual> shelfCases;
  final bool isPlaying;
  final bool isPaused;
  final bool isSeeking;
  final PsxButtonId activeButton;
  final String lcdLine1;
  final String lcdLine2;
  final double audioEnergy;
  final int frameTick;
  final bool snapToGrid;
}

/// Software 3D PSX-style rasterizer with bounded internal framebuffer
/// (`<= 320x200` native half-block pixels), Z-buffer, backface culling, subtle
/// vertex snapping, affine UV texture mapping, 4x4 Bayer dithering, projected
/// 3D mouse hitboxes, and Unicode half-block (`▀`) TrueColor ANSI output.
class PsxRenderer {
  PsxRenderer({
    this.maxFbWidth = 320,
    this.maxFbHeight = 200,
    this.maxHdFbWidth = 400,
    this.maxHdFbHeight = 240,
    this.vertexSnapGrid = 0.5,
  })  : _fbW = maxFbWidth,
        _fbH = maxFbHeight,
        _colorBuf = Uint32List(maxFbWidth * maxFbHeight),
        _zBuf = Float32List(maxFbWidth * maxFbHeight),
        _lcdPixels = Uint32List(48 * 16) {
    _chassisMesh = _buildChassisMesh();
    _lidMesh = _buildLidMesh();
    _spindleMesh = _buildSpindleMesh();
    _discTopMesh = _buildCdDiscTopMesh(segments: 36);
    _discBottomMesh = _buildCdDiscBottomMesh(segments: 36);
    _shelfRackMesh = _buildShelfRackMesh();
    _jewelCaseTrayMesh = _buildJewelCaseTrayMesh();
    _jewelCaseDoorMesh = _buildJewelCaseDoorMesh();
    _jewelCaseCoverMesh = _buildJewelCaseCoverMesh();
    _jewelCaseBackCoverMesh = _buildJewelCaseBackCoverMesh();
    _turntablePlinthMesh = _buildTurntablePlinthMesh();
    _turntablePlatterMesh = _buildTurntablePlatterMesh(segments: 36);
    _tonearmBaseMesh = _buildTonearmBaseMesh();
    _tonearmArmMesh = _buildTonearmArmMesh();
    _vinylTopMesh = _buildVinylTopMesh(segments: 40);
    _vinylBottomMesh = _buildVinylBottomMesh(segments: 40);
    _vinylCrateMesh = _buildVinylCrateMesh();
    _vinylSleeveBodyMesh = _buildVinylSleeveBodyMesh();
    _vinylSleeveCoverMesh = _buildVinylSleeveCoverMesh();
    _vinylSleeveBackCoverMesh = _buildVinylSleeveBackCoverMesh();
    _lcdMesh = _buildLcdQuadMesh();
    _buttonMeshes = _buildButtonMeshes();
    _buttonBounds = _buildButtonBounds();
  }

  /// Hard cap on internal software framebuffer width (pixels) in PSX CD mode.
  final int maxFbWidth;

  /// Hard cap on internal software framebuffer height in PSX CD mode.
  final int maxFbHeight;

  /// Higher HD framebuffer cap exclusively for Vinyl Turntable mode.
  final int maxHdFbWidth;

  /// Higher HD framebuffer height exclusively for Vinyl Turntable mode.
  final int maxHdFbHeight;

  /// Screen-space vertex snapping resolution (0.5 = crisp PSX sub-pixel grid).
  final double vertexSnapGrid;

  int _fbW;
  int _fbH;
  Uint32List _colorBuf;
  Float32List _zBuf;
  final Uint32List _lcdPixels;
  final List<PsxHitRegion> _hitRegions = <PsxHitRegion>[];
  int _hitOffsetCol = 0;
  int _hitOffsetRow = 0;
  int _hitCols = 0;
  int _hitRows = 0;

  // Reusable zero-GC buffers for O(N) single-pass RLE-optimal Sixel encoding
  // 216-color 6x6x6 RGB cube (0..215) + 16 smooth grays (216..231) = 232 crisp colors!
  static const int _sixelPalCount = 232;
  static final List<String> _sixelPalTags =
      List<String>.generate(_sixelPalCount, (i) => '#$i', growable: false);
  static final List<String> _sixelPalDefs = List<String>.generate(_sixelPalCount, (ci) {
    if (ci < 216) {
      const rgbSteps = <int>[0, 20, 40, 60, 80, 100];
      final r6 = ci ~/ 36;
      final rem = ci - r6 * 36;
      final g6 = rem ~/ 6;
      final b6 = rem - g6 * 6;
      return '#$ci;2;${rgbSteps[r6]};${rgbSteps[g6]};${rgbSteps[b6]}';
    }
    final pct = ((ci - 216) * 100 / 15).round().clamp(0, 100);
    return '#$ci;2;$pct;$pct;$pct';
  }, growable: false);
  Uint8List _sixelQuantized = Uint8List(0);
  Uint8List _sixelMasks = Uint8List(0);
  final Uint8List _sixelUsed = Uint8List(_sixelPalCount);
  final Uint8List _sixelRowSeen = Uint8List(_sixelPalCount);
  final Int32List _sixelActive = Int32List(_sixelPalCount);
  final Int32List _sixelMinX = Int32List(_sixelPalCount);
  final Int32List _sixelMaxX = Int32List(_sixelPalCount);
  bool _sixelCleanRaster = false;

  // Previous Sixel framebuffer for pixel-exact dirty-rectangle partial updates!
  Uint32List _prevSixelBuf = Uint32List(0);
  bool _prevSixelValid = false;
  int _prevSixelW = 0;
  int _prevSixelH = 0;
  int _prevSixelScale = 0;
  int _prevSixelRow = 0;
  int _prevSixelCol = 0;
  int _lastDirtyPixels = 0;
  int get lastDirtyPixels => _lastDirtyPixels;

  // Static scene layer cache (backdrop + player base + shelf + cases) so spinning
  // disc playback only re-rasterizes the disc + spindle in ~2ms at full 916x432 HD!
  Uint32List _staticColorBuf = Uint32List(0);
  Float32List _staticZBuf = Float32List(0);
  final List<PsxHitRegion> _staticHitRegions = <PsxHitRegion>[];
  int _staticSceneKey = -1;

  // Reusable zero-GC vertex transform & Kitty RGB buffers + fast Zlib(level 1)
  Float64List _vSx = Float64List(0);
  Float64List _vSy = Float64List(0);
  Float64List _vSz = Float64List(0);
  Float64List _vSw = Float64List(0);
  Float64List _vInvW = Float64List(0);
  Float64List _vShade = Float64List(0);
  Uint8List _kittyRgbBuf = Uint8List(0);
  static final ZLibCodec _fastZlib = ZLibCodec(level: 1);

  // Cached studio backdrop & LCD texture (0.1ms memcpy instead of per-frame rebuild!)
  Uint32List _bgCache = Uint32List(0);
  int _bgCacheKey = -1;
  int _lcdCacheKey = -1;
  PsxTexture? _lcdCacheTex;

  // Live FPS telemetry (never degrades HD sharpness or auto-pixelates!)
  double _emaFrameMs = 10.0;

  int get drsLevel => 0;
  double get emaFrameMs => _emaFrameMs;
  int get estimatedFps =>
      _emaFrameMs <= 16.7 ? 60 : (1000.0 / _emaFrameMs).round().clamp(1, 60);

  void reportFrameTimeMs(double frameMs) {
    final clamped = frameMs.clamp(1.0, 120.0);
    _emaFrameMs = _emaFrameMs * 0.78 + clamped * 0.22;
  }

  void resetDrs() {
    _emaFrameMs = 10.0;
  }

  void invalidateSixelCache() {
    _prevSixelValid = false;
  }

  late final PsxMesh _chassisMesh;
  late final PsxMesh _lidMesh;
  late final PsxMesh _spindleMesh;
  late final PsxMesh _discTopMesh;
  late final PsxMesh _discBottomMesh;
  late final PsxMesh _shelfRackMesh;
  late final PsxMesh _jewelCaseTrayMesh;
  late final PsxMesh _jewelCaseDoorMesh;
  late final PsxMesh _jewelCaseCoverMesh;
  late final PsxMesh _jewelCaseBackCoverMesh;
  late final PsxMesh _turntablePlinthMesh;
  late final PsxMesh _turntablePlatterMesh;
  late final PsxMesh _tonearmBaseMesh;
  late final PsxMesh _tonearmArmMesh;
  late final PsxMesh _vinylTopMesh;
  late final PsxMesh _vinylBottomMesh;
  late final PsxMesh _vinylCrateMesh;
  late final PsxMesh _vinylSleeveBodyMesh;
  late final PsxMesh _vinylSleeveCoverMesh;
  late final PsxMesh _vinylSleeveBackCoverMesh;
  late final PsxMesh _lcdMesh;
  late final Map<PsxButtonId, PsxMesh> _buttonMeshes;
  late final Map<PsxButtonId, List<Vec3>> _buttonBounds;

  int get fbWidth => _fbW;
  int get fbHeight => _fbH;
  Uint32List get colorBuffer => _colorBuf;
  Float32List get depthBuffer => _zBuf;

  /// Projected 0-based viewport hitboxes sorted front-to-back by depth.
  List<PsxHitRegion> get hitRegions => List.unmodifiable(_hitRegions);

  // World-space anchor constants shared with state/animation controller.
  static const Vec3 playerOrigin = Vec3(-1.75, -0.34, 0.34);
  static const double playerTiltX = 0.18;
  static const double playerYawY = 0.14;
  static const Vec3 spindleWorldPos = Vec3(-1.75, 0.00, 0.34);
  static const Vec3 shelfOrigin = Vec3(2.04, -0.02, -0.02);
  static const Vec3 inspectCaseWorldPos = Vec3(0.42, 0.46, 2.15);
  static const Vec3 inspectDiscWorldPos = Vec3(0.46, 0.54, 2.20);

  static const Vec3 _lightDir = Vec3(-0.48, 0.78, 0.40);

  /// Resizes internal framebuffer while enforcing the mode's resolution cap
  /// (or explicit pixel dimensions for True-Pixel HD Sixel / Kitty rendering).
  void ensureBufferSize(
    int termCols,
    int termRows, {
    bool hd = false,
    int? overrideFbW,
    int? overrideFbH,
  }) {
    final int targetW;
    final int targetH;
    if (overrideFbW != null && overrideFbH != null) {
      targetW = overrideFbW.clamp(48, 960);
      final hClamped = overrideFbH.clamp(24, 540);
      targetH = hClamped.isOdd ? hClamped - 1 : hClamped;
    } else {
      final capW = hd ? maxHdFbWidth : maxFbWidth;
      final capH = hd ? maxHdFbHeight : maxFbHeight;
      targetW = termCols.clamp(24, capW);
      final rawH = (termRows * 2).clamp(16, capH);
      targetH = rawH.isOdd ? rawH - 1 : rawH;
    }
    if (targetW == _fbW && targetH == _fbH) return;
    _fbW = targetW;
    _fbH = targetH;
    _colorBuf = Uint32List(_fbW * _fbH);
    _zBuf = Float32List(_fbW * _fbH);
  }

  /// Clears color buffer with a retro PS1 dark indigo-charcoal studio backdrop
  /// (or smooth HD warm-studio backdrop in Vinyl mode) and resets Z-buffer.
  void clearBackground({
    required double audioEnergy,
    required int accentR,
    required int accentG,
    required int accentB,
    bool hd = false,
  }) {
    _zBuf.fillRange(0, _zBuf.length, 1e9);
    final eBucket = (audioEnergy.clamp(0.0, 1.0) * 3.0).round();
    final key = Object.hash(
      _fbW,
      _fbH,
      accentR >> 3,
      accentG >> 3,
      accentB >> 3,
      hd,
      _sixelCleanRaster,
      eBucket,
    );
    if (_bgCacheKey == key && _bgCache.length == _colorBuf.length) {
      _colorBuf.setRange(0, _colorBuf.length, _bgCache);
      return;
    }

    final horizonY = (_fbH * 0.44).round();
    final glowBoost = (0.14 + (eBucket / 3.0) * 0.22).clamp(0.10, 0.40);

    for (var y = 0; y < _fbH; y++) {
      final rowOff = y * _fbW;
      final ny = y / max(1, _fbH - 1);
      for (var x = 0; x < _fbW; x++) {
        final nx = x / max(1, _fbW - 1);
        int r;
        int g;
        int b;
        if (y < horizonY) {
          final dx = (nx - 0.35);
          final dy = (ny - 0.32);
          final radial = max(0.0, 1.0 - sqrt(dx * dx + dy * dy) * 1.9);
          r = (10 + ny * (hd ? 15 : 12) + accentR * radial * glowBoost * 0.35).round();
          g = (11 + ny * 14 + accentG * radial * glowBoost * 0.35).round();
          b = ((hd ? 16 : 20) + ny * (hd ? 16 : 22) + accentB * radial * glowBoost * 0.40).round();
        } else {
          final floorT = (y - horizonY) / max(1, _fbH - horizonY);
          r = ((hd ? 22 : 18) + floorT * 14).round();
          g = ((hd ? 20 : 20) + floorT * 14).round();
          b = ((hd ? 22 : 28) + floorT * 18).round();
          final gx = ((nx - 0.5) / max(0.08, floorT + 0.12) * 5.0);
          final gz = (1.4 / max(0.08, floorT + 0.08));
          final onGrid =
              (gx - gx.floor()).abs() < 0.055 || (gz - gz.floor()).abs() < 0.07;
          if (onGrid && floorT > 0.04) {
            r += hd ? 6 : 8;
            g += hd ? 6 : 10;
            b += hd ? 8 : 16;
          }
        }
        // Smooth quantized bands (zero per-pixel checkerboard noise) so BOTH Sixel RLE
        // and Half-Block ANSI run-length collapse the studio backdrop by 4x-10x!
        if (_sixelCleanRaster) {
          r = (r.clamp(0, 255) ~/ 16) * 16;
          g = (g.clamp(0, 255) ~/ 16) * 16;
          b = (b.clamp(0, 255) ~/ 16) * 16;
        } else if (!hd) {
          r = (r.clamp(0, 255) ~/ 10) * 10;
          g = (g.clamp(0, 255) ~/ 10) * 10;
          b = (b.clamp(0, 255) ~/ 10) * 10;
        }
        _colorBuf[rowOff + x] = PsxTexture.packArgb(
          r.clamp(0, 255),
          g.clamp(0, 255),
          b.clamp(0, 255),
        );
      }
    }
    if (_bgCache.length != _colorBuf.length) {
      _bgCache = Uint32List(_colorBuf.length);
    }
    _bgCache.setRange(0, _colorBuf.length, _colorBuf);
    _bgCacheKey = key;
  }

  int _computeStaticSceneKey(
    PsxSceneSnapshot scene, {
    required int termCols,
    required int termRows,
    required int hitOffsetCol,
    required int hitOffsetRow,
    required int hitCols,
    required int hitRows,
    required bool hdMode,
  }) {
    final tex = scene.discTexture ?? scene.heldCase?.frontTexture;
    final eBucket = (scene.audioEnergy.clamp(0.0, 1.0) * 3.0).round();
    final lcdBucket =
        scene.isPlaying ? (scene.audioEnergy.clamp(0.0, 1.0) * 5.0).round() : 0;
    var h = Object.hash(
      _fbW,
      _fbH,
      _sixelCleanRaster,
      hdMode,
      scene.deckMode,
      scene.snapToGrid,
      scene.activeButton,
      scene.isPlaying,
      scene.isPaused,
      scene.lcdLine1,
      scene.lcdLine2,
      eBucket,
      lcdBucket,
      tex?.accentR ?? 0,
      tex?.accentG ?? 0,
      tex?.accentB ?? 0,
      termCols,
      termRows,
      hitOffsetCol,
      hitOffsetRow,
    );
    // NOTE: Foreground [heldCase] is rendered in the DYNAMIC layer so spinning
    // a held CD box or Vinyl sleeve in hands ALWAYS hits the static scene cache!
    final heldAlbumIndex = scene.heldCase?.albumIndex ?? -1;
    h = Object.hash(h, hitCols, hitRows, scene.shelfCases.length, heldAlbumIndex);
    for (final c in scene.shelfCases) {
      h = Object.hash(
        h,
        c.albumIndex,
        (c.slotOffset * 1000).round(),
        (c.pullOut * 1000).round(),
        (c.pivotRad * 1000).round(),
        (c.caseOpenProgress * 1000).round(),
        c.selected,
        c.discInside,
        identityHashCode(c.texture),
        identityHashCode(c.backTexture),
      );
    }
    return h;
  }

  /// Renders the complete 3D PSX CD / HD Vinyl scene into the internal RGB
  /// framebuffer and populates [hitRegions] in 0-based terminal coordinates.
  void renderSceneToBuffer(
    PsxSceneSnapshot scene, {
    required int termCols,
    required int termRows,
    int? overrideFbW,
    int? overrideFbH,
    int hitOffsetCol = 0,
    int hitOffsetRow = 0,
    int? hitCols,
    int? hitRows,
    bool sixelClean = false,
  }) {
    _sixelCleanRaster = sixelClean;
    final isVinyl = scene.deckMode == PsxDeckMode.vinyl;
    final hdMode = isVinyl; // HD crisp TrueColor exclusively for Vinyl mode!
    ensureBufferSize(
      termCols,
      termRows,
      hd: hdMode,
      overrideFbW: overrideFbW,
      overrideFbH: overrideFbH,
    );
    _hitRegions.clear();
    _hitOffsetCol = hitOffsetCol;
    _hitOffsetRow = hitOffsetRow;
    _hitCols = hitCols ?? termCols;
    _hitRows = hitRows ?? termRows;

    // Rock-steady wide studio camera (enables static layer caching & dirty-rect
    // Sixel updates at razor-sharp 916x432 HD with zero wasted redraws!)
    final aspect = _fbW / max(1, _fbH);
    const eye = Vec3(0.08, 2.95, 5.45);
    const target = Vec3(0.08, -0.14, 0.06);
    final view = Mat4.lookAt(eye, target, const Vec3(0, 1, 0));
    final proj = Mat4.perspective(42.0 * pi / 180.0, aspect, 0.25, 40.0);
    final vp = proj * view;

    final playerModel = Mat4.translation(
          playerOrigin.x,
          playerOrigin.y,
          playerOrigin.z,
        ) *
        Mat4.rotationY(playerYawY) *
        Mat4.rotationX(playerTiltX);

    final staticKey = _computeStaticSceneKey(
      scene,
      termCols: termCols,
      termRows: termRows,
      hitOffsetCol: hitOffsetCol,
      hitOffsetRow: hitOffsetRow,
      hitCols: _hitCols,
      hitRows: _hitRows,
      hdMode: hdMode,
    );

    if (_staticSceneKey == staticKey &&
        _staticColorBuf.length == _colorBuf.length &&
        _staticZBuf.length == _zBuf.length) {
      // Cache hit: 0.3ms memcpy restores background + player chassis + entire 3D shelf!
      _colorBuf.setRange(0, _colorBuf.length, _staticColorBuf);
      _zBuf.setRange(0, _zBuf.length, _staticZBuf);
      _hitRegions.addAll(_staticHitRegions);
    } else {
      final tex = scene.discTexture ?? scene.heldCase?.frontTexture;
      clearBackground(
        audioEnergy: scene.audioEnergy,
        accentR: tex?.accentR ?? (isVinyl ? 216 : 88),
        accentG: tex?.accentG ?? (isVinyl ? 156 : 176),
        accentB: tex?.accentB ?? (isVinyl ? 96 : 248),
        hd: hdMode,
      );

      if (isVinyl) {
        _renderVinylDeckStaticBase(
          scene,
          playerModel: playerModel,
          vp: vp,
          termCols: termCols,
          termRows: termRows,
        );
      } else {
        _renderCdDeckStaticBase(
          scene,
          playerModel: playerModel,
          vp: vp,
          termCols: termCols,
          termRows: termRows,
        );
      }

      // Interactive 3D Coverflow Shelf (CD Jewel Cases OR Wooden Vinyl Record Crate)
      final rackModel = Mat4.translation(
            shelfOrigin.x,
            shelfOrigin.y,
            shelfOrigin.z,
          ) *
          Mat4.rotationY(-0.14);
      renderMesh(
        isVinyl ? _vinylCrateMesh : _shelfRackMesh,
        model: rackModel,
        viewProj: vp,
        snapToGrid: !hdMode && scene.snapToGrid,
        hdMode: hdMode,
      );

      const caseFrontBounds = <Vec3>[
        Vec3(-0.54, -0.54, 0.075),
        Vec3(0.54, -0.54, 0.075),
        Vec3(0.54, 0.54, 0.075),
        Vec3(-0.54, 0.54, 0.075),
      ];

      final heldAlbumIndex = scene.heldCase?.albumIndex ?? -1;

      for (final c in scene.shelfCases) {
        if (c.albumIndex >= 0 && c.albumIndex == heldAlbumIndex) continue;

        final absOff = c.slotOffset.abs();
        final slotX = c.slotOffset * 0.86 + atan(c.slotOffset * 2.4) * 0.22;
        final slotZ = -absOff * 0.20 + c.pullOut * 0.36;
        final scale = (0.86 - absOff * 0.04 + c.pullOut * 0.14).clamp(0.70, 1.02);
        final slotY = -0.66 + 0.565 * scale + c.pullOut * 0.14;

        final caseModel = rackModel *
            Mat4.translation(slotX, slotY, slotZ) *
            Mat4.rotationY(c.pivotRad) *
            Mat4.scale(scale, scale, scale);

        final coverShade = (1.0 - absOff * 0.12 + c.pullOut * 0.08).clamp(0.74, 1.04);

        _renderAlbumCaseOrSleeve(
          caseModel: caseModel,
          vp: vp,
          isVinyl: isVinyl,
          hdMode: hdMode,
          snapToGrid: !hdMode && scene.snapToGrid,
          openT: c.caseOpenProgress.clamp(0.0, 1.0),
          discInside: c.discInside,
          frontTexture: c.texture,
          backTexture: c.backTexture,
          spineR: c.spineR,
          spineG: c.spineG,
          spineB: c.spineB,
          selected: c.selected,
          coverShade: coverShade,
          albumIndex: c.albumIndex,
          termCols: termCols,
          termRows: termRows,
          recordDiscHitbox: true,
        );

        if (c.albumIndex >= 0) {
          _recordHitBox(
            kind: PsxHitKind.shelfCase,
            localCorners: caseFrontBounds,
            model: caseModel,
            viewProj: vp,
            termCols: termCols,
            termRows: termRows,
            albumIndex: c.albumIndex,
          );
        }
      }

      // Snapshot static layer so subsequent spinning-disc AND rotating held-case frames
      // skip all background, player chassis, and 3D shelf geometry!
      if (_staticColorBuf.length != _colorBuf.length) {
        _staticColorBuf = Uint32List(_colorBuf.length);
        _staticZBuf = Float32List(_zBuf.length);
      }
      _staticColorBuf.setRange(0, _colorBuf.length, _colorBuf);
      _staticZBuf.setRange(0, _zBuf.length, _zBuf);
      _staticHitRegions
        ..clear()
        ..addAll(_hitRegions);
      _staticSceneKey = staticKey;
    }

    // Dynamic animated layer (spindle/platter + spinning disc + lid/tonearm + held case)
    if (isVinyl) {
      _renderVinylDeckDynamicTop(
        scene,
        playerModel: playerModel,
        vp: vp,
        termCols: termCols,
        termRows: termRows,
      );
    } else {
      _renderCdDeckDynamicTop(
        scene,
        playerModel: playerModel,
        vp: vp,
        termCols: termCols,
        termRows: termRows,
      );
    }

    // Foreground Hand-Held 3D CD Case / Vinyl Cardboard Sleeve in dynamic layer (60 FPS rotation!)
    final held = scene.heldCase;
    if (held != null) {
      final s = held.scale.clamp(0.6, 1.8);
      final heldModel = Mat4.translation(
            held.position.x,
            held.position.y,
            held.position.z,
          ) *
          Mat4.rotationY(held.yaw) *
          Mat4.rotationX(held.pitch) *
          Mat4.rotationZ(held.roll) *
          Mat4.scale(s, s, s);

      _renderAlbumCaseOrSleeve(
        caseModel: heldModel,
        vp: vp,
        isVinyl: isVinyl,
        hdMode: hdMode,
        snapToGrid: false,
        openT: held.openProgress.clamp(0.0, 1.0),
        discInside: held.discInside,
        frontTexture: held.frontTexture,
        backTexture: held.backTexture,
        spineR: held.spineR,
        spineG: held.spineG,
        spineB: held.spineB,
        selected: true,
        coverShade: 1.02,
        albumIndex: held.albumIndex,
        termCols: termCols,
        termRows: termRows,
        recordDiscHitbox: true,
      );

      _recordHitBox(
        kind: PsxHitKind.heldCase,
        localCorners: const <Vec3>[
          Vec3(-0.56, -0.56, -0.09),
          Vec3(0.56, -0.56, -0.09),
          Vec3(0.56, 0.56, -0.09),
          Vec3(-0.56, 0.56, -0.09),
          Vec3(-0.56, -0.56, 0.09),
          Vec3(0.56, -0.56, 0.09),
          Vec3(0.56, 0.56, 0.09),
          Vec3(-0.56, 0.56, 0.09),
        ],
        model: heldModel,
        viewProj: vp,
        termCols: termCols,
        termRows: termRows,
        albumIndex: held.albumIndex,
      );
    }

    // Front-most projected 3D objects win mouse hit-testing first.
    _hitRegions.sort((a, b) => a.depth.compareTo(b.depth));
  }

  /// Renders the complete 3D scene and returns [termRows] Unicode half-block (`▀`)
  /// TrueColor ANSI rows with exact visible width [termCols] at full sharp resolution.
  List<String> renderScene(
    PsxSceneSnapshot scene, {
    required int termCols,
    required int termRows,
  }) {
    renderSceneToBuffer(scene, termCols: termCols, termRows: termRows);
    return encodeToAnsiRows(termCols, termRows);
  }

  /// Renders the complete 3D scene at locked razor-sharp HD resolution filling
  /// 100% of the terminal viewport edge-to-edge (ZERO automatic pixelation!)
  /// and emits pixel-exact dirty-rectangle Sixel updates for locked 60 FPS!
  String renderSceneSixel(
    PsxSceneSnapshot scene, {
    required int termCols,
    required int termRows,
    required int cellPxW,
    required int cellPxH,
    required int targetRow,
    required int targetCol,
    bool allowDirtyRect = false,
  }) {
    final cw = cellPxW.clamp(6, 24);
    final ch = cellPxH.clamp(10, 48);

    // Keep strict 1-cell margin inside borders so Sixel NEVER smashes borders or scrolls!
    final safeCols = max(8, termCols - 1);
    final safeRows = max(4, termRows - 1);
    final maxBoxW = safeCols * cw;
    final maxBoxH = ((safeRows * ch) ~/ 6) * 6;

    // Locked crisp HD scale (NEVER degrades or auto-pixelates to blocky 4x/6x!):
    // - Small/medium windows (<= 760x420): native 1:1 pixels
    // - Standard & Full-HD 1080p (<= 1960x1080): razor-sharp 2x (up to 960x540 -> 1920x1080!)
    // - Ultra-wide / 4K (> 1960px): crisp 3x (up to 960x540)
    final int pxScale;
    if (maxBoxW <= 760 && maxBoxH <= 420) {
      pxScale = 1;
    } else if (maxBoxW <= 1960 && maxBoxH <= 1080) {
      pxScale = 2;
    } else {
      pxScale = 3;
    }

    final int hAlign = pxScale == 3 ? 2 : (pxScale == 2 ? 3 : 6);
    final fbW = (maxBoxW ~/ pxScale).clamp(48, 960);
    final rawFbH = (maxBoxH ~/ pxScale).clamp(24, 540);
    final fbH = max<int>(24, (rawFbH ~/ hAlign) * hAlign);
    final outW = fbW * pxScale;
    final outH = fbH * pxScale;

    final usedCols = (outW / cw).ceil().clamp(1, termCols);
    final usedRows = (outH / ch).ceil().clamp(1, termRows);
    final padCols = max<int>(0, (termCols - usedCols) ~/ 2);
    final padRows = max<int>(0, (termRows - usedRows) ~/ 2);
    final baseRow = targetRow + padRows;
    final baseCol = targetCol + padCols;

    renderSceneToBuffer(
      scene,
      termCols: termCols,
      termRows: termRows,
      overrideFbW: fbW,
      overrideFbH: fbH,
      hitOffsetCol: padCols,
      hitOffsetRow: padRows,
      hitCols: usedCols,
      hitRows: usedRows,
      sixelClean: true,
    );

    final pxCount = _fbW * _fbH;
    final canPartial = allowDirtyRect &&
        _prevSixelValid &&
        _prevSixelW == _fbW &&
        _prevSixelH == _fbH &&
        _prevSixelScale == pxScale &&
        _prevSixelRow == baseRow &&
        _prevSixelCol == baseCol &&
        _prevSixelBuf.length >= pxCount;

    if (canPartial) {
      // Helper: snaps any dirty fb sub-box [bx0..bx1, by0..by1] to exact cell & pxScale bounds.
      ({int cRow, int cCol, int sx0, int sy0, int sx1, int sy1, int area}) snapRect(
        int bx0,
        int by0,
        int bx1,
        int by1,
      ) {
        var cellCol0 = (bx0 * pxScale) ~/ cw;
        while (cellCol0 > 0 && (cellCol0 * cw) % pxScale != 0) {
          cellCol0--;
        }
        var cellRow0 = (by0 * pxScale) ~/ ch;
        while (cellRow0 > 0 && (cellRow0 * ch) % pxScale != 0) {
          cellRow0--;
        }
        final sx0 = ((cellCol0 * cw) ~/ pxScale).clamp(0, _fbW - 1);
        final sy0 = ((cellRow0 * ch) ~/ pxScale).clamp(0, _fbH - 1);
        final sx1 = (bx1 + 1).clamp(sx0 + 1, _fbW);
        final rawH = (by1 + 1 - sy0).clamp(1, _fbH - sy0);
        final alignedH =
            (((rawH + hAlign - 1) ~/ hAlign) * hAlign).clamp(hAlign, _fbH - sy0);
        final sy1 = (sy0 + alignedH).clamp(sy0 + 1, _fbH);
        return (
          cRow: cellRow0,
          cCol: cellCol0,
          sx0: sx0,
          sy0: sy0,
          sx1: sx1,
          sy1: sy1,
          area: (sx1 - sx0) * (sy1 - sy0),
        );
      }

      // Fast top-down & bottom-up scan finds vertical dirty span while skipping static rows!
      var dMinY = _fbH;
      var dMaxY = -1;
      for (var y = 0; y < _fbH; y++) {
        final rowOff = y * _fbW;
        for (var x = 0; x < _fbW; x++) {
          if (_colorBuf[rowOff + x] != _prevSixelBuf[rowOff + x]) {
            dMinY = y;
            break;
          }
        }
        if (dMinY < _fbH) break;
      }

      if (dMinY >= _fbH) {
        _lastDirtyPixels = 0;
        return '';
      }

      for (var y = _fbH - 1; y >= dMinY; y--) {
        final rowOff = y * _fbW;
        for (var x = 0; x < _fbW; x++) {
          if (_colorBuf[rowOff + x] != _prevSixelBuf[rowOff + x]) {
            dMaxY = y;
            break;
          }
        }
        if (dMaxY >= 0) break;
      }

      // Track both global X span AND disjoint left/right island boxes (player vs shelf/held item!)
      final midX = (_fbW * 48) ~/ 100;
      var dMinX = _fbW;
      var dMaxX = -1;
      var lMinX = _fbW, lMaxX = -1, lMinY = _fbH, lMaxY = -1;
      var rMinX = _fbW, rMaxX = -1, rMinY = _fbH, rMaxY = -1;
      for (var y = dMinY; y <= dMaxY; y++) {
        final rowOff = y * _fbW;
        for (var x = 0; x < _fbW; x++) {
          if (_colorBuf[rowOff + x] != _prevSixelBuf[rowOff + x]) {
            if (x < dMinX) dMinX = x;
            if (x > dMaxX) dMaxX = x;
            if (x < midX) {
              if (x < lMinX) lMinX = x;
              if (x > lMaxX) lMaxX = x;
              if (y < lMinY) lMinY = y;
              if (y > lMaxY) lMaxY = y;
            } else {
              if (x < rMinX) rMinX = x;
              if (x > rMaxX) rMaxX = x;
              if (y < rMinY) rMinY = y;
              if (y > rMaxY) rMaxY = y;
            }
          }
        }
      }

      final single = snapRect(dMinX, dMinY, dMaxX, dMaxY);

      // If BOTH left player disc AND right shelf/held item moved with empty space between,
      // emit two tight dirty Sixel patches instead of one giant box covering the empty gap!
      if (lMaxX >= lMinX && rMaxX >= rMinX) {
        final leftR = snapRect(lMinX, lMinY, lMaxX, lMaxY);
        final rightR = snapRect(rMinX, rMinY, rMaxX, rMaxY);
        final dualArea = leftR.area + rightR.area;
        if (leftR.sx1 <= rightR.sx0 &&
            dualArea * 100 < single.area * 76 &&
            dualArea * 100 < pxCount * 82) {
          for (var y = leftR.sy0; y < leftR.sy1; y++) {
            final off = y * _fbW;
            _prevSixelBuf.setRange(off + leftR.sx0, off + leftR.sx1, _colorBuf, off + leftR.sx0);
          }
          for (var y = rightR.sy0; y < rightR.sy1; y++) {
            final off = y * _fbW;
            _prevSixelBuf.setRange(off + rightR.sx0, off + rightR.sx1, _colorBuf, off + rightR.sx0);
          }
          _lastDirtyPixels = dualArea;
          final sLeft = encodeBufferToSixel(
            pixelScale: pxScale,
            targetRow: baseRow + leftR.cRow,
            targetCol: baseCol + leftR.cCol,
            subX0: leftR.sx0,
            subY0: leftR.sy0,
            subX1: leftR.sx1,
            subY1: leftR.sy1,
          );
          final sRight = encodeBufferToSixel(
            pixelScale: pxScale,
            targetRow: baseRow + rightR.cRow,
            targetCol: baseCol + rightR.cCol,
            subX0: rightR.sx0,
            subY0: rightR.sy0,
            subX1: rightR.sx1,
            subY1: rightR.sy1,
          );
          return '$sLeft$sRight';
        }
      }

      if (single.area * 100 < pxCount * 82) {
        for (var y = single.sy0; y < single.sy1; y++) {
          final off = y * _fbW;
          _prevSixelBuf.setRange(off + single.sx0, off + single.sx1, _colorBuf, off + single.sx0);
        }
        _lastDirtyPixels = single.area;
        return encodeBufferToSixel(
          pixelScale: pxScale,
          targetRow: baseRow + single.cRow,
          targetCol: baseCol + single.cCol,
          subX0: single.sx0,
          subY0: single.sy0,
          subX1: single.sx1,
          subY1: single.sy1,
        );
      }
    }

    if (_prevSixelBuf.length < pxCount) {
      _prevSixelBuf = Uint32List(pxCount);
    }
    _prevSixelBuf.setRange(0, pxCount, _colorBuf);
    _prevSixelValid = true;
    _prevSixelW = _fbW;
    _prevSixelH = _fbH;
    _prevSixelScale = pxScale;
    _prevSixelRow = baseRow;
    _prevSixelCol = baseCol;
    _lastDirtyPixels = pxCount;

    return encodeBufferToSixel(
      pixelScale: pxScale,
      targetRow: baseRow,
      targetCol: baseCol,
    );
  }

  /// Renders the complete 3D scene at locked razor-sharp 24-bit RGB24 HD resolution
  /// and returns a zlib-compressed, flicker-free in-place Kitty Graphics overlay.
  String renderSceneKitty(
    PsxSceneSnapshot scene, {
    required int termCols,
    required int termRows,
    required int cellPxW,
    required int cellPxH,
    required int targetRow,
    required int targetCol,
  }) {
    final isVinyl = scene.deckMode == PsxDeckMode.vinyl;
    final vpPxW = max(48, termCols * cellPxW.clamp(6, 24));
    final vpPxH = max(24, termRows * cellPxH.clamp(10, 48));
    final capW = isVinyl ? 840 : 720;
    final capH = isVinyl ? 468 : 400;
    final scale = max<double>(1.0, max(vpPxW / capW, vpPxH / capH));
    final fbW = max<int>(48, (vpPxW / scale).round());
    final fbH = max<int>(24, (vpPxH / scale).round());

    renderSceneToBuffer(
      scene,
      termCols: termCols,
      termRows: termRows,
      overrideFbW: fbW,
      overrideFbH: fbH,
      sixelClean: true,
    );
    return encodeBufferToKitty(
      cols: termCols,
      rows: termRows,
      targetRow: targetRow,
      targetCol: targetCol,
    );
  }

  void _renderAlbumCaseOrSleeve({
    required Mat4 caseModel,
    required Mat4 vp,
    required bool isVinyl,
    required bool hdMode,
    required bool snapToGrid,
    required double openT,
    required bool discInside,
    required PsxTexture frontTexture,
    required PsxTexture? backTexture,
    required int spineR,
    required int spineG,
    required int spineB,
    required bool selected,
    required double coverShade,
    required int albumIndex,
    required int termCols,
    required int termRows,
    required bool recordDiscHitbox,
  }) {
    const caseDiscBounds = <Vec3>[
      Vec3(-0.46, -0.46, 0.04),
      Vec3(0.46, -0.46, 0.04),
      Vec3(0.46, 0.46, 0.04),
      Vec3(-0.46, 0.46, 0.04),
    ];

    if (isVinyl) {
      // Cardboard 12" LP sleeve (front HD cover + back tracklist cover + sliding HD vinyl!)
      renderMesh(
        _vinylSleeveBodyMesh,
        model: caseModel,
        viewProj: vp,
        snapToGrid: snapToGrid,
        hdMode: hdMode,
        tintR: (0.42 + (spineR / 255.0) * 0.58) * (selected ? 1.15 : 0.88),
        tintG: (0.42 + (spineG / 255.0) * 0.58) * (selected ? 1.15 : 0.88),
        tintB: (0.42 + (spineB / 255.0) * 0.58) * (selected ? 1.15 : 0.88),
      );
      renderMesh(
        _vinylSleeveCoverMesh,
        model: caseModel,
        viewProj: vp,
        texture: frontTexture,
        snapToGrid: false,
        filterTexture: true,
        perspectiveCorrect: true,
        hdMode: hdMode,
        tintR: coverShade,
        tintG: coverShade,
        tintB: coverShade,
      );
      if (backTexture != null) {
        renderMesh(
          _vinylSleeveBackCoverMesh,
          model: caseModel,
          viewProj: vp,
          texture: backTexture,
          snapToGrid: false,
          filterTexture: true,
          perspectiveCorrect: true,
          hdMode: hdMode,
          tintR: coverShade,
          tintG: coverShade,
          tintB: coverShade,
        );
      }

      if (openT > 0.05 && discInside) {
        final slideX = 0.08 + openT * 0.60;
        final sleeveDiscModel = caseModel *
            Mat4.translation(slideX, 0.0, -0.015) *
            Mat4.rotationX(pi * 0.5) *
            Mat4.scale(0.46, 0.46, 0.46);
        renderMesh(
          _vinylTopMesh,
          model: sleeveDiscModel,
          viewProj: vp,
          texture: frontTexture,
          snapToGrid: false,
          filterTexture: true,
          perspectiveCorrect: true,
          hdMode: hdMode,
          isVinylSideA: true,
          sheenPhase: 0.4 + openT * 0.8,
        );
        renderMesh(
          _vinylBottomMesh,
          model: sleeveDiscModel,
          viewProj: vp,
          texture: frontTexture,
          snapToGrid: false,
          filterTexture: true,
          perspectiveCorrect: true,
          hdMode: hdMode,
          isVinylSideB: true,
          sheenPhase: 0.4 + openT * 0.8,
        );
        if (recordDiscHitbox && albumIndex >= 0 && openT > 0.25) {
          _recordHitBox(
            kind: PsxHitKind.caseDisc,
            localCorners: caseDiscBounds,
            model: caseModel * Mat4.translation(slideX + 0.14, 0.0, 0.02),
            viewProj: vp,
            termCols: termCols,
            termRows: termRows,
            albumIndex: albumIndex,
          );
        }
      }
    } else {
      // CD Jewel Case: recessed tray + back tracklist cover + seated CD + zero-Z-fight hinged door
      final bodyBoost = selected ? 1.20 : 0.88;
      renderMesh(
        _jewelCaseTrayMesh,
        model: caseModel,
        viewProj: vp,
        snapToGrid: snapToGrid,
        hdMode: hdMode,
        tintR: (0.45 + (spineR / 255.0) * 0.60) * bodyBoost,
        tintG: (0.45 + (spineG / 255.0) * 0.60) * bodyBoost,
        tintB: (0.45 + (spineB / 255.0) * 0.60) * bodyBoost,
      );
      if (backTexture != null) {
        renderMesh(
          _jewelCaseBackCoverMesh,
          model: caseModel,
          viewProj: vp,
          texture: backTexture,
          snapToGrid: false,
          filterTexture: true,
          perspectiveCorrect: true,
          hdMode: hdMode,
          tintR: coverShade,
          tintG: coverShade,
          tintB: coverShade,
        );
      }

      if (openT > 0.08 && discInside) {
        final trayDiscModel = caseModel *
            Mat4.translation(0.04, 0.0, 0.015) *
            Mat4.rotationX(pi * 0.5) *
            Mat4.scale(0.45, 0.45, 0.45);
        renderMesh(
          _discTopMesh,
          model: trayDiscModel,
          viewProj: vp,
          texture: frontTexture,
          snapToGrid: false,
          filterTexture: true,
          perspectiveCorrect: true,
          hdMode: hdMode,
          isDiscLabel: true,
        );
        if (recordDiscHitbox && albumIndex >= 0 && openT > 0.30) {
          _recordHitBox(
            kind: PsxHitKind.caseDisc,
            localCorners: caseDiscBounds,
            model: caseModel * Mat4.translation(0.04, 0.0, 0.03),
            viewProj: vp,
            termCols: termCols,
            termRows: termRows,
            albumIndex: albumIndex,
          );
        }
      }

      final doorModel = caseModel *
          Mat4.translation(-0.48, 0.0, 0.068) *
          Mat4.rotationY(-openT * 2.05);
      renderMesh(
        _jewelCaseDoorMesh,
        model: doorModel,
        viewProj: vp,
        snapToGrid: snapToGrid,
        hdMode: hdMode,
        tintR: selected ? 1.12 : 0.90,
        tintG: selected ? 1.12 : 0.90,
        tintB: selected ? 1.12 : 0.90,
      );
      renderMesh(
        _jewelCaseCoverMesh,
        model: doorModel,
        viewProj: vp,
        texture: frontTexture,
        snapToGrid: false,
        filterTexture: true,
        perspectiveCorrect: true,
        hdMode: hdMode,
        tintR: coverShade,
        tintG: coverShade,
        tintB: coverShade,
      );
    }
  }

  void _renderCdDeckStaticBase(
    PsxSceneSnapshot scene, {
    required Mat4 playerModel,
    required Mat4 vp,
    required int termCols,
    required int termRows,
  }) {
    // 1. CD Player Main Chassis + clickable disc bay hitbox
    renderMesh(
      _chassisMesh,
      model: playerModel,
      viewProj: vp,
      snapToGrid: scene.snapToGrid,
    );
    _recordHitBox(
      kind: PsxHitKind.playerBay,
      localCorners: const <Vec3>[
        Vec3(-1.25, 0.10, -1.20),
        Vec3(1.25, 0.10, -1.20),
        Vec3(1.25, 0.42, 0.95),
        Vec3(-1.25, 0.42, 0.95),
      ],
      model: playerModel,
      viewProj: vp,
      termCols: termCols,
      termRows: termRows,
    );

    // 2. Physical Front Buttons
    _renderDeckButtons(scene, playerModel, vp, termCols, termRows);

    // 3. Dynamic Mini LCD Screen on front bevel
    final lcdTexture = _buildLcdTexture(
      scene.lcdLine1,
      scene.lcdLine2,
      scene.audioEnergy,
      scene.isPlaying,
    );
    renderMesh(
      _lcdMesh,
      model: playerModel,
      viewProj: vp,
      texture: lcdTexture,
      snapToGrid: false,
      perspectiveCorrect: true,
    );
  }

  void _renderCdDeckDynamicTop(
    PsxSceneSnapshot scene, {
    required Mat4 playerModel,
    required Mat4 vp,
    required int termCols,
    required int termRows,
  }) {
    // 4. Rotating Center Spindle inside the disc well
    final spindleModel = playerModel *
        Mat4.translation(0.0, 0.30, -0.06) *
        Mat4.rotationY(scene.spindleSpinRad);
    renderMesh(
      _spindleMesh,
      model: spindleModel,
      viewProj: vp,
      snapToGrid: scene.snapToGrid,
    );

    // 5. 3D CD Disc (mipmapped & perspective-correct so spinning art stays crystal clear!)
    if (scene.discVisible) {
      final Mat4 discModel;
      if (scene.discSeatedOnSpindle && !scene.isInspectingDisc) {
        discModel = playerModel *
            Mat4.translation(0.0, 0.338, -0.06) *
            Mat4.rotationY(scene.discSpinRad);
      } else {
        final s = scene.discScale.clamp(0.4, 1.8);
        discModel = Mat4.translation(
              scene.discPosition.x,
              scene.discPosition.y,
              scene.discPosition.z,
            ) *
            Mat4.rotationX(scene.discTiltX) *
            Mat4.rotationZ(scene.discTiltZ) *
            Mat4.rotationY(scene.discSpinRad) *
            Mat4.scale(s, s, s);
      }
      final discTex = scene.discTexture ??
          PsxTexture.procedural(title: 'SHIROKIY', artist: 'PSX CD', size: 128);
      renderMesh(
        _discTopMesh,
        model: discModel,
        viewProj: vp,
        texture: discTex,
        snapToGrid: false,
        filterTexture: true,
        perspectiveCorrect: true,
        isDiscLabel: true,
        iridescentSheen: scene.isPlaying || scene.isSeeking || scene.isInspectingDisc,
        sheenPhase: scene.discSpinRad,
      );
      renderMesh(
        _discBottomMesh,
        model: discModel,
        viewProj: vp,
        snapToGrid: false,
        perspectiveCorrect: true,
        isOpticalDataSide: true,
        sheenPhase: scene.discSpinRad + scene.discTiltX * 1.8 + scene.discTiltZ * 1.4,
      );

      if (scene.isInspectingDisc) {
        _recordHitBox(
          kind: PsxHitKind.heldDisc,
          localCorners: const <Vec3>[
            Vec3(-1.08, -0.10, -1.08),
            Vec3(1.08, -0.10, -1.08),
            Vec3(1.08, 0.10, 1.08),
            Vec3(-1.08, 0.10, 1.08),
          ],
          model: discModel,
          viewProj: vp,
          termCols: termCols,
          termRows: termRows,
        );
      }
    }

    // 6. Articulated Hinged Top Lid
    final lidAngleRad = -scene.lidOpenProgress.clamp(0.0, 1.0) * 1.18;
    final lidModel = playerModel *
        Mat4.translation(0.0, 0.32, -1.26) *
        Mat4.rotationX(lidAngleRad) *
        Mat4.translation(0.0, 0.0, 1.26);
    renderMesh(
      _lidMesh,
      model: lidModel,
      viewProj: vp,
      snapToGrid: scene.snapToGrid,
    );
  }

  void _renderVinylDeckStaticBase(
    PsxSceneSnapshot scene, {
    required Mat4 playerModel,
    required Mat4 vp,
    required int termCols,
    required int termRows,
  }) {
    // 1. Technics SL-1200X Walnut + Gunmetal Plinth (HD TrueColor, zero vertex jitter!)
    renderMesh(
      _turntablePlinthMesh,
      model: playerModel,
      viewProj: vp,
      snapToGrid: false,
      hdMode: true,
    );
    _recordHitBox(
      kind: PsxHitKind.playerBay,
      localCorners: const <Vec3>[
        Vec3(-1.45, 0.10, -1.25),
        Vec3(1.15, 0.10, -1.25),
        Vec3(1.15, 0.44, 1.05),
        Vec3(-1.45, 0.44, 1.05),
      ],
      model: playerModel,
      viewProj: vp,
      termCols: termCols,
      termRows: termRows,
    );

    // 2. Deck Controls + Mini LCD (RPM / Track)
    _renderDeckButtons(scene, playerModel, vp, termCols, termRows, hdMode: true);
    final lcdTexture = _buildLcdTexture(
      scene.lcdLine1,
      scene.lcdLine2,
      scene.audioEnergy,
      scene.isPlaying,
    );
    renderMesh(
      _lcdMesh,
      model: playerModel,
      viewProj: vp,
      texture: lcdTexture,
      snapToGrid: false,
      perspectiveCorrect: true,
      hdMode: true,
    );
  }

  void _renderVinylDeckDynamicTop(
    PsxSceneSnapshot scene, {
    required Mat4 playerModel,
    required Mat4 vp,
    required int termCols,
    required int termRows,
  }) {
    // 3. Rotating Machined-Aluminum Strobe Platter + Slipmat
    final platterModel = playerModel *
        Mat4.translation(-0.22, 0.25, -0.04) *
        Mat4.rotationY(scene.spindleSpinRad);
    renderMesh(
      _turntablePlatterMesh,
      model: platterModel,
      viewProj: vp,
      snapToGrid: false,
      hdMode: true,
    );

    // 4. 12" Glossy Black Grooved Vinyl LP Record (HD TrueColor large center cover label!)
    if (scene.discVisible) {
      final Mat4 vinylModel;
      if (scene.discSeatedOnSpindle && !scene.isInspectingDisc) {
        vinylModel = playerModel *
            Mat4.translation(-0.22, 0.34, -0.04) *
            Mat4.rotationY(scene.discSpinRad);
      } else {
        final s = scene.discScale.clamp(0.4, 1.8);
        vinylModel = Mat4.translation(
              scene.discPosition.x,
              scene.discPosition.y,
              scene.discPosition.z,
            ) *
            Mat4.rotationX(scene.discTiltX) *
            Mat4.rotationZ(scene.discTiltZ) *
            Mat4.rotationY(scene.discSpinRad) *
            Mat4.scale(s, s, s);
      }
      final discTex = scene.discTexture ??
          PsxTexture.procedural(title: 'SHIROKIY', artist: 'VINYL LP', size: 128);
      renderMesh(
        _vinylTopMesh,
        model: vinylModel,
        viewProj: vp,
        texture: discTex,
        snapToGrid: false,
        filterTexture: true,
        perspectiveCorrect: true,
        hdMode: true,
        isVinylSideA: true,
        sheenPhase: scene.discSpinRad + scene.discTiltX * 0.9,
      );
      renderMesh(
        _vinylBottomMesh,
        model: vinylModel,
        viewProj: vp,
        texture: discTex,
        snapToGrid: false,
        filterTexture: true,
        perspectiveCorrect: true,
        hdMode: true,
        isVinylSideB: true,
        sheenPhase: scene.discSpinRad + scene.discTiltX * 1.2 + scene.discTiltZ,
      );

      if (scene.isInspectingDisc) {
        _recordHitBox(
          kind: PsxHitKind.heldDisc,
          localCorners: const <Vec3>[
            Vec3(-1.18, -0.10, -1.18),
            Vec3(1.18, -0.10, -1.18),
            Vec3(1.18, 0.10, 1.18),
            Vec3(-1.18, 0.10, 1.18),
          ],
          model: vinylModel,
          viewProj: vp,
          termCols: termCols,
          termRows: termRows,
        );
      }
    }

    // 5. Chrome Gimbal Tonearm Base + Articulated Swinging S-Shaped Tonearm
    final toneBaseModel = playerModel * Mat4.translation(1.14, 0.30, -0.84);
    renderMesh(
      _tonearmBaseMesh,
      model: toneBaseModel,
      viewProj: vp,
      snapToGrid: false,
      hdMode: true,
    );

    final armT = scene.tonearmProgress.clamp(0.0, 1.0);
    final targetGrooveYaw = 0.48 + scene.trackProgress.clamp(0.0, 1.0) * 0.24;
    final armYaw = 0.04 + armT * (targetGrooveYaw - 0.04);
    final armLift = -sin(armT * pi) * 0.16;
    final toneArmModel = toneBaseModel *
        Mat4.translation(0.0, 0.14, 0.0) *
        Mat4.rotationY(armYaw) *
        Mat4.rotationX(armLift);
    renderMesh(
      _tonearmArmMesh,
      model: toneArmModel,
      viewProj: vp,
      snapToGrid: false,
      hdMode: true,
    );
  }

  void _renderDeckButtons(
    PsxSceneSnapshot scene,
    Mat4 playerModel,
    Mat4 vp,
    int termCols,
    int termRows, {
    bool hdMode = false,
  }) {
    for (final entry in _buttonMeshes.entries) {
      final isPressed = entry.key == scene.activeButton ||
          (entry.key == PsxButtonId.play && scene.isPlaying) ||
          (entry.key == PsxButtonId.pause && scene.isPaused);
      final pressOffset = isPressed ? -0.025 : 0.0;
      final btnModel = playerModel * Mat4.translation(0, pressOffset, 0);
      renderMesh(
        entry.value,
        model: btnModel,
        viewProj: vp,
        snapToGrid: !hdMode && scene.snapToGrid,
        hdMode: hdMode,
        tintR: isPressed ? 1.35 : 1.0,
        tintG: isPressed ? 1.45 : 1.0,
        tintB: isPressed ? 1.25 : 1.0,
      );
      final bounds = _buttonBounds[entry.key];
      if (bounds != null) {
        _recordHitBox(
          kind: PsxHitKind.button,
          localCorners: bounds,
          model: btnModel,
          viewProj: vp,
          termCols: termCols,
          termRows: termRows,
          button: entry.key,
        );
      }
    }
  }

  void _recordHitBox({
    required PsxHitKind kind,
    required List<Vec3> localCorners,
    required Mat4 model,
    required Mat4 viewProj,
    required int termCols,
    required int termRows,
    int? albumIndex,
    PsxButtonId? button,
  }) {
    if (termCols <= 0 || termRows <= 0) return;
    final mvp = viewProj * model;
    var minU = 1e9;
    var maxU = -1e9;
    var minV = 1e9;
    var maxV = -1e9;
    var depthSum = 0.0;
    var count = 0;

    for (final pt in localCorners) {
      final clip = mvp.transformPoint(pt);
      if (clip.w <= 0.20) continue;
      final invW = 1.0 / clip.w;
      final u = (clip.x * invW + 1.0) * 0.5;
      final v = (1.0 - clip.y * invW) * 0.5;
      if (u < minU) minU = u;
      if (u > maxU) maxU = u;
      if (v < minV) minV = v;
      if (v > maxV) maxV = v;
      depthSum += clip.z * invW;
      count++;
    }
    if (count == 0) return;
    if (maxU < 0.0 || minU > 1.0 || maxV < 0.0 || minV > 1.0) return;

    final hc = _hitCols > 0 ? _hitCols : termCols;
    final hr = _hitRows > 0 ? _hitRows : termRows;
    final minCol = (_hitOffsetCol + (minU * hc).floor()).clamp(0, termCols - 1);
    final maxCol = (_hitOffsetCol + (maxU * hc).ceil()).clamp(minCol, termCols - 1);
    final minRow = (_hitOffsetRow + (minV * hr).floor()).clamp(0, termRows - 1);
    final maxRow = (_hitOffsetRow + (maxV * hr).ceil()).clamp(minRow, termRows - 1);

    _hitRegions.add(
      PsxHitRegion(
        kind: kind,
        minCol: minCol,
        maxCol: maxCol,
        minRow: minRow,
        maxRow: maxRow,
        depth: depthSum / count,
        albumIndex: albumIndex,
        button: button,
      ),
    );
  }

  /// Transforms, culls, vertex-snaps, and rasterizes a single [PsxMesh].
  void renderMesh(
    PsxMesh mesh, {
    required Mat4 model,
    required Mat4 viewProj,
    PsxTexture? texture,
    bool snapToGrid = true,
    double? overrideSnapGrid,
    bool filterTexture = false,
    bool perspectiveCorrect = false,
    bool hdMode = false,
    bool isDiscLabel = false,
    bool isOpticalDataSide = false,
    bool isVinylSideA = false,
    bool isVinylSideB = false,
    double tintR = 1.0,
    double tintG = 1.0,
    double tintB = 1.0,
    bool iridescentSheen = false,
    double sheenPhase = 0.0,
  }) {
    final mvp = viewProj * model;
    final light = _lightDir.normalized();
    final vCount = mesh.vertices.length;

    if (_vSx.length < vCount) {
      _vSx = Float64List(vCount);
      _vSy = Float64List(vCount);
      _vSz = Float64List(vCount);
      _vSw = Float64List(vCount);
      _vInvW = Float64List(vCount);
      _vShade = Float64List(vCount);
    }
    final sx = _vSx;
    final sy = _vSy;
    final sz = _vSz;
    final sw = _vSw;
    final invWs = _vInvW;
    final shade = _vShade;

    final halfW = _fbW * 0.5;
    final halfH = _fbH * 0.5;
    final snap = max(0.25, overrideSnapGrid ?? vertexSnapGrid);

    for (var i = 0; i < vCount; i++) {
      final v = mesh.vertices[i];
      final clip = mvp.transformPoint(v.pos);
      sw[i] = clip.w;
      if (clip.w <= 0.20) {
        sz[i] = -1.0;
        invWs[i] = 1.0;
        continue;
      }
      final invW = 1.0 / clip.w;
      invWs[i] = invW;
      var px = (clip.x * invW + 1.0) * halfW;
      var py = (1.0 - clip.y * invW) * halfH;
      if (snapToGrid) {
        // Authentic PSX vertex jitter / sub-pixel snapping on 3D hardware polygons
        px = (px / snap).roundToDouble() * snap;
        py = (py / snap).roundToDouble() * snap;
      }
      sx[i] = px;
      sy[i] = py;
      sz[i] = clip.z * invW;

      final wn = model.transformVector(v.normal).normalized();
      final ndl = wn.dot(light).clamp(0.0, 1.0);
      shade[i] = (isDiscLabel || isVinylSideA || isVinylSideB)
          ? (0.88 + ndl * 0.14)
          : (0.38 + ndl * 0.70);
    }

    for (final tri in mesh.triangles) {
      final i0 = tri.i0;
      final i1 = tri.i1;
      final i2 = tri.i2;
      if (sw[i0] <= 0.20 || sw[i1] <= 0.20 || sw[i2] <= 0.20) continue;

      final x0 = sx[i0];
      final y0 = sy[i0];
      final x1 = sx[i1];
      final y1 = sy[i1];
      final x2 = sx[i2];
      final y2 = sy[i2];

      // Backface culling via 2D screen-space signed area
      final area = (x1 - x0) * (y2 - y0) - (y1 - y0) * (x2 - x0);
      if (area.abs() < 1e-4) continue;
      if (!tri.doubleSided && area > 0) continue;

      final minX = max(0, min(x0, min(x1, x2)).floor());
      final maxX = min(_fbW - 1, max(x0, max(x1, x2)).ceil());
      final minY = max(0, min(y0, min(y1, y2)).floor());
      final maxY = min(_fbH - 1, max(y0, max(y1, y2)).ceil());
      if (minX > maxX || minY > maxY) continue;

      final v0 = mesh.vertices[i0];
      final v1 = mesh.vertices[i1];
      final v2 = mesh.vertices[i2];
      final z0 = sz[i0];
      final z1 = sz[i1];
      final z2 = sz[i2];
      final iw0 = invWs[i0];
      final iw1 = invWs[i1];
      final iw2 = invWs[i2];
      final l0 = tri.unlit ? 1.0 : shade[i0];
      final l1 = tri.unlit ? 1.0 : shade[i1];
      final l2 = tri.unlit ? 1.0 : shade[i2];
      final invArea = 1.0 / area;
      final useTex = tri.textured && texture != null;
      final ditherAmt =
          (isDiscLabel || isVinylSideA || isVinylSideB || filterTexture)
              ? 0.16
              : 0.35;

      // Estimate texels-per-screen-pixel & select mipmap level ONCE per triangle!
      ({int w, int h, Uint32List px})? mip;
      if (useTex && filterTexture) {
        final uvArea = ((v1.u - v0.u) * (v2.v - v0.v) -
                    (v1.v - v0.v) * (v2.u - v0.u))
                .abs() *
            0.5;
        final scrArea = max(1.0, area.abs() * 0.5);
        final mipBias = isVinylSideA ? 0.65 : (hdMode ? 0.72 : 1.0);
        final texelsPerPixel =
            sqrt((uvArea * texture.width * texture.height) / scrArea) * mipBias;
        mip = texture.selectMipLevel(texelsPerPixel);
      }

      final needsRadial =
          isOpticalDataSide || isDiscLabel || isVinylSideA || isVinylSideB;
      final needsUv = useTex || needsRadial;
      final dw0dx = (y1 - y2) * invArea;
      final dw1dx = (y2 - y0) * invArea;
      final startCx = minX + 0.5;

      // Ultra-fast flat-shaded triangle path (~85% of scene geometry: chassis, lid,
      // shelf rack, vinyl crate, plinth, buttons, case trays/frames): 1 integer store
      // per pixel + incremental depth + immediate scanline exit across ALL backends!
      if (!needsUv &&
          v0.r == v1.r &&
          v0.r == v2.r &&
          v0.g == v1.g &&
          v0.g == v2.g &&
          v0.b == v1.b &&
          v0.b == v2.b &&
          (l0 - l1).abs() < 1e-4 &&
          (l0 - l2).abs() < 1e-4) {
        final flatArgb = PsxTexture.packArgb(
          (v0.r * l0 * tintR).round().clamp(0, 255),
          (v0.g * l0 * tintG).round().clamp(0, 255),
          (v0.b * l0 * tintB).round().clamp(0, 255),
        );
        final dw2dx = -(dw0dx + dw1dx);
        final dzdx = dw0dx * z0 + dw1dx * z1 + dw2dx * z2;
        for (var py = minY; py <= maxY; py++) {
          final cy = py + 0.5;
          final rowOff = py * _fbW;
          var w0 = ((x1 - startCx) * (y2 - cy) - (y1 - cy) * (x2 - startCx)) * invArea;
          var w1 = ((x2 - startCx) * (y0 - cy) - (y2 - cy) * (x0 - startCx)) * invArea;
          var w2 = 1.0 - w0 - w1;
          var depth = w0 * z0 + w1 * z1 + w2 * z2;
          var entered = false;
          for (var px = minX; px <= maxX; px++) {
            if (w0 >= -1e-4 && w1 >= -1e-4 && w2 >= -1e-4) {
              entered = true;
              if (depth >= -1.0 && depth <= 1.0) {
                final idx = rowOff + px;
                if (depth < _zBuf[idx]) {
                  _zBuf[idx] = depth;
                  _colorBuf[idx] = flatArgb;
                }
              }
            } else if (entered) {
              break;
            }
            w0 += dw0dx;
            w1 += dw1dx;
            w2 += dw2dx;
            depth += dzdx;
          }
        }
        continue;
      }

      // Ultra-fast unlit perspective-correct textured cover path (held CD boxes,
      // vinyl sleeves, back tracklists, shelf covers): incremental q/u/v/depth +
      // pre-selected mip + integer fixed-point bilinear!
      if (useTex &&
          !needsRadial &&
          tri.unlit &&
          perspectiveCorrect &&
          (hdMode || _sixelCleanRaster)) {
        final texPx = mip != null ? mip.px : texture.pixels;
        final texW = mip != null ? mip.w : texture.width;
        final texH = mip != null ? mip.h : texture.height;
        final useFilt = filterTexture;
        final dw2dx = -(dw0dx + dw1dx);
        final dzdx = dw0dx * z0 + dw1dx * z1 + dw2dx * z2;
        final u0w = v0.u * iw0;
        final u1w = v1.u * iw1;
        final u2w = v2.u * iw2;
        final v0w = v0.v * iw0;
        final v1w = v1.v * iw1;
        final v2w = v2.v * iw2;
        final dqdx = dw0dx * iw0 + dw1dx * iw1 + dw2dx * iw2;
        final dudx = dw0dx * u0w + dw1dx * u1w + dw2dx * u2w;
        final dvdx = dw0dx * v0w + dw1dx * v1w + dw2dx * v2w;
        final tR256 = (tintR * 256.0).round();
        final tG256 = (tintG * 256.0).round();
        final tB256 = (tintB * 256.0).round();
        final identityTint = (tR256 == 256 && tG256 == 256 && tB256 == 256);

        for (var py = minY; py <= maxY; py++) {
          final cy = py + 0.5;
          final rowOff = py * _fbW;
          var w0 = ((x1 - startCx) * (y2 - cy) - (y1 - cy) * (x2 - startCx)) * invArea;
          var w1 = ((x2 - startCx) * (y0 - cy) - (y2 - cy) * (x0 - startCx)) * invArea;
          var w2 = 1.0 - w0 - w1;
          var depth = w0 * z0 + w1 * z1 + w2 * z2;
          var q = w0 * iw0 + w1 * iw1 + w2 * iw2;
          var uOverW = w0 * u0w + w1 * u1w + w2 * u2w;
          var vOverW = w0 * v0w + w1 * v1w + w2 * v2w;
          var entered = false;
          for (var px = minX; px <= maxX; px++) {
            if (w0 >= -1e-4 && w1 >= -1e-4 && w2 >= -1e-4) {
              entered = true;
              if (depth >= -1.0 && depth <= 1.0) {
                final idx = rowOff + px;
                if (depth < _zBuf[idx]) {
                  final invQ = q > 1e-8 ? 1.0 / q : 1.0;
                  final u = uOverW * invQ;
                  final v = vOverW * invQ;
                  final int texel;
                  if (useFilt) {
                    texel = PsxTexture.sampleLevelBilinearFast(texPx, texW, texH, u, v);
                  } else {
                    final cu = u <= 0.0 ? 0.0 : (u >= 0.9999 ? 0.9999 : u);
                    final cv = v <= 0.0 ? 0.0 : (v >= 0.9999 ? 0.9999 : v);
                    texel = texPx[(cv * texH).toInt() * texW + (cu * texW).toInt()];
                  }
                  if (((texel >> 24) & 0xFF) >= 128) {
                    _zBuf[idx] = depth;
                    if (identityTint) {
                      _colorBuf[idx] = texel;
                    } else {
                      final r = (((texel >> 16) & 0xFF) * tR256) >> 8;
                      final g = (((texel >> 8) & 0xFF) * tG256) >> 8;
                      final b = ((texel & 0xFF) * tB256) >> 8;
                      _colorBuf[idx] = 0xFF000000 |
                          ((r > 255 ? 255 : r) << 16) |
                          ((g > 255 ? 255 : g) << 8) |
                          (b > 255 ? 255 : b);
                    }
                  }
                }
              }
            } else if (entered) {
              break;
            }
            w0 += dw0dx;
            w1 += dw1dx;
            w2 += dw2dx;
            depth += dzdx;
            q += dqdx;
            uOverW += dudx;
            vOverW += dvdx;
          }
        }
        continue;
      }

      // Precompute specular phase cosines ONCE per triangle (eliminates per-pixel atan2 & cos!)
      final vinylPhase = 0.65 - sheenPhase * 0.30;
      final cosVinylPhase = cos(vinylPhase);
      final sinVinylPhase = sin(vinylPhase);
      final cosRimPhase = cos(sheenPhase * 2.0);
      final sinRimPhase = sin(sheenPhase * 2.0);

      // Ultra-fast dedicated Vinyl LP (Side A / Side B) rasterizer:
      // incremental q/u/v/depth + r² thresholds (ZERO sqrt on center HD label!)
      // + algebraic bow-tie specular (ZERO atan2/cos/pow/sin!)
      if ((isVinylSideA || isVinylSideB) && perspectiveCorrect) {
        final texPx = mip != null ? mip.px : texture?.pixels;
        final texW = mip != null ? mip.w : (texture?.width ?? 1);
        final texH = mip != null ? mip.h : (texture?.height ?? 1);
        final hasArt = isVinylSideA && texPx != null;
        final accR = texture?.accentR ?? 228;
        final accG = texture?.accentG ?? 144;
        final accB = texture?.accentB ?? 76;
        final dw2dx = -(dw0dx + dw1dx);
        final dzdx = dw0dx * z0 + dw1dx * z1 + dw2dx * z2;
        final u0w = v0.u * iw0;
        final u1w = v1.u * iw1;
        final u2w = v2.u * iw2;
        final v0w = v0.v * iw0;
        final v1w = v1.v * iw1;
        final v2w = v2.v * iw2;
        final dqdx = dw0dx * iw0 + dw1dx * iw1 + dw2dx * iw2;
        final dudx = dw0dx * u0w + dw1dx * u1w + dw2dx * u2w;
        final dvdx = dw0dx * v0w + dw1dx * v1w + dw2dx * v2w;
        final litFixed = (((l0 + l1 + l2) / 3.0) * 256.0).round();
        const invArtScale = 1.0 / 0.58;

        for (var py = minY; py <= maxY; py++) {
          final cy = py + 0.5;
          final rowOff = py * _fbW;
          var w0 = ((x1 - startCx) * (y2 - cy) - (y1 - cy) * (x2 - startCx)) * invArea;
          var w1 = ((x2 - startCx) * (y0 - cy) - (y2 - cy) * (x0 - startCx)) * invArea;
          var w2 = 1.0 - w0 - w1;
          var depth = w0 * z0 + w1 * z1 + w2 * z2;
          var q = w0 * iw0 + w1 * iw1 + w2 * iw2;
          var uOverW = w0 * u0w + w1 * u1w + w2 * u2w;
          var vOverW = w0 * v0w + w1 * v1w + w2 * v2w;
          var entered = false;
          for (var px = minX; px <= maxX; px++) {
            if (w0 >= -1e-4 && w1 >= -1e-4 && w2 >= -1e-4) {
              entered = true;
              if (depth >= -1.0 && depth <= 1.0) {
                final idx = rowOff + px;
                if (depth < _zBuf[idx]) {
                  final invQ = q > 1e-8 ? 1.0 / q : 1.0;
                  final dx = uOverW * invQ - 0.5;
                  final dy = vOverW * invQ - 0.5;
                  final r2 = dx * dx + dy * dy;
                  _zBuf[idx] = depth;
                  if (r2 < 0.0841) {
                    // Inside r = 0.58 HD center cover label (ZERO sqrt!)
                    if (hasArt) {
                      final lu = 0.5 + dx * invArtScale;
                      final lv = 0.5 + dy * invArtScale;
                      final texel = PsxTexture.sampleLevelBilinearFast(
                        texPx,
                        texW,
                        texH,
                        lu,
                        lv,
                      );
                      final r = (((texel >> 16) & 0xFF) * litFixed) >> 8;
                      final g = (((texel >> 8) & 0xFF) * litFixed) >> 8;
                      final b = ((texel & 0xFF) * litFixed) >> 8;
                      _colorBuf[idx] = 0xFF000000 |
                          ((r > 255 ? 255 : r) << 16) |
                          ((g > 255 ? 255 : g) << 8) |
                          (b > 255 ? 255 : b);
                    } else if (r2 > 0.0361 && r2 < 0.0441) {
                      _colorBuf[idx] = 0xFFF0D074;
                    } else if (dy.abs() < 0.055) {
                      _colorBuf[idx] = 0xFF1A1A22;
                    } else {
                      _colorBuf[idx] = 0xFF000000 | (accR << 16) | (accG << 8) | accB;
                    }
                  } else if (r2 < 0.093025) {
                    // Cream paper rim (0.58..0.61)
                    _colorBuf[idx] = 0xFFE8E0CE;
                  } else if (r2 > 0.2328) {
                    // Outer dark bevel rim (> 0.965)
                    _colorBuf[idx] = 0xFF3A3C44;
                  } else {
                    // Glossy black micro-groove vinyl with algebraic bow-tie sheen!
                    final invR2 = 1.0 / r2;
                    final cos2 = (dx * dx - dy * dy) * invR2;
                    final sin2 = (2.0 * dx * dy) * invR2;
                    final c = cos2 * cosVinylPhase - sin2 * sinVinylPhase;
                    int shade = ((r2 * 44.0).toInt() & 1) == 0 ? 18 : 26;
                    if ((r2 > 0.126 && r2 < 0.133) || (r2 > 0.177 && r2 < 0.184)) {
                      shade = 36;
                    }
                    if (c > 0.35) {
                      final c2 = c * c;
                      final c4 = c2 * c2;
                      final sheen = (c4 * c2 * c * 92.0).toInt();
                      final r = shade + sheen;
                      final g = shade + 2 + sheen;
                      final b = shade + 8 + ((sheen * 11) >> 3);
                      _colorBuf[idx] = 0xFF000000 |
                          ((r > 255 ? 255 : r) << 16) |
                          ((g > 255 ? 255 : g) << 8) |
                          (b > 255 ? 255 : b);
                    } else {
                      _colorBuf[idx] =
                          0xFF000000 | (shade << 16) | ((shade + 2) << 8) | (shade + 8);
                    }
                  }
                }
              }
            } else if (entered) {
              break;
            }
            w0 += dw0dx;
            w1 += dw1dx;
            w2 += dw2dx;
            depth += dzdx;
            q += dqdx;
            uOverW += dudx;
            vOverW += dvdx;
          }
        }
        continue;
      }

      for (var py = minY; py <= maxY; py++) {
        final cy = py + 0.5;
        final rowOff = py * _fbW;
        var w0 = ((x1 - startCx) * (y2 - cy) - (y1 - cy) * (x2 - startCx)) * invArea;
        var w1 = ((x2 - startCx) * (y0 - cy) - (y2 - cy) * (x0 - startCx)) * invArea;
        var entered = false;
        for (var px = minX; px <= maxX; px++) {
          final curW0 = w0;
          final curW1 = w1;
          w0 += dw0dx;
          w1 += dw1dx;
          final w2 = 1.0 - curW0 - curW1;
          if (curW0 < -1e-4 || curW1 < -1e-4 || w2 < -1e-4) {
            if (entered) break;
            continue;
          }
          entered = true;

          final depth = curW0 * z0 + curW1 * z1 + w2 * z2;
          if (depth < -1.0 || depth > 1.0) continue;
          final idx = rowOff + px;
          if (depth >= _zBuf[idx]) continue;

          int baseR;
          int baseG;
          int baseB;
          double uvDx = 0.0;
          double uvDy = 0.0;
          double r2 = 0.0;
          double radial = 0.0;

          if (needsUv) {
            double u;
            double v;
            if (perspectiveCorrect) {
              final q0 = curW0 * iw0;
              final q1 = curW1 * iw1;
              final q2 = w2 * iw2;
              final qSum = q0 + q1 + q2;
              final invQ = qSum > 1e-8 ? 1.0 / qSum : 1.0;
              u = (q0 * v0.u + q1 * v1.u + q2 * v2.u) * invQ;
              v = (q0 * v0.v + q1 * v1.v + q2 * v2.v) * invQ;
            } else {
              u = curW0 * v0.u + curW1 * v1.u + w2 * v2.u;
              v = curW0 * v0.v + curW1 * v1.v + w2 * v2.v;
            }
            if (needsRadial) {
              uvDx = u - 0.5;
              uvDy = v - 0.5;
              r2 = uvDx * uvDx + uvDy * uvDy;
              radial = sqrt(r2) * 2.0;
            }

            if (isVinylSideA || isVinylSideB) {
              // 12" Glossy Black Micro-Groove Vinyl LP + Large HD Crisp Center Cover Label!
              const labelOuterR = 0.61;
              const labelArtR = 0.58;
              if (radial < labelOuterR) {
                if (radial > labelArtR) {
                  baseR = 232;
                  baseG = 224;
                  baseB = 206;
                } else if (isVinylSideA && texture != null) {
                  final lu = 0.5 + (uvDx * 2.0) / labelArtR * 0.5;
                  final lv = 0.5 + (uvDy * 2.0) / labelArtR * 0.5;
                  final texel = mip != null
                      ? PsxTexture.sampleLevelBilinearFast(mip.px, mip.w, mip.h, lu, lv)
                      : texture.sampleNearest(lu, lv);
                  baseR = (texel >> 16) & 0xFF;
                  baseG = (texel >> 8) & 0xFF;
                  baseB = texel & 0xFF;
                } else {
                  final accR = texture?.accentR ?? 228;
                  final accG = texture?.accentG ?? 144;
                  final accB = texture?.accentB ?? 76;
                  if (radial > 0.38 && radial < 0.42) {
                    baseR = 240;
                    baseG = 208;
                    baseB = 116;
                  } else if (uvDy.abs() < 0.055) {
                    baseR = 26;
                    baseG = 26;
                    baseB = 34;
                  } else {
                    baseR = accR;
                    baseG = accG;
                    baseB = accB;
                  }
                }
              } else if (radial > 0.965) {
                baseR = 58;
                baseG = 60;
                baseB = 68;
              } else {
                // Algebraic bow-tie anisotropic sheen (ZERO atan2, ZERO cos, ZERO pow!)
                final invR2 = r2 > 1e-8 ? 1.0 / r2 : 0.0;
                final cos2 = (uvDx * uvDx - uvDy * uvDy) * invR2;
                final sin2 = (2.0 * uvDx * uvDy) * invR2;
                final c = cos2 * cosVinylPhase - sin2 * sinVinylPhase;
                final double sheen;
                if (c > 0.0) {
                  final c2 = c * c;
                  final c4 = c2 * c2;
                  sheen = c4 * c2 * c;
                } else {
                  sheen = 0.0;
                }
                // Fast periodic triangle-wave micro-grooves (ZERO per-pixel sin()!)
                final gPhase = (radial * 15.6) % 1.0;
                final groove = (radial > 0.61)
                    ? ((gPhase < 0.5 ? gPhase * 4.0 - 1.0 : 3.0 - gPhase * 4.0) * 6.0)
                    : -4.0;
                final trackGap = ((radial - 0.72).abs() < 0.011 ||
                        (radial - 0.85).abs() < 0.011)
                    ? 15.0
                    : 0.0;
                baseR = (18 + groove + trackGap + sheen * 82).round();
                baseG = (20 + groove + trackGap + sheen * 88).round();
                baseB = (26 + groove + trackGap + sheen * 106).round();
              }
            } else if (isOpticalDataSide) {
              if (radial < 0.30 || radial > 0.94) {
                baseR = 178;
                baseG = 186;
                baseB = 198;
              } else {
                // Algebraic rainbow diffraction & specular on CD optical data underside!
                final invR2 = r2 > 1e-8 ? 1.0 / r2 : 0.0;
                final cos2 = (uvDx * uvDx - uvDy * uvDy) * invR2;
                final sin2 = (2.0 * uvDx * uvDy) * invR2;
                final c = cos2 * cosRimPhase - sin2 * sinRimPhase;
                final double spec;
                if (c > 0.0) {
                  final c2 = c * c;
                  spec = c2 * c2;
                } else {
                  spec = 0.0;
                }
                final huePhase = (cos2 * 0.7 + sin2 * 0.7 + radial * 1.45);
                final bR = sin(huePhase * 6.283);
                final bG = sin(huePhase * 6.283 + 2.09);
                final bB = sin(huePhase * 6.283 + 4.18);
                baseR = (132 + spec * 72 + bR * 48).round();
                baseG = (140 + spec * 78 + bG * 46).round();
                baseB = (164 + spec * 86 + bB * 58).round();
              }
            } else if (useTex) {
              // Crisp CD outer mirror rim + inner silver clamping ring framing the mipmapped cover art
              if (isDiscLabel && (radial > 0.94 || radial < 0.25)) {
                final rim = radial > 0.94 ? 210 : 176;
                baseR = rim;
                baseG = rim + 4;
                baseB = rim + 12;
              } else {
                final texel = mip != null
                    ? PsxTexture.sampleLevelBilinearFast(mip.px, mip.w, mip.h, u, v)
                    : texture.sampleNearest(u, v);
                if (((texel >> 24) & 0xFF) < 128) continue;
                baseR = (texel >> 16) & 0xFF;
                baseG = (texel >> 8) & 0xFF;
                baseB = texel & 0xFF;
              }
            } else {
              baseR = (curW0 * v0.r + curW1 * v1.r + w2 * v2.r).round();
              baseG = (curW0 * v0.g + curW1 * v1.g + w2 * v2.g).round();
              baseB = (curW0 * v0.b + curW1 * v1.b + w2 * v2.b).round();
            }
          } else {
            baseR = (curW0 * v0.r + curW1 * v1.r + w2 * v2.r).round();
            baseG = (curW0 * v0.g + curW1 * v1.g + w2 * v2.g).round();
            baseB = (curW0 * v0.b + curW1 * v1.b + w2 * v2.b).round();
          }

          final lit = curW0 * l0 + curW1 * l1 + w2 * l2;
          var r = (baseR * lit * tintR).round();
          var g = (baseG * lit * tintG).round();
          var b = (baseB * lit * tintB).round();

          if (iridescentSheen &&
              !isOpticalDataSide &&
              !isVinylSideA &&
              !isVinylSideB &&
              radial > 0.80) {
            final invR2 = r2 > 1e-8 ? 1.0 / r2 : 0.0;
            final cos2 = (uvDx * uvDx - uvDy * uvDy) * invR2;
            final sin2 = (2.0 * uvDx * uvDy) * invR2;
            final c = cos2 * cosRimPhase - sin2 * sinRimPhase;
            if (c > 0.0) {
              final c2 = c * c;
              final c4 = c2 * c2;
              final gleam = c4 * c4;
              r += (gleam * 25).round();
              g += (gleam * 30).round();
              b += (gleam * 38).round();
            }
          }

          _zBuf[idx] = depth;
          if (hdMode || _sixelCleanRaster) {
            _colorBuf[idx] = PsxTexture.packArgb(
              r.clamp(0, 255),
              g.clamp(0, 255),
              b.clamp(0, 255),
            );
          } else {
            _colorBuf[idx] = PsxTexture.packArgb(
              PsxTexture.quantizePsxChannel(r, px, py, ditherStrength: ditherAmt),
              PsxTexture.quantizePsxChannel(g, px, py, ditherStrength: ditherAmt),
              PsxTexture.quantizePsxChannel(b, px, py, ditherStrength: ditherAmt),
            );
          }
        }
      }
    }
  }

  /// Converts the internal RGB framebuffer into [termRows] TrueColor ANSI lines
  /// using Unicode upper half-blocks (`▀`), clamping strictly to [termCols].
  List<String> encodeToAnsiRows(int termCols, int termRows) {
    final cols = max(1, termCols);
    final rows = max(1, termRows);
    final out = List<String>.filled(rows, '', growable: false);

    for (var ty = 0; ty < rows; ty++) {
      final pyTop = ((ty * 2) * _fbH ~/ (rows * 2)).clamp(0, _fbH - 1);
      final pyBot = ((ty * 2 + 1) * _fbH ~/ (rows * 2)).clamp(0, _fbH - 1);
      final topOff = pyTop * _fbW;
      final botOff = pyBot * _fbW;

      final sb = StringBuffer();
      var prevFg = -1;
      var prevBg = -1;

      for (var tx = 0; tx < cols; tx++) {
        final px = (tx * _fbW ~/ cols).clamp(0, _fbW - 1);
        final cTop = _colorBuf[topOff + px] & 0x00FFFFFF;
        final cBot = _colorBuf[botOff + px] & 0x00FFFFFF;

        if (cTop == cBot) {
          if (cTop != prevBg) {
            final r = (cTop >> 16) & 0xFF;
            final g = (cTop >> 8) & 0xFF;
            final b = cTop & 0xFF;
            sb.write('\x1B[48;2;$r;$g;${b}m');
            prevBg = cTop;
          }
          sb.write(' ');
        } else {
          if (cTop != prevFg) {
            final r = (cTop >> 16) & 0xFF;
            final g = (cTop >> 8) & 0xFF;
            final b = cTop & 0xFF;
            sb.write('\x1B[38;2;$r;$g;${b}m');
            prevFg = cTop;
          }
          if (cBot != prevBg) {
            final r = (cBot >> 16) & 0xFF;
            final g = (cBot >> 8) & 0xFF;
            final b = cBot & 0xFF;
            sb.write('\x1B[48;2;$r;$g;${b}m');
            prevBg = cBot;
          }
          sb.write('▀');
        }
      }
      sb.write('\x1B[0m');
      out[ty] = sb.toString();
    }
    return out;
  }

  /// Ultra-fast single-pass O(N) zero-GC 232-color RLE-optimal Sixel encoder
  /// (216-color 6x6x6 RGB cube + 16 smooth grays, ZERO checkerboard artifacts,
  /// supporting pixel-exact dirty-rectangle partial updates `[subX0..subX1, subY0..subY1]`).
  String encodeBufferToSixel({
    int pixelScale = 1,
    required int targetRow,
    required int targetCol,
    int? subX0,
    int? subY0,
    int? subX1,
    int? subY1,
  }) {
    final s = pixelScale.clamp(1, 6);
    final x0 = (subX0 ?? 0).clamp(0, _fbW - 1);
    final y0 = (subY0 ?? 0).clamp(0, _fbH - 1);
    final x1 = (subX1 ?? _fbW).clamp(x0 + 1, _fbW);
    final y1 = (subY1 ?? _fbH).clamp(y0 + 1, _fbH);
    final srcW = x1 - x0;
    final srcH = y1 - y0;
    final outW = srcW * s;
    final outH = srcH * s;
    final pxCount = srcW * srcH;

    if (_sixelQuantized.length < pxCount) {
      _sixelQuantized = Uint8List(pxCount);
    }
    final maskBufNeeded = _sixelPalCount * srcW;
    if (_sixelMasks.length < maskBufNeeded) {
      _sixelMasks = Uint8List(maskBufNeeded);
    }

    _sixelUsed.fillRange(0, _sixelPalCount, 0);

    var dstIdx = 0;
    for (var y = y0; y < y1; y++) {
      final rowBase = y * _fbW;
      for (var x = x0; x < x1; x++) {
        final argb = _colorBuf[rowBase + x];
        final r = (argb >> 16) & 0xFF;
        final g = (argb >> 8) & 0xFF;
        final b = argb & 0xFF;

        final maxC = r >= g ? (r >= b ? r : b) : (g >= b ? g : b);
        final minC = r <= g ? (r <= b ? r : b) : (g <= b ? g : b);
        final int ci;
        if (maxC - minC <= 14) {
          final lum = (r * 77 + g * 150 + b * 29) >> 8;
          ci = 216 + ((lum * 15 + 128) >> 8);
        } else {
          final r6 = (r * 5 + 128) >> 8;
          final g6 = (g * 5 + 128) >> 8;
          final b6 = (b * 5 + 128) >> 8;
          ci = r6 * 36 + g6 * 6 + b6;
        }
        _sixelQuantized[dstIdx++] = ci;
        _sixelUsed[ci] = 1;
      }
    }

    // P2=0 opaque fill overwrites previous Sixel cleanly in-place; cursor returns to (1,1) at end.
    final sb = StringBuffer(
      '\x1B[$targetRow;${targetCol}H\x1BP0;0;0q"1;1;$outW;$outH',
    );
    for (var ci = 0; ci < _sixelPalCount; ci++) {
      if (_sixelUsed[ci] != 0) {
        sb.write(_sixelPalDefs[ci]);
      }
    }

    final maxRun = 4095 ~/ s;

    for (var bandOutY = 0; bandOutY < outH; bandOutY += 6) {
      _sixelRowSeen.fillRange(0, _sixelPalCount, 0);
      var activeCount = 0;
      final bandRows = min(6, outH - bandOutY);

      if (s == 6 && bandRows == 6) {
        // Ultra-fast Turbo path: scale=6 maps each 6-px band to EXACTLY 1 source row (6x faster!)
        final sy = (bandOutY ~/ 6).clamp(0, srcH - 1);
        final rowOff = sy * srcW;
        for (var x = 0; x < srcW; x++) {
          final ci = _sixelQuantized[rowOff + x];
          if (_sixelRowSeen[ci] == 0) {
            _sixelRowSeen[ci] = 1;
            _sixelActive[activeCount++] = ci;
            _sixelMinX[ci] = x;
            _sixelMaxX[ci] = x;
          } else {
            if (x < _sixelMinX[ci]) _sixelMinX[ci] = x;
            if (x > _sixelMaxX[ci]) _sixelMaxX[ci] = x;
          }
          _sixelMasks[ci * srcW + x] = 0x3F;
        }
      } else if (s == 4 && bandRows == 6) {
        // Fast path: scale=4 maps each 6-px band to EXACTLY 2 source rows (3x faster!)
        final sy0 = (bandOutY ~/ 4).clamp(0, srcH - 1);
        final sy1 = (sy0 + 1).clamp(0, srcH - 1);
        final bit0 = (bandOutY & 2) == 0 ? 0x0F : 0x03;
        final bit1 = (bandOutY & 2) == 0 ? 0x30 : 0x3C;
        final off0 = sy0 * srcW;
        final off1 = sy1 * srcW;
        for (var x = 0; x < srcW; x++) {
          final c0 = _sixelQuantized[off0 + x];
          if (_sixelRowSeen[c0] == 0) {
            _sixelRowSeen[c0] = 1;
            _sixelActive[activeCount++] = c0;
            _sixelMinX[c0] = x;
            _sixelMaxX[c0] = x;
          } else {
            if (x < _sixelMinX[c0]) _sixelMinX[c0] = x;
            if (x > _sixelMaxX[c0]) _sixelMaxX[c0] = x;
          }
          _sixelMasks[c0 * srcW + x] |= bit0;

          final c1 = _sixelQuantized[off1 + x];
          if (_sixelRowSeen[c1] == 0) {
            _sixelRowSeen[c1] = 1;
            _sixelActive[activeCount++] = c1;
            _sixelMinX[c1] = x;
            _sixelMaxX[c1] = x;
          } else {
            if (x < _sixelMinX[c1]) _sixelMinX[c1] = x;
            if (x > _sixelMaxX[c1]) _sixelMaxX[c1] = x;
          }
          _sixelMasks[c1 * srcW + x] |= bit1;
        }
      } else if (s == 3 && bandRows == 6) {
        // Fast path: scale=3 maps each 6-px band to EXACTLY 2 source rows (3x faster!)
        final sy0 = (bandOutY ~/ 3).clamp(0, srcH - 1);
        final sy1 = (sy0 + 1).clamp(0, srcH - 1);
        final off0 = sy0 * srcW;
        final off1 = sy1 * srcW;
        for (var x = 0; x < srcW; x++) {
          final c0 = _sixelQuantized[off0 + x];
          if (_sixelRowSeen[c0] == 0) {
            _sixelRowSeen[c0] = 1;
            _sixelActive[activeCount++] = c0;
            _sixelMinX[c0] = x;
            _sixelMaxX[c0] = x;
          } else {
            if (x < _sixelMinX[c0]) _sixelMinX[c0] = x;
            if (x > _sixelMaxX[c0]) _sixelMaxX[c0] = x;
          }
          _sixelMasks[c0 * srcW + x] |= 0x07;

          final c1 = _sixelQuantized[off1 + x];
          if (_sixelRowSeen[c1] == 0) {
            _sixelRowSeen[c1] = 1;
            _sixelActive[activeCount++] = c1;
            _sixelMinX[c1] = x;
            _sixelMaxX[c1] = x;
          } else {
            if (x < _sixelMinX[c1]) _sixelMinX[c1] = x;
            if (x > _sixelMaxX[c1]) _sixelMaxX[c1] = x;
          }
          _sixelMasks[c1 * srcW + x] |= 0x38;
        }
      } else if (s == 2 && bandRows == 6) {
        // Fast path: scale=2 maps each 6-px band to EXACTLY 3 source rows (2x faster!)
        final syBase = bandOutY ~/ 2;
        const bits = <int>[0x03, 0x0C, 0x30];
        for (var r = 0; r < 3; r++) {
          final bit = bits[r];
          final sy = (syBase + r).clamp(0, srcH - 1);
          final rowOff = sy * srcW;
          for (var x = 0; x < srcW; x++) {
            final ci = _sixelQuantized[rowOff + x];
            if (_sixelRowSeen[ci] == 0) {
              _sixelRowSeen[ci] = 1;
              _sixelActive[activeCount++] = ci;
              _sixelMinX[ci] = x;
              _sixelMaxX[ci] = x;
            } else {
              if (x < _sixelMinX[ci]) _sixelMinX[ci] = x;
              if (x > _sixelMaxX[ci]) _sixelMaxX[ci] = x;
            }
            _sixelMasks[ci * srcW + x] |= bit;
          }
        }
      } else {
        // Generic path for scale=1 / scale=4 / partial bottom band
        for (var dy = 0; dy < bandRows; dy++) {
          final bit = 1 << dy;
          final sy = ((bandOutY + dy) ~/ s).clamp(0, srcH - 1);
          final rowOff = sy * srcW;
          for (var x = 0; x < srcW; x++) {
            final ci = _sixelQuantized[rowOff + x];
            if (_sixelRowSeen[ci] == 0) {
              _sixelRowSeen[ci] = 1;
              _sixelActive[activeCount++] = ci;
              _sixelMinX[ci] = x;
              _sixelMaxX[ci] = x;
            } else {
              if (x < _sixelMinX[ci]) _sixelMinX[ci] = x;
              if (x > _sixelMaxX[ci]) _sixelMaxX[ci] = x;
            }
            _sixelMasks[ci * srcW + x] |= bit;
          }
        }
      }

      for (var ai = 0; ai < activeCount; ai++) {
        final ci = _sixelActive[ai];
        final minX = _sixelMinX[ci];
        final maxX = _sixelMaxX[ci];
        final base = ci * srcW;

        if (ai > 0) sb.writeCharCode(36); // '$'
        sb.write(_sixelPalTags[ci]);

        // Skip leading empty columns in O(1) via zero-alloc full-width RLE '?'!
        if (minX > 0) {
          final skip = minX * s;
          if (skip > 3) {
            sb
              ..writeCharCode(33) // '!'
              ..write(skip)
              ..writeCharCode(63); // '?'
          } else {
            for (var k = 0; k < skip; k++) {
              sb.writeCharCode(63);
            }
          }
        }

        var x = minX;
        while (x <= maxX) {
          final val = _sixelMasks[base + x];
          var run = 1;
          while (x + run <= maxX &&
              _sixelMasks[base + x + run] == val &&
              run < maxRun) {
            run++;
          }
          final outRun = run * s;
          final code = 63 + val;
          if (outRun > 3) {
            sb
              ..writeCharCode(33) // '!'
              ..write(outRun)
              ..writeCharCode(code);
          } else {
            for (var k = 0; k < outRun; k++) {
              sb.writeCharCode(code);
            }
          }
          x += run;
        }

        // Clear ONLY the exact touched slice so the buffer stays clean for the next band!
        _sixelMasks.fillRange(base + minX, base + maxX + 1, 0);
      }
      if (bandOutY + 6 < outH) sb.writeCharCode(45); // '-'
    }

    sb.write('\x1B\\\x1B[H');
    return sb.toString();
  }

  /// Direct 24-bit RGB24 zlib-compressed (`o=z`), flicker-free in-place (`i=42`)
  /// Kitty Graphics Protocol encoder for locked 60 FPS HD 3D in Kitty, Ghostty & WezTerm.
  String encodeBufferToKitty({
    required int cols,
    required int rows,
    required int targetRow,
    required int targetCol,
  }) {
    final w = _fbW;
    final h = _fbH;
    final byteLen = w * h * 3;
    if (_kittyRgbBuf.length < byteLen) {
      _kittyRgbBuf = Uint8List(byteLen);
    }
    final rgb = _kittyRgbBuf;
    for (var i = 0; i < w * h; i++) {
      final argb = _colorBuf[i];
      final o = i * 3;
      rgb[o] = (argb >> 16) & 0xFF;
      rgb[o + 1] = (argb >> 8) & 0xFF;
      rgb[o + 2] = argb & 0xFF;
    }
    final compressed = _fastZlib.encode(Uint8List.sublistView(rgb, 0, byteLen));
    final b64 = base64Encode(compressed);
    final sb = StringBuffer('\x1B[$targetRow;${targetCol}H');
    const chunkSize = 4096;
    for (var i = 0; i < b64.length; i += chunkSize) {
      final end = min(i + chunkSize, b64.length);
      final chunk = b64.substring(i, end);
      final more = end < b64.length ? 1 : 0;
      if (i == 0) {
        sb.write(
          '\x1B_Ga=T,f=24,o=z,s=$w,v=$h,c=$cols,r=$rows,i=42,q=2,m=$more;$chunk\x1B\\',
        );
      } else {
        sb.write('\x1B_Gm=$more;$chunk\x1B\\');
      }
    }
    sb.write('\x1B[H');
    return sb.toString();
  }

  PsxTexture _buildLcdTexture(
    String line1,
    String line2,
    double audioEnergy,
    bool isPlaying,
  ) {
    final eBucket = isPlaying ? (audioEnergy.clamp(0.0, 1.0) * 5.0).round() : 0;
    final key = Object.hash(line1, line2, eBucket, isPlaying);
    if (_lcdCacheKey == key && _lcdCacheTex != null) {
      return _lcdCacheTex!;
    }
    const w = 48;
    const h = 16;
    final bg = PsxTexture.packArgb(16, 40, 32);
    final border = PsxTexture.packArgb(24, 64, 48);
    final fgMain = PsxTexture.packArgb(136, 248, 184);
    final fgDim = PsxTexture.packArgb(72, 168, 120);

    for (var y = 0; y < h; y++) {
      final rowOff = y * w;
      for (var x = 0; x < w; x++) {
        _lcdPixels[rowOff + x] =
            (x == 0 || y == 0 || x == w - 1 || y == h - 1) ? border : bg;
      }
    }
    PsxBitmapFont.drawText(_lcdPixels, w, h, 2, 2, line1, fgMain, maxRight: 46);
    PsxBitmapFont.drawText(_lcdPixels, w, h, 2, 9, line2, fgDim, maxRight: 32);

    // Mini 4-bar LCD level meter on the right side
    final bars = 4;
    for (var b = 0; b < bars; b++) {
      final level = isPlaying
          ? (((eBucket / 5.0) * (1.2 - b * 0.18)).clamp(0.15, 1.0) * 5).round()
          : 1;
      final bx = 35 + b * 3;
      for (var k = 0; k < level; k++) {
        final by = 13 - k;
        if (by >= 8 && by < h - 1) {
          _lcdPixels[by * w + bx] = fgMain;
          _lcdPixels[by * w + bx + 1] = fgMain;
        }
      }
    }

    _lcdCacheKey = key;
    _lcdCacheTex = PsxTexture.fromArgbPixels(w, h, _lcdPixels);
    return _lcdCacheTex!;
  }

  // -------------------------------------------------------------------------
  // Low-Poly Procedural PSX Meshes
  // -------------------------------------------------------------------------

  static void _addQuad(
    List<PsxVertex> verts,
    List<PsxTriangle> tris,
    Vec3 a,
    Vec3 b,
    Vec3 c,
    Vec3 d, {
    required int r,
    required int g,
    required int bCol,
    bool textured = false,
    bool doubleSided = false,
    bool unlit = false,
  }) {
    final normal = (b - a).cross(c - a).normalized();
    final base = verts.length;
    verts.add(PsxVertex(pos: a, normal: normal, u: 0, v: 0, r: r, g: g, b: bCol));
    verts.add(PsxVertex(pos: b, normal: normal, u: 1, v: 0, r: r, g: g, b: bCol));
    verts.add(PsxVertex(pos: c, normal: normal, u: 1, v: 1, r: r, g: g, b: bCol));
    verts.add(PsxVertex(pos: d, normal: normal, u: 0, v: 1, r: r, g: g, b: bCol));
    tris.add(PsxTriangle(
      base,
      base + 1,
      base + 2,
      textured: textured,
      doubleSided: doubleSided,
      unlit: unlit,
    ));
    tris.add(PsxTriangle(
      base,
      base + 2,
      base + 3,
      textured: textured,
      doubleSided: doubleSided,
      unlit: unlit,
    ));
  }

  static void _addBox(
    List<PsxVertex> verts,
    List<PsxTriangle> tris, {
    required double cx,
    required double cy,
    required double cz,
    required double sx,
    required double sy,
    required double sz,
    required int r,
    required int g,
    required int b,
  }) {
    final hx = sx * 0.5;
    final hy = sy * 0.5;
    final hz = sz * 0.5;
    final x0 = cx - hx;
    final x1 = cx + hx;
    final y0 = cy - hy;
    final y1 = cy + hy;
    final z0 = cz - hz;
    final z1 = cz + hz;

    // Top (+Y)
    _addQuad(verts, tris, Vec3(x0, y1, z0), Vec3(x0, y1, z1), Vec3(x1, y1, z1),
        Vec3(x1, y1, z0), r: r, g: g, bCol: b);
    // Bottom (-Y)
    _addQuad(verts, tris, Vec3(x0, y0, z1), Vec3(x0, y0, z0), Vec3(x1, y0, z0),
        Vec3(x1, y0, z1), r: (r * 0.6).round(), g: (g * 0.6).round(), bCol: (b * 0.6).round());
    // Front (+Z)
    _addQuad(verts, tris, Vec3(x0, y1, z1), Vec3(x0, y0, z1), Vec3(x1, y0, z1),
        Vec3(x1, y1, z1), r: (r * 0.92).round(), g: (g * 0.92).round(), bCol: (b * 0.92).round());
    // Back (-Z)
    _addQuad(verts, tris, Vec3(x1, y1, z0), Vec3(x1, y0, z0), Vec3(x0, y0, z0),
        Vec3(x0, y1, z0), r: (r * 0.72).round(), g: (g * 0.72).round(), bCol: (b * 0.72).round());
    // Left (-X)
    _addQuad(verts, tris, Vec3(x0, y1, z0), Vec3(x0, y0, z0), Vec3(x0, y0, z1),
        Vec3(x0, y1, z1), r: (r * 0.80).round(), g: (g * 0.80).round(), bCol: (b * 0.80).round());
    // Right (+X)
    _addQuad(verts, tris, Vec3(x1, y1, z1), Vec3(x1, y0, z1), Vec3(x1, y0, z0),
        Vec3(x1, y1, z0), r: (r * 0.85).round(), g: (g * 0.85).round(), bCol: (b * 0.85).round());
  }

  /// Sony Discman / PlayStation 1 SCPH-1000 inspired CD Player chassis.
  static PsxMesh _buildChassisMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];

    // Main PS1 warm cool-grey base body
    _addBox(verts, tris,
        cx: 0, cy: 0, cz: 0, sx: 2.84, sy: 0.56, sz: 2.74, r: 168, g: 172, b: 180);
    // Dark lower trim skirt
    _addBox(verts, tris,
        cx: 0, cy: -0.26, cz: 0, sx: 2.90, sy: 0.12, sz: 2.80, r: 58, g: 62, b: 72);
    // Left & right PS1 classic shoulder raised cheeks
    _addBox(verts, tris,
        cx: -1.24, cy: 0.30, cz: -0.05, sx: 0.36, sy: 0.08, sz: 2.48, r: 184, g: 188, b: 196);
    _addBox(verts, tris,
        cx: 1.24, cy: 0.30, cz: -0.05, sx: 0.36, sy: 0.08, sz: 2.48, r: 184, g: 188, b: 196);
    // Front control panel lip
    _addBox(verts, tris,
        cx: 0, cy: 0.25, cz: 1.22, sx: 2.74, sy: 0.12, sz: 0.38, r: 132, g: 138, b: 148);

    // Dark recessed circular disc bay sitting at y = 0.285
    const baySegs = 28;
    const bayR = 1.12;
    const bayY = 0.286;
    const bayZ = -0.06;
    final centerIdx = verts.length;
    verts.add(const PsxVertex(
      pos: Vec3(0, bayY, bayZ),
      normal: Vec3(0, 1, 0),
      r: 28,
      g: 30,
      b: 38,
    ));
    for (var i = 0; i < baySegs; i++) {
      final a = (i / baySegs) * pi * 2.0;
      verts.add(PsxVertex(
        pos: Vec3(cos(a) * bayR, bayY, bayZ + sin(a) * bayR),
        normal: const Vec3(0, 1, 0),
        r: 42,
        g: 46,
        b: 56,
      ));
    }
    for (var i = 0; i < baySegs; i++) {
      final next = (i + 1) % baySegs;
      tris.add(PsxTriangle(centerIdx, centerIdx + 1 + next, centerIdx + 1 + i));
    }

    return PsxMesh(verts, tris);
  }

  /// Articulated hinged top lid with an open circular smoky-glass viewing window
  /// so the spinning album-art CD remains visible even when closed.
  static PsxMesh _buildLidMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];

    const segs = 28;
    const outerR = 1.18;
    const innerR = 1.00;
    const yTop = 0.05;
    const cz = -0.06;

    // Circular annular lid ring around the clear viewing window
    final base = verts.length;
    for (var i = 0; i < segs; i++) {
      final a = (i / segs) * pi * 2.0;
      final c = cos(a);
      final s = sin(a);
      verts.add(PsxVertex(
        pos: Vec3(c * outerR, yTop, cz + s * outerR),
        normal: const Vec3(0, 1, 0),
        r: 192,
        g: 196,
        b: 204,
      ));
      verts.add(PsxVertex(
        pos: Vec3(c * innerR, yTop, cz + s * innerR),
        normal: const Vec3(0, 1, 0),
        r: 148,
        g: 156,
        b: 168,
      ));
    }
    for (var i = 0; i < segs; i++) {
      final next = (i + 1) % segs;
      final o0 = base + i * 2;
      final i0 = o0 + 1;
      final o1 = base + next * 2;
      final i1 = o1 + 1;
      tris.add(PsxTriangle(o0, o1, i1, doubleSided: true));
      tris.add(PsxTriangle(o0, i1, i0, doubleSided: true));
    }

    // Rear hinge bracket bar
    _addBox(verts, tris,
        cx: 0, cy: 0.03, cz: -1.24, sx: 1.56, sy: 0.08, sz: 0.16, r: 120, g: 124, b: 136);
    // Front clasp tab
    _addBox(verts, tris,
        cx: 0, cy: 0.04, cz: 1.10, sx: 0.56, sy: 0.07, sz: 0.12, r: 208, g: 212, b: 220);

    return PsxMesh(verts, tris);
  }

  /// Rotating center spindle hub with 3 low-poly locking prongs.
  static PsxMesh _buildSpindleMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    _addBox(verts, tris,
        cx: 0, cy: 0.05, cz: 0, sx: 0.24, sy: 0.12, sz: 0.24, r: 64, g: 68, b: 78);
    _addBox(verts, tris,
        cx: 0, cy: 0.11, cz: 0, sx: 0.14, sy: 0.07, sz: 0.14, r: 212, g: 218, b: 228);
    // Asymmetrical silver spindle marker so rotation is clearly visible
    _addBox(verts, tris,
        cx: 0.08, cy: 0.13, cz: 0.0, sx: 0.08, sy: 0.04, sz: 0.05, r: 104, g: 232, b: 248);
    return PsxMesh(verts, tris);
  }

  /// Low-poly annular CD Disc TOP label mesh (+Y) with hollow spindle hole and
  /// radial UV mapping for crisp, legible album cover artwork.
  static PsxMesh _buildCdDiscTopMesh({int segments = 36}) {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    const outerR = 1.08;
    const innerR = 0.22;

    for (var i = 0; i < segments; i++) {
      final a = (i / segments) * pi * 2.0;
      final c = cos(a);
      final s = sin(a);
      verts.add(PsxVertex(
        pos: Vec3(c * outerR, 0.008, s * outerR),
        normal: const Vec3(0, 1, 0),
        u: 0.5 + c * 0.495,
        v: 0.5 + s * 0.495,
        r: 240,
        g: 242,
        b: 248,
      ));
      final ratio = innerR / outerR;
      verts.add(PsxVertex(
        pos: Vec3(c * innerR, 0.008, s * innerR),
        normal: const Vec3(0, 1, 0),
        u: 0.5 + c * 0.495 * ratio,
        v: 0.5 + s * 0.495 * ratio,
        r: 240,
        g: 242,
        b: 248,
      ));
    }

    for (var i = 0; i < segments; i++) {
      final next = (i + 1) % segments;
      final o0 = i * 2;
      final i0 = o0 + 1;
      final o1 = next * 2;
      final i1 = o1 + 1;
      // Front-facing when viewed from +Y
      tris.add(PsxTriangle(o0, i0, i1, textured: true, doubleSided: false));
      tris.add(PsxTriangle(o0, i1, o1, textured: true, doubleSided: false));
    }
    return PsxMesh(verts, tris);
  }

  /// Low-poly annular CD Disc BOTTOM optical data surface (-Y) showing
  /// metallic rainbow diffraction sheen when the user flips/rotates the disc.
  static PsxMesh _buildCdDiscBottomMesh({int segments = 36}) {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    const outerR = 1.08;
    const innerR = 0.22;

    for (var i = 0; i < segments; i++) {
      final a = (i / segments) * pi * 2.0;
      final c = cos(a);
      final s = sin(a);
      verts.add(PsxVertex(
        pos: Vec3(c * outerR, -0.008, s * outerR),
        normal: const Vec3(0, -1, 0),
        u: 0.5 + c * 0.495,
        v: 0.5 + s * 0.495,
        r: 184,
        g: 196,
        b: 224,
      ));
      final ratio = innerR / outerR;
      verts.add(PsxVertex(
        pos: Vec3(c * innerR, -0.008, s * innerR),
        normal: const Vec3(0, -1, 0),
        u: 0.5 + c * 0.495 * ratio,
        v: 0.5 + s * 0.495 * ratio,
        r: 184,
        g: 196,
        b: 224,
      ));
    }

    for (var i = 0; i < segments; i++) {
      final next = (i + 1) % segments;
      final o0 = i * 2;
      final i0 = o0 + 1;
      final o1 = next * 2;
      final i1 = o1 + 1;
      // Reversed winding: visible only when flipped to view the -Y optical side
      tris.add(PsxTriangle(o0, i1, i0, textured: false, doubleSided: false, unlit: true));
      tris.add(PsxTriangle(o0, o1, i1, textured: false, doubleSided: false, unlit: true));
    }
    return PsxMesh(verts, tris);
  }

  /// Front mini LCD quad tilted toward the camera on the player front lip.
  static PsxMesh _buildLcdQuadMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    _addQuad(
      verts,
      tris,
      const Vec3(-1.18, 0.325, 1.06),
      const Vec3(-0.18, 0.325, 1.06),
      const Vec3(-0.18, 0.305, 1.38),
      const Vec3(-1.18, 0.305, 1.38),
      r: 255,
      g: 255,
      bCol: 255,
      textured: true,
      doubleSided: true,
      unlit: true,
    );
    return PsxMesh(verts, tris);
  }

  /// Individual 3D button meshes for Prev, Play, Pause, Stop, Next, and Eject.
  static Map<PsxButtonId, PsxMesh> _buildButtonMeshes() {
    PsxMesh makeBtn(double x, double y, double z, double w, double d, int r, int g, int b) {
      final v = <PsxVertex>[];
      final t = <PsxTriangle>[];
      _addBox(v, t, cx: x, cy: y, cz: z, sx: w, sy: 0.08, sz: d, r: r, g: g, b: b);
      return PsxMesh(v, t);
    }

    return <PsxButtonId, PsxMesh>{
      PsxButtonId.prev: makeBtn(0.06, 0.32, 1.24, 0.20, 0.22, 160, 168, 180),
      PsxButtonId.play: makeBtn(0.32, 0.32, 1.24, 0.22, 0.22, 88, 196, 136),
      PsxButtonId.pause: makeBtn(0.58, 0.32, 1.24, 0.20, 0.22, 224, 184, 88),
      PsxButtonId.stop: makeBtn(0.84, 0.32, 1.24, 0.20, 0.22, 208, 96, 104),
      PsxButtonId.next: makeBtn(1.10, 0.32, 1.24, 0.20, 0.22, 160, 168, 180),
      PsxButtonId.eject: makeBtn(1.22, 0.36, 0.72, 0.26, 0.26, 96, 184, 232),
    };
  }

  /// Local-space bounding corners for each 3D button (padded slightly for easy mouse clicks).
  static Map<PsxButtonId, List<Vec3>> _buildButtonBounds() {
    List<Vec3> box(double cx, double cy, double cz, double sx, double sy, double sz) {
      final hx = sx * 0.5 + 0.04;
      final hy = sy * 0.5 + 0.04;
      final hz = sz * 0.5 + 0.04;
      return <Vec3>[
        Vec3(cx - hx, cy - hy, cz - hz),
        Vec3(cx + hx, cy - hy, cz - hz),
        Vec3(cx + hx, cy + hy, cz - hz),
        Vec3(cx - hx, cy + hy, cz - hz),
        Vec3(cx - hx, cy - hy, cz + hz),
        Vec3(cx + hx, cy - hy, cz + hz),
        Vec3(cx + hx, cy + hy, cz + hz),
        Vec3(cx - hx, cy + hy, cz + hz),
      ];
    }

    return <PsxButtonId, List<Vec3>>{
      PsxButtonId.prev: box(0.06, 0.32, 1.24, 0.20, 0.08, 0.22),
      PsxButtonId.play: box(0.32, 0.32, 1.24, 0.22, 0.08, 0.22),
      PsxButtonId.pause: box(0.58, 0.32, 1.24, 0.20, 0.08, 0.22),
      PsxButtonId.stop: box(0.84, 0.32, 1.24, 0.20, 0.08, 0.22),
      PsxButtonId.next: box(1.10, 0.32, 1.24, 0.20, 0.08, 0.22),
      PsxButtonId.eject: box(1.22, 0.36, 0.72, 0.26, 0.08, 0.26),
    };
  }

  /// Wide, deep studio CD display shelf rack sized strictly outside all 5
  /// visible Coverflow jewel cases so albums NEVER clip through the shelf.
  static PsxMesh _buildShelfRackMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    // Wide bottom display shelf plank (top surface cleanly at y = -0.68)
    _addBox(verts, tris,
        cx: 0, cy: -0.74, cz: -0.10, sx: 5.04, sy: 0.12, sz: 1.68, r: 74, g: 64, b: 60);
    // Flush front metallic trim strip (never rises above shelf plank top)
    _addBox(verts, tris,
        cx: 0, cy: -0.74, cz: 0.74, sx: 5.04, sy: 0.06, sz: 0.04, r: 120, g: 112, b: 108);
    // Deep rear vertical display backrest (front face at z = -0.92, well behind all cases)
    _addBox(verts, tris,
        cx: 0, cy: -0.14, cz: -0.96, sx: 5.04, sy: 1.24, sz: 0.08, r: 48, g: 46, b: 56);
    // Wide outer side endcaps (inner faces at x = ±2.44, strictly outside ±2 cases)
    _addBox(verts, tris,
        cx: -2.48, cy: -0.36, cz: -0.10, sx: 0.08, sy: 0.80, sz: 1.64, r: 64, g: 58, b: 62);
    _addBox(verts, tris,
        cx: 2.48, cy: -0.36, cz: -0.10, sx: 0.08, sy: 0.80, sz: 1.64, r: 64, g: 58, b: 62);
    return PsxMesh(verts, tris);
  }

  /// Rear plastic CD jewel-case tray pushed strictly behind the closed door
  /// (`z <= -0.006`) so NOTHING can ever poke through or Z-fight with the cover!
  static PsxMesh _buildJewelCaseTrayMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    // Dark charcoal back tray shell (front face at z = -0.03)
    _addBox(verts, tris,
        cx: 0.0, cy: 0.0, cz: -0.06, sx: 1.12, sy: 1.12, sz: 0.06, r: 72, g: 76, b: 88);
    // Distinct classic left-side CD hinge spine strip (z in [-0.09, +0.06])
    _addBox(verts, tris,
        cx: -0.52, cy: 0.0, cz: -0.015, sx: 0.10, sy: 1.13, sz: 0.15, r: 112, g: 120, b: 136);
    // Center plastic spindle rosette strictly behind tray disc & door (front at z = -0.006)
    _addBox(verts, tris,
        cx: 0.04, cy: 0.0, cz: -0.016, sx: 0.18, sy: 0.18, sz: 0.02, r: 148, g: 154, b: 168);
    // Recessed dark circular tray well on front face of tray (z = -0.026)
    const segs = 16;
    const wellR = 0.50;
    const wellZ = -0.026;
    final centerIdx = verts.length;
    verts.add(const PsxVertex(
      pos: Vec3(0.04, 0.0, wellZ),
      normal: Vec3(0, 0, 1),
      r: 34,
      g: 36,
      b: 44,
    ));
    for (var i = 0; i < segs; i++) {
      final a = (i / segs) * pi * 2.0;
      verts.add(PsxVertex(
        pos: Vec3(0.04 + cos(a) * wellR, sin(a) * wellR, wellZ),
        normal: const Vec3(0, 0, 1),
        r: 46,
        g: 50,
        b: 60,
      ));
    }
    for (var i = 0; i < segs; i++) {
      final next = (i + 1) % segs;
      tris.add(PsxTriangle(centerIdx, centerIdx + 1 + i, centerIdx + 1 + next, doubleSided: true));
    }
    return PsxMesh(verts, tris);
  }

  /// Open-window crystal-plastic perimeter frame of the hinged front door (pivot at x = 0).
  /// Having NO solid wall behind the cover guarantees ZERO Z-fighting!
  static PsxMesh _buildJewelCaseDoorMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    // Top rim rail
    _addBox(verts, tris,
        cx: 0.51, cy: 0.54, cz: 0.0, sx: 1.02, sy: 0.04, sz: 0.024, r: 184, g: 196, b: 212);
    // Bottom rim rail
    _addBox(verts, tris,
        cx: 0.51, cy: -0.54, cz: 0.0, sx: 1.02, sy: 0.04, sz: 0.024, r: 184, g: 196, b: 212);
    // Right rim rail
    _addBox(verts, tris,
        cx: 1.005, cy: 0.0, cz: 0.0, sx: 0.03, sy: 1.04, sz: 0.024, r: 184, g: 196, b: 212);
    // Left hinge edge rail
    _addBox(verts, tris,
        cx: 0.015, cy: 0.0, cz: 0.0, sx: 0.03, sy: 1.04, sz: 0.024, r: 184, g: 196, b: 212);
    return PsxMesh(verts, tris);
  }

  /// Front-facing (`+Z`) textured album cover + dark inner booklet back (`-Z`)
  /// mounted inside the open perimeter door frame (zero Z-fighting!).
  static PsxMesh _buildJewelCaseCoverMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];

    // Front cover (+Z at z = +0.016, strictly in front of door frame's +0.012)
    final f = verts.length;
    verts.add(const PsxVertex(pos: Vec3(0.02, 0.52, 0.016), normal: Vec3(0, 0, 1), u: 0, v: 0, r: 255, g: 255, b: 255));
    verts.add(const PsxVertex(pos: Vec3(0.02, -0.52, 0.016), normal: Vec3(0, 0, 1), u: 0, v: 1, r: 255, g: 255, b: 255));
    verts.add(const PsxVertex(pos: Vec3(1.00, -0.52, 0.016), normal: Vec3(0, 0, 1), u: 1, v: 1, r: 255, g: 255, b: 255));
    verts.add(const PsxVertex(pos: Vec3(1.00, 0.52, 0.016), normal: Vec3(0, 0, 1), u: 1, v: 0, r: 255, g: 255, b: 255));
    tris.add(PsxTriangle(f, f + 1, f + 2, textured: true, doubleSided: false, unlit: true));
    tris.add(PsxTriangle(f, f + 2, f + 3, textured: true, doubleSided: false, unlit: true));

    // Inner dark booklet lining (-Z at z = -0.016, visible only when hinged door swings open > 90 deg!)
    final b = verts.length;
    verts.add(const PsxVertex(pos: Vec3(0.02, 0.52, -0.016), normal: Vec3(0, 0, -1), r: 42, g: 46, b: 56));
    verts.add(const PsxVertex(pos: Vec3(1.00, 0.52, -0.016), normal: Vec3(0, 0, -1), r: 42, g: 46, b: 56));
    verts.add(const PsxVertex(pos: Vec3(1.00, -0.52, -0.016), normal: Vec3(0, 0, -1), r: 34, g: 38, b: 48));
    verts.add(const PsxVertex(pos: Vec3(0.02, -0.52, -0.016), normal: Vec3(0, 0, -1), r: 34, g: 38, b: 48));
    tris.add(PsxTriangle(b, b + 1, b + 2, textured: false, doubleSided: false, unlit: true));
    tris.add(PsxTriangle(b, b + 2, b + 3, textured: false, doubleSided: false, unlit: true));

    return PsxMesh(verts, tris);
  }

  /// Rear-facing (`-Z`) CD jewel-case back cover (tracklist + UPC barcode),
  /// visible when the user holds the jewel case in hand and spins it around!
  static PsxMesh _buildJewelCaseBackCoverMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    // Facing -Z (reversed winding so visible ONLY from the back of the jewel case!)
    final b = verts.length;
    verts.add(const PsxVertex(pos: Vec3(0.54, 0.54, -0.095), normal: Vec3(0, 0, -1), u: 0, v: 0, r: 255, g: 255, b: 255));
    verts.add(const PsxVertex(pos: Vec3(0.54, -0.54, -0.095), normal: Vec3(0, 0, -1), u: 0, v: 1, r: 255, g: 255, b: 255));
    verts.add(const PsxVertex(pos: Vec3(-0.46, -0.54, -0.095), normal: Vec3(0, 0, -1), u: 1, v: 1, r: 255, g: 255, b: 255));
    verts.add(const PsxVertex(pos: Vec3(-0.46, 0.54, -0.095), normal: Vec3(0, 0, -1), u: 1, v: 0, r: 255, g: 255, b: 255));
    tris.add(PsxTriangle(b, b + 1, b + 2, textured: true, doubleSided: false, unlit: true));
    tris.add(PsxTriangle(b, b + 2, b + 3, textured: true, doubleSided: false, unlit: true));
    return PsxMesh(verts, tris);
  }

  // -------------------------------------------------------------------------
  // Low-Poly 3D Vinyl Turntable (SL-1200X), Tonearm, 12" LP & Record Crate
  // -------------------------------------------------------------------------

  /// Technics SL-1200X inspired warm walnut & brushed gunmetal turntable plinth.
  static PsxMesh _buildTurntablePlinthMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];

    // Warm studio walnut lower wooden cabinet
    _addBox(verts, tris,
        cx: 0.0, cy: -0.10, cz: 0.0, sx: 3.06, sy: 0.42, sz: 2.78, r: 108, g: 70, b: 44);
    // Dark rubber isolation skirt
    _addBox(verts, tris,
        cx: 0.0, cy: -0.32, cz: 0.0, sx: 2.94, sy: 0.10, sz: 2.66, r: 34, g: 36, b: 42);
    // Brushed gunmetal top deck plate
    _addBox(verts, tris,
        cx: 0.0, cy: 0.18, cz: 0.0, sx: 2.94, sy: 0.14, sz: 2.66, r: 82, g: 88, b: 98);
    // Front control bezel lip
    _addBox(verts, tris,
        cx: 0.0, cy: 0.25, cz: 1.22, sx: 2.86, sy: 0.10, sz: 0.36, r: 58, g: 62, b: 72);
    // Right-side brushed aluminum pitch fader track + silver fader knob
    _addBox(verts, tris,
        cx: 1.24, cy: 0.27, cz: 0.28, sx: 0.16, sy: 0.04, sz: 0.96, r: 42, g: 46, b: 54);
    _addBox(verts, tris,
        cx: 1.24, cy: 0.32, cz: 0.22, sx: 0.14, sy: 0.08, sz: 0.16, r: 214, g: 220, b: 230);
    // Classic red glowing strobe dot illuminator tower at front-left of platter
    _addBox(verts, tris,
        cx: -1.24, cy: 0.30, cz: 0.78, sx: 0.18, sy: 0.10, sz: 0.18, r: 236, g: 76, b: 76);

    return PsxMesh(verts, tris);
  }

  /// Rotating machined-aluminum strobe platter + matte rubber slipmat + brass spindle.
  static PsxMesh _buildTurntablePlatterMesh({int segments = 36}) {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    const outerR = 1.24;
    const matR = 1.14;

    // Silver outer strobe rim & dark slipmat disc at y = 0.06
    final centerIdx = verts.length;
    verts.add(const PsxVertex(
      pos: Vec3(0, 0.065, 0),
      normal: Vec3(0, 1, 0),
      r: 36,
      g: 38,
      b: 46,
    ));
    for (var i = 0; i < segments; i++) {
      final a = (i / segments) * pi * 2.0;
      final c = cos(a);
      final s = sin(a);
      // Alternating strobe dots along beveled aluminum rim so rotation is obvious!
      final dotBright = (i % 2 == 0) ? 228 : 112;
      verts.add(PsxVertex(
        pos: Vec3(c * matR, 0.065, s * matR),
        normal: const Vec3(0, 1, 0),
        r: 46,
        g: 48,
        b: 56,
      ));
      verts.add(PsxVertex(
        pos: Vec3(c * outerR, 0.04, s * outerR),
        normal: Vec3(c * 0.6, 0.8, s * 0.6),
        r: dotBright,
        g: dotBright + 4,
        b: dotBright + 10,
      ));
    }
    for (var i = 0; i < segments; i++) {
      final next = (i + 1) % segments;
      final m0 = centerIdx + 1 + i * 2;
      final o0 = m0 + 1;
      final m1 = centerIdx + 1 + next * 2;
      final o1 = m1 + 1;
      // Slipmat disk
      tris.add(PsxTriangle(centerIdx, m1, m0));
      // Machined silver strobe bevel ring
      tris.add(PsxTriangle(m0, m1, o1, doubleSided: true));
      tris.add(PsxTriangle(m0, o1, o0, doubleSided: true));
    }

    // Center brass turntable spindle pin
    _addBox(verts, tris,
        cx: 0.0, cy: 0.13, cz: 0.0, sx: 0.08, sy: 0.16, sz: 0.08, r: 228, g: 196, b: 108);
    return PsxMesh(verts, tris);
  }

  /// Chrome tonearm gimbal pedestal mounted at rear-right of turntable deck.
  static PsxMesh _buildTonearmBaseMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    _addBox(verts, tris,
        cx: 0.0, cy: 0.0, cz: 0.0, sx: 0.44, sy: 0.10, sz: 0.44, r: 56, g: 60, b: 68);
    _addBox(verts, tris,
        cx: 0.0, cy: 0.10, cz: 0.0, sx: 0.28, sy: 0.14, sz: 0.28, r: 196, g: 204, b: 214);
    return PsxMesh(verts, tris);
  }

  /// Articulated S-shaped chrome tonearm + brass counterweight + black headshell + stylus.
  static PsxMesh _buildTonearmArmMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    // Rear brass/chrome counterweight
    _addBox(verts, tris,
        cx: 0.0, cy: 0.03, cz: -0.26, sx: 0.16, sy: 0.14, sz: 0.22, r: 212, g: 184, b: 108);
    // Main straight tonearm tube extending forward (+Z)
    _addBox(verts, tris,
        cx: 0.0, cy: 0.04, cz: 0.42, sx: 0.06, sy: 0.06, sz: 1.12, r: 218, g: 224, b: 234);
    // S-curve elbow angled inward (-X) toward the vinyl groove
    _addBox(verts, tris,
        cx: -0.10, cy: 0.03, cz: 1.12, sx: 0.22, sy: 0.06, sz: 0.34, r: 208, g: 216, b: 226);
    // Black studio headshell
    _addBox(verts, tris,
        cx: -0.22, cy: 0.01, cz: 1.36, sx: 0.16, sy: 0.08, sz: 0.26, r: 44, g: 48, b: 58);
    // Bright crimson-cyan cartridge tip & diamond stylus needle
    _addBox(verts, tris,
        cx: -0.22, cy: -0.04, cz: 1.44, sx: 0.10, sy: 0.07, sz: 0.12, r: 244, g: 92, b: 104);
    return PsxMesh(verts, tris);
  }

  /// 12" Vinyl LP Side A (+Y) with tiny center spindle hole and radial UVs.
  static PsxMesh _buildVinylTopMesh({int segments = 40}) {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    const outerR = 1.18;
    const innerR = 0.07;

    for (var i = 0; i < segments; i++) {
      final a = (i / segments) * pi * 2.0;
      final c = cos(a);
      final s = sin(a);
      verts.add(PsxVertex(
        pos: Vec3(c * outerR, 0.008, s * outerR),
        normal: const Vec3(0, 1, 0),
        u: 0.5 + c * 0.495,
        v: 0.5 + s * 0.495,
        r: 240,
        g: 242,
        b: 248,
      ));
      final ratio = innerR / outerR;
      verts.add(PsxVertex(
        pos: Vec3(c * innerR, 0.008, s * innerR),
        normal: const Vec3(0, 1, 0),
        u: 0.5 + c * 0.495 * ratio,
        v: 0.5 + s * 0.495 * ratio,
        r: 240,
        g: 242,
        b: 248,
      ));
    }
    for (var i = 0; i < segments; i++) {
      final next = (i + 1) % segments;
      final o0 = i * 2;
      final i0 = o0 + 1;
      final o1 = next * 2;
      final i1 = o1 + 1;
      tris.add(PsxTriangle(o0, i0, i1, textured: true, doubleSided: false));
      tris.add(PsxTriangle(o0, i1, o1, textured: true, doubleSided: false));
    }
    return PsxMesh(verts, tris);
  }

  /// 12" Vinyl LP Side B (-Y) visible when flipping the record in your hands!
  static PsxMesh _buildVinylBottomMesh({int segments = 40}) {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    const outerR = 1.18;
    const innerR = 0.07;

    for (var i = 0; i < segments; i++) {
      final a = (i / segments) * pi * 2.0;
      final c = cos(a);
      final s = sin(a);
      verts.add(PsxVertex(
        pos: Vec3(c * outerR, -0.008, s * outerR),
        normal: const Vec3(0, -1, 0),
        u: 0.5 + c * 0.495,
        v: 0.5 + s * 0.495,
        r: 240,
        g: 242,
        b: 248,
      ));
      final ratio = innerR / outerR;
      verts.add(PsxVertex(
        pos: Vec3(c * innerR, -0.008, s * innerR),
        normal: const Vec3(0, -1, 0),
        u: 0.5 + c * 0.495 * ratio,
        v: 0.5 + s * 0.495 * ratio,
        r: 240,
        g: 242,
        b: 248,
      ));
    }
    for (var i = 0; i < segments; i++) {
      final next = (i + 1) % segments;
      final o0 = i * 2;
      final i0 = o0 + 1;
      final o1 = next * 2;
      final i1 = o1 + 1;
      tris.add(PsxTriangle(o0, i1, i0, textured: true, doubleSided: false));
      tris.add(PsxTriangle(o0, o1, i1, textured: true, doubleSided: false));
    }
    return PsxMesh(verts, tris);
  }

  /// Warm wooden studio vinyl record crate sized strictly outside all 5 LP sleeves.
  static PsxMesh _buildVinylCrateMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    // Warm oak crate floor plank (top at y = -0.68)
    _addBox(verts, tris,
        cx: 0, cy: -0.74, cz: -0.10, sx: 5.04, sy: 0.12, sz: 1.68, r: 124, g: 82, b: 50);
    // Warm wood front rail trim flush with floor
    _addBox(verts, tris,
        cx: 0, cy: -0.72, cz: 0.74, sx: 5.04, sy: 0.10, sz: 0.06, r: 146, g: 98, b: 60);
    // Tall wooden crate back slats (front face at z = -0.92)
    _addBox(verts, tris,
        cx: 0, cy: -0.12, cz: -0.96, sx: 5.04, sy: 1.28, sz: 0.08, r: 96, g: 62, b: 38);
    // Wooden crate side walls (inner faces at x = ±2.44)
    _addBox(verts, tris,
        cx: -2.48, cy: -0.34, cz: -0.10, sx: 0.08, sy: 0.86, sz: 1.64, r: 112, g: 74, b: 46);
    _addBox(verts, tris,
        cx: 2.48, cy: -0.34, cz: -0.10, sx: 0.08, sy: 0.86, sz: 1.64, r: 112, g: 74, b: 46);
    return PsxMesh(verts, tris);
  }

  /// Thin 12" cardboard LP sleeve body (positioned behind front cover, zero Z-fighting).
  static PsxMesh _buildVinylSleeveBodyMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    // Rear cardboard jacket (front face at z = -0.025)
    _addBox(verts, tris,
        cx: 0.0, cy: 0.0, cz: -0.055, sx: 1.14, sy: 1.14, sz: 0.06, r: 196, g: 188, b: 174);
    // Left cardboard spine edge
    _addBox(verts, tris,
        cx: -0.555, cy: 0.0, cz: -0.015, sx: 0.04, sy: 1.14, sz: 0.09, r: 224, g: 218, b: 204);
    return PsxMesh(verts, tris);
  }

  /// Front-facing (`+Z` at `z = +0.025`) cardboard LP jacket cover (zero Z-fighting!).
  static PsxMesh _buildVinylSleeveCoverMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    final f = verts.length;
    verts.add(const PsxVertex(pos: Vec3(-0.54, 0.55, 0.025), normal: Vec3(0, 0, 1), u: 0, v: 0, r: 255, g: 255, b: 255));
    verts.add(const PsxVertex(pos: Vec3(-0.54, -0.55, 0.025), normal: Vec3(0, 0, 1), u: 0, v: 1, r: 255, g: 255, b: 255));
    verts.add(const PsxVertex(pos: Vec3(0.56, -0.55, 0.025), normal: Vec3(0, 0, 1), u: 1, v: 1, r: 255, g: 255, b: 255));
    verts.add(const PsxVertex(pos: Vec3(0.56, 0.55, 0.025), normal: Vec3(0, 0, 1), u: 1, v: 0, r: 255, g: 255, b: 255));
    tris.add(PsxTriangle(f, f + 1, f + 2, textured: true, doubleSided: false, unlit: true));
    tris.add(PsxTriangle(f, f + 2, f + 3, textured: true, doubleSided: false, unlit: true));
    return PsxMesh(verts, tris);
  }

  /// Rear-facing (`-Z`) 12" cardboard LP sleeve back cover (tracklist + UPC barcode),
  /// visible when the user holds the vinyl sleeve in hand and flips/spins it!
  static PsxMesh _buildVinylSleeveBackCoverMesh() {
    final verts = <PsxVertex>[];
    final tris = <PsxTriangle>[];
    final b = verts.length;
    verts.add(const PsxVertex(pos: Vec3(0.56, 0.55, -0.092), normal: Vec3(0, 0, -1), u: 0, v: 0, r: 255, g: 255, b: 255));
    verts.add(const PsxVertex(pos: Vec3(0.56, -0.55, -0.092), normal: Vec3(0, 0, -1), u: 0, v: 1, r: 255, g: 255, b: 255));
    verts.add(const PsxVertex(pos: Vec3(-0.54, -0.55, -0.092), normal: Vec3(0, 0, -1), u: 1, v: 1, r: 255, g: 255, b: 255));
    verts.add(const PsxVertex(pos: Vec3(-0.54, 0.55, -0.092), normal: Vec3(0, 0, -1), u: 1, v: 0, r: 255, g: 255, b: 255));
    tris.add(PsxTriangle(b, b + 1, b + 2, textured: true, doubleSided: false, unlit: true));
    tris.add(PsxTriangle(b, b + 2, b + 3, textured: true, doubleSided: false, unlit: true));
    return PsxMesh(verts, tris);
  }
}

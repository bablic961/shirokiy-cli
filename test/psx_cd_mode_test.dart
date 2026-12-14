import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:shirokiy_cli/src/cli/player_controller.dart';
import 'package:shirokiy_cli/src/cli/repl_shell.dart';
import 'package:shirokiy_cli/src/core/models.dart';
import 'package:shirokiy_cli/src/db/library_db.dart';
import 'package:shirokiy_cli/src/terminal/win_console.dart';
import 'package:shirokiy_cli/src/terminal/win_tui_input.dart';
import 'package:shirokiy_cli/src/tui/psx_cd_mode/psx_cd_mode.dart';
import 'package:shirokiy_cli/src/tui/shirokiy_tui.dart';
import 'package:shirokiy_cli/src/tui/terminal_cover_art.dart';
import 'package:test/test.dart';

CoverBitmap _makeGradientCover(int w, int h) {
  final rgb = Uint8List(w * h * 3);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final idx = (y * w + x) * 3;
      rgb[idx] = (x * 255 ~/ (w - 1)).clamp(0, 255);
      rgb[idx + 1] = (y * 255 ~/ (h - 1)).clamp(0, 255);
      rgb[idx + 2] = 196;
    }
  }
  return CoverBitmap(w, h, rgb);
}

Track _track(
  String id,
  String title, {
  String artist = 'PSX Artist',
  String? album = 'Ridge Album',
  String? artworkPath,
  String? filePath,
  int addedOffsetMs = 0,
}) =>
    Track(
      id: id,
      title: title,
      artist: artist,
      album: album,
      filePath: filePath ?? 'C:/fake/$id.flac',
      artworkPath: artworkPath,
      durationMs: 180000,
      bitrateKbps: 1411,
      addedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000 + addedOffsetMs),
    );

void main() {
  group('Module 1 — PsxTexture & PsxTextureLoader', () {
    test('quantizes CoverBitmap to RGB666 (6-bit) with Bayer 4x4 dithering', () {
      final bmp = _makeGradientCover(128, 128);
      final tex = PsxTexture.fromCoverBitmap(bmp, size: 128);

      expect(tex.width, 128);
      expect(tex.height, 128);
      expect(tex.isProcedural, isFalse);
      expect(tex.pixels.length, 128 * 128);

      for (final px in tex.pixels) {
        expect(PsxTexture.unpackR(px) & 0x3, 0, reason: 'R must be 6-bit RGB666');
        expect(PsxTexture.unpackG(px) & 0x3, 0, reason: 'G must be 6-bit RGB666');
        expect(PsxTexture.unpackB(px) & 0x3, 0, reason: 'B must be 6-bit RGB666');
      }
      // Mipmap pyramid should prefilter 128 -> 64 -> 32 -> 16 -> 8 for clean spinning discs
      expect(tex.mipLevelCount, greaterThanOrEqualTo(4));
      final mipPx = tex.sampleMipFiltered(0.5, 0.5, 4.0);
      expect(PsxTexture.unpackA(mipPx), 255);

      // HD Vinyl mode preserves full 256x256 24-bit TrueColor without PSX 6-bit quantization
      final hdTex = PsxTexture.fromCoverBitmap(bmp, size: 256, hd: true);
      expect(hdTex.width, 256);
      expect(hdTex.height, 256);
      expect(
        hdTex.pixels.any((px) => (PsxTexture.unpackR(px) & 0x3) != 0),
        isTrue,
        reason: 'HD Vinyl textures must preserve full 24-bit RGB888',
      );
    });

    test('generates deterministic procedural PS1 cover when artwork is absent', () {
      final a = PsxTexture.procedural(title: 'Silent Hill', artist: 'Akira', size: 64);
      final b = PsxTexture.procedural(title: 'Silent Hill', artist: 'Akira', size: 64);
      final c = PsxTexture.procedural(title: 'Wipeout 2097', artist: 'FSOL', size: 64);

      expect(a.isProcedural, isTrue);
      expect(a.pixels, equals(b.pixels));
      expect(a.pixels, isNot(equals(c.pixels)));
      expect(a.pixels.toSet().length, greaterThan(8));
    });

    test('auto-discovers cover.jpg in album folder', () {
      final tmp = Directory.systemTemp.createTempSync('psx_cover_test_');
      try {
        final coverFile = File(p.join(tmp.path, 'cover.jpg'))..writeAsBytesSync([1, 2, 3]);
        final trackFile = File(p.join(tmp.path, '01_intro.flac'))..writeAsBytesSync([0]);
        final loader = PsxTextureLoader();

        final found = loader.resolveCoverSource(
          artworkSource: null,
          sampleTrackFilePath: trackFile.path,
        );
        expect(found, equals(coverFile.path));
      } finally {
        tmp.deleteSync(recursive: true);
      }
    });
  });

  group('Module 2 — PsxRenderer 3D software engine', () {
    test('enforces internal framebuffer cap <= 320x200, sharp native pixels, and exact ANSI output width', () {
      final renderer = PsxRenderer();
      final tex = PsxTexture.procedural(title: 'Demo', artist: 'PS1', size: 128);

      final scene = PsxSceneSnapshot(
        lidOpenProgress: 0.0,
        discVisible: true,
        discPosition: PsxRenderer.spindleWorldPos,
        discTiltX: 0.0,
        discTiltZ: 0.0,
        discSpinRad: 0.3,
        spindleSpinRad: 0.3,
        discTexture: tex,
        shelfCases: [
          PsxShelfCaseVisual(
            albumIndex: 0,
            slotOffset: 0,
            pullOut: 1.0,
            pivotRad: 0.14,
            selected: true,
            discInside: false,
            texture: tex,
            spineR: 120,
            spineG: 200,
            spineB: 248,
          ),
        ],
        isPlaying: true,
        isPaused: false,
        isSeeking: false,
        activeButton: PsxButtonId.play,
        lcdLine1: 'T01/08 >',
        lcdLine2: '01:12',
        audioEnergy: 0.7,
        frameTick: 5,
      );

      for (final (cols, rows) in const [(80, 24), (120, 35), (200, 60), (360, 120)]) {
        final out = renderer.renderScene(scene, termCols: cols, termRows: rows);
        expect(renderer.fbWidth, lessThanOrEqualTo(320));
        expect(renderer.fbHeight, lessThanOrEqualTo(200));
        if (cols <= 320) {
          expect(renderer.fbWidth, cols, reason: 'Native 1:1 sharpness for finer pixels');
        }
        expect(out.length, rows);
        for (final line in out) {
          expect(CliConsole.visibleLength(line), cols);
        }
        final joined = out.join('\n');
        expect(joined, contains('▀'));
        expect(joined, contains('\x1B[38;2;'));
      }
    });

    test('renders visible front-facing album covers on the 3D shelf jewel cases', () {
      final renderer = PsxRenderer();
      // Distinct bright magenta cover bitmap so we can prove the front cover renders toward camera
      final rgb = Uint8List(64 * 64 * 3);
      for (var i = 0; i < 64 * 64; i++) {
        rgb[i * 3] = 248;
        rgb[i * 3 + 1] = 20;
        rgb[i * 3 + 2] = 236;
      }
      final magentaTex = PsxTexture.fromCoverBitmap(CoverBitmap(64, 64, rgb), size: 64);

      final scene = PsxSceneSnapshot(
        lidOpenProgress: 0.0,
        discVisible: false,
        discPosition: PsxRenderer.spindleWorldPos,
        discTiltX: 0.0,
        discTiltZ: 0.0,
        discSpinRad: 0.0,
        spindleSpinRad: 0.0,
        discTexture: null,
        shelfCases: [
          PsxShelfCaseVisual(
            albumIndex: 0,
            slotOffset: 0.0,
            pullOut: 1.0,
            pivotRad: 0.14,
            selected: true,
            discInside: true,
            texture: magentaTex,
            spineR: 80,
            spineG: 90,
            spineB: 100,
          ),
          PsxShelfCaseVisual(
            albumIndex: 1,
            slotOffset: 1.0,
            pullOut: 0.0,
            pivotRad: -0.34,
            selected: false,
            discInside: true,
            texture: magentaTex,
            spineR: 80,
            spineG: 90,
            spineB: 100,
          ),
        ],
        isPlaying: false,
        isPaused: false,
        isSeeking: false,
        activeButton: PsxButtonId.none,
        lcdLine1: 'T00/00 --',
        lcdLine2: '00:00',
        audioEnergy: 0.0,
        frameTick: 0,
      );

      renderer.renderScene(scene, termCols: 140, termRows: 40);

      final caseHits = renderer.hitRegions
          .where((h) => h.kind == PsxHitKind.shelfCase)
          .toList();
      expect(caseHits.length, 2);

      // Verify bright magenta cover pixels render solidly with ZERO Z-fighting poke-through!
      for (final hit in caseHits) {
        var magentaPixels = 0;
        var grayGlitchPixels = 0;
        final py0 = (hit.minRow * 2).clamp(0, renderer.fbHeight - 1);
        final py1 = ((hit.maxRow + 1) * 2).clamp(py0 + 1, renderer.fbHeight);
        // Check unobstructed interior core of the front cover (avoiding outer plastic frame border)
        final insetX = ((hit.maxCol - hit.minCol) * 0.36).round();
        final insetY = ((py1 - py0) * 0.28).round();
        for (var y = py0 + insetY; y < py1 - insetY; y++) {
          for (var x = hit.minCol + insetX;
              x <= hit.maxCol - insetX && x < renderer.fbWidth;
              x++) {
            final px = renderer.colorBuffer[y * renderer.fbWidth + x];
            final r = PsxTexture.unpackR(px);
            final g = PsxTexture.unpackG(px);
            final b = PsxTexture.unpackB(px);
            if (r > 150 && b > 140 && g < 60) {
              magentaPixels++;
            } else if ((r - g).abs() < 24 && (g - b).abs() < 24 && r > 60) {
              grayGlitchPixels++;
            }
          }
        }
        expect(
          magentaPixels,
          greaterThan(35),
          reason: 'Album #${hit.albumIndex} cover artwork must face camera clearly on 3D shelf',
        );
        expect(
          grayGlitchPixels,
          equals(0),
          reason: 'No grey door/rosette Z-fighting pixels may poke through cover #${hit.albumIndex}',
        );
      }
    });

    test('renders legible split-color album art on seated spinning CD inside player', () {
      final renderer = PsxRenderer();
      // High-contrast split cover: top half bright red, bottom half bright cyan
      final rgb = Uint8List(64 * 64 * 3);
      for (var y = 0; y < 64; y++) {
        for (var x = 0; x < 64; x++) {
          final i = (y * 64 + x) * 3;
          if (y < 32) {
            rgb[i] = 240;
            rgb[i + 1] = 24;
            rgb[i + 2] = 24;
          } else {
            rgb[i] = 24;
            rgb[i + 1] = 228;
            rgb[i + 2] = 244;
          }
        }
      }
      final splitTex = PsxTexture.fromCoverBitmap(CoverBitmap(64, 64, rgb), size: 64);

      final scene = PsxSceneSnapshot(
        lidOpenProgress: 0.0,
        discVisible: true,
        discPosition: PsxRenderer.spindleWorldPos,
        discTiltX: PsxRenderer.playerTiltX,
        discTiltZ: 0.0,
        discSpinRad: 0.25,
        discSeatedOnSpindle: true,
        spindleSpinRad: 0.25,
        discTexture: splitTex,
        shelfCases: const [],
        isPlaying: true,
        isPaused: false,
        isSeeking: false,
        activeButton: PsxButtonId.play,
        lcdLine1: 'T01/08 >',
        lcdLine2: '00:42',
        audioEnergy: 0.5,
        frameTick: 10,
      );

      renderer.renderScene(scene, termCols: 140, termRows: 40);
      final bay = renderer.hitRegions.firstWhere((h) => h.kind == PsxHitKind.playerBay);

      var redPixels = 0;
      var cyanPixels = 0;
      final py0 = (bay.minRow * 2).clamp(0, renderer.fbHeight - 1);
      final py1 = ((bay.maxRow + 1) * 2).clamp(py0 + 1, renderer.fbHeight);
      for (var y = py0; y < py1; y++) {
        for (var x = bay.minCol; x <= bay.maxCol && x < renderer.fbWidth; x++) {
          final px = renderer.colorBuffer[y * renderer.fbWidth + x];
          final r = PsxTexture.unpackR(px);
          final g = PsxTexture.unpackG(px);
          final b = PsxTexture.unpackB(px);
          if (r > 150 && g < 60 && b < 60) redPixels++;
          if (r < 70 && g > 140 && b > 150) cyanPixels++;
        }
      }
      expect(redPixels, greaterThan(40), reason: 'Red half of seated CD cover must be clearly legible');
      expect(cyanPixels, greaterThan(40), reason: 'Cyan half of seated CD cover must be clearly legible');
    });

    test('renders HD legible split-color album cover on spinning Vinyl LP center label', () {
      final renderer = PsxRenderer();
      final rgb = Uint8List(128 * 128 * 3);
      for (var y = 0; y < 128; y++) {
        for (var x = 0; x < 128; x++) {
          final i = (y * 128 + x) * 3;
          if (y < 64) {
            rgb[i] = 246;
            rgb[i + 1] = 22;
            rgb[i + 2] = 22;
          } else {
            rgb[i] = 20;
            rgb[i + 1] = 232;
            rgb[i + 2] = 248;
          }
        }
      }
      final hdSplitTex = PsxTexture.fromCoverBitmap(CoverBitmap(128, 128, rgb), size: 256, hd: true);

      final scene = PsxSceneSnapshot(
        deckMode: PsxDeckMode.vinyl,
        lidOpenProgress: 0.0,
        tonearmProgress: 1.0,
        trackProgress: 0.35,
        discVisible: true,
        discPosition: PsxRenderer.spindleWorldPos,
        discTiltX: PsxRenderer.playerTiltX,
        discTiltZ: 0.0,
        discSpinRad: 0.2,
        discSeatedOnSpindle: true,
        spindleSpinRad: 0.2,
        discTexture: hdSplitTex,
        shelfCases: const [],
        isPlaying: true,
        isPaused: false,
        isSeeking: false,
        activeButton: PsxButtonId.play,
        lcdLine1: '33RPM 01>',
        lcdLine2: '01:20',
        audioEnergy: 0.5,
        frameTick: 12,
      );

      renderer.renderScene(scene, termCols: 160, termRows: 45);
      final bay = renderer.hitRegions.firstWhere((h) => h.kind == PsxHitKind.playerBay);

      var redPixels = 0;
      var cyanPixels = 0;
      var blackVinylPixels = 0;
      final py0 = (bay.minRow * 2).clamp(0, renderer.fbHeight - 1);
      final py1 = ((bay.maxRow + 1) * 2).clamp(py0 + 1, renderer.fbHeight);
      for (var y = py0; y < py1; y++) {
        for (var x = bay.minCol; x <= bay.maxCol && x < renderer.fbWidth; x++) {
          final px = renderer.colorBuffer[y * renderer.fbWidth + x];
          final r = PsxTexture.unpackR(px);
          final g = PsxTexture.unpackG(px);
          final b = PsxTexture.unpackB(px);
          if (r > 160 && g < 60 && b < 60) redPixels++;
          if (r < 70 && g > 150 && b > 160) cyanPixels++;
          if (r < 45 && g < 45 && b < 55) blackVinylPixels++;
        }
      }
      expect(redPixels, greaterThan(25), reason: 'Red top half of Vinyl LP cover must be clearly visible');
      expect(cyanPixels, greaterThan(25), reason: 'Cyan bottom half of Vinyl LP cover must be clearly visible');
      expect(blackVinylPixels, greaterThan(60), reason: 'Black grooved vinyl outer band must surround the cover label');
    });

    test('Z-buffer depth ordering keeps near quad in front of far quad', () {
      final renderer = PsxRenderer(maxFbWidth: 64, maxFbHeight: 64);
      renderer.ensureBufferSize(64, 32);
      renderer.clearBackground(audioEnergy: 0, accentR: 0, accentG: 0, accentB: 0);

      final view = Mat4.lookAt(const Vec3(0, 0, 4), Vec3.zero, const Vec3(0, 1, 0));
      final proj = Mat4.perspective(1.0, 1.0, 0.2, 20.0);
      final vp = proj * view;

      PsxMesh quadAtZ(double z, int r, int g, int b) => PsxMesh(
            [
              PsxVertex(pos: Vec3(-1, 1, z), r: r, g: g, b: b),
              PsxVertex(pos: Vec3(1, 1, z), r: r, g: g, b: b),
              PsxVertex(pos: Vec3(1, -1, z), r: r, g: g, b: b),
              PsxVertex(pos: Vec3(-1, -1, z), r: r, g: g, b: b),
            ],
            const [
              PsxTriangle(0, 1, 2, doubleSided: true, unlit: true),
              PsxTriangle(0, 2, 3, doubleSided: true, unlit: true),
            ],
          );

      // Draw NEAR red quad first, then FAR blue quad — Z-buffer must preserve red!
      renderer.renderMesh(quadAtZ(1.0, 240, 16, 16),
          model: Mat4.identity(), viewProj: vp, snapToGrid: false);
      renderer.renderMesh(quadAtZ(-1.0, 16, 16, 240),
          model: Mat4.identity(), viewProj: vp, snapToGrid: false);

      final centerPx = renderer.colorBuffer[(renderer.fbHeight ~/ 2) * renderer.fbWidth +
          (renderer.fbWidth ~/ 2)];
      expect(PsxTexture.unpackR(centerPx), greaterThan(180));
      expect(PsxTexture.unpackB(centerPx), lessThan(40));
    });
  });

  group('Module 3 — PsxCdController state machine & DB auto-sync', () {
    test('auto-syncs downloaded albums and saved playlists from LibraryDb', () {
      final db = LibraryDb(profile: LibraryProfile.cli, overrideDbPath: ':memory:');
      try {
        final ctrl = PsxCdController(
          db: db,
          textureLoader: PsxTextureLoader(),
        );
        ctrl.syncShelfFromDb(force: true);
        expect(ctrl.albums, isEmpty);

        // Simulate downloading an album (2 tracks in exact order)
        db.upsertTrack(_track('t1', 'Intro', album: 'Mezzanine', artist: 'Massive Attack', addedOffsetMs: 100));
        db.upsertTrack(_track('t2', 'Teardrop', album: 'Mezzanine', artist: 'Massive Attack', addedOffsetMs: 200));

        expect(ctrl.syncShelfFromDb(), isTrue);
        expect(ctrl.albums.length, 1);
        expect(ctrl.albums.first.title, 'Mezzanine');
        expect(ctrl.albums.first.tracks.map((t) => t.title).toList(), ['Intro', 'Teardrop']);

        // Simulate saving a playlist
        final pl = db.createPlaylist(name: 'Night Drive');
        db.addTrackToPlaylist(pl.id, 't2');
        expect(ctrl.syncShelfFromDb(), isTrue);
        expect(ctrl.albums.length, 2);
        expect(ctrl.albums.any((a) => a.title == 'Night Drive' && a.isPlaylist), isTrue);
      } finally {
        db.close();
      }
    });

    test('executes full user flow: browse -> open lid -> insert -> play -> seek -> swap -> eject', () {
      final db = LibraryDb(profile: LibraryProfile.cli, overrideDbPath: ':memory:');
      try {
        db.upsertTrack(_track('a1', 'Song A1', album: 'Album Alpha', artist: 'Band 1', addedOffsetMs: 10));
        db.upsertTrack(_track('b1', 'Song B1', album: 'Album Beta', artist: 'Band 2', addedOffsetMs: 20));

        final startedAlbums = <String>[];
        var pausedCount = 0;
        final ctrl = PsxCdController(
          db: db,
          textureLoader: PsxTextureLoader(),
          onStartAlbumPlayback: (a) => startedAlbums.add(a.title),
          onPausePlayback: () => pausedCount++,
        );

        ctrl.syncShelfFromDb(force: true);
        expect(ctrl.state, PsxCdState.idle);
        expect(ctrl.albums.length, 2);

        // 1. Browse shelf -> BrowsingShelf
        ctrl.browseShelf(1);
        expect(ctrl.state, PsxCdState.browsingShelf);
        expect(ctrl.selectedIndex, 1);
        final firstChoice = ctrl.selectedAlbum!.title;

        // 2. Press Enter -> OpeningLid -> InsertingDisc -> Playing
        ctrl.loadSelectedAlbum();
        expect(ctrl.state, PsxCdState.openingLid);

        var sawInserting = false;
        for (var i = 0; i < 60 && ctrl.state != PsxCdState.playing; i++) {
          ctrl.step(0.05, isAudioPlaying: false);
          if (ctrl.state == PsxCdState.insertingDisc) sawInserting = true;
        }
        expect(sawInserting, isTrue);
        expect(ctrl.state, PsxCdState.playing);
        expect(ctrl.lidOpenProgress, closeTo(0.0, 0.01));
        expect(ctrl.loadedAlbum?.title, firstChoice);
        expect(startedAlbums, [firstChoice]);

        // 3. Playing spins disc; pausing stops spin; seek accelerates spin!
        final spinBefore = ctrl.discSpinRad;
        ctrl.step(0.1, isAudioPlaying: true);
        expect(ctrl.discSpinRad, isNot(equals(spinBefore)));
        final normalVel = ctrl.discAngularVel;

        ctrl.triggerSeekBoost(direction: 1);
        ctrl.step(0.1, isAudioPlaying: true);
        expect(ctrl.discAngularVel, greaterThan(normalVel * 1.5));

        // Let seek boost expire and verify pause decelerates spin to 0
        for (var i = 0; i < 30; i++) {
          ctrl.step(0.05, isAudioPlaying: false);
        }
        expect(ctrl.discAngularVel, lessThan(0.1));

        // 4. Swap to another disc while playing (open -> eject old -> insert new -> play)
        ctrl.browseShelf(-1);
        final secondChoice = ctrl.selectedAlbum!.title;
        expect(secondChoice, isNot(equals(firstChoice)));
        ctrl.loadSelectedAlbum();
        expect(ctrl.state, PsxCdState.openingLid);

        var sawEjectDuringSwap = false;
        for (var i = 0; i < 100 && !(ctrl.state == PsxCdState.playing && ctrl.loadedAlbum?.title == secondChoice); i++) {
          ctrl.step(0.05, isAudioPlaying: false);
          if (ctrl.state == PsxCdState.ejecting) sawEjectDuringSwap = true;
        }
        expect(sawEjectDuringSwap, isTrue);
        expect(ctrl.state, PsxCdState.playing);
        expect(ctrl.loadedAlbum?.title, secondChoice);
        expect(startedAlbums.last, secondChoice);

        // 5. Press E -> Eject back to shelf
        ctrl.ejectDisc();
        expect(pausedCount, greaterThanOrEqualTo(1));
        for (var i = 0; i < 80 && ctrl.loadedAlbumId != null; i++) {
          ctrl.step(0.05, isAudioPlaying: false);
        }
        expect(ctrl.loadedAlbumId, isNull);
        for (var i = 0; i < 30 && ctrl.lidOpenProgress > 0.0; i++) {
          ctrl.step(0.05, isAudioPlaying: false);
        }
        expect(ctrl.state, PsxCdState.browsingShelf);
      } finally {
        db.close();
      }
    });
  });

  group('Module 4 — ShirokiyTui F5 toggle & geometry verification', () {
    test('F5 toggles psx_cd_mode cleanly without interrupting playback and fits exact bounds', () async {
      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
      );
      final shell = ReplShell(controller);
      final tui = ShirokiyTui(controller, shell);
      String stripAnsi(String s) =>
          s.replaceAll(RegExp(r'\x1B\[[0-9;?]*[A-Za-z]'), '');

      try {
        controller.db.upsertTrack(
          _track('x1', 'Track 1', album: 'PSX Mix', artist: 'Sony'),
        );
        expect(tui.psxCdMode, isFalse);

        // Toggle ON via F5
        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.f5));
        expect(tui.psxCdMode, isTrue);
        expect(tui.psxMode.cdController.albums.length, 1);

        // Render across multiple terminal sizes with zero overflow
        for (final (w, h) in const [(80, 24), (120, 35), (160, 45)]) {
          final frame = tui.renderFrameString(w, h);
          final body = frame.replaceFirst(RegExp(r'^\x1B\[H\x1B\[\?25l'), '');
          final lines = body.split('\r\n');
          expect(lines.length, h);
          for (final l in lines) {
            expect(CliConsole.visibleLength(l), w);
          }
          expect(stripAnsi(frame), contains('SHIROKIY PSX-1000'));
          expect(stripAnsi(frame), contains('PSX Mix'));
        }

        // Toggle OFF via F5 returns cleanly to standard TUI
        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.f5));
        expect(tui.psxCdMode, isFalse);
      } finally {
        controller.dispose();
      }
    });

    test('supports full mouse interaction: select -> open case -> take disc -> drag/rotate/flip -> drop in player -> exit', () async {
      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
      );
      final shell = ReplShell(controller);
      final tui = ShirokiyTui(controller, shell);

      try {
        controller.db.upsertTrack(
          _track('m1', 'Track A', album: 'Album One', artist: 'Artist 1', addedOffsetMs: 10),
        );
        controller.db.upsertTrack(
          _track('m2', 'Track B', album: 'Album Two', artist: 'Artist 2', addedOffsetMs: 20),
        );
        controller.db.upsertTrack(
          _track('m3', 'Track C', album: 'Album Three', artist: 'Artist 3', addedOffsetMs: 30),
        );

        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.f5));
        expect(tui.psxCdMode, isTrue);
        expect(tui.psxMode.cdController.selectedIndex, 0);

        // Render frame so 3D hitboxes are populated
        tui.renderFrameString(140, 40);

        // 1. Click unselected 3D jewel case #1 directly in the 3D viewport -> selects it
        final case1 = tui.psxMode.renderer.hitRegions.firstWhere(
          (h) => h.kind == PsxHitKind.shelfCase && h.albumIndex == 1,
        );
        final clickX1 = tui.psxMode.viewportLeftCol + ((case1.minCol + case1.maxCol) ~/ 2);
        final clickY1 = tui.psxMode.viewportTopRow + ((case1.minRow + case1.maxRow) ~/ 2);
        await tui.dispatchEvent(
          TuiKeyEvent(TuiKey.mouseClick, mouseX: clickX1, mouseY: clickY1),
        );
        expect(tui.psxMode.cdController.selectedIndex, 1);
        expect(tui.psxMode.cdController.state, PsxCdState.browsingShelf);

        // Re-render after selection so case #1 slides to front center
        for (var i = 0; i < 15; i++) {
          tui.psxMode.tick(dtSeconds: 0.05);
        }
        tui.renderFrameString(140, 40);

        // 2. Click the already-selected 3D jewel case #1 -> picks up box into hands!
        final selectedCase = tui.psxMode.renderer.hitRegions.firstWhere(
          (h) => h.kind == PsxHitKind.shelfCase && h.albumIndex == 1,
        );
        final selX = tui.psxMode.viewportLeftCol + ((selectedCase.minCol + selectedCase.maxCol) ~/ 2);
        final selY = tui.psxMode.viewportTopRow + ((selectedCase.minRow + selectedCase.maxRow) ~/ 2);
        await tui.dispatchEvent(
          TuiKeyEvent(TuiKey.mouseClick, mouseX: selX, mouseY: selY),
        );
        expect(tui.psxMode.cdController.state, PsxCdState.inspectingCase);

        // Animate box lifting into hands & test 360° mouse-drag rotation of the held box!
        for (var i = 0; i < 15; i++) {
          tui.psxMode.tick(dtSeconds: 0.05);
        }
        tui.renderFrameString(140, 40);

        final heldBoxHit = tui.psxMode.renderer.hitRegions.firstWhere(
          (h) => h.kind == PsxHitKind.heldCase && h.albumIndex == 1,
        );
        final boxX = tui.psxMode.viewportLeftCol + ((heldBoxHit.minCol + heldBoxHit.maxCol) ~/ 2);
        final boxY = tui.psxMode.viewportTopRow + ((heldBoxHit.minRow + heldBoxHit.maxRow) ~/ 2);
        final boxYawBefore = tui.psxMode.cdController.caseYaw;
        await tui.dispatchEvent(
          TuiKeyEvent(TuiKey.mouseDrag, mouseX: boxX + 5, mouseY: boxY + 2),
        );
        expect(tui.psxMode.cdController.caseYaw, isNot(equals(boxYawBefore)));

        // Click held box -> swings hinged front door open in hand!
        await tui.dispatchEvent(
          TuiKeyEvent(TuiKey.mouseClick, mouseX: boxX, mouseY: boxY),
        );
        expect(tui.psxMode.cdController.caseLidOpen, isTrue);

        // Animate door swinging open and render to get caseDisc hitbox
        for (var i = 0; i < 15; i++) {
          tui.psxMode.tick(dtSeconds: 0.05);
        }
        tui.renderFrameString(140, 40);

        // 3. Click the CD disc inside the open held box -> extracts CD AND returns box to shelf!
        final caseDiscHit = tui.psxMode.renderer.hitRegions.firstWhere(
          (h) => h.kind == PsxHitKind.caseDisc && h.albumIndex == 1,
        );
        final discX = tui.psxMode.viewportLeftCol + ((caseDiscHit.minCol + caseDiscHit.maxCol) ~/ 2);
        final discY = tui.psxMode.viewportTopRow + ((caseDiscHit.minRow + caseDiscHit.maxRow) ~/ 2);
        await tui.dispatchEvent(
          TuiKeyEvent(TuiKey.mouseClick, mouseX: discX, mouseY: discY),
        );
        expect(tui.psxMode.cdController.state, PsxCdState.inspectingDisc);
        expect(tui.psxMode.cdController.openCaseAlbumId, isNull,
            reason: 'Empty box must be placed back onto shelf once disc is taken out');
        expect(tui.psxMode.cdController.inspectedAlbum?.title, 'Album Two');

        // Animate disc floating forward to camera & verify drag-rotate + flip!
        for (var i = 0; i < 15; i++) {
          tui.psxMode.tick(dtSeconds: 0.05);
        }
        tui.renderFrameString(140, 40);

        final yawBefore = tui.psxMode.cdController.inspectYaw;
        final pitchBefore = tui.psxMode.cdController.inspectPitch;
        await tui.dispatchEvent(
          TuiKeyEvent(TuiKey.mouseDrag, mouseX: discX + 6, mouseY: discY + 4),
        );
        expect(tui.psxMode.cdController.inspectYaw, isNot(equals(yawBefore)));
        expect(tui.psxMode.cdController.inspectPitch, isNot(equals(pitchBefore)));

        // Click held disc -> flips toward optical rainbow back!
        final heldHit = tui.psxMode.renderer.hitRegions.firstWhere(
          (h) => h.kind == PsxHitKind.heldDisc,
        );
        final heldX = tui.psxMode.viewportLeftCol + ((heldHit.minCol + heldHit.maxCol) ~/ 2);
        final heldY = tui.psxMode.viewportTopRow + ((heldHit.minRow + heldHit.maxRow) ~/ 2);
        await tui.dispatchEvent(
          TuiKeyEvent(TuiKey.mouseClick, mouseX: heldX, mouseY: heldY),
        );

        // 4. Click the 3D CD Player bay while holding disc -> inserts it into the player!
        final bayHit = tui.psxMode.renderer.hitRegions.firstWhere(
          (h) => h.kind == PsxHitKind.playerBay,
        );
        final bayX = tui.psxMode.viewportLeftCol + bayHit.minCol + 4;
        final bayY = tui.psxMode.viewportTopRow + ((bayHit.minRow + bayHit.maxRow) ~/ 2);
        await tui.dispatchEvent(
          TuiKeyEvent(TuiKey.mouseClick, mouseX: bayX, mouseY: bayY),
        );
        expect(tui.psxMode.cdController.state, PsxCdState.openingLid);
        expect(tui.psxMode.cdController.pendingAlbum?.title, 'Album Two');

        // 5. Mouse wheel scrolls shelf smoothly
        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.mouseWheelDown));
        expect(tui.psxMode.cdController.selectedIndex, 2);

        // 6. Click [F5: Выход] on row 0 exits cleanly back to standard TUI
        final headerRow = tui.renderFrameString(140, 40).split('\r\n').first;
        final plainHeader = headerRow.replaceAll(RegExp(r'\x1B\[[0-9;?]*[A-Za-z]'), '');
        final exitCol = plainHeader.indexOf('[F5: Выход]');
        expect(exitCol, greaterThan(0));
        await tui.dispatchEvent(
          TuiKeyEvent(TuiKey.mouseClick, mouseX: exitCol + 2, mouseY: 0),
        );
        expect(tui.psxCdMode, isFalse);
      } finally {
        controller.dispose();
      }
    });

    test('supports 3D Vinyl Turntable mode (F6 / V): sliding sleeve, tonearm groove tracking, and LP render', () async {
      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
      );
      final shell = ReplShell(controller);
      final tui = ShirokiyTui(controller, shell);
      String stripAnsi(String s) =>
          s.replaceAll(RegExp(r'\x1B\[[0-9;?]*[A-Za-z]'), '');

      try {
        controller.db.upsertTrack(
          _track('v1', 'Analog Warmth', album: 'Midnight Wax', artist: 'Vinyl Crew', addedOffsetMs: 10),
        );
        controller.db.upsertTrack(
          _track('v2', 'Groove City', album: 'Deep Crate', artist: 'Dusty Beat', addedOffsetMs: 20),
        );

        // Open directly into 3D Vinyl Turntable via F6
        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.f6));
        expect(tui.psxCdMode, isTrue);
        expect(tui.psxMode.cdController.deckMode, PsxDeckMode.vinyl);

        final frameVinyl = tui.renderFrameString(140, 40);
        final body = frameVinyl.replaceFirst(RegExp(r'^\x1B\[H\x1B\[\?25l'), '');
        final lines = body.split('\r\n');
        expect(lines.length, 40);
        for (final l in lines) {
          expect(CliConsole.visibleLength(l), 140);
        }
        expect(stripAnsi(frameVinyl), contains('SHIROKIY SL-1200X'));
        expect(stripAnsi(frameVinyl), contains('3D VINYL HD'));

        // Pick up cardboard sleeve into hands (O) -> rotate/flip back cover (F) -> slide LP out (O) -> take LP & put sleeve back (T) -> flip A/B (F) -> drop on turntable (Enter)
        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'o'));
        expect(tui.psxMode.cdController.state, PsxCdState.inspectingCase);
        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'f'));
        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'o'));
        expect(tui.psxMode.cdController.caseLidOpen, isTrue);
        for (var i = 0; i < 15; i++) {
          tui.psxMode.tick(dtSeconds: 0.05);
        }
        tui.renderFrameString(140, 40);
        expect(
          tui.psxMode.renderer.hitRegions.any((h) => h.kind == PsxHitKind.caseDisc),
          isTrue,
          reason: 'Exposed vinyl LP sliding out of held cardboard sleeve must be clickable',
        );

        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 't'));
        expect(tui.psxMode.cdController.state, PsxCdState.inspectingDisc);
        expect(tui.psxMode.cdController.openCaseAlbumId, isNull,
            reason: 'Cardboard sleeve must return to crate once vinyl LP is extracted');
        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'f'));
        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.enter));
        expect(tui.psxMode.cdController.state, PsxCdState.openingLid);

        // Advance until vinyl lands on platter and tonearm swings onto the groove!
        for (var i = 0; i < 90 && tui.psxMode.cdController.state != PsxCdState.playing; i++) {
          tui.psxMode.tick(dtSeconds: 0.05);
        }
        expect(tui.psxMode.cdController.state, PsxCdState.playing);
        expect(tui.psxMode.cdController.tonearmProgress, closeTo(1.0, 0.02));

        // Pressing V switches seamlessly back to CD mode without losing the loaded album!
        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'v'));
        expect(tui.psxMode.cdController.deckMode, PsxDeckMode.cd);
        expect(tui.psxMode.cdController.loadedAlbum?.title, 'Midnight Wax');

        // Pressing G cycles True-Pixel HD Sixel -> HD Kitty -> Half-Blocks and emits valid overlays!
        CliConsole.debugSixelGraphicsOverride = true;
        CliConsole.debugKittyGraphicsOverride = true;
        try {
          tui.psxMode.graphicsBackend = PsxGraphicsBackend.sixel;
          tui.renderFrameString(120, 32);
          expect(tui.psxMode.lastGraphicsOverlay, isNotNull);
          expect(tui.psxMode.lastGraphicsOverlay, contains('\x1BP0;0;0q"1;1;'));
          expect(tui.psxMode.lastGraphicsOverlay, endsWith('\x1B\\\x1B[H'));
          expect(tui.psxMode.lastGraphicsOverlay, isNot(contains('\x1B[?80h')));
          expect(tui.psxMode.lastDifferentialSixelFrame, isNotNull);
          expect(tui.psxMode.lastDifferentialFrame, isNotNull);
          expect(tui.psxMode.renderer.fbWidth, greaterThanOrEqualTo(300),
              reason: 'True-pixel HD Sixel must render at high pixel density far above 120 cols');
          expect(tui.psxMode.renderer.fbWidth, lessThanOrEqualTo(960));
          expect(tui.psxMode.renderer.fbHeight, lessThanOrEqualTo(540));

          await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'g'));
          expect(tui.psxMode.graphicsBackend, PsxGraphicsBackend.kitty);
          tui.renderFrameString(120, 32);
          expect(tui.psxMode.lastGraphicsOverlay, contains('\x1B_Ga=T,f=24,o=z,'));
          expect(tui.psxMode.lastDifferentialFrame, isNotNull);

          // On Windows Terminal (no Kitty APC support), HD Kitty must NEVER show a blank screen:
          // it must seamlessly fall back to HD Sixel instead of ignored Kitty APC!
          CliConsole.debugKittyGraphicsOverride = false;
          tui.renderFrameString(120, 32);
          expect(tui.psxMode.effectiveGraphicsBackend, PsxGraphicsBackend.sixel);
          expect(tui.psxMode.lastGraphicsOverlay, contains('\x1BP0;0;0q"1;1;'));

          // And on legacy terminals without Sixel or Kitty, it falls back cleanly to Half-Blocks!
          CliConsole.debugSixelGraphicsOverride = false;
          tui.renderFrameString(120, 32);
          expect(tui.psxMode.effectiveGraphicsBackend, PsxGraphicsBackend.halfBlock);
          expect(tui.psxMode.lastGraphicsOverlay, isNull);

          CliConsole.debugSixelGraphicsOverride = true;
          await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'g'));
          expect(tui.psxMode.graphicsBackend, PsxGraphicsBackend.halfBlock);
          tui.renderFrameString(120, 32);
          tui.renderFrameString(120, 32);
          expect(tui.psxMode.lastGraphicsOverlay, isNull);
          expect(tui.psxMode.lastDifferentialFrame, isNotNull);

          // HD Sixel MUST NEVER auto-pixelate under slow frame times, and dirty-rect
          // partial updates shrink spinning-disc traffic while preserving razor-sharp HD!
          CliConsole.debugSixelGraphicsOverride = true;
          tui.psxMode.graphicsBackend = PsxGraphicsBackend.sixel;
          tui.psxMode.resetDifferentialCache();
          for (var i = 0; i < 12; i++) {
            tui.psxMode.reportFrameTimeMs(28.0);
          }
          expect(tui.psxMode.renderer.drsLevel, 0);
          tui.renderFrameString(120, 32);
          final sharpW = tui.psxMode.renderer.fbWidth;
          expect(sharpW, greaterThanOrEqualTo(450),
              reason: 'HD Sixel must stay razor-sharp and never auto-pixelate');
        } finally {
          CliConsole.debugKittyGraphicsOverride = null;
          CliConsole.debugSixelGraphicsOverride = null;
        }
      } finally {
        controller.dispose();
      }
    });
  });
}

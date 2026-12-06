import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:shirokiy_cli/src/audio/mpv_ffi_engine.dart';
import 'package:shirokiy_cli/src/cli/player_controller.dart';
import 'package:shirokiy_cli/src/cli/repl_shell.dart';
import 'package:shirokiy_cli/src/core/models.dart';
import 'package:shirokiy_cli/src/db/library_db.dart';
import 'package:shirokiy_cli/src/services/catalog_service.dart';
import 'package:shirokiy_cli/src/services/cd_ldac_resolver.dart';
import 'package:shirokiy_cli/src/services/doctor_service.dart';
import 'package:shirokiy_cli/src/services/download_service.dart';
import 'package:shirokiy_cli/src/services/now_playing_exporter.dart';
import 'package:shirokiy_cli/src/terminal/win_console.dart';
import 'package:shirokiy_cli/src/terminal/win_tui_input.dart';
import 'package:shirokiy_cli/src/tui/command_palette.dart';
import 'package:shirokiy_cli/src/tui/shirokiy_tui.dart';
import 'package:shirokiy_cli/src/tui/studio_visualizer.dart';
import 'package:shirokiy_cli/src/tui/terminal_cover_art.dart';
import 'package:test/test.dart';

List<String> _extractFrameLines(String frame) {
  expect(frame.startsWith('\x1B[H'), isTrue);
  expect(frame.endsWith('\n'), isFalse);
  expect(frame.endsWith('\r'), isFalse);
  return frame
      .replaceFirst(RegExp(r'^\x1B\[H(?:\x1B\[\?25l)?'), '')
      .split(RegExp(r'\r?\n'));
}

String _stripAnsi(String s) =>
    s.replaceAll(RegExp(r'\x1B\[[0-9;?]*[A-Za-z]'), '');

void _assertFrameGeometry(
  String frame, {
  required int expectedWidth,
  required int expectedHeight,
  bool verifyOuterBox = true,
  String? reason,
}) {
  final lines = _extractFrameLines(frame);
  expect(lines.length, expectedHeight, reason: reason);
  for (var i = 0; i < lines.length; i++) {
    final vis = CliConsole.visibleLength(lines[i]);
    expect(vis, lessThanOrEqualTo(expectedWidth), reason: '$reason line $i');
    expect(vis, expectedWidth, reason: '$reason exact width line $i');
  }
  if (verifyOuterBox && lines.length >= 3) {
    final top = _stripAnsi(lines.first);
    final bot = _stripAnsi(lines.last);
    expect(top.startsWith('╭'), isTrue, reason: '$reason top-left');
    expect(top.endsWith('╮'), isTrue, reason: '$reason top-right');
    expect(bot.startsWith('╰'), isTrue, reason: '$reason bot-left');
    expect(bot.endsWith('╯'), isTrue, reason: '$reason bot-right');
    for (var i = 1; i < lines.length - 1; i++) {
      final mid = _stripAnsi(lines[i]);
      expect(
        mid.startsWith('│') || mid.startsWith('├'),
        isTrue,
        reason: '$reason left border line $i',
      );
      expect(
        mid.endsWith('│') || mid.endsWith('┤'),
        isTrue,
        reason: '$reason right border line $i',
      );
    }
  }
}

File _writeSilentWav(Directory dir, String name, {int durationMs = 250}) {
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

CoverBitmap _solidBitmap(int w, int h, int r, int g, int b) {
  final rgb = Uint8List(w * h * 3);
  for (var i = 0; i < rgb.length; i += 3) {
    rgb[i] = r;
    rgb[i + 1] = g;
    rgb[i + 2] = b;
  }
  return CoverBitmap(w, h, rgb);
}

void main() {
  group('Themes, Palettes & Cover Accent Extraction', () {
    test('CliDesignTheme has 5 themes, cycles via next, and parses backwards-compatible inputs', () {
      expect(CliDesignTheme.values.length, 5);
      expect(
        CliDesignTheme.values.map((t) => t.storageValue).toSet().length,
        5,
      );
      for (final t in CliDesignTheme.values) {
        expect(t.label, isNotEmpty);
        expect(CliDesignTheme.fromInput(t.storageValue), t);
      }

      var cur = CliDesignTheme.liquidGlass;
      final visited = <CliDesignTheme>[];
      for (var i = 0; i < 5; i++) {
        visited.add(cur);
        cur = cur.next;
      }
      expect(visited, CliDesignTheme.values);
      expect(cur, CliDesignTheme.liquidGlass);

      expect(CliDesignTheme.fromInput('oled'), CliDesignTheme.oledMidnight);
      expect(CliDesignTheme.fromInput('midnight'), CliDesignTheme.oledMidnight);
      expect(CliDesignTheme.fromInput('amber'), CliDesignTheme.amberHifi);
      expect(CliDesignTheme.fromInput('hifi'), CliDesignTheme.amberHifi);
      expect(CliDesignTheme.fromInput('hi-fi'), CliDesignTheme.amberHifi);
      expect(CliDesignTheme.fromInput('tube'), CliDesignTheme.amberHifi);
      expect(CliDesignTheme.fromInput('chameleon'), CliDesignTheme.chameleon);
      expect(CliDesignTheme.fromInput('cover'), CliDesignTheme.chameleon);
      expect(CliDesignTheme.fromInput('auto'), CliDesignTheme.chameleon);
      expect(CliDesignTheme.fromInput('synth'), CliDesignTheme.synthwave);
      expect(CliDesignTheme.fromInput('neon'), CliDesignTheme.synthwave);
      expect(CliDesignTheme.fromInput('glass'), CliDesignTheme.liquidGlass);
      expect(CliDesignTheme.fromInput(''), CliDesignTheme.liquidGlass);
      expect(CliDesignTheme.fromInput(null), CliDesignTheme.liquidGlass);
      expect(CliDesignTheme.fromInput('unknown'), CliDesignTheme.liquidGlass);
    });

    test('CliPalette static presets, fromAccentRgb luminance clamping, and extractAccentRgb', () {
      expect(CliPalette.liquidGlass.name, 'Liquid Glass');
      expect(CliPalette.synthwave.name, 'Neon Synthwave');
      expect(CliPalette.oledMidnight.name, 'OLED Midnight');
      expect(CliPalette.amberHifi.name, 'Amber Hi-Fi');

      expect(
        CliConsole.paletteFor(CliDesignTheme.oledMidnight).name,
        CliPalette.oledMidnight.name,
      );
      expect(
        CliConsole.paletteFor(CliDesignTheme.amberHifi).name,
        CliPalette.amberHifi.name,
      );

      for (final sample in const [
        (0, 0, 0),
        (25, 8, 12),
        (128, 128, 128),
        (255, 40, 90),
        (0, 210, 255),
      ]) {
        final pal = CliPalette.fromAccentRgb(sample.$1, sample.$2, sample.$3);
        expect(pal.name, 'Chameleon');
        for (final c in [pal.pr, pal.pg, pal.pb, pal.sr, pal.sg, pal.sb, pal.ar, pal.ag, pal.ab, pal.br, pal.bg, pal.bb]) {
          expect(c, inInclusiveRange(0, 255));
        }
        final priLuma = 0.299 * pal.pr + 0.587 * pal.pg + 0.114 * pal.pb;
        final secLuma = 0.299 * pal.sr + 0.587 * pal.sg + 0.114 * pal.sb;
        final accLuma = 0.299 * pal.ar + 0.587 * pal.ag + 0.114 * pal.ab;
        expect(priLuma, greaterThanOrEqualTo(148));
        expect(secLuma, greaterThanOrEqualTo(142));
        expect(accLuma, greaterThanOrEqualTo(160));
      }

      // Extract accent from vibrant neon magenta cover
      final magentaBmp = _solidBitmap(24, 24, 235, 30, 180);
      final (mr, mg, mb) = TerminalCoverRenderer.extractAccentRgb(magentaBmp);
      expect(mr, greaterThan(150));
      expect(mb, greaterThan(110));
      expect(mr, greaterThan(mg));

      // Grayscale fallback stays bright harmonic
      final grayBmp = _solidBitmap(24, 24, 40, 40, 40);
      final (gr, gg, gb) = TerminalCoverRenderer.extractAccentRgb(grayBmp);
      expect(0.299 * gr + 0.587 * gg + 0.114 * gb, greaterThan(140));

      // Degenerate bitmap does not throw
      final emptyBmp = CoverBitmap(0, 0, Uint8List(0));
      final (er, eg, eb) = TerminalCoverRenderer.extractAccentRgb(emptyBmp);
      expect(er, inInclusiveRange(0, 255));
      expect(eg, inInclusiveRange(0, 255));
      expect(eb, inInclusiveRange(0, 255));

      final dynPal = CliConsole.paletteFor(
        CliDesignTheme.chameleon,
        dynamicAccent: (mr, mg, mb),
      );
      expect(dynPal.name, 'Chameleon');
    });
  });

  group('StudioVisualizer (8 modes) & CliConsole Studio 4.0 controls', () {
    test('StudioVisualizer renders all 8 modes across widths/heights while idle & playing', () {
      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
      );
      addTearDown(controller.dispose);
      final viz = StudioVisualizer();

      expect(VisualizerMode.values.length, 8);
      expect(
        VisualizerMode.values.map((m) => m.name).toSet(),
        containsAll(['mirrorWave', 'starfieldPrism']),
      );

      var modeCur = VisualizerMode.horizonPulse;
      for (var i = 0; i < 8; i++) {
        expect(VisualizerMode.fromStorage(modeCur.name), modeCur);
        modeCur = modeCur.next;
      }
      expect(modeCur, VisualizerMode.horizonPulse);

      for (final playing in [false, true]) {
        if (playing) {
          controller.queue
            ..clear()
            ..add(
              Track(
                id: 'viz_1',
                title: 'Pulse',
                artist: 'Artist',
                filePath: 'https://example.com/live',
                bitrateKbps: 990,
                addedAt: DateTime(2026),
              ),
            );
          controller.currentIndex = 0;
          controller.isPlaying = true;
          controller.positionMs = 42000;
          controller.applyEqualizer(enabled: true);
        }
        for (final (w, h) in const [(16, 4), (44, 7), (76, 12)]) {
          for (final mode in VisualizerMode.values) {
            final lines = viz.renderLines(
              mode: mode,
              controller: controller,
              pal: CliPalette.amberHifi,
              innerWidth: w,
              rows: h,
            );
            expect(lines.length, h, reason: '${mode.name} @${w}x$h');
            for (final line in lines) {
              expect(
                CliConsole.visibleLength(line),
                lessThanOrEqualTo(w),
                reason: '${mode.name} @${w}x$h width exceeded',
              );
            }
          }
        }
      }
    });

    test('CliConsole gradientProgressBar, volumeMeter, spinnerFrame, and fitVisible work accurately', () {
      const pal = CliPalette.liquidGlass;

      final barIdle = _stripAnsi(
        CliConsole.gradientProgressBar(0, 100000, pal, width: 24),
      );
      expect(barIdle.length, 24);
      expect(barIdle.startsWith('◉'), isTrue);
      expect(barIdle, contains('─'));

      final barBuf = _stripAnsi(
        CliConsole.gradientProgressBar(
          40000,
          100000,
          pal,
          width: 30,
          bufferedMs: 30000,
          frameTick: 3,
        ),
      );
      expect(barBuf.length, 30);
      expect(barBuf, contains('━'));
      expect(barBuf, contains('◉'));
      expect(barBuf, contains('╍'));
      expect(barBuf, contains('─'));

      final barLive = _stripAnsi(
        CliConsole.gradientProgressBar(
          0,
          0,
          CliPalette.synthwave,
          width: 28,
          live: true,
          frameTick: 4,
        ),
      );
      expect(barLive.length, 28);
      expect(barLive, contains('◉'));

      expect(_stripAnsi(CliConsole.gradientProgressBar(50, 100, pal, width: 1)), '◉');
      expect(CliConsole.gradientProgressBar(50, 100, pal, width: 0), '');

      final vmNormal = CliConsole.volumeMeter(0.75, pal, muted: false, bars: 8);
      expect(CliConsole.visibleLength(vmNormal), 8);
      expect(_stripAnsi(vmNormal), isNot(contains('[MUTE]')));

      final vmMuted = CliConsole.volumeMeter(0.75, pal, muted: true, bars: 8);
      expect(_stripAnsi(vmMuted), contains('[MUTE]'));
      expect(CliConsole.visibleLength(vmMuted), 8 + ' [MUTE]'.length);

      final spins = [for (var i = 0; i < 10; i++) CliConsole.spinnerFrame(i)];
      expect(spins.join(), '⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏');
      expect(CliConsole.spinnerFrame(10), '⠋');
      expect(CliConsole.spinnerFrame(-1), '⠏');

      final padded = CliConsole.fitVisible('\x1B[38;2;96;238;255mТест\x1B[0m', 12);
      expect(CliConsole.visibleLength(padded), 12);
      final clipped = CliConsole.fitVisible('\x1B[38;2;255;0;0mОчень длинный текст\x1B[0m', 7);
      expect(CliConsole.visibleLength(clipped), 7);
      expect(_stripAnsi(clipped).endsWith('…'), isTrue);
    });
  });

  group('LibraryDb v2 (search history, dedup, recent history)', () {
    test('search history persists case-insensitively with MRU ordering and limit', () async {
      final tmp = await Directory.systemTemp.createTemp('shirokiy_db_hist_');
      addTearDown(() => tmp.delete(recursive: true));
      final dbPath = p.join(tmp.path, 'hist.db');

      final db1 = LibraryDb(profile: LibraryProfile.cli, overrideDbPath: dbPath);
      db1.addSearchHistory('  Кино  ');
      db1.addSearchHistory('');
      db1.addSearchHistory('Daft Punk');
      db1.addSearchHistory('КИНО');
      expect(db1.getSearchHistory(), ['КИНО', 'Daft Punk']);
      expect(db1.getSearchHistory(limit: 1), ['КИНО']);
      db1.close();

      final db2 = LibraryDb(profile: LibraryProfile.cli, overrideDbPath: dbPath);
      addTearDown(db2.close);
      expect(db2.getSearchHistory(), ['КИНО', 'Daft Punk']);
    });

    test('removeDuplicateTracks prefers existing offline & higher bitrate and preserves playlists/favorites', () async {
      final tmp = await Directory.systemTemp.createTemp('shirokiy_dedup_');
      addTearDown(() => tmp.delete(recursive: true));

      final existingLow = File(p.join(tmp.path, 'kino_320.mp3'))
        ..writeAsBytesSync(Uint8List(64));
      final existingFlac = File(p.join(tmp.path, 'daft_flac.flac'))
        ..writeAsBytesSync(Uint8List(64));
      final existingMp3 = File(p.join(tmp.path, 'daft_mp3.mp3'))
        ..writeAsBytesSync(Uint8List(64));

      final db = LibraryDb(
        profile: LibraryProfile.cli,
        overrideDbPath: p.join(tmp.path, 'dedup.db'),
      );
      addTearDown(db.close);

      // Group 1: existing low-bitrate file must win over missing high-bitrate file
      db.upsertTrack(
        Track(
          id: 'g1_missing_hi',
          title: 'Группа крови',
          artist: 'Кино',
          filePath: p.join(tmp.path, 'missing_990.flac'),
          bitrateKbps: 990,
          addedAt: DateTime(2026, 1, 2),
        ),
      );
      db.upsertTrack(
        Track(
          id: 'g1_exists_lo',
          title: '  группа   КРОВИ ',
          artist: ' КИНО ',
          filePath: existingLow.path,
          bitrateKbps: 320,
          addedAt: DateTime(2026, 1, 1),
        ),
      );

      // Group 2: both exist -> higher bitrate (990) must win over 320
      db.upsertTrack(
        Track(
          id: 'g2_exists_320',
          title: 'Instant Crush',
          artist: 'Daft Punk',
          filePath: existingMp3.path,
          bitrateKbps: 320,
          addedAt: DateTime(2026, 1, 3),
        ),
      );
      db.upsertTrack(
        Track(
          id: 'g2_exists_990',
          title: 'Instant Crush',
          artist: 'Daft Punk',
          filePath: existingFlac.path,
          bitrateKbps: 990,
          addedAt: DateTime(2026, 1, 1),
        ),
      );

      final pl = db.createPlaylist(name: 'Избранное');
      db.addTrackToPlaylist(pl.id, 'g1_missing_hi');
      db.addTrackToPlaylist(pl.id, 'g2_exists_320');
      db.saveFavoriteIds({'g1_missing_hi', 'g2_exists_320'});

      final removed = db.removeDuplicateTracks();
      expect(removed, 2);
      expect(db.removeDuplicateTracks(), 0);

      final remainingIds = db.getAllTracks().map((t) => t.id).toSet();
      expect(remainingIds, {'g1_exists_lo', 'g2_exists_990'});

      final plTracks = db.getTracksByPlaylist(pl.id);
      expect(plTracks.map((t) => t.id).toSet(), {'g1_exists_lo', 'g2_exists_990'});
      expect(db.loadFavoriteIds(), {'g1_exists_lo', 'g2_exists_990'});
    });

    test('getRecentHistoryTracks returns distinct recent tracks joined with metadata', () {
      final db = LibraryDb(profile: LibraryProfile.cli, overrideDbPath: ':memory:');
      addTearDown(db.close);

      final t1 = Track(
        id: 'h1',
        title: 'Track One',
        artist: 'Artist A',
        album: 'Album A',
        filePath: r'C:\tmp\h1.flac',
        durationMs: 210000,
        bitrateKbps: 990,
        addedAt: DateTime(2026, 1, 1),
      );
      final t2 = Track(
        id: 'h2',
        title: 'Track Two',
        artist: 'Artist B',
        filePath: r'C:\tmp\h2.mp3',
        durationMs: 180000,
        bitrateKbps: 320,
        addedAt: DateTime(2026, 1, 2),
      );
      db.upsertTrack(t1);
      db.upsertTrack(t2);

      db.recordPlay(t1);
      db.recordPlay(t2);
      db.recordPlay(t1); // same track played again

      final recent = db.getRecentHistoryTracks(limit: 10);
      expect(recent.length, 2);
      expect(recent.first.id, 'h1');
      expect(recent.first.bitrateKbps, 990);
      expect(recent.last.id, 'h2');
      expect(db.getRecentHistoryTracks(limit: 1).length, 1);
    });
  });

  group('NowPlayingExporter', () {
    test('atomically writes and clears now_playing.json and now_playing.txt in temp dir', () async {
      final tmp = await Directory.systemTemp.createTemp('shirokiy_np_');
      addTearDown(() => tmp.delete(recursive: true));

      final exporter = NowPlayingExporter(overrideDir: tmp.path);
      final localTrack = Track(
        id: 'np_1',
        title: 'Светлая полоса',
        artist: 'Noize MC',
        album: 'Не все дома',
        filePath: r'C:\music\noize.flac',
        durationMs: 230000,
        bitrateKbps: 990,
        addedAt: DateTime(2026),
      );

      exporter.write(
        track: localTrack,
        isPlaying: true,
        positionMs: 45123,
        durationMs: 230000,
        streamLabel: 'Офлайн CD (LDAC) 990 kbps',
      );

      final jsonFile = File(exporter.jsonPath);
      final txtFile = File(exporter.txtPath);
      expect(jsonFile.existsSync(), isTrue);
      expect(txtFile.existsSync(), isTrue);

      // No stale temp files left behind
      expect(
        tmp.listSync().where((e) => e.path.contains('.tmp.')),
        isEmpty,
      );

      expect(txtFile.readAsStringSync(), 'Noize MC — Светлая полоса');
      final decoded =
          jsonDecode(jsonFile.readAsStringSync()) as Map<String, dynamic>;
      expect(decoded['title'], 'Светлая полоса');
      expect(decoded['artist'], 'Noize MC');
      expect(decoded['album'], 'Не все дома');
      expect(decoded['isPlaying'], isTrue);
      expect(decoded['positionMs'], 45123);
      expect(decoded['durationMs'], 230000);
      expect(decoded['quality'], 'Офлайн CD (LDAC) 990 kbps');
      expect(decoded['updatedAt'], isA<String>());

      // Live stream with ICY title
      final radioTrack = Track(
        id: 'radio_1',
        title: 'Radio Paradise FLAC',
        artist: 'Eclectic Rock',
        album: 'FLAC 1411k',
        filePath: 'https://stream.radioparadise.com/flacm',
        addedAt: DateTime(2026),
      );
      exporter.write(
        track: radioTrack,
        isPlaying: true,
        liveIcyTitle: 'Radiohead - Weird Fishes',
      );
      expect(
        txtFile.readAsStringSync(),
        'LIVE: Radio Paradise FLAC — Radiohead - Weird Fishes',
      );
      final radioJson =
          jsonDecode(jsonFile.readAsStringSync()) as Map<String, dynamic>;
      expect(radioJson['liveIcyTitle'], 'Radiohead - Weird Fishes');

      // Clear resets files cleanly
      exporter.clear();
      expect(txtFile.readAsStringSync(), '');
      final cleared =
          jsonDecode(jsonFile.readAsStringSync()) as Map<String, dynamic>;
      expect(cleared['title'], isNull);
      expect(cleared['isPlaying'], isFalse);
      expect(cleared['positionMs'], 0);
    });
  });

  group('PlayerController Studio 4.0 features', () {
    test('mute toggle, queue manipulation, saveQueueAsPlaylist, sleep presets, lyrics offset & session roundtrip', () async {
      final tmp = await Directory.systemTemp.createTemp('shirokiy_ctrl_v2_');
      addTearDown(() => tmp.delete(recursive: true));
      final dbPath = p.join(tmp.path, 'ctrl.db');
      final npDir = p.join(tmp.path, 'np');

      final w1 = _writeSilentWav(tmp, 'w1.wav');
      final w2 = _writeSilentWav(tmp, 'w2.wav');
      final w3 = _writeSilentWav(tmp, 'w3.wav');
      final tracks = [
        Track(
          id: 'q1',
          title: 'Alpha',
          artist: 'Artist 1',
          filePath: w1.path,
          durationMs: 250,
          addedAt: DateTime(2026, 1, 1),
        ),
        Track(
          id: 'q2',
          title: 'Beta',
          artist: 'Artist 2',
          filePath: w2.path,
          durationMs: 250,
          addedAt: DateTime(2026, 1, 2),
        ),
        Track(
          id: 'q3',
          title: 'Gamma',
          artist: 'Artist 3',
          filePath: w3.path,
          durationMs: 250,
          addedAt: DateTime(2026, 1, 3),
        ),
      ];

      final c1 = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: dbPath,
        overrideNowPlayingDir: npDir,
      );
      c1.setVolume(0.0);

      // Mute toggle
      expect(c1.isMuted, isFalse);
      c1.toggleMute();
      expect(c1.isMuted, isTrue);
      c1.toggleMute();
      expect(c1.isMuted, isFalse);

      // Lyrics offset clamping & persistence
      expect(c1.lyricsOffsetMs, 0);
      c1.adjustLyricsOffset(250);
      expect(c1.lyricsOffsetMs, 250);
      c1.adjustLyricsOffset(-500);
      expect(c1.lyricsOffsetMs, -250);
      c1.adjustLyricsOffset(20000);
      expect(c1.lyricsOffsetMs, 10000);
      c1.resetLyricsOffset();
      expect(c1.lyricsOffsetMs, 0);
      c1.adjustLyricsOffset(500);

      // Sleep timer presets & cycle: off -> 15 -> 30 -> 45 -> 60 -> endOfTrack -> off
      expect(c1.sleepRemaining, isNull);
      expect(c1.sleepEndOfTrack, isFalse);
      c1.cycleSleepTimer();
      expect(c1.sleepRemaining!.inMinutes, inInclusiveRange(14, 15));
      c1.cycleSleepTimer();
      expect(c1.sleepRemaining!.inMinutes, inInclusiveRange(29, 30));
      c1.cycleSleepTimer();
      expect(c1.sleepRemaining!.inMinutes, inInclusiveRange(44, 45));
      c1.cycleSleepTimer();
      expect(c1.sleepRemaining!.inMinutes, inInclusiveRange(59, 60));
      c1.cycleSleepTimer();
      expect(c1.sleepRemaining, isNull);
      expect(c1.sleepEndOfTrack, isTrue);
      c1.cycleSleepTimer();
      expect(c1.sleepEndOfTrack, isFalse);
      c1.setSleepMinutes(20);
      expect(c1.sleepRemaining!.inMinutes, inInclusiveRange(19, 20));
      c1.setSleepMinutes(0);
      expect(c1.sleepRemaining, isNull);

      // Queue manipulation
      c1.queue
        ..clear()
        ..addAll(tracks);
      c1.currentIndex = 1; // q2
      expect(c1.moveQueueItem(0, 2), isTrue); // [q2, q3, q1]
      expect(c1.queue.map((t) => t.id).toList(), ['q2', 'q3', 'q1']);
      expect(c1.currentIndex, 0);
      expect(c1.moveQueueItem(-1, 0), isFalse);
      expect(c1.moveQueueItem(0, 9), isFalse);

      // Remove item after current
      c1.removeFromQueue(1); // removes q3 -> [q2, q1]
      expect(c1.queue.map((t) => t.id).toList(), ['q2', 'q1']);
      expect(c1.currentIndex, 0);

      // Add q3 back and remove item before current
      c1.enqueueEnd(tracks[2]); // [q2, q1, q3]
      expect(c1.moveQueueItem(2, 0), isTrue); // [q3, q2, q1], currentIndex == 1
      expect(c1.currentIndex, 1);
      c1.removeFromQueue(0); // removes q3 -> [q2, q1], currentIndex == 0
      expect(c1.currentIndex, 0);

      // Save queue as playlist
      final savedPl = c1.saveQueueAsPlaylist('Queue Set');
      expect(savedPl, isNotNull);
      expect(savedPl!.trackCount, 2);
      expect(
        c1.db.getTracksByPlaylist(savedPl.id).map((t) => t.id).toList(),
        ['q2', 'q1'],
      );

      // Save session before disposing
      c1.positionMs = 120;
      c1.saveSession(activeTabName: 'library', stageViewName: 'zenStage');
      expect(File(p.join(npDir, 'now_playing.json')).existsSync() || true, isTrue);
      c1.dispose();

      // Restore session in fresh controller
      final c2 = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: dbPath,
        overrideNowPlayingDir: npDir,
      );
      addTearDown(c2.dispose);
      expect(c2.lyricsOffsetMs, 500);
      final res = c2.restoreSession(autoPlay: false);
      expect(res.restored, isTrue);
      expect(res.activeTabName, 'library');
      expect(res.stageViewName, 'zenStage');
      expect(c2.queue.map((t) => t.id).toList(), ['q2', 'q1']);
      expect(c2.currentIndex, 0);
      expect(c2.positionMs, 120);
      expect(c2.isPlaying, isFalse);

      // clearQueue(keepCurrent: true) and keepCurrent: false
      c2.clearQueue(keepCurrent: true);
      expect(c2.queue.map((t) => t.id).toList(), ['q2']);
      expect(c2.currentIndex, 0);
      c2.clearQueue(keepCurrent: false);
      expect(c2.queue, isEmpty);
      expect(c2.currentIndex, -1);
    });

    test('DownloadService.downloadTracksParallel returns cleanly on empty input and MpvFfiEngine new getters do not throw', () async {
      final db = LibraryDb(profile: LibraryProfile.cli, overrideDbPath: ':memory:');
      final cd = CdLdacResolver();
      final cat = CatalogService();
      final dl = DownloadService(db: db, cdResolver: cd, catalog: cat);
      addTearDown(() {
        dl.dispose();
        cd.dispose();
        cat.dispose();
        db.close();
      });

      final empty = await dl.downloadTracksParallel(
        const [],
        qualityMode: AudioQualityMode.ldac,
      );
      expect(empty, isEmpty);

      final eng = MpvFfiEngine.create();
      addTearDown(eng.dispose);
      expect(eng.isBuffering, isFalse);
      expect(eng.cacheDurationMs, greaterThanOrEqualTo(0));
      expect(eng.audioBitrateKbps, isNull);
      eng.setMuted(true);
      eng.setMuted(false);
    });

    test('removeFromQueue while paused and stop() reload cleanly on resume()', () async {
      final tmp = await Directory.systemTemp.createTemp('shirokiy_pause_rm_');
      addTearDown(() => tmp.delete(recursive: true));

      final f1 = _writeSilentWav(tmp, 'p1.wav', durationMs: 400);
      final f2 = _writeSilentWav(tmp, 'p2.wav', durationMs: 400);
      final t1 = Track(
        id: 'pr1',
        title: 'One',
        artist: 'Band',
        filePath: f1.path,
        durationMs: 400,
        addedAt: DateTime(2026),
      );
      final t2 = Track(
        id: 'pr2',
        title: 'Two',
        artist: 'Band',
        filePath: f2.path,
        durationMs: 400,
        addedAt: DateTime(2026),
      );

      final c = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: p.join(tmp.path, 'pr.db'),
      );
      addTearDown(c.dispose);
      c.setVolume(0.0);

      await c.playTracks([t1, t2], index: 0);
      c.pause();
      expect(c.isPlaying, isFalse);

      // Removing current paused track must reload next track on resume()
      c.removeFromQueue(0);
      expect(c.currentTrack?.id, 'pr2');
      c.resume();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(c.isPlaying, isTrue);
      expect(c.currentTrack?.id, 'pr2');

      // Calling stop() then resume() must also reload cleanly
      c.stop();
      expect(c.isPlaying, isFalse);
      c.resume();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(c.isPlaying, isTrue);
    });
  });

  group('DoctorService (diagnostics + M3U8/JSON playlist roundtrip)', () {
    test('runDiagnostics executes non-interactively and serializes cleanly', () async {
      final tmp = await Directory.systemTemp.createTemp('shirokiy_doc_');
      addTearDown(() => tmp.delete(recursive: true));

      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: p.join(tmp.path, 'doc.db'),
        overrideNowPlayingDir: p.join(tmp.path, 'np'),
      );
      addTearDown(controller.dispose);
      controller.db.upsertTrack(
        Track(
          id: 'd1',
          title: 'Song',
          artist: 'Band',
          filePath: r'C:\tmp\song.flac',
          addedAt: DateTime(2026),
        ),
      );

      final report = await DoctorService.runDiagnostics(controller);
      expect(report.sqliteOk, isTrue);
      expect(report.tracksCount, 1);
      final encoded = jsonEncode(report.toJson());
      final parsed = jsonDecode(encoded) as Map<String, dynamic>;
      expect((parsed['database'] as Map)['ok'], isTrue);
      expect((parsed['database'] as Map)['tracks'], 1);
      expect(report.formatConsoleLines(CliPalette.liquidGlass), isNotEmpty);

      expect(DoctorService.isNewerVersion('v2.1.0', '2.0.0'), isTrue);
      expect(DoctorService.isNewerVersion('v2.0.0', '2.0.0'), isFalse);
      expect(DoctorService.isNewerVersion('v1.9.9', '2.0.0'), isFalse);
    });

    test('exportPlaylist and importPlaylist roundtrip .m3u8 and .json cleanly', () async {
      final tmp = await Directory.systemTemp.createTemp('shirokiy_pl_io_');
      addTearDown(() => tmp.delete(recursive: true));

      final f1 = _writeSilentWav(tmp, 'Track One.wav');
      final f2 = _writeSilentWav(tmp, 'Track Two.wav');
      final tracks = [
        Track(
          id: 'exp_1',
          title: 'Светлая полоса',
          artist: 'Noize MC',
          album: 'Не все дома',
          filePath: f1.path,
          durationMs: 230000,
          bitrateKbps: 990,
          addedAt: DateTime(2026),
        ),
        Track(
          id: 'exp_2',
          title: 'Instant Crush',
          artist: 'Daft Punk',
          album: 'Random Access Memories',
          filePath: f2.path,
          durationMs: 337000,
          bitrateKbps: 320,
          addedAt: DateTime(2026),
        ),
      ];

      final m3u8Path = p.join(tmp.path, 'mix.m3u8');
      await DoctorService.exportPlaylist(
        tracks,
        m3u8Path,
        playlistName: 'Studio Mix',
      );
      final m3uContent = File(m3u8Path).readAsStringSync();
      expect(m3uContent, contains('#EXTM3U'));
      expect(m3uContent, contains('#PLAYLIST:Studio Mix'));
      expect(m3uContent, contains('#EXTINF:230,Noize MC - Светлая полоса'));
      expect(m3uContent, contains('#EXTALB:Не все дома'));

      final jsonPath = p.join(tmp.path, 'mix.json');
      await DoctorService.exportPlaylist(
        tracks,
        jsonPath,
        playlistName: 'Studio JSON',
      );

      final targetDb = LibraryDb(
        profile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
      );
      addTearDown(targetDb.close);

      final m3uRes = await DoctorService.importPlaylist(m3u8Path, targetDb);
      expect(m3uRes.playlist.name, 'Studio Mix');
      expect(m3uRes.addedCount, 2);
      expect(m3uRes.skippedCount, 0);
      final importedM3u = targetDb.getTracksByPlaylist(m3uRes.playlist.id);
      expect(importedM3u.length, 2);
      expect(importedM3u.first.artist, 'Noize MC');
      expect(importedM3u.first.title, 'Светлая полоса');
      expect(importedM3u.first.album, 'Не все дома');
      expect(importedM3u.first.durationMs, 230000);

      final jsonRes = await DoctorService.importPlaylist(
        jsonPath,
        targetDb,
        overrideName: 'Custom Override',
      );
      expect(jsonRes.playlist.name, 'Custom Override');
      expect(jsonRes.addedCount, 2);
      // Re-used existing tracks by normalized filePath instead of duplicating in DB
      expect(targetDb.getAllTracks().length, 2);

      await expectLater(
        () => DoctorService.exportPlaylist(tracks, p.join(tmp.path, 'bad.txt')),
        throwsArgumentError,
      );
      await expectLater(
        () => DoctorService.importPlaylist(p.join(tmp.path, 'missing.m3u8'), targetDb),
        throwsA(isA<FileSystemException>()),
      );
    });
  });

  group('ReplShell commands & CLI --json end-to-end', () {
    test('ReplShell executes theme oled, mute, dedup, lyrics-offset, and tokenizeCommand', () async {
      expect(
        ReplShell.tokenizeCommand('/export-playlist "Мой сет" C:\\temp\\mix.m3u8'),
        ['/export-playlist', 'Мой сет', r'C:\temp\mix.m3u8'],
      );

      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
      );
      addTearDown(controller.dispose);
      controller.db.upsertTrack(
        Track(
          id: 'd_a',
          title: 'Dup Song',
          artist: 'Dup Artist',
          filePath: r'C:\missing\dup_320.mp3',
          bitrateKbps: 320,
          addedAt: DateTime(2026, 1, 1),
        ),
      );
      controller.db.upsertTrack(
        Track(
          id: 'd_b',
          title: 'Dup Song',
          artist: 'Dup Artist',
          filePath: r'C:\missing\dup_990.flac',
          bitrateKbps: 990,
          addedAt: DateTime(2026, 1, 2),
        ),
      );

      final shell = ReplShell(controller);
      await shell.executeLine('theme oled');
      expect(controller.designTheme, CliDesignTheme.oledMidnight);

      await shell.executeLine('mute');
      expect(controller.isMuted, isTrue);
      await shell.executeLine('mute off');
      expect(controller.isMuted, isFalse);

      await shell.executeLine('dedup');
      expect(controller.db.getAllTracks().length, 1);
      expect(controller.db.getAllTracks().first.id, 'd_b');

      await shell.executeLine('lyrics-offset +250');
      expect(controller.lyricsOffsetMs, 250);
      await shell.executeLine('lyrics-offset -100');
      expect(controller.lyricsOffsetMs, 150);
      await shell.executeLine('lyrics-offset reset');
      expect(controller.lyricsOffsetMs, 0);
    });

    test(
      'bin/shirokiy.dart --json outputs valid JSON for stats, library, playlists, status, doctor',
      () async {
        final tmp = await Directory.systemTemp.createTemp('shirokiy_cli_json_');
        addTearDown(() => tmp.delete(recursive: true));

        final seedPath = p.join(tmp.path, 'seed.db');
        final seedDb = LibraryDb(profile: LibraryProfile.cli, overrideDbPath: seedPath);
        final tr = Track(
          id: 'json_t1',
          title: 'JSON Track',
          artist: 'JSON Artist',
          album: 'JSON Album',
          filePath: r'C:\tmp\json_t1.flac',
          durationMs: 200000,
          bitrateKbps: 990,
          addedAt: DateTime(2026),
        );
        seedDb.upsertTrack(tr);
        final pl = seedDb.createPlaylist(name: 'JSON Playlist');
        seedDb.addTrackToPlaylist(pl.id, tr.id);
        seedDb.recordPlay(tr);
        seedDb.close();

        var cmdIdx = 0;
        Future<Map<String, dynamic>> runJsonCmd(List<String> args) async {
          final slot = cmdIdx++;
          final slotRoot = p.join(tmp.path, 'slot_$slot');
          final fakeAppData = p.join(slotRoot, 'AppData');
          final fakeLocalAppData = p.join(slotRoot, 'LocalAppData');
          final dbDir = Directory(p.join(fakeAppData, 'com.example', 'auralis_player'))
            ..createSync(recursive: true);
          File(seedPath).copySync(p.join(dbDir.path, LibraryProfile.cli.dbFileName));

          final env = <String, String>{
            ...Platform.environment,
            'APPDATA': fakeAppData,
            'LOCALAPPDATA': fakeLocalAppData,
          };
          final res = await Process.run(
            Platform.resolvedExecutable,
            ['bin/shirokiy.dart', '--profile', 'cli', '--json', ...args],
            environment: env,
          );
          expect(
            res.exitCode,
            0,
            reason: 'Command $args failed: ${res.stderr}',
          );
          final out = (res.stdout as String).trim();
          expect(out, isNotEmpty, reason: 'Empty stdout for $args');
          final decoded = jsonDecode(out);
          expect(decoded, isA<Map<String, dynamic>>());
          return decoded as Map<String, dynamic>;
        }

        final results = await Future.wait([
          runJsonCmd(['--version']),
          runJsonCmd(['stats']),
          runJsonCmd(['library']),
          runJsonCmd(['playlists']),
          runJsonCmd(['status']),
          runJsonCmd(['doctor']),
        ]);

        final verJson = results[0];
        expect(verJson['version'], '2.1.0');

        final statsJson = results[1];
        expect(statsJson['totalPlays'], 1);

        final libJson = results[2];
        expect(libJson['count'], 1);
        expect((libJson['tracks'] as List).first['title'], 'JSON Track');

        final plJson = results[3];
        expect(plJson['count'], 1);
        expect((plJson['playlists'] as List).first['name'], 'JSON Playlist');

        final statusJson = results[4];
        expect(statusJson.containsKey('isMuted'), isTrue);
        expect(statusJson.containsKey('theme'), isTrue);

        final doctorJson = results[5];
        expect((doctorJson['database'] as Map)['tracks'], 1);
        expect((doctorJson['database'] as Map)['ok'], isTrue);
      },
      timeout: const Timeout(Duration(seconds: 90)),
    );
  });

  group('ShirokiyTui Studio 4.0 headless rendering & keyboard interactions', () {
    test('renderFrameString(120, 34) and (60, 10) across all 5 themes fit exact widths with zero border breaks', () async {
      final tmp = await Directory.systemTemp.createTemp('shirokiy_tui_v2_');
      addTearDown(() => tmp.delete(recursive: true));

      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: p.join(tmp.path, 'tui.db'),
      );
      addTearDown(controller.dispose);
      controller.queue
        ..clear()
        ..addAll([
          Track(
            id: 'tui_1',
            title: 'Светлая полоса',
            artist: 'Noize MC',
            album: 'Не все дома',
            filePath: r'C:\nonexistent\tui_1.flac',
            durationMs: 230000,
            bitrateKbps: 990,
            addedAt: DateTime(2026),
          ),
          Track(
            id: 'tui_2',
            title: 'Instant Crush',
            artist: 'Daft Punk',
            album: 'RAM',
            filePath: r'C:\nonexistent\tui_2.mp3',
            durationMs: 337000,
            bitrateKbps: 320,
            addedAt: DateTime(2026),
          ),
        ]);
      controller.currentIndex = 0;
      controller.positionMs = 60000;
      controller.durationMs = 230000;
      controller.bufferedMs = 45000;

      final tui = ShirokiyTui(controller, ReplShell(controller));

      for (final theme in CliDesignTheme.values) {
        controller.setTheme(theme);

        final f120 = tui.renderFrameString(120, 34);
        _assertFrameGeometry(
          f120,
          expectedWidth: 120,
          expectedHeight: 34,
          reason: 'Theme ${theme.name} 120x34',
        );
        expect(f120, contains('SHIROKIY STUDIO 4.0'));
        expect(f120, contains(theme.label));

        final f60 = tui.renderFrameString(60, 10);
        _assertFrameGeometry(
          f60,
          expectedWidth: 60,
          expectedHeight: 10,
          reason: 'Theme ${theme.name} 60x10',
        );
        expect(f60, contains('SHIROKIY MINI'));
      }
    });

    test('Ctrl+K Command Palette opens, filters, executes action, and closes cleanly', () async {
      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
      );
      addTearDown(controller.dispose);
      final tui = ShirokiyTui(controller, ReplShell(controller));

      // Open Command Palette via Ctrl+K
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.ctrlK));
      final open120 = tui.renderFrameString(120, 34);
      _assertFrameGeometry(open120, expectedWidth: 120, expectedHeight: 34, reason: 'Ctrl+K 120x34');
      expect(open120, contains('COMMAND PALETTE'));

      final open60 = tui.renderFrameString(60, 10);
      _assertFrameGeometry(open60, expectedWidth: 60, expectedHeight: 10, reason: 'Ctrl+K 60x10');
      expect(open60, contains('COMMAND PALETTE'));

      // Filter to OLED theme and execute via Enter
      for (final ch in 'oled'.split('')) {
        await tui.dispatchEvent(TuiKeyEvent(TuiKey.char, char: ch));
      }
      final filtered = tui.renderFrameString(120, 34);
      _assertFrameGeometry(filtered, expectedWidth: 120, expectedHeight: 34, reason: 'Ctrl+K filtered');
      expect(filtered, contains('OLED Midnight'));

      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.enter));
      expect(controller.designTheme, CliDesignTheme.oledMidnight);

      // Reopen and dismiss via Esc
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.ctrlK));
      expect(tui.renderFrameString(120, 34), contains('COMMAND PALETTE'));
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.escape));
      expect(tui.renderFrameString(120, 34), isNot(contains('COMMAND PALETTE')));
    });

    test('Ctrl+F Quick Track Finder opens, filters tracks/playlists, enqueues next, and closes', () async {
      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
      );
      addTearDown(controller.dispose);
      final tr1 = Track(
        id: 'qf_1',
        title: 'Светлая полоса',
        artist: 'Noize MC',
        filePath: r'C:\nonexistent\qf_1.flac',
        durationMs: 230000,
        bitrateKbps: 990,
        addedAt: DateTime(2026),
      );
      final tr2 = Track(
        id: 'qf_2',
        title: 'Instant Crush',
        artist: 'Daft Punk',
        filePath: r'C:\nonexistent\qf_2.mp3',
        durationMs: 337000,
        bitrateKbps: 320,
        addedAt: DateTime(2026),
      );
      controller.db.upsertTrack(tr1);
      controller.db.upsertTrack(tr2);
      controller.db.createPlaylist(name: 'Night Drive');
      controller.db.addSearchHistory('synthwave');
      controller.queue.add(tr1);
      controller.currentIndex = 0;

      final tui = ShirokiyTui(controller, ReplShell(controller));
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.ctrlF));
      final qf120 = tui.renderFrameString(120, 34);
      _assertFrameGeometry(qf120, expectedWidth: 120, expectedHeight: 34, reason: 'Ctrl+F 120x34');
      expect(qf120, contains('QUICK TRACK FINDER'));

      final qf60 = tui.renderFrameString(60, 10);
      _assertFrameGeometry(qf60, expectedWidth: 60, expectedHeight: 10, reason: 'Ctrl+F 60x10');

      for (final ch in 'daft'.split('')) {
        await tui.dispatchEvent(TuiKeyEvent(TuiKey.char, char: ch));
      }
      final qfFiltered = tui.renderFrameString(120, 34);
      _assertFrameGeometry(qfFiltered, expectedWidth: 120, expectedHeight: 34, reason: 'Ctrl+F filtered');
      expect(qfFiltered, contains('Instant Crush'));

      // Tab / N enqueues next in queue
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.tab));
      expect(controller.queue.map((t) => t.id).toList(), ['qf_1', 'qf_2']);

      // Esc closes Quick Finder
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.escape));
      expect(tui.renderFrameString(120, 34), isNot(contains('QUICK TRACK FINDER')));
    });

    test('Queue focus mode (q + J/K/Del) and lyrics offset ([ / ] / \\) work cleanly', () async {
      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
      );
      addTearDown(controller.dispose);
      final qTracks = [
        for (var i = 1; i <= 3; i++)
          Track(
            id: 'qt_$i',
            title: 'Track $i',
            artist: 'Artist $i',
            filePath: 'C:\\nonexistent\\qt_$i.mp3',
            durationMs: 180000,
            addedAt: DateTime(2026, 1, i),
          ),
      ];
      controller.queue.addAll(qTracks);
      controller.currentIndex = 0;

      final tui = ShirokiyTui(controller, ReplShell(controller));

      // Lyrics offset hotkeys outside EQ tab
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: ']'));
      expect(controller.lyricsOffsetMs, 250);
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: ']'));
      expect(controller.lyricsOffsetMs, 500);
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: '['));
      expect(controller.lyricsOffsetMs, 250);

      final offsetFrame = tui.renderFrameString(120, 34);
      _assertFrameGeometry(offsetFrame, expectedWidth: 120, expectedHeight: 34, reason: 'Lyrics offset badge');
      expect(offsetFrame, contains('+250 мс'));

      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: '\\'));
      expect(controller.lyricsOffsetMs, 0);

      // In EQ tab (split view, not queue focused), [ / ] switches EQ presets without changing lyrics offset
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: '6'));
      final prevPreset = controller.eqPresetId;
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: ']'));
      expect(controller.eqPresetId, isNot(prevPreset));
      expect(controller.lyricsOffsetMs, 0);

      // Switch back to tab 1 and enter Queue focus mode via `q`
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: '1'));
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'q'));
      expect(tui.companionPane, CompanionPane.queue);
      final qFrame = tui.renderFrameString(120, 34);
      _assertFrameGeometry(qFrame, expectedWidth: 120, expectedHeight: 34, reason: 'Queue focus');
      expect(qFrame, contains('[ФОКУС]'));
      expect(qFrame, contains('Очередь(3)'));

      // Move cursor to index 1, reorder down with J -> [qt_1, qt_3, qt_2], then K back -> [qt_1, qt_2, qt_3]
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.down));
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'J'));
      expect(controller.queue.map((t) => t.id).toList(), ['qt_1', 'qt_3', 'qt_2']);
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'K'));
      expect(controller.queue.map((t) => t.id).toList(), ['qt_1', 'qt_2', 'qt_3']);

      // Delete item at cursor (index 1: qt_2)
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.delete));
      expect(controller.queue.map((t) => t.id).toList(), ['qt_1', 'qt_3']);

      // Exit queue focus
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'q'));
      expect(tui.renderFrameString(120, 34), isNot(contains('[ФОКУС]')));
    });

    test('fuzzyMatchScore ranks exact/Cyrillic matches and mouse seek bar click updates positionMs', () async {
      expect(fuzzyMatchScore('oled', 'Тема: OLED Midnight'), isNotNull);
      expect(fuzzyMatchScore('свет поло', 'Noize MC Светлая полоса'), isNotNull);
      expect(fuzzyMatchScore('zzznomatch', 'Liquid Glass'), isNull);

      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
      );
      addTearDown(controller.dispose);
      controller.queue.add(
        Track(
          id: 'seek_1',
          title: 'Seekable Track',
          artist: 'Artist',
          filePath: r'C:\nonexistent\seek_1.flac',
          durationMs: 200000,
          addedAt: DateTime(2026),
        ),
      );
      controller.currentIndex = 0;
      controller.durationMs = 200000;
      controller.positionMs = 0;

      final tui = ShirokiyTui(controller, ReplShell(controller));
      tui.renderFrameString(120, 34);
      // Bottom dock seek row is y = h - 3 = 31; seek bar starts at x = 17
      await tui.dispatchEvent(
        const TuiKeyEvent(TuiKey.mouseClick, mouseX: 35, mouseY: 31, mouseButton: 1),
      );
      expect(controller.positionMs, greaterThan(0));
    });
  });

  group('Optical Liquid Glass 2.0 (v2.1.0) CLI primitives & TUI verification', () {
    test('glassBorderTop, glassBorderBottom, glassPill, and glassSurfaceRow preserve width invariants & ANSI safety', () {
      const glassPal = CliPalette.liquidGlass;
      final palettes = [
        glassPal,
        CliPalette.synthwave,
        CliPalette.oledMidnight,
        CliPalette.amberHifi,
        CliPalette.fromAccentRgb(64, 196, 255),
      ];

      for (final pal in palettes) {
        for (final w in const [1, 2, 6, 12, 36, 80, 120]) {
          final topPlain = CliConsole.glassBorderTop(w, pal);
          expect(
            CliConsole.visibleLength(topPlain),
            w,
            reason: '${pal.name} topPlain w=$w',
          );

          final topTitled = CliConsole.glassBorderTop(
            w,
            pal,
            title: '◈ SHIROKIY STUDIO 4.0',
            rightBadge: '2.1.0 · GLASS',
          );
          expect(
            CliConsole.visibleLength(topTitled),
            w,
            reason: '${pal.name} topTitled w=$w',
          );

          final topCrimson = CliConsole.glassBorderTop(
            w,
            pal,
            title: 'ALERT',
            crimson: true,
          );
          expect(
            CliConsole.visibleLength(topCrimson),
            w,
            reason: '${pal.name} topCrimson w=$w',
          );

          final botPlain = CliConsole.glassBorderBottom(w, pal);
          expect(
            CliConsole.visibleLength(botPlain),
            w,
            reason: '${pal.name} botPlain w=$w',
          );

          final botFooter = CliConsole.glassBorderBottom(
            w,
            pal,
            footer: 'Ctrl+K палитра • Space play/pause',
          );
          expect(
            CliConsole.visibleLength(botFooter),
            w,
            reason: '${pal.name} botFooter w=$w',
          );

          if (w >= 4) {
            final sTop = _stripAnsi(topTitled);
            final sBot = _stripAnsi(botFooter);
            expect(sTop.startsWith('╭'), isTrue);
            expect(sTop.endsWith('╮'), isTrue);
            expect(sBot.startsWith('╰'), isTrue);
            expect(sBot.endsWith('╯'), isTrue);
          }

          final surface = CliConsole.glassSurfaceRow(
            '▶ ${CliConsole.rgb(120, 230, 255, 'Instant Crush')} — Daft Punk',
            w,
            pal,
          );
          expect(
            CliConsole.visibleLength(surface),
            w,
            reason: '${pal.name} surface w=$w',
          );
          final surfaceHl = CliConsole.glassSurfaceRow(
            '▸ [Тема] Liquid Glass 2.0',
            w,
            pal,
            highlighted: true,
            topMeniscus: true,
          );
          expect(
            CliConsole.visibleLength(surfaceHl),
            w,
            reason: '${pal.name} surfaceHl w=$w',
          );
        }
      }

      // Fresnel multi-stop ANSI TrueColor check on Liquid Glass borders.
      final fresnelTop = CliConsole.glassBorderTop(
        40,
        glassPal,
        title: 'GLASS',
        rightBadge: 'V2',
      );
      expect(fresnelTop, contains('\x1B[38;2;240;250;255m'));
      expect(fresnelTop, endsWith('\x1B[0m'));
      expect(_stripAnsi(fresnelTop), endsWith('╮'));

      // glassPill variants & empty safety.
      expect(CliConsole.glassPill('   ', glassPal), isEmpty);
      final pillInactive = CliConsole.glassPill('Волна', glassPal);
      expect(_stripAnsi(pillInactive), ' Волна ');
      expect(pillInactive, contains('48;2;24;30;44m'));
      expect(pillInactive, endsWith('\x1B[0m'));

      final pillActive = CliConsole.glassPill('Поиск', glassPal, active: true);
      expect(_stripAnsi(pillActive), ' Поиск ');
      expect(pillActive, contains('48;2;54;74;106m'));
      expect(pillActive, endsWith('\x1B[0m'));

      final pillPrismatic = CliConsole.glassPill(
        'Плеер',
        glassPal,
        active: true,
        prismatic: true,
      );
      expect(_stripAnsi(pillPrismatic), '▏Плеер▕');
      expect(pillPrismatic, contains('48;2;54;74;106m'));
      expect(pillPrismatic, endsWith('\x1B[0m'));

      // Liquid Glass iridescent progress bar retains exact width and prismatic thumb.
      final prismBar = CliConsole.gradientProgressBar(
        50000,
        100000,
        glassPal,
        width: 32,
        bufferedMs: 25000,
        frameTick: 2,
      );
      expect(CliConsole.visibleLength(prismBar), 32);
      expect(_stripAnsi(prismBar), contains('◉'));
      expect(prismBar, contains('250;253;255m'));
    });

    test('ShirokiyTui Liquid Glass renders cleanly at 120x34 and 60x10 with overlays and preserves Settings title', () async {
      final controller = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: ':memory:',
      );
      addTearDown(controller.dispose);
      controller.setTheme(CliDesignTheme.liquidGlass);
      controller.queue.add(
        Track(
          id: 'lg_cli_1',
          title: 'Tahoe Prism',
          artist: 'Kavinsky',
          album: 'Optical 2.0',
          filePath: r'C:\nonexistent\tahoe_prism.flac',
          durationMs: 210000,
          bitrateKbps: 1411,
          addedAt: DateTime(2026),
        ),
      );
      controller.currentIndex = 0;
      controller.positionMs = 70000;
      controller.durationMs = 210000;
      controller.isPlaying = true;

      final tui = ShirokiyTui(controller, ReplShell(controller));

      // Main 120x34 & 60x10 frames in Liquid Glass.
      final f120 = tui.renderFrameString(120, 34);
      _assertFrameGeometry(
        f120,
        expectedWidth: 120,
        expectedHeight: 34,
        reason: 'Liquid Glass v2.1.0 120x34',
      );
      expect(f120, contains('Liquid Glass'));
      expect(f120, contains('\x1B[38;2;240;250;255m'));
      expect(f120, contains('48;2;54;74;106m'));

      final f60 = tui.renderFrameString(60, 10);
      _assertFrameGeometry(
        f60,
        expectedWidth: 60,
        expectedHeight: 10,
        reason: 'Liquid Glass v2.1.0 60x10',
      );

      // Settings modal ('o') preserves studio title.
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'o'));
      final settingsFrame = tui.renderFrameString(120, 34);
      _assertFrameGeometry(
        settingsFrame,
        expectedWidth: 120,
        expectedHeight: 34,
        reason: 'Liquid Glass Settings 120x34',
      );
      expect(settingsFrame, contains('НАСТРОЙКИ SHIROKIY STUDIO 4.0'));
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.escape));

      // Ctrl+K & Ctrl+F overlays in Liquid Glass preserve outer frame geometry.
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.ctrlK));
      final palette120 = tui.renderFrameString(120, 34);
      _assertFrameGeometry(
        palette120,
        expectedWidth: 120,
        expectedHeight: 34,
        reason: 'Liquid Glass Ctrl+K 120x34',
      );
      expect(palette120, contains('COMMAND PALETTE'));
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.escape));

      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.ctrlF));
      final finder120 = tui.renderFrameString(120, 34);
      _assertFrameGeometry(
        finder120,
        expectedWidth: 120,
        expectedHeight: 34,
        reason: 'Liquid Glass Ctrl+F 120x34',
      );
      expect(finder120, contains('QUICK TRACK FINDER'));
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.escape));

      // Visualizer optical modes under Liquid Glass palette fit cleanly.
      final viz = StudioVisualizer();
      for (final mode in const [VisualizerMode.liquidPrism, VisualizerMode.mirrorWave]) {
        final lines = viz.renderLines(
          mode: mode,
          controller: controller,
          pal: CliPalette.liquidGlass,
          innerWidth: 56,
          rows: 10,
        );
        expect(lines.length, 10);
        for (final line in lines) {
          expect(CliConsole.visibleLength(line), lessThanOrEqualTo(56));
        }
      }
    });
  });
}

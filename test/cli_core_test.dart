import 'dart:io';
import 'dart:typed_data';

import 'package:shirokiy_cli/src/audio/equalizer_presets.dart';
import 'package:shirokiy_cli/src/cli/player_controller.dart';
import 'package:shirokiy_cli/src/cli/repl_shell.dart';
import 'package:shirokiy_cli/src/core/models.dart';
import 'package:shirokiy_cli/src/db/library_db.dart';
import 'package:shirokiy_cli/src/services/catalog_service.dart';
import 'package:shirokiy_cli/src/services/lyrics_service.dart';
import 'package:shirokiy_cli/src/services/no_censure_matcher.dart';
import 'package:shirokiy_cli/src/services/radio_service.dart';
import 'package:shirokiy_cli/src/terminal/win_console.dart';
import 'package:shirokiy_cli/src/terminal/win_tui_input.dart';
import 'package:shirokiy_cli/src/tui/discord_stream_window.dart';
import 'package:shirokiy_cli/src/tui/shirokiy_tui.dart';
import 'package:shirokiy_cli/src/tui/studio_visualizer.dart';
import 'package:shirokiy_cli/src/tui/terminal_cover_art.dart';
import 'package:test/test.dart';

void main() {
  test('Equalizer has 30 presets and generates valid lavfi graph', () {
    expect(kEqualizerPresets.length, 30);
    final af = buildMpvAudioFilterGraph(
      enabled: true,
      bandGainsDb: kEqualizerPresets[1].gains,
      preampDb: -1.5,
      normalizeLoudness: true,
      trimSilence: true,
    );
    expect(af, isNot(startsWith('lavfi=[')));
    expect(af, contains('volume=-1.5dB'));
    expect(af, contains('equalizer=f=31:'));
    expect(af, contains('dynaudnorm'));
    expect(af, contains('silenceremove'));
  });

  test('ReplShell.tokenizeCommand preserves quoted arguments cleanly', () {
    final tokens = ReplShell.tokenizeCommand(
      '/playlist create "Мой сет 2026" \'второй аргумент\'',
    );
    expect(tokens, ['/playlist', 'create', 'Мой сет 2026', 'второй аргумент']);
  });

  test('LibraryDb performs full track, playlist, favorite, stats, and settings persistence', () {
    final db = LibraryDb(profile: LibraryProfile.cli, overrideDbPath: ':memory:');
    try {
      final track = Track(
        id: 't_1',
        title: 'Саппорт',
        artist: 'KSB muzic',
        album: 'Маме не покажем!!',
        filePath: r'C:\tmp\support.flac',
        durationMs: 98000,
        bitrateKbps: 990,
        addedAt: DateTime.now(),
      );
      db.upsertTrack(track);
      expect(db.getAllTracks().length, 1);
      expect(db.searchTracks('Саппорт').length, 1);

      final pl = db.createPlaylist(name: 'Рок');
      db.addTrackToPlaylist(pl.id, track.id);
      expect(db.getTracksByPlaylist(pl.id).length, 1);

      db.saveFavoriteIds({track.id});
      expect(db.loadFavoriteIds(), {'t_1'});

      db.recordPlay(track);
      final stats = db.getListeningStats();
      expect(stats.totalPlays, 1);
      expect(stats.topArtists.first.artist, 'KSB muzic');

      db.setSetting('audio_quality_mode', AudioQualityMode.noCensure.storageValue);
      expect(
        AudioQualityMode.fromInput(db.getSetting('audio_quality_mode')),
        AudioQualityMode.noCensure,
      );
    } finally {
      db.close();
    }
  });

  test('CatalogService restores deleted albums and album tracks in No Censure mode', () {
    final currentAlbums = [
      const RemoteAlbum(
        id: 'dz_1',
        title: 'Ксб музик 3',
        artistName: 'KSB muzic',
        sourceId: 'deezer',
        releaseDate: '2024-12-17',
      ),
    ];
    final mbArchive = [
      const RemoteAlbum(
        id: 'mb_1',
        title: 'Удалённый Альбом',
        artistName: 'KSB muzic',
        sourceId: 'musicbrainz',
        releaseDate: '2023-05-01',
        isRestoredAlbum: true,
      ),
    ];
    final mergedAlbums = CatalogService.mergeDiscographyWithArchives(
      currentAlbums: currentAlbums,
      archiveLists: [mbArchive],
    );
    expect(mergedAlbums.length, 2);
    expect(mergedAlbums.last.isRestoredAlbum, isTrue);

    final mergedTracks = CatalogService.mergeAlbumWithOriginalTracklist(
      albumId: '749406611',
      albumTitle: 'Маме не покажем!!',
      albumArtist: 'KSB muzic',
      currentEntries: const [
        AlbumCatalogEntry(
          track: RemoteTrack(
            id: 'dz_4',
            title: 'Саппорт',
            artist: 'KSB muzic',
            sourceId: 'yt_dlp_yt',
            pageUrl: 'ytsearch1:KSB muzic - Саппорт audio',
          ),
        ),
      ],
      archiveTracklists: const [
        [
          AlbumArchiveTrack(trackNumber: 1, title: 'Отчим', artist: 'KSB muzic'),
          AlbumArchiveTrack(trackNumber: 2, title: 'Саппорт', artist: 'KSB muzic'),
        ],
      ],
    );
    expect(mergedTracks.map((t) => t.title).toList(), ['Отчим', 'Саппорт']);
    expect(mergedTracks.first.isRestoredTrack, isTrue);
  });

  test('LyricsService parses LRC timestamps & NoCensureMatcher detects uncensored', () {
    final lines = LyricsService.parseLrc('[00:12.50] Строка один\n[01:05.00] Строка два');
    expect(lines.length, 2);
    expect(lines.first.timestampMs, 12500);
    expect(NoCensureMatcher.looksUncensoredOrDeleted('Трек (Без цензуры)'), isTrue);
    expect(NoCensureMatcher.looksCensored('Song (Clean Version)'), isTrue);
  });

  test('CliConsole.fitVisible keeps exact visible width with ANSI and Cyrillic', () {
    final padded = CliConsole.fitVisible('\x1B[38;2;112;214;255mКишлак\x1B[0m', 10);
    expect(CliConsole.visibleLength(padded), 10);

    final cut = CliConsole.fitVisible('Очень длинная строка для терминала', 12);
    expect(CliConsole.visibleLength(cut), 12);
  });

  test('StudioVisualizer renders exact rows for all 6 modes', () {
    final controller = PlayerController(
      initialProfile: LibraryProfile.cli,
      overrideDbPath: ':memory:',
    );
    addTearDown(controller.dispose);
    final viz = StudioVisualizer();

    expect(VisualizerMode.values.length, 6);
    for (final mode in VisualizerMode.values) {
      final rows = viz.renderLines(
        mode: mode,
        controller: controller,
        pal: CliPalette.liquidGlass,
        innerWidth: 48,
        rows: 8,
      );
      expect(rows.length, 8, reason: 'Mode ${mode.name} row count mismatch');
      for (final line in rows) {
        expect(CliConsole.visibleLength(line), lessThanOrEqualTo(48));
      }
    }
  });

  test('ShirokiyTui renders 30x110 frame cleanly across all tabs and panes', () {
    final controller = PlayerController(
      initialProfile: LibraryProfile.cli,
      overrideDbPath: ':memory:',
    );
    addTearDown(controller.dispose);
    final shell = ReplShell(controller);
    final tui = ShirokiyTui(controller, shell);

    for (final tab in StudioTab.values) {
      tui.activeTab = tab;
      for (final pane in CompanionPane.values) {
        tui.companionPane = pane;
        final frame = tui.renderFrameString(110, 30);
        expect(frame.startsWith('\x1B[H'), isTrue);
        expect(frame.endsWith('\n'), isFalse);
        expect(frame.endsWith('\r'), isFalse);
        final lines = frame
            .replaceFirst(RegExp(r'^\x1B\[H(?:\x1B\[\?25l)?'), '')
            .split(RegExp(r'\r?\n'))
            .where((l) => l.isNotEmpty)
            .toList();
        expect(lines.length, 30, reason: 'Tab ${tab.name} pane ${pane.name}');
        for (final line in lines) {
          expect(CliConsole.visibleLength(line), 110);
        }
      }
    }

    controller.setTheme(CliDesignTheme.synthwave);
    controller.setQualityMode(AudioQualityMode.noCensure);
    tui.activeTab = StudioTab.wave;
    tui.companionPane = CompanionPane.lyrics;
    final synthFrame = tui.renderFrameString(110, 30);
    expect(synthFrame, contains('SHIROKIY STUDIO'));
    expect(synthFrame, contains('1 Волна'));
    expect(synthFrame, contains('6 EQ'));
    expect(synthFrame, contains('NO CEN'));
    expect(synthFrame, contains('Neon Synthwave'));
    expect(synthFrame, contains('Текст (LRCLIB)'));
  });

  test('CliConsole.init completes without crashing on Windows', () {
    CliConsole.init();
    expect(CliConsole.width, greaterThanOrEqualTo(68));
    expect(CliConsole.height, greaterThanOrEqualTo(22));
  });

  test('TerminalCoverCache proceduralFallback and TerminalCoverRenderer render exact boxes', () {
    final cache = TerminalCoverCache();
    addTearDown(cache.dispose);
    final bmp = cache.proceduralFallback(
      'Noize MC|Светлая полоса',
      CliPalette.liquidGlass,
      24,
      24,
      crimson: false,
    );
    expect(bmp.rgb.length, 24 * 24 * 3);
    expect(bmp.avgR, inInclusiveRange(55, 245));
    expect(bmp.avgG, inInclusiveRange(55, 245));
    expect(bmp.avgB, inInclusiveRange(55, 245));

    final renderer = TerminalCoverRenderer();
    for (final style in CoverRenderStyle.values) {
      for (final fx in CoverMotionFx.values) {
        for (final noCen in [false, true]) {
          final lines = renderer.renderCoverStage(
            bitmap: bmp,
            style: style,
            fx: fx,
            pal: noCen ? CliPalette.synthwave : CliPalette.liquidGlass,
            cols: 20,
            rows: 10,
            frameTick: 7,
            energy: 0.72,
            trackSeed: 'seed_${style.name}_${fx.name}_$noCen',
            isNoCensure: noCen,
          );
          expect(lines.length, 10, reason: '${style.name}/${fx.name}');
          for (final l in lines) {
            expect(CliConsole.visibleLength(l), 20);
          }
        }
      }
    }

    final card = renderer.renderMiniCard(
      title: '1. Светлая полоса',
      subtitle: '2025 • Альбом',
      bitmap: bmp,
      pal: CliPalette.synthwave,
      cardWidth: 20,
      artRows: 3,
      selected: true,
      crimson: true,
      badge: 'УДАЛЁН',
    );
    expect(card.length, 7);
    for (final l in card) {
      expect(CliConsole.visibleLength(l), 20);
    }
  });

  test('RadioService curated list, Track.isStreamUrl, and favorites persistence', () {
    final db = LibraryDb(profile: LibraryProfile.cli, overrideDbPath: ':memory:');
    addTearDown(db.close);
    final radio = RadioService();
    addTearDown(radio.dispose);

    expect(RadioService.curatedStations.length, greaterThanOrEqualTo(15));
    expect(RadioService.curatedStations.any((s) => s.isLossless), isTrue);
    expect(
      RadioService.curatedStations.any((s) => s.genre.toLowerCase().contains('synthwave')),
      isTrue,
    );

    final station = RadioService.curatedStations.first;
    final streamTrack = Track(
      id: 'radio_${station.id}',
      title: station.name,
      artist: station.genre,
      filePath: station.streamUrl,
      addedAt: DateTime.now(),
    );
    expect(streamTrack.isStreamUrl, isTrue);
    expect(streamTrack.isRemote, isFalse);

    expect(radio.isFavorite(db, station.id), isFalse);
    expect(radio.toggleFavorite(db, station), isTrue);
    expect(radio.isFavorite(db, station.id), isTrue);
    expect(radio.getFavorites(db).single.id, station.id);
    expect(radio.toggleFavorite(db, station), isFalse);
    expect(radio.isFavorite(db, station.id), isFalse);
  });

  test('ShirokiyTui Studio 2.0 renders exact sizes across 8 tabs, 3 stage views & all cover FX', () {
    final controller = PlayerController(
      initialProfile: LibraryProfile.cli,
      overrideDbPath: ':memory:',
    );
    addTearDown(controller.dispose);
    final shell = ReplShell(controller);

    expect(StudioTab.values.length, 8);

    for (final style in CoverRenderStyle.values) {
      for (final fx in CoverMotionFx.values) {
        controller.db.setSetting('cli_cover_style', style.name);
        controller.db.setSetting('cli_cover_fx', fx.name);
        final tui = ShirokiyTui(controller, shell);

        for (final size in [(120, 34), (90, 24)]) {
          for (final view in StudioStageView.values) {
            tui.stageView = view;
            for (final tab in StudioTab.values) {
              tui.activeTab = tab;
              final frame = tui.renderFrameString(size.$1, size.$2);
              expect(frame.endsWith('\n'), isFalse);
              final lines = frame
                  .replaceFirst(RegExp(r'^\x1B\[H(?:\x1B\[\?25l)?'), '')
                  .split(RegExp(r'\r?\n'))
                  .where((l) => l.isNotEmpty)
                  .toList();
              expect(
                lines.length,
                size.$2,
                reason: '${style.name}/${fx.name}/${view.name}/${tab.name} @${size.$1}x${size.$2}',
              );
              for (final line in lines) {
                expect(
                  CliConsole.visibleLength(line),
                  size.$1,
                  reason: '${style.name}/${fx.name}/${view.name}/${tab.name} @${size.$1}x${size.$2}',
                );
              }
            }
          }
        }
      }
    }

    final checkTui = ShirokiyTui(controller, shell);
    checkTui.activeTab = StudioTab.radio;
    checkTui.stageView = StudioStageView.split;
    final radioFrame = checkTui.renderFrameString(120, 34);
    expect(radioFrame, contains('8 Радио'));
    expect(radioFrame, contains('РАДИО ЭФИР'));
    expect(radioFrame, contains('Radio Paradise'));
  });

  test('WinTuiInput normalizes Russian ЙЦУКЕН hotkeys to QWERTY', () {
    expect(WinTuiInput.normalizeHotkeyRuToEn('й'), 'q');
    expect(WinTuiInput.normalizeHotkeyRuToEn('ы'), 's');
    expect(WinTuiInput.normalizeHotkeyRuToEn('щ'), 'o');
    expect(WinTuiInput.normalizeHotkeyRuToEn('п'), 'g');
    expect(WinTuiInput.normalizeHotkeyRuToEn('П'), 'G');
    expect(WinTuiInput.normalizeHotkeyRuToEn('Р'), 'H');
    expect(WinTuiInput.normalizeHotkeyRuToEn('У'), 'E');
    expect(WinTuiInput.normalizeHotkeyRuToEn('Й'), 'Q');
    expect(WinTuiInput.normalizeHotkeyRuToEn('a'), 'a');
  });

  test('TerminalCoverRenderer HD Sixel, HD Kitty, 3D Slab & ZenBackdrops render cleanly', () {
    final cache = TerminalCoverCache();
    addTearDown(cache.dispose);
    final bmp = cache.proceduralFallback(
      '3d_slab_test',
      CliPalette.liquidGlass,
      48,
      48,
    );
    final renderer = TerminalCoverRenderer();

    final slab = renderer.projectSlab3d(
      src: bmp,
      outW: 36,
      outH: 36,
      frameTick: 12,
      energy: 0.8,
      pal: CliPalette.synthwave,
      isNoCensure: false,
    );
    expect(slab.width, 36);
    expect(slab.height, 36);
    expect(slab.rgb.length, 36 * 36 * 3);

    final sixel = TerminalCoverRenderer.encodeSixel(slab);
    expect(sixel, startsWith('\x1BP0;0;0q"1;1;36;36'));
    expect(sixel, endsWith('\x1B\\'));

    final kitty = TerminalCoverRenderer.encodeKittyRgb(slab, cols: 16, rows: 8);
    expect(kitty, startsWith('\x1B_Ga=T,f=24,s=36,v=36,c=16,r=8,q=2'));

    for (final bg in ZenBackdrop.values) {
      for (final isLeft in [true, false]) {
        final flank = renderer.renderZenBackdropFlank(
          backdrop: bg,
          isLeft: isLeft,
          cols: 14,
          rows: 9,
          frameTick: 5,
          energy: 0.65,
          pal: CliPalette.liquidGlass,
          isNoCensure: false,
        );
        expect(flank.length, 9);
        for (final line in flank) {
          expect(CliConsole.visibleLength(line), 14);
        }
      }
    }
  });

  test('ShirokiyTui Studio 3.0 Mini-Bar, Settings Modal, HD Overlays & F1..F4 Library work', () async {
    final controller = PlayerController(
      initialProfile: LibraryProfile.cli,
      overrideDbPath: ':memory:',
    );
    addTearDown(controller.dispose);

    // Seed duplicate track (320k + 990k LDAC) and distinct albums/artists
    controller.db.upsertTrack(
      Track(
        id: 't_std',
        title: 'Светлая полоса',
        artist: 'Noize MC',
        album: 'Не все дома',
        filePath: r'C:\nonexistent_std.mp3',
        durationMs: 230000,
        bitrateKbps: 320,
        addedAt: DateTime.now(),
      ),
    );
    controller.db.upsertTrack(
      Track(
        id: 't_ldac',
        title: 'Светлая полоса',
        artist: 'Noize MC',
        album: 'Не все дома',
        filePath: r'C:\nonexistent_ldac.flac',
        durationMs: 230000,
        bitrateKbps: 990,
        addedAt: DateTime.now(),
      ),
    );
    controller.db.upsertTrack(
      Track(
        id: 't_other',
        title: 'Instant Crush',
        artist: 'Daft Punk',
        album: 'Random Access Memories',
        filePath: r'C:\nonexistent_ram.flac',
        durationMs: 337000,
        bitrateKbps: 990,
        addedAt: DateTime.now(),
      ),
    );

    final shell = ReplShell(controller);
    controller.db.setSetting('cli_cover_style', CoverRenderStyle.hdSixel.name);
    final tui = ShirokiyTui(controller, shell);

    // Compact Mini-Bar (explicit + auto-triggered at height < 14)
    for (final dims in [(40, 3), (52, 4), (80, 6)]) {
      final f = tui.renderFrameString(dims.$1, dims.$2);
      expect(f.endsWith('\n'), isFalse);
      final rows = f
          .replaceFirst(RegExp(r'^\x1B\[H(?:\x1B\[\?25l)?'), '')
          .split(RegExp(r'\r?\n'))
          .where((l) => l.isNotEmpty)
          .toList();
      expect(rows.length, dims.$2);
      for (final row in rows) {
        expect(CliConsole.visibleLength(row), dims.$1);
      }
      expect(f, contains('MINI'));
    }

    // HD Sixel & Kitty graphics output wrapper
    final sixelFrame = tui.renderFrameWithGraphics(110, 30);
    expect(sixelFrame, contains('\x1B[?2026h'));
    expect(sixelFrame, contains('\x1BP0;0;0q'));
    expect(sixelFrame, contains('\x1B[?2026l'));

    // F1 deduplicated library (3 raw -> 2 deduped preferring LDAC 990k)
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.f1));
    final f1Frame = tui.renderFrameString(110, 30);
    expect(f1Frame, contains('МЕДИАТЕКА (2)'));

    // F2 Albums grouping & F3 Artists grouping
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.f2));
    expect(tui.renderFrameString(110, 30), contains('АЛЬБОМЫ (2)'));
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.f3));
    expect(tui.renderFrameString(110, 30), contains('АРТИСТЫ (2)'));

    // Russian layout hotkey 'щ' (= 'o') opens Settings Modal
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'щ'));
    final settingsFrame = tui.renderFrameString(110, 30);
    expect(settingsFrame, contains('НАСТРОЙКИ SHIROKIY STUDIO 3.0'));
    expect(settingsFrame, contains('WASAPI Exclusive'));

    // Toggle WASAPI Exclusive row inside Settings Modal
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.down));
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.enter));
    expect(controller.wasapiExclusive, isTrue);

    // Close settings modal and verify Russian 'ы' (= 's') cycles stage view
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.escape));
    expect(tui.stageView, StudioStageView.split);
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'ы'));
    expect(tui.stageView, StudioStageView.zenStage);
    final zenFrame = tui.renderFrameString(120, 34);
    expect(zenFrame, contains('ZEN STAGE'));
    expect(zenFrame, contains('Prism Wings'));
  });

  test('Non-visual fix 1: missing local file, next/prev and invalid palette command isolate errors', () async {
    final controller = PlayerController(
      initialProfile: LibraryProfile.cli,
      overrideDbPath: ':memory:',
    );
    addTearDown(controller.dispose);
    controller.db.upsertTrack(
      Track(
        id: 'missing1',
        title: 'Ghost Track One',
        artist: 'NullArtist',
        album: 'GhostAlbum',
        filePath: r'C:\nonexistent\missing1.mp3',
        addedAt: DateTime(2026),
      ),
    );
    controller.db.upsertTrack(
      Track(
        id: 'missing2',
        title: 'Ghost Track Two',
        artist: 'NullArtist',
        album: 'GhostAlbum',
        filePath: r'C:\nonexistent\missing2.mp3',
        addedAt: DateTime(2026, 1, 2),
      ),
    );

    final shell = ReplShell(controller);
    final tui = ShirokiyTui(controller, shell);

    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: '4'));
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.enter));
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'n'));
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'b'));

    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: ':'));
    for (final ch in 'unknown_bad_cmd'.split('')) {
      await tui.dispatchEvent(TuiKeyEvent(TuiKey.char, char: ch));
    }
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.enter));

    final frame = tui.renderFrameString(120, 34);
    expect(frame, isNotEmpty);
  });

  test('Non-visual fix 2: playlist add a vs A-B loop A and live radio FK guard', () async {
    final controller = PlayerController(
      initialProfile: LibraryProfile.cli,
      overrideDbPath: ':memory:',
    );
    addTearDown(controller.dispose);

    final t1 = Track(
      id: 't1',
      title: 'Local Anthem',
      artist: 'Shirokiy Band',
      album: 'LocalLP',
      filePath: r'C:\nonexistent\local_anthem.mp3',
      durationMs: 180000,
      addedAt: DateTime(2026),
    );
    controller.db.upsertTrack(t1);
    final pl = controller.db.createPlaylist(name: 'Rock Mix');

    controller.queue
      ..clear()
      ..add(t1);
    controller.currentIndex = 0;

    final shell = ReplShell(controller);
    final tui = ShirokiyTui(controller, shell);

    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: '5'));
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'a'));

    final added = controller.db.getTracksByPlaylist(pl.id);
    expect(added.length, 1);
    expect(added.first.id, 't1');
    expect(controller.loopAMs, isNull);

    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'A'));
    expect(controller.loopAMs, 0);

    controller.queue
      ..clear()
      ..add(
        Track(
          id: 'radio_test',
          title: 'Test FM',
          artist: 'Radio',
          filePath: 'https://example.com/stream.mp3',
          addedAt: DateTime(2026),
        ),
      );
    controller.currentIndex = 0;

    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'a'));
    expect(controller.db.getTracksByPlaylist(pl.id).length, 1);
  });

  test('Non-visual fix 3: switching profile P resets stale views, filter and cursor', () async {
    final controller = PlayerController(
      initialProfile: LibraryProfile.cli,
      overrideDbPath: ':memory:',
    );
    addTearDown(controller.dispose);
    controller.db.upsertTrack(
      Track(
        id: 'p1',
        title: 'Profile Track',
        artist: 'Artist One',
        album: 'Album A',
        filePath: r'C:\nonexistent\p1.mp3',
        addedAt: DateTime(2026),
      ),
    );
    controller.db.createPlaylist(name: 'Pl One');

    final shell = ReplShell(controller);
    final tui = ShirokiyTui(controller, shell);

    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: '4'));
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.f2));
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.enter));
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: '/'));
    for (final ch in 'zzz_nonexistent'.split('')) {
      await tui.dispatchEvent(TuiKeyEvent(TuiKey.char, char: ch));
    }
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.enter));

    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: '5'));
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.enter));
    expect(tui.renderFrameString(120, 34), contains('Pl One'));

    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'P'));
    expect(tui.renderFrameString(120, 34), isNot(contains('◂ Pl One')));

    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: '4'));
    final libFrame = tui.renderFrameString(120, 34);
    expect(libFrame, isNot(contains('zzz_nonexistent')));
  });

  test('Non-visual fix 4: out-of-bounds cursor, mouse wheel and clicks stay RangeError-free', () async {
    final controller = PlayerController(
      initialProfile: LibraryProfile.cli,
      overrideDbPath: ':memory:',
    );
    addTearDown(controller.dispose);
    controller.db.upsertTrack(
      Track(
        id: 'm1',
        title: 'Bound Track',
        artist: 'Bound Artist',
        album: 'Bound Album',
        filePath: r'C:\nonexistent\m1.mp3',
        addedAt: DateTime(2026),
      ),
    );

    final shell = ReplShell(controller);
    final tui = ShirokiyTui(controller, shell);

    for (final tabChar in ['4', '5', '2']) {
      await tui.dispatchEvent(TuiKeyEvent(TuiKey.char, char: tabChar));
      for (var i = 0; i < 6; i++) {
        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.down));
      }
      for (var i = 0; i < 3; i++) {
        await tui.dispatchEvent(const TuiKeyEvent(TuiKey.up));
      }
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'N'));
      await tui.dispatchEvent(const TuiKeyEvent(TuiKey.enter));
      await tui.dispatchEvent(
        const TuiKeyEvent(TuiKey.mouseWheelDown, mouseX: 10, mouseY: 10),
      );
      await tui.dispatchEvent(
        const TuiKeyEvent(TuiKey.mouseWheelUp, mouseX: 10, mouseY: 10),
      );
      tui.renderFrameString(80, 24);
      for (var y = 0; y < 34; y += 3) {
        await tui.dispatchEvent(
          TuiKeyEvent(TuiKey.mouseClick, mouseX: 10, mouseY: y, mouseButton: 1),
        );
      }
      expect(tui.renderFrameString(140, 40), isNotEmpty);
    }
  });

  File writeSilentWav(Directory dir, String name, {int durationMs = 300}) {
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
    final f = File('${dir.path}${Platform.pathSeparator}$name');
    f.writeAsBytesSync(bytes, flush: true);
    return f;
  }

  test('Auto-advance progresses through album/playlist tracks including live libmpv EOF', () async {
    final tmpDir = Directory.systemTemp.createTempSync('shirokiy_eof_test_');
    addTearDown(() {
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final f1 = writeSilentWav(tmpDir, 't1.wav');
    final f2 = writeSilentWav(tmpDir, 't2.wav');
    final f3 = writeSilentWav(tmpDir, 't3.wav');
    final tracks = [
      Track(
        id: 'eof1',
        title: 'Track 1',
        artist: 'Band',
        album: 'Suite',
        filePath: f1.path,
        durationMs: 300,
        addedAt: DateTime(2026),
      ),
      Track(
        id: 'eof2',
        title: 'Track 2',
        artist: 'Band',
        album: 'Suite',
        filePath: f2.path,
        durationMs: 300,
        addedAt: DateTime(2026),
      ),
      Track(
        id: 'eof3',
        title: 'Track 3',
        artist: 'Band',
        album: 'Suite',
        filePath: f3.path,
        durationMs: 300,
        addedAt: DateTime(2026),
      ),
    ];

    final controller = PlayerController(
      initialProfile: LibraryProfile.cli,
      overrideDbPath: ':memory:',
    );
    addTearDown(controller.dispose);
    controller.setVolume(0.0);

    await controller.playTracks(tracks, index: 0);
    expect(controller.currentIndex, 0);

    await controller.triggerTrackCompletedForTest();
    expect(controller.currentIndex, 1);

    await controller.triggerTrackCompletedForTest();
    expect(controller.currentIndex, 2);

    controller.repeatMode = RepeatMode.all;
    await controller.triggerTrackCompletedForTest();
    expect(controller.currentIndex, 0);

    controller.repeatMode = RepeatMode.one;
    await controller.triggerTrackCompletedForTest();
    expect(controller.currentIndex, 0);

    // Real libmpv EOF auto-advance (keep-open=yes + ticker)
    controller.repeatMode = RepeatMode.off;
    await controller.playTracks([tracks[0], tracks[1]], index: 0);
    for (var i = 0; i < 35; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (controller.currentIndex == 1) break;
    }
    expect(controller.currentIndex, 1);
  });

  test('Shuffle/unshuffle restores queue order and Z shuffle-plays playlists/library', () async {
    final tmpDir = Directory.systemTemp.createTempSync('shirokiy_shuf_test_');
    addTearDown(() {
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final controller = PlayerController(
      initialProfile: LibraryProfile.cli,
      overrideDbPath: ':memory:',
    );
    addTearDown(controller.dispose);
    controller.setVolume(0.0);

    final wavs = [
      for (var i = 0; i < 8; i++) writeSilentWav(tmpDir, 's$i.wav', durationMs: 250),
    ];
    final many = [
      for (var i = 0; i < 8; i++)
        Track(
          id: 'sh_$i',
          title: 'Song $i',
          artist: 'Artist $i',
          album: 'ShufAlbum',
          filePath: wavs[i].path,
          durationMs: 250,
          addedAt: DateTime(2026),
        ),
    ];
    for (final t in many) {
      controller.db.upsertTrack(t);
    }

    // 2-track shuffle works & persists
    await controller.playTracks([many[0], many[1]], index: 0);
    expect(controller.shuffle, isFalse);
    controller.toggleShuffle();
    expect(controller.shuffle, isTrue);
    expect(controller.db.getSetting('cli_shuffle'), '1');
    controller.toggleShuffle();
    expect(controller.shuffle, isFalse);
    expect(controller.db.getSetting('cli_shuffle'), '0');
    expect(controller.queue.map((e) => e.id).toList(), ['sh_0', 'sh_1']);

    // 8-track shuffle & restore exact order
    await controller.playTracks(many, index: 0);
    controller.toggleShuffle();
    expect(controller.shuffle, isTrue);
    expect(controller.queue.first.id, 'sh_0');
    controller.toggleShuffle();
    expect(controller.shuffle, isFalse);
    expect(controller.queue.map((e) => e.id).toList(), [
      for (var i = 0; i < 8; i++) 'sh_$i',
    ]);

    // Playlist shuffle-play via Shift+Z on list AND inside opened playlist
    final pl = controller.db.createPlaylist(name: 'ShufMix');
    for (var i = 0; i < 3; i++) {
      controller.db.addTrackToPlaylist(pl.id, many[i].id);
    }
    final shell = ReplShell(controller);
    final tui = ShirokiyTui(controller, shell);

    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: '5'));
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'Z'));
    expect(controller.shuffle, isTrue);
    expect(controller.queue.length, 3);

    controller.toggleShuffle();
    expect(controller.shuffle, isFalse);
    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'Z'));
    expect(controller.shuffle, isTrue);
    expect(controller.queue.length, 3);
  });

  test('3D cover (slab3d) renders without border frames in Pixel HD and transparent Sixel', () {
    final cache = TerminalCoverCache();
    addTearDown(cache.dispose);
    final renderer = TerminalCoverRenderer();
    final bmp = cache.proceduralFallback('3d_seed', CliPalette.liquidGlass, 128, 128);

    final pixelRes = renderer.renderCoverStageWithGraphics(
      bitmap: bmp,
      style: CoverRenderStyle.pixelHd,
      fx: CoverMotionFx.slab3d,
      pal: CliPalette.liquidGlass,
      cols: 32,
      rows: 16,
      frameTick: 5,
      energy: 0.7,
      trackSeed: '3d_seed',
    );
    expect(pixelRes.lines.length, 16);
    for (final line in pixelRes.lines) {
      expect(line, isNot(contains('╭')));
      expect(line, isNot(contains('╮')));
      expect(line, isNot(contains('╰')));
      expect(line, isNot(contains('╯')));
      expect(line, isNot(contains('│')));
      expect(line, isNot(contains('─')));
    }

    final sixelRes = renderer.renderCoverStageWithGraphics(
      bitmap: bmp,
      style: CoverRenderStyle.hdSixel,
      fx: CoverMotionFx.slab3d,
      pal: CliPalette.liquidGlass,
      cols: 32,
      rows: 16,
      frameTick: 5,
      energy: 0.7,
      trackSeed: '3d_seed',
      overlayRow: 4,
      overlayCol: 5,
    );
    for (final line in sixelRes.lines) {
      expect(line, isNot(contains('╭')));
      expect(line, isNot(contains('│')));
    }
    expect(sixelRes.graphicsOverlay, isNotNull);
    expect(sixelRes.graphicsOverlay!, contains('\x1BP0;1;0q'));
  });

  test('HD Sixel scales above 192px using terminal cell pixel ratio and centers cleanly', () {
    final prevW = CliConsole.cellPixelWidth;
    final prevH = CliConsole.cellPixelHeight;
    addTearDown(() {
      CliConsole.cellPixelWidth = prevW;
      CliConsole.cellPixelHeight = prevH;
    });
    CliConsole.cellPixelWidth = 10;
    CliConsole.cellPixelHeight = 20;

    final cache = TerminalCoverCache();
    addTearDown(cache.dispose);
    final renderer = TerminalCoverRenderer();
    final bmp = cache.proceduralFallback('scale_seed', CliPalette.synthwave, 320, 320);

    final res = renderer.renderCoverStageWithGraphics(
      bitmap: bmp,
      style: CoverRenderStyle.hdSixel,
      fx: CoverMotionFx.cleanStudio,
      pal: CliPalette.synthwave,
      cols: 42,
      rows: 20,
      frameTick: 1,
      energy: 0.5,
      trackSeed: 'scale_seed',
      overlayRow: 4,
      overlayCol: 10,
    );

    expect(res.graphicsOverlay, isNotNull);
    expect(res.graphicsOverlay!, contains('"1;1;360;360'));
    // innerCols = 40, usedCols = 36 -> padCols = 2 -> targetCol = 10 + 1 + 2 = 13
    // innerRows = 18, usedRows = 18 -> padRows = 0 -> targetRow = 4 + 1 + 0 = 5
    expect(res.graphicsOverlay!, startsWith('\x1B[5;13H\x1BP0;0;0q'));
  });

  test('DiscordStreamWindow creates native HWND owned by current PID and renders full ANSI TUI frame', () async {
    final win = DiscordStreamWindow();
    final opened = win.open();
    expect(opened, isTrue);

    for (var i = 0; i < 30; i++) {
      if (win.isOpen && win.hwnd != 0) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(win.isOpen, isTrue);
    expect(win.hwnd, isNot(0));
    expect(DiscordStreamWindow.windowProcessId(win.hwnd), pid);
    expect(win.termCols, greaterThanOrEqualTo(76));
    expect(win.termRows, greaterThanOrEqualTo(16));

    final controller = PlayerController(
      initialProfile: LibraryProfile.cli,
      overrideDbPath: ':memory:',
    );
    addTearDown(controller.dispose);
    final shell = ReplShell(controller);
    final tui = ShirokiyTui(controller, shell);

    final cols = win.termCols;
    final rows = win.termRows;
    final ansiFrame = tui.renderFrameString(cols, rows);
    win.updateTerminalFrame(ansiFrame, cols, rows);
    await Future<void>.delayed(const Duration(milliseconds: 180));

    await win.close();
    expect(win.isOpen, isFalse);
  });

  test('Lowercase w / Russian ц toggles Discord window, disables exclusive mode, and setAudioBackend persists', () async {
    final controller = PlayerController(
      initialProfile: LibraryProfile.cli,
      overrideDbPath: ':memory:',
    );
    addTearDown(controller.dispose);
    controller.setWasapiExclusive(true);
    expect(controller.wasapiExclusive, isTrue);

    final shell = ReplShell(controller);
    final tui = ShirokiyTui(controller, shell);

    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'w'));
    expect(controller.wasapiExclusive, isFalse);
    expect(tui.renderFrameString(120, 34), contains('[DC]'));

    await tui.dispatchEvent(const TuiKeyEvent(TuiKey.char, char: 'ц'));
    expect(tui.renderFrameString(120, 34), isNot(contains('[DC]')));

    controller.setAudioBackend('openal');
    expect(controller.audioBackend, 'openal');
    expect(controller.db.getSetting('cli_audio_backend'), 'openal');
    controller.setAudioBackend('wasapi');
    expect(controller.audioBackend, 'wasapi');
    expect(controller.db.getSetting('cli_audio_backend'), 'wasapi');
  });
}

import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:shirokiy_cli/src/cli/player_controller.dart';
import 'package:shirokiy_cli/src/cli/repl_shell.dart';
import 'package:shirokiy_cli/src/core/models.dart';
import 'package:shirokiy_cli/src/core/simple_md5.dart';
import 'package:shirokiy_cli/src/db/library_db.dart';
import 'package:shirokiy_cli/src/services/catalog_service.dart';
import 'package:shirokiy_cli/src/services/cd_ldac_resolver.dart';
import 'package:shirokiy_cli/src/services/download_service.dart';
import 'package:shirokiy_cli/src/services/track_match_scorer.dart';
import 'package:shirokiy_cli/src/services/yandex_vk_service.dart';
import 'package:shirokiy_cli/src/terminal/win_tui_input.dart';
import 'package:shirokiy_cli/src/tui/shirokiy_tui.dart';
import 'package:test/test.dart';

void main() {
  group('YandexVkService & MD5', () {
    test('md5Hex matches RFC 1321 vectors and Yandex sign', () {
      expect(md5Hex(''), 'd41d8cd98f00b204e9800998ecf8427e');
      expect(md5Hex('abc'), '900150983cd24fb0d6963f7d28e17f72');
      expect(
        YandexVkService.computeYandexDownloadSign(
          path: '/get-mp3/x/y.mp3',
          saltS: 'salt',
        ),
        md5Hex('XGRlBW9FXlekgbPrRHuSiAget-mp3/x/y.mp3salt'),
      );
    });

    test('normalizes tokens and extracts Yandex/VK IDs', () {
      expect(YandexVkService.normalizeYandexToken('OAuth y0_abc123'), 'y0_abc123');
      expect(
        YandexVkService.normalizeVkToken(
          'https://oauth.vk.com/blank.html#access_token=vk1.a.test_tok&expires_in=0',
        ),
        'vk1.a.test_tok',
      );
      expect(
        YandexVkService.extractYandexTrackIdFromUrl(
          'https://music.yandex.ru/album/55/track/777',
        ),
        '777',
      );
      final vkTrack = RemoteTrack(
        id: 'vk_-123_456_key',
        title: 'Track',
        artist: 'Artist',
        sourceId: 'vk_music',
        pageUrl: 'https://vk.com/audio-123_456_key',
      );
      expect(YandexVkService.extractVkAudioId(vkTrack), '-123_456_key');
    });

    test('YandexVkService reports missing token state cleanly', () {
      final svc = YandexVkService(
        dio: Dio(),
        yandexTokenProvider: () => '',
        vkTokenProvider: () => '',
      );
      expect(svc.hasYandexToken, isFalse);
      expect(svc.hasVkToken, isFalse);
    });
  });

  group('CLI Local Device Scanner', () {
    test('importPath & scanDeviceMusic discover external tracks and deduplicate', () async {
      final tmp = await Directory.systemTemp.createTemp('shirokiy_cli_scan_');
      final db = LibraryDb(
        profile: LibraryProfile.cli,
        overrideDbPath: p.join(tmp.path, 'cli_test.db'),
      );
      try {
        final extDir = Directory(p.join(tmp.path, 'ExtMusic'))..createSync();
        final f = File(p.join(extDir.path, 'Кино - Группа крови.mp3'));
        await f.writeAsBytes(Uint8List(32768));

        final catalog = CatalogService();
        final cd = CdLdacResolver();
        final dl = DownloadService(db: db, cdResolver: cd, catalog: catalog);

        final count1 = await dl.importPath(extDir.path);
        expect(count1, 1);
        final tracks = db.getAllTracks();
        expect(tracks.length, 1);
        expect(tracks.first.artist, 'Кино');
        expect(tracks.first.title, 'Группа крови');
        expect(tracks.first.sourceUrl, startsWith('local_device://'));

        // Re-importing same folder must not duplicate!
        final count2 = await dl.importPath(extDir.path);
        expect(count2, 0);
        expect(db.getAllTracks().length, 1);
        dl.dispose();
        cd.dispose();
      } finally {
        db.close();
        try {
          await tmp.delete(recursive: true);
        } catch (_) {
          await Future<void>.delayed(const Duration(milliseconds: 120));
          try {
            await tmp.delete(recursive: true);
          } catch (_) {}
        }
      }
    });
  });

  group('Crash-resilience stress tests', () {
    test('ShirokiyTui renders and handles clicks across extreme/narrow sizes without ArgumentError', () async {
      final tmp = await Directory.systemTemp.createTemp('shirokiy_tui_stress_');
      final ctrl = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: p.join(tmp.path, 'stress.db'),
      );
      try {
        final tui = ShirokiyTui(ctrl, ReplShell(ctrl));
        const sizes = <(int, int)>[
          (40, 8),
          (50, 14),
          (60, 18),
          (73, 20),
          (80, 24),
          (120, 34),
        ];
        for (final (w, h) in sizes) {
          for (final view in StudioStageView.values) {
            tui.stageView = view;
            for (final tab in StudioTab.values) {
              tui.activeTab = tab;
              final frame = tui.renderFrameString(w, h);
              expect(frame, isNotEmpty);
            }
          }
          await tui.dispatchEvent(
            const TuiKeyEvent(TuiKey.mouseClick, mouseX: 10, mouseY: 6),
          );
          await tui.dispatchEvent(const TuiKeyEvent(TuiKey.mouseWheelDown));
          await tui.dispatchEvent(const TuiKeyEvent(TuiKey.mouseWheelUp));
        }
      } finally {
        ctrl.dispose();
        await tmp.delete(recursive: true);
      }
    });
  });

  group('TrackMatchScorer strict matching', () {
    const kinoTrack = RemoteTrack(
      id: 'dz_1',
      title: 'Группа крови',
      artist: 'Кино',
      durationMs: 284000,
      sourceId: 'yt_dlp_yt',
      pageUrl: 'ytsearch1:Кино - Группа крови',
    );

    test('rejects wrong artist even with 100% matching multi-word title', () {
      final score = TrackMatchScorer.scoreCandidate(
        target: kinoTrack,
        candTitle: 'Группа крови',
        candArtist: 'Паша Кореец',
        candDurationMs: 284000,
      );
      expect(score, lessThan(0));
    });

    test('rejects huge duration mismatch (e.g. 1-hour mix or unrelated track)', () {
      final score = TrackMatchScorer.scoreCandidate(
        target: kinoTrack,
        candTitle: 'Группа крови',
        candArtist: 'Кино',
        candDurationMs: 600000,
      );
      expect(score, lessThan(0));
    });

    test('accepts exact Cyrillic and Latin transliteration matches', () {
      final sRu = TrackMatchScorer.scoreCandidate(
        target: kinoTrack,
        candTitle: 'Группа крови',
        candArtist: 'Кино',
        candDurationMs: 283000,
      );
      final sLat = TrackMatchScorer.scoreCandidate(
        target: kinoTrack,
        candTitle: 'Gruppa krovi',
        candArtist: 'Kino',
        candDurationMs: 284000,
      );
      expect(sRu, greaterThanOrEqualTo(4.0));
      expect(sLat, greaterThanOrEqualTo(4.0));
    });

    test('rejects different multi-word song when target title is 1 word', () {
      const oneWord = RemoteTrack(
        id: 'dz_2',
        title: 'Мама',
        artist: 'Кино',
        durationMs: 210000,
        sourceId: 'yt_dlp_yt',
        pageUrl: 'ytsearch1:Кино - Мама',
      );
      final wrong = TrackMatchScorer.scoreCandidate(
        target: oneWord,
        candTitle: 'Мама мы все сошли с ума',
        candArtist: 'Кино',
        candDurationMs: 210000,
      );
      expect(wrong, lessThan(0));
    });

    test('prefers original over remix/cover and accepts YouTube Artist - Title', () {
      final orig = TrackMatchScorer.scoreCandidate(
        target: kinoTrack,
        candTitle: 'Кино - Группа крови (Official Audio)',
        candArtist: 'Russian Rock Archive',
        candDurationMs: 284000,
        allowArtistInTitle: true,
      );
      final remix = TrackMatchScorer.scoreCandidate(
        target: kinoTrack,
        candTitle: 'Кино - Группа крови (Slowed + Reverb Remix)',
        candArtist: 'Remix Channel',
        candDurationMs: 284000,
        allowArtistInTitle: true,
      );
      expect(orig, greaterThan(3.0));
      expect(orig, greaterThan(remix));
    });
  });

  group('Album playback & library ordering', () {
    test('playTracks with shuffleOverride=false preserves exact release order', () async {
      final tmp = await Directory.systemTemp.createTemp('shirokiy_album_ord_');
      final ctrl = PlayerController(
        initialProfile: LibraryProfile.cli,
        overrideDbPath: p.join(tmp.path, 'ord.db'),
      );
      try {
        ctrl.shuffle = true;
        final tracks = [
          for (var i = 1; i <= 5; i++)
            Track(
              id: 't$i',
              title: 'Track $i',
              artist: 'Artist',
              album: 'Album',
              filePath: p.join(tmp.path, 'missing_$i.mp3'),
              durationMs: 180000,
              addedAt: DateTime(2026, 1, 1, 0, i),
            ),
        ];
        try {
          await ctrl.playTracks(tracks, index: 0, shuffleOverride: false);
        } catch (_) {}
        expect(ctrl.shuffle, isFalse);
        expect(ctrl.queue.map((t) => t.id).toList(), ['t1', 't2', 't3', 't4', 't5']);
      } finally {
        ctrl.dispose();
        await tmp.delete(recursive: true);
      }
    });
  });
}

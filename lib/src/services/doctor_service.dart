import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../audio/mpv_ffi_engine.dart';
import '../cli/player_controller.dart';
import '../core/binary_locator.dart';
import '../core/models.dart';
import '../db/library_db.dart';
import '../terminal/win_console.dart';
import '../terminal/win_tui_input.dart';

/// Diagnostic snapshot of runtime binaries, database health, audio devices,
/// terminal capabilities, and `NowPlayingExporter` status.
class DoctorReport {
  const DoctorReport({
    required this.checkedAt,
    required this.mpvDllPath,
    required this.mpvAvailable,
    required this.sqliteOk,
    required this.sqliteDllPath,
    required this.ffmpegPath,
    required this.ffprobePath,
    required this.ytDlpPath,
    required this.profileLabel,
    required this.dbPath,
    required this.tracksCount,
    required this.playlistsCount,
    required this.playHistoryCount,
    required this.yandexTokenConfigured,
    required this.vkTokenConfigured,
    required this.audioBackend,
    required this.activeAudioDevice,
    required this.wasapiExclusive,
    required this.audioDevices,
    required this.ansiEnabled,
    required this.isInteractiveTty,
    required this.isWindowsTerminal,
    required this.terminalWidth,
    required this.terminalHeight,
    required this.cellPixelWidth,
    required this.cellPixelHeight,
    required this.nowPlayingEnabled,
    required this.nowPlayingJsonPath,
    required this.nowPlayingTxtPath,
    required this.nowPlayingFilesExist,
  });

  final DateTime checkedAt;
  final String? mpvDllPath;
  final bool mpvAvailable;
  final bool sqliteOk;
  final String? sqliteDllPath;
  final String? ffmpegPath;
  final String? ffprobePath;
  final String? ytDlpPath;

  final String profileLabel;
  final String dbPath;
  final int tracksCount;
  final int playlistsCount;
  final int playHistoryCount;

  final bool yandexTokenConfigured;
  final bool vkTokenConfigured;

  final String audioBackend;
  final String activeAudioDevice;
  final bool wasapiExclusive;
  final List<({String name, String description})> audioDevices;

  final bool ansiEnabled;
  final bool isInteractiveTty;
  final bool isWindowsTerminal;
  final int terminalWidth;
  final int terminalHeight;
  final int cellPixelWidth;
  final int cellPixelHeight;

  final bool nowPlayingEnabled;
  final String nowPlayingJsonPath;
  final String nowPlayingTxtPath;
  final bool nowPlayingFilesExist;

  bool get isHealthy => sqliteOk && mpvAvailable;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'healthy': isHealthy,
        'checkedAt': checkedAt.toUtc().toIso8601String(),
        'binaries': <String, dynamic>{
          'libmpv': {'ok': mpvAvailable, 'path': mpvDllPath},
          'sqlite3': {'ok': sqliteOk, 'path': sqliteDllPath},
          'ffmpeg': {'ok': ffmpegPath != null, 'path': ffmpegPath},
          'ffprobe': {'ok': ffprobePath != null, 'path': ffprobePath},
          'ytDlp': {'ok': ytDlpPath != null, 'path': ytDlpPath},
        },
        'database': <String, dynamic>{
          'profile': profileLabel,
          'path': dbPath,
          'ok': sqliteOk,
          'tracks': tracksCount,
          'playlists': playlistsCount,
          'playHistory': playHistoryCount,
        },
        'tokens': <String, dynamic>{
          'yandex': yandexTokenConfigured,
          'vk': vkTokenConfigured,
        },
        'audio': <String, dynamic>{
          'backend': audioBackend,
          'activeDevice': activeAudioDevice,
          'wasapiExclusive': wasapiExclusive,
          'devices': [
            for (final d in audioDevices)
              {'name': d.name, 'description': d.description},
          ],
        },
        'terminal': <String, dynamic>{
          'ansi': ansiEnabled,
          'interactiveTty': isInteractiveTty,
          'windowsTerminal': isWindowsTerminal,
          'width': terminalWidth,
          'height': terminalHeight,
          'cellPixelWidth': cellPixelWidth,
          'cellPixelHeight': cellPixelHeight,
        },
        'nowPlayingExporter': <String, dynamic>{
          'enabled': nowPlayingEnabled,
          'filesExist': nowPlayingFilesExist,
          'jsonPath': nowPlayingJsonPath,
          'txtPath': nowPlayingTxtPath,
        },
      };

  List<String> formatConsoleLines(CliPalette pal) {
    String status(bool ok, String text) => ok ? pal.ok('✔ $text') : pal.err('✖ $text');
    String optTool(String name, String? path) => path != null
        ? '${pal.ok('✔')} ${pal.bright(name.padRight(13))} ${pal.muted(path)}'
        : '${pal.warn('!')} ${pal.bright(name.padRight(13))} ${pal.warn('не найден (опционально)')}';

    final lines = <String>[
      pal.primary('БИНАРНЫЕ КОМПОНЕНТЫ И DLL', bold: true),
      '  ${mpvAvailable ? pal.ok('✔') : pal.err('✖')} ${pal.bright('libmpv-2.dll '.padRight(14))} ${mpvAvailable ? pal.muted(mpvDllPath!) : pal.err('не найден')}',
      '  ${sqliteOk ? pal.ok('✔') : pal.err('✖')} ${pal.bright('sqlite3.dll  '.padRight(14))} ${sqliteOk ? pal.muted(sqliteDllPath ?? 'загружен в памяти / PATH') : pal.err('ошибка открытия БД')}',
      '  ${optTool('ffmpeg', ffmpegPath)}',
      '  ${optTool('ffprobe', ffprobePath)}',
      '  ${optTool('yt-dlp', ytDlpPath)}',
      '',
      pal.primary('БАЗА ДАННЫХ И ТОКЕНЫ', bold: true),
      '  ${pal.muted('Профиль:')}   ${pal.bright(profileLabel)} ${pal.dim('($dbPath)')}',
      '  ${pal.muted('Записи:')}    ${pal.bright('$tracksCount')} трек. • ${pal.bright('$playlistsCount')} плейлист. • ${pal.bright('$playHistoryCount')} прослуш.',
      '  ${pal.muted('Токены:')}    Яндекс=${yandexTokenConfigured ? pal.ok('задан') : pal.dim('нет (гибрид)')} • VK=${vkTokenConfigured ? pal.ok('задан') : pal.dim('нет (гибрид)')}',
      '',
      pal.primary('АУДИО И ТЕРМИНАЛ', bold: true),
      '  ${pal.muted('Вывод:')}     $audioBackend • device=$activeAudioDevice${wasapiExclusive ? pal.ok(' • WASAPI Exclusive') : ''}',
      '  ${pal.muted('Устройств:')} ${audioDevices.length} (${audioDevices.take(3).map((d) => d.description).join(', ')})',
      '  ${pal.muted('Терминал:')}  ${status(ansiEnabled, 'ANSI')} • TTY=${isInteractiveTty ? 'да' : 'нет'} • WT=${isWindowsTerminal ? 'да' : 'нет'} • ${terminalWidth}x$terminalHeight (${cellPixelWidth}x${cellPixelHeight}px)',
      '  ${pal.muted('NowPlaying:')} ${nowPlayingEnabled ? pal.ok('ВКЛ') : pal.warn('ВЫКЛ')} • ${pal.dim(nowPlayingJsonPath)}${nowPlayingFilesExist ? pal.ok(' [активен]') : ''}',
    ];
    return lines;
  }

  String formatConsoleReport(CliPalette pal) => formatConsoleLines(pal).join('\n');
}

/// Diagnostics, GitHub Release update checker, and M3U/JSON playlist
/// import/export utilities for Shirokiy CLI.
class DoctorService {
  DoctorService._();

  static const String githubRepo = 'bablic961/shirokiy-cli';
  static const Uuid _uuid = Uuid();

  static Future<DoctorReport> runDiagnostics(PlayerController controller) async {
    var mpvPath = MpvFfiEngine.locateMpvDll();
    var mpvAvailable = false;
    if (mpvPath != null) {
      if (mpvPath == 'libmpv-2.dll') {
        final onPath = await _whereBinary('libmpv-2.dll');
        if (onPath != null) {
          mpvPath = onPath;
          mpvAvailable = true;
        } else {
          mpvAvailable = _canOpenMpv();
          if (!mpvAvailable) mpvPath = null;
        }
      } else {
        mpvAvailable = File(mpvPath).existsSync();
      }
    }

    var sqliteOk = false;
    try {
      controller.db.db.select('SELECT 1');
      sqliteOk = true;
    } catch (_) {
      sqliteOk = false;
    }

    final sqlitePath = await _locateSqliteDll();
    final ffmpegPath = await CliBinaryLocator.find('ffmpeg');
    final ffprobePath = await CliBinaryLocator.find('ffprobe');
    final ytDlpPath = await CliBinaryLocator.find('yt-dlp');

    var tracksCount = 0;
    var playlistsCount = 0;
    var playHistoryCount = 0;
    if (sqliteOk) {
      try {
        tracksCount = controller.db.getAllTracks().length;
        playlistsCount = controller.db.getAllPlaylists().length;
        playHistoryCount = controller.db.getListeningStats().totalPlays;
      } catch (_) {}
    }

    List<({String name, String description})> devices;
    try {
      devices = controller.listAudioDevices();
    } catch (_) {
      devices = const [(name: 'auto', description: 'Авто (система)')];
    }

    final exporter = controller.nowPlayingExporter;
    final jsonFile = File(exporter.jsonPath);
    final txtFile = File(exporter.txtPath);

    return DoctorReport(
      checkedAt: DateTime.now(),
      mpvDllPath: mpvPath,
      mpvAvailable: mpvAvailable,
      sqliteOk: sqliteOk,
      sqliteDllPath: sqlitePath,
      ffmpegPath: ffmpegPath,
      ffprobePath: ffprobePath,
      ytDlpPath: ytDlpPath,
      profileLabel: controller.profile.label,
      dbPath: controller.db.resolveDbPath(),
      tracksCount: tracksCount,
      playlistsCount: playlistsCount,
      playHistoryCount: playHistoryCount,
      yandexTokenConfigured: controller.yandexToken.trim().isNotEmpty,
      vkTokenConfigured: controller.vkToken.trim().isNotEmpty,
      audioBackend: controller.audioBackend,
      activeAudioDevice: controller.audioDevice,
      wasapiExclusive: controller.wasapiExclusive,
      audioDevices: devices,
      ansiEnabled: CliConsole.ansi,
      isInteractiveTty: WinTuiInput.isInteractiveTty,
      isWindowsTerminal: Platform.environment.containsKey('WT_SESSION'),
      terminalWidth: CliConsole.width,
      terminalHeight: CliConsole.height,
      cellPixelWidth: CliConsole.cellPixelWidth,
      cellPixelHeight: CliConsole.cellPixelHeight,
      nowPlayingEnabled: controller.exportNowPlaying,
      nowPlayingJsonPath: exporter.jsonPath,
      nowPlayingTxtPath: exporter.txtPath,
      nowPlayingFilesExist: jsonFile.existsSync() || txtFile.existsSync(),
    );
  }

  static bool _canOpenMpv() {
    try {
      DynamicLibrary.open('libmpv-2.dll');
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> _whereBinary(String fileName) async {
    if (!Platform.isWindows) return null;
    try {
      final res = await Process.run('where', [fileName]);
      if (res.exitCode == 0) {
        final first = (res.stdout as String)
            .split(RegExp(r'[\r\n]+'))
            .map((s) => s.trim())
            .firstWhere(
              (s) => s.isNotEmpty && File(s).existsSync(),
              orElse: () => '',
            );
        if (first.isNotEmpty) return first;
      }
    } catch (_) {}
    return null;
  }

  static Future<String?> _locateSqliteDll() async {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final candidates = <String>[
      p.join(exeDir, 'lib', 'sqlite3.dll'),
      p.join(exeDir, 'sqlite3.dll'),
      p.join(Directory.current.path, 'lib', 'sqlite3.dll'),
      p.join(Directory.current.path, 'sqlite3.dll'),
      r'E:\shirokiy_cli\lib\sqlite3.dll',
      r'E:\shirokiy_cli\sqlite3.dll',
      r'E:\shirokiy_player\sqlite3.dll',
    ];
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return _whereBinary('sqlite3.dll');
  }

  static Future<({String latestTag, String url, bool updateAvailable, String? error})>
      checkLatestRelease(
    String currentVersion, {
    Dio? dio,
  }) async {
    const fallbackUrl = 'https://github.com/$githubRepo/releases/latest';
    final client = dio ??
        Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 4),
            receiveTimeout: const Duration(seconds: 4),
            sendTimeout: const Duration(seconds: 4),
            headers: <String, dynamic>{
              'User-Agent': 'shirokiy-cli/$currentVersion',
              'Accept': 'application/vnd.github+json',
            },
          ),
        );
    final shouldClose = dio == null;
    try {
      final resp = await client
          .get<dynamic>(
            'https://api.github.com/repos/$githubRepo/releases/latest',
          )
          .timeout(const Duration(seconds: 5));
      final data = resp.data;
      if (data is! Map) {
        return (
          latestTag: '',
          url: fallbackUrl,
          updateAvailable: false,
          error: 'Некорректный ответ GitHub API',
        );
      }
      final tag = data['tag_name']?.toString().trim() ?? '';
      final htmlUrl = data['html_url']?.toString().trim();
      final url = (htmlUrl != null && htmlUrl.isNotEmpty) ? htmlUrl : fallbackUrl;
      if (tag.isEmpty) {
        return (
          latestTag: '',
          url: url,
          updateAvailable: false,
          error: 'Тег релиза не найден',
        );
      }
      return (
        latestTag: tag,
        url: url,
        updateAvailable: isNewerVersion(tag, currentVersion),
        error: null,
      );
    } catch (e) {
      return (
        latestTag: '',
        url: fallbackUrl,
        updateAvailable: false,
        error: e.toString(),
      );
    } finally {
      if (shouldClose) client.close();
    }
  }

  static bool isNewerVersion(String candidateTag, String currentVersion) {
    final a = _parseSemver(candidateTag);
    final b = _parseSemver(currentVersion);
    for (var i = 0; i < 3; i++) {
      if (a[i] != b[i]) return a[i] > b[i];
    }
    return false;
  }

  static List<int> _parseSemver(String raw) {
    var s = raw.trim();
    if (s.startsWith('v') || s.startsWith('V')) {
      s = s.substring(1);
    }
    s = s.split(RegExp(r'[-+]')).first;
    final parts = s.split('.');
    return List<int>.generate(
      3,
      (i) => i < parts.length ? (int.tryParse(parts[i].trim()) ?? 0) : 0,
    );
  }

  static Future<void> exportPlaylist(
    List<Track> tracks,
    String targetPath, {
    String? playlistName,
  }) async {
    final ext = p.extension(targetPath).toLowerCase();
    final file = File(targetPath);
    if (!file.parent.existsSync()) {
      file.parent.createSync(recursive: true);
    }

    final cleanName = (playlistName != null && playlistName.trim().isNotEmpty)
        ? playlistName.trim()
        : p.basenameWithoutExtension(targetPath);

    if (ext == '.json') {
      final payload = <String, dynamic>{
        'format': 'shirokiy-playlist-v1',
        'name': cleanName,
        'exportedAt': DateTime.now().toUtc().toIso8601String(),
        'trackCount': tracks.length,
        'tracks': [
          for (final t in tracks)
            <String, dynamic>{
              'id': t.id,
              'title': t.title,
              'artist': t.artist,
              'album': t.album,
              'filePath': t.filePath,
              'artworkPath': t.artworkPath,
              'durationMs': t.durationMs,
              'bitrateKbps': t.bitrateKbps,
              'sourceUrl': t.sourceUrl,
              'addedAt': t.addedAt.millisecondsSinceEpoch,
            },
        ],
      };
      await file.writeAsString(
        '${const JsonEncoder.withIndent('  ').convert(payload)}\n',
        flush: true,
      );
      return;
    }

    if (ext == '.m3u' || ext == '.m3u8') {
      final buf = StringBuffer('#EXTM3U\n');
      if (cleanName.isNotEmpty) {
        buf.writeln('#PLAYLIST:${_sanitizeM3uLine(cleanName)}');
      }
      for (final t in tracks) {
        final durSec = t.durationMs > 0 ? (t.durationMs / 1000).round() : -1;
        final artist = _sanitizeM3uLine(t.artist);
        final title = _sanitizeM3uLine(t.title);
        buf.writeln('#EXTINF:$durSec,$artist - $title');
        if (t.album != null && t.album!.trim().isNotEmpty) {
          buf.writeln('#EXTALB:${_sanitizeM3uLine(t.album!)}');
        }
        buf.writeln(_sanitizeM3uLine(t.filePath));
      }
      await file.writeAsString(buf.toString(), flush: true);
      return;
    }

    throw ArgumentError(
      'Неподдерживаемый формат экспорта «$ext». Используйте .json, .m3u или .m3u8',
    );
  }

  static Future<({Playlist playlist, int addedCount, int skippedCount})>
      importPlaylist(
    String sourcePath,
    LibraryDb db, {
    String? overrideName,
  }) async {
    final file = File(sourcePath);
    if (!file.existsSync()) {
      throw FileSystemException('Файл плейлиста не найден', sourcePath);
    }

    var raw = await file.readAsString();
    if (raw.startsWith('\uFEFF')) {
      raw = raw.substring(1);
    }

    final ext = p.extension(sourcePath).toLowerCase();
    final entries = <_ImportedTrackEntry>[];
    String? detectedName;
    var malformedCount = 0;

    if (ext == '.json') {
      final decoded = jsonDecode(raw);
      final List<dynamic> rawItems;
      if (decoded is Map) {
        detectedName = decoded['name']?.toString().trim();
        final list = decoded['tracks'];
        if (list is! List) {
          throw const FormatException('JSON-файл не содержит массив "tracks".');
        }
        rawItems = list;
      } else if (decoded is List) {
        rawItems = decoded;
      } else {
        throw const FormatException('Некорректный JSON-формат плейлиста.');
      }

      for (final item in rawItems) {
        if (item is! Map) {
          malformedCount++;
          continue;
        }
        final pathRaw = (item['filePath'] ??
                item['file_path'] ??
                item['path'] ??
                item['url'])
            ?.toString()
            .trim();
        if (pathRaw == null || pathRaw.isEmpty) {
          malformedCount++;
          continue;
        }
        final resolvedPath = _resolveImportedPath(pathRaw, sourcePath);
        final fallback = _parseDisplayTitle(p.basenameWithoutExtension(resolvedPath));
        final title = item['title']?.toString().trim();
        final artist = item['artist']?.toString().trim();
        entries.add(
          _ImportedTrackEntry(
            id: item['id']?.toString().trim(),
            title: (title != null && title.isNotEmpty) ? title : fallback.title,
            artist:
                (artist != null && artist.isNotEmpty) ? artist : fallback.artist,
            album: _emptyToNull(item['album']?.toString()),
            filePath: resolvedPath,
            artworkPath: _emptyToNull(
              (item['artworkPath'] ?? item['artwork_path'])?.toString(),
            ),
            durationMs:
                ((item['durationMs'] ?? item['duration_ms']) as num?)?.toInt() ??
                    0,
            bitrateKbps:
                ((item['bitrateKbps'] ?? item['bitrate_kbps']) as num?)?.toInt(),
            sourceUrl: _emptyToNull(
              (item['sourceUrl'] ?? item['source_url'])?.toString(),
            ),
          ),
        );
      }
    } else if (ext == '.m3u' || ext == '.m3u8') {
      final lines = const LineSplitter().convert(raw);
      int pendingDurMs = 0;
      String? pendingArtist;
      String? pendingTitle;
      String? pendingAlbum;

      for (final rawLine in lines) {
        final line = rawLine.trim();
        if (line.isEmpty) continue;
        if (line.startsWith('#')) {
          if (line.startsWith('#PLAYLIST:')) {
            final name = line.substring('#PLAYLIST:'.length).trim();
            if (name.isNotEmpty) detectedName ??= name;
          } else if (line.startsWith('#EXTALB:')) {
            final alb = line.substring('#EXTALB:'.length).trim();
            if (alb.isNotEmpty) pendingAlbum = alb;
          } else if (line.startsWith('#EXTINF:')) {
            final meta = line.substring('#EXTINF:'.length);
            final comma = meta.indexOf(',');
            final durRaw = (comma >= 0 ? meta.substring(0, comma) : meta).trim();
            final durSec = double.tryParse(durRaw.split(RegExp(r'\s+')).first);
            pendingDurMs =
                (durSec != null && durSec > 0) ? (durSec * 1000).round() : 0;
            if (comma >= 0 && comma + 1 < meta.length) {
              final parsed = _parseDisplayTitle(meta.substring(comma + 1).trim());
              pendingArtist = parsed.artist;
              pendingTitle = parsed.title;
            }
          }
          continue;
        }

        final resolvedPath = _resolveImportedPath(line, sourcePath);
        if (resolvedPath.isEmpty) {
          malformedCount++;
          pendingDurMs = 0;
          pendingArtist = null;
          pendingTitle = null;
          pendingAlbum = null;
          continue;
        }

        final fallback = _parseDisplayTitle(p.basenameWithoutExtension(resolvedPath));
        entries.add(
          _ImportedTrackEntry(
            title: (pendingTitle != null && pendingTitle.isNotEmpty)
                ? pendingTitle
                : fallback.title,
            artist: (pendingArtist != null && pendingArtist.isNotEmpty)
                ? pendingArtist
                : fallback.artist,
            album: pendingAlbum,
            filePath: resolvedPath,
            durationMs: pendingDurMs,
          ),
        );
        pendingDurMs = 0;
        pendingArtist = null;
        pendingTitle = null;
        pendingAlbum = null;
      }
    } else {
      throw ArgumentError(
        'Неподдерживаемый формат импорта «$ext». Используйте .json, .m3u или .m3u8',
      );
    }

    final finalName = (overrideName != null && overrideName.trim().isNotEmpty)
        ? overrideName.trim()
        : ((detectedName != null && detectedName.isNotEmpty)
            ? detectedName
            : p.basenameWithoutExtension(sourcePath));

    final created = db.createPlaylist(name: finalName);
    final existingTracks = db.getAllTracks();
    final existingByPath = <String, Track>{
      for (final t in existingTracks) _normPath(t.filePath): t,
    };
    final existingIds = <String>{for (final t in existingTracks) t.id};
    final seenInPlaylist = <String>{};

    var addedCount = 0;
    var skippedCount = malformedCount;

    for (final entry in entries) {
      final norm = _normPath(entry.filePath);
      final existing = existingByPath[norm];
      late final String trackId;
      if (existing != null) {
        trackId = existing.id;
      } else {
        final candidateId = entry.id;
        trackId = (candidateId != null &&
                candidateId.isNotEmpty &&
                !existingIds.contains(candidateId))
            ? candidateId
            : _uuid.v4();
        final newTrack = Track(
          id: trackId,
          title: entry.title,
          artist: entry.artist,
          album: entry.album,
          filePath: entry.filePath,
          artworkPath: entry.artworkPath,
          durationMs: entry.durationMs,
          bitrateKbps: entry.bitrateKbps,
          sourceUrl: entry.sourceUrl,
          addedAt: DateTime.now(),
        );
        db.upsertTrack(newTrack);
        existingByPath[norm] = newTrack;
        existingIds.add(trackId);
      }

      if (!seenInPlaylist.add(trackId)) {
        skippedCount++;
        continue;
      }
      db.addTrackToPlaylist(created.id, trackId);
      addedCount++;
    }

    final refreshed = db
        .getAllPlaylists()
        .where((pl) => pl.id == created.id)
        .firstOrNull;
    final playlist = refreshed ??
        Playlist(
          id: created.id,
          name: created.name,
          description: created.description,
          artworkPath: created.artworkPath,
          createdAt: created.createdAt,
          updatedAt: created.updatedAt,
          trackCount: addedCount,
        );
    return (
      playlist: playlist,
      addedCount: addedCount,
      skippedCount: skippedCount,
    );
  }

  static String _sanitizeM3uLine(String s) =>
      s.replaceAll('\r', ' ').replaceAll('\n', ' ').trim();

  static String? _emptyToNull(String? s) {
    final t = s?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }

  static String _resolveImportedPath(String rawPath, String sourceFilePath) {
    var trimmed = rawPath.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('file://')) {
      try {
        trimmed = Uri.parse(trimmed).toFilePath();
      } catch (_) {}
    }
    if (trimmed.startsWith('resolve://') ||
        trimmed.startsWith('http://') ||
        trimmed.startsWith('https://')) {
      return trimmed;
    }
    if (!p.isAbsolute(trimmed)) {
      final candidate = p.normalize(p.join(p.dirname(sourceFilePath), trimmed));
      if (File(candidate).existsSync()) {
        return candidate;
      }
      // Keep relative path normalized against source file dir only if non-empty
      return candidate;
    }
    return trimmed;
  }

  static ({String artist, String title}) _parseDisplayTitle(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) {
      return (artist: 'Неизвестный исполнитель', title: 'Без названия');
    }
    for (final sep in const [' - ', ' — ', ' – ']) {
      final idx = clean.indexOf(sep);
      if (idx > 0 && idx + sep.length < clean.length) {
        return (
          artist: clean.substring(0, idx).trim(),
          title: clean.substring(idx + sep.length).trim(),
        );
      }
    }
    return (artist: 'Неизвестный исполнитель', title: clean);
  }

  static String _normPath(String path) =>
      path.trim().replaceAll('\\', '/').toLowerCase();
}

class _ImportedTrackEntry {
  const _ImportedTrackEntry({
    required this.title,
    required this.artist,
    required this.filePath,
    this.id,
    this.album,
    this.artworkPath,
    this.durationMs = 0,
    this.bitrateKbps,
    this.sourceUrl,
  });

  final String? id;
  final String title;
  final String artist;
  final String? album;
  final String filePath;
  final String? artworkPath;
  final int durationMs;
  final int? bitrateKbps;
  final String? sourceUrl;
}

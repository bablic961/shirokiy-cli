import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../core/binary_locator.dart';
import '../core/models.dart';
import '../core/simple_md5.dart';
import '../db/library_db.dart';
import 'catalog_service.dart';
import 'cd_ldac_resolver.dart';
import 'no_censure_matcher.dart';

class DeviceScanSummary {
  const DeviceScanSummary({
    required this.scannedFiles,
    required this.addedCount,
    required this.skippedExisting,
    required this.roots,
  });

  final int scannedFiles;
  final int addedCount;
  final int skippedExisting;
  final List<String> roots;
}

class StorageSummary {
  const StorageSummary({
    required this.ldacTracks,
    required this.ldacBytes,
    required this.standardTracks,
    required this.standardBytes,
    required this.artworkBytes,
    required this.dbBytes,
  });

  final List<Track> ldacTracks;
  final int ldacBytes;
  final List<Track> standardTracks;
  final int standardBytes;
  final int artworkBytes;
  final int dbBytes;

  int get totalBytes => ldacBytes + standardBytes + artworkBytes + dbBytes;
  int get offlineCount => ldacTracks.length + standardTracks.length;
}

/// Download, FFmpeg tagging/transcoding, local library import, and offline
/// storage management service for `shirokiy_cli`.
class DownloadService {
  DownloadService({
    required LibraryDb db,
    required CdLdacResolver cdResolver,
    required CatalogService catalog,
    Dio? dio,
    Uuid? uuid,
  })  : _db = db,
        _cdResolver = cdResolver,
        _catalog = catalog,
        _dio = dio ?? Dio(),
        _uuid = uuid ?? const Uuid();

  final LibraryDb _db;
  final CdLdacResolver _cdResolver;
  final CatalogService _catalog;
  final Dio _dio;
  final Uuid _uuid;

  Future<Track> downloadTrack(
    RemoteTrack remoteTrack, {
    required AudioQualityMode qualityMode,
    String? targetPlaylistId,
    String? replaceTrackId,
    int? playlistPosition,
    void Function(String stage)? onStatus,
    void Function(int received, int total)? onProgress,
  }) async {
    final trackId = replaceTrackId ?? _uuid.v4();
    final shortSuffix =
        trackId.length >= 6 ? trackId.substring(trackId.length - 6) : trackId;
    final musicDir = Directory(LibraryDb.resolveMusicDir())..createSync(recursive: true);
    final artDir = Directory(LibraryDb.resolveArtworkDir())..createSync(recursive: true);
    final safeBase = _sanitizeFileName('${remoteTrack.artist} - ${remoteTrack.title}');

    String? downloadedPath;
    var bitrateKbps = 320;

    if (qualityMode.usesCdLdac) {
      onStatus?.call('Поиск CD (LDAC) потока...');
      final partPath = p.join(musicDir.path, '${safeBase}_${shortSuffix}_cd.part');
      final cancel = CancelToken();
      try {
        final cdStream = await _cdResolver.downloadCdToFile(
          track: remoteTrack,
          partPath: partPath,
          cancelToken: cancel,
          onStreamResolved: (s) => onStatus?.call('Скачивание ${s.displayLabel}...'),
          onProgress: (r, t) => onProgress?.call(r, t),
          exhaustive: qualityMode.isStrictLdacPlus,
          noCensure: qualityMode.isNoCensure,
        );
        if (cdStream != null && File(partPath).existsSync()) {
          var ext = cdStream.extension.toLowerCase();
          if (ext.isEmpty) ext = 'flac';
          var targetPath = p.join(musicDir.path, '${safeBase}_$shortSuffix.$ext');
          if (File(targetPath).existsSync()) File(targetPath).deleteSync();
          File(partPath).renameSync(targetPath);

          if (ext == 'flac') {
            final ffmpeg = await CliBinaryLocator.find('ffmpeg');
            if (ffmpeg != null) {
              onStatus?.call('Конвертация FLAC -> ALAC (без потерь)...');
              final alacPath = p.join(musicDir.path, '${safeBase}_$shortSuffix.m4a');
              final res = await Process.run(
                ffmpeg,
                ['-y', '-i', targetPath, '-c:a', 'alac', alacPath],
              );
              if (res.exitCode == 0 &&
                  File(alacPath).existsSync() &&
                  File(alacPath).lengthSync() > 16384) {
                File(targetPath).deleteSync();
                targetPath = alacPath;
              }
            }
          }
          downloadedPath = targetPath;
          bitrateKbps = cdStream.bitrateKbps >= 700 ? cdStream.bitrateKbps : 990;
        }
      } on CdTransferException catch (e) {
        if (qualityMode.isStrictLdacPlus) {
          throw StateError('LDAC+: ${e.message}');
        }
      }

      if (downloadedPath == null && qualityMode.isStrictLdacPlus) {
        throw StateError('LDAC+: CD-поток не найден для «${remoteTrack.title}»');
      }
    }

    if (downloadedPath == null) {
      downloadedPath = await _downloadStandard(
        remoteTrack,
        musicDir: musicDir,
        filePrefix: '${safeBase}_$shortSuffix',
        noCensure: qualityMode.isNoCensure,
        onStatus: onStatus,
        onProgress: onProgress,
      );
      bitrateKbps = 320;
    }

    final artPath = await _downloadArtwork(remoteTrack.artworkUrl, artDir, trackId);
    final durationMs = remoteTrack.durationMs > 0
        ? remoteTrack.durationMs
        : await probeDurationMs(downloadedPath);

    onStatus?.call('Запись метаданных...');
    await _embedMetadataWithFfmpeg(
      filePath: downloadedPath,
      title: remoteTrack.title,
      artist: remoteTrack.artist,
      album: remoteTrack.album,
      artworkPath: artPath,
    );

    final track = Track(
      id: trackId,
      title: remoteTrack.title,
      artist: remoteTrack.artist,
      album: remoteTrack.album,
      filePath: downloadedPath,
      artworkPath: artPath ?? remoteTrack.artworkUrl,
      durationMs: durationMs,
      bitrateKbps: bitrateKbps,
      sourceUrl: remoteTrack.pageUrl,
      addedAt: DateTime.now(),
    );

    _db.upsertTrack(track);
    if (targetPlaylistId != null &&
        targetPlaylistId.isNotEmpty &&
        replaceTrackId == null) {
      _db.addTrackToPlaylist(targetPlaylistId, track.id);
      if (playlistPosition != null) {
        _db.db.execute(
          'UPDATE playlist_tracks SET position = ? WHERE playlist_id = ? AND track_id = ?',
          [playlistPosition, targetPlaylistId, track.id],
        );
      }
    }
    return track;
  }

  Future<List<Track>> downloadTracksParallel(
    List<RemoteTrack> tracks, {
    required AudioQualityMode qualityMode,
    String? targetPlaylistId,
    int concurrency = 3,
    void Function(int completed, int total, String currentTitle)? onProgress,
  }) async {
    if (tracks.isEmpty) return const [];
    final workerCount = min(concurrency.clamp(1, 8), tracks.length);
    final slots = List<Track?>.filled(tracks.length, null);
    final errors = <Object>[];

    var nextIdx = 0;
    var completed = 0;

    Future<void> worker() async {
      while (nextIdx < tracks.length) {
        final idx = nextIdx++;
        final remote = tracks[idx];
        try {
          final saved = await downloadTrack(
            remote,
            qualityMode: qualityMode,
            targetPlaylistId: null,
          );
          slots[idx] = saved;
        } catch (e) {
          errors.add(e);
        } finally {
          completed++;
          onProgress?.call(completed, tracks.length, remote.title);
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < workerCount; i++) worker(),
    ]);

    // Automatic single sequential retry pass for any transient track download failures
    final failedIndices = <int>[
      for (var i = 0; i < tracks.length; i++)
        if (slots[i] == null) i,
    ];
    if (failedIndices.isNotEmpty && failedIndices.length < tracks.length) {
      for (final idx in failedIndices) {
        final remote = tracks[idx];
        onProgress?.call(
          completed,
          tracks.length,
          'Повтор: ${remote.title}',
        );
        await Future<void>.delayed(const Duration(milliseconds: 500));
        try {
          final saved = await downloadTrack(
            remote,
            qualityMode: qualityMode,
            targetPlaylistId: null,
          );
          slots[idx] = saved;
        } catch (e) {
          errors.add(e);
        }
      }
    }

    final ordered = <Track>[
      for (final t in slots)
        if (t != null) t,
    ];

    if (ordered.isEmpty && errors.isNotEmpty) {
      throw errors.first;
    }

    if (targetPlaylistId != null && targetPlaylistId.isNotEmpty) {
      for (final t in ordered) {
        _db.addTrackToPlaylist(targetPlaylistId, t.id);
      }
    }

    return ordered;
  }

  Future<String> _downloadStandard(
    RemoteTrack remoteTrack, {
    required Directory musicDir,
    required String filePrefix,
    required bool noCensure,
    void Function(String stage)? onStatus,
    void Function(int received, int total)? onProgress,
  }) async {
    onStatus?.call('Поиск 320k потока...');
    final stream = await _catalog.resolveBestStandardStream(
      remoteTrack,
      noCensure: noCensure,
    );

    if (stream.url.contains('.m3u8')) {
      final ffmpeg = await CliBinaryLocator.find('ffmpeg');
      if (ffmpeg != null) {
        onStatus?.call('Загрузка HLS-потока (FFmpeg -> MP3 320k)...');
        final mp3Path = p.join(musicDir.path, '$filePrefix.mp3');
        final res = await Process.run(ffmpeg, [
          '-y',
          '-v',
          'error',
          '-i',
          stream.url,
          '-vn',
          '-codec:a',
          'libmp3lame',
          '-b:a',
          '320k',
          mp3Path,
        ]);
        if (res.exitCode == 0 &&
            File(mp3Path).existsSync() &&
            File(mp3Path).lengthSync() > 4096) {
          return mp3Path;
        }
      }
      return _downloadViaYtDlp(
        remoteTrack.pageUrl,
        musicDir: musicDir,
        filePrefix: filePrefix,
        noCensure: noCensure,
        remoteTrack: remoteTrack,
      );
    }

    if (!stream.url.contains('http')) {
      return _downloadViaYtDlp(
        remoteTrack.pageUrl,
        musicDir: musicDir,
        filePrefix: filePrefix,
        noCensure: noCensure,
        remoteTrack: remoteTrack,
      );
    }

    onStatus?.call('Скачивание ${stream.codec.toUpperCase()}...');
    final rawExt = stream.extension.isEmpty ? 'mp3' : stream.extension;
    final tempPath = p.join(musicDir.path, '${filePrefix}_raw.$rawExt');
    final mp3Path = p.join(musicDir.path, '$filePrefix.mp3');

    try {
      await _dio.download(
        stream.url,
        tempPath,
        onReceiveProgress: (r, t) => onProgress?.call(r, t),
        options: Options(
          headers: stream.url.contains('hitmotop.com')
              ? const {'Referer': 'https://rus.hitmotop.com/'}
              : null,
        ),
      );
    } catch (_) {
      return _downloadViaYtDlp(
        remoteTrack.pageUrl,
        musicDir: musicDir,
        filePrefix: filePrefix,
        noCensure: noCensure,
        remoteTrack: remoteTrack,
      );
    }

    if (rawExt == 'mp3' || rawExt == 'm4a' || rawExt == 'flac') {
      final finalExt = rawExt == 'mp3' ? 'mp3' : rawExt;
      final outPath = p.join(musicDir.path, '$filePrefix.$finalExt');
      if (File(outPath).existsSync()) File(outPath).deleteSync();
      File(tempPath).renameSync(outPath);
      return outPath;
    }

    final ffmpeg = await CliBinaryLocator.find('ffmpeg');
    if (ffmpeg != null) {
      final res = await Process.run(ffmpeg, [
        '-y',
        '-i',
        tempPath,
        '-codec:a',
        'libmp3lame',
        '-b:a',
        '320k',
        mp3Path,
      ]);
      if (res.exitCode == 0 && File(mp3Path).existsSync()) {
        if (File(tempPath).existsSync()) File(tempPath).deleteSync();
        return mp3Path;
      }
    }
    final fallbackOut = p.join(musicDir.path, '$filePrefix.$rawExt');
    if (File(fallbackOut).existsSync()) File(fallbackOut).deleteSync();
    File(tempPath).renameSync(fallbackOut);
    return fallbackOut;
  }

  Future<String> _downloadViaYtDlp(
    String targetUrl, {
    required Directory musicDir,
    required String filePrefix,
    required bool noCensure,
    required RemoteTrack remoteTrack,
  }) async {
    final ytDlp = await CliBinaryLocator.find('yt-dlp');
    if (ytDlp == null) {
      throw StateError('yt-dlp.exe не найден для скачивания трека');
    }
    final ffmpeg = await CliBinaryLocator.find('ffmpeg');
    var effectiveUrl = targetUrl;
    if (noCensure &&
        (targetUrl.startsWith('ytsearch') || targetUrl.startsWith('scsearch'))) {
      final best = await _catalog.findBestUncensoredMatch(remoteTrack);
      if (best != null && best.pageUrl.startsWith('http')) {
        effectiveUrl = best.pageUrl;
      } else {
        final vars = NoCensureMatcher.buildUncensoredQueries(
          artist: remoteTrack.artist,
          title: remoteTrack.title,
        );
        if (vars.isNotEmpty) effectiveUrl = 'scsearch1:${vars.first}';
      }
    }

    final template = p.join(musicDir.path, '$filePrefix.%(ext)s');
    final isSearch =
        effectiveUrl.startsWith('ytsearch') || effectiveUrl.startsWith('scsearch');
    final res = await Process.run(ytDlp, [
      '-f',
      'bestaudio/best',
      if (!isSearch) '--no-playlist',
      '--no-warnings',
      '--encoding',
      'utf-8',
      if (ffmpeg != null) ...[
        '--ffmpeg-location',
        p.dirname(ffmpeg),
        '-x',
        '--audio-format',
        'mp3',
        '--audio-quality',
        '0',
      ],
      '-o',
      template,
      effectiveUrl,
    ]);

    if (res.exitCode != 0 && effectiveUrl.startsWith('scsearch')) {
      await Process.run(ytDlp, [
        '-f',
        'bestaudio/best',
        '--no-warnings',
        '--encoding',
        'utf-8',
        if (ffmpeg != null) ...[
          '--ffmpeg-location',
          p.dirname(ffmpeg),
          '-x',
          '--audio-format',
          'mp3',
          '--audio-quality',
          '0',
        ],
        '-o',
        template,
        'ytsearch1:${remoteTrack.artist} - ${remoteTrack.title}',
      ]);
    }

    for (final ent in musicDir.listSync().whereType<File>()) {
      if (p.basename(ent.path).startsWith('$filePrefix.') &&
          !ent.path.endsWith('.part')) {
        return ent.path;
      }
    }
    throw StateError('Не удалось скачать аудиофайлы для ${remoteTrack.title}');
  }

  Future<String?> _downloadArtwork(
    String? url,
    Directory artDir,
    String trackId,
  ) async {
    if (url == null || !url.startsWith('http')) return null;
    try {
      final path = p.join(artDir.path, '$trackId.jpg');
      await _dio.download(url, path);
      return File(path).existsSync() ? path : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _embedMetadataWithFfmpeg({
    required String filePath,
    required String title,
    required String artist,
    String? album,
    String? artworkPath,
  }) async {
    final ffmpeg = await CliBinaryLocator.find('ffmpeg');
    if (ffmpeg == null) return;
    final tmp = '$filePath.tagtmp${p.extension(filePath)}';
    try {
      final hasArt = artworkPath != null && File(artworkPath).existsSync();
      final args = <String>[
        '-y',
        '-i',
        filePath,
        if (hasArt) ...['-i', artworkPath],
        '-map',
        '0:a',
        if (hasArt) ...['-map', '1:v', '-disposition:v', 'attached_pic'],
        '-c',
        'copy',
        '-metadata',
        'title=$title',
        '-metadata',
        'artist=$artist',
        if (album != null && album.isNotEmpty) ...['-metadata', 'album=$album'],
        tmp,
      ];
      final res = await Process.run(ffmpeg, args);
      if (res.exitCode == 0 && File(tmp).existsSync() && File(tmp).lengthSync() > 4096) {
        File(filePath).deleteSync();
        File(tmp).renameSync(filePath);
      } else if (File(tmp).existsSync()) {
        File(tmp).deleteSync();
      }
    } catch (_) {
      if (File(tmp).existsSync()) File(tmp).deleteSync();
    }
  }

  Future<int> probeDurationMs(String path) async {
    final ffprobe = await CliBinaryLocator.find('ffprobe');
    if (ffprobe == null) return 0;
    try {
      final res = await Process.run(ffprobe, [
        '-v',
        'quiet',
        '-show_entries',
        'format=duration',
        '-of',
        'default=noprint_wrappers=1:nokey=1',
        path,
      ]);
      if (res.exitCode == 0) {
        final sec = double.tryParse((res.stdout as String).trim()) ?? 0;
        if (sec > 0) return (sec * 1000).round();
      }
    } catch (_) {}
    return 0;
  }

  static const Set<String> _audioExts = {
    '.mp3',
    '.flac',
    '.m4a',
    '.aac',
    '.opus',
    '.ogg',
    '.wav',
    '.wma',
    '.alac',
    '.aiff',
  };

  static List<String> defaultDeviceMusicFolders() {
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        '';
    if (home.isEmpty) return const [];
    return [
      p.join(home, 'Music'),
      p.join(home, 'Downloads'),
      p.join(home, 'Desktop'),
    ].where((d) => Directory(d).existsSync()).toList();
  }

  /// Automatically discovers local audio files on the device (Music, Downloads,
  /// Desktop + optional custom folders) downloaded outside Shirokiy Player,
  /// extracts tags/duration/bitrate/embedded artwork, and adds new tracks
  /// without duplicating existing library items.
  Future<DeviceScanSummary> scanDeviceMusic({
    List<String> extraFolders = const [],
    void Function(String status)? onProgress,
  }) async {
    final roots = <String>{
      ...defaultDeviceMusicFolders(),
      ...extraFolders.where((f) => f.trim().isNotEmpty),
    }.where((d) => Directory(d).existsSync()).toList();

    final appMusicDir = _normPath(LibraryDb.resolveMusicDir());
    final artDir = Directory(LibraryDb.resolveArtworkDir())..createSync(recursive: true);
    final existingPaths = <String>{
      for (final t in _db.getAllTracks()) _normPath(t.filePath),
    };

    final files = <File>[];
    final seen = <String>{};
    for (final root in roots) {
      onProgress?.call('Поиск аудио в ${p.basename(root)}...');
      for (final f in _collectAudioFiles(Directory(root), excludeNormDir: appMusicDir)) {
        final norm = _normPath(f.path);
        if (seen.add(norm)) files.add(f);
      }
    }

    final ffprobe = await CliBinaryLocator.find('ffprobe');
    final ffmpeg = await CliBinaryLocator.find('ffmpeg');
    var added = 0;
    var skipped = 0;

    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      final norm = _normPath(file.path);
      if (existingPaths.contains(norm)) {
        skipped++;
        continue;
      }
      if (i % 5 == 0) {
        onProgress?.call('Обработка ${i + 1}/${files.length} (добавлено $added)...');
      }
      final track = await _buildLocalTrack(
        file,
        artDir: artDir,
        ffprobe: ffprobe,
        ffmpeg: ffmpeg,
      );
      if (track != null) {
        _db.upsertTrack(track);
        existingPaths.add(norm);
        added++;
      }
    }

    return DeviceScanSummary(
      scannedFiles: files.length,
      addedCount: added,
      skippedExisting: skipped,
      roots: roots,
    );
  }

  Future<int> importPath(
    String targetPath, {
    void Function(String status)? onProgress,
  }) async {
    final files = <File>[];
    final type = FileSystemEntity.typeSync(targetPath);
    if (type == FileSystemEntityType.file) {
      files.add(File(targetPath));
    } else if (type == FileSystemEntityType.directory) {
      files.addAll(_collectAudioFiles(Directory(targetPath)));
    } else {
      throw StateError('Путь не найден: $targetPath');
    }

    final artDir = Directory(LibraryDb.resolveArtworkDir())..createSync(recursive: true);
    final existingPaths = <String>{
      for (final t in _db.getAllTracks()) _normPath(t.filePath),
    };
    final ffprobe = await CliBinaryLocator.find('ffprobe');
    final ffmpeg = await CliBinaryLocator.find('ffmpeg');

    var count = 0;
    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      final norm = _normPath(file.path);
      if (existingPaths.contains(norm)) continue;
      if (i % 5 == 0) {
        onProgress?.call('Импорт ${i + 1}/${files.length}...');
      }
      final track = await _buildLocalTrack(
        file,
        artDir: artDir,
        ffprobe: ffprobe,
        ffmpeg: ffmpeg,
      );
      if (track != null) {
        _db.upsertTrack(track);
        existingPaths.add(norm);
        count++;
      }
    }
    return count;
  }

  Future<Track?> _buildLocalTrack(
    File file, {
    required Directory artDir,
    String? ffprobe,
    String? ffmpeg,
  }) async {
    try {
      if (file.lengthSync() < 16384) return null;
    } catch (_) {
      return null;
    }
    final fallback = _parseFileName(file.path);
    String? title;
    String? artist;
    String? album;
    var durMs = 0;
    int? bitrateKbps;

    if (ffprobe != null) {
      try {
        final res = await Process.run(ffprobe, [
          '-v',
          'quiet',
          '-print_format',
          'json',
          '-show_format',
          file.path,
        ]).timeout(const Duration(seconds: 6));
        if (res.exitCode == 0) {
          final parsed = jsonDecode(res.stdout.toString());
          if (parsed is Map<String, dynamic>) {
            final fmt = parsed['format'] as Map<String, dynamic>?;
            if (fmt != null) {
              final sec = double.tryParse(fmt['duration']?.toString() ?? '') ?? 0;
              if (sec > 0) durMs = (sec * 1000).round();
              final bps = int.tryParse(fmt['bit_rate']?.toString() ?? '');
              if (bps != null && bps > 0) bitrateKbps = bps ~/ 1000;
              final tags = fmt['tags'];
              if (tags is Map) {
                for (final e in tags.entries) {
                  final k = e.key.toString().toLowerCase();
                  final v = e.value?.toString().trim() ?? '';
                  if (v.isEmpty) continue;
                  if (k == 'title') title ??= v;
                  if (k == 'artist') artist ??= v;
                  if (k == 'album_artist' && artist == null) artist = v;
                  if (k == 'album') album ??= v;
                }
              }
            }
          }
        }
      } catch (_) {}
    }

    String? artPath;
    if (ffmpeg != null) {
      final hash = md5Hex(_normPath(file.path)).substring(0, 12);
      final outPath = p.join(artDir.path, 'local_$hash.jpg');
      final outFile = File(outPath);
      if (outFile.existsSync() && outFile.lengthSync() > 256) {
        artPath = outPath;
      } else {
        try {
          final res = await Process.run(ffmpeg, [
            '-y',
            '-v',
            'error',
            '-i',
            file.path,
            '-an',
            '-vcodec',
            'mjpeg',
            '-frames:v',
            '1',
            outPath,
          ]).timeout(const Duration(seconds: 6));
          if (res.exitCode == 0 &&
              outFile.existsSync() &&
              outFile.lengthSync() > 256) {
            artPath = outPath;
          } else if (outFile.existsSync()) {
            outFile.deleteSync();
          }
        } catch (_) {
          if (outFile.existsSync()) {
            try {
              outFile.deleteSync();
            } catch (_) {}
          }
        }
      }
    }

    final ext = p.extension(file.path).toLowerCase();
    final isLossless = const {'.flac', '.wav', '.alac'}.contains(ext);
    bitrateKbps ??= isLossless ? 990 : 320;

    return Track(
      id: _uuid.v4(),
      title: (title != null && title.isNotEmpty) ? title : fallback.title,
      artist: (artist != null && artist.isNotEmpty) ? artist : fallback.artist,
      album: (album != null && album.isNotEmpty) ? album : null,
      filePath: file.path,
      artworkPath: artPath,
      durationMs: durMs,
      bitrateKbps: bitrateKbps,
      sourceUrl: 'local_device://${Uri.encodeComponent(file.path)}',
      addedAt: DateTime.now(),
    );
  }

  static ({String artist, String title}) _parseFileName(String filePath) {
    var base = p.basenameWithoutExtension(filePath).trim();
    base = base.replaceFirst(RegExp(r'^\d{1,3}\s*[\.\)]\s*'), '').trim();
    base = base.replaceFirst(RegExp(r'_[a-fA-F0-9]{6}$'), '').trim();
    for (final sep in const [' - ', ' — ', ' – ']) {
      final idx = base.indexOf(sep);
      if (idx > 0 && idx + sep.length < base.length) {
        return (
          artist: base.substring(0, idx).trim(),
          title: base.substring(idx + sep.length).trim(),
        );
      }
    }
    final clean = base.replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    return (
      artist: 'Неизвестный исполнитель',
      title: clean.isEmpty ? 'Без названия' : clean,
    );
  }

  static List<File> _collectAudioFiles(Directory root, {String? excludeNormDir}) {
    final out = <File>[];
    void walk(Directory dir, int depth) {
      if (depth > 6) return;
      List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } catch (_) {
        return;
      }
      for (final ent in entries) {
        final norm = _normPath(ent.path);
        if (excludeNormDir != null &&
            (norm == excludeNormDir || norm.startsWith('$excludeNormDir/'))) {
          continue;
        }
        final base = p.basename(ent.path);
        if (base.startsWith('.') ||
            base == r'$RECYCLE.BIN' ||
            base == 'System Volume Information' ||
            base == 'node_modules' ||
            base == 'AppData') {
          continue;
        }
        if (ent is Directory) {
          walk(ent, depth + 1);
        } else if (ent is File &&
            _audioExts.contains(p.extension(ent.path).toLowerCase())) {
          out.add(ent);
        }
      }
    }

    walk(root, 0);
    return out;
  }

  static String _normPath(String path) {
    final normalized = p.normalize(path).replaceAll('\\', '/');
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  StorageSummary scanStorage() {
    final tracks = _db.getAllTracks();
    final ldac = <Track>[];
    final std = <Track>[];
    var ldacBytes = 0;
    var stdBytes = 0;

    for (final t in tracks) {
      if (t.isRemote) continue;
      final f = File(t.filePath);
      if (!f.existsSync()) continue;
      final sz = f.lengthSync();
      if (t.isCdLdac) {
        ldac.add(t);
        ldacBytes += sz;
      } else {
        std.add(t);
        stdBytes += sz;
      }
    }

    var artBytes = 0;
    final artDir = Directory(LibraryDb.resolveArtworkDir());
    if (artDir.existsSync()) {
      for (final ent in artDir.listSync()) {
        if (ent is File) artBytes += ent.lengthSync();
      }
    }

    final dbFile = File(_db.resolveDbPath());
    final dbBytes = dbFile.existsSync() ? dbFile.lengthSync() : 0;

    return StorageSummary(
      ldacTracks: ldac,
      ldacBytes: ldacBytes,
      standardTracks: std,
      standardBytes: stdBytes,
      artworkBytes: artBytes,
      dbBytes: dbBytes,
    );
  }

  int cleanUnusedArtworkAndMissingTracks() {
    var removed = 0;
    final all = _db.getAllTracks();
    final favs = _db.loadFavoriteIds();
    for (final t in all) {
      if (!t.isRemote && !File(t.filePath).existsSync()) {
        _db.deleteTrack(t.id);
        favs.remove(t.id);
        removed++;
      }
    }
    _db.saveFavoriteIds(favs);

    final artDir = Directory(LibraryDb.resolveArtworkDir());
    if (artDir.existsSync()) {
      final used = _db
          .getAllTracks()
          .map((t) => t.artworkPath)
          .whereType<String>()
          .toSet();
      for (final ent in artDir.listSync().whereType<File>()) {
        if (!used.contains(ent.path)) {
          try {
            ent.deleteSync();
            removed++;
          } catch (_) {}
        }
      }
    }
    return removed;
  }

  static String _sanitizeFileName(String name) => name
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  void dispose() => _dio.close(force: true);
}

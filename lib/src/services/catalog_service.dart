import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../core/binary_locator.dart';
import '../core/models.dart';
import 'no_censure_matcher.dart';
import 'track_match_scorer.dart';
import 'yandex_vk_service.dart';

class AlbumArchiveTrack {
  const AlbumArchiveTrack({
    required this.trackNumber,
    required this.title,
    this.artist = '',
    this.durationMs = 0,
    this.isExplicit = false,
  });

  final int trackNumber;
  final String title;
  final String artist;
  final int durationMs;
  final bool isExplicit;
}

class AlbumCatalogEntry {
  const AlbumCatalogEntry({
    required this.track,
    this.isReadable = true,
    this.isExplicit = false,
  });

  final RemoteTrack track;
  final bool isReadable;
  final bool isExplicit;
}

/// Unified catalog, search, artist/album restoration, and stream resolver
/// for `shirokiy_cli` (Deezer, YouTube/SoundCloud via yt-dlp, Hitmotop,
/// Internet Archive, MusicBrainz, iTunes, and Wikipedia).
class CatalogService {
  CatalogService({
    Dio? dio,
    String? Function()? yandexTokenProvider,
    String? Function()? vkTokenProvider,
  }) : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 30),
                headers: const {
                  'User-Agent':
                      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
                },
              ),
            ) {
    yandexVk = YandexVkService(
      dio: _dio,
      yandexTokenProvider: yandexTokenProvider ?? () => null,
      vkTokenProvider: vkTokenProvider ?? () => null,
    );
  }

  final Dio _dio;
  late final YandexVkService yandexVk;

  static Future<void> _mbRateQueue = Future<void>.value();
  static DateTime? _lastMbRequestAt;
  static final Map<String, List<AlbumArchiveTrack>> _mbAlbumCache = {};
  static final Map<String, List<RemoteAlbum>> _mbArtistDiscographyCache = {};
  static final Map<String, List<RemoteTrack>> _mbReleaseGroupTracksCache = {};

  // ==================== TRACK SEARCH ====================

  Future<List<RemoteTrack>> searchTracks(
    String query, {
    bool noCensure = false,
    String sourceMode = 'auto',
    int limit = 25,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return const [];

    if (q.startsWith('http://') || q.startsWith('https://')) {
      if (YandexVkService.extractYandexTrackIdFromUrl(q) != null) {
        return yandexVk.searchYandex(q, limit: limit);
      }
      final binary = await CliBinaryLocator.find('yt-dlp');
      if (binary != null) {
        if (q.contains('list=')) {
          return getYtPlaylistTracks(q, limit: limit);
        }
        return _ytDlpFlat(binary, q, fallbackSourceId: 'yt_dlp_yt');
      }
    }

    final normalizedSource = sourceMode.trim().toLowerCase();
    if (normalizedSource == 'yandex' ||
        normalizedSource == 'ym' ||
        normalizedSource == 'yandex_music') {
      return yandexVk.searchYandex(q, limit: limit);
    }
    if (normalizedSource == 'vk' || normalizedSource == 'vk_music') {
      return yandexVk.searchVk(q, limit: limit);
    }
    if (normalizedSource == 'archive') {
      return searchInternetArchive(q, limit: limit);
    }
    if (normalizedSource == 'soundcloud' || normalizedSource == 'sc') {
      final binary = await CliBinaryLocator.find('yt-dlp');
      if (binary == null) return const [];
      return _ytDlpFlat(binary, 'scsearch$limit:$q', fallbackSourceId: 'yt_dlp_sc');
    }
    if (normalizedSource == 'youtube' || normalizedSource == 'yt') {
      final binary = await CliBinaryLocator.find('yt-dlp');
      if (binary == null) return const [];
      return _ytDlpFlat(binary, 'ytsearch$limit:$q', fallbackSourceId: 'yt_dlp_yt');
    }

    if (noCensure) {
      final binary = await CliBinaryLocator.find('yt-dlp');
      final uncensoredQuery = NoCensureMatcher.hasCyrillic(q)
          ? '$q без цензуры'
          : '$q explicit uncensored';
      final batches = await Future.wait<List<RemoteTrack>>([
        _searchHitmotop(q, limit: 10).catchError((_) => const <RemoteTrack>[]),
        if (binary != null) ...[
          _ytDlpFlat(binary, 'scsearch6:$uncensoredQuery', fallbackSourceId: 'yt_dlp_sc')
              .catchError((_) => const <RemoteTrack>[]),
          _ytDlpFlat(binary, 'scsearch6:$q', fallbackSourceId: 'yt_dlp_sc')
              .catchError((_) => const <RemoteTrack>[]),
          _ytDlpFlat(binary, 'ytsearch6:$uncensoredQuery', fallbackSourceId: 'yt_dlp_yt')
              .catchError((_) => const <RemoteTrack>[]),
          _ytDlpFlat(binary, 'ytsearch6:$q', fallbackSourceId: 'yt_dlp_yt')
              .catchError((_) => const <RemoteTrack>[]),
        ],
        _searchDeezerTracks(q, limit: 12, explicitOnly: true)
            .catchError((_) => const <RemoteTrack>[]),
      ]);
      final seen = <String>{};
      final merged = <RemoteTrack>[];
      for (final batch in batches) {
        for (final t in batch) {
          final key = '${_normalizeTrackKey(t.artist)}_${_normalizeTrackKey(t.title)}_${t.id}';
          if (seen.add(key)) merged.add(t);
        }
      }
      return NoCensureMatcher.rankSearchResults(merged, q).take(limit).toList();
    }

    // Fast path: Deezer + Hitmotop/yt-dlp fallback.
    final dz = await _searchDeezerTracks(q, limit: limit)
        .catchError((_) => const <RemoteTrack>[]);
    if (dz.isNotEmpty) return dz;

    final binary = await CliBinaryLocator.find('yt-dlp');
    if (binary != null) {
      final yt = await _ytDlpFlat(binary, 'ytsearch$limit:$q', fallbackSourceId: 'yt_dlp_yt')
          .catchError((_) => const <RemoteTrack>[]);
      if (yt.isNotEmpty) return yt;
    }

    final hm = await _searchHitmotop(q, limit: limit)
        .catchError((_) => const <RemoteTrack>[]);
    if (hm.isNotEmpty) return hm;

    return searchInternetArchive(q, limit: limit)
        .catchError((_) => const <RemoteTrack>[]);
  }

  Future<List<RemoteTrack>> _searchDeezerTracks(
    String q, {
    int limit = 25,
    bool explicitOnly = false,
  }) async {
    final res = await _dio.get<Map<String, dynamic>>(
      'https://api.deezer.com/search',
      queryParameters: {'q': q, 'limit': limit},
    );
    final items = (res.data?['data'] as List<dynamic>?) ?? const [];
    final out = <RemoteTrack>[];
    for (final raw in items.whereType<Map<String, dynamic>>()) {
      if (explicitOnly && NoCensureMatcher.looksCensored((raw['title'] ?? '').toString())) {
        continue;
      }
      out.add(_mapDeezerTrack(raw));
    }
    return out;
  }

  Future<List<RemoteTrack>> _searchHitmotop(String query, {int limit = 15}) async {
    final res = await _dio.get<String>(
      'https://rus.hitmotop.com/search',
      queryParameters: {'q': query},
      options: Options(
        responseType: ResponseType.plain,
        receiveTimeout: const Duration(seconds: 6),
        headers: const {'Referer': 'https://rus.hitmotop.com/'},
      ),
    );
    final html = res.data ?? '';
    if (html.isEmpty) return const [];
    final baseUri = Uri.parse('https://rus.hitmotop.com/');
    final reg = RegExp(r'''data-musmeta=['"](\{[^'"]+\})['"]''');
    final tracks = <RemoteTrack>[];
    for (final m in reg.allMatches(html)) {
      final rawJson = (m.group(1) ?? '')
          .replaceAll('&quot;', '"')
          .replaceAll('&amp;', '&')
          .replaceAll('&#039;', "'");
      try {
        final map = jsonDecode(rawJson);
        if (map is! Map<String, dynamic>) continue;
        final rawUrl = (map['url'] ?? '').toString().trim();
        if (rawUrl.isEmpty) continue;
        final url = baseUri.resolve(rawUrl).toString();
        if (!url.startsWith('http')) continue;
        final imgRaw = (map['img'] ?? '').toString().trim();
        tracks.add(
          RemoteTrack(
            id: 'hm_${map['id'] ?? url.hashCode}',
            title: (map['title'] ?? 'Untitled').toString().trim(),
            artist: (map['artist'] ?? 'Unknown').toString().trim(),
            artworkUrl:
                imgRaw.isNotEmpty ? baseUri.resolve(imgRaw).toString() : null,
            sourceId: 'hitmotop',
            pageUrl: url,
            streams: [
              AudioStreamInfo(
                url: url,
                codec: 'mp3',
                extension: 'mp3',
                bitrateKbps: 320,
              ),
            ],
          ),
        );
        if (tracks.length >= limit) break;
      } catch (_) {}
    }
    return tracks;
  }

  Future<List<RemoteTrack>> searchInternetArchive(String query, {int limit = 20}) async {
    final res = await _dio.get<Map<String, dynamic>>(
      'https://archive.org/advancedsearch.php',
      queryParameters: {
        'q': '(${query.replaceAll('"', '')}) AND mediatype:audio',
        'fl[]': ['identifier', 'title', 'creator'],
        'rows': limit,
        'page': 1,
        'output': 'json',
      },
    );
    final docs =
        (res.data?['response']?['docs'] as List<dynamic>?) ?? const [];
    return docs.whereType<Map<String, dynamic>>().map((d) {
      final id = (d['identifier'] ?? '').toString();
      final title = d['title'] is List
          ? (d['title'] as List).first.toString()
          : (d['title'] ?? id).toString();
      final artist = d['creator'] is List
          ? (d['creator'] as List).first.toString()
          : (d['creator'] ?? 'Internet Archive').toString();
      return RemoteTrack(
        id: 'ia_$id',
        title: title,
        artist: artist,
        sourceId: 'archive',
        pageUrl: 'https://archive.org/details/$id',
      );
    }).where((t) => t.id != 'ia_').toList();
  }

  // ==================== STREAM RESOLUTION ====================

  Future<AudioStreamInfo> resolveBestStandardStream(
    RemoteTrack track, {
    bool noCensure = false,
  }) async {
    if (track.bestStream != null) return track.bestStream!;

    if (track.sourceId == 'yandex_music' ||
        YandexVkService.extractYandexTrackId(track) != null) {
      try {
        final direct = await yandexVk.resolveYandexDirectStream(track);
        if (direct != null) return direct;
      } catch (_) {}
    }

    if (track.sourceId == 'vk_music' ||
        YandexVkService.extractVkAudioId(track) != null) {
      try {
        final direct = await yandexVk.resolveVkDirectStream(track);
        if (direct != null) return direct;
      } catch (_) {}
    }

    if (track.sourceId == 'archive' || track.pageUrl.contains('archive.org/details/')) {
      final resolved = await _resolveArchiveDirectStream(track.pageUrl);
      if (resolved != null) return resolved;
    }

    if (noCensure) {
      // Try Hitmotop uncensored match first (instant ~0.3s full 320k MP3)
      try {
        final hmCandidates = await _searchHitmotop(
          '${track.artist} ${track.title}',
          limit: 8,
        );
        if (hmCandidates.isNotEmpty) {
          final ranked = NoCensureMatcher.rankSearchResults(
            hmCandidates,
            '${track.artist} ${track.title}',
          );
          if (ranked.isNotEmpty && ranked.first.bestStream != null) {
            return ranked.first.bestStream!;
          }
        }
      } catch (_) {}

      final bestYtDlp = await findBestUncensoredMatch(track);
      if (bestYtDlp != null) {
        return resolveYtDlpStream(bestYtDlp.pageUrl);
      }
    }

    if (track.pageUrl.startsWith('http') &&
        (track.pageUrl.endsWith('.mp3') ||
            track.pageUrl.endsWith('.flac') ||
            track.pageUrl.endsWith('.m4a'))) {
      return AudioStreamInfo(
        url: track.pageUrl,
        codec: 'mp3',
        extension: 'mp3',
        bitrateKbps: 320,
      );
    }

    final isDirectHttp = track.pageUrl.startsWith('http') &&
        !track.pageUrl.contains('music.yandex.') &&
        !track.pageUrl.contains('vk.com/audio');

    if (isDirectHttp) {
      return resolveYtDlpStream(track.pageUrl);
    }

    // For search-based tracks (Deezer/Yandex/VK/Wave/Album), fetch top 5
    // candidates and strictly verify artist + title + duration so a wrong song
    // or random SoundCloud beat/remix is never played.
    final verifiedYt = await _resolveVerifiedYtDlpSearch(
      track,
      prefix: 'ytsearch',
      noCensure: noCensure,
    );
    if (verifiedYt != null) return verifiedYt;

    final verifiedSc = await _resolveVerifiedYtDlpSearch(
      track,
      prefix: 'scsearch',
      noCensure: noCensure,
    );
    if (verifiedSc != null) return verifiedSc;

    throw StateError(
      'Точное совпадение для «${track.artist} — ${track.title}» не найдено',
    );
  }

  Future<AudioStreamInfo?> _resolveVerifiedYtDlpSearch(
    RemoteTrack track, {
    required String prefix,
    required bool noCensure,
  }) async {
    final binary = await CliBinaryLocator.find('yt-dlp');
    if (binary == null) return null;
    final query = '${track.artist} - ${track.title}'.trim();
    if (query.isEmpty) return null;
    try {
      final candidates = await _ytDlpFlat(
        binary,
        '${prefix}5:$query',
        fallbackSourceId: prefix == 'scsearch' ? 'yt_dlp_sc' : 'yt_dlp_yt',
      );
      if (candidates.isEmpty) return null;

      RemoteTrack? best;
      var bestScore = -1.0;
      for (var i = 0; i < candidates.length; i++) {
        final cand = candidates[i];
        if (!cand.pageUrl.startsWith('http')) continue;
        final s = TrackMatchScorer.scoreCandidate(
          target: track,
          candTitle: cand.title,
          candArtist: cand.artist,
          candDurationMs: cand.durationMs,
          allowArtistInTitle: true,
          noCensure: noCensure,
          rankIndex: i,
        );
        if (s > bestScore) {
          bestScore = s;
          best = cand;
        }
      }
      if (best == null || bestScore < 2.2) return null;
      return await resolveYtDlpStream(best.pageUrl);
    } catch (_) {
      return null;
    }
  }

  Future<AudioStreamInfo?> _resolveArchiveDirectStream(String detailsUrl) async {
    final id = Uri.tryParse(detailsUrl)?.pathSegments.lastOrNull;
    if (id == null || id.isEmpty) return null;
    final res = await _dio.get<Map<String, dynamic>>(
      'https://archive.org/metadata/$id',
    );
    final files = (res.data?['files'] as List<dynamic>?) ?? const [];
    for (final ext in const ['.flac', '.wav', '.m4a', '.mp3', '.ogg']) {
      for (final f in files.whereType<Map<String, dynamic>>()) {
        final name = (f['name'] ?? '').toString();
        if (name.toLowerCase().endsWith(ext)) {
          final encoded = name.split('/').map(Uri.encodeComponent).join('/');
          final isLossless = ext == '.flac' || ext == '.wav';
          return AudioStreamInfo(
            url: 'https://archive.org/download/$id/$encoded',
            codec: ext.substring(1),
            extension: ext.substring(1),
            bitrateKbps: isLossless ? 1411 : 320,
            isCdQuality: isLossless,
          );
        }
      }
    }
    return null;
  }

  Future<RemoteTrack?> findBestUncensoredMatch(RemoteTrack track) async {
    final binary = await CliBinaryLocator.find('yt-dlp');
    if (binary == null) return null;

    final base = '${track.artist} ${track.title}'.trim();
    if (base.isEmpty) return null;
    final uncensored = NoCensureMatcher.buildUncensoredQueries(
      artist: track.artist,
      title: track.title,
    );
    final uncQuery = uncensored.isNotEmpty ? uncensored.first : base;

    final batches = await Future.wait<List<RemoteTrack>>([
      _ytDlpFlat(binary, 'scsearch5:$base', fallbackSourceId: 'yt_dlp_sc')
          .catchError((_) => const <RemoteTrack>[]),
      _ytDlpFlat(binary, 'ytsearch5:$base', fallbackSourceId: 'yt_dlp_yt')
          .catchError((_) => const <RemoteTrack>[]),
      if (uncQuery != base)
        _ytDlpFlat(binary, 'scsearch4:$uncQuery', fallbackSourceId: 'yt_dlp_sc')
            .catchError((_) => const <RemoteTrack>[]),
    ]);

    final seen = <String>{};
    final merged = <RemoteTrack>[];
    for (final b in batches) {
      for (final t in b) {
        if (t.pageUrl.startsWith('http') && seen.add(t.pageUrl)) {
          merged.add(t);
        }
      }
    }
    if (merged.isEmpty) return null;
    return NoCensureMatcher.rankSearchResults(merged, base).first;
  }

  Future<AudioStreamInfo> resolveYtDlpStream(String targetUrl) async {
    final binary = await CliBinaryLocator.find('yt-dlp');
    if (binary == null) {
      throw StateError(
        'yt-dlp.exe не найден в bin/ или в PATH.',
      );
    }
    final res = await Process.run(
      binary,
      [
        '--dump-single-json',
        '--no-playlist',
        '--no-warnings',
        '--skip-download',
        '--encoding',
        'utf-8',
        '-f',
        'bestaudio/best',
        targetUrl,
      ],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    ).timeout(const Duration(seconds: 25));

    if (res.exitCode != 0 && (res.stdout as String).trim().isEmpty) {
      throw StateError('yt-dlp не смог получить поток: ${(res.stderr as String).trim()}');
    }

    final rawJson =
        jsonDecode((res.stdout as String).trim()) as Map<String, dynamic>;
    final entries = rawJson['entries'];
    final json = (entries is List && entries.isNotEmpty && entries.first is Map)
        ? Map<String, dynamic>.from(entries.first as Map)
        : rawJson;

    final directUrl = json['url']?.toString();
    final streams = <AudioStreamInfo>[];
    if (directUrl != null && directUrl.startsWith('http')) {
      final ext = (json['ext'] ?? 'm4a').toString().toLowerCase();
      streams.add(
        AudioStreamInfo(
          url: directUrl,
          codec: (json['acodec'] ?? ext).toString(),
          extension: ext,
          bitrateKbps: (json['abr'] as num?)?.round() ??
              (json['tbr'] as num?)?.round() ??
              256,
        ),
      );
    }

    final formats = (json['formats'] as List<dynamic>?) ?? const [];
    for (final raw in formats.whereType<Map<String, dynamic>>()) {
      final acodec = raw['acodec']?.toString() ?? 'none';
      final vcodec = raw['vcodec']?.toString() ?? 'none';
      final u = raw['url']?.toString();
      if (u == null || !u.startsWith('http') || acodec == 'none') continue;
      if (vcodec != 'none' && !u.contains('.m3u8')) continue;
      final ext = (raw['ext'] ?? 'm4a').toString().toLowerCase();
      streams.add(
        AudioStreamInfo(
          url: u,
          codec: acodec,
          extension: ext,
          bitrateKbps:
              (raw['abr'] as num?)?.round() ?? (raw['tbr'] as num?)?.round() ?? 192,
        ),
      );
    }

    if (streams.isEmpty) {
      throw StateError('Прямой аудиопоток не найден для $targetUrl');
    }
    streams.sort((a, b) => b.qualityScore.compareTo(a.qualityScore));
    return streams.first;
  }

  Future<List<RemoteTrack>> _ytDlpFlat(
    String binary,
    String target, {
    required String fallbackSourceId,
  }) async {
    final res = await Process.run(
      binary,
      [
        '--flat-playlist',
        '--dump-json',
        '--no-warnings',
        '--skip-download',
        '--encoding',
        'utf-8',
        target,
      ],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    ).timeout(const Duration(seconds: 20));

    final tracks = <RemoteTrack>[];
    for (final line in LineSplitter.split((res.stdout as String).trim())) {
      final cleaned = line.trim();
      if (!cleaned.startsWith('{')) continue;
      final json = jsonDecode(cleaned) as Map<String, dynamic>;
      final id = json['id']?.toString();
      var url = (json['webpage_url'] ?? json['url'])?.toString();
      if (id == null || url == null) continue;
      if (!url.startsWith('http') && fallbackSourceId == 'yt_dlp_yt') {
        url = 'https://www.youtube.com/watch?v=$id';
      }
      final durSec = (json['duration'] as num?)?.toDouble() ?? 0;
      tracks.add(
        RemoteTrack(
          id: id,
          title: (json['title']?.toString().trim().isNotEmpty == true)
              ? json['title'].toString().trim()
              : id,
          artist: (json['artist'] ?? json['uploader'] ?? json['channel'] ?? 'Unknown')
              .toString()
              .trim(),
          album: json['album']?.toString(),
          durationMs: (durSec * 1000).round(),
          sourceId: fallbackSourceId,
          pageUrl: url,
        ),
      );
    }
    return tracks;
  }

  // ==================== ARTISTS, BIO, DISCOGRAPHY, ALBUMS ====================

  Future<List<RemoteArtist>> searchArtists(String query, {int limit = 25}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final res = await _dio.get<Map<String, dynamic>>(
      'https://api.deezer.com/search/artist',
      queryParameters: {'q': trimmed, 'limit': limit},
    );
    final items = (res.data?['data'] as List<dynamic>?) ?? const [];
    return items.whereType<Map<String, dynamic>>().map((raw) {
      return RemoteArtist(
        id: raw['id'].toString(),
        name: (raw['name'] ?? 'Unknown').toString(),
        pictureUrl:
            (raw['picture_xl'] ?? raw['picture_big'] ?? raw['picture_medium'])
                ?.toString(),
        albumCount: (raw['nb_album'] as num?)?.round() ?? 0,
        fanCount: (raw['nb_fan'] as num?)?.round() ?? 0,
        sourceId: 'deezer',
      );
    }).toList();
  }

  Future<String?> getArtistDescription(String artistName) async {
    final trimmed = artistName.trim();
    if (trimmed.isEmpty) return null;
    final ru = await _fetchWikiSummary('ru', trimmed);
    if (ru != null && ru.isNotEmpty) return ru;
    return _fetchWikiSummary('en', trimmed);
  }

  Future<String?> _fetchWikiSummary(String lang, String artistName) async {
    try {
      final searchRes = await _dio.get<Map<String, dynamic>>(
        'https://$lang.wikipedia.org/w/api.php',
        queryParameters: {
          'action': 'query',
          'list': 'search',
          'srsearch': '$artistName music',
          'srlimit': 3,
          'format': 'json',
        },
      );
      final hits =
          (searchRes.data?['query']?['search'] as List<dynamic>?) ?? const [];
      var pageTitle = artistName;
      if (hits.isNotEmpty && hits.first is Map<String, dynamic>) {
        final best = hits.cast<Map<String, dynamic>>().firstWhere(
              (h) => (h['title']?.toString().toLowerCase() ?? '')
                  .contains(artistName.toLowerCase()),
              orElse: () => hits.first as Map<String, dynamic>,
            );
        pageTitle = best['title']?.toString() ?? artistName;
      }
      final summaryRes = await _dio.get<Map<String, dynamic>>(
        'https://$lang.wikipedia.org/api/rest_v1/page/summary/${Uri.encodeComponent(pageTitle)}',
      );
      final extract = summaryRes.data?['extract']?.toString().trim();
      return (extract != null && extract.isNotEmpty) ? extract : null;
    } catch (_) {
      return null;
    }
  }

  Future<List<RemoteTrack>> getArtistTopTracks(String artistId) async {
    final res = await _dio.get<Map<String, dynamic>>(
      'https://api.deezer.com/artist/$artistId/top',
      queryParameters: {'limit': 50},
    );
    final items = (res.data?['data'] as List<dynamic>?) ?? const [];
    return items.whereType<Map<String, dynamic>>().map(_mapDeezerTrack).toList();
  }

  Future<List<RemoteAlbum>> getArtistDiscography(
    String artistId,
    String artistName, {
    bool noCensure = false,
  }) async {
    Future<List<RemoteAlbum>> fetchDeezer() async {
      final albums = <RemoteAlbum>[];
      final seenIds = <String>{};
      var index = 0;
      const pageSize = 100;
      while (index < 500) {
        final res = await _dio.get<Map<String, dynamic>>(
          'https://api.deezer.com/artist/$artistId/albums',
          queryParameters: {'index': index, 'limit': pageSize},
        );
        final items = (res.data?['data'] as List<dynamic>?) ?? const [];
        if (items.isEmpty) break;
        for (final raw in items.whereType<Map<String, dynamic>>()) {
          final id = raw['id']?.toString();
          if (id == null || !seenIds.add(id)) continue;
          albums.add(
            RemoteAlbum(
              id: id,
              title: (raw['title'] ?? 'Untitled').toString(),
              artistName: artistName,
              coverUrl:
                  (raw['cover_xl'] ?? raw['cover_big'] ?? raw['cover_medium'])
                      ?.toString(),
              releaseDate: raw['release_date']?.toString(),
              recordType: (raw['record_type'] ?? 'album').toString(),
              trackCount: (raw['nb_tracks'] as num?)?.round() ?? 0,
              sourceId: 'deezer',
            ),
          );
        }
        if (res.data?['next'] == null || items.length < pageSize) break;
        index += pageSize;
      }
      return albums;
    }

    if (!noCensure) {
      final list = await fetchDeezer();
      list.sort((a, b) => (b.releaseDate ?? '').compareTo(a.releaseDate ?? ''));
      return list;
    }

    final results = await Future.wait<List<RemoteAlbum>>([
      fetchDeezer().catchError((_) => const <RemoteAlbum>[]),
      _fetchMusicBrainzArtistAlbums(artistName)
          .catchError((_) => const <RemoteAlbum>[]),
      _fetchItunesArtistAlbums(artistName)
          .catchError((_) => const <RemoteAlbum>[]),
    ]);

    return mergeDiscographyWithArchives(
      currentAlbums: results[0],
      archiveLists: [results[1], results[2]],
    );
  }

  static List<RemoteAlbum> mergeDiscographyWithArchives({
    required List<RemoteAlbum> currentAlbums,
    required List<List<RemoteAlbum>> archiveLists,
  }) {
    final merged = List<RemoteAlbum>.from(currentAlbums);
    final existingTitleKeys = currentAlbums
        .map((a) => _normalizeTrackKey(_cleanAlbumSearchTitle(a.title)))
        .where((k) => k.isNotEmpty)
        .toList();
    final restored = <RemoteAlbum>[];
    final restoredTitleKeys = <String>[];

    for (final archive in archiveLists) {
      for (final cand in archive) {
        final cleanTitle = _cleanAlbumSearchTitle(cand.title);
        final key = _normalizeTrackKey(cleanTitle);
        if (key.isEmpty) continue;
        if (existingTitleKeys.any((k) => _albumKeysMatch(key, k))) continue;

        final existingIdx =
            restoredTitleKeys.indexWhere((k) => _albumKeysMatch(key, k));
        if (existingIdx >= 0) {
          final prev = restored[existingIdx];
          final betterCover = (cand.sourceId == 'itunes' &&
                  cand.coverUrl != null &&
                  cand.coverUrl!.isNotEmpty)
              ? cand.coverUrl
              : (prev.coverUrl ?? cand.coverUrl);
          final betterDate = (prev.releaseDate?.length ?? 0) >=
                  (cand.releaseDate?.length ?? 0)
              ? prev.releaseDate
              : cand.releaseDate;
          final betterCount =
              cand.trackCount > prev.trackCount ? cand.trackCount : prev.trackCount;
          restored[existingIdx] = RemoteAlbum(
            id: prev.id,
            title: prev.title,
            artistName: prev.artistName,
            sourceId: prev.sourceId,
            coverUrl: betterCover,
            releaseDate: betterDate,
            recordType: prev.recordType,
            trackCount: betterCount,
            isRestoredAlbum: true,
          );
          continue;
        }

        restored.add(
          RemoteAlbum(
            id: cand.id,
            title: NoCensureMatcher.stripCensoredMarkers(cand.title),
            artistName: cand.artistName,
            sourceId: cand.sourceId,
            coverUrl: cand.coverUrl,
            releaseDate: cand.releaseDate,
            recordType: cand.recordType,
            trackCount: cand.trackCount,
            isRestoredAlbum: true,
          ),
        );
        restoredTitleKeys.add(key);
      }
    }

    merged.addAll(restored);
    merged.sort((a, b) => (b.releaseDate ?? '').compareTo(a.releaseDate ?? ''));
    return merged;
  }

  Future<List<RemoteTrack>> getAlbumTracks(
    RemoteAlbum album, {
    bool noCensure = false,
  }) async {
    if (album.sourceId == 'musicbrainz') {
      return _fetchMusicBrainzReleaseGroupTracks(album);
    }
    if (album.sourceId == 'itunes') {
      return _fetchItunesCollectionTracks(album);
    }

    final response = await _dio.get<Map<String, dynamic>>(
      'https://api.deezer.com/album/${album.id}',
    );
    final data = response.data ?? const <String, dynamic>{};
    final albumCover =
        (data['cover_xl'] ?? data['cover_big'] ?? album.coverUrl)?.toString();
    final albumTitle = (data['title'] ?? album.title).toString();
    final albumIsExplicit = data['explicit_lyrics'] == true;
    final tracksData =
        ((data['tracks']?['data'] as List<dynamic>?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList()
          ..sort((a, b) {
            final discA = (a['disk_number'] as num?)?.round() ?? 1;
            final discB = (b['disk_number'] as num?)?.round() ?? 1;
            if (discA != discB) return discA.compareTo(discB);
            final posA = (a['track_position'] as num?)?.round() ?? 0;
            final posB = (b['track_position'] as num?)?.round() ?? 0;
            return posA.compareTo(posB);
          });

    final currentEntries = tracksData.map((raw) {
      final artist =
          (raw['artist']?['name'] ?? album.artistName).toString().trim();
      final title = (raw['title'] ?? 'Untitled').toString().trim();
      final durationSec = (raw['duration'] as num?)?.round() ?? 0;
      return AlbumCatalogEntry(
        track: RemoteTrack(
          id: 'dz_${raw['id']}',
          title: title,
          artist: artist,
          album: albumTitle,
          durationMs: durationSec * 1000,
          artworkUrl: albumCover,
          sourceId: 'yt_dlp_yt',
          pageUrl: 'ytsearch1:$artist - $title audio',
        ),
        isReadable: raw['readable'] != false,
        isExplicit: raw['explicit_lyrics'] == true,
      );
    }).toList();

    if (!noCensure) return currentEntries.map((e) => e.track).toList();

    final searchTitle = _cleanAlbumSearchTitle(
      NoCensureMatcher.stripCensoredMarkers(albumTitle),
    );
    final archiveResults = await Future.wait<List<AlbumArchiveTrack>>([
      _fetchExplicitDeezerAlbumTracks(
        currentAlbumId: album.id,
        albumTitle: searchTitle,
        artistName: album.artistName,
        currentTrackCount: currentEntries.length,
        currentIsExplicit: albumIsExplicit,
      ).catchError((_) => const <AlbumArchiveTrack>[]),
      _fetchMusicBrainzAlbumTracks(
        albumTitle: searchTitle,
        artistName: album.artistName,
      ).catchError((_) => const <AlbumArchiveTrack>[]),
      _fetchItunesAlbumTracks(
        albumTitle: searchTitle,
        artistName: album.artistName,
      ).catchError((_) => const <AlbumArchiveTrack>[]),
    ]);

    return mergeAlbumWithOriginalTracklist(
      albumId: album.id,
      albumTitle: searchTitle,
      albumArtist: album.artistName,
      albumCover: albumCover,
      currentEntries: currentEntries,
      archiveTracklists: archiveResults,
    );
  }

  static List<RemoteTrack> mergeAlbumWithOriginalTracklist({
    required String albumId,
    required String albumTitle,
    required String albumArtist,
    String? albumCover,
    required List<AlbumCatalogEntry> currentEntries,
    required List<List<AlbumArchiveTrack>> archiveTracklists,
  }) {
    final cleanedAlbumTitle = NoCensureMatcher.stripCensoredMarkers(albumTitle);
    final validArchives = <List<AlbumArchiveTrack>>[];
    final currentKeys = currentEntries
        .map((e) => _normalizeTrackKey(e.track.title))
        .where((k) => k.isNotEmpty)
        .toList();

    for (final rawArch in archiveTracklists) {
      final arch = rawArch.where((t) => t.title.trim().isNotEmpty).toList();
      if (arch.isEmpty) continue;
      if (currentEntries.length >= 3 && arch.length > currentEntries.length * 3 + 12) {
        continue;
      }
      if (currentEntries.length >= 2) {
        final overlap =
            arch.where((a) => _matchesAnyTrackKey(a.title, currentKeys)).length;
        if (overlap == 0) continue;
      }
      validArchives.add(arch);
    }

    final result = <RemoteTrack>[];
    final resultExplicitFlags = <bool>[];
    final resultKeys = <String>[];

    for (final entry in currentEntries) {
      final rawTitle = entry.track.title;
      final looksCensored = NoCensureMatcher.looksCensored(rawTitle);
      final cleanTitle = looksCensored
          ? NoCensureMatcher.stripCensoredMarkers(rawTitle)
          : rawTitle;
      final restoredUnreadable = !entry.isReadable;
      final needsUnc = restoredUnreadable || looksCensored;

      result.add(
        RemoteTrack(
          id: entry.track.id,
          title: cleanTitle,
          artist: entry.track.artist,
          album: cleanedAlbumTitle,
          durationMs: entry.track.durationMs,
          artworkUrl: entry.track.artworkUrl ?? albumCover,
          sourceId: entry.track.sourceId,
          pageUrl: needsUnc
              ? _buildUncensoredAlbumTrackPageUrl(entry.track.artist, cleanTitle)
              : entry.track.pageUrl,
          isRestoredTrack: restoredUnreadable,
          isUncensoredReplacement: looksCensored && !restoredUnreadable,
        ),
      );
      resultExplicitFlags.add(entry.isExplicit);
      resultKeys.add(_normalizeTrackKey(cleanTitle));
    }

    if (validArchives.isEmpty) return result;

    validArchives.sort((a, b) {
      final lenCmp = b.length.compareTo(a.length);
      if (lenCmp != 0) return lenCmp;
      return b
          .where((t) => t.isExplicit)
          .length
          .compareTo(a.where((t) => t.isExplicit).length);
    });

    final primary = validArchives.first;
    var anchor = -1;
    for (var i = 0; i < primary.length; i++) {
      final arch = primary[i];
      final existingIdx = _findMatchingResultIndex(arch.title, resultKeys);
      if (existingIdx >= 0) {
        anchor = existingIdx;
        final existing = result[existingIdx];
        if (!existing.isRestoredTrack &&
            !existing.isUncensoredReplacement &&
            !resultExplicitFlags[existingIdx] &&
            arch.isExplicit) {
          final title = NoCensureMatcher.looksCensored(existing.title)
              ? NoCensureMatcher.stripCensoredMarkers(arch.title)
              : existing.title;
          result[existingIdx] = RemoteTrack(
            id: existing.id,
            title: title,
            artist: existing.artist,
            album: existing.album,
            durationMs:
                existing.durationMs > 0 ? existing.durationMs : arch.durationMs,
            artworkUrl: existing.artworkUrl,
            sourceId: existing.sourceId,
            pageUrl: _buildUncensoredAlbumTrackPageUrl(existing.artist, title),
            isUncensoredReplacement: true,
          );
          resultExplicitFlags[existingIdx] = true;
        }
      } else {
        final restored = _buildRestoredAlbumTrack(
          albumId: albumId,
          albumTitle: cleanedAlbumTitle,
          albumArtist: albumArtist,
          albumCover: albumCover,
          archiveTrack: arch,
          fallbackOrder: i + 1,
        );
        final insertAt = (anchor + 1).clamp(0, result.length);
        result.insert(insertAt, restored);
        resultExplicitFlags.insert(insertAt, arch.isExplicit);
        resultKeys.insert(insertAt, _normalizeTrackKey(restored.title));
        anchor = insertAt;
      }
    }

    for (var aIdx = 1; aIdx < validArchives.length; aIdx++) {
      final sec = validArchives[aIdx];
      final overlap = sec
          .where((t) => _findMatchingResultIndex(t.title, resultKeys) >= 0)
          .length;
      if (result.length >= 2 && overlap < 2) continue;
      var secAnchor = -1;
      for (var i = 0; i < sec.length; i++) {
        final arch = sec[i];
        final existingIdx = _findMatchingResultIndex(arch.title, resultKeys);
        if (existingIdx >= 0) {
          secAnchor = existingIdx;
        } else {
          final restored = _buildRestoredAlbumTrack(
            albumId: albumId,
            albumTitle: cleanedAlbumTitle,
            albumArtist: albumArtist,
            albumCover: albumCover,
            archiveTrack: arch,
            fallbackOrder: i + 1,
          );
          final insertAt = (secAnchor + 1).clamp(0, result.length);
          result.insert(insertAt, restored);
          resultExplicitFlags.insert(insertAt, arch.isExplicit);
          resultKeys.insert(insertAt, _normalizeTrackKey(restored.title));
          secAnchor = insertAt;
        }
      }
    }

    return result;
  }

  // ==================== REMOTE PLAYLISTS ====================

  Future<List<RemotePlaylist>> searchUserPlaylists(String query, {int limit = 25}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    final binary = await CliBinaryLocator.find('yt-dlp');

    final batches = await Future.wait<List<RemotePlaylist>>([
      _searchDeezerPlaylists(trimmed, limit: limit)
          .catchError((_) => const <RemotePlaylist>[]),
      if (binary != null)
        _searchYtPlaylists(binary, trimmed, limit: 12)
            .catchError((_) => const <RemotePlaylist>[]),
    ]);

    final merged = <RemotePlaylist>[];
    final maxLen = batches.fold<int>(0, (p, l) => l.length > p ? l.length : p);
    for (var i = 0; i < maxLen; i++) {
      for (final b in batches) {
        if (i < b.length) merged.add(b[i]);
      }
    }
    return merged.take(limit).toList();
  }

  Future<List<RemotePlaylist>> _searchDeezerPlaylists(
    String query, {
    int limit = 25,
  }) async {
    final res = await _dio.get<Map<String, dynamic>>(
      'https://api.deezer.com/search/playlist',
      queryParameters: {'q': query, 'limit': limit},
    );
    final items = (res.data?['data'] as List<dynamic>?) ?? const [];
    return items.whereType<Map<String, dynamic>>().map((raw) {
      final id = raw['id'].toString();
      return RemotePlaylist(
        id: id,
        title: (raw['title'] ?? 'Плейлист').toString(),
        author: (raw['user']?['name'] ?? 'Deezer User').toString(),
        sourceId: 'deezer_playlist',
        url: (raw['link'] ?? 'https://www.deezer.com/playlist/$id').toString(),
        coverUrl:
            (raw['picture_xl'] ?? raw['picture_big'] ?? raw['picture_medium'])
                ?.toString(),
        trackCount: (raw['nb_tracks'] as num?)?.round() ?? 0,
      );
    }).toList();
  }

  Future<List<RemotePlaylist>> _searchYtPlaylists(
    String binary,
    String query, {
    int limit = 12,
  }) async {
    final res = await Process.run(
      binary,
      [
        '--flat-playlist',
        '--dump-json',
        '--playlist-start',
        '1',
        '--playlist-end',
        '$limit',
        '--no-warnings',
        '--skip-download',
        '--encoding',
        'utf-8',
        'https://www.youtube.com/results?search_query=${Uri.encodeQueryComponent(query)}&sp=EgIQAw%253D%253D',
      ],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    final out = <RemotePlaylist>[];
    for (final line in LineSplitter.split((res.stdout as String).trim())) {
      final c = line.trim();
      if (!c.startsWith('{')) continue;
      final json = jsonDecode(c) as Map<String, dynamic>;
      final id = json['id']?.toString();
      if (id == null || id.isEmpty) continue;
      var u = (json['url'] ?? json['webpage_url'])?.toString();
      if (u == null || !u.startsWith('http')) {
        u = 'https://www.youtube.com/playlist?list=$id';
      }
      out.add(
        RemotePlaylist(
          id: id,
          title: (json['title'] ?? 'Плейлист $id').toString().trim(),
          author:
              (json['uploader'] ?? json['channel'] ?? 'YouTube').toString().trim(),
          sourceId: 'yt_playlist',
          url: u,
          trackCount: (json['playlist_count'] as num?)?.round() ?? 0,
        ),
      );
    }
    return out;
  }

  Future<List<RemoteTrack>> getYtPlaylistTracks(
    String playlistUrl, {
    int limit = 150,
  }) async {
    final binary = await CliBinaryLocator.find('yt-dlp');
    if (binary == null) return const [];
    final res = await Process.run(
      binary,
      [
        '--flat-playlist',
        '--dump-json',
        '--playlist-start',
        '1',
        '--playlist-end',
        '$limit',
        '--no-warnings',
        '--skip-download',
        '--encoding',
        'utf-8',
        playlistUrl,
      ],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    final tracks = <RemoteTrack>[];
    for (final line in LineSplitter.split((res.stdout as String).trim())) {
      final c = line.trim();
      if (!c.startsWith('{')) continue;
      final json = jsonDecode(c) as Map<String, dynamic>;
      final id = json['id']?.toString();
      var url = (json['webpage_url'] ?? json['url'])?.toString();
      if (id == null || url == null) continue;
      if (!url.startsWith('http')) url = 'https://www.youtube.com/watch?v=$id';
      final durSec = (json['duration'] as num?)?.toDouble() ?? 0;
      tracks.add(
        RemoteTrack(
          id: id,
          title: (json['title'] ?? id).toString().trim(),
          artist: (json['artist'] ?? json['uploader'] ?? 'YouTube')
              .toString()
              .trim(),
          durationMs: (durSec * 1000).round(),
          sourceId: 'yt_dlp_yt',
          pageUrl: url,
        ),
      );
    }
    return tracks;
  }

  Future<List<RemoteTrack>> getUserPlaylistTracks(RemotePlaylist playlist) async {
    if (playlist.sourceId == 'yt_playlist') {
      return getYtPlaylistTracks(playlist.url);
    }
    final tracks = <RemoteTrack>[];
    var index = 0;
    const pageSize = 100;
    while (index < 300) {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.deezer.com/playlist/${playlist.id}/tracks',
        queryParameters: {'index': index, 'limit': pageSize},
      );
      final items = (res.data?['data'] as List<dynamic>?) ?? const [];
      if (items.isEmpty) break;
      tracks.addAll(items.whereType<Map<String, dynamic>>().map(_mapDeezerTrack));
      if (res.data?['next'] == null || items.length < pageSize) break;
      index += pageSize;
    }
    return tracks;
  }

  // ==================== MUSICBRAINZ & ITUNES ARCHIVES ====================

  Future<Map<String, dynamic>?> _musicBrainzGet(
    String path, {
    required Map<String, dynamic> queryParameters,
  }) async {
    const headers = <String, String>{
      'User-Agent': 'ShirokiyPlayer/1.0 (https://shirokiy-player.local)',
      'Accept': 'application/json',
    };
    for (var attempt = 0; attempt < 4; attempt++) {
      final prev = _mbRateQueue;
      final nextGate = prev.then((_) async {
        final last = _lastMbRequestAt;
        if (last != null) {
          final elapsed = DateTime.now().difference(last);
          const minGap = Duration(milliseconds: 1200);
          if (elapsed < minGap) {
            await Future<void>.delayed(minGap - elapsed);
          }
        }
        _lastMbRequestAt = DateTime.now();
      });
      _mbRateQueue = nextGate.catchError((_) {});
      await nextGate;

      try {
        final res = await _dio.get<Map<String, dynamic>>(
          'https://musicbrainz.org/ws/2/$path',
          queryParameters: queryParameters,
          options: Options(
            headers: headers,
            receiveTimeout: const Duration(seconds: 10),
            sendTimeout: const Duration(seconds: 8),
            validateStatus: (code) => code != null && code < 600,
          ),
        );
        final status = res.statusCode ?? 0;
        if (status == 200 && res.data != null) return res.data;
        if (status == 503 || status == 429) {
          await Future<void>.delayed(
            Duration(milliseconds: 1400 + attempt * 800),
          );
          continue;
        }
        return null;
      } catch (_) {
        if (attempt < 3) {
          await Future<void>.delayed(
            Duration(milliseconds: 1200 + attempt * 800),
          );
          continue;
        }
        return null;
      }
    }
    return null;
  }

  Future<List<RemoteAlbum>> _fetchMusicBrainzArtistAlbums(
    String artistName,
  ) async {
    final escapedArtist = _escapeLucene(artistName);
    if (escapedArtist.isEmpty) return const [];
    final cacheKey = _normalizeTrackKey(artistName);
    final cached = _mbArtistDiscographyCache[cacheKey];
    if (cached != null) return cached;

    final artistRes = await _musicBrainzGet(
      'artist/',
      queryParameters: {
        'query': 'artist:"$escapedArtist"',
        'fmt': 'json',
        'limit': 8,
      },
    );
    final artists = (artistRes?['artists'] as List<dynamic>?) ?? const [];
    Map<String, dynamic>? bestArtist;
    var bestScore = -1.0;

    for (final raw in artists.whereType<Map<String, dynamic>>()) {
      final id = raw['id']?.toString() ?? '';
      final name = (raw['name'] ?? '').toString();
      if (id.isEmpty) continue;
      final aliases = ((raw['aliases'] as List<dynamic>?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map((a) => (a['name'] ?? '').toString())
          .toList();
      final matches = _artistNamesMatch(artistName, name) ||
          aliases.any((a) => _artistNamesMatch(artistName, a));
      if (!matches) continue;
      var score = (raw['score'] as num?)?.toDouble() ?? 0;
      if (_normalizeTrackKey(name) == cacheKey) score += 40.0;
      if (score > bestScore) {
        bestScore = score;
        bestArtist = raw;
      }
    }
    if (bestArtist == null) return const [];

    final rgRes = await _musicBrainzGet(
      'release-group',
      queryParameters: {
        'artist': bestArtist['id'].toString(),
        'fmt': 'json',
        'limit': 100,
      },
    );
    final groups = (rgRes?['release-groups'] as List<dynamic>?) ?? const [];
    const excluded = {
      'interview',
      'spokenword',
      'audiobook',
      'audio drama',
      'broadcast',
      'dj-mix',
      'live',
    };
    final out = <RemoteAlbum>[];
    for (final raw in groups.whereType<Map<String, dynamic>>()) {
      final rgId = raw['id']?.toString() ?? '';
      final title = (raw['title'] ?? '').toString().trim();
      if (rgId.isEmpty || title.isEmpty) continue;
      final pType = (raw['primary-type'] ?? '').toString().trim().toLowerCase();
      if (pType != 'album' && pType != 'ep' && pType != 'single') continue;
      final sec = ((raw['secondary-types'] as List<dynamic>?) ?? const [])
          .map((e) => e.toString().trim().toLowerCase())
          .toSet();
      if (sec.any(excluded.contains)) continue;
      final relDate = raw['first-release-date']?.toString().trim();
      out.add(
        RemoteAlbum(
          id: rgId,
          title: title,
          artistName: artistName,
          sourceId: 'musicbrainz',
          coverUrl: 'https://coverartarchive.org/release-group/$rgId/front-500',
          releaseDate:
              (relDate != null && relDate.isNotEmpty) ? relDate : null,
          recordType: pType == 'single'
              ? 'single'
              : (pType == 'ep' ? 'ep' : (sec.contains('compilation') ? 'compile' : 'album')),
          isRestoredAlbum: true,
        ),
      );
    }
    if (out.isNotEmpty) _mbArtistDiscographyCache[cacheKey] = out;
    return out;
  }

  Future<List<RemoteAlbum>> _fetchItunesArtistAlbums(String artistName) async {
    Future<List<dynamic>> qStore(String? country) async {
      try {
        final r = await _dio.get<dynamic>(
          'https://itunes.apple.com/search',
          queryParameters: {
            'term': artistName,
            'entity': 'album',
            'attribute': 'artistTerm',
            'limit': 50,
            if (country != null) 'country': country,
          },
          options: Options(
            responseType: ResponseType.plain,
            receiveTimeout: const Duration(seconds: 6),
          ),
        );
        return (_decodeJsonMap(r.data)?['results'] as List<dynamic>?) ?? const [];
      } catch (_) {
        return const [];
      }
    }

    final batches = await Future.wait([qStore(null), qStore('ru')]);
    final seen = <String>{};
    final out = <RemoteAlbum>[];
    for (final raw in [...batches[0], ...batches[1]].whereType<Map<String, dynamic>>()) {
      final collId = raw['collectionId']?.toString() ?? '';
      final collName = (raw['collectionName'] ?? '').toString().trim();
      final artName = (raw['artistName'] ?? '').toString().trim();
      if (collId.isEmpty || collName.isEmpty || !seen.add(collId)) continue;
      if (!_artistNamesMatch(artistName, artName)) continue;
      if (NoCensureMatcher.looksCensored(collName)) continue;
      final tc = (raw['trackCount'] as num?)?.round() ?? 0;
      final lower = collName.toLowerCase();
      final rawDate = raw['releaseDate']?.toString() ?? '';
      out.add(
        RemoteAlbum(
          id: collId,
          title: _cleanAlbumSearchTitle(collName),
          artistName: artistName,
          sourceId: 'itunes',
          coverUrl: raw['artworkUrl100']
              ?.toString()
              .replaceAll('100x100bb', '600x600bb'),
          releaseDate: rawDate.length >= 10 ? rawDate.substring(0, 10) : rawDate,
          recordType: lower.endsWith(' - single') || tc == 1
              ? 'single'
              : (lower.endsWith(' - ep') || (tc > 1 && tc <= 6))
                  ? 'ep'
                  : 'album',
          trackCount: tc,
          isRestoredAlbum: true,
        ),
      );
    }
    return out;
  }

  Future<List<RemoteTrack>> _fetchMusicBrainzReleaseGroupTracks(
    RemoteAlbum album,
  ) async {
    final cached = _mbReleaseGroupTracksCache[album.id];
    if (cached != null) return cached;

    final data = await _musicBrainzGet(
      'release',
      queryParameters: {
        'release-group': album.id,
        'inc': 'recordings',
        'fmt': 'json',
        'limit': 15,
      },
    );
    final releases = (data?['releases'] as List<dynamic>?) ?? const [];
    List<AlbumArchiveTrack> bestTracks = const [];
    var bestScore = -1.0;

    for (final rel in releases.whereType<Map<String, dynamic>>()) {
      final media = (rel['media'] as List<dynamic>?) ?? const [];
      final tracks = <AlbumArchiveTrack>[];
      var pos = 0;
      for (final disc in media.whereType<Map<String, dynamic>>()) {
        for (final raw in ((disc['tracks'] as List<dynamic>?) ?? const [])
            .whereType<Map<String, dynamic>>()) {
          pos++;
          final title =
              (raw['title'] ?? raw['recording']?['title'] ?? '').toString().trim();
          if (title.isEmpty) continue;
          final len = (raw['length'] as num?)?.round() ??
              (raw['recording']?['length'] as num?)?.round() ??
              0;
          tracks.add(
            AlbumArchiveTrack(
              trackNumber: pos,
              title: title,
              artist: album.artistName,
              durationMs: len,
            ),
          );
        }
      }
      if (tracks.isEmpty) continue;
      final title = (rel['title'] ?? '').toString();
      final disambig = (rel['disambiguation'] ?? '').toString().toLowerCase();
      var score = tracks.length * 3.0;
      if ((rel['status'] ?? '').toString().toLowerCase() == 'official') score += 2.0;
      if (disambig.contains('explicit') || disambig.contains('uncensored')) score += 18.0;
      if (NoCensureMatcher.looksCensored('$title $disambig')) score -= 35.0;
      if (score > bestScore) {
        bestScore = score;
        bestTracks = tracks;
      }
    }

    final mapped = <RemoteTrack>[
      for (var i = 0; i < bestTracks.length; i++)
        _buildRestoredAlbumTrack(
          albumId: album.id,
          albumTitle: album.title,
          albumArtist: album.artistName,
          albumCover: album.coverUrl,
          archiveTrack: bestTracks[i],
          fallbackOrder: i + 1,
        ),
    ];
    if (mapped.isNotEmpty) _mbReleaseGroupTracksCache[album.id] = mapped;
    return mapped;
  }

  Future<List<RemoteTrack>> _fetchItunesCollectionTracks(RemoteAlbum album) async {
    final res = await _dio.get<dynamic>(
      'https://itunes.apple.com/lookup',
      queryParameters: {'id': album.id, 'entity': 'song', 'limit': 150},
      options: Options(responseType: ResponseType.plain),
    );
    final items = (_decodeJsonMap(res.data)?['results'] as List<dynamic>?) ?? const [];
    final tracks = items
        .whereType<Map<String, dynamic>>()
        .where((m) => m['wrapperType'] == 'track')
        .toList();
    tracks.sort((a, b) {
      final da = (a['discNumber'] as num?)?.round() ?? 1;
      final db = (b['discNumber'] as num?)?.round() ?? 1;
      if (da != db) return da.compareTo(db);
      return ((a['trackNumber'] as num?)?.round() ?? 0)
          .compareTo((b['trackNumber'] as num?)?.round() ?? 0);
    });
    final mapped = <RemoteTrack>[];
    var pos = 0;
    for (final raw in tracks) {
      pos++;
      final title = (raw['trackName'] ?? '').toString().trim();
      if (title.isEmpty) continue;
      mapped.add(
        _buildRestoredAlbumTrack(
          albumId: album.id,
          albumTitle: album.title,
          albumArtist: album.artistName,
          albumCover: album.coverUrl,
          archiveTrack: AlbumArchiveTrack(
            trackNumber: pos,
            title: title,
            artist: (raw['artistName'] ?? album.artistName).toString().trim(),
            durationMs: (raw['trackTimeMillis'] as num?)?.round() ?? 0,
            isExplicit: (raw['trackExplicitness'] ?? '').toString().toLowerCase() ==
                'explicit',
          ),
          fallbackOrder: pos,
        ),
      );
    }
    return mapped;
  }

  Future<List<AlbumArchiveTrack>> _fetchExplicitDeezerAlbumTracks({
    required String currentAlbumId,
    required String albumTitle,
    required String artistName,
    required int currentTrackCount,
    required bool currentIsExplicit,
  }) async {
    final res = await _dio.get<Map<String, dynamic>>(
      'https://api.deezer.com/search/album',
      queryParameters: {'q': '$artistName $albumTitle', 'limit': 10},
      options: Options(receiveTimeout: const Duration(seconds: 6)),
    );
    Map<String, dynamic>? best;
    var bestScore = -1.0;
    for (final raw in ((res.data?['data'] as List<dynamic>?) ?? const [])
        .whereType<Map<String, dynamic>>()) {
      final id = raw['id']?.toString() ?? '';
      if (id.isEmpty || id == currentAlbumId) continue;
      final t = (raw['title'] ?? '').toString();
      final a = (raw['artist']?['name'] ?? '').toString();
      if (!_albumTitlesMatch(albumTitle, t) || !_artistNamesMatch(artistName, a)) {
        continue;
      }
      final nb = (raw['nb_tracks'] as num?)?.round() ?? 0;
      final exp = raw['explicit_lyrics'] == true;
      if (!exp && nb <= currentTrackCount) continue;
      if (currentIsExplicit && nb <= currentTrackCount) continue;
      var s = nb.toDouble() + (exp ? 25.0 : 0.0);
      if (NoCensureMatcher.looksCensored(t)) s -= 40.0;
      if (s > bestScore) {
        bestScore = s;
        best = raw;
      }
    }
    if (best == null) return const [];
    final albRes = await _dio.get<Map<String, dynamic>>(
      'https://api.deezer.com/album/${best['id']}',
      options: Options(receiveTimeout: const Duration(seconds: 6)),
    );
    final out = <AlbumArchiveTrack>[];
    var pos = 0;
    for (final raw in ((albRes.data?['tracks']?['data'] as List<dynamic>?) ?? const [])
        .whereType<Map<String, dynamic>>()) {
      pos++;
      final title = (raw['title'] ?? '').toString().trim();
      if (title.isEmpty) continue;
      out.add(
        AlbumArchiveTrack(
          trackNumber: pos,
          title: title,
          artist: (raw['artist']?['name'] ?? artistName).toString().trim(),
          durationMs: ((raw['duration'] as num?)?.round() ?? 0) * 1000,
          isExplicit: raw['explicit_lyrics'] == true,
        ),
      );
    }
    return out;
  }

  Future<List<AlbumArchiveTrack>> _fetchMusicBrainzAlbumTracks({
    required String albumTitle,
    required String artistName,
  }) async {
    final escapedAlbum = _escapeLucene(albumTitle);
    final escapedArtist = _escapeLucene(artistName);
    if (escapedAlbum.isEmpty || escapedArtist.isEmpty) return const [];
    final cacheKey = '${_normalizeTrackKey(artistName)}|${_normalizeTrackKey(albumTitle)}';
    final cached = _mbAlbumCache[cacheKey];
    if (cached != null) return cached;

    final searchData = await _musicBrainzGet(
      'release/',
      queryParameters: {
        'query': 'release:"$escapedAlbum" AND artist:"$escapedArtist"',
        'fmt': 'json',
        'limit': 15,
      },
    );
    var releases = (searchData?['releases'] as List<dynamic>?) ?? const [];

    Map<String, dynamic>? pickBest(List<dynamic> list, {required bool reqArtist}) {
      Map<String, dynamic>? best;
      var bestScore = -1.0;
      for (final raw in list.whereType<Map<String, dynamic>>()) {
        final mbid = raw['id']?.toString() ?? '';
        final title = (raw['title'] ?? '').toString();
        if (mbid.isEmpty || !_albumTitlesMatch(albumTitle, title)) continue;
        final credits = ((raw['artist-credit'] as List<dynamic>?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map((c) => (c['name'] ?? c['artist']?['name'] ?? '').toString())
            .join(' ')
            .trim();
        final artOk = credits.isEmpty || _artistNamesMatch(artistName, credits);
        if (reqArtist && !artOk) continue;
        final tc = (raw['track-count'] as num?)?.round() ?? 0;
        if (tc <= 0) continue;
        final disambig = (raw['disambiguation'] ?? '').toString().toLowerCase();
        var s = tc * 3.0 + (artOk ? 12.0 : 0.0);
        if ((raw['status'] ?? '').toString().toLowerCase() == 'official') s += 2.0;
        if (disambig.contains('explicit') || disambig.contains('uncensored')) s += 18.0;
        if (NoCensureMatcher.looksCensored('$title $disambig')) s -= 35.0;
        if (s > bestScore) {
          bestScore = s;
          best = raw;
        }
      }
      return best;
    }

    var bestRel = pickBest(releases, reqArtist: true);
    if (bestRel == null) {
      final fb = await _musicBrainzGet(
        'release/',
        queryParameters: {'query': 'release:"$escapedAlbum"', 'fmt': 'json', 'limit': 15},
      );
      releases = (fb?['releases'] as List<dynamic>?) ?? const [];
      bestRel = pickBest(releases, reqArtist: true) ?? pickBest(releases, reqArtist: false);
    }
    if (bestRel == null) return const [];

    final relData = await _musicBrainzGet(
      'release/${bestRel['id']}',
      queryParameters: const {'inc': 'recordings', 'fmt': 'json'},
    );
    final out = <AlbumArchiveTrack>[];
    var pos = 0;
    for (final disc in ((relData?['media'] as List<dynamic>?) ?? const [])
        .whereType<Map<String, dynamic>>()) {
      for (final raw in ((disc['tracks'] as List<dynamic>?) ?? const [])
          .whereType<Map<String, dynamic>>()) {
        pos++;
        final title =
            (raw['title'] ?? raw['recording']?['title'] ?? '').toString().trim();
        if (title.isEmpty) continue;
        out.add(
          AlbumArchiveTrack(
            trackNumber: pos,
            title: title,
            artist: artistName,
            durationMs: (raw['length'] as num?)?.round() ??
                (raw['recording']?['length'] as num?)?.round() ??
                0,
          ),
        );
      }
    }
    if (out.isNotEmpty) _mbAlbumCache[cacheKey] = out;
    return out;
  }

  Future<List<AlbumArchiveTrack>> _fetchItunesAlbumTracks({
    required String albumTitle,
    required String artistName,
  }) async {
    Future<List<dynamic>> searchStore(String? country) async {
      try {
        final res = await _dio.get<dynamic>(
          'https://itunes.apple.com/search',
          queryParameters: {
            'term': '$artistName $albumTitle',
            'entity': 'album',
            'limit': 10,
            if (country != null) 'country': country,
          },
          options: Options(
            responseType: ResponseType.plain,
            receiveTimeout: const Duration(seconds: 6),
          ),
        );
        return (_decodeJsonMap(res.data)?['results'] as List<dynamic>?) ?? const [];
      } catch (_) {
        return const [];
      }
    }

    final batches = await Future.wait([searchStore(null), searchStore('ru')]);
    Map<String, dynamic>? bestAlbum;
    var bestScore = -1.0;
    for (final raw in [...batches[0], ...batches[1]].whereType<Map<String, dynamic>>()) {
      final cid = raw['collectionId']?.toString() ?? '';
      final cn = (raw['collectionName'] ?? '').toString();
      final an = (raw['artistName'] ?? '').toString();
      if (cid.isEmpty || !_albumTitlesMatch(albumTitle, cn) || !_artistNamesMatch(artistName, an)) {
        continue;
      }
      final tc = (raw['trackCount'] as num?)?.round() ?? 0;
      final exp = (raw['collectionExplicitness'] ?? '').toString().toLowerCase();
      var s = tc * 2.5 + (exp == 'explicit' ? 25.0 : 0.0);
      if (exp == 'cleaned' || NoCensureMatcher.looksCensored(cn)) s -= 35.0;
      if (s > bestScore) {
        bestScore = s;
        bestAlbum = raw;
      }
    }
    if (bestAlbum == null) return const [];

    final lookupRes = await _dio.get<dynamic>(
      'https://itunes.apple.com/lookup',
      queryParameters: {'id': bestAlbum['collectionId'].toString(), 'entity': 'song', 'limit': 150},
      options: Options(responseType: ResponseType.plain),
    );
    final items = (_decodeJsonMap(lookupRes.data)?['results'] as List<dynamic>?) ?? const [];
    final tracks = items
        .whereType<Map<String, dynamic>>()
        .where((m) => m['wrapperType'] == 'track')
        .toList();
    tracks.sort((a, b) {
      final da = (a['discNumber'] as num?)?.round() ?? 1;
      final db = (b['discNumber'] as num?)?.round() ?? 1;
      if (da != db) return da.compareTo(db);
      return ((a['trackNumber'] as num?)?.round() ?? 0)
          .compareTo((b['trackNumber'] as num?)?.round() ?? 0);
    });
    final out = <AlbumArchiveTrack>[];
    var pos = 0;
    for (final raw in tracks) {
      pos++;
      final title = (raw['trackName'] ?? '').toString().trim();
      if (title.isEmpty) continue;
      out.add(
        AlbumArchiveTrack(
          trackNumber: pos,
          title: title,
          artist: (raw['artistName'] ?? artistName).toString().trim(),
          durationMs: (raw['trackTimeMillis'] as num?)?.round() ?? 0,
          isExplicit:
              (raw['trackExplicitness'] ?? '').toString().toLowerCase() == 'explicit',
        ),
      );
    }
    return out;
  }

  // ==================== HELPERS ====================

  static RemoteTrack _buildRestoredAlbumTrack({
    required String albumId,
    required String albumTitle,
    required String albumArtist,
    required String? albumCover,
    required AlbumArchiveTrack archiveTrack,
    required int fallbackOrder,
  }) {
    final cleanTitle = NoCensureMatcher.stripCensoredMarkers(archiveTrack.title);
    final artist = archiveTrack.artist.trim().isNotEmpty
        ? archiveTrack.artist.trim()
        : albumArtist.trim();
    final pos = archiveTrack.trackNumber > 0 ? archiveTrack.trackNumber : fallbackOrder;
    final keyHash =
        _normalizeTrackKey(cleanTitle).hashCode.toUnsigned(32).toRadixString(36);
    return RemoteTrack(
      id: 'nc_alb_${albumId}_${pos}_$keyHash',
      title: cleanTitle,
      artist: artist,
      album: albumTitle,
      durationMs: archiveTrack.durationMs,
      artworkUrl: albumCover,
      sourceId: 'yt_dlp_yt',
      pageUrl: 'scsearch1:$artist - $cleanTitle',
      isRestoredTrack: true,
    );
  }

  static String _buildUncensoredAlbumTrackPageUrl(String artist, String title) {
    final v = NoCensureMatcher.buildUncensoredQueries(artist: artist, title: title);
    return v.isNotEmpty ? 'scsearch1:${v.first}' : 'ytsearch1:$artist - $title';
  }

  static String _cleanAlbumSearchTitle(String raw) {
    final stripped = NoCensureMatcher.stripCensoredMarkers(raw)
        .replaceAll(
          RegExp(
            r'\s*[\(\[][^\)\]]*(deluxe|expanded|special|collector|anniversary|remaster\w*|explicit|bonus\s+track|edition|version)[^\)\]]*[\)\]]',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(r'\s*[-–—]\s*(ep|single|lp)\s*$', caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return stripped.isEmpty ? raw.trim() : stripped;
  }

  static Map<String, dynamic>? _decodeJsonMap(dynamic raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) return decoded;
      } catch (_) {}
    }
    return null;
  }

  static String _escapeLucene(String raw) => raw
      .replaceAll(RegExp(r'[\+\-&\|!\(\)\{\}\[\]\^"~\*\?:\\/]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static String _normalizeTrackKey(String raw) {
    return NoCensureMatcher.stripCensoredMarkers(raw)
        .toLowerCase()
        .replaceAll('ё', 'е')
        .replaceAll(
          RegExp(
            r'\s*[\(\[][^\)\]]*(feat\.?|ft\.?|explicit|uncensored|bonus|deluxe|remaster\w*|album version|single version|skit|interlude|intro|outro)[^\)\]]*[\)\]]',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(RegExp(r'\s*[\(\[][^\)\]]*[\)\]]'), ' ')
        .replaceAll(RegExp(r'\b(feat\.?|ft\.?|prod\.?)\b.*$', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _toLatinSimple(String raw) {
    const map = {
      'а': 'a', 'б': 'b', 'в': 'v', 'г': 'g', 'д': 'd', 'е': 'e', 'ё': 'e',
      'ж': 'zh', 'з': 'z', 'и': 'i', 'й': 'y', 'к': 'k', 'л': 'l', 'м': 'm',
      'н': 'n', 'о': 'o', 'п': 'p', 'р': 'r', 'с': 's', 'т': 't', 'у': 'u',
      'ф': 'f', 'х': 'h', 'ц': 'ts', 'ч': 'ch', 'ш': 'sh', 'щ': 'sch',
      'ъ': '', 'ы': 'y', 'ь': '', 'э': 'e', 'ю': 'yu', 'я': 'ya',
    };
    final b = StringBuffer();
    for (final ch in raw.toLowerCase().split('')) {
      b.write(map[ch] ?? ch);
    }
    return b.toString();
  }

  static bool _trackKeysMatch(String a, String b) {
    if (a.isEmpty || b.isEmpty) return false;
    if (a == b) return true;
    final al = _toLatinSimple(a);
    final bl = _toLatinSimple(b);
    if (al.isNotEmpty && al == bl) return true;
    final ac = al.replaceAll(' ', '');
    final bc = bl.replaceAll(' ', '');
    if (ac.length >= 4 && ac == bc) return true;
    final at = al.split(' ').where((t) => t.isNotEmpty).toSet();
    final bt = bl.split(' ').where((t) => t.isNotEmpty).toSet();
    if (at.length >= 2 && bt.length >= 2) {
      final inter = at.intersection(bt).length;
      final minLen = at.length < bt.length ? at.length : bt.length;
      if (inter / minLen >= 0.8 && (at.length - bt.length).abs() <= 1) return true;
    }
    return false;
  }

  static bool _albumKeysMatch(String a, String b) {
    if (_trackKeysMatch(a, b)) return true;
    final al = _toLatinSimple(a).replaceAll(' ', '');
    final bl = _toLatinSimple(b).replaceAll(' ', '');
    return al.length >= 4 && bl.length >= 4 && al == bl;
  }

  static bool _matchesAnyTrackKey(String title, List<String> keys) {
    final k = _normalizeTrackKey(title);
    return keys.any((x) => _trackKeysMatch(k, x));
  }

  static int _findMatchingResultIndex(String title, List<String> resultKeys) {
    final k = _normalizeTrackKey(title);
    for (var i = 0; i < resultKeys.length; i++) {
      if (_trackKeysMatch(k, resultKeys[i])) return i;
    }
    return -1;
  }

  static bool _albumTitlesMatch(String a, String b) {
    final na = _normalizeTrackKey(a);
    final nb = _normalizeTrackKey(b);
    if (na.isEmpty || nb.isEmpty) return false;
    if (_trackKeysMatch(na, nb)) return true;
    final al = _toLatinSimple(na);
    final bl = _toLatinSimple(nb);
    return al.length >= 4 && bl.length >= 4 && (al.contains(bl) || bl.contains(al));
  }

  static bool _artistNamesMatch(String a, String b) {
    final na = _normalizeTrackKey(a);
    final nb = _normalizeTrackKey(b);
    if (na.isEmpty || nb.isEmpty) return false;
    if (_trackKeysMatch(na, nb)) return true;
    final al = _toLatinSimple(na);
    final bl = _toLatinSimple(nb);
    if (al.isNotEmpty && al == bl) return true;
    final minLen = al.length < bl.length ? al.length : bl.length;
    final maxLen = al.length > bl.length ? al.length : bl.length;
    return minLen >= 4 &&
        maxLen > 0 &&
        (minLen / maxLen) >= 0.68 &&
        (al.contains(bl) || bl.contains(al));
  }

  RemoteTrack _mapDeezerTrack(Map<String, dynamic> raw) {
    final artist = (raw['artist']?['name'] ?? 'Unknown').toString().trim();
    final title = (raw['title'] ?? 'Untitled').toString().trim();
    final album = raw['album']?['title']?.toString();
    final cover = (raw['album']?['cover_xl'] ??
            raw['album']?['cover_big'] ??
            raw['album']?['cover_medium'])
        ?.toString();
    final durationSec = (raw['duration'] as num?)?.round() ?? 0;
    return RemoteTrack(
      id: 'dz_${raw['id']}',
      title: title,
      artist: artist,
      album: album,
      durationMs: durationSec * 1000,
      artworkUrl: cover,
      sourceId: 'yt_dlp_yt',
      pageUrl: 'ytsearch1:$artist - $title audio',
    );
  }

  void dispose() => _dio.close(force: true);
}

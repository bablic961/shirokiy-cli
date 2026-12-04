import 'package:dio/dio.dart';

class LyricLine {
  const LyricLine({required this.timestampMs, required this.text});

  final int timestampMs;
  final String text;
}

class LyricsResult {
  const LyricsResult({
    this.syncedLines = const [],
    this.plainLyrics,
    this.source = 'lrclib.net',
  });

  final List<LyricLine> syncedLines;
  final String? plainLyrics;
  final String source;

  bool get hasSynced => syncedLines.isNotEmpty;
  bool get hasAny =>
      syncedLines.isNotEmpty ||
      (plainLyrics != null && plainLyrics!.trim().isNotEmpty);
}

class LyricsService {
  LyricsService({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 5),
                receiveTimeout: const Duration(seconds: 7),
                headers: const {
                  'User-Agent': 'ShirokiyPlayer/1.0 (https://github.com/shirokiy)',
                },
              ),
            );

  final Dio _dio;
  final Map<String, LyricsResult> _cache = {};
  static final _lrcLineRegex = RegExp(r'\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]');

  Future<LyricsResult> fetchLyrics({
    required String artist,
    required String title,
    int? durationMs,
    bool forceRefresh = false,
  }) async {
    final cleanArtist = _sanitize(artist);
    final cleanTitle = _sanitize(title);
    final cacheKey = '${cleanArtist.toLowerCase()}|${cleanTitle.toLowerCase()}';
    if (!forceRefresh && _cache.containsKey(cacheKey)) {
      return _cache[cacheKey]!;
    }
    if (cleanTitle.isEmpty) return const LyricsResult();

    final exact = await _fetchExact(
      artist: cleanArtist,
      title: cleanTitle,
      durationSec:
          durationMs != null && durationMs > 0 ? (durationMs / 1000).round() : null,
    );
    if (exact != null && exact.hasAny) {
      _cache[cacheKey] = exact;
      return exact;
    }

    final searched = await _fetchSearch(
      query: cleanArtist.isNotEmpty ? '$cleanArtist $cleanTitle' : cleanTitle,
      targetTitle: cleanTitle,
    );
    final result = searched ?? const LyricsResult();
    _cache[cacheKey] = result;
    return result;
  }

  Future<LyricsResult?> _fetchExact({
    required String artist,
    required String title,
    int? durationSec,
  }) async {
    if (artist.isEmpty) return null;
    try {
      final resp = await _dio.get<dynamic>(
        'https://lrclib.net/api/get',
        queryParameters: {
          'artist_name': artist,
          'track_name': title,
          if (durationSec != null && durationSec > 10) 'duration': durationSec,
        },
        options: Options(validateStatus: (s) => s != null && s < 500),
      );
      if (resp.statusCode == 200 && resp.data is Map) {
        return _parsePayload(resp.data as Map);
      }
    } catch (_) {}
    return null;
  }

  Future<LyricsResult?> _fetchSearch({
    required String query,
    required String targetTitle,
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        'https://lrclib.net/api/search',
        queryParameters: {'q': query},
        options: Options(validateStatus: (s) => s != null && s < 500),
      );
      if (resp.statusCode != 200 || resp.data is! List) return null;
      final items = (resp.data as List).whereType<Map>().toList();
      if (items.isEmpty) return null;

      final titleLower = targetTitle.toLowerCase();
      Map? bestSynced;
      Map? bestPlain;
      for (final item in items) {
        final name = (item['trackName'] ?? '').toString().toLowerCase();
        final hasSynced =
            (item['syncedLyrics'] ?? '').toString().trim().isNotEmpty;
        final hasPlain =
            (item['plainLyrics'] ?? '').toString().trim().isNotEmpty;
        final exactMatch = name == titleLower || name.contains(titleLower);
        if (hasSynced) {
          if (exactMatch) {
            bestSynced = item;
            break;
          }
          bestSynced ??= item;
        } else if (hasPlain) {
          bestPlain ??= item;
        }
      }

      final picked = bestSynced ?? bestPlain;
      if (picked == null) return null;
      return _parsePayload(picked);
    } catch (_) {
      return null;
    }
  }

  LyricsResult _parsePayload(Map data) {
    final syncedRaw = (data['syncedLyrics'] ?? '').toString().trim();
    final plainRaw = (data['plainLyrics'] ?? '').toString().trim();
    final parsedLines =
        syncedRaw.isNotEmpty ? parseLrc(syncedRaw) : const <LyricLine>[];
    return LyricsResult(
      syncedLines: parsedLines,
      plainLyrics: plainRaw.isNotEmpty ? plainRaw : null,
    );
  }

  static List<LyricLine> parseLrc(String lrc) {
    final lines = <LyricLine>[];
    for (final rawLine in lrc.split('\n')) {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) continue;
      final matches = _lrcLineRegex.allMatches(trimmed).toList();
      if (matches.isEmpty) continue;
      final lyricText = trimmed.replaceAll(_lrcLineRegex, '').trim();
      if (lyricText.isEmpty) continue;

      for (final m in matches) {
        final min = int.tryParse(m.group(1) ?? '') ?? 0;
        final sec = int.tryParse(m.group(2) ?? '') ?? 0;
        final fracRaw = m.group(3) ?? '0';
        final fracMs = switch (fracRaw.length) {
          1 => (int.tryParse(fracRaw) ?? 0) * 100,
          2 => (int.tryParse(fracRaw) ?? 0) * 10,
          _ => int.tryParse(fracRaw.substring(0, 3)) ?? 0,
        };
        final ts = (min * 60 + sec) * 1000 + fracMs;
        lines.add(LyricLine(timestampMs: ts, text: lyricText));
      }
    }
    lines.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    return lines;
  }

  static String _sanitize(String raw) {
    return raw
        .replaceAll(
          RegExp(
            r'\s*[\(\[]\s*(official|audio|video|remaster(ed)?|feat\.?.*?|ft\.?.*?|explicit|live|lyrics?)\s*[\)\]]',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}

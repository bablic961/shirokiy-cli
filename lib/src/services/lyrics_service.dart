import 'package:dio/dio.dart';

class LyricWord {
  const LyricWord({
    required this.startMs,
    this.endMs,
    required this.text,
  });

  final int startMs;
  final int? endMs;
  final String text;
}

class LyricLine {
  const LyricLine({
    required this.timestampMs,
    required this.text,
    this.endTimestampMs,
    this.words = const [],
  });

  final int timestampMs;
  final String text;
  final int? endTimestampMs;
  final List<LyricWord> words;

  bool get hasWordTimestamps => words.isNotEmpty;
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
  static final _wordTagRegex = RegExp(r'<(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?>');
  static final _offsetTagRegex = RegExp(
    r'^\[offset\s*:\s*([+-]?\d+)\s*\]$',
    caseSensitive: false,
  );

  String _cacheKey(String artist, String title) {
    final cleanArtist = _sanitize(artist);
    final cleanTitle = _sanitize(title);
    return '${cleanArtist.toLowerCase()}|${cleanTitle.toLowerCase()}';
  }

  LyricsResult? getCached({
    required String artist,
    required String title,
  }) {
    return _cache[_cacheKey(artist, title)];
  }

  void seedCacheForTest({
    required String artist,
    required String title,
    required LyricsResult result,
  }) {
    _cache[_cacheKey(artist, title)] = result;
  }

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

  static int _parseTimestampMs(Match m) {
    final min = int.tryParse(m.group(1) ?? '') ?? 0;
    final sec = int.tryParse(m.group(2) ?? '') ?? 0;
    final fracRaw = m.group(3) ?? '0';
    final fracMs = switch (fracRaw.length) {
      1 => (int.tryParse(fracRaw) ?? 0) * 100,
      2 => (int.tryParse(fracRaw) ?? 0) * 10,
      _ => int.tryParse(fracRaw.substring(0, 3)) ?? 0,
    };
    return (min * 60 + sec) * 1000 + fracMs;
  }

  static List<LyricLine> parseLrc(String lrc) {
    final rawLines = lrc.split(RegExp(r'\r?\n'));
    var offsetMs = 0;

    // First pass: capture [offset:+/-N] metadata if present anywhere in header/file.
    for (final rawLine in rawLines) {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) continue;
      final om = _offsetTagRegex.firstMatch(trimmed);
      if (om != null) {
        offsetMs = int.tryParse(om.group(1) ?? '') ?? 0;
      }
    }

    final events = <({
      int ts,
      bool isGap,
      String text,
      int? explicitEndMs,
      List<LyricWord> words,
      int order,
    })>[];
    var order = 0;

    for (final rawLine in rawLines) {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) continue;
      if (_offsetTagRegex.hasMatch(trimmed)) continue;

      final matches = _lrcLineRegex.allMatches(trimmed).toList();
      if (matches.isEmpty) continue;

      final bodyRaw = trimmed.replaceAll(_lrcLineRegex, '');
      final cleanText = bodyRaw.replaceAll(_wordTagRegex, '').trim();

      if (cleanText.isEmpty) {
        for (final m in matches) {
          final ts = (_parseTimestampMs(m) + offsetMs).clamp(0, 1 << 30);
          events.add((
            ts: ts,
            isGap: true,
            text: '',
            explicitEndMs: null,
            words: const [],
            order: order++,
          ));
        }
        continue;
      }

      final wordMatches = _wordTagRegex.allMatches(bodyRaw).toList();
      final firstLineTs =
          (_parseTimestampMs(matches.first) + offsetMs).clamp(0, 1 << 30);

      List<LyricWord> parsedWords = const [];
      int? trailingEndMs;
      if (wordMatches.isNotEmpty) {
        final rawWords = <({int startMs, int? endMs, String text})>[];
        final leadingSlice = bodyRaw.substring(0, wordMatches.first.start).trim();
        if (leadingSlice.isNotEmpty) {
          final firstTagTs =
              (_parseTimestampMs(wordMatches.first) + offsetMs).clamp(0, 1 << 30);
          rawWords.add((
            startMs: firstLineTs,
            endMs: firstTagTs >= firstLineTs ? firstTagTs : null,
            text: leadingSlice,
          ));
        }

        for (var i = 0; i < wordMatches.length; i++) {
          final wm = wordMatches[i];
          final startMs = (_parseTimestampMs(wm) + offsetMs).clamp(0, 1 << 30);
          final sliceEnd =
              i + 1 < wordMatches.length ? wordMatches[i + 1].start : bodyRaw.length;
          final tokenText = bodyRaw.substring(wm.end, sliceEnd).trim();
          final nextTs = i + 1 < wordMatches.length
              ? (_parseTimestampMs(wordMatches[i + 1]) + offsetMs).clamp(0, 1 << 30)
              : null;

          if (tokenText.isEmpty) {
            if (rawWords.isNotEmpty && rawWords.last.endMs == null) {
              final prev = rawWords.removeLast();
              rawWords.add((
                startMs: prev.startMs,
                endMs: startMs >= prev.startMs ? startMs : null,
                text: prev.text,
              ));
            }
            if (i == wordMatches.length - 1) {
              trailingEndMs = startMs;
            }
            continue;
          }

          rawWords.add((
            startMs: startMs,
            endMs: nextTs != null && nextTs >= startMs ? nextTs : null,
            text: tokenText,
          ));
        }

        parsedWords = rawWords
            .map(
              (w) => LyricWord(
                startMs: w.startMs,
                endMs: w.endMs,
                text: w.text,
              ),
            )
            .toList(growable: false);
      }

      for (final m in matches) {
        final ts = (_parseTimestampMs(m) + offsetMs).clamp(0, 1 << 30);
        final delta = ts - firstLineTs;
        final shiftedWords = delta == 0 || parsedWords.isEmpty
            ? parsedWords
            : parsedWords
                .map(
                  (w) => LyricWord(
                    startMs: (w.startMs + delta).clamp(0, 1 << 30),
                    endMs: w.endMs != null
                        ? (w.endMs! + delta).clamp(0, 1 << 30)
                        : null,
                    text: w.text,
                  ),
                )
                .toList(growable: false);
        final shiftedEnd = trailingEndMs != null
            ? (trailingEndMs + delta).clamp(0, 1 << 30)
            : null;
        events.add((
          ts: ts,
          isGap: false,
          text: cleanText,
          explicitEndMs: shiftedEnd,
          words: shiftedWords,
          order: order++,
        ));
      }
    }

    events.sort((a, b) {
      final cmp = a.ts.compareTo(b.ts);
      if (cmp != 0) return cmp;
      if (a.isGap != b.isGap) return a.isGap ? 1 : -1;
      return a.order.compareTo(b.order);
    });

    final lines = <LyricLine>[];
    for (final ev in events) {
      if (ev.isGap) {
        if (lines.isNotEmpty &&
            lines.last.endTimestampMs == null &&
            ev.ts >= lines.last.timestampMs) {
          final prev = lines.removeLast();
          lines.add(
            LyricLine(
              timestampMs: prev.timestampMs,
              text: prev.text,
              endTimestampMs: ev.ts,
              words: prev.words,
            ),
          );
        }
        continue;
      }
      lines.add(
        LyricLine(
          timestampMs: ev.ts,
          text: ev.text,
          endTimestampMs: ev.explicitEndMs,
          words: ev.words,
        ),
      );
    }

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

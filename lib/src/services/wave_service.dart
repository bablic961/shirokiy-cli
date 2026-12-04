import 'dart:math';

import 'package:dio/dio.dart';

import '../core/models.dart';
import '../db/library_db.dart';

class WaveFeedResult {
  const WaveFeedResult({
    required this.tracks,
    required this.similarArtists,
    required this.albums,
    this.isOfflineFallback = false,
  });

  final List<RemoteTrack> tracks;
  final List<RemoteArtist> similarArtists;
  final List<RemoteAlbum> albums;
  final bool isOfflineFallback;
}

class _ScoredArtist {
  _ScoredArtist(this.artist);
  final RemoteArtist artist;
  double score = 0;
  int overlapCount = 0;
  String primarySeedName = '';
}

class _ScoredTrack {
  _ScoredTrack({
    required this.track,
    required this.score,
    required this.reason,
    required this.isFamiliar,
  });

  final RemoteTrack track;
  final double score;
  final String reason;
  final bool isFamiliar;
}

/// Complete port of Shirokiy Player's "Моя волна" personalized mix & taste
/// graph engine for `shirokiy_cli`.
class WaveService {
  WaveService({required LibraryDb db, Dio? dio})
      : _db = db,
        _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 12),
              ),
            );

  final LibraryDb _db;
  final Dio _dio;
  final _random = Random();

  static final _junkTitlePattern = RegExp(
    r'\bkaraoke\b|\btribute\b|\b8[- ]?bit\b|\blullaby\b|\bringtone\b|\bslowed\s*\+\s*reverb\b|\bnightcore\b|\bsped up\b|\bminus\b|\bминус\b|\bкараоке\b|\bskit\b|\bскит\b|\binterlude\b',
    caseSensitive: false,
  );
  static final _numericPlaceholderTitle = RegExp(r'^[\d_\-\s]+$');
  static final _chillHintPattern = RegExp(
    r'\b(acoustic|акустик|unplugged|piano|ambient|chill|lofi|lo-fi|ballad|slow|ночь|тишин|сон|дождь|осень|колыбельн|лирик)\b',
    caseSensitive: false,
  );
  static final _energeticHintPattern = RegExp(
    r'\b(remix|club|punk|rock|metal|rave|dance|bass|party|live|бой|огонь|бунт|скорость|рейв|слэм|бас|рок)\b',
    caseSensitive: false,
  );
  static const _artistSearchAliases = <String, List<String>>{
    'полматери': ['плм'],
    'плм': ['полматери'],
    'киш': ['король и шут'],
    'король и шут': ['киш'],
    'ксб музик': ['ksb muzic'],
    'нойз мс': ['noize mc'],
    'ноиз мс': ['noize mc'],
    'монеточка': ['monetochka'],
    'пошлая молли': ['poshlaya molly'],
    'валентин стрыкало': ['valentin strykalo'],
    'папин олимпос': ['papin olympos'],
    'порнофильмы': ['pornofilmy'],
    'земфира': ['zemfira'],
  };

  Future<WaveFeedResult> buildFeed({WaveMood mood = WaveMood.balanced}) async {
    final ownedTracks = _db.getAllTracks();
    final recentPlays = _db.getRecentlyPlayed(limit: 40);
    final favoriteIds = _db.loadFavoriteIds();
    final dislikedKeys = _db.loadDislikedTrackKeys();
    final dislikedArtists = _db.loadDislikedArtists();

    final ownedKeySet = {
      for (final t in ownedTracks) normalizedTrackKey(t.artist, t.title),
    };

    final rankedTaste = _computeWeightedTasteArtists(
      libraryTracks: ownedTracks,
      recentPlays: recentPlays,
      favoriteIds: favoriteIds,
      dislikedArtistCounts: dislikedArtists,
    );

    if (rankedTaste.isEmpty) {
      final chart = await _buildChartFeed(
        mood: mood,
        dislikedKeys: dislikedKeys,
      );
      if (chart.tracks.isNotEmpty) return chart;
      return _buildOfflineFallback(
        ownedTracks: ownedTracks,
        favoriteIds: favoriteIds,
        dislikedKeys: dislikedKeys,
        mood: mood,
      );
    }

    final cyrillicRatio = _cyrillicShare(ownedTracks);
    final selectedSeeds = _sampleDiverseSeeds(rankedTaste, coreCount: 3, totalCount: 8);
    final seedWeightByLower = {
      for (final e in selectedSeeds) e.key.toLowerCase(): e.value,
    };

    final resolved = await Future.wait(
      selectedSeeds.map((e) => _findBestArtist(e.key)),
    );
    final seedArtists = <RemoteArtist>[];
    final seenSeedIds = <String>{};
    for (final a in resolved.whereType<RemoteArtist>()) {
      if (seenSeedIds.add(a.id)) seedArtists.add(a);
    }

    if (seedArtists.isEmpty) {
      final chart = await _buildChartFeed(
        mood: mood,
        dislikedKeys: dislikedKeys,
      );
      if (chart.tracks.isNotEmpty) return chart;
      return _buildOfflineFallback(
        ownedTracks: ownedTracks,
        favoriteIds: favoriteIds,
        dislikedKeys: dislikedKeys,
        mood: mood,
      );
    }

    final seedIds = seedArtists.map((a) => a.id).toSet();
    final seedCanon = seedArtists.map((a) => canonicalArtist(a.name)).toSet();
    final relatedMap = <String, _ScoredArtist>{};
    final waveMap = <String, _ScoredTrack>{};
    final albumMap = <String, RemoteAlbum>{};

    void addCandidate(
      RemoteTrack track, {
      required double baseScore,
      required String reason,
      required bool isFamiliar,
    }) {
      if (_isJunkTrack(track)) return;
      final tKey = normalizedTrackKey(track.artist, track.title);
      if (dislikedKeys.contains(tKey)) return;
      final artCanon = canonicalArtist(track.artist);
      final artDislikes = dislikedArtists[artCanon] ?? 0;
      if (artDislikes >= 3) return;

      final adj = _applyMoodScore(
        track: track,
        baseScore: baseScore - artDislikes * 18.0,
        isFamiliar: isFamiliar,
        mood: mood,
      );
      if (adj <= 0) return;

      final prev = waveMap[tKey];
      if (prev == null || adj > prev.score) {
        waveMap[tKey] = _ScoredTrack(
          track: track,
          score: adj,
          reason: reason,
          isFamiliar: isFamiliar,
        );
      }
    }

    await Future.wait([
      for (final seed in seedArtists) ...[
        () async {
          final seedWeight = seedWeightByLower[seed.name.toLowerCase()] ?? 5.0;
          final list = await _fetchRelatedArtists(seed.id, limit: 15);
          for (var rank = 0; rank < list.length; rank++) {
            final art = list[rank];
            if (seedIds.contains(art.id)) continue;
            final c = canonicalArtist(art.name);
            if (seedCanon.contains(c) || (dislikedArtists[c] ?? 0) >= 2) continue;
            final entry = relatedMap.putIfAbsent(art.id, () => _ScoredArtist(art));
            entry.overlapCount++;
            if (entry.primarySeedName.isEmpty) entry.primarySeedName = seed.name;
            entry.score += 28.0 +
                (seedWeight.clamp(1.0, 20.0) * 1.6) +
                (15 - rank) * 1.4 +
                (art.fanCount > 0 ? log(art.fanCount + 10) * 2.2 : 0.0) +
                ((cyrillicRatio >= 0.35 && _hasCyrillic(art.name)) ? 6.0 : 0.0);
          }
        }(),
        () async {
          final radio = await _fetchArtistRadio(seed.id, limit: 18);
          for (var i = 0; i < radio.length; i++) {
            final t = radio[i];
            final owned = ownedKeySet.contains(normalizedTrackKey(t.artist, t.title));
            final same = canonicalArtist(t.artist) == canonicalArtist(seed.name);
            addCandidate(
              t,
              baseScore: (same ? 56.0 : 76.0) + (18 - i) * 0.7 + _random.nextDouble() * 6.0,
              reason: same ? 'Из репертуара ${seed.name}' : 'Радио ${seed.name}',
              isFamiliar: owned,
            );
          }
        }(),
        () async {
          final top = await _fetchArtistTop(seed.id, limit: 8);
          for (var i = 0; i < top.length; i++) {
            final t = top[i];
            final owned = ownedKeySet.contains(normalizedTrackKey(t.artist, t.title));
            addCandidate(
              t,
              baseScore: (owned ? 52.0 : 66.0) + (8 - i) * 1.0 + _random.nextDouble() * 5.0,
              reason: owned ? 'Любимый исполнитель' : 'Ещё у ${seed.name}',
              isFamiliar: owned,
            );
          }
        }(),
        () async {
          final albs = await _fetchArtistAlbums(seed.id, seed.name, limit: 3);
          for (final a in albs) {
            albumMap.putIfAbsent(a.id, () => a);
          }
        }(),
      ],
    ]);

    final scoredRel = relatedMap.values.toList()
      ..sort((a, b) {
        final oc = b.overlapCount.compareTo(a.overlapCount);
        if (oc != 0 && (a.overlapCount >= 2 || b.overlapCount >= 2)) return oc;
        return b.score.compareTo(a.score);
      });

    final topRel = <_ScoredArtist>[];
    if (scoredRel.length <= 8) {
      topRel.addAll(scoredRel);
    } else {
      topRel.addAll(scoredRel.take(4));
      final middle = scoredRel.skip(4).take(12).toList()..shuffle(_random);
      topRel.addAll(middle.take(4));
    }

    await Future.wait([
      for (var idx = 0; idx < topRel.length; idx++) ...[
        () async {
          final rel = topRel[idx];
          final top = await _fetchArtistTop(rel.artist.id, limit: 7);
          final reason = rel.primarySeedName.isNotEmpty
              ? 'Похоже на ${rel.primarySeedName}'
              : 'По вашему вкусу';
          for (var i = 0; i < top.length; i++) {
            final t = top[i];
            final owned = ownedKeySet.contains(normalizedTrackKey(t.artist, t.title));
            addCandidate(
              t,
              baseScore: 72.0 +
                  (rel.overlapCount - 1) * 16.0 +
                  (7 - i) * 1.1 +
                  _random.nextDouble() * 6.0,
              reason: reason,
              isFamiliar: owned,
            );
          }
        }(),
        if (idx < 4)
          () async {
            final rel = topRel[idx];
            final radio = await _fetchArtistRadio(rel.artist.id, limit: 10);
            final reason = rel.primarySeedName.isNotEmpty
                ? 'Волна от ${rel.primarySeedName}'
                : 'Открытие по вкусу';
            for (var i = 0; i < radio.length; i++) {
              final t = radio[i];
              final owned = ownedKeySet.contains(normalizedTrackKey(t.artist, t.title));
              addCandidate(
                t,
                baseScore: 68.0 +
                    (rel.overlapCount - 1) * 10.0 +
                    (10 - i) * 0.6 +
                    _random.nextDouble() * 6.0,
                reason: reason,
                isFamiliar: owned,
              );
            }
          }(),
        if (idx < 6)
          () async {
            final rel = topRel[idx];
            final albs = await _fetchArtistAlbums(rel.artist.id, rel.artist.name, limit: 2);
            for (final a in albs) {
              albumMap.putIfAbsent(a.id, () => a);
            }
          }(),
      ],
    ]);

    if (mood == WaveMood.familiar || mood == WaveMood.balanced) {
      final familiarPool = ownedTracks
          .where((t) =>
              t.durationMs >= 60000 &&
              t.durationMs <= 600000 &&
              !dislikedKeys.contains(normalizedTrackKey(t.artist, t.title)))
          .toList()
        ..shuffle(_random);
      familiarPool.sort((a, b) {
        final af = favoriteIds.contains(a.id) ? 1 : 0;
        final bf = favoriteIds.contains(b.id) ? 1 : 0;
        return bf.compareTo(af);
      });
      final limit = mood == WaveMood.familiar ? 26 : 12;
      for (final local in familiarPool.take(limit)) {
        final isFav = favoriteIds.contains(local.id);
        addCandidate(
          RemoteTrack(
            id: local.id,
            title: local.title,
            artist: local.artist,
            album: local.album,
            durationMs: local.durationMs,
            artworkUrl: local.artworkPath,
            sourceId: 'yt_dlp_yt',
            pageUrl: local.sourceUrl ?? 'ytsearch1:${local.artist} - ${local.title}',
          ),
          baseScore: (mood == WaveMood.familiar ? 92.0 : 68.0) +
              (isFav ? 14.0 : 0.0) +
              _random.nextDouble() * 8.0,
          reason: isFav ? 'Из ваших любимых' : 'Из вашей библиотеки',
          isFamiliar: true,
        );
      }
    }

    final sequenced = _sequenceWaveTracks(
      waveMap.values.toList(),
      mood: mood,
      targetCount: 40,
      minArtistGap: 5,
      maxPerArtist: mood == WaveMood.familiar ? 4 : 3,
    );

    if (sequenced.isEmpty) {
      return _buildOfflineFallback(
        ownedTracks: ownedTracks,
        favoriteIds: favoriteIds,
        dislikedKeys: dislikedKeys,
        mood: mood,
      );
    }

    final tracksWithReason = sequenced
        .map(
          (e) => RemoteTrack(
            id: e.track.id,
            title: e.track.title,
            artist: e.track.artist,
            album: e.track.album,
            durationMs: e.track.durationMs,
            artworkUrl: e.track.artworkUrl,
            sourceId: e.track.sourceId,
            pageUrl: e.track.pageUrl,
            waveReason: e.reason,
          ),
        )
        .toList();

    return WaveFeedResult(
      tracks: tracksWithReason,
      similarArtists: topRel.map((e) => e.artist).take(12).toList(),
      albums: albumMap.values.take(15).toList(),
    );
  }

  void dislikeTrack(String artist, String title) {
    final tKey = normalizedTrackKey(artist, title);
    final keys = _db.loadDislikedTrackKeys()..add(tKey);
    _db.saveDislikedTrackKeys(keys);

    final artCanon = canonicalArtist(splitArtistNames(artist).firstOrNull ?? artist);
    if (artCanon.isNotEmpty) {
      final counts = _db.loadDislikedArtists();
      counts[artCanon] = (counts[artCanon] ?? 0) + 1;
      _db.saveDislikedArtists(counts);
    }
  }

  List<MapEntry<String, double>> _computeWeightedTasteArtists({
    required List<Track> libraryTracks,
    required List<Track> recentPlays,
    required Set<String> favoriteIds,
    required Map<String, int> dislikedArtistCounts,
  }) {
    final scores = <String, double>{};
    final displayNames = <String, String>{};

    void addScore(String rawArtist, double weight) {
      for (final name in splitArtistNames(rawArtist)) {
        final canon = canonicalArtist(name);
        if (canon.isEmpty) continue;
        displayNames.putIfAbsent(canon, () => name);
        scores[canon] = (scores[canon] ?? 0.0) + weight;
      }
    }

    for (final t in libraryTracks) {
      addScore(t.artist, favoriteIds.contains(t.id) ? 3.5 : 1.0);
    }
    for (var i = 0; i < recentPlays.length; i++) {
      final pTrack = recentPlays[i];
      final decay = (1.0 - (i / 50.0)).clamp(0.25, 1.0);
      addScore(
        pTrack.artist,
        (favoriteIds.contains(pTrack.id) ? 5.0 : 2.8) * decay,
      );
    }
    for (final e in dislikedArtistCounts.entries) {
      final canon = canonicalArtist(e.key);
      if (scores.containsKey(canon)) {
        scores[canon] = scores[canon]! - e.value * 4.5;
      }
    }

    final ranked = scores.entries
        .where((e) => e.value > 0.5 && displayNames.containsKey(e.key))
        .map((e) => MapEntry(displayNames[e.key]!, e.value))
        .toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return ranked;
  }

  Future<WaveFeedResult> _buildChartFeed({
    required WaveMood mood,
    required Set<String> dislikedKeys,
  }) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.deezer.com/chart/0',
        queryParameters: {'limit': 35},
      );
      final rawTracks = (res.data?['tracks']?['data'] as List<dynamic>?) ?? const [];
      final rawArtists = (res.data?['artists']?['data'] as List<dynamic>?) ?? const [];
      final rawAlbums = (res.data?['albums']?['data'] as List<dynamic>?) ?? const [];

      final scored = <_ScoredTrack>[];
      for (final raw in rawTracks.whereType<Map<String, dynamic>>()) {
        final t = _mapDeezerTrack(raw, reason: 'Популярное сейчас');
        if (_isJunkTrack(t)) continue;
        if (dislikedKeys.contains(normalizedTrackKey(t.artist, t.title))) continue;
        scored.add(
          _ScoredTrack(
            track: t,
            score: 50.0 + _random.nextDouble() * 15.0,
            reason: 'Популярное сейчас',
            isFamiliar: false,
          ),
        );
      }

      final sequenced = _sequenceWaveTracks(scored, mood: mood, targetCount: 30);
      return WaveFeedResult(
        tracks: sequenced.map((e) => e.track).toList(),
        similarArtists: rawArtists
            .whereType<Map<String, dynamic>>()
            .map((a) => RemoteArtist(
                  id: a['id'].toString(),
                  name: (a['name'] ?? '').toString(),
                  pictureUrl: (a['picture_big'] ?? a['picture_medium'])?.toString(),
                  sourceId: 'deezer',
                ))
            .take(10)
            .toList(),
        albums: rawAlbums
            .whereType<Map<String, dynamic>>()
            .map((a) => RemoteAlbum(
                  id: a['id'].toString(),
                  title: (a['title'] ?? '').toString(),
                  artistName: (a['artist']?['name'] ?? '').toString(),
                  coverUrl: (a['cover_big'] ?? a['cover_medium'])?.toString(),
                  sourceId: 'deezer',
                ))
            .take(10)
            .toList(),
      );
    } catch (_) {
      return const WaveFeedResult(tracks: [], similarArtists: [], albums: []);
    }
  }

  WaveFeedResult _buildOfflineFallback({
    required List<Track> ownedTracks,
    required Set<String> favoriteIds,
    required Set<String> dislikedKeys,
    required WaveMood mood,
  }) {
    final scored = <_ScoredTrack>[];
    for (final t in ownedTracks) {
      if (dislikedKeys.contains(normalizedTrackKey(t.artist, t.title))) continue;
      final isFav = favoriteIds.contains(t.id);
      scored.add(
        _ScoredTrack(
          track: RemoteTrack(
            id: t.id,
            title: t.title,
            artist: t.artist,
            album: t.album,
            durationMs: t.durationMs,
            artworkUrl: t.artworkPath,
            sourceId: 'yt_dlp_yt',
            pageUrl: t.sourceUrl ?? 'ytsearch1:${t.artist} - ${t.title}',
            waveReason: isFav ? 'Офлайн • Любимое' : 'Офлайн • Библиотека',
          ),
          score: (isFav ? 90.0 : 60.0) + _random.nextDouble() * 12.0,
          reason: isFav ? 'Офлайн • Любимое' : 'Офлайн • Библиотека',
          isFamiliar: true,
        ),
      );
    }
    final seq = _sequenceWaveTracks(scored, mood: mood, targetCount: 40);
    return WaveFeedResult(
      tracks: seq.map((e) => e.track).toList(),
      similarArtists: const [],
      albums: const [],
      isOfflineFallback: true,
    );
  }

  Future<RemoteArtist?> _findBestArtist(String query) async {
    final candidates = <String>[
      query,
      ...(_artistSearchAliases[query.toLowerCase()] ?? const <String>[]),
    ];
    RemoteArtist? best;
    var bestScore = -100.0;
    for (final q in candidates) {
      try {
        final res = await _dio.get<Map<String, dynamic>>(
          'https://api.deezer.com/search/artist',
          queryParameters: {'q': q, 'limit': 6},
        );
        for (final raw in ((res.data?['data'] as List<dynamic>?) ?? const [])
            .whereType<Map<String, dynamic>>()) {
          final cand = RemoteArtist(
            id: raw['id'].toString(),
            name: (raw['name'] ?? '').toString(),
            pictureUrl: (raw['picture_big'] ?? raw['picture_medium'])?.toString(),
            albumCount: (raw['nb_album'] as num?)?.round() ?? 0,
            fanCount: (raw['nb_fan'] as num?)?.round() ?? 0,
            sourceId: 'deezer',
          );
          final s = _scoreArtistMatch(q, cand);
          if (s > bestScore) {
            bestScore = s;
            best = cand;
          }
        }
        if (bestScore >= 85) break;
      } catch (_) {}
    }
    return bestScore > 0 ? best : null;
  }

  Future<List<RemoteArtist>> _fetchRelatedArtists(
    String artistId, {
    int limit = 15,
  }) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.deezer.com/artist/$artistId/related',
        queryParameters: {'limit': limit},
      );
      return ((res.data?['data'] as List<dynamic>?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(
            (r) => RemoteArtist(
              id: r['id'].toString(),
              name: (r['name'] ?? '').toString(),
              pictureUrl: (r['picture_big'] ?? r['picture_medium'])?.toString(),
              albumCount: (r['nb_album'] as num?)?.round() ?? 0,
              fanCount: (r['nb_fan'] as num?)?.round() ?? 0,
              sourceId: 'deezer',
            ),
          )
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<List<RemoteTrack>> _fetchArtistRadio(
    String artistId, {
    int limit = 18,
  }) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.deezer.com/artist/$artistId/radio',
        queryParameters: {'limit': limit},
      );
      return ((res.data?['data'] as List<dynamic>?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(_mapDeezerTrack)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<List<RemoteTrack>> _fetchArtistTop(
    String artistId, {
    int limit = 8,
  }) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.deezer.com/artist/$artistId/top',
        queryParameters: {'limit': limit},
      );
      return ((res.data?['data'] as List<dynamic>?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(_mapDeezerTrack)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<List<RemoteAlbum>> _fetchArtistAlbums(
    String artistId,
    String artistName, {
    int limit = 3,
  }) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.deezer.com/artist/$artistId/albums',
        queryParameters: {'limit': limit},
      );
      return ((res.data?['data'] as List<dynamic>?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(
            (r) => RemoteAlbum(
              id: r['id'].toString(),
              title: (r['title'] ?? 'Untitled').toString(),
              artistName: artistName,
              coverUrl: (r['cover_big'] ?? r['cover_medium'])?.toString(),
              releaseDate: r['release_date']?.toString(),
              recordType: (r['record_type'] ?? 'album').toString(),
              trackCount: (r['nb_tracks'] as num?)?.round() ?? 0,
              sourceId: 'deezer',
            ),
          )
          .toList();
    } catch (_) {
      return const [];
    }
  }

  RemoteTrack _mapDeezerTrack(Map<String, dynamic> raw, {String? reason}) {
    final artist = (raw['artist']?['name'] ?? 'Unknown').toString().trim();
    final title = (raw['title'] ?? 'Untitled').toString().trim();
    return RemoteTrack(
      id: 'dz_${raw['id']}',
      title: title,
      artist: artist,
      album: raw['album']?['title']?.toString(),
      durationMs: ((raw['duration'] as num?)?.round() ?? 0) * 1000,
      artworkUrl: (raw['album']?['cover_big'] ?? raw['album']?['cover_medium'])
          ?.toString(),
      sourceId: 'yt_dlp_yt',
      pageUrl: 'ytsearch1:$artist - $title audio',
      waveReason: reason,
    );
  }

  double _applyMoodScore({
    required RemoteTrack track,
    required double baseScore,
    required bool isFamiliar,
    required WaveMood mood,
  }) {
    final durSec = track.durationMs ~/ 1000;
    final text = '${track.title} ${track.album ?? ''}';
    return switch (mood) {
      WaveMood.balanced => baseScore,
      WaveMood.discovery => isFamiliar ? baseScore - 42.0 : baseScore + 12.0,
      WaveMood.familiar => isFamiliar ? baseScore + 26.0 : baseScore - 8.0,
      WaveMood.energetic => baseScore +
          (durSec >= 110 && durSec <= 250 ? 10.0 : 0.0) +
          (_energeticHintPattern.hasMatch(text) ? 16.0 : 0.0) -
          (_chillHintPattern.hasMatch(text) ? 18.0 : 0.0),
      WaveMood.chill => baseScore +
          (durSec >= 195 && durSec <= 400 ? 10.0 : 0.0) +
          (_chillHintPattern.hasMatch(text) ? 18.0 : 0.0) -
          (_energeticHintPattern.hasMatch(text) ? 14.0 : 0.0),
    };
  }

  List<_ScoredTrack> _sequenceWaveTracks(
    List<_ScoredTrack> candidates, {
    required WaveMood mood,
    int targetCount = 40,
    int minArtistGap = 3,
    int maxPerArtist = 3,
  }) {
    if (candidates.isEmpty) return const [];
    final remaining = candidates.toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    final result = <_ScoredTrack>[];
    final artistCounts = <String, int>{};
    final recentArtists = <String>[];

    final maxFamiliar = switch (mood) {
      WaveMood.discovery => (targetCount * 0.08).round(),
      WaveMood.familiar => (targetCount * 0.72).round(),
      _ => (targetCount * 0.35).round(),
    };
    var familiarPicked = 0;

    while (result.length < targetCount && remaining.isNotEmpty) {
      var pickedIdx = -1;
      var bestEff = double.negativeInfinity;

      for (var pass = 0; pass < 3 && pickedIdx < 0; pass++) {
        bestEff = double.negativeInfinity;
        for (var i = 0; i < remaining.length; i++) {
          final item = remaining[i];
          final art = primaryCanonicalArtist(item.track.artist);
          final used = artistCounts[art] ?? 0;
          if (pass < 2 && used >= maxPerArtist) continue;
          if (pass < 2 && recentArtists.contains(art)) continue;
          if (pass == 0 && item.isFamiliar && familiarPicked >= maxFamiliar) {
            continue;
          }
          if (pass == 2 &&
              recentArtists.isNotEmpty &&
              art == recentArtists.last &&
              remaining.length > 1) {
            continue;
          }
          final eff = item.score - used * 16.0;
          if (eff > bestEff) {
            bestEff = eff;
            pickedIdx = i;
          }
        }
      }
      if (pickedIdx < 0) break;
      final chosen = remaining.removeAt(pickedIdx);
      final art = primaryCanonicalArtist(chosen.track.artist);
      result.add(chosen);
      artistCounts[art] = (artistCounts[art] ?? 0) + 1;
      if (chosen.isFamiliar) familiarPicked++;
      recentArtists.add(art);
      if (recentArtists.length > minArtistGap) recentArtists.removeAt(0);
    }
    return result;
  }

  List<MapEntry<String, double>> _sampleDiverseSeeds(
    List<MapEntry<String, double>> ranked, {
    required int coreCount,
    required int totalCount,
  }) {
    if (ranked.length <= totalCount) return ranked;
    final chosen = <MapEntry<String, double>>[...ranked.take(coreCount)];
    final pool = ranked.skip(coreCount).take(28).toList();
    while (chosen.length < totalCount && pool.isNotEmpty) {
      final totalW = pool.fold<double>(0, (s, e) => s + e.value);
      var pick = _random.nextDouble() * totalW;
      var idx = 0;
      for (var i = 0; i < pool.length; i++) {
        pick -= pool[i].value;
        if (pick <= 0) {
          idx = i;
          break;
        }
      }
      chosen.add(pool.removeAt(idx));
    }
    return chosen;
  }

  double _scoreArtistMatch(String query, RemoteArtist cand) {
    final qc = canonicalArtist(query);
    final cc = canonicalArtist(cand.name);
    if (qc.isEmpty || cc.isEmpty) return 0;
    final ql = _toLatin(qc);
    final cl = _toLatin(cc);
    var nameScore = 0.0;
    if (qc == cc) {
      nameScore = 100;
    } else if (ql.isNotEmpty && ql == cl) {
      nameScore = 92;
    } else if (cc.startsWith(qc) || qc.startsWith(cc)) {
      final mn = min(qc.length, cc.length);
      final mx = max(qc.length, cc.length);
      if (mn >= 3 && mn / mx >= 0.6) nameScore = 76;
    } else if (cl.contains(ql) && ql.length >= 4 && ql.length / cl.length >= 0.65) {
      nameScore = 68;
    }
    if (nameScore == 0) return 0;
    final albBonus = cand.albumCount > 0 ? 18.0 : -35.0;
    final fanBonus = cand.fanCount > 0 ? log(cand.fanCount + 1) * 2.5 : 0.0;
    return nameScore + albBonus + fanBonus;
  }

  static bool _hasCyrillic(String s) => RegExp(r'[а-яА-ЯёЁ]').hasMatch(s);

  double _cyrillicShare(List<Track> tracks) {
    if (tracks.isEmpty) return 0;
    var hit = 0;
    for (final t in tracks.take(80)) {
      if (_hasCyrillic('${t.artist} ${t.title}')) hit++;
    }
    return hit / min(tracks.length, 80);
  }

  bool _isJunkTrack(RemoteTrack track) {
    final t = track.title.trim();
    final a = track.artist.trim();
    if (t.isEmpty || a.isEmpty || a == 'Локальный трек') return true;
    if (_numericPlaceholderTitle.hasMatch(t)) return true;
    if (track.durationMs > 0 &&
        (track.durationMs < 60000 || track.durationMs > 600000)) {
      return true;
    }
    return _junkTitlePattern.hasMatch(t) || _junkTitlePattern.hasMatch(a);
  }

  static List<String> splitArtistNames(String raw) => raw
      .trim()
      .split(RegExp(r'\s*(?:,|;|/|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|×|\s+x\s+|\s+&\s+)\s*',
          caseSensitive: false))
      .map((s) => s.replaceAll(RegExp(r'\s*-\s*topic$', caseSensitive: false), '').trim())
      .where((s) =>
          s.length >= 2 &&
          s.toLowerCase() != 'unknown' &&
          s.toLowerCase() != 'unknown artist' &&
          s.toLowerCase() != 'локальный трек' &&
          s.toLowerCase() != 'неизвестный исполнитель')
      .toList();

  static String canonicalArtist(String raw) => raw
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll(RegExp(r'\s*-\s*topic$', caseSensitive: false), '')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static String primaryCanonicalArtist(String raw) {
    final parts = splitArtistNames(raw);
    return canonicalArtist(parts.isNotEmpty ? parts.first : raw);
  }

  static String normalizedTrackKey(String artist, String title) {
    final art = canonicalArtist(splitArtistNames(artist).firstOrNull ?? artist);
    final baseTitle = title
        .toLowerCase()
        .replaceAll('ё', 'е')
        .replaceAll(RegExp(r'\s*[\(\[][^\)\]]*[\)\]]'), '')
        .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return '$art|$baseTitle';
  }

  static String _toLatin(String input) {
    const map = {
      'а': 'a', 'б': 'b', 'в': 'v', 'г': 'g', 'д': 'd', 'е': 'e', 'ё': 'e',
      'ж': 'zh', 'з': 'z', 'и': 'i', 'й': 'y', 'к': 'k', 'л': 'l', 'м': 'm',
      'н': 'n', 'о': 'o', 'п': 'p', 'р': 'r', 'с': 's', 'т': 't', 'у': 'u',
      'ф': 'f', 'х': 'kh', 'ц': 'ts', 'ч': 'ch', 'ш': 'sh', 'щ': 'shch',
      'ъ': '', 'ы': 'y', 'ь': '', 'э': 'e', 'ю': 'yu', 'я': 'ya',
    };
    final sb = StringBuffer();
    for (final ch in input.toLowerCase().split('')) {
      sb.write(map[ch] ?? ch);
    }
    return sb.toString();
  }

  void dispose() => _dio.close(force: true);
}

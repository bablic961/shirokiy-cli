import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:uuid/uuid.dart';

import '../audio/equalizer_presets.dart';
import '../core/models.dart';

/// Direct SQLite library repository sharing the exact schema and database
/// paths used by Shirokiy Player GUI (`Standard`, `Personal`, or isolated `CLI`).
class LibraryDb {
  LibraryDb({
    required this.profile,
    String? overrideDbPath,
    Uuid? uuid,
  })  : _overrideDbPath = overrideDbPath,
        _uuid = uuid ?? const Uuid();

  final LibraryProfile profile;
  final String? _overrideDbPath;
  final Uuid _uuid;

  Database? _db;
  int _changeVersion = 0;

  /// Monotonically incremented whenever tracks or playlists change in SQLite,
  /// enabling live auto-sync (e.g. PSX 3D CD Shelf on album download/save).
  int get changeVersion => _changeVersion;

  String resolveDbPath() {
    final override = _overrideDbPath;
    if (override != null) return override;
    final appData = Platform.environment['APPDATA'];
    final home = Platform.environment['USERPROFILE'] ?? Directory.current.path;
    final dir = (appData != null && appData.isNotEmpty)
        ? p.join(appData, 'com.example', 'auralis_player')
        : p.join(home, '.shirokiy_player');
    return p.join(dir, profile.dbFileName);
  }

  static String resolveMusicDir() {
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        Directory.current.path;
    return p.join(home, 'Documents', 'AuralisMusic');
  }

  static String resolveArtworkDir() {
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        Directory.current.path;
    return p.join(home, 'Documents', 'AuralisArtworks');
  }

  Database get db {
    if (_db != null) return _db!;
    final dbPath = resolveDbPath();
    if (dbPath != ':memory:') {
      Directory(p.dirname(dbPath)).createSync(recursive: true);
    }
    final opened = dbPath == ':memory:' ? sqlite3.openInMemory() : sqlite3.open(dbPath);
    opened.execute('PRAGMA foreign_keys = ON');
    try {
      opened.execute('PRAGMA busy_timeout = 5000');
      opened.execute('PRAGMA journal_mode = WAL');
      opened.execute('PRAGMA synchronous = NORMAL');
    } catch (_) {}
    _ensureSchema(opened);
    _db = opened;
    return opened;
  }

  void _ensureSchema(Database d) {
    d.execute('''
      CREATE TABLE IF NOT EXISTS tracks (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        artist TEXT NOT NULL,
        album TEXT,
        file_path TEXT NOT NULL UNIQUE,
        artwork_path TEXT,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        bitrate_kbps INTEGER,
        source_url TEXT,
        added_at INTEGER NOT NULL
      )
    ''');
    d.execute('''
      CREATE TABLE IF NOT EXISTS playlists (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        description TEXT,
        artwork_path TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    d.execute('''
      CREATE TABLE IF NOT EXISTS playlist_tracks (
        playlist_id TEXT NOT NULL,
        track_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        added_at INTEGER NOT NULL,
        PRIMARY KEY (playlist_id, track_id),
        FOREIGN KEY (playlist_id) REFERENCES playlists(id) ON DELETE CASCADE,
        FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE CASCADE
      )
    ''');
    d.execute(
      'CREATE INDEX IF NOT EXISTS idx_tracks_search ON tracks(title, artist)',
    );
    d.execute(
      'CREATE INDEX IF NOT EXISTS idx_playlist_tracks_order ON playlist_tracks(playlist_id, position)',
    );
    d.execute('''
      CREATE TABLE IF NOT EXISTS play_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        track_id TEXT NOT NULL,
        title TEXT NOT NULL,
        artist TEXT NOT NULL,
        album TEXT,
        artwork_path TEXT,
        file_path TEXT NOT NULL,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        played_at INTEGER NOT NULL
      )
    ''');
    d.execute('''
      CREATE TABLE IF NOT EXISTS app_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  Track _rowToTrack(Row r) => Track(
        id: r['id'] as String,
        title: r['title'] as String,
        artist: r['artist'] as String,
        album: r['album'] as String?,
        filePath: r['file_path'] as String,
        artworkPath: r['artwork_path'] as String?,
        durationMs: (r['duration_ms'] as int?) ?? 0,
        bitrateKbps: r['bitrate_kbps'] as int?,
        sourceUrl: r['source_url'] as String?,
        addedAt: DateTime.fromMillisecondsSinceEpoch((r['added_at'] as int?) ?? 0),
      );

  List<Track> getAllTracks() {
    final rows = db.select('SELECT * FROM tracks ORDER BY added_at DESC');
    return rows.map(_rowToTrack).toList();
  }

  List<Track> searchTracks(String query) {
    final q = query.trim();
    if (q.isEmpty) return getAllTracks();
    final pat = '%$q%';
    final rows = db.select(
      'SELECT * FROM tracks WHERE title LIKE ? OR artist LIKE ? OR album LIKE ? ORDER BY added_at DESC',
      [pat, pat, pat],
    );
    return rows.map(_rowToTrack).toList();
  }

  void upsertTrack(Track track) {
    db.execute('BEGIN');
    try {
      db.execute(
        'DELETE FROM tracks WHERE file_path = ? AND id != ?',
        [track.filePath, track.id],
      );
      final updated = db.select('SELECT 1 FROM tracks WHERE id = ?', [track.id]);
      if (updated.isNotEmpty) {
        db.execute(
          '''
          UPDATE tracks SET
            title = ?, artist = ?, album = ?, file_path = ?,
            artwork_path = ?, duration_ms = ?, bitrate_kbps = ?,
            source_url = ?, added_at = ?
          WHERE id = ?
          ''',
          [
            track.title,
            track.artist,
            track.album,
            track.filePath,
            track.artworkPath,
            track.durationMs,
            track.bitrateKbps,
            track.sourceUrl,
            track.addedAt.millisecondsSinceEpoch,
            track.id,
          ],
        );
      } else {
        db.execute(
          '''
          INSERT INTO tracks (id, title, artist, album, file_path, artwork_path, duration_ms, bitrate_kbps, source_url, added_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          ''',
          [
            track.id,
            track.title,
            track.artist,
            track.album,
            track.filePath,
            track.artworkPath,
            track.durationMs,
            track.bitrateKbps,
            track.sourceUrl,
            track.addedAt.millisecondsSinceEpoch,
          ],
        );
      }
      db.execute('COMMIT');
      _changeVersion++;
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  }

  void deleteTrack(String id) {
    db.execute('DELETE FROM tracks WHERE id = ?', [id]);
    _changeVersion++;
  }

  List<Playlist> getAllPlaylists() {
    final rows = db.select('''
      SELECT p.*, COUNT(pt.track_id) AS track_count
      FROM playlists p
      LEFT JOIN playlist_tracks pt ON pt.playlist_id = p.id
      GROUP BY p.id
      ORDER BY p.updated_at DESC
    ''');
    return rows
        .map(
          (r) => Playlist(
            id: r['id'] as String,
            name: r['name'] as String,
            description: r['description'] as String?,
            artworkPath: r['artwork_path'] as String?,
            createdAt:
                DateTime.fromMillisecondsSinceEpoch((r['created_at'] as int?) ?? 0),
            updatedAt:
                DateTime.fromMillisecondsSinceEpoch((r['updated_at'] as int?) ?? 0),
            trackCount: (r['track_count'] as int?) ?? 0,
          ),
        )
        .toList();
  }

  Playlist createPlaylist({
    required String name,
    String? description,
    String? artworkPath,
  }) {
    final id = _uuid.v4();
    final now = DateTime.now();
    final desc =
        description?.trim().isEmpty == true ? null : description?.trim();
    final art =
        artworkPath?.trim().isEmpty == true ? null : artworkPath?.trim();
    db.execute(
      '''
      INSERT INTO playlists (id, name, description, artwork_path, created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, ?)
      ''',
      [
        id,
        name.trim(),
        desc,
        art,
        now.millisecondsSinceEpoch,
        now.millisecondsSinceEpoch,
      ],
    );
    _changeVersion++;
    return Playlist(
      id: id,
      name: name.trim(),
      description: desc,
      artworkPath: art,
      createdAt: now,
      updatedAt: now,
    );
  }

  void renamePlaylist(String id, String name) {
    db.execute(
      'UPDATE playlists SET name = ?, updated_at = ? WHERE id = ?',
      [name.trim(), DateTime.now().millisecondsSinceEpoch, id],
    );
    _changeVersion++;
  }

  void deletePlaylist(String id) {
    db.execute('DELETE FROM playlists WHERE id = ?', [id]);
    _changeVersion++;
  }

  List<Track> getTracksByPlaylist(String playlistId) {
    final rows = db.select('''
      SELECT t.* FROM tracks t
      INNER JOIN playlist_tracks pt ON pt.track_id = t.id
      WHERE pt.playlist_id = ?
      ORDER BY pt.position ASC
    ''', [playlistId]);
    return rows.map(_rowToTrack).toList();
  }

  void addTrackToPlaylist(String playlistId, String trackId) {
    final maxRows = db.select(
      'SELECT COALESCE(MAX(position), -1) AS max_pos FROM playlist_tracks WHERE playlist_id = ?',
      [playlistId],
    );
    final nextPos = ((maxRows.first['max_pos'] as int?) ?? -1) + 1;
    final now = DateTime.now().millisecondsSinceEpoch;
    db.execute(
      '''
      INSERT OR IGNORE INTO playlist_tracks (playlist_id, track_id, position, added_at)
      VALUES (?, ?, ?, ?)
      ''',
      [playlistId, trackId, nextPos, now],
    );
    db.execute(
      'UPDATE playlists SET updated_at = ? WHERE id = ?',
      [now, playlistId],
    );
    _changeVersion++;
  }

  void removeTrackFromPlaylist(String playlistId, String trackId) {
    db.execute(
      'DELETE FROM playlist_tracks WHERE playlist_id = ? AND track_id = ?',
      [playlistId, trackId],
    );
    db.execute(
      'UPDATE playlists SET updated_at = ? WHERE id = ?',
      [DateTime.now().millisecondsSinceEpoch, playlistId],
    );
    _changeVersion++;
  }

  void recordPlay(Track track) {
    final now = DateTime.now().millisecondsSinceEpoch;
    db.execute(
      '''
      INSERT INTO play_history (track_id, title, artist, album, artwork_path, file_path, duration_ms, played_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        track.id,
        track.title,
        track.artist,
        track.album,
        track.artworkPath,
        track.filePath,
        track.durationMs,
        now,
      ],
    );
  }

  List<Track> getRecentlyPlayed({int limit = 25}) {
    final rows = db.select('''
      SELECT track_id AS id, title, artist, album, artwork_path, file_path,
             duration_ms, MAX(played_at) AS last_played
      FROM play_history
      GROUP BY track_id
      ORDER BY last_played DESC
      LIMIT ?
    ''', [limit]);
    return rows
        .map(
          (r) => Track(
            id: r['id'] as String,
            title: r['title'] as String,
            artist: r['artist'] as String,
            album: r['album'] as String?,
            filePath: r['file_path'] as String,
            artworkPath: r['artwork_path'] as String?,
            durationMs: (r['duration_ms'] as int?) ?? 0,
            addedAt: DateTime.fromMillisecondsSinceEpoch(
              (r['last_played'] as int?) ?? 0,
            ),
          ),
        )
        .toList();
  }

  List<Track> getRecentHistoryTracks({int limit = 30}) {
    if (limit <= 0) return const [];
    final fetchLimit = limit * 2;
    final rows = db.select('''
      SELECT
        ph.track_id AS id,
        COALESCE(NULLIF(t.title, ''), ph.title) AS title,
        COALESCE(NULLIF(t.artist, ''), ph.artist) AS artist,
        COALESCE(NULLIF(t.album, ''), NULLIF(ph.album, '')) AS album,
        COALESCE(NULLIF(t.artwork_path, ''), NULLIF(ph.artwork_path, '')) AS artwork_path,
        COALESCE(NULLIF(t.file_path, ''), ph.file_path) AS file_path,
        CASE
          WHEN COALESCE(t.duration_ms, 0) > 0 THEN t.duration_ms
          ELSE ph.duration_ms
        END AS duration_ms,
        t.bitrate_kbps AS bitrate_kbps,
        t.source_url AS source_url,
        MAX(ph.played_at) AS last_played
      FROM play_history ph
      LEFT JOIN tracks t ON t.id = ph.track_id
      GROUP BY ph.track_id
      ORDER BY last_played DESC, MAX(ph.id) DESC
      LIMIT ?
    ''', [fetchLimit]);

    final seenIds = <String>{};
    final seenKeys = <String>{};
    final out = <Track>[];
    for (final r in rows) {
      final id = r['id'] as String;
      if (!seenIds.add(id)) continue;
      final title = (r['title'] as String?) ?? '';
      final artist = (r['artist'] as String?) ?? '';
      final normKey = _normalizeDedupeKey(artist, title);
      if (normKey != '|' && !seenKeys.add(normKey)) continue;

      out.add(
        Track(
          id: id,
          title: title,
          artist: artist,
          album: r['album'] as String?,
          filePath: r['file_path'] as String,
          artworkPath: r['artwork_path'] as String?,
          durationMs: (r['duration_ms'] as int?) ?? 0,
          bitrateKbps: r['bitrate_kbps'] as int?,
          sourceUrl: r['source_url'] as String?,
          addedAt: DateTime.fromMillisecondsSinceEpoch(
            (r['last_played'] as int?) ?? 0,
          ),
        ),
      );
      if (out.length >= limit) break;
    }
    return out;
  }

  static String _normalizeDedupeKey(String artist, String title) {
    String norm(String s) =>
        s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    return '${norm(artist)}|${norm(title)}';
  }

  static int _dedupeScore(Track t) {
    var score = 0;
    final isLocal = !t.isRemote && !t.isStreamUrl;
    if (isLocal && File(t.filePath).existsSync()) {
      score += 10000000;
    } else if (isLocal) {
      score += 1000000;
    }
    score += (t.bitrateKbps ?? 0) * 10;
    if (t.artworkPath != null && t.artworkPath!.isNotEmpty) score += 3;
    if (t.album != null && t.album!.isNotEmpty) score += 2;
    if (t.durationMs > 0) score += 1;
    return score;
  }

  int removeDuplicateTracks() {
    final all = getAllTracks();
    final groups = <String, List<Track>>{};
    for (final t in all) {
      final key = _normalizeDedupeKey(t.artist, t.title);
      if (key == '|') continue;
      groups.putIfAbsent(key, () => <Track>[]).add(t);
    }

    final duplicateGroups =
        groups.values.where((g) => g.length > 1).toList();
    if (duplicateGroups.isEmpty) return 0;

    var removed = 0;
    final favs = loadFavoriteIds();
    var favsChanged = false;
    final now = DateTime.now().millisecondsSinceEpoch;

    db.execute('BEGIN');
    try {
      for (final group in duplicateGroups) {
        group.sort((a, b) {
          final cmp = _dedupeScore(b).compareTo(_dedupeScore(a));
          if (cmp != 0) return cmp;
          return b.addedAt.compareTo(a.addedAt);
        });
        final keeper = group.first;
        for (var i = 1; i < group.length; i++) {
          final dup = group[i];
          final plRows = db.select(
            'SELECT playlist_id, position, added_at FROM playlist_tracks WHERE track_id = ?',
            [dup.id],
          );
          for (final pl in plRows) {
            final plId = pl['playlist_id'] as String;
            final pos = (pl['position'] as int?) ?? 0;
            final added = (pl['added_at'] as int?) ?? now;
            db.execute(
              '''
              INSERT OR IGNORE INTO playlist_tracks (playlist_id, track_id, position, added_at)
              VALUES (?, ?, ?, ?)
              ''',
              [plId, keeper.id, pos, added],
            );
            db.execute(
              'UPDATE playlists SET updated_at = ? WHERE id = ?',
              [now, plId],
            );
          }

          if (favs.remove(dup.id)) {
            favs.add(keeper.id);
            favsChanged = true;
          }

          db.execute('DELETE FROM tracks WHERE id = ?', [dup.id]);
          removed++;
        }
      }

      db.execute(
        'DELETE FROM playlist_tracks WHERE track_id NOT IN (SELECT id FROM tracks)',
      );
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }

    if (favsChanged) {
      saveFavoriteIds(favs);
    }
    return removed;
  }

  List<String> getSearchHistory({int limit = 20}) {
    if (limit <= 0) return const [];
    final raw = getSetting('cli_search_history_v1');
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final out = <String>[];
      final seen = <String>{};
      for (final item in decoded) {
        final q = item.toString().trim();
        if (q.isEmpty) continue;
        if (!seen.add(q.toLowerCase())) continue;
        out.add(q);
        if (out.length >= limit) break;
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  void addSearchHistory(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    final current = getSearchHistory(limit: 50);
    final updated = <String>[
      trimmed,
      for (final q in current)
        if (q.toLowerCase() != trimmed.toLowerCase()) q,
    ];
    if (updated.length > 50) {
      updated.removeRange(50, updated.length);
    }
    setSetting('cli_search_history_v1', jsonEncode(updated));
  }

  ListeningStats getListeningStats({Duration? window}) {
    final minMs = window == null
        ? 0
        : DateTime.now().subtract(window).millisecondsSinceEpoch;

    final totals = db.select(
      '''
      SELECT COUNT(*) AS plays,
             COUNT(DISTINCT track_id) AS uniq,
             COALESCE(SUM(duration_ms), 0) AS total_ms
      FROM play_history
      WHERE played_at >= ?
      ''',
      [minMs],
    ).first;

    final topTrackRows = db.select(
      '''
      SELECT track_id, title, artist, COUNT(*) AS plays,
             COALESCE(SUM(duration_ms), 0) AS total_ms
      FROM play_history
      WHERE played_at >= ?
      GROUP BY track_id
      ORDER BY plays DESC, total_ms DESC
      LIMIT 10
      ''',
      [minMs],
    );

    final topArtistRows = db.select(
      '''
      SELECT artist, COUNT(*) AS plays,
             COALESCE(SUM(duration_ms), 0) AS total_ms
      FROM play_history
      WHERE played_at >= ? AND TRIM(artist) != '' AND artist != 'Неизвестный исполнитель'
      GROUP BY LOWER(artist)
      ORDER BY plays DESC, total_ms DESC
      LIMIT 10
      ''',
      [minMs],
    );

    return ListeningStats(
      totalPlays: (totals['plays'] as int?) ?? 0,
      uniqueTracks: (totals['uniq'] as int?) ?? 0,
      totalDurationMs: (totals['total_ms'] as int?) ?? 0,
      topTracks: topTrackRows
          .map(
            (r) => TopTrackStat(
              trackId: r['track_id'] as String,
              title: r['title'] as String,
              artist: r['artist'] as String,
              playCount: (r['plays'] as int?) ?? 0,
              totalMs: (r['total_ms'] as int?) ?? 0,
            ),
          )
          .toList(),
      topArtists: topArtistRows
          .map(
            (r) => TopArtistStat(
              artist: r['artist'] as String,
              playCount: (r['plays'] as int?) ?? 0,
              totalMs: (r['total_ms'] as int?) ?? 0,
            ),
          )
          .toList(),
    );
  }

  String? getSetting(String key) {
    final rows = db.select(
      'SELECT value FROM app_settings WHERE key = ? LIMIT 1',
      [key],
    );
    if (rows.isEmpty) return null;
    return rows.first['value'] as String?;
  }

  void setSetting(String key, String value) {
    db.execute(
      'INSERT OR REPLACE INTO app_settings (key, value) VALUES (?, ?)',
      [key, value],
    );
  }

  Set<String> loadFavoriteIds() {
    final raw = getSetting('favorite_track_ids');
    if (raw == null || raw.isEmpty) return <String>{};
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list.map((e) => e.toString()).toSet();
    } catch (_) {
      return <String>{};
    }
  }

  void saveFavoriteIds(Set<String> ids) {
    setSetting('favorite_track_ids', jsonEncode(ids.toList()));
  }

  Set<String> loadDislikedTrackKeys() {
    final raw = getSetting('wave_disliked_tracks_v1');
    if (raw == null || raw.isEmpty) return <String>{};
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list.map((e) => e.toString()).toSet();
    } catch (_) {
      return <String>{};
    }
  }

  void saveDislikedTrackKeys(Set<String> keys) {
    setSetting('wave_disliked_tracks_v1', jsonEncode(keys.toList()));
  }

  Map<String, int> loadDislikedArtists() {
    final raw = getSetting('wave_disliked_artists_v1');
    if (raw == null || raw.isEmpty) return <String, int>{};
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return map.map((k, v) => MapEntry(k, (v as num?)?.toInt() ?? 1));
    } catch (_) {
      return <String, int>{};
    }
  }

  void saveDislikedArtists(Map<String, int> map) {
    setSetting('wave_disliked_artists_v1', jsonEncode(map));
  }

  List<EqualizerPreset> loadCustomEqPresets() {
    final raw = getSetting('eq_custom_presets');
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map<String, dynamic>>()
          .map(EqualizerPreset.fromJson)
          .whereType<EqualizerPreset>()
          .toList();
    } catch (_) {
      return const [];
    }
  }

  void saveCustomEqPresets(List<EqualizerPreset> presets) {
    setSetting('eq_custom_presets', jsonEncode(presets.map((p) => p.toJson()).toList()));
  }

  void close() {
    _db?.close();
    _db = null;
  }
}

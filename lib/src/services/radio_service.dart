import 'dart:convert';

import 'package:dio/dio.dart';

import '../db/library_db.dart';

class RadioStation {
  const RadioStation({
    required this.id,
    required this.name,
    required this.genre,
    required this.bitrateLabel,
    required this.streamUrl,
    this.country = '',
    this.artworkUrl,
  });

  final String id;
  final String name;
  final String genre;
  final String bitrateLabel;
  final String streamUrl;
  final String country;
  final String? artworkUrl;

  bool get isLossless => bitrateLabel.toUpperCase().contains('FLAC');

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'genre': genre,
        'bitrateLabel': bitrateLabel,
        'streamUrl': streamUrl,
        'country': country,
        if (artworkUrl != null) 'artworkUrl': artworkUrl,
      };

  static RadioStation? fromJson(Map<String, dynamic> json) {
    final id = json['id']?.toString().trim() ?? '';
    final name = json['name']?.toString().trim() ?? '';
    final streamUrl = json['streamUrl']?.toString().trim() ?? '';
    if (id.isEmpty || name.isEmpty || streamUrl.isEmpty) return null;
    return RadioStation(
      id: id,
      name: name,
      genre: json['genre']?.toString().trim() ?? 'Radio',
      bitrateLabel: json['bitrateLabel']?.toString().trim() ?? 'STREAM',
      streamUrl: streamUrl,
      country: json['country']?.toString().trim() ?? '',
      artworkUrl: json['artworkUrl']?.toString().trim(),
    );
  }
}

/// Curated Hi-Res FLAC / Synthwave / Indie / Ambient radio directory +
/// live radio-browser.info search + DB settings-based favorites.
class RadioService {
  RadioService({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 6),
                receiveTimeout: const Duration(seconds: 8),
                headers: const {'User-Agent': 'ShirokiyStudioCLI/1.0'},
              ),
            );

  static const String _favoritesKey = 'cli_radio_favorites';

  static const List<RadioStation> curatedStations = [
    RadioStation(
      id: 'rp_main_flac',
      name: 'Radio Paradise — Main Mix',
      genre: 'Eclectic / Indie / Rock',
      bitrateLabel: 'FLAC Hi-Res',
      streamUrl: 'https://stream.radioparadise.com/flac',
      country: 'US',
    ),
    RadioStation(
      id: 'rp_mellow_flac',
      name: 'Radio Paradise — Mellow Mix',
      genre: 'Chill / Acoustic',
      bitrateLabel: 'FLAC Hi-Res',
      streamUrl: 'https://stream.radioparadise.com/mellow-flac',
      country: 'US',
    ),
    RadioStation(
      id: 'rp_rock_flac',
      name: 'Radio Paradise — Rock Mix',
      genre: 'Alternative / Classic Rock',
      bitrateLabel: 'FLAC Hi-Res',
      streamUrl: 'https://stream.radioparadise.com/rock-flac',
      country: 'US',
    ),
    RadioStation(
      id: 'rp_global_flac',
      name: 'Radio Paradise — Global Mix',
      genre: 'World / Fusion',
      bitrateLabel: 'FLAC Hi-Res',
      streamUrl: 'https://stream.radioparadise.com/global-flac',
      country: 'US',
    ),
    RadioStation(
      id: 'nightride_fm',
      name: 'Nightride FM',
      genre: 'Synthwave / Outrun',
      bitrateLabel: 'MP3 320k',
      streamUrl: 'https://stream.nightride.fm/nightride.mp3',
      country: 'NL',
    ),
    RadioStation(
      id: 'nightride_chillsynth',
      name: 'Nightride — Chillsynth',
      genre: 'Chillsynth / Retrowave',
      bitrateLabel: 'MP3 320k',
      streamUrl: 'https://stream.nightride.fm/chillsynth.mp3',
      country: 'NL',
    ),
    RadioStation(
      id: 'nightride_darksynth',
      name: 'Nightride — Darksynth',
      genre: 'Darksynth / Cyberpunk',
      bitrateLabel: 'MP3 320k',
      streamUrl: 'https://stream.nightride.fm/darksynth.mp3',
      country: 'NL',
    ),
    RadioStation(
      id: 'somafm_groovesalad',
      name: 'SomaFM — Groove Salad',
      genre: 'Ambient / Downtempo',
      bitrateLabel: 'MP3 256k',
      streamUrl: 'https://ice2.somafm.com/groovesalad-256-mp3',
      country: 'US',
    ),
    RadioStation(
      id: 'somafm_defcon',
      name: 'SomaFM — DEF CON Radio',
      genre: 'Electronic / Hacker',
      bitrateLabel: 'MP3 256k',
      streamUrl: 'https://ice2.somafm.com/defcon-256-mp3',
      country: 'US',
    ),
    RadioStation(
      id: 'somafm_vaporwaves',
      name: 'SomaFM — Vaporwaves',
      genre: 'Vaporwave / Future Funk',
      bitrateLabel: 'MP3 128k',
      streamUrl: 'https://ice2.somafm.com/vaporwaves-128-mp3',
      country: 'US',
    ),
    RadioStation(
      id: 'somafm_spacestation',
      name: 'SomaFM — Space Station',
      genre: 'Spaced-out Ambient',
      bitrateLabel: 'MP3 128k',
      streamUrl: 'https://ice2.somafm.com/spacestation-128-mp3',
      country: 'US',
    ),
    RadioStation(
      id: 'somafm_dronezone',
      name: 'SomaFM — Drone Zone',
      genre: 'Atmospheric / Drone',
      bitrateLabel: 'MP3 256k',
      streamUrl: 'https://ice2.somafm.com/dronezone-256-mp3',
      country: 'US',
    ),
    RadioStation(
      id: 'somafm_lush',
      name: 'SomaFM — Lush',
      genre: 'Dreamy / Electronic Vocals',
      bitrateLabel: 'MP3 128k',
      streamUrl: 'https://ice2.somafm.com/lush-128-mp3',
      country: 'US',
    ),
    RadioStation(
      id: 'bassdrive',
      name: 'Bassdrive Radio',
      genre: 'Drum & Bass / Jungle',
      bitrateLabel: 'MP3 128k',
      streamUrl: 'https://chi.bassdrive.co/stream',
      country: 'US',
    ),
    RadioStation(
      id: 'kexp_seattle',
      name: 'KEXP 90.3 FM Seattle',
      genre: 'Indie / Alt / Live',
      bitrateLabel: 'MP3 128k',
      streamUrl: 'https://kexp-mp3-128.streamguys1.com/kexp128.mp3',
      country: 'US',
    ),
    RadioStation(
      id: 'fip_france',
      name: 'FIP Radio France',
      genre: 'Jazz / Soul / Eclectic',
      bitrateLabel: 'AAC HiFi',
      streamUrl: 'https://icecast.radiofrance.fr/fip-hifi.aac',
      country: 'FR',
    ),
    RadioStation(
      id: 'record_chill',
      name: 'Radio Record — Chill-Out',
      genre: 'Chill-Out / Lounge',
      bitrateLabel: 'AAC 96k',
      streamUrl: 'https://radiorecord.hostingradio.ru/chil96.aacp',
      country: 'RU',
    ),
    RadioStation(
      id: 'record_phonk',
      name: 'Radio Record — Phonk',
      genre: 'Phonk / Memphis',
      bitrateLabel: 'AAC 96k',
      streamUrl: 'https://radiorecord.hostingradio.ru/phonk96.aacp',
      country: 'RU',
    ),
  ];

  final Dio _dio;

  Future<List<RadioStation>> searchStations(String query, {int limit = 25}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return curatedStations;

    const hosts = [
      'https://de1.api.radio-browser.info/json/stations/search',
      'https://at1.api.radio-browser.info/json/stations/search',
    ];

    for (final endpoint in hosts) {
      try {
        final resp = await _dio.get<List<dynamic>>(
          endpoint,
          queryParameters: {
            'name': trimmed,
            'limit': limit,
            'hidebroken': true,
            'order': 'votes',
            'reverse': true,
          },
        );
        final rows = resp.data;
        if (rows == null) continue;
        final seenUrls = <String>{};
        final out = <RadioStation>[];
        for (final item in rows) {
          if (item is! Map) continue;
          final m = Map<String, dynamic>.from(item);
          final rawUrl =
              (m['url_resolved'] ?? m['url'])?.toString().trim() ?? '';
          if (!(rawUrl.startsWith('http://') || rawUrl.startsWith('https://'))) {
            continue;
          }
          if (!seenUrls.add(rawUrl)) continue;
          final name = m['name']?.toString().trim() ?? '';
          if (name.isEmpty) continue;
          final codec = (m['codec']?.toString().trim() ?? 'MP3').toUpperCase();
          final br = int.tryParse(m['bitrate']?.toString() ?? '') ?? 0;
          final bitLabel = codec == 'FLAC'
              ? 'FLAC Hi-Res'
              : (br > 0 ? '$codec ${br}k' : codec);
          final tags = m['tags']?.toString().trim() ?? '';
          final genre = tags.isEmpty
              ? 'Internet Radio'
              : tags
                  .split(',')
                  .map((s) => s.trim())
                  .where((s) => s.isNotEmpty)
                  .take(3)
                  .join(' / ');
          final favIcon = m['favicon']?.toString().trim();
          out.add(
            RadioStation(
              id: m['stationuuid']?.toString().trim() ?? 'rb_${out.length}',
              name: name,
              genre: genre.isEmpty ? 'Internet Radio' : genre,
              bitrateLabel: bitLabel,
              streamUrl: rawUrl,
              country: m['countrycode']?.toString().trim() ?? '',
              artworkUrl: (favIcon != null &&
                      (favIcon.startsWith('http://') ||
                          favIcon.startsWith('https://')))
                  ? favIcon
                  : null,
            ),
          );
        }
        return out;
      } catch (_) {
        continue;
      }
    }
    return const [];
  }

  List<RadioStation> getFavorites(LibraryDb db) {
    final raw = db.getSetting(_favoritesKey);
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final out = <RadioStation>[];
      for (final item in decoded) {
        if (item is Map) {
          final parsed = RadioStation.fromJson(Map<String, dynamic>.from(item));
          if (parsed != null) out.add(parsed);
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  bool isFavorite(LibraryDb db, String stationId) =>
      getFavorites(db).any((s) => s.id == stationId);

  bool toggleFavorite(LibraryDb db, RadioStation station) {
    final current = List<RadioStation>.from(getFavorites(db));
    final idx = current.indexWhere((s) => s.id == station.id);
    final added = idx < 0;
    if (idx >= 0) {
      current.removeAt(idx);
    } else {
      current.insert(0, station);
    }
    db.setSetting(
      _favoritesKey,
      jsonEncode(current.map((s) => s.toJson()).toList()),
    );
    return added;
  }

  void dispose() => _dio.close();
}

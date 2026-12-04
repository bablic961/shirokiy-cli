import 'dart:convert';

import 'package:dio/dio.dart';

import '../core/models.dart';
import '../core/simple_md5.dart';

/// Official Yandex Music & VK Music search, playback stream resolution, and
/// account verification service for `shirokiy_cli`, with transparent hybrid
/// RU/CIS catalog fallback when no user OAuth token is configured.
class YandexVkService {
  YandexVkService({
    required Dio dio,
    required String? Function() yandexTokenProvider,
    required String? Function() vkTokenProvider,
  })  : _dio = dio,
        _yandexTokenProvider = yandexTokenProvider,
        _vkTokenProvider = vkTokenProvider;

  static const String _ymSignSalt = 'XGRlBW9FXlekgbPrRHuSiA';
  static const String _vkApiVersion = '5.131';
  static const Map<String, String> _ymBaseHeaders = {
    'User-Agent': 'Yandex-Music-API',
    'X-Yandex-Music-Client': 'YandexMusicAndroid/24023621',
    'Accept-Language': 'ru',
  };
  static const Map<String, String> _vkHeaders = {
    'User-Agent':
        'KateMobileAndroid/56 lite-460 (Android 4.4.2; SDK 19; x86; unknown Android SDK built for x86; en)',
    'Accept-Language': 'ru',
  };

  final Dio _dio;
  final String? Function() _yandexTokenProvider;
  final String? Function() _vkTokenProvider;

  bool get hasYandexToken => normalizeYandexToken(_yandexTokenProvider() ?? '').isNotEmpty;
  bool get hasVkToken => normalizeVkToken(_vkTokenProvider() ?? '').isNotEmpty;

  // ==================== YANDEX MUSIC ====================

  Future<String> verifyYandexToken(String rawToken) async {
    final token = normalizeYandexToken(rawToken);
    if (token.isEmpty) throw StateError('Укажите OAuth-токен Яндекс Музыки');
    final res = await _dio.get<Map<String, dynamic>>(
      'https://api.music.yandex.net/account/status',
      options: Options(headers: _ymAuthHeaders(token)),
    );
    final acc = res.data?['result']?['account'] as Map<String, dynamic>?;
    if (acc == null) {
      throw StateError('Не удалось подтвердить аккаунт Яндекс Музыки');
    }
    final name = acc['displayName']?.toString().trim();
    final login = acc['login']?.toString().trim();
    final plus = (res.data?['result']?['plus']?['hasPlus'] as bool?) ?? false;
    final label = (name != null && name.isNotEmpty) ? name : (login ?? 'Яндекс');
    return plus ? '$label (Плюс активен)' : label;
  }

  Future<List<RemoteTrack>> searchYandex(
    String query, {
    int limit = 25,
    int offset = 0,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    final token = normalizeYandexToken(_yandexTokenProvider() ?? '');

    final urlTrackId = extractYandexTrackIdFromUrl(q);
    if (urlTrackId != null && token.isNotEmpty) {
      final one = await _fetchYandexTrackById(urlTrackId, token);
      if (one != null) return [one];
    }

    if (token.isNotEmpty) {
      try {
        final page = offset ~/ (limit > 0 ? limit : 20);
        final res = await _dio.get<Map<String, dynamic>>(
          'https://api.music.yandex.net/search',
          queryParameters: {
            'text': q,
            'type': 'track',
            'page': page,
            'nocorrect': 'false',
          },
          options: Options(headers: _ymAuthHeaders(token)),
        );
        final items =
            (res.data?['result']?['tracks']?['results'] as List<dynamic>?) ??
                const [];
        final parsed = items
            .whereType<Map<String, dynamic>>()
            .map(_parseYandexTrack)
            .whereType<RemoteTrack>()
            .take(limit)
            .toList();
        if (parsed.isNotEmpty) return parsed;
      } on DioException catch (e) {
        final code = e.response?.statusCode;
        if (code == 401 || code == 403) {
          throw StateError(
            'Токен Яндекс Музыки недействителен (HTTP $code). Обновите его через /ym-token.',
          );
        }
      } catch (_) {}
    }

    return _searchHybridRuCatalog(
      q,
      sourceId: 'yandex_music',
      idPrefix: 'ym',
      preferItunesFirst: true,
      limit: limit,
      offset: offset,
    );
  }

  Future<AudioStreamInfo?> resolveYandexDirectStream(RemoteTrack track) async {
    final token = normalizeYandexToken(_yandexTokenProvider() ?? '');
    final ymId = extractYandexTrackId(track);
    if (token.isEmpty || ymId == null) return null;

    final infoRes = await _dio.get<Map<String, dynamic>>(
      'https://api.music.yandex.net/tracks/$ymId/download-info',
      options: Options(headers: _ymAuthHeaders(token)),
    );
    final entries = (infoRes.data?['result'] as List<dynamic>?)
            ?.whereType<Map<String, dynamic>>()
            .toList() ??
        const <Map<String, dynamic>>[];
    if (entries.isEmpty) return null;

    entries.sort((a, b) {
      final aLossless =
          (a['codec'] ?? '').toString().toLowerCase().contains('flac') ? 1 : 0;
      final bLossless =
          (b['codec'] ?? '').toString().toLowerCase().contains('flac') ? 1 : 0;
      if (aLossless != bLossless) return bLossless.compareTo(aLossless);
      return ((b['bitrateInKbps'] as num?)?.round() ?? 0)
          .compareTo((a['bitrateInKbps'] as num?)?.round() ?? 0);
    });

    for (final best in entries) {
      final dlUrl = best['downloadInfoUrl']?.toString() ?? '';
      if (dlUrl.isEmpty) continue;
      final codec = (best['codec'] ?? 'mp3').toString().toLowerCase();
      final br = (best['bitrateInKbps'] as num?)?.round() ?? 320;
      final sep = dlUrl.contains('?') ? '&' : '?';

      final signRes = await _dio.get<dynamic>(
        '$dlUrl${sep}format=json',
        options: Options(
          headers: _ymAuthHeaders(token),
          responseType: ResponseType.plain,
        ),
      );
      final parsed = _parseDownloadInfoPayload(signRes.data?.toString() ?? '');
      if (parsed == null) continue;
      final sign = computeYandexDownloadSign(path: parsed.path, saltS: parsed.s);
      final urlPath = parsed.path.startsWith('/') ? parsed.path : '/${parsed.path}';
      final directUrl = 'https://${parsed.host}/get-$codec/$sign/${parsed.ts}$urlPath';
      final ext = codec.contains('flac')
          ? 'flac'
          : (codec.contains('aac') ? 'm4a' : 'mp3');
      return AudioStreamInfo(
        url: directUrl,
        codec: codec,
        extension: ext,
        bitrateKbps: br,
      );
    }
    return null;
  }

  Future<RemoteTrack?> _fetchYandexTrackById(String trackId, String token) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.music.yandex.net/tracks/$trackId',
        options: Options(headers: _ymAuthHeaders(token)),
      );
      final list = (res.data?['result'] as List<dynamic>?) ?? const [];
      if (list.isEmpty || list.first is! Map<String, dynamic>) return null;
      return _parseYandexTrack(list.first as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  RemoteTrack? _parseYandexTrack(Map<String, dynamic> raw) {
    final id = raw['id']?.toString().trim() ?? '';
    final title = raw['title']?.toString().trim() ?? '';
    if (id.isEmpty || title.isEmpty) return null;

    final artists = ((raw['artists'] as List<dynamic>?) ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((a) => a['name']?.toString().trim() ?? '')
        .where((n) => n.isNotEmpty)
        .toList();
    final albums = ((raw['albums'] as List<dynamic>?) ?? const []);
    final firstAlb = albums.isNotEmpty && albums.first is Map<String, dynamic>
        ? albums.first as Map<String, dynamic>
        : null;
    final coverUri = (raw['coverUri'] ?? firstAlb?['coverUri'])?.toString();
    final albumId = firstAlb?['id']?.toString().trim();

    return RemoteTrack(
      id: 'ym_$id',
      title: title,
      artist: artists.isEmpty ? 'Неизвестный' : artists.join(', '),
      album: firstAlb?['title']?.toString().trim(),
      durationMs: (raw['durationMs'] as num?)?.round() ?? 0,
      artworkUrl: (coverUri != null && coverUri.isNotEmpty)
          ? 'https://${coverUri.replaceAll('%%', '600x600')}'
          : null,
      sourceId: 'yandex_music',
      pageUrl: (albumId != null && albumId.isNotEmpty)
          ? 'https://music.yandex.ru/album/$albumId/track/$id'
          : 'https://music.yandex.ru/track/$id',
    );
  }

  // ==================== VK MUSIC ====================

  Future<String> verifyVkToken(String rawToken) async {
    final token = normalizeVkToken(rawToken);
    if (token.isEmpty) throw StateError('Укажите токен VK Музыки');
    final res = await _dio.get<Map<String, dynamic>>(
      'https://api.vk.com/method/users.get',
      queryParameters: {'access_token': token, 'v': _vkApiVersion},
      options: Options(headers: _vkHeaders),
    );
    _checkVkError(res.data);
    final users = (res.data?['response'] as List<dynamic>?) ?? const [];
    if (users.isEmpty || users.first is! Map<String, dynamic>) {
      throw StateError('Не удалось подтвердить аккаунт VK');
    }
    final u = users.first as Map<String, dynamic>;
    final full =
        '${u['first_name'] ?? ''} ${u['last_name'] ?? ''}'.trim();
    return full.isEmpty ? 'Аккаунт VK' : full;
  }

  Future<List<RemoteTrack>> getVkMyAudio({int limit = 50, int offset = 0}) async {
    final token = normalizeVkToken(_vkTokenProvider() ?? '');
    if (token.isEmpty) {
      throw StateError(
        'Укажите токен VK Музыки (/vk-token <токен>), чтобы открыть «Мои аудиозаписи».',
      );
    }
    final res = await _dio.get<Map<String, dynamic>>(
      'https://api.vk.com/method/audio.get',
      queryParameters: {
        'count': limit,
        'offset': offset,
        'access_token': token,
        'v': _vkApiVersion,
      },
      options: Options(headers: _vkHeaders),
    );
    _checkVkError(res.data);
    final items = (res.data?['response']?['items'] as List<dynamic>?) ?? const [];
    return items
        .whereType<Map<String, dynamic>>()
        .map(_parseVkAudio)
        .whereType<RemoteTrack>()
        .toList();
  }

  Future<List<RemoteTrack>> searchVk(
    String query, {
    int limit = 25,
    int offset = 0,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    final token = normalizeVkToken(_vkTokenProvider() ?? '');

    if (token.isNotEmpty) {
      final lower = q.toLowerCase();
      if (lower == 'мои' || lower == 'мои аудио' || lower == 'my') {
        return getVkMyAudio(limit: limit, offset: offset);
      }
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.vk.com/method/audio.search',
        queryParameters: {
          'q': q,
          'auto_complete': 1,
          'sort': 2,
          'count': limit,
          'offset': offset,
          'access_token': token,
          'v': _vkApiVersion,
        },
        options: Options(headers: _vkHeaders),
      );
      _checkVkError(res.data);
      final items =
          (res.data?['response']?['items'] as List<dynamic>?) ?? const [];
      final parsed = items
          .whereType<Map<String, dynamic>>()
          .map(_parseVkAudio)
          .whereType<RemoteTrack>()
          .toList();
      if (parsed.isNotEmpty) return parsed;
    }

    return _searchHybridRuCatalog(
      q,
      sourceId: 'vk_music',
      idPrefix: 'vk',
      preferItunesFirst: false,
      limit: limit,
      offset: offset,
    );
  }

  Future<AudioStreamInfo?> resolveVkDirectStream(RemoteTrack track) async {
    if (track.bestStream != null && track.bestStream!.url.startsWith('http')) {
      return track.bestStream;
    }
    final token = normalizeVkToken(_vkTokenProvider() ?? '');
    final vkPair = extractVkAudioId(track);
    if (token.isNotEmpty && vkPair != null) {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://api.vk.com/method/audio.getById',
        queryParameters: {
          'audios': vkPair,
          'access_token': token,
          'v': _vkApiVersion,
        },
        options: Options(headers: _vkHeaders),
      );
      _checkVkError(res.data);
      final items = (res.data?['response'] as List<dynamic>?) ?? const [];
      for (final raw in items.whereType<Map<String, dynamic>>()) {
        final url = raw['url']?.toString().trim() ?? '';
        if (url.startsWith('http')) {
          return _streamFromVkUrl(url);
        }
      }
    }
    if (track.pageUrl.startsWith('https://') &&
        (track.pageUrl.contains('.mp3') || track.pageUrl.contains('.m3u8'))) {
      return _streamFromVkUrl(track.pageUrl);
    }
    return null;
  }

  RemoteTrack? _parseVkAudio(Map<String, dynamic> raw) {
    final ownerId = raw['owner_id']?.toString().trim() ?? '';
    final id = raw['id']?.toString().trim() ?? '';
    final title = raw['title']?.toString().trim() ?? '';
    final artist = raw['artist']?.toString().trim() ?? '';
    if (ownerId.isEmpty || id.isEmpty || title.isEmpty) return null;
    final accessKey = raw['access_key']?.toString().trim();
    final pair = (accessKey != null && accessKey.isNotEmpty)
        ? '${ownerId}_${id}_$accessKey'
        : '${ownerId}_$id';
    final alb = raw['album'] as Map<String, dynamic>?;
    final thumb = alb?['thumb'] as Map<String, dynamic>?;
    final art = (thumb?['photo_600'] ?? thumb?['photo_300'] ?? thumb?['photo_270'])
        ?.toString();
    final directUrl = raw['url']?.toString().trim() ?? '';
    return RemoteTrack(
      id: 'vk_$pair',
      title: title,
      artist: artist.isEmpty ? 'Неизвестный' : artist,
      album: alb?['title']?.toString().trim(),
      durationMs: ((raw['duration'] as num?)?.round() ?? 0) * 1000,
      artworkUrl: art,
      sourceId: 'vk_music',
      pageUrl: 'https://vk.com/audio$pair',
      streams: directUrl.startsWith('http') ? [_streamFromVkUrl(directUrl)] : const [],
    );
  }

  static AudioStreamInfo _streamFromVkUrl(String url) {
    final isHls = url.contains('.m3u8');
    return AudioStreamInfo(
      url: url,
      codec: isHls ? 'aac' : 'mp3',
      extension: isHls ? 'm3u8' : 'mp3',
      bitrateKbps: 320,
    );
  }

  static void _checkVkError(Map<String, dynamic>? body) {
    final err = body?['error'];
    if (err is! Map<String, dynamic>) return;
    final code = (err['error_code'] as num?)?.round() ?? 0;
    final msg = err['error_msg']?.toString() ?? 'Ошибка VK API';
    if (code == 14) {
      throw StateError(
        'VK запросил проверку CAPTCHA (код 14). Откройте VK в браузере или повторите позже.',
      );
    }
    if (code == 5 || code == 15 || code == 28) {
      throw StateError(
        'Токен VK Музыки отклонён (код $code: $msg). Обновите его через /vk-token.',
      );
    }
    throw StateError('VK API ($code): $msg');
  }

  // ==================== HYBRID RU CATALOG FALLBACK ====================

  Future<List<RemoteTrack>> _searchHybridRuCatalog(
    String query, {
    required String sourceId,
    required String idPrefix,
    required bool preferItunesFirst,
    required int limit,
    required int offset,
  }) async {
    final out = <RemoteTrack>[];
    final seen = <String>{};

    Future<void> addItunes() async {
      if (offset > 0) return;
      try {
        final res = await _dio.get<dynamic>(
          'https://itunes.apple.com/search',
          queryParameters: {
            'term': query,
            'country': 'RU',
            'media': 'music',
            'entity': 'song',
            'limit': limit.clamp(1, 30),
          },
          options: Options(responseType: ResponseType.plain),
        );
        final decoded = jsonDecode(res.data.toString());
        final results = (decoded is Map<String, dynamic>
                ? decoded['results'] as List<dynamic>?
                : null) ??
            const [];
        for (final item in results.whereType<Map<String, dynamic>>()) {
          final trackId = item['trackId']?.toString() ?? '';
          final title = item['trackName']?.toString().trim() ?? '';
          final artist = item['artistName']?.toString().trim() ?? '';
          if (trackId.isEmpty || title.isEmpty || artist.isEmpty) continue;
          final key = '${artist.toLowerCase()}|${title.toLowerCase()}';
          if (!seen.add(key)) continue;
          final art = item['artworkUrl100']
              ?.toString()
              .replaceAll('100x100bb', '600x600bb');
          out.add(
            RemoteTrack(
              id: '${idPrefix}_cat_$trackId',
              title: title,
              artist: artist,
              album: item['collectionName']?.toString().trim(),
              durationMs: (item['trackTimeMillis'] as num?)?.round() ?? 0,
              artworkUrl: art,
              sourceId: sourceId,
              pageUrl: 'ytsearch1:$artist - $title',
            ),
          );
        }
      } catch (_) {}
    }

    Future<void> addDeezer() async {
      try {
        final res = await _dio.get<Map<String, dynamic>>(
          'https://api.deezer.com/search',
          queryParameters: {'q': query, 'index': offset, 'limit': limit},
        );
        final items = (res.data?['data'] as List<dynamic>?) ?? const [];
        for (final raw in items.whereType<Map<String, dynamic>>()) {
          final id = raw['id']?.toString() ?? '';
          final title = raw['title']?.toString().trim() ?? '';
          final artist =
              (raw['artist'] as Map<String, dynamic>?)?['name']?.toString().trim() ??
                  '';
          if (id.isEmpty || title.isEmpty || artist.isEmpty) continue;
          final key = '${artist.toLowerCase()}|${title.toLowerCase()}';
          if (!seen.add(key)) continue;
          final alb = raw['album'] as Map<String, dynamic>?;
          final art = (alb?['cover_xl'] ?? alb?['cover_big'] ?? alb?['cover_medium'])
              ?.toString();
          out.add(
            RemoteTrack(
              id: '${idPrefix}_dz_$id',
              title: title,
              artist: artist,
              album: alb?['title']?.toString().trim(),
              durationMs: ((raw['duration'] as num?)?.round() ?? 0) * 1000,
              artworkUrl: art,
              sourceId: sourceId,
              pageUrl: 'ytsearch1:$artist - $title',
            ),
          );
        }
      } catch (_) {}
    }

    if (preferItunesFirst) {
      await addItunes();
      if (out.length < limit) await addDeezer();
    } else {
      await addDeezer();
      if (out.length < limit) await addItunes();
    }
    return out.take(limit).toList();
  }

  // ==================== HELPERS ====================

  static String computeYandexDownloadSign({
    required String path,
    required String saltS,
  }) {
    final clean = path.startsWith('/') ? path.substring(1) : path;
    return md5Hex('$_ymSignSalt$clean$saltS');
  }

  static ({String host, String path, String ts, String s})?
      _parseDownloadInfoPayload(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('{')) {
      try {
        final m = jsonDecode(trimmed) as Map<String, dynamic>;
        final host = m['host']?.toString() ?? '';
        final path = m['path']?.toString() ?? '';
        final ts = m['ts']?.toString() ?? '';
        final s = m['s']?.toString() ?? '';
        if (host.isNotEmpty && path.isNotEmpty && ts.isNotEmpty && s.isNotEmpty) {
          return (host: host, path: path, ts: ts, s: s);
        }
      } catch (_) {}
    }
    String? tag(String name) =>
        RegExp('<$name>([^<]+)</$name>').firstMatch(trimmed)?.group(1)?.trim();
    final host = tag('host') ?? '';
    final path = tag('path') ?? '';
    final ts = tag('ts') ?? '';
    final s = tag('s') ?? '';
    if (host.isNotEmpty && path.isNotEmpty && ts.isNotEmpty && s.isNotEmpty) {
      return (host: host, path: path, ts: ts, s: s);
    }
    return null;
  }

  static String? extractYandexTrackIdFromUrl(String url) =>
      RegExp(r'music\.yandex\.[a-z]+/(?:album/\d+/)?track/(\d+)')
          .firstMatch(url)
          ?.group(1);

  static String? extractYandexTrackId(RemoteTrack track) {
    final fromUrl = extractYandexTrackIdFromUrl(track.pageUrl);
    if (fromUrl != null) return fromUrl;
    final clean = track.id.startsWith('remote_')
        ? track.id.substring('remote_'.length)
        : track.id;
    if (clean.startsWith('ym_') &&
        !clean.startsWith('ym_cat_') &&
        !clean.startsWith('ym_dz_')) {
      final raw = clean.substring(3);
      if (RegExp(r'^\d+$').hasMatch(raw)) return raw;
    }
    return null;
  }

  static String? extractVkAudioId(RemoteTrack track) {
    final m = RegExp(r'vk\.com/audio(-?\d+_\d+(?:_[a-zA-Z0-9]+)?)')
        .firstMatch(track.pageUrl);
    if (m != null) return m.group(1);
    final clean = track.id.startsWith('remote_')
        ? track.id.substring('remote_'.length)
        : track.id;
    if (clean.startsWith('vk_') &&
        !clean.startsWith('vk_dz_') &&
        !clean.startsWith('vk_cat_')) {
      final raw = clean.substring(3);
      if (RegExp(r'^-?\d+_\d+').hasMatch(raw)) return raw;
    }
    return null;
  }

  static String normalizeYandexToken(String raw) {
    var t = raw.trim();
    if (t.toLowerCase().startsWith('oauth ')) t = t.substring(6).trim();
    return t;
  }

  static String normalizeVkToken(String raw) {
    var t = raw.trim();
    if (t.toLowerCase().startsWith('bearer ')) t = t.substring(7).trim();
    final m = RegExp(r'access_token=([^&\s]+)').firstMatch(t);
    if (m != null) return m.group(1)!.trim();
    return t;
  }

  static Map<String, String> _ymAuthHeaders(String token) => {
        ..._ymBaseHeaders,
        'Authorization': 'OAuth $token',
      };
}

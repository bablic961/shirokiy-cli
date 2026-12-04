import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../core/models.dart';
import 'no_censure_matcher.dart';

typedef CdDownloadProgress = void Function(int receivedBytes, int totalBytes);

class CdTransferException implements Exception {
  const CdTransferException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class CdLdacResolver {
  CdLdacResolver()
      : _fastDio = Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 5),
            sendTimeout: const Duration(seconds: 5),
            receiveTimeout: const Duration(seconds: 8),
            headers: _headers,
            followRedirects: true,
            maxRedirects: 5,
          ),
        ),
        _downloadDio = Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 12),
            sendTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(minutes: 15),
            headers: _headers,
            followRedirects: true,
            maxRedirects: 5,
          ),
        );

  static const _gdStudioApiUrl = 'https://music-api.gdstudio.xyz/api.php';
  static const _gdStudioSources = <String>['netease', 'joox'];
  static const _tracksMonochromeBase = 'https://tracks.monochrome.st';
  static const _deezerLosslessBase = 'https://dzr.tabs-vs-spaces.wtf';
  static const _liveSourcesManifestUrls = <String>[
    'https://raw.githubusercontent.com/kipavy/spotube-plugin-lossless-sources/main/sources.json',
    'https://monochrome.st/instances.json',
  ];
  static const _defaultHifiMirrors = <String>[
    'https://wolf.qqdl.site',
    'https://maus.qqdl.site',
    'https://vogel.qqdl.site',
    'https://katze.qqdl.site',
    'https://hund.qqdl.site',
    'https://monochrome-api.samidy.com',
    'https://hifi-api-bffw.onrender.com',
    'https://hifi-api-w9y8.onrender.com',
    'https://api.monochrome.tf',
    'https://triton.squid.wtf',
  ];

  static const _headers = <String, String>{
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    'Accept': 'application/json, */*;q=0.8',
  };

  static const _monochromeStreamHeaders = <String, String>{
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    'Origin': 'https://monochrome.st',
    'Referer': 'https://monochrome.st/',
    'Accept': '*/*',
  };

  static const _deezerLosslessHeaders = <String, String>{
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    'Origin': 'https://monochrome.tf',
    'Referer': 'https://monochrome.tf/',
    'Accept': '*/*',
  };

  static const _artistAliases = <String, List<String>>{
    'плм': ['полматери', 'polmateri'],
    'полматери': ['плм', 'polmateri'],
    'монеточка': ['monetochka'],
    'пошлая молли': ['poshlaya molly'],
    'валентин стрыкало': ['valentin strykalo'],
    'слава кпсс': ['slava kpss'],
    'серега пират': ['serega pirat'],
    'папин олимпос': ['papin olympos', 'papin olimpos'],
    'кишлак': ['kishlak'],
    'три дня дождя': ['tri dnya dozhdya'],
    'порнофильмы': ['pornofilmy'],
    'конец солнечных дней': ['konets solnechnykh dney'],
  };

  final Dio _fastDio;
  final Dio _downloadDio;

  final Map<String, DateTime> _hostCooldownUntil = {};
  DateTime? _archiveCooldownUntil;
  DateTime? _deezerLosslessCooldownUntil;
  DateTime? _liveManifestLoadedAt;
  List<String> _liveMonochromeHosts = const [_tracksMonochromeBase];
  List<String> _liveHifiHosts = const [];

  bool _isHostCooling(String baseUrl) {
    final until = _hostCooldownUntil[baseUrl];
    return until != null && DateTime.now().isBefore(until);
  }

  void _coolHost(String baseUrl, Duration duration) {
    _hostCooldownUntil[baseUrl] = DateTime.now().add(duration);
  }

  bool get _isArchiveCooling =>
      _archiveCooldownUntil != null &&
      DateTime.now().isBefore(_archiveCooldownUntil!);

  bool get _isDeezerLosslessCooling =>
      _deezerLosslessCooldownUntil != null &&
      DateTime.now().isBefore(_deezerLosslessCooldownUntil!);

  Future<void> _ensureLiveSourcesLoaded({CancelToken? cancelToken}) async {
    if (_liveManifestLoadedAt != null &&
        DateTime.now().difference(_liveManifestLoadedAt!) <
            const Duration(minutes: 15)) {
      return;
    }
    _liveManifestLoadedAt = DateTime.now();

    final discoveredMono = <String>{_tracksMonochromeBase};
    final discoveredHifi = <String>{};

    for (final manifestUrl in _liveSourcesManifestUrls) {
      if (cancelToken?.isCancelled ?? false) return;
      try {
        final resp = await _fastDio.get<dynamic>(
          manifestUrl,
          cancelToken: cancelToken,
          options: Options(
            receiveTimeout: const Duration(seconds: 4),
            responseType: ResponseType.json,
          ),
        );
        final raw =
            resp.data is String ? jsonDecode(resp.data as String) : resp.data;
        if (raw is! Map) continue;

        if (raw['sources'] is List) {
          for (final item in raw['sources'] as List) {
            if (item is! Map) continue;
            final type = (item['type'] ?? '').toString().toLowerCase();
            final base = _cleanBaseUrl((item['base'] ?? '').toString());
            if (base.isEmpty) continue;
            if (type == 'monochrome') {
              discoveredMono.add(base);
            } else if (type == 'hifi-api' || type == 'hifi') {
              discoveredHifi.add(base);
            }
          }
        }
        for (final key in const ['streaming', 'api']) {
          if (raw[key] is List) {
            for (final entry in raw[key] as List) {
              final url = entry is Map
                  ? (entry['url'] ?? '').toString()
                  : entry.toString();
              final base = _cleanBaseUrl(url);
              if (base.isEmpty) continue;
              if (base.contains('tracks.monochrome')) {
                discoveredMono.add(base);
              } else {
                discoveredHifi.add(base);
              }
            }
          }
        }
      } catch (_) {}
    }

    _liveMonochromeHosts = discoveredMono.toList();
    _liveHifiHosts = [...discoveredHifi, ..._defaultHifiMirrors]
        .map(_cleanBaseUrl)
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
  }

  static String _cleanBaseUrl(String raw) {
    final trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      return '';
    }
    return trimmed;
  }

  Future<AudioStreamInfo?> resolveCdStream(
    RemoteTrack track, {
    CancelToken? cancelToken,
    bool exhaustive = false,
    bool noCensure = false,
  }) async {
    final candidatesFuture = _resolveCdCandidates(
      track,
      cancelToken: cancelToken,
      exhaustive: exhaustive,
      noCensure: noCensure,
      verifyWithHead: true,
    );
    final candidates = exhaustive
        ? await candidatesFuture
        : await candidatesFuture.timeout(
            const Duration(seconds: 18),
            onTimeout: () => const <AudioStreamInfo>[],
          );
    return candidates.isNotEmpty ? candidates.first : null;
  }

  Future<AudioStreamInfo?> downloadCdToFile({
    required RemoteTrack track,
    required String partPath,
    required CancelToken cancelToken,
    required void Function(AudioStreamInfo stream) onStreamResolved,
    required CdDownloadProgress onProgress,
    bool exhaustive = false,
    bool noCensure = false,
  }) async {
    final candidatesFuture = _resolveCdCandidates(
      track,
      cancelToken: cancelToken,
      exhaustive: exhaustive,
      noCensure: noCensure,
      verifyWithHead: false,
    );
    final candidates = exhaustive
        ? await candidatesFuture
        : await candidatesFuture.timeout(
            const Duration(seconds: 18),
            onTimeout: () => const <AudioStreamInfo>[],
          );
    if (candidates.isEmpty) return null;

    CdTransferException? lastTransferError;

    for (final candidate in candidates.take(exhaustive ? 3 : 2)) {
      if (cancelToken.isCancelled) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: candidate.url),
          reason: 'Cancelled by user',
        );
      }

      try {
        final downloaded = await _downloadWithRangeResume(
          stream: candidate,
          track: track,
          partPath: partPath,
          cancelToken: cancelToken,
          onStreamResolved: onStreamResolved,
          onProgress: onProgress,
          exhaustive: exhaustive,
        );
        if (downloaded != null) return downloaded;
      } on CdTransferException catch (e) {
        lastTransferError = e;
        if (cancelToken.isCancelled) rethrow;
        if (e.statusCode == 429) {
          await Future<void>.delayed(const Duration(milliseconds: 1500));
        }
      } on DioException {
        if (cancelToken.isCancelled) rethrow;
        lastTransferError = const CdTransferException(
          'Обрыв соединения при загрузке CD (LDAC)',
        );
      }
    }

    if (lastTransferError != null) throw lastTransferError;
    return null;
  }

  Future<AudioStreamInfo?> _downloadWithRangeResume({
    required AudioStreamInfo stream,
    required RemoteTrack track,
    required String partPath,
    required CancelToken cancelToken,
    required void Function(AudioStreamInfo stream) onStreamResolved,
    required CdDownloadProgress onProgress,
    required bool exhaustive,
  }) async {
    final isMono = stream.url.contains('monochrome.st');
    final isDzr = stream.url.contains('tabs-vs-spaces.wtf');
    final baseHeaders = isMono
        ? _monochromeStreamHeaders
        : (isDzr ? _deezerLosslessHeaders : _headers);
    final maxAttempts = exhaustive ? 5 : 3;

    _deleteIfExists(partPath);
    var receivedBytes = 0;
    var expectedTotal = stream.sizeBytes ?? 0;
    var notifiedResolved = false;

    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (cancelToken.isCancelled) {
        _deleteIfExists(partPath);
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: stream.url),
          reason: 'Cancelled by user',
        );
      }

      final reqHeaders = <String, String>{...baseHeaders};
      final resuming = receivedBytes > 0;
      if (resuming) reqHeaders['Range'] = 'bytes=$receivedBytes-';

      IOSink? sink;
      try {
        final response = await _downloadDio.get<ResponseBody>(
          stream.url,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            headers: reqHeaders,
            validateStatus: (s) => s != null && s < 600,
          ),
        );

        final status = response.statusCode ?? 0;
        final contentType =
            (response.headers.value('content-type') ?? '').toLowerCase();

        if (status == 429) {
          if (attempt + 1 < maxAttempts) {
            await Future<void>.delayed(
              Duration(milliseconds: 1400 * (attempt + 1)),
            );
            continue;
          }
          throw const CdTransferException(
            'Сервер CD (LDAC) временно ограничил запросы (429)',
            statusCode: 429,
          );
        }

        if (status == 416 && expectedTotal > 0 && receivedBytes >= expectedTotal) {
          break;
        }

        if (status != 200 && status != 206) {
          if (status >= 500 && attempt + 1 < maxAttempts) {
            await Future<void>.delayed(
              Duration(milliseconds: 1200 * (attempt + 1)),
            );
            continue;
          }
          throw CdTransferException(
            'Сервер CD (LDAC) вернул ошибку ($status)',
            statusCode: status,
          );
        }

        if (contentType.contains('json') || contentType.contains('html')) {
          if (attempt + 1 < maxAttempts) {
            await Future<void>.delayed(const Duration(milliseconds: 1200));
            continue;
          }
          throw const CdTransferException(
            'Сервер CD (LDAC) вернул некорректный ответ',
          );
        }

        final respLen =
            int.tryParse(response.headers.value('content-length') ?? '') ?? 0;
        final contentRange = response.headers.value('content-range') ?? '';
        var appendMode = false;

        if (status == 206 && resuming) {
          appendMode = true;
          final rangeMatch = RegExp(r'/(\d+)$').firstMatch(contentRange);
          if (rangeMatch != null) {
            final parsedTotal = int.tryParse(rangeMatch.group(1) ?? '') ?? 0;
            if (parsedTotal > 0) expectedTotal = parsedTotal;
          } else if (respLen > 0) {
            expectedTotal = receivedBytes + respLen;
          }
        } else {
          receivedBytes = 0;
          appendMode = false;
          if (respLen > 0) expectedTotal = respLen;
        }

        if (!notifiedResolved) {
          notifiedResolved = true;
          var initialBitrate = stream.bitrateKbps;
          if (expectedTotal > 100000 && track.durationMs > 10000) {
            final calc = ((expectedTotal * 8) / track.durationMs).round();
            if (calc >= 700 && calc <= 9600) initialBitrate = calc;
          }
          onStreamResolved(
            AudioStreamInfo(
              url: stream.url,
              codec: 'cd_ldac',
              extension: stream.extension,
              bitrateKbps: initialBitrate >= 700 ? initialBitrate : 990,
              sizeBytes: expectedTotal > 0 ? expectedTotal : stream.sizeBytes,
              isCdQuality: true,
            ),
          );
        }

        final body = response.data;
        if (body == null) {
          throw const CdTransferException('Пустой поток от сервера CD (LDAC)');
        }

        final file = File(partPath);
        sink = file.openWrite(
          mode: appendMode ? FileMode.append : FileMode.write,
        );

        var lastEmit = 0;
        await for (final chunk in body.stream.timeout(const Duration(seconds: 35))) {
          if (cancelToken.isCancelled) {
            throw DioException.requestCancelled(
              requestOptions: RequestOptions(path: stream.url),
              reason: 'Cancelled by user',
            );
          }
          sink.add(chunk);
          receivedBytes += chunk.length;
          if (receivedBytes - lastEmit >= 65536 ||
              (expectedTotal > 0 && receivedBytes >= expectedTotal)) {
            lastEmit = receivedBytes;
            onProgress(receivedBytes, expectedTotal);
          }
        }

        await sink.flush();
        await sink.close();
        sink = null;
        onProgress(receivedBytes, expectedTotal);

        if (expectedTotal > 0 && receivedBytes < expectedTotal) {
          final ratio = receivedBytes / expectedTotal;
          if (ratio < 0.98 && attempt + 1 < maxAttempts) {
            await Future<void>.delayed(const Duration(milliseconds: 900));
            continue;
          }
        }
        break;
      } catch (e) {
        if (sink != null) {
          try {
            await sink.flush();
            await sink.close();
          } catch (_) {}
          sink = null;
        }
        if (cancelToken.isCancelled) {
          _deleteIfExists(partPath);
          rethrow;
        }
        if (e is CdTransferException) rethrow;

        final partialFile = File(partPath);
        if (expectedTotal > 500000 &&
            partialFile.existsSync() &&
            partialFile.lengthSync() >= (expectedTotal * 0.98).round() &&
            _looksLikeAudioFile(partialFile)) {
          receivedBytes = partialFile.lengthSync();
          onProgress(receivedBytes, expectedTotal);
          break;
        }

        if (partialFile.existsSync()) {
          receivedBytes = partialFile.lengthSync();
        }
        if (attempt + 1 < maxAttempts) {
          await Future<void>.delayed(
            Duration(milliseconds: 1100 * (attempt + 1)),
          );
          continue;
        }
        _deleteIfExists(partPath);
        throw const CdTransferException(
          'Обрыв соединения при загрузке CD (LDAC)',
        );
      }
    }

    final finalFile = File(partPath);
    if (!finalFile.existsSync() || finalFile.lengthSync() < 32768) {
      _deleteIfExists(partPath);
      throw const CdTransferException('Загружен пустой или повреждённый CD-файл');
    }
    if (!_looksLikeAudioFile(finalFile)) {
      _deleteIfExists(partPath);
      throw const CdTransferException('Сервер вернул повреждённые данные вместо аудио');
    }

    var realBitrate = stream.bitrateKbps;
    if (track.durationMs > 10000) {
      final calc = ((finalFile.lengthSync() * 8) / track.durationMs).round();
      if (calc >= 700 && calc <= 9600) realBitrate = calc;
    }

    return AudioStreamInfo(
      url: stream.url,
      codec: 'cd_ldac',
      extension: stream.extension,
      bitrateKbps: realBitrate >= 700 ? realBitrate : 990,
      sizeBytes: finalFile.lengthSync(),
      isCdQuality: true,
    );
  }

  Future<List<AudioStreamInfo>> _resolveCdCandidates(
    RemoteTrack track, {
    CancelToken? cancelToken,
    required bool exhaustive,
    bool noCensure = false,
    required bool verifyWithHead,
  }) async {
    final queries = buildQueryVariants(track, noCensure: noCensure);
    if (queries.isEmpty) return const [];

    final results = <AudioStreamInfo>[];

    if (!_isHostCooling(_gdStudioApiUrl) || exhaustive) {
      final gd = await _resolveFromGdStudioLossless(
        track: track,
        queries: queries,
        cancelToken: cancelToken,
        exhaustive: exhaustive,
        noCensure: noCensure,
      );
      results.addAll(gd);
      if (results.isNotEmpty) return results;
    }

    if (cancelToken?.isCancelled ?? false) return results;
    await _ensureLiveSourcesLoaded(cancelToken: cancelToken);
    if (cancelToken?.isCancelled ?? false) return results;

    for (final baseUrl in _liveMonochromeHosts) {
      if (cancelToken?.isCancelled ?? false) return results;
      if (_isHostCooling(baseUrl) && !exhaustive) continue;
      final mono = await _resolveFromTracksMonochrome(
        baseUrl: baseUrl,
        track: track,
        queries: queries,
        cancelToken: cancelToken,
        exhaustive: exhaustive,
        noCensure: noCensure,
        verifyWithHead: verifyWithHead,
      );
      results.addAll(mono);
      if (results.isNotEmpty) return results;
    }

    if (cancelToken?.isCancelled ?? false) return results;

    final hifi = await _resolveFromHifiApiPool(
      track: track,
      queries: queries,
      cancelToken: cancelToken,
      exhaustive: exhaustive,
      noCensure: noCensure,
    );
    results.addAll(hifi);
    if (results.isNotEmpty) return results;

    if (cancelToken?.isCancelled ?? false) return results;

    if (!_isDeezerLosslessCooling || exhaustive) {
      final dzr = await _resolveFromDeezerLossless(
        query: queries.first,
        cancelToken: cancelToken,
      );
      if (dzr != null) {
        results.add(dzr);
        return results;
      }
    }

    if (cancelToken?.isCancelled ?? false) return results;

    if (!_isArchiveCooling || exhaustive) {
      final archiveQueries =
          (exhaustive || noCensure) ? queries.take(3) : queries.take(1);
      for (final q in archiveQueries) {
        if (cancelToken?.isCancelled ?? false) break;
        final arch = await _resolveFromArchiveLossless(
          track: track,
          query: q,
          cancelToken: cancelToken,
          exhaustive: exhaustive || noCensure,
        );
        if (arch != null) {
          results.add(arch);
          return results;
        }
      }
    }

    return results;
  }

  Future<List<AudioStreamInfo>> _resolveFromGdStudioLossless({
    required RemoteTrack track,
    required List<String> queries,
    CancelToken? cancelToken,
    required bool exhaustive,
    bool noCensure = false,
  }) async {
    final queriesToTry = (exhaustive || noCensure)
        ? queries.take(4).toList()
        : queries.take(2).toList();
    var networkErrors = 0;

    for (final source in _gdStudioSources) {
      for (final q in queriesToTry) {
        if (cancelToken?.isCancelled ?? false) return const [];
        try {
          final searchRes = await _fastDio.get<dynamic>(
            _gdStudioApiUrl,
            queryParameters: {
              'types': 'search',
              'source': source,
              'name': q,
              'count': exhaustive ? 12 : 8,
              'pages': 1,
            },
            cancelToken: cancelToken,
            options: Options(
              receiveTimeout: Duration(seconds: exhaustive ? 8 : 6),
              validateStatus: (s) => s != null && s < 600,
            ),
          );
          if ((searchRes.statusCode ?? 0) == 429) {
            if (exhaustive) {
              await Future<void>.delayed(const Duration(milliseconds: 1000));
              continue;
            }
            _coolHost(_gdStudioApiUrl, const Duration(minutes: 2));
            return const [];
          }
          if ((searchRes.statusCode ?? 0) != 200) continue;

          final raw = searchRes.data is String
              ? jsonDecode(searchRes.data as String)
              : searchRes.data;
          final items = normalizeGdStudioItems(raw);
          if (items.isEmpty) continue;

          final ranked = rankTracksMonochromeMatches(
            track,
            items,
            noCensure: noCensure,
          );
          if (ranked.isEmpty) continue;

          final out = <AudioStreamInfo>[];
          for (final best in ranked.take(exhaustive ? 3 : 2)) {
            if (cancelToken?.isCancelled ?? false) return const [];
            final urlId =
                (best['url_id'] ?? best['id'])?.toString().trim() ?? '';
            if (urlId.isEmpty) continue;

            for (final br in const [999, 740]) {
              final urlRes = await _fastDio.get<dynamic>(
                _gdStudioApiUrl,
                queryParameters: {
                  'types': 'url',
                  'source': source,
                  'id': urlId,
                  'br': br,
                },
                cancelToken: cancelToken,
                options: Options(
                  receiveTimeout: Duration(seconds: exhaustive ? 8 : 6),
                  validateStatus: (s) => s != null && s < 600,
                ),
              );
              if ((urlRes.statusCode ?? 0) != 200) continue;

              final uRaw = urlRes.data is String
                  ? jsonDecode(urlRes.data as String)
                  : urlRes.data;
              if (uRaw is! Map) continue;

              final streamUrl = (uRaw['url'] ?? '').toString().trim();
              final returnedBr = (uRaw['br'] is num)
                  ? (uRaw['br'] as num).round()
                  : (int.tryParse((uRaw['br'] ?? '').toString()) ?? 0);
              final sizeVal = (uRaw['size'] is num)
                  ? (uRaw['size'] as num).round()
                  : (int.tryParse((uRaw['size'] ?? '').toString()) ?? 0);
              final sizeBytes = sizeVal > 500000
                  ? sizeVal
                  : (sizeVal > 1000 ? sizeVal * 1024 : null);

              final isLossless = streamUrl.startsWith('http') &&
                  (returnedBr >= 700 ||
                      streamUrl.toLowerCase().contains('.flac') ||
                      (sizeBytes != null && sizeBytes >= 9 * 1024 * 1024));
              if (!isLossless) continue;

              out.add(
                AudioStreamInfo(
                  url: streamUrl,
                  codec: 'cd_ldac',
                  extension: streamUrl.toLowerCase().contains('.m4a')
                      ? 'm4a'
                      : 'flac',
                  bitrateKbps: returnedBr >= 700 ? returnedBr : 990,
                  sizeBytes: sizeBytes,
                  isCdQuality: true,
                ),
              );
              break;
            }
            if (out.isNotEmpty) return out;
          }
          if (out.isNotEmpty) return out;
        } on DioException {
          if (cancelToken?.isCancelled ?? false) return const [];
          networkErrors++;
          if (networkErrors >= 3 && !exhaustive) {
            _coolHost(_gdStudioApiUrl, const Duration(minutes: 2));
            return const [];
          }
        } catch (_) {
          networkErrors++;
          if (networkErrors >= 3 && !exhaustive) return const [];
        }
      }
    }
    return const [];
  }

  static List<Map<String, dynamic>> normalizeGdStudioItems(dynamic raw) {
    if (raw is! List) return const [];
    final out = <Map<String, dynamic>>[];
    for (final entry in raw.whereType<Map>()) {
      final id = (entry['id'] ?? '').toString().trim();
      final name = (entry['name'] ?? '').toString().trim();
      if (id.isEmpty || name.isEmpty) continue;
      final artistsRaw = entry['artist'];
      final artistNames = <String>[];
      if (artistsRaw is List) {
        for (final a in artistsRaw) {
          final s = a.toString().trim();
          if (s.isNotEmpty) artistNames.add(s);
        }
      } else if (artistsRaw is String && artistsRaw.trim().isNotEmpty) {
        artistNames.add(artistsRaw.trim());
      }
      out.add({
        'id': id,
        'url_id': (entry['url_id'] ?? id).toString().trim(),
        'title': name,
        'artistNames': artistNames,
        'playable': true,
      });
    }
    return out;
  }

  Future<List<AudioStreamInfo>> _resolveFromTracksMonochrome({
    required String baseUrl,
    required RemoteTrack track,
    required List<String> queries,
    CancelToken? cancelToken,
    required bool exhaustive,
    bool noCensure = false,
    required bool verifyWithHead,
  }) async {
    final queriesToTry =
        (exhaustive || noCensure) ? queries : queries.take(2).toList();
    var networkErrors = 0;

    for (final q in queriesToTry) {
      if (cancelToken?.isCancelled ?? false) return const [];
      try {
        final res = await _fastDio.get<dynamic>(
          '$baseUrl/search',
          queryParameters: {'q': q, 'limit': exhaustive ? 15 : 8},
          cancelToken: cancelToken,
          options: Options(
            headers: _monochromeStreamHeaders,
            receiveTimeout: Duration(seconds: exhaustive ? 10 : 7),
          ),
        );
        final body = res.data;
        if (body is! Map<String, dynamic>) continue;

        final rawTracks =
            (body['tracks'] ?? body['items'] ?? const []) as List<dynamic>;
        final items = rawTracks.whereType<Map<String, dynamic>>().toList();
        if (items.isEmpty) continue;

        final ranked = rankTracksMonochromeMatches(
          track,
          items,
          noCensure: noCensure,
        );
        if (ranked.isEmpty) continue;

        final out = <AudioStreamInfo>[];
        for (final best in ranked.take(exhaustive ? 3 : 2)) {
          final trackId = (best['trackId'] ?? best['id'])?.toString().trim();
          if (trackId == null || trackId.isEmpty) continue;

          final streamUrl = '$baseUrl/track/$trackId';
          final durMs = _extractDurationMs(best['duration']);

          if (!verifyWithHead) {
            out.add(
              AudioStreamInfo(
                url: streamUrl,
                codec: 'cd_ldac',
                extension: 'flac',
                bitrateKbps: 990,
                isCdQuality: true,
              ),
            );
            continue;
          }

          final headInfo = await _headVerifyMonochromeStream(
            streamUrl: streamUrl,
            durationMs: durMs > 0 ? durMs : track.durationMs,
            cancelToken: cancelToken,
            exhaustive: exhaustive,
          );
          if (headInfo != null) {
            out.add(headInfo);
            return out;
          }
        }
        if (out.isNotEmpty) return out;
      } on DioException catch (e) {
        if (cancelToken?.isCancelled ?? false) return const [];
        final status = e.response?.statusCode;
        if (status == 429 && exhaustive) {
          await Future<void>.delayed(const Duration(milliseconds: 1200));
          continue;
        }
        networkErrors++;
        if (networkErrors >= 1) {
          _coolHost(baseUrl, const Duration(minutes: 2));
          if (!exhaustive || networkErrors >= 2) return const [];
        }
      } catch (_) {
        networkErrors++;
        if (networkErrors >= 2) return const [];
      }
    }
    return const [];
  }

  Future<List<AudioStreamInfo>> _resolveFromHifiApiPool({
    required RemoteTrack track,
    required List<String> queries,
    CancelToken? cancelToken,
    required bool exhaustive,
    bool noCensure = false,
  }) async {
    final activeHosts = _liveHifiHosts
        .where((h) => !_isHostCooling(h))
        .take(exhaustive ? 8 : 4)
        .toList();
    if (activeHosts.isEmpty) return const [];

    final query = queries.first;
    final qualities = exhaustive
        ? const ['HI_RES_LOSSLESS', 'LOSSLESS']
        : const ['LOSSLESS'];

    for (final baseUrl in activeHosts) {
      if (cancelToken?.isCancelled ?? false) return const [];
      try {
        final searchRes = await _fastDio.get<dynamic>(
          '$baseUrl/search/',
          queryParameters: {'s': query},
          cancelToken: cancelToken,
          options: Options(
            receiveTimeout: const Duration(seconds: 5),
            validateStatus: (s) => s != null && s < 600,
          ),
        );
        final sCode = searchRes.statusCode ?? 0;
        if (sCode == 429 ||
            sCode == 503 ||
            sCode == 403 ||
            sCode >= 500 ||
            sCode == 499) {
          _coolHost(baseUrl, const Duration(minutes: 4));
          continue;
        }
        if (sCode != 200) continue;

        final raw = searchRes.data is String
            ? jsonDecode(searchRes.data as String)
            : searchRes.data;
        final items = _extractHifiItems(raw);
        if (items.isEmpty) continue;

        final ranked = rankTracksMonochromeMatches(
          track,
          items,
          noCensure: noCensure,
        );
        if (ranked.isEmpty) continue;

        final trackId =
            (ranked.first['id'] ?? ranked.first['trackId'])?.toString().trim();
        if (trackId == null || trackId.isEmpty) continue;

        for (final quality in qualities) {
          if (cancelToken?.isCancelled ?? false) return const [];
          final trRes = await _fastDio.get<dynamic>(
            '$baseUrl/track/',
            queryParameters: {'id': trackId, 'quality': quality},
            cancelToken: cancelToken,
            options: Options(
              receiveTimeout: const Duration(seconds: 6),
              validateStatus: (s) => s != null && s < 600,
            ),
          );
          final tCode = trRes.statusCode ?? 0;
          if (tCode == 429 || tCode == 503 || tCode == 403 || tCode >= 500) {
            _coolHost(baseUrl, const Duration(minutes: 4));
            break;
          }
          if (tCode != 200) continue;

          final trData = trRes.data is String
              ? jsonDecode(trRes.data as String)
              : trRes.data;
          final directUrl = _extractHifiStreamUrl(trData);
          if (directUrl != null && directUrl.startsWith('http')) {
            return [
              AudioStreamInfo(
                url: directUrl,
                codec: 'cd_ldac',
                extension:
                    directUrl.toLowerCase().contains('.m4a') ? 'm4a' : 'flac',
                bitrateKbps: quality == 'HI_RES_LOSSLESS' ? 1411 : 990,
                isCdQuality: true,
              ),
            ];
          }
        }
      } on DioException catch (e) {
        if (cancelToken?.isCancelled ?? false) return const [];
        final status = e.response?.statusCode ?? 0;
        _coolHost(baseUrl, Duration(minutes: status == 429 ? 2 : 5));
      } catch (_) {
        _coolHost(baseUrl, const Duration(minutes: 4));
      }
    }
    return const [];
  }

  static List<Map<String, dynamic>> _extractHifiItems(dynamic raw) {
    List<dynamic> list = const [];
    if (raw is Map) {
      if (raw['data'] is Map && (raw['data'] as Map)['items'] is List) {
        list = (raw['data'] as Map)['items'] as List;
      } else if (raw['items'] is List) {
        list = raw['items'] as List;
      } else if (raw['tracks'] is Map &&
          (raw['tracks'] as Map)['items'] is List) {
        list = (raw['tracks'] as Map)['items'] as List;
      }
    }
    final normalized = <Map<String, dynamic>>[];
    for (final e in list.whereType<Map>()) {
      final map = Map<String, dynamic>.from(e);
      if (map['artistNames'] == null) {
        final names = <String>[];
        if (map['artist'] is Map && (map['artist'] as Map)['name'] != null) {
          names.add((map['artist'] as Map)['name'].toString());
        }
        if (map['artists'] is List) {
          for (final a in map['artists'] as List) {
            if (a is Map && a['name'] != null) names.add(a['name'].toString());
          }
        }
        map['artistNames'] = names;
      }
      if (map['duration'] is num && (map['duration'] as num) < 3600) {
        map['duration'] = ((map['duration'] as num) * 1000).round();
      }
      normalized.add(map);
    }
    return normalized;
  }

  static String? _extractHifiStreamUrl(dynamic raw) {
    if (raw is List) {
      for (final item in raw) {
        final found = _extractHifiStreamUrl(item);
        if (found != null) return found;
      }
      return null;
    }
    if (raw is! Map) return null;

    final direct = (raw['OriginalTrackUrl'] ?? raw['url'])?.toString().trim();
    if (direct != null && direct.startsWith('http')) return direct;

    final manifestB64 = raw['manifest']?.toString().trim();
    if (manifestB64 != null && manifestB64.isNotEmpty) {
      try {
        final decoded = utf8.decode(base64Decode(manifestB64));
        if (decoded.trimLeft().startsWith('{')) {
          final m = jsonDecode(decoded);
          if (m is Map && m['urls'] is List && (m['urls'] as List).isNotEmpty) {
            final u = (m['urls'] as List).first.toString().trim();
            if (u.startsWith('http')) return u;
          }
        }
      } catch (_) {}
    }

    if (raw['data'] != null) return _extractHifiStreamUrl(raw['data']);
    return null;
  }

  Future<AudioStreamInfo?> _resolveFromDeezerLossless({
    required String query,
    CancelToken? cancelToken,
  }) async {
    try {
      final searchRes = await _fastDio.get<dynamic>(
        'https://api.deezer.com/search',
        queryParameters: {'q': query, 'limit': 3},
        cancelToken: cancelToken,
        options: Options(receiveTimeout: const Duration(seconds: 4)),
      );
      final data = searchRes.data;
      if (data is! Map || data['data'] is! List) return null;
      final list = (data['data'] as List).whereType<Map>().toList();
      if (list.isEmpty) return null;

      final dzId = list.first['id']?.toString().trim();
      if (dzId == null || dzId.isEmpty) return null;

      final detailRes = await _fastDio.get<dynamic>(
        'https://api.deezer.com/track/$dzId',
        cancelToken: cancelToken,
        options: Options(receiveTimeout: const Duration(seconds: 4)),
      );
      if (detailRes.data is! Map) return null;
      final isrc = (detailRes.data as Map)['isrc']?.toString().trim();
      if (isrc == null || isrc.isEmpty) return null;

      final streamUrl = '$_deezerLosslessBase/stream/?isrc=$isrc&format=FLAC';
      final probe = await _fastDio.head<void>(
        streamUrl,
        cancelToken: cancelToken,
        options: Options(
          headers: _deezerLosslessHeaders,
          receiveTimeout: const Duration(seconds: 5),
          validateStatus: (s) => s != null && s < 600,
        ),
      );
      final status = probe.statusCode ?? 0;
      if (status == 200 || status == 206) {
        final ct = (probe.headers.value('content-type') ?? '').toLowerCase();
        if (!ct.contains('json') && !ct.contains('html')) {
          return AudioStreamInfo(
            url: streamUrl,
            codec: 'cd_ldac',
            extension: 'flac',
            bitrateKbps: 990,
            isCdQuality: true,
          );
        }
      } else if (status == 503 || status == 403) {
        _deezerLosslessCooldownUntil =
            DateTime.now().add(const Duration(minutes: 5));
      }
    } catch (_) {
      _deezerLosslessCooldownUntil =
          DateTime.now().add(const Duration(minutes: 3));
    }
    return null;
  }

  Future<AudioStreamInfo?> _headVerifyMonochromeStream({
    required String streamUrl,
    required int durationMs,
    CancelToken? cancelToken,
    required bool exhaustive,
  }) async {
    final maxTries = exhaustive ? 2 : 1;
    for (var attempt = 0; attempt < maxTries; attempt++) {
      if (cancelToken?.isCancelled ?? false) return null;
      try {
        final head = await _fastDio.head<void>(
          streamUrl,
          cancelToken: cancelToken,
          options: Options(
            headers: _monochromeStreamHeaders,
            receiveTimeout: const Duration(seconds: 6),
            validateStatus: (s) => s != null && s < 500,
          ),
        );
        final status = head.statusCode ?? 0;
        if (status == 200 || status == 206) {
          final contentLen =
              int.tryParse(head.headers.value('content-length') ?? '') ?? 0;
          final contentType =
              (head.headers.value('content-type') ?? '').toLowerCase();
          if (contentType.contains('json') || contentType.contains('html')) {
            return null;
          }
          var bitrateKbps = 990;
          if (contentLen > 100000 && durationMs > 10000) {
            final calc = ((contentLen * 8) / durationMs).round();
            if (calc >= 700 && calc <= 9600) bitrateKbps = calc;
          }
          return AudioStreamInfo(
            url: streamUrl,
            codec: 'cd_ldac',
            extension: 'flac',
            bitrateKbps: bitrateKbps,
            sizeBytes: contentLen > 0 ? contentLen : null,
            isCdQuality: true,
          );
        }
        if (status == 429 && attempt + 1 < maxTries) {
          await Future<void>.delayed(const Duration(milliseconds: 1200));
          continue;
        }
        return null;
      } catch (_) {
        if (cancelToken?.isCancelled ?? false) return null;
        if (attempt + 1 < maxTries) {
          await Future<void>.delayed(const Duration(milliseconds: 800));
        }
      }
    }
    return null;
  }

  Future<AudioStreamInfo?> _resolveFromArchiveLossless({
    required RemoteTrack track,
    required String query,
    CancelToken? cancelToken,
    bool exhaustive = false,
  }) async {
    try {
      final escaped = query.replaceAll('"', '').trim();
      final searchRes = await _fastDio.get<Map<String, dynamic>>(
        'https://archive.org/advancedsearch.php',
        cancelToken: cancelToken,
        queryParameters: {
          'q':
              '($escaped) AND mediatype:audio AND (format:FLAC OR format:WAVE OR format:"Apple Lossless")',
          'fl[]': ['identifier', 'title', 'creator'],
          'rows': exhaustive ? 8 : 3,
          'page': 1,
          'output': 'json',
        },
        options: Options(receiveTimeout: Duration(seconds: exhaustive ? 7 : 3)),
      );
      final docs =
          (searchRes.data?['response']?['docs'] as List<dynamic>?) ?? const [];
      for (final raw in docs.whereType<Map<String, dynamic>>()) {
        final id = raw['identifier']?.toString();
        final title = _firstString(raw['title']) ?? '';
        final creator = _firstString(raw['creator']) ?? '';
        if (id == null || !_isStrongMatch(track, title, creator)) continue;

        final metaRes = await _fastDio.get<Map<String, dynamic>>(
          'https://archive.org/metadata/${Uri.encodeComponent(id)}',
          cancelToken: cancelToken,
          options: Options(
            receiveTimeout: Duration(seconds: exhaustive ? 7 : 3),
          ),
        );
        final files = (metaRes.data?['files'] as List<dynamic>?) ?? const [];
        for (final f in files.whereType<Map<String, dynamic>>()) {
          final name = f['name']?.toString() ?? '';
          final lower = name.toLowerCase();
          if (!(lower.endsWith('.wav') ||
              lower.endsWith('.alac') ||
              lower.endsWith('.m4a') ||
              lower.endsWith('.flac'))) {
            continue;
          }
          if (!_isStrongMatch(track, name, creator)) continue;
          final ext = lower.endsWith('.wav')
              ? 'wav'
              : (lower.endsWith('.flac') ? 'flac' : 'm4a');
          final encodedName =
              name.split('/').map(Uri.encodeComponent).join('/');
          final size = int.tryParse('${f['size'] ?? 0}');
          return AudioStreamInfo(
            url: 'https://archive.org/download/$id/$encodedName',
            codec: 'cd_ldac',
            extension: ext,
            bitrateKbps: 1411,
            sizeBytes: (size != null && size > 0) ? size : null,
            isCdQuality: true,
          );
        }
      }
    } catch (_) {
      if (!(cancelToken?.isCancelled ?? false)) {
        _archiveCooldownUntil = DateTime.now().add(const Duration(minutes: 6));
      }
    }
    return null;
  }

  static List<Map<String, dynamic>> rankTracksMonochromeMatches(
    RemoteTrack target,
    List<Map<String, dynamic>> items, {
    bool noCensure = false,
  }) {
    final expectFull = target.durationMs == 0 || target.durationMs >= 55000;
    final wantTitle = _normalizeTokens(target.title);
    final wantTitleLat = _normalizeTokens(transliterateCyrillic(target.title));
    final rawArtist = target.artist.trim();
    final isRealArtist = rawArtist.isNotEmpty &&
        rawArtist.toLowerCase() != 'локальный трек' &&
        rawArtist.toLowerCase() != 'неизвестный исполнитель';
    final wantArtistVariants = <Set<String>>[];
    if (isRealArtist) {
      wantArtistVariants.add(_normalizeTokens(rawArtist));
      wantArtistVariants.add(_normalizeTokens(transliterateCyrillic(rawArtist)));
      final aliasList = _artistAliases[rawArtist.toLowerCase()];
      if (aliasList != null) {
        for (final alias in aliasList) {
          wantArtistVariants.add(_normalizeTokens(alias));
          wantArtistVariants.add(_normalizeTokens(transliterateCyrillic(alias)));
        }
      }
    }
    final wantLower = target.title.toLowerCase();
    final scored = <({Map<String, dynamic> item, double score})>[];

    for (var i = 0; i < items.length && i < 15; i++) {
      final item = items[i];
      if (item['playable'] == false) continue;

      final durMs = _extractDurationMs(item['duration']);
      if (expectFull && durMs > 0 && durMs < 45000) continue;

      final title = (item['title'] ?? '').toString();
      final artistNames = <String>[];
      if (item['artistNames'] is List) {
        for (final a in item['artistNames'] as List) {
          if (a != null) artistNames.add(a.toString());
        }
      } else if (item['artists'] is List) {
        for (final a in item['artists'] as List) {
          if (a is Map && a['name'] != null) {
            artistNames.add(a['name'].toString());
          }
        }
      } else if (item['artist'] is Map) {
        final n = (item['artist'] as Map)['name']?.toString();
        if (n != null) artistNames.add(n);
      }
      final joinedArtists = artistNames.join(' ');

      final gotTitleTokens = {
        ..._normalizeTokens(title),
        ..._normalizeTokens(transliterateCyrillic(title)),
      };
      final gotAllTokens = {
        ...gotTitleTokens,
        ..._normalizeTokens(joinedArtists),
        ..._normalizeTokens(transliterateCyrillic(joinedArtists)),
      };

      if (wantTitle.isEmpty) continue;

      final tOrig =
          wantTitle.where(gotAllTokens.contains).length / wantTitle.length;
      final tLat = wantTitleLat.isEmpty
          ? 0.0
          : wantTitleLat.where(gotAllTokens.contains).length /
              wantTitleLat.length;
      final bestTitleRatio = tOrig > tLat ? tOrig : tLat;
      if (bestTitleRatio < 0.55) continue;

      var bestArtistRatio = 1.0;
      if (wantArtistVariants.isNotEmpty) {
        bestArtistRatio = 0.0;
        for (final variant in wantArtistVariants) {
          if (variant.isEmpty) continue;
          final r = variant.where(gotAllTokens.contains).length / variant.length;
          if (r > bestArtistRatio) bestArtistRatio = r;
        }
        final exactMultiWordTitle =
            bestTitleRatio >= 0.99 && wantTitle.length >= 2;
        if (bestArtistRatio < 0.45 && !exactMultiWordTitle) continue;
      }

      var penalty = 0.0;
      final lowerTitle = title.toLowerCase();
      for (final tag in [
        'remix',
        'slowed',
        'sped up',
        'speed up',
        'karaoke',
        'instrumental',
        'cover',
        'кавер',
        'минус',
        'live',
      ]) {
        if (lowerTitle.contains(tag) && !wantLower.contains(tag)) {
          penalty += 0.45;
        }
      }

      final rankBonus = i == 0 ? 0.15 : 0.0;
      final explicitFlag = item['explicit'] == true ||
          item['explicit_lyrics'] == true;
      final noCensureDelta = noCensure
          ? NoCensureMatcher.scoreAdjustment(
              title: title,
              artist: joinedArtists,
              explicitFlag: explicitFlag,
              targetQuery: target.title,
            )
          : 0.0;
      final score = bestTitleRatio * 2.2 +
          bestArtistRatio * 1.5 +
          rankBonus +
          noCensureDelta -
          penalty;
      if (score >= 1.8) {
        scored.add((item: item, score: score));
      }
    }

    scored.sort((a, b) => b.score.compareTo(a.score));
    return scored.map((e) => e.item).toList();
  }

  static int _extractDurationMs(dynamic raw) {
    if (raw is! num) return 0;
    final val = raw.toDouble();
    if (val <= 0) return 0;
    return val > 1000 ? val.round() : (val * 1000).round();
  }

  bool _looksLikeAudioFile(File file) {
    try {
      final raf = file.openSync();
      try {
        final b = raf.readSync(12);
        if (b.length < 4) return false;
        if (b[0] == 0x7B || b[0] == 0x3C) return false;
        return true;
      } finally {
        raf.closeSync();
      }
    } catch (_) {
      return false;
    }
  }

  bool _isStrongMatch(RemoteTrack target, String gotTitle, String gotArtist) {
    final wantTitle = _normalizeTokens(target.title);
    final wantArtist = _normalizeTokens(
      target.artist == 'Локальный трек' ? '' : target.artist,
    );
    if (wantTitle.isEmpty) return false;
    final gotAll = {
      ..._normalizeTokens(gotTitle),
      ..._normalizeTokens(gotArtist),
      ..._normalizeTokens(transliterateCyrillic(gotTitle)),
      ..._normalizeTokens(transliterateCyrillic(gotArtist)),
    };
    final wantTitleLat = _normalizeTokens(transliterateCyrillic(target.title));
    final tOrig = wantTitle.where(gotAll.contains).length / wantTitle.length;
    final tLat = wantTitleLat.isEmpty
        ? 0.0
        : wantTitleLat.where(gotAll.contains).length / wantTitleLat.length;
    if ((tOrig > tLat ? tOrig : tLat) < 0.65) return false;
    if (wantArtist.isNotEmpty) {
      final wantArtistLat =
          _normalizeTokens(transliterateCyrillic(target.artist));
      final aOrig =
          wantArtist.where(gotAll.contains).length / wantArtist.length;
      final aLat = wantArtistLat.isEmpty
          ? 0.0
          : wantArtistLat.where(gotAll.contains).length / wantArtistLat.length;
      if ((aOrig > aLat ? aOrig : aLat) < 0.55) return false;
    }
    return true;
  }

  static List<String> buildQueryVariants(
    RemoteTrack track, {
    bool noCensure = false,
  }) {
    final variants = <String>{};
    final rawArtist = track.artist.trim();
    final rawTitle = track.title.trim();
    final hasArtist = rawArtist.isNotEmpty &&
        rawArtist.toLowerCase() != 'локальный трек' &&
        rawArtist.toLowerCase() != 'неизвестный исполнитель';

    String clean(String s) => s
        .replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ' ')
        .replaceAll(
          RegExp(r'\b(feat\.?|ft\.?|prod\.?)\b', caseSensitive: false),
          ' ',
        )
        .replaceAll(RegExp(r'[^a-zA-Zа-яА-ЯёЁ0-9\s\-]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    final cleanArtist = hasArtist ? clean(rawArtist) : '';
    final cleanTitle = clean(rawTitle);

    if (noCensure && cleanTitle.isNotEmpty) {
      final base = [if (cleanArtist.isNotEmpty) cleanArtist, cleanTitle].join(' ');
      if (NoCensureMatcher.hasCyrillic(base)) {
        variants.add('$base без цензуры');
        variants.add('$base explicit');
      } else {
        variants.add('$base explicit');
        variants.add('$base uncensored');
      }
    }

    if (cleanArtist.isNotEmpty && cleanTitle.isNotEmpty) {
      variants.add('$cleanArtist $cleanTitle');
      final aliases = _artistAliases[rawArtist.toLowerCase()];
      if (aliases != null) {
        for (final alias in aliases) {
          variants.add('$alias $cleanTitle');
        }
      }
      final lat = transliterateCyrillic('$cleanArtist $cleanTitle');
      if (lat.toLowerCase() != '$cleanArtist $cleanTitle'.toLowerCase()) {
        variants.add(lat);
      }
    }
    if (hasArtist && rawTitle.isNotEmpty) {
      final combined = '$rawArtist $rawTitle'.trim();
      if (combined.isNotEmpty) variants.add(combined);
    }
    if (cleanTitle.isNotEmpty) {
      variants.add(cleanTitle);
      final latTitle = transliterateCyrillic(cleanTitle);
      if (latTitle.toLowerCase() != cleanTitle.toLowerCase()) {
        variants.add(latTitle);
      }
    } else if (rawTitle.isNotEmpty) {
      variants.add(rawTitle);
    }
    return variants.toList();
  }

  static String transliterateCyrillic(String input) {
    const map = <String, String>{
      'а': 'a', 'б': 'b', 'в': 'v', 'г': 'g', 'д': 'd', 'е': 'e', 'ё': 'e',
      'ж': 'zh', 'з': 'z', 'и': 'i', 'й': 'y', 'к': 'k', 'л': 'l', 'м': 'm',
      'н': 'n', 'о': 'o', 'п': 'p', 'р': 'r', 'с': 's', 'т': 't', 'у': 'u',
      'ф': 'f', 'х': 'kh', 'ц': 'ts', 'ч': 'ch', 'ш': 'sh', 'щ': 'shch',
      'ъ': '', 'ы': 'y', 'ь': '', 'э': 'e', 'ю': 'yu', 'я': 'ya',
    };
    final buf = StringBuffer();
    for (final rune in input.runes) {
      final ch = String.fromCharCode(rune);
      final mapped = map[ch.toLowerCase()];
      buf.write(mapped ?? ch);
    }
    return buf.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static Set<String> _normalizeTokens(String text) {
    final cleaned = text
        .toLowerCase()
        .replaceAll('ё', 'е')
        .replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'[^a-zа-я0-9]+'), ' ')
        .trim();
    if (cleaned.isEmpty) return const {};
    return cleaned.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toSet();
  }

  String? _firstString(dynamic value) {
    if (value is String && value.trim().isNotEmpty) return value.trim();
    if (value is List && value.isNotEmpty) return value.first?.toString().trim();
    return null;
  }

  void _deleteIfExists(String path) {
    final file = File(path);
    if (file.existsSync()) {
      try {
        file.deleteSync();
      } catch (_) {}
    }
  }

  void dispose() {
    _fastDio.close(force: true);
    _downloadDio.close(force: true);
  }
}

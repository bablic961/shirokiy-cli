import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../audio/audio_spectrum_service.dart';
import '../audio/equalizer_presets.dart';
import '../audio/mpv_ffi_engine.dart';
import '../core/models.dart';
import '../db/library_db.dart';
import '../services/catalog_service.dart';
import '../services/cd_ldac_resolver.dart';
import '../services/download_service.dart';
import '../services/lyrics_service.dart';
import '../services/now_playing_exporter.dart';
import '../services/wave_service.dart';

/// Stateful playback, queue, equalizer, No Censure, My Wave, lyrics, and
/// library controller shared by both one-shot CLI subcommands and REPL mode.
class PlayerController {
  PlayerController({
    required LibraryProfile initialProfile,
    AudioQualityMode? overrideQuality,
    CliDesignTheme? overrideTheme,
    String? overrideDbPath,
    String? overrideNowPlayingDir,
    MpvFfiEngine? engine,
    LyricsService? lyricsService,
    AudioSpectrumSource? spectrumService,
  })  : _profile = initialProfile,
        _overrideDbPath = overrideDbPath,
        _nowPlayingWriteAllowed =
            overrideNowPlayingDir != null || overrideDbPath == null,
        _nowPlayingExporter =
            NowPlayingExporter(overrideDir: overrideNowPlayingDir),
        _engine = engine {
    _db = LibraryDb(profile: initialProfile, overrideDbPath: overrideDbPath);
    _cdResolver = CdLdacResolver();
    _catalog = CatalogService(
      yandexTokenProvider: () => yandexToken,
      vkTokenProvider: () => vkToken,
    );
    _lyricsService = lyricsService ?? LyricsService();
    _spectrumService = spectrumService ?? AudioSpectrumService();
    _waveService = WaveService(db: _db);
    _downloadService = DownloadService(
      db: _db,
      cdResolver: _cdResolver,
      catalog: _catalog,
    );
    _loadSettings(overrideQuality: overrideQuality, overrideTheme: overrideTheme);
  }

  static const Duration _streamCacheTtl = Duration(minutes: 15);

  LibraryProfile _profile;
  final String? _overrideDbPath;
  final bool _nowPlayingWriteAllowed;
  final NowPlayingExporter _nowPlayingExporter;
  late LibraryDb _db;
  late WaveService _waveService;
  late DownloadService _downloadService;
  late final CdLdacResolver _cdResolver;
  late final CatalogService _catalog;
  late final LyricsService _lyricsService;
  late final AudioSpectrumSource _spectrumService;
  MpvFfiEngine? _engine;
  Timer? _tickTimer;
  Timer? _prefetchTimer;
  bool _disposed = false;
  String? _lastResolvedStreamUrl;

  // Settings
  AudioQualityMode qualityMode = AudioQualityMode.ldac;
  CliDesignTheme designTheme = CliDesignTheme.liquidGlass;
  double volume = 0.85;
  double speed = 1.0;
  int crossfadeSec = 0;
  bool eqEnabled = false;
  String eqPresetId = 'flat';
  List<double> eqGains = List<double>.filled(10, 0.0);
  double eqPreampDb = 0.0;
  bool normalizeLoudness = false;
  bool trimSilence = false;
  String audioBackend = 'wasapi';
  String audioDevice = 'auto';
  bool wasapiExclusive = false;
  String yandexToken = '';
  String vkToken = '';
  String searchSourceMode = 'auto';
  List<String> customScanFolders = const [];
  int lyricsOffsetMs = 0;
  bool exportNowPlaying = true;
  bool globalMediaKeys = true;

  // Playback / queue state
  final List<Track> queue = [];
  final List<Track> _originalQueue = [];
  int currentIndex = -1;
  bool isPlaying = false;
  bool isResolving = false;
  bool isMuted = false;
  bool isBuffering = false;
  int bufferedMs = 0;
  double? liveBitrateKbps;
  RepeatMode repeatMode = RepeatMode.off;
  bool shuffle = false;
  int positionMs = 0;
  int durationMs = 0;
  int? loopAMs;
  int? loopBMs;
  DateTime? sleepUntil;
  bool sleepEndOfTrack = false;
  String? currentStreamLabel;
  String? liveIcyTitle;
  String? lastError;

  bool _recordedCurrentPlay = false;
  int _playGen = 0;
  bool _advancing = false;
  bool _crossfadingOut = false;
  int _eofZeroTicks = 0;
  bool _sawActivePlayback = false;
  bool _eofClearedSinceLoad = false;
  DateTime _lastLoadAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastExportAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _needsEngineLoadOnResume = false;
  int _pendingRestoreSeekMs = 0;
  int _pendingSeekAfterLoadMs = 0;
  String? _savedActiveTabName;
  String? _savedStageViewName;

  final Map<String, ({AudioStreamInfo stream, DateTime expiresAt})>
      _streamCache = {};

  // Contextual numbered views for fast REPL actions (`p 1`, `d 2`, `1`).
  List<Track> contextLocalTracks = const [];
  List<RemoteTrack> contextRemoteTracks = const [];
  List<RemoteArtist> contextArtists = const [];
  List<RemoteAlbum> contextAlbums = const [];
  List<RemotePlaylist> contextRemotePlaylists = const [];
  List<Playlist> contextPlaylists = const [];
  RemoteArtist? currentArtist;
  RemoteAlbum? currentAlbum;
  Playlist? currentPlaylist;

  LibraryProfile get profile => _profile;
  LibraryDb get db => _db;
  CatalogService get catalog => _catalog;
  CdLdacResolver get cdResolver => _cdResolver;
  WaveService get waveService => _waveService;
  LyricsService get lyricsService => _lyricsService;
  AudioSpectrumSource get spectrumService => _spectrumService;
  String? get lastResolvedStreamUrl => _lastResolvedStreamUrl;
  DownloadService get downloadService => _downloadService;
  NowPlayingExporter get nowPlayingExporter => _nowPlayingExporter;
  bool get isLiveStream => currentTrack?.isStreamUrl ?? false;
  Track? get currentTrack =>
      (currentIndex >= 0 && currentIndex < queue.length)
          ? queue[currentIndex]
          : null;

  bool get isNextTrackPreloaded {
    final nextIdx = _nextQueueIndex();
    if (nextIdx == null) return false;
    final nextTrack = queue[nextIdx];
    if (nextTrack.isStreamUrl) return false;
    return _getCachedStream(nextTrack) != null;
  }

  Duration? get sleepRemaining {
    final target = sleepUntil;
    if (target == null) return null;
    final rem = target.difference(DateTime.now());
    return rem.isNegative ? Duration.zero : rem;
  }

  void Function(String message)? onEvent;

  void _loadSettings({
    AudioQualityMode? overrideQuality,
    CliDesignTheme? overrideTheme,
  }) {
    final savedQuality =
        AudioQualityMode.fromInput(_db.getSetting('audio_quality_mode'));
    qualityMode = overrideQuality ?? savedQuality ?? AudioQualityMode.ldac;
    designTheme = overrideTheme ??
        CliDesignTheme.fromInput(_db.getSetting('ui_design_theme'));
    volume =
        (double.tryParse(_db.getSetting('cli_volume') ?? '') ?? 0.85).clamp(0.05, 1.0);
    speed =
        (double.tryParse(_db.getSetting('playback_speed') ?? '') ?? 1.0).clamp(0.5, 2.5);
    crossfadeSec =
        (int.tryParse(_db.getSetting('crossfade_sec') ?? '') ?? 0).clamp(0, 12);
    eqEnabled = _db.getSetting('eq_enabled') == '1';
    eqPresetId = _db.getSetting('eq_preset_id') ?? 'flat';
    eqPreampDb =
        (double.tryParse(_db.getSetting('eq_preamp') ?? '') ?? 0.0).clamp(-12.0, 12.0);
    normalizeLoudness = _db.getSetting('normalize_loudness') == '1';
    trimSilence = _db.getSetting('trim_silence') == '1';
    shuffle = _db.getSetting('cli_shuffle') == '1';
    final savedBackend = _db.getSetting('cli_audio_backend')?.trim().toLowerCase();
    audioBackend = savedBackend == 'openal' ? 'openal' : 'wasapi';
    audioDevice = _db.getSetting('cli_audio_device') ?? 'auto';
    wasapiExclusive = _db.getSetting('cli_wasapi_exclusive') == '1';
    yandexToken = (_db.getSetting('yandex_music_token') ?? '').trim();
    vkToken = (_db.getSetting('vk_music_token') ?? '').trim();
    searchSourceMode =
        (_db.getSetting('cli_search_source') ?? 'auto').trim().toLowerCase();
    lyricsOffsetMs =
        (int.tryParse(_db.getSetting('cli_lyrics_offset_ms') ?? '') ?? 0)
            .clamp(-10000, 10000);
    final rawExport = _db.getSetting('cli_export_now_playing');
    exportNowPlaying = rawExport == null ? true : rawExport == '1';
    final rawMediaKeys = _db.getSetting('cli_global_media_keys');
    globalMediaKeys = rawMediaKeys == null ? true : rawMediaKeys == '1';
    final rawFolders = (_db.getSetting('local_scan_folders') ?? '').trim();
    if (rawFolders.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawFolders);
        if (decoded is List) {
          customScanFolders = decoded
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList();
        }
      } catch (_) {}
    } else {
      customScanFolders = const [];
    }

    final rawGains = _db.getSetting('eq_gains');
    if (rawGains != null && rawGains.isNotEmpty) {
      try {
        final decoded = (jsonDecode(rawGains) as List)
            .whereType<num>()
            .map((e) => e.toDouble().clamp(-12.0, 12.0))
            .toList();
        if (decoded.length == 10) eqGains = decoded;
      } catch (_) {}
    }
  }

  void switchProfile(LibraryProfile newProfile) {
    if (newProfile == _profile && _overrideDbPath == null) return;
    _db.close();
    _profile = newProfile;
    _db = LibraryDb(profile: newProfile, overrideDbPath: _overrideDbPath);
    _waveService = WaveService(db: _db);
    _downloadService = DownloadService(
      db: _db,
      cdResolver: _cdResolver,
      catalog: _catalog,
    );
    _loadSettings();
  }

  void setQualityMode(AudioQualityMode mode) {
    qualityMode = mode;
    _db.setSetting('audio_quality_mode', mode.storageValue);
    _db.setSetting('prefer_cd_ldac', mode.usesCdLdac ? '1' : '0');
  }

  void setYandexToken(String token) {
    yandexToken = token.trim();
    _db.setSetting('yandex_music_token', yandexToken);
  }

  void setVkToken(String token) {
    vkToken = token.trim();
    _db.setSetting('vk_music_token', vkToken);
  }

  void setSearchSourceMode(String mode) {
    searchSourceMode = mode.trim().toLowerCase();
    _db.setSetting('cli_search_source', searchSourceMode);
  }

  void setCustomScanFolders(List<String> folders) {
    customScanFolders = folders
        .map((f) => f.trim())
        .where((f) => f.isNotEmpty)
        .toSet()
        .toList();
    _db.setSetting('local_scan_folders', jsonEncode(customScanFolders));
  }

  void setTheme(CliDesignTheme theme) {
    designTheme = theme;
    _db.setSetting('ui_design_theme', theme.storageValue);
  }

  void adjustLyricsOffset(int deltaMs) {
    lyricsOffsetMs = (lyricsOffsetMs + deltaMs).clamp(-10000, 10000);
    _db.setSetting('cli_lyrics_offset_ms', '$lyricsOffsetMs');
  }

  void resetLyricsOffset() {
    lyricsOffsetMs = 0;
    _db.setSetting('cli_lyrics_offset_ms', '0');
  }

  void setExportNowPlaying(bool enabled) {
    exportNowPlaying = enabled;
    _db.setSetting('cli_export_now_playing', enabled ? '1' : '0');
    if (!enabled) {
      _clearNowPlaying();
    } else {
      _exportNowPlayingNow(force: true);
    }
  }

  void setGlobalMediaKeys(bool enabled) {
    globalMediaKeys = enabled;
    _db.setSetting('cli_global_media_keys', enabled ? '1' : '0');
  }

  void setSleepMinutes(int minutes) {
    if (minutes <= 0) {
      sleepUntil = null;
      sleepEndOfTrack = false;
      return;
    }
    sleepEndOfTrack = false;
    sleepUntil = DateTime.now().add(Duration(minutes: minutes));
  }

  void cycleSleepTimer() {
    if (sleepEndOfTrack) {
      sleepEndOfTrack = false;
      sleepUntil = null;
      return;
    }
    final target = sleepUntil;
    if (target == null) {
      setSleepMinutes(15);
      return;
    }
    final remSec = target.difference(DateTime.now()).inSeconds;
    if (remSec <= 16 * 60) {
      setSleepMinutes(30);
    } else if (remSec <= 31 * 60) {
      setSleepMinutes(45);
    } else if (remSec <= 46 * 60) {
      setSleepMinutes(60);
    } else {
      sleepUntil = null;
      sleepEndOfTrack = true;
    }
  }

  List<({String name, String description})> listAudioDevices() {
    if (_engine != null) return _engine!.listAudioDevices();
    try {
      return _ensureEngine().listAudioDevices();
    } catch (_) {
      return const [(name: 'auto', description: 'Авто (система)')];
    }
  }

  void setAudioDevice(String device) {
    audioDevice = device.trim().isEmpty ? 'auto' : device.trim();
    _db.setSetting('cli_audio_device', audioDevice);
    if (_engine != null) {
      _engine!.setAudioDevice(audioDevice);
      if (currentTrack != null && isPlaying) {
        try {
          _engine!.command(['ao-reload']);
        } catch (_) {}
      }
    }
  }

  void setWasapiExclusive(bool enabled) {
    wasapiExclusive = enabled;
    _db.setSetting('cli_wasapi_exclusive', enabled ? '1' : '0');
    if (_engine != null) {
      _engine!.setWasapiExclusive(enabled);
      if (currentTrack != null && isPlaying) {
        reloadAudioOutput();
      }
    }
  }

  void setAudioBackend(String backend) {
    audioBackend = backend.trim().toLowerCase() == 'openal' ? 'openal' : 'wasapi';
    _db.setSetting('cli_audio_backend', audioBackend);
    if (_engine != null) {
      _engine!.setAudioBackend(audioBackend);
      reloadAudioOutput();
    }
  }

  void reloadAudioOutput() {
    if (_engine != null && currentTrack != null) {
      try {
        _engine!.command(['ao-reload']);
      } catch (_) {}
    }
  }

  MpvFfiEngine _ensureEngine() {
    if (_engine != null) return _engine!;
    final eng = MpvFfiEngine.create();
    eng.setAudioBackend(audioBackend);
    eng.setAudioDevice(audioDevice);
    eng.setWasapiExclusive(wasapiExclusive);
    eng.setVolume(volume);
    eng.setMuted(isMuted);
    eng.setSpeed(speed);
    eng.setEqualizer(
      enabled: eqEnabled,
      bandGainsDb: eqGains,
      preampDb: eqPreampDb,
      normalizeLoudness: normalizeLoudness,
      trimSilence: trimSilence,
    );
    _engine = eng;
    _startTicker();
    return eng;
  }

  void _startTicker() {
    _tickTimer?.cancel();
    _tickTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      try {
        _onTickerTick();
      } catch (_) {}
    });
  }

  void _onTickerTick() {
      if (_disposed) return;
      final eng = _engine;
      if (eng == null || currentTrack == null || isResolving) return;

      final isIdle = eng.isIdle;
      final isEof = eng.isEof;
      final rawPos = eng.positionMsOrNull;
      final dur = eng.durationMs;
      if (!isEof) {
        _eofClearedSinceLoad = true;
      }
      if (!isIdle && rawPos != null) {
        positionMs = rawPos;
        if (rawPos > 0 || dur > 0) {
          _sawActivePlayback = true;
        }
      }
      if (dur > 0) durationMs = dur;

      if (_pendingSeekAfterLoadMs > 0 &&
          !isIdle &&
          (dur > 0 || rawPos != null) &&
          !currentTrack!.isStreamUrl) {
        final seekTarget = durationMs > 0
            ? _pendingSeekAfterLoadMs.clamp(0, durationMs)
            : _pendingSeekAfterLoadMs;
        _pendingSeekAfterLoadMs = 0;
        eng.seekMs(seekTarget);
        positionMs = seekTarget;
      }

      try {
        isBuffering = eng.isBuffering;
        bufferedMs = eng.cacheDurationMs;
        final br = eng.audioBitrateKbps;
        if (br != null && br > 0) {
          liveBitrateKbps = br;
        }
      } catch (_) {}

      // Poll live ICY track metadata for internet radio streams.
      var icyChanged = false;
      if (currentTrack!.isStreamUrl) {
        final rawIcy = eng.getPropertyString('metadata/by-key/icy-title') ??
            eng.getPropertyString('media-title');
        if (rawIcy != null) {
          final cleaned = rawIcy.trim();
          if (cleaned.isNotEmpty &&
              !cleaned.startsWith('http://') &&
              !cleaned.startsWith('https://')) {
            if (liveIcyTitle != cleaned) {
              liveIcyTitle = cleaned;
              icyChanged = true;
            }
          }
        }
      }

      _exportNowPlayingNow(force: icyChanged);

      // Record play once after >= 3 seconds of actual listening (skip live streams).
      if (!_recordedCurrentPlay &&
          isPlaying &&
          !currentTrack!.isStreamUrl &&
          positionMs >= 3000) {
        _recordedCurrentPlay = true;
        _db.recordPlay(currentTrack!);
      }

      // A-B Loop jump
      if (isPlaying &&
          loopAMs != null &&
          loopBMs != null &&
          loopBMs! > loopAMs! + 400 &&
          positionMs >= loopBMs!) {
        eng.seekMs(loopAMs!);
        positionMs = loopAMs!;
      }

      // Sleep timer wall clock
      if (sleepUntil != null && DateTime.now().isAfter(sleepUntil!)) {
        sleepUntil = null;
        pause();
        onEvent?.call('Таймер сна сработал — воспроизведение на паузе.');
        return;
      }

      // Crossfade out near track end
      if (crossfadeSec > 0 &&
          isPlaying &&
          durationMs > (crossfadeSec + 3) * 1000 &&
          !_crossfadingOut) {
        final remaining = durationMs - positionMs;
        if (remaining > 0 && remaining <= crossfadeSec * 1000) {
          _crossfadingOut = true;
          final ratio = (remaining / (crossfadeSec * 1000)).clamp(0.15, 1.0);
          eng.setVolume(volume * ratio);
        }
      } else if (_crossfadingOut && durationMs > 0) {
        final remaining = durationMs - positionMs;
        if (remaining > 0 && remaining <= crossfadeSec * 1000) {
          final ratio = (remaining / (crossfadeSec * 1000)).clamp(0.05, 1.0);
          eng.setVolume(volume * ratio);
        }
      }

      // Auto-advance on EOF / idle end-of-track (never auto-skip live radio).
      final sinceLoadMs = DateTime.now().difference(_lastLoadAt).inMilliseconds;
      final reachedEof = (_eofClearedSinceLoad && isEof) ||
          (_sawActivePlayback && isIdle) ||
          (_sawActivePlayback && sinceLoadMs > 1500 && isEof);
      if (!currentTrack!.isStreamUrl &&
          !_advancing &&
          isPlaying &&
          reachedEof) {
        _eofZeroTicks++;
        if (_eofZeroTicks >= 1) {
          _eofZeroTicks = 0;
          _advancing = true;
          _guardAsyncPlay(
            _onTrackCompleted().whenComplete(() => _advancing = false),
          );
        }
      } else {
        _eofZeroTicks = 0;
      }
  }

  void _guardAsyncPlay(Future<void> fut) {
    unawaited(
      fut.catchError((Object e) {
        if (_disposed) return;
        lastError = e.toString();
        isPlaying = false;
        isResolving = false;
        onEvent?.call('Ошибка воспроизведения: $e');
      }),
    );
  }

  Future<void> _onTrackCompleted() async {
    if (sleepEndOfTrack) {
      sleepEndOfTrack = false;
      pause();
      onEvent?.call('Трек завершён — сработал таймер сна.');
      return;
    }
    if (repeatMode == RepeatMode.one && currentTrack != null) {
      await _loadIndex(currentIndex, autoPlay: true);
      return;
    }
    if (queue.isEmpty) {
      isPlaying = false;
      positionMs = 0;
      _engine?.setVolume(volume);
      return;
    }
    var nextIdx = currentIndex + 1;
    if (nextIdx >= queue.length) {
      if (repeatMode == RepeatMode.all) {
        nextIdx = 0;
      } else {
        isPlaying = false;
        positionMs = 0;
        _engine?.setVolume(volume);
        return;
      }
    }

    var attempts = 0;
    final maxAttempts = min(3, queue.length);
    while (attempts < maxAttempts) {
      final skippedTitle = queue[nextIdx].title;
      try {
        await _loadIndex(nextIdx, autoPlay: true);
        return;
      } catch (e) {
        attempts++;
        onEvent?.call('Пропуск «$skippedTitle»: $e');
        final cand = nextIdx + 1;
        if (cand < queue.length) {
          nextIdx = cand;
        } else if (repeatMode == RepeatMode.all) {
          nextIdx = 0;
        } else {
          break;
        }
      }
    }
    isPlaying = false;
    positionMs = 0;
    _engine?.setVolume(volume);
  }

  Future<void> triggerTrackCompletedForTest() => _onTrackCompleted();

  // ==================== PLAYBACK & QUEUE ====================

  Future<void> playTracks(
    List<Track> tracks, {
    int index = 0,
    bool? shuffleOverride,
  }) async {
    if (tracks.isEmpty) return;
    _originalQueue
      ..clear()
      ..addAll(tracks);
    queue
      ..clear()
      ..addAll(tracks);
    final useShuffle = shuffleOverride ?? shuffle;
    if (shuffleOverride != null && shuffleOverride != shuffle) {
      shuffle = shuffleOverride;
      _db.setSetting('cli_shuffle', shuffle ? '1' : '0');
    }
    if (useShuffle && tracks.length > 1) {
      final first = queue.removeAt(index.clamp(0, tracks.length - 1));
      queue.shuffle(Random());
      queue.insert(0, first);
      currentIndex = 0;
    } else {
      currentIndex = index.clamp(0, queue.length - 1);
    }
    await _loadIndex(currentIndex, autoPlay: true);
  }

  Future<void> playTracksShuffled(List<Track> tracks) async {
    if (tracks.isEmpty) return;
    shuffle = true;
    _db.setSetting('cli_shuffle', '1');
    _originalQueue
      ..clear()
      ..addAll(tracks);
    queue
      ..clear()
      ..addAll(tracks);
    if (queue.length > 1) {
      queue.shuffle(Random());
    }
    currentIndex = 0;
    await _loadIndex(0, autoPlay: true);
  }

  Future<void> playRemoteQueue(
    List<RemoteTrack> remotes, {
    int index = 0,
    String? fallbackAlbum,
    String? fallbackArt,
    bool? shuffleOverride,
  }) async {
    final mapped = remotes
        .map(
          (r) => r.toQueuedTrack(
            fallbackAlbum: fallbackAlbum,
            fallbackArt: fallbackArt,
          ),
        )
        .toList();
    await playTracks(mapped, index: index, shuffleOverride: shuffleOverride);
  }

  Future<void> playRemoteQueueShuffled(
    List<RemoteTrack> remotes, {
    String? fallbackAlbum,
    String? fallbackArt,
  }) async {
    final mapped = remotes
        .map(
          (r) => r.toQueuedTrack(
            fallbackAlbum: fallbackAlbum,
            fallbackArt: fallbackArt,
          ),
        )
        .toList();
    await playTracksShuffled(mapped);
  }

  Future<void> playLiveStream({
    required String id,
    required String title,
    required String genre,
    required String streamUrl,
    String? bitrateLabel,
    String? artworkUrl,
  }) async {
    final isFlac = bitrateLabel?.toUpperCase().contains('FLAC') ?? false;
    final track = Track(
      id: 'radio_$id',
      title: title,
      artist: genre,
      album: bitrateLabel ?? 'LIVE Радио',
      filePath: streamUrl,
      artworkPath: artworkUrl,
      durationMs: 0,
      bitrateKbps: isFlac ? 1411 : 320,
      sourceUrl: streamUrl,
      addedAt: DateTime.now(),
    );
    await playTracks([track], index: 0);
  }

  Future<void> jumpTo(int index) async {
    if (index < 0 || index >= queue.length) {
      throw RangeError('Индекс очереди вне диапазона (1..${queue.length})');
    }
    await _loadIndex(index, autoPlay: true);
  }

  Future<void> next() async {
    if (queue.isEmpty) return;
    final nxt = currentIndex + 1;
    if (nxt < queue.length) {
      await _loadIndex(nxt, autoPlay: true);
    } else if (repeatMode == RepeatMode.all) {
      await _loadIndex(0, autoPlay: true);
    }
  }

  Future<void> previous() async {
    if (queue.isEmpty) return;
    if (positionMs > 4000) {
      seekMs(0);
      return;
    }
    final prev = currentIndex - 1;
    if (prev >= 0) {
      await _loadIndex(prev, autoPlay: true);
    } else if (repeatMode == RepeatMode.all) {
      await _loadIndex(queue.length - 1, autoPlay: true);
    } else {
      seekMs(0);
    }
  }

  void enqueueNext(Track track) {
    if (queue.isEmpty || currentIndex < 0) {
      _guardAsyncPlay(playTracks([track]));
      return;
    }
    queue.insert((currentIndex + 1).clamp(0, queue.length), track);
  }

  void enqueueEnd(Track track) {
    if (queue.isEmpty) {
      _guardAsyncPlay(playTracks([track]));
      return;
    }
    queue.add(track);
  }

  void toggleMute() {
    isMuted = !isMuted;
    _engine?.setMuted(isMuted);
  }

  void removeFromQueue(int index) {
    if (index < 0 || index >= queue.length) return;
    final removed = queue.removeAt(index);
    final origIdx = _originalQueue.indexWhere((t) => t.id == removed.id);
    if (origIdx >= 0) {
      _originalQueue.removeAt(origIdx);
    }

    if (queue.isEmpty) {
      stop();
      currentIndex = -1;
      return;
    }

    if (index < currentIndex) {
      currentIndex -= 1;
      return;
    }

    if (index == currentIndex) {
      currentIndex = currentIndex.clamp(0, queue.length - 1);
      if (isPlaying) {
        _guardAsyncPlay(_loadIndex(currentIndex, autoPlay: true));
      } else {
        _playGen++;
        _prefetchTimer?.cancel();
        _engine?.stop();
        isPlaying = false;
        isBuffering = false;
        bufferedMs = 0;
        liveBitrateKbps = null;
        positionMs = 0;
        durationMs = currentTrack?.durationMs ?? 0;
        currentStreamLabel = null;
        liveIcyTitle = null;
        _needsEngineLoadOnResume = currentTrack != null;
        _pendingRestoreSeekMs = 0;
      }
    }
  }

  bool moveQueueItem(int fromIndex, int toIndex) {
    if (fromIndex < 0 ||
        fromIndex >= queue.length ||
        toIndex < 0 ||
        toIndex >= queue.length) {
      return false;
    }
    if (fromIndex == toIndex) return true;

    final prevCur = currentIndex;
    final item = queue.removeAt(fromIndex);
    queue.insert(toIndex, item);

    if (prevCur == fromIndex) {
      currentIndex = toIndex;
    } else if (fromIndex < prevCur && toIndex >= prevCur) {
      currentIndex = prevCur - 1;
    } else if (fromIndex > prevCur && toIndex <= prevCur) {
      currentIndex = prevCur + 1;
    }

    if (!shuffle) {
      _originalQueue
        ..clear()
        ..addAll(queue);
    }
    return true;
  }

  void clearQueue({bool keepCurrent = true}) {
    if (queue.isEmpty) return;
    if (keepCurrent && currentTrack != null) {
      final cur = currentTrack!;
      queue
        ..clear()
        ..add(cur);
      _originalQueue
        ..clear()
        ..add(cur);
      currentIndex = 0;
      return;
    }
    queue.clear();
    _originalQueue.clear();
    currentIndex = -1;
    currentStreamLabel = null;
    liveIcyTitle = null;
    stop();
  }

  Playlist? saveQueueAsPlaylist(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || queue.isEmpty) return null;
    final eligible = queue.where((t) => !t.isStreamUrl).toList();
    if (eligible.isEmpty) return null;

    final pl = _db.createPlaylist(name: trimmed);
    final existingById = <String, Track>{
      for (final t in _db.getAllTracks()) t.id: t,
    };
    final existingByPath = <String, Track>{
      for (final t in existingById.values) t.filePath: t,
    };

    var added = 0;
    final seenIds = <String>{};
    for (final track in eligible) {
      var targetId = track.id;
      if (existingById.containsKey(track.id)) {
        targetId = track.id;
      } else if (existingByPath.containsKey(track.filePath)) {
        targetId = existingByPath[track.filePath]!.id;
      } else {
        _db.upsertTrack(track);
        existingById[track.id] = track;
        existingByPath[track.filePath] = track;
      }
      if (seenIds.add(targetId)) {
        _db.addTrackToPlaylist(pl.id, targetId);
        added++;
      }
    }

    return Playlist(
      id: pl.id,
      name: pl.name,
      description: pl.description,
      artworkPath: pl.artworkPath,
      createdAt: pl.createdAt,
      updatedAt: DateTime.now(),
      trackCount: added,
    );
  }

  void saveSession({String? activeTabName, String? stageViewName}) {
    if (_disposed) return;
    if (activeTabName != null) _savedActiveTabName = activeTabName;
    if (stageViewName != null) _savedStageViewName = stageViewName;

    try {
      final int start;
      final List<Track> slice;
      final int savedIdx;
      if (queue.length <= 200) {
        start = 0;
        slice = List<Track>.from(queue);
        savedIdx = currentIndex;
      } else {
        start = max(0, min(currentIndex - 50, queue.length - 200));
        slice = queue.sublist(start, min(queue.length, start + 200));
        savedIdx = (currentIndex - start).clamp(-1, slice.length - 1);
      }

      final payload = <String, dynamic>{
        'version': 1,
        'currentIndex': savedIdx,
        'positionMs': positionMs < 0 ? 0 : positionMs,
        'activeTabName': _savedActiveTabName,
        'stageViewName': _savedStageViewName,
        'savedAt': DateTime.now().toUtc().toIso8601String(),
        'queue': [
          for (final t in slice)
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
      _db.setSetting('cli_last_session_v1', jsonEncode(payload));
    } catch (_) {}
  }

  ({bool restored, String? activeTabName, String? stageViewName}) restoreSession({
    bool autoPlay = false,
  }) {
    if (_disposed) {
      return (restored: false, activeTabName: null, stageViewName: null);
    }
    try {
      final raw = _db.getSetting('cli_last_session_v1');
      if (raw == null || raw.trim().isEmpty) {
        return (restored: false, activeTabName: null, stageViewName: null);
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return (restored: false, activeTabName: null, stageViewName: null);
      }

      final tabName = decoded['activeTabName']?.toString();
      final stageName = decoded['stageViewName']?.toString();
      _savedActiveTabName = tabName;
      _savedStageViewName = stageName;

      final rawQueue = decoded['queue'];
      if (rawQueue is! List || rawQueue.isEmpty) {
        return (restored: false, activeTabName: tabName, stageViewName: stageName);
      }

      final restoredTracks = <Track>[];
      for (final item in rawQueue) {
        if (item is! Map) continue;
        final id = item['id']?.toString() ?? '';
        final title = item['title']?.toString() ?? '';
        final artist = item['artist']?.toString() ?? '';
        final filePath = item['filePath']?.toString() ?? '';
        if (id.isEmpty || title.isEmpty || filePath.isEmpty) continue;
        restoredTracks.add(
          Track(
            id: id,
            title: title,
            artist: artist,
            album: item['album']?.toString(),
            filePath: filePath,
            artworkPath: item['artworkPath']?.toString(),
            durationMs: (item['durationMs'] as num?)?.toInt() ?? 0,
            bitrateKbps: (item['bitrateKbps'] as num?)?.toInt(),
            sourceUrl: item['sourceUrl']?.toString(),
            addedAt: DateTime.fromMillisecondsSinceEpoch(
              (item['addedAt'] as num?)?.toInt() ?? 0,
            ),
          ),
        );
      }

      if (restoredTracks.isEmpty) {
        return (restored: false, activeTabName: tabName, stageViewName: stageName);
      }

      _originalQueue
        ..clear()
        ..addAll(restoredTracks);
      queue
        ..clear()
        ..addAll(restoredTracks);

      final rawIdx = (decoded['currentIndex'] as num?)?.toInt() ?? 0;
      currentIndex = rawIdx.clamp(0, queue.length - 1);
      final rawPos = (decoded['positionMs'] as num?)?.toInt() ?? 0;
      final restoredPos = rawPos.clamp(0, 86400000);
      positionMs = restoredPos;
      durationMs = currentTrack?.durationMs ?? 0;
      isPlaying = false;

      if (autoPlay) {
        _needsEngineLoadOnResume = false;
        _pendingRestoreSeekMs = 0;
        _guardAsyncPlay(
          _loadIndex(currentIndex, autoPlay: true, initialSeekMs: restoredPos),
        );
      } else {
        _needsEngineLoadOnResume = true;
        _pendingRestoreSeekMs = restoredPos;
      }

      return (restored: true, activeTabName: tabName, stageViewName: stageName);
    } catch (_) {
      return (restored: false, activeTabName: null, stageViewName: null);
    }
  }

  Future<void> _loadIndex(
    int idx, {
    bool autoPlay = true,
    int initialSeekMs = 0,
  }) async {
    final gen = ++_playGen;
    _prefetchTimer?.cancel();
    _needsEngineLoadOnResume = false;
    _pendingRestoreSeekMs = 0;
    _pendingSeekAfterLoadMs = 0;
    currentIndex = idx;
    var track = queue[idx];
    isResolving = true;
    isBuffering = false;
    bufferedMs = 0;
    liveBitrateKbps = null;
    lastError = null;
    currentStreamLabel = null;
    _lastResolvedStreamUrl = null;
    liveIcyTitle = null;
    _recordedCurrentPlay = false;
    _crossfadingOut = false;
    loopAMs = null;
    loopBMs = null;
    positionMs = 0;
    durationMs = track.durationMs;
    _sawActivePlayback = false;
    _eofClearedSinceLoad = false;
    _eofZeroTicks = 0;
    _lastLoadAt = DateTime.now();

    try {
      final eng = _ensureEngine();
      eng.setVolume(volume);
      eng.setMuted(isMuted);

      // Live internet radio streams (http:// / https://)
      if (track.isStreamUrl) {
        if (gen != _playGen || _disposed) return;
        _lastResolvedStreamUrl = track.filePath;
        eng.open(track.filePath, autoPlay: autoPlay);
        currentStreamLabel = 'LIVE • ${track.album ?? "Радио"}';
        _onTrackLoaded(
          gen,
          track,
          autoPlay: autoPlay,
          initialSeekMs: 0,
        );
        return;
      }

      // Offline-first check against local SQLite library.
      if (track.isRemote) {
        final local = _findOfflineMatch(track);
        if (local != null) {
          track = local;
          queue[idx] = local;
        }
      }

      if (!track.isRemote) {
        if (!File(track.filePath).existsSync()) {
          throw StateError('Локальный файл не найден: ${track.filePath}');
        }
        if (gen != _playGen || _disposed) return;
        _lastResolvedStreamUrl = track.filePath;
        eng.open(track.filePath, autoPlay: autoPlay);
        currentStreamLabel =
            track.isCdLdac ? 'Офлайн CD (LDAC) ${track.bitrateKbps ?? 990} kbps' : 'Офлайн ${track.bitrateKbps ?? 320} kbps';
        _onTrackLoaded(
          gen,
          track,
          autoPlay: autoPlay,
          initialSeekMs: initialSeekMs,
        );
        return;
      }

      // Remote stream resolution respecting AudioQualityMode (with 15-min TTL cache)
      var fromCache = false;
      AudioStreamInfo? resolved = _getCachedStream(track);
      if (resolved != null) {
        fromCache = true;
      } else {
        resolved = await _resolveRemoteTrackStream(
          track,
          isCancelled: () => gen != _playGen || _disposed,
        );
        if (gen != _playGen || _disposed) return;
        _putCachedStream(track, resolved);
      }

      queue[idx] = track.copyWith(bitrateKbps: resolved.bitrateKbps);
      currentStreamLabel = resolved.displayLabel;
      _lastResolvedStreamUrl = resolved.url;
      try {
        eng.open(resolved.url, autoPlay: autoPlay);
      } catch (_) {
        if (fromCache) {
          _streamCache.remove(_streamCacheKey(track));
        }
        rethrow;
      }
      _onTrackLoaded(
        gen,
        queue[idx],
        autoPlay: autoPlay,
        initialSeekMs: initialSeekMs,
      );
    } catch (e) {
      if (gen == _playGen && !_disposed) {
        lastError = e.toString();
        isPlaying = false;
      }
      rethrow;
    } finally {
      if (gen == _playGen && !_disposed) {
        isResolving = false;
      }
    }
  }

  void _onTrackLoaded(
    int gen,
    Track track, {
    required bool autoPlay,
    required int initialSeekMs,
  }) {
    _lastLoadAt = DateTime.now();
    isPlaying = autoPlay;
    isResolving = false;
    if (!track.isStreamUrl && initialSeekMs > 0) {
      _pendingSeekAfterLoadMs = initialSeekMs;
      positionMs = initialSeekMs;
    } else {
      _pendingSeekAfterLoadMs = 0;
    }
    saveSession();
    _exportNowPlayingNow(force: true);
    _spectrumService.onTrackLoaded(
      trackKey: '${track.id}|${track.artist}|${track.title}',
      localOrStreamSource: _lastResolvedStreamUrl ?? track.filePath,
      isStream: track.isStreamUrl,
    );
    if (!track.isStreamUrl) {
      _scheduleNextTrackPrefetch(gen);
    }
  }

  Future<AudioStreamInfo> _resolveRemoteTrackStream(
    Track track, {
    required bool Function() isCancelled,
  }) async {
    final payload = track.filePath.substring('resolve://'.length);
    final sep = payload.indexOf('|');
    final sourceId = sep > 0 ? payload.substring(0, sep) : 'yt_dlp_yt';
    final pageUrl = sep > 0 ? payload.substring(sep + 1) : payload;
    final remote = RemoteTrack(
      id: track.id.replaceFirst('remote_', ''),
      title: track.title,
      artist: track.artist,
      album: track.album,
      durationMs: track.durationMs,
      artworkUrl: track.artworkPath,
      sourceId: sourceId,
      pageUrl: pageUrl,
    );

    AudioStreamInfo? resolved;
    if (qualityMode.usesCdLdac) {
      resolved = await _cdResolver
          .resolveCdStream(
            remote,
            exhaustive: qualityMode.isStrictLdacPlus,
            noCensure: qualityMode.isNoCensure,
          )
          .timeout(
            Duration(seconds: qualityMode.isStrictLdacPlus ? 25 : 10),
            onTimeout: () => null,
          );
      if (isCancelled()) {
        throw StateError('Cancelled');
      }
      if (resolved == null && qualityMode.isStrictLdacPlus) {
        throw StateError('LDAC+: CD-поток не найден для «${track.title}»');
      }
    }

    if (resolved == null) {
      try {
        resolved = await _catalog.resolveBestStandardStream(
          remote,
          noCensure: qualityMode.isNoCensure,
        );
      } catch (e) {
        // If YouTube/SoundCloud timed out in Standard mode, fall back to
        // GDStudio/NetEase stream resolver so playback still works fast.
        if (!qualityMode.usesCdLdac) {
          resolved = await _cdResolver
              .resolveCdStream(
                remote,
                exhaustive: false,
                noCensure: qualityMode.isNoCensure,
              )
              .timeout(
                const Duration(seconds: 12),
                onTimeout: () => null,
              );
        }
        if (resolved == null) rethrow;
      }
    }
    return resolved;
  }

  String _streamCacheKey(Track track) =>
      '${track.id}|${track.filePath}|${qualityMode.storageValue}';

  AudioStreamInfo? _getCachedStream(Track track) {
    final key = _streamCacheKey(track);
    final entry = _streamCache[key];
    if (entry == null) return null;
    if (DateTime.now().isAfter(entry.expiresAt)) {
      _streamCache.remove(key);
      return null;
    }
    return entry.stream;
  }

  void _putCachedStream(Track track, AudioStreamInfo stream) {
    final now = DateTime.now();
    _streamCache.removeWhere((_, v) => now.isAfter(v.expiresAt));
    if (_streamCache.length >= 64) {
      _streamCache.remove(_streamCache.keys.first);
    }
    _streamCache[_streamCacheKey(track)] = (
      stream: stream,
      expiresAt: now.add(_streamCacheTtl),
    );
  }

  int? _nextQueueIndex() {
    if (queue.isEmpty || currentIndex < 0) return null;
    final nxt = currentIndex + 1;
    if (nxt < queue.length) return nxt;
    if (repeatMode == RepeatMode.all && queue.length > 1) return 0;
    return null;
  }

  void _scheduleNextTrackPrefetch(int gen) {
    _prefetchTimer?.cancel();
    if (_disposed) return;
    final nextIdx = _nextQueueIndex();
    if (nextIdx == null) return;
    final nextTrack = queue[nextIdx];
    if (!nextTrack.isRemote || nextTrack.isStreamUrl) return;
    if (_getCachedStream(nextTrack) != null) return;

    _prefetchTimer = Timer(const Duration(milliseconds: 450), () {
      if (_disposed || gen != _playGen) return;
      unawaited(_prefetchTrack(nextTrack, gen));
    });
  }

  Future<void> _prefetchTrack(Track nextTrack, int gen) async {
    try {
      if (_disposed || gen != _playGen) return;
      if (_getCachedStream(nextTrack) != null) return;
      if (_findOfflineMatch(nextTrack) != null) return;
      final resolved = await _resolveRemoteTrackStream(
        nextTrack,
        isCancelled: () => _disposed || gen != _playGen,
      );
      if (_disposed || gen != _playGen) return;
      _putCachedStream(nextTrack, resolved);
    } catch (_) {
      // Prefetch failures are non-fatal and silent.
    }
  }

  void _exportNowPlayingNow({bool force = false}) {
    if (_disposed || !_nowPlayingWriteAllowed || !exportNowPlaying) return;
    final now = DateTime.now();
    if (!force && now.difference(_lastExportAt).inMilliseconds < 1000) {
      return;
    }
    _lastExportAt = now;
    _nowPlayingExporter.write(
      track: currentTrack,
      isPlaying: isPlaying,
      positionMs: positionMs,
      durationMs: durationMs,
      streamLabel: currentStreamLabel,
      liveIcyTitle: liveIcyTitle,
    );
  }

  void _clearNowPlaying() {
    if (!_nowPlayingWriteAllowed) return;
    _nowPlayingExporter.clear();
  }

  Track? _findOfflineMatch(Track remote) {
    final all = _db.getAllTracks();
    final targetKey =
        '${remote.artist.toLowerCase().trim()}|${remote.title.toLowerCase().trim()}';
    for (final t in all) {
      if (t.isRemote || !File(t.filePath).existsSync()) continue;
      if (t.id == remote.id.replaceFirst('remote_', '')) return t;
      if (remote.sourceUrl != null &&
          t.sourceUrl != null &&
          t.sourceUrl == remote.sourceUrl) {
        return t;
      }
      final candKey =
          '${t.artist.toLowerCase().trim()}|${t.title.toLowerCase().trim()}';
      if (candKey == targetKey) return t;
    }
    return null;
  }

  void pause() {
    _engine?.pause();
    isPlaying = false;
    saveSession();
    _exportNowPlayingNow(force: true);
  }

  void resume() {
    if (_needsEngineLoadOnResume && currentTrack != null) {
      _needsEngineLoadOnResume = false;
      final seekTarget = _pendingRestoreSeekMs;
      _pendingRestoreSeekMs = 0;
      _guardAsyncPlay(
        _loadIndex(currentIndex, autoPlay: true, initialSeekMs: seekTarget),
      );
      return;
    }
    if (currentTrack == null && queue.isNotEmpty) {
      _guardAsyncPlay(_loadIndex(0, autoPlay: true));
      return;
    }
    _engine?.setVolume(volume);
    _engine?.setMuted(isMuted);
    _engine?.play();
    isPlaying = currentTrack != null;
    _exportNowPlayingNow(force: true);
  }

  void togglePlayPause() => isPlaying ? pause() : resume();

  void stop() {
    _playGen++;
    _prefetchTimer?.cancel();
    _pendingRestoreSeekMs = 0;
    _pendingSeekAfterLoadMs = 0;
    _engine?.stop();
    isPlaying = false;
    isBuffering = false;
    bufferedMs = 0;
    liveBitrateKbps = null;
    positionMs = 0;
    _needsEngineLoadOnResume = currentTrack != null;
    _clearNowPlaying();
  }

  void seekMs(int ms) {
    if (isLiveStream) return;
    final clamped = ms.clamp(0, durationMs > 0 ? durationMs : 86400000);
    if (_needsEngineLoadOnResume) {
      _pendingRestoreSeekMs = clamped;
    }
    _engine?.seekMs(clamped);
    positionMs = clamped;
    _exportNowPlayingNow(force: true);
  }

  void setVolume(double zeroToOne) {
    volume = zeroToOne.clamp(0.0, 1.0);
    _engine?.setVolume(volume);
    _db.setSetting('cli_volume', volume.toStringAsFixed(2));
  }

  void setSpeed(double rate) {
    speed = rate.clamp(0.5, 2.5);
    _engine?.setSpeed(speed);
    _db.setSetting('playback_speed', speed.toStringAsFixed(2));
  }

  void setCrossfade(int seconds) {
    crossfadeSec = seconds.clamp(0, 12);
    _db.setSetting('crossfade_sec', '$crossfadeSec');
  }

  void toggleShuffle() {
    shuffle = !shuffle;
    _db.setSetting('cli_shuffle', shuffle ? '1' : '0');
    if (shuffle && queue.length > 1) {
      if (_originalQueue.isEmpty) {
        _originalQueue.addAll(queue);
      }
      final cur = currentTrack;
      final rest = <Track>[
        for (var i = 0; i < queue.length; i++)
          if (i != currentIndex) queue[i],
      ]..shuffle(Random());
      queue.clear();
      if (cur != null) {
        queue.add(cur);
        currentIndex = 0;
        queue.addAll(rest);
      } else {
        rest.shuffle(Random());
        queue.addAll(rest);
        currentIndex = -1;
      }
    } else if (!shuffle && _originalQueue.isNotEmpty) {
      final curId = currentTrack?.id;
      final origIds = _originalQueue.map((t) => t.id).toSet();
      final extras = [
        for (final t in queue)
          if (!origIds.contains(t.id)) t,
      ];
      queue
        ..clear()
        ..addAll(_originalQueue)
        ..addAll(extras);
      if (curId != null) {
        final found = queue.indexWhere((t) => t.id == curId);
        currentIndex = found >= 0 ? found : 0;
      } else {
        currentIndex = queue.isEmpty ? -1 : 0;
      }
    }
  }

  void applyEqualizer({
    bool? enabled,
    String? presetId,
    List<double>? gains,
    double? preampDb,
    bool? normalize,
    bool? trim,
  }) {
    if (enabled != null) eqEnabled = enabled;
    if (presetId != null) eqPresetId = presetId;
    if (gains != null && gains.length == 10) {
      eqGains = gains.map((e) => e.clamp(-12.0, 12.0)).toList();
    }
    if (preampDb != null) eqPreampDb = preampDb.clamp(-12.0, 12.0);
    if (normalize != null) normalizeLoudness = normalize;
    if (trim != null) trimSilence = trim;

    _db.setSetting('eq_enabled', eqEnabled ? '1' : '0');
    _db.setSetting('eq_preset_id', eqPresetId);
    _db.setSetting('eq_gains', jsonEncode(eqGains));
    _db.setSetting('eq_preamp', eqPreampDb.toStringAsFixed(1));
    _db.setSetting('normalize_loudness', normalizeLoudness ? '1' : '0');
    _db.setSetting('trim_silence', trimSilence ? '1' : '0');

    _engine?.setEqualizer(
      enabled: eqEnabled,
      bandGainsDb: eqGains,
      preampDb: eqPreampDb,
      normalizeLoudness: normalizeLoudness,
      trimSilence: trimSilence,
    );
  }

  List<EqualizerPreset> allEqPresets() => [
        ...kEqualizerPresets,
        ..._db.loadCustomEqPresets(),
      ];

  AudioSpecsSnapshot? readLiveSpecs() => _engine?.readSpecs();

  void dispose() {
    if (_disposed) return;
    saveSession();
    _disposed = true;
    _tickTimer?.cancel();
    _prefetchTimer?.cancel();
    _clearNowPlaying();
    _engine?.dispose();
    _spectrumService.dispose();
    _cdResolver.dispose();
    _catalog.dispose();
    _waveService.dispose();
    _downloadService.dispose();
    _db.close();
  }

  /// Exposes internal engine initialization check for automated self-testing.
  AudioSpecsSnapshot? probeMpvInit() {
    final eng = _ensureEngine();
    return eng.readSpecs();
  }
}

import 'dart:async';
import 'dart:io';
import 'dart:math';

import '../audio/equalizer_presets.dart';
import '../audio/mpv_ffi_engine.dart';
import '../cli/player_controller.dart';
import '../cli/repl_shell.dart';
import '../core/models.dart';
import '../services/lyrics_service.dart';
import '../services/radio_service.dart';
import '../terminal/win_console.dart';
import '../terminal/win_tui_input.dart';
import 'cinema_stage_renderer.dart';
import 'command_palette.dart';
import 'discord_stream_window.dart';
import 'psx_cd_mode/psx_cd_mode.dart';
import 'studio_visualizer.dart';
import 'terminal_cover_art.dart';

enum StudioTab {
  wave,
  search,
  artist,
  library,
  playlists,
  equalizer,
  stats,
  radio;

  String get shortLabel => switch (this) {
        StudioTab.wave => '1 Волна',
        StudioTab.search => '2 Поиск',
        StudioTab.artist => '3 Артист',
        StudioTab.library => '4 Медиа',
        StudioTab.playlists => '5 Плейл.',
        StudioTab.equalizer => '6 EQ',
        StudioTab.stats => '7 Стат',
        StudioTab.radio => '8 Радио',
      };
}

enum StudioStageView {
  split,
  zenStage,
  cinemaLyrics,
  cinemaStage,
  miniBar;

  String get label => switch (this) {
        StudioStageView.split => 'Studio Split',
        StudioStageView.zenStage => 'Zen Обложка',
        StudioStageView.cinemaLyrics => 'Cinema Текст',
        StudioStageView.cinemaStage => 'Cinema Stage',
        StudioStageView.miniBar => 'Mini-Bar',
      };

  StudioStageView get next =>
      StudioStageView.values[(index + 1) % StudioStageView.values.length];

  static StudioStageView fromStorage(String? raw) {
    final s = raw?.trim().toLowerCase() ?? '';
    for (final v in StudioStageView.values) {
      if (v.name.toLowerCase() == s) return v;
    }
    return StudioStageView.split;
  }
}

enum LibrarySubView {
  allTracks,
  albums,
  artists,
  favorites;

  String get label => switch (this) {
        LibrarySubView.allTracks => 'F1 Все треки',
        LibrarySubView.albums => 'F2 Альбомы',
        LibrarySubView.artists => 'F3 Исполнители',
        LibrarySubView.favorites => 'F4 Любимые ♥',
      };
}

enum CompanionPane {
  lyrics,
  queue,
  downloads;

  String get label => switch (this) {
        CompanionPane.lyrics => 'Текст (LRCLIB)',
        CompanionPane.queue => 'Очередь',
        CompanionPane.downloads => 'Загрузки',
      };

  CompanionPane get next =>
      CompanionPane.values[(index + 1) % CompanionPane.values.length];
}

enum SearchScope {
  tracks,
  artists,
  playlists;

  String get label => switch (this) {
        SearchScope.tracks => 'Треки',
        SearchScope.artists => 'Артисты',
        SearchScope.playlists => 'Плейлисты',
      };

  SearchScope get next =>
      SearchScope.values[(index + 1) % SearchScope.values.length];
}

enum _InputPromptKind { none, search, command, newPlaylist, saveQueuePlaylist }

class _DownloadEntry {
  _DownloadEntry(this.title, this.status);
  final String title;
  String status;
}

/// Full-screen, flicker-free interactive TUI for Shirokiy Player (`cmd.exe` & `PowerShell`).
class ShirokiyTui {
  ShirokiyTui(
    this.controller,
    this.shell, {
    this.startDiscordWindow = false,
    this.standaloneWindow = false,
    this.startPsxCdMode = false,
    this.startPsxVinylMode = false,
  }) {
    _visualizerMode = VisualizerMode.fromStorage(
      controller.db.getSetting('cli_visualizer_mode'),
    );
    _coverStyle = CoverRenderStyle.fromStorage(
      controller.db.getSetting('cli_cover_style'),
    );
    _coverFx = CoverMotionFx.fromStorage(
      controller.db.getSetting('cli_cover_fx'),
    );
    _zenBackdrop = ZenBackdrop.fromStorage(
      controller.db.getSetting('cli_zen_backdrop'),
    );
    stageView = StudioStageView.fromStorage(
      controller.db.getSetting('cli_stage_view'),
    );
    psxMode = PsxCdModeScreen(
      controller: controller,
      coverCache: _coverCache,
    );
    if (startPsxCdMode || startPsxVinylMode) {
      if (startPsxVinylMode) {
        psxMode.cdController.setDeckMode(PsxDeckMode.vinyl);
      }
      psxCdMode = true;
      psxMode.onEnter();
    }
  }

  final PlayerController controller;
  final ReplShell shell;
  final bool startDiscordWindow;
  final bool standaloneWindow;
  final bool startPsxCdMode;
  final bool startPsxVinylMode;
  late final PsxCdModeScreen psxMode;
  bool psxCdMode = false;

  /// Instantly toggles the isolated 3D PSX CD / Vinyl Player & Shelf screen (`F5` / `F6`)
  /// without interrupting active audio playback.
  void togglePsxCdMode({PsxDeckMode? targetDeck}) {
    if (targetDeck != null && psxCdMode && psxMode.cdController.deckMode != targetDeck) {
      psxMode.cdController.setDeckMode(targetDeck);
      _forceClearNextFrame = true;
      _toast = targetDeck == PsxDeckMode.vinyl
          ? '3D Виниловый проигрыватель (SL-1200X • F6 выйти, V — CD)'
          : '3D PSX CD-плеер (PSX-1000 • F5 выйти, V — Винил)';
      return;
    }
    psxCdMode = !psxCdMode;
    _forceClearNextFrame = true;
    if (psxCdMode) {
      if (targetDeck != null) {
        psxMode.cdController.setDeckMode(targetDeck);
      }
      _showHelpModal = false;
      _showSettingsModal = false;
      _promptKind = _InputPromptKind.none;
      _commandPalette.close();
      _quickFinder.close();
      psxMode.onEnter();
      _toast = psxMode.cdController.isVinylMode
          ? '3D Виниловый проигрыватель (F6 — вернуться, V — CD)'
          : '3D PSX CD-плеер (F5 — вернуться, V — Винил)';
    } else {
      _toast = 'Выход из 3D PSX-режима';
    }
  }
  final DiscordStreamWindow _discordWindow = DiscordStreamWindow();
  final StudioVisualizer _visualizer = StudioVisualizer();
  final TerminalCoverCache _coverCache = TerminalCoverCache();
  final TerminalCoverRenderer _coverRenderer = TerminalCoverRenderer();
  final RadioService _radioService = RadioService();
  final WinTuiInput _input = WinTuiInput();
  final CommandPaletteOverlay _commandPalette = CommandPaletteOverlay();
  final QuickTrackFinderOverlay _quickFinder = QuickTrackFinderOverlay();

  StudioTab activeTab = StudioTab.wave;
  StudioStageView stageView = StudioStageView.split;
  CompanionPane companionPane = CompanionPane.lyrics;
  VisualizerMode _visualizerMode = VisualizerMode.horizonPulse;
  CoverRenderStyle _coverStyle = CoverRenderStyle.defaultForEnvironment();
  CoverMotionFx _coverFx = CoverMotionFx.slab3d;
  ZenBackdrop _zenBackdrop = ZenBackdrop.prismWings;
  SearchScope _searchScope = SearchScope.tracks;
  WaveMood _waveMood = WaveMood.balanced;
  ListeningStatsPeriod _statsPeriod = ListeningStatsPeriod.all;
  LibrarySubView _librarySubView = LibrarySubView.allTracks;
  String? _openedLibraryGroup;

  // Per-tab cursors & modals
  int _cursor = 0;
  bool _libraryFavOnly = false;
  bool _radioFavOnly = false;
  bool _showHelpModal = false;
  bool _showSettingsModal = false;
  int _settingsCursor = 0;
  int _settingsScrollStart = 0;
  bool _queueFocused = false;
  int _queueCursor = 0;
  int _queueScrollStart = 0;
  bool _showStoragePanel = false;
  int _eqBandIdx = 0;
  int _frameTick = 0;
  int _waveGen = 0;
  int _searchGen = 0;
  int _artistGen = 0;
  int _albumGen = 0;
  int _radioGen = 0;
  int _lastFrameW = 110;
  int _lastFrameH = 30;
  int _viewportStartIdx = 0;
  int _viewportListTopY = 4;
  int _bodyPrefixRows = 2;
  final List<String> _pendingGraphicsOverlays = [];
  List<({String name, String description})> _cachedAudioDevices = const [
    (name: 'auto', description: 'Авто (система)'),
  ];

  // Dynamic mouse hitboxes (updated every frame)
  final List<({int x0, int x1, StudioTab tab})> _tabHitboxes = [];
  ({int y, int x0, int x1})? _stageBadgeHitbox;
  ({int y, int x0, int x1})? _paletteBtnHitbox;
  ({int y, int x0, int x1})? _finderBtnHitbox;
  ({int y, int x0, int x1})? _settingsBtnHitbox;
  int _rightPaneStartX = -1;
  int _rightPaneEndX = -1;
  int _stageHeaderY = -1;
  int _companionHeaderY = -1;
  int _companionBodyTopY = -1;
  int _companionBodyBotY = -1;
  final List<({int x0, int x1, CompanionPane pane})> _companionTabHitboxes = [];
  int _seekRowY = -1;
  int _seekBarStartX = -1;
  int _seekBarWidth = 0;
  ({int x0, int x1})? _prevBtnHitbox;
  ({int x0, int x1})? _playBtnHitbox;
  ({int x0, int x1})? _nextBtnHitbox;
  ({int x0, int x1})? _muteBtnHitbox;
  ({int x0, int x1})? _volBarHitbox;

  // Dynamic Chameleon theme cache & idle render cache
  CliPalette _activePalette = CliPalette.liquidGlass;
  String? _chameleonCacheKey;
  CoverBitmap? _chameleonLastBmp;
  (int, int, int)? _chameleonAccent;
  String? _lastWrittenFrame;
  bool _forceClearNextFrame = false;

  // Cinema Stage state, sub-tick clock smoothing & adaptive palette cache
  final CinemaDiscState _cinemaDiscState = CinemaDiscState();
  final Stopwatch _posSyncWatch = Stopwatch();
  int _posSyncBaseMs = 0;
  String _posSyncTrackKey = '';
  bool _posSyncWasPlaying = false;
  double _posSyncSpeed = 1.0;
  String? _adaptivePaletteKey;
  CoverBitmap? _adaptivePaletteBmp;
  CoverAdaptivePalette? _adaptivePalette;

  // Async state
  String _toast =
      'Shirokiy Studio 4.0 • Ctrl+K Палитра • Ctrl+F Поиск • q Очередь • s Сцена • o Настр. • ? Клавиши';
  bool _isBusy = false;
  bool _quitRequested = false;

  // Input prompt state (`/` search, `:` command, `c` create playlist)
  _InputPromptKind _promptKind = _InputPromptKind.none;
  String _promptText = '';
  String _libraryFilter = '';
  String _searchQuery = '';
  String _radioQuery = '';

  // Tab-specific views
  List<RemoteTrack> _waveTracks = const [];
  List<RemoteTrack> _searchTracks = const [];
  List<RemoteArtist> _searchArtists = const [];
  List<RemotePlaylist> _searchPlaylists = const [];
  List<RemoteTrack> _openedRemotePlaylistTracks = const [];
  RemotePlaylist? _openedRemotePlaylist;
  List<Track> _openedLocalPlaylistTracks = const [];
  Playlist? _openedLocalPlaylist;
  List<RemoteAlbum> _artistAlbums = const [];
  List<RemoteTrack> _albumTracks = const [];
  String? _artistBio;
  bool _insideAlbumView = false;
  List<RadioStation> _radioStations = RadioService.curatedStations;
  final List<_DownloadEntry> _downloadsLog = [];

  // Lyrics & cover art fallback caches
  String? _lyricsTrackKey;
  LyricsResult? _lyricsResult;
  bool _lyricsLoading = false;
  final Map<String, String?> _fallbackArtCache = {};
  final Set<String> _fallbackArtInFlight = {};

  CliPalette get pal => _resolveActivePalette();

  CliPalette _resolveActivePalette() {
    if (controller.designTheme != CliDesignTheme.chameleon) {
      return CliConsole.paletteFor(controller.designTheme);
    }
    final accent = _resolveChameleonAccent();
    return CliConsole.paletteFor(
      CliDesignTheme.chameleon,
      dynamicAccent: accent,
    );
  }

  (int, int, int) _resolveChameleonAccent() {
    final t = controller.currentTrack;
    var art = t?.artworkPath?.trim();
    if (art != null &&
        art.isNotEmpty &&
        !art.startsWith('http://') &&
        !art.startsWith('https://') &&
        !File(art).existsSync()) {
      art = null;
    }
    if (t != null && !t.isStreamUrl && (art == null || art.isEmpty)) {
      art = _fallbackArtCache['${t.artist}|${t.title}'];
    }
    final seedKey = t == null
        ? 'shirokiy_idle_${controller.profile.name}'
        : '${t.id}|${t.artist}|${t.title}|${art ?? ''}|${controller.liveIcyTitle ?? ''}';

    if (art != null && art.isNotEmpty) {
      _coverCache.prefetch(art, 320, 320, highPriority: true);
      final cached =
          _coverCache.getBaseCached(art) ?? _coverCache.getCached(art, 48, 48);
      if (cached != null) {
        final key = '$seedKey|art';
        if (_chameleonCacheKey == key &&
            identical(_chameleonLastBmp, cached) &&
            _chameleonAccent != null) {
          return _chameleonAccent!;
        }
        final rgb = TerminalCoverRenderer.extractAccentRgb(cached);
        _chameleonCacheKey = key;
        _chameleonLastBmp = cached;
        _chameleonAccent = rgb;
        return rgb;
      }
    }

    final fbKey = '$seedKey|fb|${controller.qualityMode.isNoCensure}';
    if (_chameleonCacheKey == fbKey && _chameleonAccent != null) {
      return _chameleonAccent!;
    }
    final fb = _coverCache.proceduralFallback(
      seedKey,
      CliPalette.liquidGlass,
      24,
      24,
      crimson: controller.qualityMode.isNoCensure,
    );
    final rgb = TerminalCoverRenderer.extractAccentRgb(fb);
    _chameleonCacheKey = fbKey;
    _chameleonLastBmp = fb;
    _chameleonAccent = rgb;
    return rgb;
  }

  Future<void> dispatchEvent(TuiKeyEvent ev) => _handleKey(ev);

  Future<void> _toggleDiscordWindow() async {
    if (_discordWindow.isOpen) {
      if (standaloneWindow) {
        _quitRequested = true;
        return;
      }
      await _discordWindow.close();
      _toast = 'Окно «Shirokiy Terminal» закрыто';
      return;
    }
    if (controller.wasapiExclusive) {
      controller.setWasapiExclusive(false);
    }
    if (_discordWindow.open()) {
      await Future<void>.delayed(const Duration(milliseconds: 120));
      controller.reloadAudioOutput();
      _toast =
          'Терминал «Shirokiy Terminal» открыт — выберите его в Discord (Приложения)';
    } else {
      _toast = 'Окно Discord поддерживается только на Windows';
    }
  }

  void _pushTerminalWindowFrame() {
    final cols = _discordWindow.termCols;
    final rows = _discordWindow.termRows;
    final savedStyle = _coverStyle;
    final savedPsxGfx = psxMode.graphicsBackend;
    if (savedStyle.isGraphicsProtocol) {
      _coverStyle = CoverRenderStyle.pixelHd;
    }
    if (savedPsxGfx.isPixelGraphics) {
      psxMode.graphicsBackend = PsxGraphicsBackend.halfBlock;
    }
    try {
      final ansiFrame = renderFrameString(cols, rows);
      _discordWindow.updateTerminalFrame(ansiFrame, cols, rows);
    } finally {
      _coverStyle = savedStyle;
      psxMode.graphicsBackend = savedPsxGfx;
    }
  }

  Future<void> run() async {
    final attachConsole = !standaloneWindow && WinTuiInput.isInteractiveTty;
    if (attachConsole) {
      _input.attach();
      await _input.probeCellPixelSize();
      CliConsole.enterAltScreen();
    } else if (standaloneWindow && WinTuiInput.isInteractiveTty) {
      stdout.writeln(
        'Открыто окно «Shirokiy Terminal» — транслируйте его в Discord (вкладка Приложения -> звук работает). Закройте окно или нажмите Q для выхода.',
      );
    }
    controller.onEvent = (msg) => _toast = '✦ $msg';

    if (startDiscordWindow || standaloneWindow) {
      await _toggleDiscordWindow();
    }

    // Restore previous studio session (non-blocking, paused ready for Space)
    try {
      if (controller.queue.isEmpty) {
        final restored = controller.restoreSession(autoPlay: false);
        if (restored.restored) {
          if (restored.activeTabName != null) {
            for (final t in StudioTab.values) {
              if (t.name == restored.activeTabName) {
                activeTab = t;
                break;
              }
            }
          }
          if (restored.stageViewName != null) {
            stageView = StudioStageView.fromStorage(restored.stageViewName);
          }
          _toast =
              '↺ Сессия восстановлена (${controller.queue.length} т.) — Space продолжить';
        }
      }
    } catch (_) {}

    // Kick off initial wave load cleanly in background if library exists
    if (_waveTracks.isEmpty) {
      unawaited(_loadWave(autoPlay: false));
    }

    StudioStageView? lastView;
    bool? lastModal;
    CoverRenderStyle? lastStyle;
    bool? lastPsxMode;
    PsxGraphicsBackend? lastPsxGfx;
    PsxDeckMode? lastPsxDeck;
    final loopWatch = Stopwatch();
    final frameWorkWatch = Stopwatch();
    final paceClock = Stopwatch()..start();
    var nextPsxDeadlineUs = paceClock.elapsedMicroseconds;
    if (attachConsole) {
      CliConsole.enableHighResTimer();
    }

    try {
      while (!_quitRequested) {
        loopWatch
          ..reset()
          ..start();
        if (standaloneWindow && !_discordWindow.isOpen) break;

        List<TuiKeyEvent> keys = const [];
        try {
          keys = <TuiKeyEvent>[
            if (attachConsole) ..._input.pollKeys(),
            if (controller.globalMediaKeys) ..._input.pollGlobalMediaKeys(),
            ..._discordWindow.pollInputEvents(),
          ];
        } catch (e) {
          _toast = 'Ошибка ввода: $e';
        }
        for (final ev in keys) {
          try {
            await _handleKey(ev);
          } catch (e) {
            _toast = 'Ошибка: $e';
          }
          if (_quitRequested) break;
        }
        if (_quitRequested) break;

        try {
          _maybeFetchLyricsForCurrent();
        } catch (_) {}
        if (_discordWindow.isOpen) {
          try {
            _pushTerminalWindowFrame();
          } catch (_) {}
        }
        if (attachConsole) {
          _syncWindowTitle();
          try {
            final modalActive = _isAnyModalOpen;
            final needsClear = lastView != stageView ||
                lastModal != modalActive ||
                lastStyle != _coverStyle ||
                lastPsxMode != psxCdMode ||
                (psxCdMode && lastPsxGfx != psxMode.graphicsBackend) ||
                (psxCdMode && lastPsxDeck != psxMode.cdController.deckMode) ||
                _input.windowResized ||
                _forceClearNextFrame;
            final canDiffPsx = !needsClear &&
                psxCdMode &&
                !modalActive &&
                lastPsxMode == true &&
                lastPsxGfx == psxMode.graphicsBackend &&
                _lastWrittenFrame != null;
            if (needsClear && psxCdMode) {
              psxMode.resetDifferentialCache();
            }
            _input.windowResized = false;
            _forceClearNextFrame = false;
            lastView = stageView;
            lastModal = modalActive;
            lastStyle = _coverStyle;
            lastPsxMode = psxCdMode;
            lastPsxGfx = psxMode.graphicsBackend;
            lastPsxDeck = psxMode.cdController.deckMode;

            final isAnimating = controller.isPlaying ||
                controller.isResolving ||
                controller.isBuffering ||
                (psxCdMode && psxMode.isAnimating) ||
                _isBusy;
            final advanceTick =
                isAnimating || keys.isNotEmpty || needsClear || _lastWrittenFrame == null;

            frameWorkWatch
              ..reset()
              ..start();
            var frame = _renderFrameWithGraphicsInternal(
              CliConsole.width,
              CliConsole.height,
              advanceTick: advanceTick,
              allowDifferentialPsx: canDiffPsx,
            );
            if (needsClear || frame != _lastWrittenFrame) {
              _lastWrittenFrame = frame;
              if (needsClear) {
                final clearSeq =
                    '${CliConsole.supportsKittyGraphics ? TerminalCoverRenderer.clearKittyGraphics : ''}\x1B[2J';
                frame = frame.startsWith('\x1B[?2026h')
                    ? '\x1B[?2026h$clearSeq${frame.substring('\x1B[?2026h'.length)}'
                    : '$clearSeq$frame';
              }
              stdout.write(frame);
            }
            frameWorkWatch.stop();
            if (psxCdMode && !modalActive && advanceTick) {
              psxMode.reportFrameTimeMs(frameWorkWatch.elapsedMicroseconds / 1000.0);
            }
          } catch (e) {
            _toast = 'Сбой кадра: $e';
          }
        }
        loopWatch.stop();
        final int delayMs;
        if (psxCdMode) {
          final psxActive = controller.isPlaying ||
              psxMode.isAnimating ||
              keys.isNotEmpty;
          if (psxActive) {
            // Deadline-locked 60 FPS (16,667 us) with 1ms Windows timer precision!
            const targetStepUs = 16667;
            final nowUs = paceClock.elapsedMicroseconds;
            nextPsxDeadlineUs += targetStepUs;
            if (nextPsxDeadlineUs < nowUs - targetStepUs) {
              nextPsxDeadlineUs = nowUs;
            }
            final remUs = nextPsxDeadlineUs - nowUs;
            delayMs = remUs > 1500 ? (remUs ~/ 1000) : 0;
          } else {
            nextPsxDeadlineUs = paceClock.elapsedMicroseconds;
            delayMs = 33;
          }
        } else {
          nextPsxDeadlineUs = paceClock.elapsedMicroseconds;
          final targetMs =
              (attachConsole && _coverStyle == CoverRenderStyle.hdSixel)
                  ? 80
                  : 50;
          delayMs = max(4, targetMs - loopWatch.elapsedMilliseconds);
        }
        if (delayMs > 0) {
          await Future<void>.delayed(Duration(milliseconds: delayMs));
        } else {
          await Future<void>.delayed(Duration.zero);
        }
      }
    } finally {
      CliConsole.disableHighResTimer();
      try {
        controller.saveSession(
          activeTabName: activeTab.name,
          stageViewName: stageView.name,
        );
      } catch (_) {}
      await _discordWindow.close();
      if (attachConsole) {
        _input.detach();
        if (_coverStyle == CoverRenderStyle.hdKitty) {
          stdout.write(TerminalCoverRenderer.clearKittyGraphics);
        }
        CliConsole.leaveAltScreen();
      }
      _coverCache.dispose();
      _radioService.dispose();
    }
  }

  void syncLyricsFromCache() {
    final t = controller.currentTrack;
    if (t == null) {
      _lyricsTrackKey = null;
      _lyricsResult = null;
      _lyricsLoading = false;
      return;
    }
    final key = '${t.artist}|${t.title}';
    final cached = controller.lyricsService.getCached(
      artist: t.artist,
      title: t.title,
    );
    if (cached != null) {
      _lyricsTrackKey = key;
      _lyricsResult = cached;
      _lyricsLoading = false;
    }
  }

  void _maybeFetchLyricsForCurrent() {
    final t = controller.currentTrack;
    if (t == null) return;
    syncLyricsFromCache();
    final key = '${t.artist}|${t.title}';
    if (_lyricsTrackKey == key || _lyricsLoading) return;
    _lyricsTrackKey = key;
    _lyricsLoading = true;
    _lyricsResult = null;
    unawaited(
      controller.lyricsService
          .fetchLyrics(
            artist: t.artist,
            title: t.title,
            durationMs: t.durationMs,
          )
          .then((res) {
        if (_lyricsTrackKey == key) _lyricsResult = res;
      }).catchError((_) {}).whenComplete(() => _lyricsLoading = false),
    );
  }

  int _smoothedPositionMs() {
    final rawPos = controller.positionMs;
    final t = controller.currentTrack;
    final tKey = t == null ? '' : '${t.id}|${t.title}';
    if (!controller.isPlaying ||
        t == null ||
        controller.isResolving ||
        controller.isBuffering ||
        controller.isLiveStream) {
      _posSyncWatch
        ..stop()
        ..reset();
      _posSyncBaseMs = rawPos;
      _posSyncTrackKey = tKey;
      _posSyncWasPlaying = false;
      return rawPos;
    }

    if (!_posSyncWasPlaying ||
        _posSyncTrackKey != tKey ||
        rawPos != _posSyncBaseMs ||
        (controller.speed - _posSyncSpeed).abs() > 0.01) {
      _posSyncBaseMs = rawPos;
      _posSyncTrackKey = tKey;
      _posSyncWasPlaying = true;
      _posSyncSpeed = controller.speed;
      _posSyncWatch
        ..reset()
        ..start();
      return rawPos;
    }

    final extra = (_posSyncWatch.elapsedMilliseconds * controller.speed)
        .round()
        .clamp(0, 450);
    final est = rawPos + extra;
    final dur = controller.durationMs;
    return dur > 0 ? est.clamp(0, dur) : est;
  }

  CoverAdaptivePalette _resolveAdaptivePalette(CoverBitmap? bmp) {
    final key = '${_trackSeedKey()}|${_activePalette.name}|${bmp != null}';
    if (_adaptivePaletteKey == key &&
        identical(_adaptivePaletteBmp, bmp) &&
        _adaptivePalette != null) {
      return _adaptivePalette!;
    }
    final extracted = TerminalCoverRenderer.extractAdaptivePalette(
      bmp,
      fallback: _activePalette,
    );
    _adaptivePaletteKey = key;
    _adaptivePaletteBmp = bmp;
    _adaptivePalette = extracted;
    return extracted;
  }

  bool get _isAnyModalOpen =>
      _showHelpModal ||
      _showSettingsModal ||
      _commandPalette.isOpen ||
      _quickFinder.isOpen;

  void _syncWindowTitle() {
    final t = controller.currentTrack;
    if (t == null) {
      CliConsole.setWindowTitle('Shirokiy Studio 4.0');
      return;
    }
    final icon = controller.isPlaying ? '▶' : '⏸';
    if (controller.isLiveStream) {
      final icy = controller.liveIcyTitle?.trim();
      final label =
          (icy != null && icy.isNotEmpty) ? '${t.title} ▸ $icy' : t.title;
      CliConsole.setWindowTitle('$icon LIVE $label — Shirokiy Studio 4.0');
    } else {
      CliConsole.setWindowTitle(
        '$icon ${t.artist} — ${t.title} • Shirokiy Studio 4.0',
      );
    }
  }

  static String _fmtOffsetMs(int ms) => ms > 0 ? '+$ms мс' : '$ms мс';

  void _openCommandPalette() {
    _showHelpModal = false;
    _showSettingsModal = false;
    _quickFinder.close();
    _promptKind = _InputPromptKind.none;
    _promptText = '';
    _commandPalette.open(
      buildStudioCommandActions(
        controller: controller,
        switchTab: _switchTab,
        setStageView: (v) {
          stageView = v;
          controller.db.setSetting('cli_stage_view', stageView.name);
          if (stageView != StudioStageView.split &&
              stageView != StudioStageView.cinemaLyrics) {
            _queueFocused = false;
          }
        },
        setVisualizerMode: (m) {
          _visualizerMode = m;
          controller.db.setSetting('cli_visualizer_mode', _visualizerMode.name);
        },
        cycleCoverStyle: () {
          _coverStyle = _coverStyle.next;
          controller.db.setSetting('cli_cover_style', _coverStyle.name);
          _toast = 'Графика обложек: ${_coverStyleDisplayLabel(_coverStyle)}';
        },
        cycleCoverFx: () {
          _coverFx = _coverFx.next;
          controller.db.setSetting('cli_cover_fx', _coverFx.name);
          _toast = 'Эффект обложки: ${_coverFx.label}';
        },
        nextCompanionPane: () {
          companionPane = companionPane.next;
          _queueFocused = companionPane == CompanionPane.queue;
          _toast = 'Панель: ${companionPane.label}';
        },
        toggleQueueFocus: _toggleQueueFocus,
        openSettings: _openSettingsModal,
        openHelp: () => _showHelpModal = true,
        openQuickFinder: _openQuickFinder,
        openSearchPrompt: () {
          _promptKind = _InputPromptKind.search;
          _promptText = _searchQuery;
        },
        saveQueueAsPlaylistPrompt: () {
          _promptKind = _InputPromptKind.saveQueuePlaylist;
          _promptText = 'Моя очередь';
        },
        toggleDiscordWindow: _toggleDiscordWindow,
        scanLocalMusic: _scanLocalDeviceInBackground,
        refreshWave: () => _loadWave(autoPlay: false),
        dedupLibrary: () {
          final rm = controller.db.removeDuplicateTracks();
          _toast = rm > 0
              ? '✓ Удалено дубликатов: $rm'
              : '✓ Дубликатов в медиатеке не найдено';
        },
        cleanUnusedStorage: () {
          final rm =
              controller.downloadService.cleanUnusedArtworkAndMissingTracks();
          _toast = 'Очищено $rm записей/обложек';
        },
        cycleProfile: () {
          final nextProf = switch (controller.profile) {
            LibraryProfile.standard => LibraryProfile.personal,
            LibraryProfile.personal => LibraryProfile.cli,
            LibraryProfile.cli => LibraryProfile.standard,
          };
          controller.switchProfile(nextProf);
          _resetProfileViews();
          _toast =
              'Профиль: ${nextProf.label} (${controller.db.getAllTracks().length} т.)';
        },
        setToast: (msg) => _toast = msg,
        requestQuit: () => _quitRequested = true,
        togglePsxCdMode: () => togglePsxCdMode(targetDeck: PsxDeckMode.cd),
        openPsxVinylMode: () => togglePsxCdMode(targetDeck: PsxDeckMode.vinyl),
      ),
    );
  }

  void _openQuickFinder() {
    _showHelpModal = false;
    _showSettingsModal = false;
    _commandPalette.close();
    _promptKind = _InputPromptKind.none;
    _promptText = '';

    final items = <QuickFinderItem>[];
    final seenTrackKeys = <String>{};

    final allTracks = controller.db.getAllTracks();
    for (final t in allTracks) {
      final k = '${t.artist.toLowerCase().trim()}|${t.title.toLowerCase().trim()}';
      seenTrackKeys.add(k);
      final qBadge = t.isCdLdac ? 'LDAC' : '${t.bitrateKbps ?? 320}k';
      items.add(
        QuickFinderItem(
          kind: QuickFinderKind.track,
          title: t.title,
          subtitle: t.artist,
          searchText: '${t.artist} ${t.title} ${t.album ?? ''}',
          track: t,
          badge: qBadge,
        ),
      );
    }

    for (final pl in controller.db.getAllPlaylists()) {
      items.add(
        QuickFinderItem(
          kind: QuickFinderKind.playlist,
          title: pl.name,
          subtitle: 'Плейлист',
          searchText: '${pl.name} ${pl.description ?? ''}',
          playlist: pl,
          badge: '${pl.trackCount} т.',
        ),
      );
    }

    for (final h in controller.db.getRecentHistoryTracks(limit: 20)) {
      final k = '${h.artist.toLowerCase().trim()}|${h.title.toLowerCase().trim()}';
      if (!seenTrackKeys.add(k)) continue;
      items.add(
        QuickFinderItem(
          kind: QuickFinderKind.history,
          title: h.title,
          subtitle: h.artist,
          searchText: '${h.artist} ${h.title} ${h.album ?? ''}',
          track: h,
          badge: 'История',
        ),
      );
    }

    for (final q in controller.db.getSearchHistory(limit: 15)) {
      items.add(
        QuickFinderItem(
          kind: QuickFinderKind.searchQuery,
          title: q,
          subtitle: 'Повторить поиск',
          searchText: q,
          searchQuery: q,
          badge: 'Запрос',
        ),
      );
    }

    _quickFinder.open(items);
  }

  void _toggleQueueFocus() {
    _queueFocused = !_queueFocused;
    if (_queueFocused) {
      companionPane = CompanionPane.queue;
      if (stageView != StudioStageView.split &&
          stageView != StudioStageView.cinemaLyrics) {
        stageView = StudioStageView.split;
      }
      _queueCursor = controller.queue.isEmpty
          ? 0
          : (controller.currentIndex >= 0 ? controller.currentIndex : 0)
              .clamp(0, controller.queue.length - 1);
      _toast =
          'Очередь (${controller.queue.length} т.) • ↑/↓ • Enter • J/K двигать • Del уд. • C очист. • S сохр.';
    } else {
      _toast = 'Фокус возвращён на основную панель';
    }
  }

  Future<void> _safeJumpToQueue(int idx) async {
    if (idx < 0 || idx >= controller.queue.length) return;
    try {
      await controller.jumpTo(idx);
      final t = controller.currentTrack;
      if (t != null) {
        _toast = '▶ ${t.artist} — ${t.title}';
      }
    } catch (e) {
      _toast = 'Ошибка запуска из очереди: $e';
    }
  }

  Future<void> _executeQuickFinderItem(
    QuickFinderItem item, {
    required bool playNow,
    String searchTerm = '',
  }) async {
    if (searchTerm.isNotEmpty) {
      controller.db.addSearchHistory(searchTerm);
    }
    if (playNow) {
      switch (item.kind) {
        case QuickFinderKind.track:
        case QuickFinderKind.history:
          final tr = item.track;
          if (tr == null) return;
          final lib = controller.db.getAllTracks();
          final idx = lib.indexWhere((e) => e.id == tr.id);
          if (idx >= 0) {
            await _playLocalList(lib, idx);
          } else {
            await _playLocalList([tr], 0);
          }
        case QuickFinderKind.playlist:
          final pl = item.playlist;
          if (pl == null) return;
          final tracks = controller.db.getTracksByPlaylist(pl.id);
          _switchTab(StudioTab.playlists);
          _openedLocalPlaylist = pl;
          _openedLocalPlaylistTracks = tracks;
          if (tracks.isNotEmpty) {
            await _playLocalList(tracks, 0);
          } else {
            _toast = 'Плейлист «${pl.name}» пуст';
          }
        case QuickFinderKind.searchQuery:
          final q = item.searchQuery ?? '';
          if (q.isEmpty) return;
          _searchQuery = q;
          _searchScope = SearchScope.tracks;
          _switchTab(StudioTab.search);
          unawaited(_runSearch(q));
      }
    } else {
      switch (item.kind) {
        case QuickFinderKind.track:
        case QuickFinderKind.history:
          final tr = item.track;
          if (tr == null) return;
          controller.enqueueNext(tr);
          _toast = 'Следующим: ${tr.title}';
        case QuickFinderKind.playlist:
          final pl = item.playlist;
          if (pl == null) return;
          final tracks = controller.db.getTracksByPlaylist(pl.id);
          for (final tr in tracks.reversed) {
            controller.enqueueNext(tr);
          }
          _toast = 'Плейлист «${pl.name}» добавлен следующим (${tracks.length} т.)';
        case QuickFinderKind.searchQuery:
          final q = item.searchQuery ?? '';
          if (q.isNotEmpty) {
            _quickFinder.close();
            _searchQuery = q;
            _searchScope = SearchScope.tracks;
            _switchTab(StudioTab.search);
            unawaited(_runSearch(q));
          }
      }
    }
  }

  Future<void> _handleKey(TuiKeyEvent ev) async {
    if (ev.key == TuiKey.ctrlC) {
      _quitRequested = true;
      return;
    }

    if (ev.key == TuiKey.mediaPlayPause) {
      controller.togglePlayPause();
      _toast = controller.isPlaying ? '▶ Воспроизведение' : '⏸ Пауза';
      return;
    }
    if (ev.key == TuiKey.mediaNext) {
      await _safeNext();
      return;
    }
    if (ev.key == TuiKey.mediaPrev) {
      await _safePrevious();
      return;
    }
    if (ev.key == TuiKey.mediaStop) {
      controller.stop();
      _toast = '⏹ Остановлено';
      return;
    }

    if (ev.key == TuiKey.mouseClick ||
        ev.key == TuiKey.mouseDrag ||
        ev.key == TuiKey.mouseWheelUp ||
        ev.key == TuiKey.mouseWheelDown) {
      if (psxCdMode &&
          !_commandPalette.isOpen &&
          !_quickFinder.isOpen &&
          !_showHelpModal &&
          !_showSettingsModal) {
        await psxMode.handleKey(ev);
        if (psxMode.consumeExitRequest()) {
          togglePsxCdMode();
        }
        return;
      }
      if (ev.key == TuiKey.mouseDrag) return;
      await _handleMouseEvent(ev);
      return;
    }

    if (ev.key == TuiKey.f5) {
      togglePsxCdMode(targetDeck: PsxDeckMode.cd);
      return;
    }

    if (ev.key == TuiKey.f6) {
      togglePsxCdMode(targetDeck: PsxDeckMode.vinyl);
      return;
    }

    if (ev.key == TuiKey.ctrlK || ev.key == TuiKey.ctrlP) {
      if (_commandPalette.isOpen) {
        _commandPalette.close();
      } else {
        _openCommandPalette();
      }
      return;
    }

    if (ev.key == TuiKey.ctrlF) {
      if (_quickFinder.isOpen) {
        _quickFinder.close();
      } else {
        _openQuickFinder();
      }
      return;
    }

    if (ev.key == TuiKey.ctrlL) {
      _forceClearNextFrame = true;
      companionPane = CompanionPane.lyrics;
      _queueFocused = false;
      _toast = 'Экран обновлён • Текст (LRCLIB)';
      return;
    }

    if (_commandPalette.isOpen) {
      final action = _commandPalette.handleKey(ev);
      if (action != null) {
        await action.onRun();
      }
      return;
    }

    if (_quickFinder.isOpen) {
      final currentQuery = _quickFinder.query.trim();
      final dec = _quickFinder.handleKey(ev);
      if (dec.kind == QuickFinderDecisionKind.play && dec.item != null) {
        await _executeQuickFinderItem(
          dec.item!,
          playNow: true,
          searchTerm: currentQuery,
        );
      } else if (dec.kind == QuickFinderDecisionKind.queueNext &&
          dec.item != null) {
        await _executeQuickFinderItem(
          dec.item!,
          playNow: false,
          searchTerm: currentQuery,
        );
      }
      return;
    }

    final rawCh = ev.char ?? '';
    final normCh =
        rawCh.isNotEmpty ? WinTuiInput.normalizeHotkeyRuToEn(rawCh) : '';

    if (_showHelpModal) {
      if (ev.key == TuiKey.escape ||
          ev.key == TuiKey.enter ||
          normCh == '?' ||
          normCh == 'q' ||
          normCh == 'Q') {
        _showHelpModal = false;
      }
      return;
    }

    if (_showSettingsModal) {
      _handleSettingsKey(ev, normCh);
      return;
    }

    if (_promptKind != _InputPromptKind.none) {
      await _handlePromptKey(ev);
      return;
    }

    if (psxCdMode) {
      await psxMode.handleKey(ev);
      if (psxMode.consumeExitRequest()) {
        togglePsxCdMode();
      }
      return;
    }

    // F1..F4 quick jump to Library sub-views
    if (ev.key == TuiKey.f1 ||
        ev.key == TuiKey.f2 ||
        ev.key == TuiKey.f3 ||
        ev.key == TuiKey.f4) {
      final subIdx = switch (ev.key) {
        TuiKey.f1 => 0,
        TuiKey.f2 => 1,
        TuiKey.f3 => 2,
        _ => 3,
      };
      _switchTab(StudioTab.library);
      _librarySubView = LibrarySubView.values[subIdx];
      _openedLibraryGroup = null;
      _libraryFavOnly = _librarySubView == LibrarySubView.favorites;
      _showStoragePanel = false;
      _toast = 'Медиатека: ${_librarySubView.label}';
      return;
    }

    if (_queueFocused) {
      if (ev.key == TuiKey.escape || normCh == 'q') {
        _queueFocused = false;
        _toast = 'Фокус возвращён на основную панель';
        return;
      }
      if (ev.key == TuiKey.up || normCh == 'k') {
        if (controller.queue.isNotEmpty) {
          _queueCursor =
              (_queueCursor - 1).clamp(0, controller.queue.length - 1);
        }
        return;
      }
      if (ev.key == TuiKey.down || normCh == 'j') {
        if (controller.queue.isNotEmpty) {
          _queueCursor =
              (_queueCursor + 1).clamp(0, controller.queue.length - 1);
        }
        return;
      }
      if (ev.key == TuiKey.home) {
        _queueCursor = 0;
        return;
      }
      if (ev.key == TuiKey.end) {
        _queueCursor = max(0, controller.queue.length - 1);
        return;
      }
      if (ev.key == TuiKey.pageUp) {
        if (controller.queue.isNotEmpty) {
          _queueCursor =
              (_queueCursor - 6).clamp(0, controller.queue.length - 1);
        }
        return;
      }
      if (ev.key == TuiKey.pageDown) {
        if (controller.queue.isNotEmpty) {
          _queueCursor =
              (_queueCursor + 6).clamp(0, controller.queue.length - 1);
        }
        return;
      }
      if (ev.key == TuiKey.enter) {
        if (controller.queue.isNotEmpty) {
          _queueCursor = _queueCursor.clamp(0, controller.queue.length - 1);
          unawaited(_safeJumpToQueue(_queueCursor));
        }
        return;
      }
      if (normCh == 'J') {
        if (controller.queue.isNotEmpty) {
          _queueCursor = _queueCursor.clamp(0, controller.queue.length - 1);
          if (controller.moveQueueItem(_queueCursor, _queueCursor + 1)) {
            _queueCursor++;
            _toast = 'Трек перемещён вниз (${_queueCursor + 1})';
          }
        }
        return;
      }
      if (normCh == 'K') {
        if (controller.queue.isNotEmpty) {
          _queueCursor = _queueCursor.clamp(0, controller.queue.length - 1);
          if (controller.moveQueueItem(_queueCursor, _queueCursor - 1)) {
            _queueCursor--;
            _toast = 'Трек перемещён вверх (${_queueCursor + 1})';
          }
        }
        return;
      }
      if (ev.key == TuiKey.delete) {
        if (controller.queue.isNotEmpty) {
          _queueCursor = _queueCursor.clamp(0, controller.queue.length - 1);
          final title = controller.queue[_queueCursor].title;
          controller.removeFromQueue(_queueCursor);
          _queueCursor = controller.queue.isEmpty
              ? 0
              : _queueCursor.clamp(0, controller.queue.length - 1);
          _toast = 'Удалено из очереди: $title';
        }
        return;
      }
      if (normCh == 'C' || normCh == 'c') {
        controller.clearQueue(keepCurrent: true);
        _queueCursor = 0;
        _toast = 'Очередь очищена';
        return;
      }
      if (normCh == 'S') {
        _promptKind = _InputPromptKind.saveQueuePlaylist;
        _promptText = 'Моя очередь';
        return;
      }
    }

    if (ev.key == TuiKey.escape && stageView != StudioStageView.split) {
      stageView = StudioStageView.split;
      controller.db.setSetting('cli_stage_view', stageView.name);
      _toast = 'Вид сцены: ${stageView.label}';
      return;
    }

    final ch = normCh;

    // Tab switching 1..8 & global studio actions
    switch (ch) {
      case '1':
        _switchTab(StudioTab.wave);
        return;
      case '2':
        _switchTab(StudioTab.search);
        return;
      case '3':
        _switchTab(StudioTab.artist);
        return;
      case '4':
        _switchTab(StudioTab.library);
        return;
      case '5':
        _switchTab(StudioTab.playlists);
        return;
      case '6':
        _switchTab(StudioTab.equalizer);
        return;
      case '7':
        _switchTab(StudioTab.stats);
        return;
      case '8':
        _switchTab(StudioTab.radio);
        return;
      case 'Q':
        _quitRequested = true;
        return;
      case 'q':
        _toggleQueueFocus();
        return;
      case '?':
        _showHelpModal = true;
        return;
      case 'o' || 'O':
        _openSettingsModal();
        return;
      case ':':
        _promptKind = _InputPromptKind.command;
        _promptText = '';
        return;
      case '/':
        _promptKind = _InputPromptKind.search;
        _promptText = switch (activeTab) {
          StudioTab.library => _libraryFilter,
          StudioTab.radio => _radioQuery,
          _ => _searchQuery,
        };
        return;
      case ' ':
        controller.togglePlayPause();
        _toast = controller.isPlaying ? '▶ Воспроизведение' : '⏸ Пауза';
        return;
      case 's':
        stageView = stageView.next;
        controller.db.setSetting('cli_stage_view', stageView.name);
        if (stageView != StudioStageView.split &&
            stageView != StudioStageView.cinemaLyrics) {
          _queueFocused = false;
        }
        _toast = 'Вид сцены: ${stageView.label}';
        return;
      case 'G':
        _coverStyle = _coverStyle.next;
        controller.db.setSetting('cli_cover_style', _coverStyle.name);
        _toast = 'Графика обложек: ${_coverStyleDisplayLabel(_coverStyle)}';
        return;
      case 'H':
        _zenBackdrop = _zenBackdrop.next;
        controller.db.setSetting('cli_zen_backdrop', _zenBackdrop.name);
        _toast = 'Фон Zen Stage: ${_zenBackdrop.label}';
        return;
      case 'E':
        _coverFx = _coverFx.next;
        controller.db.setSetting('cli_cover_fx', _coverFx.name);
        _toast = 'Эффект обложки: ${_coverFx.label}';
        return;
      case 'e':
        if (activeTab != StudioTab.equalizer) {
          _coverFx = _coverFx.next;
          controller.db.setSetting('cli_cover_fx', _coverFx.name);
          _toast = 'Эффект обложки: ${_coverFx.label}';
          return;
        }
      case 'n':
        await _safeNext();
        return;
      case 'b':
        await _safePrevious();
        return;
      case 'h' || ',':
        controller.seekMs(controller.positionMs - 5000);
        return;
      case 'l' || '.':
        controller.seekMs(controller.positionMs + 5000);
        return;
      case '+' || '=':
        controller.setVolume(controller.volume + 0.05);
        _toast = 'Громкость ${(controller.volume * 100).round()}%';
        return;
      case '-':
        controller.setVolume(controller.volume - 0.05);
        _toast = 'Громкость ${(controller.volume * 100).round()}%';
        return;
      case 'v':
        _visualizerMode = _visualizerMode.next;
        controller.db.setSetting('cli_visualizer_mode', _visualizerMode.name);
        _toast = 'Визуализатор: ${_visualizerMode.label}';
        return;
      case 'm':
        final nextQ = switch (controller.qualityMode) {
          AudioQualityMode.ldac => AudioQualityMode.ldacPlus,
          AudioQualityMode.ldacPlus => AudioQualityMode.noCensure,
          AudioQualityMode.noCensure => AudioQualityMode.standard,
          AudioQualityMode.standard => AudioQualityMode.ldac,
        };
        controller.setQualityMode(nextQ);
        _toast = 'Режим качества: ${nextQ.label}';
        if (activeTab == StudioTab.artist && controller.currentArtist != null) {
          unawaited(_openArtist(controller.currentArtist!));
        }
        return;
      case 'T':
        final nextTheme = controller.designTheme.next;
        controller.setTheme(nextTheme);
        _toast = 'Тема: ${nextTheme.label}';
        return;
      case 'P':
        final nextProf = switch (controller.profile) {
          LibraryProfile.standard => LibraryProfile.personal,
          LibraryProfile.personal => LibraryProfile.cli,
          LibraryProfile.cli => LibraryProfile.standard,
        };
        controller.switchProfile(nextProf);
        _resetProfileViews();
        _toast = 'Профиль: ${nextProf.label} (${controller.db.getAllTracks().length} т.)';
        return;
      case 'r':
        controller.repeatMode = switch (controller.repeatMode) {
          RepeatMode.off => RepeatMode.all,
          RepeatMode.all => RepeatMode.one,
          RepeatMode.one => RepeatMode.off,
        };
        _toast = 'Повтор: ${controller.repeatMode.label}';
        return;
      case 'z':
        controller.toggleShuffle();
        _toast = controller.shuffle
            ? 'Перемешивание: ВКЛ (очередь перемешана)'
            : 'Перемешивание: ВЫКЛ (исходный порядок)';
        return;
      case 'Z':
        if (activeTab != StudioTab.equalizer) {
          await _shufflePlayCurrentView();
          return;
        }
      case 'w' || 'W':
        await _toggleDiscordWindow();
        return;
      case '[':
        if (!(activeTab == StudioTab.equalizer &&
            stageView == StudioStageView.split &&
            !_queueFocused)) {
          controller.adjustLyricsOffset(-250);
          _toast = 'Синхр. текста: ${_fmtOffsetMs(controller.lyricsOffsetMs)}';
          return;
        }
      case ']':
        if (!(activeTab == StudioTab.equalizer &&
            stageView == StudioStageView.split &&
            !_queueFocused)) {
          controller.adjustLyricsOffset(250);
          _toast = 'Синхр. текста: ${_fmtOffsetMs(controller.lyricsOffsetMs)}';
          return;
        }
      case '\\':
        controller.resetLyricsOffset();
        _toast = 'Синхр. текста сброшена (0 мс)';
        return;
      case 'A':
        if (stageView == StudioStageView.split &&
            (activeTab == StudioTab.wave ||
                activeTab == StudioTab.search ||
                activeTab == StudioTab.artist ||
                activeTab == StudioTab.library)) {
          final tr = _selectedTrackForQueueAction();
          if (tr != null) {
            controller.enqueueEnd(tr);
            _toast = 'Добавлено в очередь: ${tr.title}';
            return;
          }
        }
        _toggleAbLoop();
        return;
      case 'a':
        if (stageView == StudioStageView.split &&
            (activeTab == StudioTab.wave ||
                activeTab == StudioTab.search ||
                activeTab == StudioTab.artist ||
                activeTab == StudioTab.library ||
                (activeTab == StudioTab.playlists &&
                    _openedLocalPlaylist != null))) {
          final tr = _selectedTrackForQueueAction();
          if (tr != null) {
            controller.enqueueEnd(tr);
            _toast = 'Добавлено в очередь: ${tr.title}';
            return;
          }
        }
        if (activeTab != StudioTab.playlists) {
          _toggleAbLoop();
          return;
        }
      case 'N':
        if (activeTab != StudioTab.equalizer &&
            stageView == StudioStageView.split) {
          final tr = _selectedTrackForQueueAction();
          if (tr != null) {
            controller.enqueueNext(tr);
            _toast = 'Следующим в очередь: ${tr.title}';
            return;
          }
        }
    }

    if (ev.key == TuiKey.tab) {
      companionPane = companionPane.next;
      _queueFocused = companionPane == CompanionPane.queue;
      return;
    }

    // Tab-specific navigation & actions
    await _handleTabKey(ev);
  }

  Track? _selectedTrackForQueueAction() {
    switch (activeTab) {
      case StudioTab.wave:
        if (_waveTracks.isEmpty) return null;
        return _waveTracks[_clampIdx(_waveTracks.length)].toQueuedTrack();
      case StudioTab.search:
        final rt = _selectedRemoteTrack();
        return rt?.toQueuedTrack(
          fallbackAlbum: _openedRemotePlaylist?.title,
          fallbackArt: _openedRemotePlaylist?.coverUrl,
        );
      case StudioTab.artist:
        if (!_insideAlbumView || _albumTracks.isEmpty) return null;
        return _albumTracks[_clampIdx(_albumTracks.length)].toQueuedTrack(
          fallbackAlbum: controller.currentAlbum?.title,
          fallbackArt: controller.currentAlbum?.coverUrl,
        );
      case StudioTab.library:
        if ((_librarySubView == LibrarySubView.albums ||
                _librarySubView == LibrarySubView.artists) &&
            _openedLibraryGroup == null) {
          return null;
        }
        final tracks = _filteredLibraryTracks();
        if (tracks.isEmpty) return null;
        return tracks[_clampIdx(tracks.length)];
      case StudioTab.playlists:
        if (_openedLocalPlaylist == null || _openedLocalPlaylistTracks.isEmpty) {
          return null;
        }
        return _openedLocalPlaylistTracks[
            _clampIdx(_openedLocalPlaylistTracks.length)];
      case StudioTab.equalizer:
      case StudioTab.stats:
      case StudioTab.radio:
        return null;
    }
  }

  Future<void> _handlePromptKey(TuiKeyEvent ev) async {
    if (ev.key == TuiKey.escape) {
      _promptKind = _InputPromptKind.none;
      _promptText = '';
      return;
    }
    if (ev.key == TuiKey.backspace) {
      if (_promptText.isNotEmpty) {
        _promptText = _promptText.substring(0, _promptText.length - 1);
      }
      if (_promptKind == _InputPromptKind.search &&
          activeTab == StudioTab.library) {
        _libraryFilter = _promptText;
        _cursor = 0;
      }
      return;
    }
    if (ev.key == TuiKey.enter) {
      final text = _promptText.trim();
      final kind = _promptKind;
      _promptKind = _InputPromptKind.none;
      _promptText = '';
      if (kind == _InputPromptKind.search) {
        if (activeTab == StudioTab.library) {
          _libraryFilter = text;
          _cursor = 0;
        } else if (activeTab == StudioTab.radio) {
          _radioQuery = text;
          _cursor = 0;
          unawaited(_searchRadio(text));
        } else {
          _searchQuery = text;
          _switchTab(StudioTab.search);
          unawaited(_runSearch(text));
        }
      } else if (kind == _InputPromptKind.command && text.isNotEmpty) {
        await _executePaletteCommand(text);
      } else if (kind == _InputPromptKind.newPlaylist && text.isNotEmpty) {
        controller.db.createPlaylist(name: text);
        _toast = 'Плейлист «$text» создан';
      } else if (kind == _InputPromptKind.saveQueuePlaylist && text.isNotEmpty) {
        final pl = controller.saveQueueAsPlaylist(text);
        _toast = pl != null
            ? '✓ Очередь сохранена в плейлист «${pl.name}» (${pl.trackCount} т.)'
            : 'Очередь пуста или содержит только радио';
      }
      return;
    }
    if (ev.key == TuiKey.char && ev.char != null) {
      _promptText += ev.char!;
      if (_promptKind == _InputPromptKind.search &&
          activeTab == StudioTab.library) {
        _libraryFilter = _promptText;
        _cursor = 0;
      }
    }
  }

  Future<void> _executePaletteCommand(String cmdLine) async {
    final normalized = cmdLine.startsWith('/') ? cmdLine : '/$cmdLine';
    final tokens = ReplShell.tokenizeCommand(normalized);
    if (tokens.isEmpty) return;
    final cmd = tokens.first.substring(1).toLowerCase();
    final rest = tokens.sublist(1);

    if (cmd == 'quit' || cmd == 'exit') {
      _quitRequested = true;
      return;
    }
    if (cmd == 'artist' && rest.isNotEmpty) {
      activeTab = StudioTab.artist;
      final q = rest.join(' ');
      final list = await controller.catalog.searchArtists(q, limit: 3);
      if (list.isNotEmpty) {
        await _openArtist(list.first);
      } else {
        _toast = 'Артист «$q» не найден';
      }
      return;
    }
    if (cmd == 'search' && rest.isNotEmpty) {
      activeTab = StudioTab.search;
      _searchScope = SearchScope.tracks;
      _searchQuery = rest.join(' ');
      await _runSearch(_searchQuery);
      return;
    }
    if (cmd == 'wave') {
      _switchTab(StudioTab.wave);
      if (rest.isNotEmpty) {
        _waveMood = WaveMood.fromInput(rest.first) ?? _waveMood;
      }
      await _loadWave(autoPlay: true);
      return;
    }
    if (cmd == 'radio') {
      _switchTab(StudioTab.radio);
      if (rest.isNotEmpty) {
        _radioQuery = rest.join(' ');
        await _searchRadio(_radioQuery);
      } else {
        _radioStations = RadioService.curatedStations;
        _toast = 'Радио: ${_radioStations.length} станций (FLAC / Synthwave / Indie)';
      }
      return;
    }

    try {
      await shell.executeLine(normalized);
      _toast = 'Выполнено: $normalized';
    } catch (e) {
      _toast = 'Ошибка команды: $e';
    }
  }

  void _toggleAbLoop() {
    if (controller.loopAMs == null) {
      controller.loopAMs = controller.positionMs;
      controller.loopBMs = null;
      _toast = 'A-B: точка A (${formatDurationMs(controller.loopAMs!)})';
    } else if (controller.loopBMs == null &&
        controller.positionMs > controller.loopAMs! + 400) {
      controller.loopBMs = controller.positionMs;
      _toast =
          'A-B активен: ${formatDurationMs(controller.loopAMs!)}..${formatDurationMs(controller.loopBMs!)}';
    } else {
      controller.loopAMs = null;
      controller.loopBMs = null;
      _toast = 'A-B цикл сброшен';
    }
  }

  void _resetProfileViews() {
    _openedLocalPlaylist = null;
    _openedLocalPlaylistTracks = const [];
    _openedLibraryGroup = null;
    _libraryFilter = '';
    _showStoragePanel = false;
    _cursor = 0;
  }

  int _clampIdx(int len) {
    if (len <= 0) {
      _cursor = 0;
      return 0;
    }
    _cursor = _cursor.clamp(0, len - 1);
    return _cursor;
  }

  Future<void> _safeNext() async {
    try {
      await controller.next();
      if (controller.lastError != null) {
        _toast = 'Ошибка: ${controller.lastError}';
      }
    } catch (e) {
      _toast = 'Ошибка перехода: $e';
    }
  }

  Future<void> _safePrevious() async {
    try {
      await controller.previous();
      if (controller.lastError != null) {
        _toast = 'Ошибка: ${controller.lastError}';
      }
    } catch (e) {
      _toast = 'Ошибка перехода: $e';
    }
  }

  Future<void> _playLocalList(
    List<Track> tracks,
    int index, {
    bool preserveOrder = false,
  }) async {
    if (tracks.isEmpty) return;
    final idx = index.clamp(0, tracks.length - 1);
    try {
      await controller.playTracks(
        tracks,
        index: idx,
        shuffleOverride: preserveOrder ? false : null,
      );
      final t = controller.currentTrack ?? tracks[idx];
      _toast = '▶ ${t.artist} — ${t.title}';
    } catch (e) {
      _toast = 'Ошибка запуска: $e';
    }
  }

  Future<void> _handleTabKey(TuiKeyEvent ev) async {
    final rawCh = ev.char ?? '';
    final ch =
        rawCh.isNotEmpty ? WinTuiInput.normalizeHotkeyRuToEn(rawCh) : '';
    final listLen = _currentListLength();

    if (ev.key == TuiKey.up || ch == 'k') {
      if (activeTab == StudioTab.equalizer) {
        final next = List<double>.from(controller.eqGains);
        next[_eqBandIdx] = (next[_eqBandIdx] + 0.5).clamp(-12.0, 12.0);
        controller.applyEqualizer(enabled: true, presetId: 'custom', gains: next);
        return;
      }
      if (listLen > 0) _cursor = (_cursor - 1).clamp(0, listLen - 1);
      return;
    }
    if (ev.key == TuiKey.down || ch == 'j') {
      if (activeTab == StudioTab.equalizer) {
        final next = List<double>.from(controller.eqGains);
        next[_eqBandIdx] = (next[_eqBandIdx] - 0.5).clamp(-12.0, 12.0);
        controller.applyEqualizer(enabled: true, presetId: 'custom', gains: next);
        return;
      }
      if (listLen > 0) _cursor = (_cursor + 1).clamp(0, listLen - 1);
      return;
    }
    if (ev.key == TuiKey.pageUp) {
      if (listLen > 0) _cursor = (_cursor - 8).clamp(0, listLen - 1);
      return;
    }
    if (ev.key == TuiKey.pageDown) {
      if (listLen > 0) _cursor = (_cursor + 8).clamp(0, listLen - 1);
      return;
    }
    if (ev.key == TuiKey.home && activeTab != StudioTab.equalizer) {
      _cursor = 0;
      return;
    }
    if (ev.key == TuiKey.end && activeTab != StudioTab.equalizer) {
      if (listLen > 0) _cursor = listLen - 1;
      return;
    }

    switch (activeTab) {
      case StudioTab.wave:
        if (ev.key == TuiKey.left) {
          _waveMood = WaveMood
              .values[(_waveMood.index - 1 + WaveMood.values.length) % WaveMood.values.length];
          unawaited(_loadWave(autoPlay: false));
        } else if (ev.key == TuiKey.right) {
          _waveMood =
              WaveMood.values[(_waveMood.index + 1) % WaveMood.values.length];
          unawaited(_loadWave(autoPlay: false));
        } else if (ch == 'g') {
          unawaited(_loadWave(autoPlay: false));
        } else if (ev.key == TuiKey.enter && _waveTracks.isNotEmpty) {
          unawaited(_playRemoteList(_waveTracks, _clampIdx(_waveTracks.length)));
        } else if (ch == 'x') {
          final target = controller.currentTrack;
          if (target != null) {
            controller.waveService.dislikeTrack(target.artist, target.title);
            _toast = '× Дизлайк: ${target.title}';
            await _safeNext();
          }
        } else if (ch == 'd' && _waveTracks.isNotEmpty) {
          unawaited(_downloadRemote(_waveTracks[_clampIdx(_waveTracks.length)]));
        } else if (ch == 'f' && _waveTracks.isNotEmpty) {
          _toggleFavoriteTrack(
            _waveTracks[_clampIdx(_waveTracks.length)].toQueuedTrack(),
          );
        }
      case StudioTab.search:
        if (ev.key == TuiKey.left || ev.key == TuiKey.right) {
          _searchScope = _searchScope.next;
          _openedRemotePlaylist = null;
          _cursor = 0;
          if (_searchQuery.isNotEmpty) unawaited(_runSearch(_searchQuery));
        } else if (ev.key == TuiKey.backspace && _openedRemotePlaylist != null) {
          _openedRemotePlaylist = null;
          _cursor = 0;
        } else if (ev.key == TuiKey.enter) {
          if (_searchScope == SearchScope.tracks && _searchTracks.isNotEmpty) {
            unawaited(
              _playRemoteList(_searchTracks, _clampIdx(_searchTracks.length)),
            );
          } else if (_searchScope == SearchScope.artists &&
              _searchArtists.isNotEmpty) {
            unawaited(
              _openArtist(_searchArtists[_clampIdx(_searchArtists.length)]),
            );
          } else if (_searchScope == SearchScope.playlists) {
            if (_openedRemotePlaylist != null &&
                _openedRemotePlaylistTracks.isNotEmpty) {
              unawaited(
                _playRemoteList(
                  _openedRemotePlaylistTracks,
                  _clampIdx(_openedRemotePlaylistTracks.length),
                  fallbackAlbum: _openedRemotePlaylist?.title,
                  fallbackArt: _openedRemotePlaylist?.coverUrl,
                ),
              );
            } else if (_searchPlaylists.isNotEmpty) {
              unawaited(
                _openRemotePlaylist(
                  _searchPlaylists[_clampIdx(_searchPlaylists.length)],
                ),
              );
            }
          } else {
            _promptKind = _InputPromptKind.search;
            _promptText = _searchQuery;
          }
        } else if (ch == 'S') {
          _cycleSearchSource(1);
        } else if (ch == 'd') {
          final tr = _selectedRemoteTrack();
          if (tr != null) unawaited(_downloadRemote(tr));
        } else if (ch == 'f') {
          final tr = _selectedRemoteTrack();
          if (tr != null) _toggleFavoriteTrack(tr.toQueuedTrack());
        }
      case StudioTab.artist:
        if (ev.key == TuiKey.backspace && _insideAlbumView) {
          _insideAlbumView = false;
          _cursor = 0;
        } else if (ev.key == TuiKey.enter) {
          if (!_insideAlbumView && _artistAlbums.isNotEmpty) {
            unawaited(_openAlbum(_artistAlbums[_clampIdx(_artistAlbums.length)]));
          } else if (_insideAlbumView && _albumTracks.isNotEmpty) {
            unawaited(
              _playRemoteList(
                _albumTracks,
                _clampIdx(_albumTracks.length),
                fallbackAlbum: controller.currentAlbum?.title,
                fallbackArt: controller.currentAlbum?.coverUrl,
                preserveOrder: true,
              ),
            );
          }
        } else if (ch == 'd') {
          if (_insideAlbumView && _albumTracks.isNotEmpty) {
            unawaited(_downloadRemote(_albumTracks[_clampIdx(_albumTracks.length)]));
          } else if (!_insideAlbumView && _artistAlbums.isNotEmpty) {
            unawaited(
              _downloadAlbum(_artistAlbums[_clampIdx(_artistAlbums.length)]),
            );
          }
        } else if (ch == 'D') {
          final alb = _insideAlbumView
              ? controller.currentAlbum
              : (_artistAlbums.isNotEmpty
                  ? _artistAlbums[_clampIdx(_artistAlbums.length)]
                  : null);
          if (alb != null) unawaited(_downloadAlbum(alb));
        }
      case StudioTab.library:
        if (ev.key == TuiKey.backspace && _openedLibraryGroup != null) {
          _openedLibraryGroup = null;
          _cursor = 0;
        } else if (ev.key == TuiKey.left) {
          _librarySubView = LibrarySubView.values[
              (_librarySubView.index - 1 + LibrarySubView.values.length) %
                  LibrarySubView.values.length];
          _openedLibraryGroup = null;
          _libraryFavOnly = _librarySubView == LibrarySubView.favorites;
          _cursor = 0;
        } else if (ev.key == TuiKey.right) {
          _librarySubView = LibrarySubView.values[
              (_librarySubView.index + 1) % LibrarySubView.values.length];
          _openedLibraryGroup = null;
          _libraryFavOnly = _librarySubView == LibrarySubView.favorites;
          _cursor = 0;
        } else if (ch == 'F') {
          _libraryFavOnly = !_libraryFavOnly;
          _librarySubView = _libraryFavOnly
              ? LibrarySubView.favorites
              : LibrarySubView.allTracks;
          _openedLibraryGroup = null;
          _cursor = 0;
          _toast = _libraryFavOnly ? 'Фильтр: только любимые ♥' : 'Показаны все треки';
        } else if (ch == 'S') {
          _showStoragePanel = !_showStoragePanel;
        } else if (ch == 'L') {
          unawaited(_scanLocalDeviceInBackground());
        } else if (ch == 'C' && _showStoragePanel) {
          final rm = controller.downloadService.cleanUnusedArtworkAndMissingTracks();
          _toast = 'Очищено $rm записей/обложек';
        } else if (ch == 'U' && _showStoragePanel) {
          unawaited(_upgradeStandardToLdacPlus());
        } else if (_librarySubView == LibrarySubView.albums &&
            _openedLibraryGroup == null) {
          final groups = _libraryAlbumGroups();
          if (ev.key == TuiKey.enter && groups.isNotEmpty) {
            _openedLibraryGroup = groups[_clampIdx(groups.length)].name;
            _cursor = 0;
          }
        } else if (_librarySubView == LibrarySubView.artists &&
            _openedLibraryGroup == null) {
          final groups = _libraryArtistGroups();
          if (ev.key == TuiKey.enter && groups.isNotEmpty) {
            _openedLibraryGroup = groups[_clampIdx(groups.length)].name;
            _cursor = 0;
          }
        } else {
          final tracks = _filteredLibraryTracks();
          if (ev.key == TuiKey.enter && tracks.isNotEmpty) {
            unawaited(
              _playLocalList(
                tracks,
                _clampIdx(tracks.length),
                preserveOrder: _librarySubView == LibrarySubView.albums &&
                    _openedLibraryGroup != null,
              ),
            );
          } else if (ch == 'f' && tracks.isNotEmpty) {
            _toggleFavoriteTrack(tracks[_clampIdx(tracks.length)]);
          } else if (ch == 'N' && tracks.isNotEmpty) {
            final tr = tracks[_clampIdx(tracks.length)];
            controller.enqueueNext(tr);
            _toast = 'Следующим: ${tr.title}';
          }
        }
      case StudioTab.playlists:
        if (ev.key == TuiKey.backspace && _openedLocalPlaylist != null) {
          _openedLocalPlaylist = null;
          _cursor = 0;
        } else if (ch == 'c') {
          _promptKind = _InputPromptKind.newPlaylist;
          _promptText = '';
        } else if (ch == 'a' && controller.currentTrack != null) {
          final pls = controller.db.getAllPlaylists();
          if (pls.isNotEmpty && _openedLocalPlaylist == null) {
            final pl = pls[_clampIdx(pls.length)];
            final cur = controller.currentTrack!;
            if (!cur.isRemote && !cur.isStreamUrl) {
              controller.db.addTrackToPlaylist(pl.id, cur.id);
              _toast = 'Трек добавлен в «${pl.name}»';
            } else {
              _toast = 'Сначала скачайте трек (d), затем добавьте в плейлист';
            }
          }
        } else if (ev.key == TuiKey.delete) {
          final pls = controller.db.getAllPlaylists();
          if (_openedLocalPlaylist == null && pls.isNotEmpty) {
            final pl = pls[_clampIdx(pls.length)];
            controller.db.deletePlaylist(pl.id);
            _cursor = (_cursor - 1).clamp(0, max(0, pls.length - 2));
            _toast = 'Удалён плейлист «${pl.name}»';
          }
        } else if (ev.key == TuiKey.enter) {
          if (_openedLocalPlaylist == null) {
            final pls = controller.db.getAllPlaylists();
            if (pls.isNotEmpty) {
              _openedLocalPlaylist = pls[_clampIdx(pls.length)];
              _openedLocalPlaylistTracks =
                  controller.db.getTracksByPlaylist(_openedLocalPlaylist!.id);
              _cursor = 0;
            }
          } else if (_openedLocalPlaylistTracks.isNotEmpty) {
            unawaited(
              _playLocalList(
                _openedLocalPlaylistTracks,
                _clampIdx(_openedLocalPlaylistTracks.length),
              ),
            );
          }
        }
      case StudioTab.equalizer:
        if (ev.key == TuiKey.left) {
          _eqBandIdx = (_eqBandIdx - 1 + 10) % 10;
        } else if (ev.key == TuiKey.right) {
          _eqBandIdx = (_eqBandIdx + 1) % 10;
        } else if (ch == 'e') {
          controller.applyEqualizer(enabled: !controller.eqEnabled);
          _toast = 'Эквалайзер: ${controller.eqEnabled ? "ВКЛ" : "ВЫКЛ"}';
        } else if (ch == 'N') {
          controller.applyEqualizer(normalize: !controller.normalizeLoudness);
          _toast = 'Нормализация: ${controller.normalizeLoudness ? "ВКЛ" : "ВЫКЛ"}';
        } else if (ch == 'Z') {
          controller.applyEqualizer(trim: !controller.trimSilence);
          _toast = 'Обрезка тишины: ${controller.trimSilence ? "ВКЛ" : "ВЫКЛ"}';
        } else if (ch == '[' || ch == ']') {
          final presets = controller.allEqPresets();
          final curIdx = presets.indexWhere((p) => p.id == controller.eqPresetId);
          final nextIdx = ch == ']'
              ? (curIdx + 1) % presets.length
              : (curIdx - 1 + presets.length) % presets.length;
          final p = presets[nextIdx];
          controller.applyEqualizer(
            enabled: p.id != 'flat',
            presetId: p.id,
            gains: p.gains,
            preampDb: p.preampDb,
          );
          _toast = 'Пресет EQ: ${p.name}';
        }
      case StudioTab.stats:
        if (ev.key == TuiKey.left) {
          _statsPeriod = ListeningStatsPeriod.values[
              (_statsPeriod.index - 1 + ListeningStatsPeriod.values.length) %
                  ListeningStatsPeriod.values.length];
        } else if (ev.key == TuiKey.right) {
          _statsPeriod = ListeningStatsPeriod
              .values[(_statsPeriod.index + 1) % ListeningStatsPeriod.values.length];
        }
      case StudioTab.radio:
        final stations = _visibleRadioStations();
        if (ev.key == TuiKey.enter && stations.isNotEmpty) {
          unawaited(_playRadioStation(stations[_clampIdx(stations.length)]));
        } else if (ch == 'f' && stations.isNotEmpty) {
          final st = stations[_clampIdx(stations.length)];
          final added = _radioService.toggleFavorite(controller.db, st);
          _toast = added ? '♥ Радио в избранном: ${st.name}' : '♡ Удалено: ${st.name}';
          if (_radioFavOnly) {
            final nextLen = _visibleRadioStations().length;
            _cursor = nextLen == 0 ? 0 : _cursor.clamp(0, nextLen - 1);
          }
        } else if (ch == 'F') {
          _radioFavOnly = !_radioFavOnly;
          _cursor = 0;
          _toast = _radioFavOnly ? 'Радио: только избранные ♥' : 'Радио: все станции';
        } else if (ch == 'y') {
          final icy = controller.liveIcyTitle?.trim() ?? '';
          if (icy.isEmpty) {
            _toast = 'В эфире пока нет названия трека (ICY)';
          } else {
            _searchScope = SearchScope.tracks;
            _searchQuery = icy;
            _switchTab(StudioTab.search);
            unawaited(_runSearch(icy));
          }
        } else if (ch == 'g') {
          _radioFavOnly = false;
          _radioQuery = '';
          _radioStations = RadioService.curatedStations;
          _cursor = 0;
          _toast = 'Загружены ${_radioStations.length} кураторских станций';
        }
    }
  }

  void _switchTab(StudioTab next) {
    activeTab = next;
    _queueFocused = false;
    if (stageView != StudioStageView.miniBar) {
      stageView = StudioStageView.split;
    }
    _cursor = 0;
  }

  void _openSettingsModal() {
    _showHelpModal = false;
    _commandPalette.close();
    _quickFinder.close();
    _showSettingsModal = !_showSettingsModal;
    _settingsCursor = 0;
    _settingsScrollStart = 0;
    if (_showSettingsModal) {
      _cachedAudioDevices = controller.listAudioDevices();
    }
  }

  static const List<String> _searchSourceOrder = [
    'auto',
    'yandex',
    'vk',
    'youtube',
    'soundcloud',
    'archive',
  ];

  static String _searchSourceLabel(String mode) => switch (mode) {
        'yandex' || 'ym' => 'Яндекс Музыка',
        'vk' => 'VK Музыка',
        'youtube' || 'yt' => 'YouTube',
        'soundcloud' || 'sc' => 'SoundCloud',
        'archive' => 'Archive',
        _ => 'Авто',
      };

  void _cycleSearchSource(int dir) {
    final cur = _searchSourceOrder.indexOf(controller.searchSourceMode);
    final nextIdx =
        ((cur < 0 ? 0 : cur) + dir + _searchSourceOrder.length) %
            _searchSourceOrder.length;
    final next = _searchSourceOrder[nextIdx];
    controller.setSearchSourceMode(next);
    _toast = 'Источник поиска: ${_searchSourceLabel(next)}';
    if (activeTab == StudioTab.search &&
        _searchScope == SearchScope.tracks &&
        _searchQuery.isNotEmpty) {
      unawaited(_runSearch(_searchQuery));
    }
  }

  Future<void> _scanLocalDeviceInBackground() async {
    if (_isBusy) return;
    _isBusy = true;
    _toast = '⌕ Сканирование локальной музыки на ПК...';
    try {
      final summary = await controller.downloadService.scanDeviceMusic(
        extraFolders: controller.customScanFolders,
        onProgress: (msg) => _toast = '⌕ $msg',
      );
      _toast = summary.addedCount > 0
          ? '✓ Найдено и добавлено: ${summary.addedCount} локальных треков'
          : '✓ Новых локальных треков не найдено (проверено ${summary.scannedFiles})';
    } catch (e) {
      _toast = 'Ошибка сканирования: $e';
    } finally {
      _isBusy = false;
    }
  }

  void _handleSettingsKey(TuiKeyEvent ev, String ch) {
    const itemCount = 24;
    if (ev.key == TuiKey.escape || ch == 'o' || ch == 'O' || ch == 'q') {
      _showSettingsModal = false;
      return;
    }
    if (ev.key == TuiKey.up || ch == 'k') {
      _settingsCursor = (_settingsCursor - 1 + itemCount) % itemCount;
      return;
    }
    if (ev.key == TuiKey.down || ch == 'j') {
      _settingsCursor = (_settingsCursor + 1) % itemCount;
      return;
    }
    if (ev.key == TuiKey.home) {
      _settingsCursor = 0;
      return;
    }
    if (ev.key == TuiKey.end) {
      _settingsCursor = itemCount - 1;
      return;
    }
    final isBack = ev.key == TuiKey.left || ch == '-' || ch == 'h';
    final isFwd = ev.key == TuiKey.right ||
        ev.key == TuiKey.enter ||
        ch == ' ' ||
        ch == '+' ||
        ch == '=' ||
        ch == 'l';
    if (!isBack && !isFwd) return;
    final dir = isBack ? -1 : 1;

    switch (_settingsCursor) {
      case 0: // Качество потока
        final modes = AudioQualityMode.values;
        final next = modes[(controller.qualityMode.index + dir + modes.length) % modes.length];
        controller.setQualityMode(next);
        _toast = 'Качество: ${next.label}';
      case 1: // WASAPI Exclusive
        controller.setWasapiExclusive(!controller.wasapiExclusive);
        _toast = 'WASAPI Exclusive: ${controller.wasapiExclusive ? "ВКЛ (Bit-Perfect)" : "ВЫКЛ"}';
      case 2: // Аудио-устройство
        if (_cachedAudioDevices.isEmpty) {
          _cachedAudioDevices = controller.listAudioDevices();
        }
        final idx = _cachedAudioDevices.indexWhere((d) => d.name == controller.audioDevice);
        final nextIdx = ((idx < 0 ? 0 : idx) + dir + _cachedAudioDevices.length) %
            _cachedAudioDevices.length;
        final dev = _cachedAudioDevices[nextIdx];
        controller.setAudioDevice(dev.name);
        _toast = 'ЦАП / Выход: ${dev.description}';
      case 3: // Тема (5 тем включая Chameleon)
        final themes = CliDesignTheme.values;
        final next = themes[(controller.designTheme.index + dir + themes.length) % themes.length];
        controller.setTheme(next);
        _toast = 'Тема: ${next.label}';
      case 4: // Профиль БД
        final profs = LibraryProfile.values;
        final next = profs[(controller.profile.index + dir + profs.length) % profs.length];
        controller.switchProfile(next);
        _resetProfileViews();
        _toast = 'Профиль БД: ${next.label}';
      case 5: // Графика обложек
        final styles = CoverRenderStyle.values;
        _coverStyle = styles[(_coverStyle.index + dir + styles.length) % styles.length];
        controller.db.setSetting('cli_cover_style', _coverStyle.name);
        _toast = 'Графика обложек: ${_coverStyleDisplayLabel(_coverStyle)}';
      case 6: // Эффект обложки
        final fxs = CoverMotionFx.values;
        _coverFx = fxs[(_coverFx.index + dir + fxs.length) % fxs.length];
        controller.db.setSetting('cli_cover_fx', _coverFx.name);
        _toast = 'Эффект обложки: ${_coverFx.label}';
      case 7: // Фон Zen Stage
        final bgs = ZenBackdrop.values;
        _zenBackdrop = bgs[(_zenBackdrop.index + dir + bgs.length) % bgs.length];
        controller.db.setSetting('cli_zen_backdrop', _zenBackdrop.name);
        _toast = 'Фон Zen Stage: ${_zenBackdrop.label}';
      case 8: // Визуализатор (8 режимов)
        final vis = VisualizerMode.values;
        _visualizerMode = vis[(_visualizerMode.index + dir + vis.length) % vis.length];
        controller.db.setSetting('cli_visualizer_mode', _visualizerMode.name);
        _toast = 'Визуализатор: ${_visualizerMode.label}';
      case 9: // Эквалайзер / Пресет
        if (ev.key == TuiKey.enter || ch == ' ') {
          controller.applyEqualizer(enabled: !controller.eqEnabled);
          _toast = 'Эквалайзер: ${controller.eqEnabled ? "ВКЛ" : "ВЫКЛ"}';
        } else {
          final presets = controller.allEqPresets();
          final cur = presets.indexWhere((p) => p.id == controller.eqPresetId);
          final next = presets[((cur < 0 ? 0 : cur) + dir + presets.length) % presets.length];
          controller.applyEqualizer(
            enabled: next.id != 'flat',
            presetId: next.id,
            gains: next.gains,
            preampDb: next.preampDb,
          );
          _toast = 'Пресет EQ: ${next.name}';
        }
      case 10: // Кроссфейд
        controller.setCrossfade(controller.crossfadeSec + dir);
        _toast = 'Кроссфейд: ${controller.crossfadeSec} сек.';
      case 11: // Скорость
        controller.setSpeed(((controller.speed * 10).round() + dir) / 10.0);
        _toast = 'Скорость: ${controller.speed.toStringAsFixed(1)}x';
      case 12: // Нормализация и тишина
        final stateIdx = (controller.normalizeLoudness ? 1 : 0) +
            (controller.trimSilence ? 2 : 0);
        final nextState = (stateIdx + dir + 4) % 4;
        controller.applyEqualizer(
          normalize: (nextState & 1) != 0,
          trim: (nextState & 2) != 0,
        );
        _toast =
            'Динам. норм: ${controller.normalizeLoudness ? "ВКЛ" : "ВЫКЛ"} • Обрезка тишины: ${controller.trimSilence ? "ВКЛ" : "ВЫКЛ"}';
      case 13: // Перемешивание
        controller.toggleShuffle();
        _toast = controller.shuffle
            ? 'Перемешивание: ВКЛ (очередь перемешана)'
            : 'Перемешивание: ВЫКЛ';
      case 14: // Повтор
        final reps = RepeatMode.values;
        controller.repeatMode =
            reps[(controller.repeatMode.index + dir + reps.length) % reps.length];
        _toast = 'Повтор: ${controller.repeatMode.label}';
      case 15: // Таймер сна
        controller.cycleSleepTimer();
        final rem = controller.sleepRemaining;
        _toast = controller.sleepEndOfTrack
            ? 'Таймер сна: в конце трека'
            : (rem != null
                ? 'Таймер сна: ${max(1, (rem.inSeconds / 60).ceil())} мин.'
                : 'Таймер сна: Выкл');
      case 16: // Экспорт Now Playing (OBS / Discord)
        controller.setExportNowPlaying(!controller.exportNowPlaying);
        _toast =
            'Экспорт Now Playing: ${controller.exportNowPlaying ? "ВКЛ (OBS/Discord)" : "ВЫКЛ"}';
      case 17: // Глобальные медиа-клавиши
        controller.setGlobalMediaKeys(!controller.globalMediaKeys);
        _toast =
            'Глобальные медиа-клавиши: ${controller.globalMediaKeys ? "ВКЛ" : "ВЫКЛ"}';
      case 18: // Окно Discord
        unawaited(_toggleDiscordWindow());
      case 19: // Аудио-драйвер (WASAPI / OpenAL)
        final nextAo =
            controller.audioBackend == 'wasapi' ? 'openal' : 'wasapi';
        controller.setAudioBackend(nextAo);
        _toast = nextAo == 'openal'
            ? 'Аудио-драйвер: OpenAL (режим совместимости Discord)'
            : 'Аудио-драйвер: WASAPI (Стандарт)';
      case 20: // Источник поиска
        _cycleSearchSource(dir);
      case 21: // Яндекс / VK API токены
        _toast = 'Укажите токен через палитру «:»: /ym-token <токен> или /vk-token <токен>';
      case 22: // Удалить дубликаты в БД
        final rm = controller.db.removeDuplicateTracks();
        _toast = rm > 0
            ? '✓ Удалено дубликатов: $rm'
            : '✓ Дубликатов в библиотеке не найдено';
      case 23: // Сканировать ПК
        _showSettingsModal = false;
        unawaited(_scanLocalDeviceInBackground());
    }
  }

  Future<void> _handleMouseEvent(TuiKeyEvent ev) async {
    if (ev.key == TuiKey.mouseWheelUp) {
      if (_commandPalette.isOpen) {
        await _handleKey(const TuiKeyEvent(TuiKey.up));
        return;
      }
      if (_quickFinder.isOpen) {
        await _handleKey(const TuiKeyEvent(TuiKey.up));
        return;
      }
      if (_showSettingsModal) {
        _settingsCursor = (_settingsCursor - 1 + 24) % 24;
        return;
      }
      if (_queueFocused ||
          (ev.mouseX != null &&
              ev.mouseY != null &&
              ev.mouseX! >= _rightPaneStartX &&
              ev.mouseX! < _rightPaneEndX &&
              ev.mouseY! >= _companionBodyTopY &&
              ev.mouseY! <= _companionBodyBotY &&
              companionPane == CompanionPane.queue)) {
        if (controller.queue.isNotEmpty) {
          _queueCursor =
              (_queueCursor - 1).clamp(0, controller.queue.length - 1);
        }
        return;
      }
      final len = _currentListLength();
      if (len > 0) _cursor = (_cursor - 2).clamp(0, len - 1);
      return;
    }
    if (ev.key == TuiKey.mouseWheelDown) {
      if (_commandPalette.isOpen) {
        await _handleKey(const TuiKeyEvent(TuiKey.down));
        return;
      }
      if (_quickFinder.isOpen) {
        await _handleKey(const TuiKeyEvent(TuiKey.down));
        return;
      }
      if (_showSettingsModal) {
        _settingsCursor = (_settingsCursor + 1) % 24;
        return;
      }
      if (_queueFocused ||
          (ev.mouseX != null &&
              ev.mouseY != null &&
              ev.mouseX! >= _rightPaneStartX &&
              ev.mouseX! < _rightPaneEndX &&
              ev.mouseY! >= _companionBodyTopY &&
              ev.mouseY! <= _companionBodyBotY &&
              companionPane == CompanionPane.queue)) {
        if (controller.queue.isNotEmpty) {
          _queueCursor =
              (_queueCursor + 1).clamp(0, controller.queue.length - 1);
        }
        return;
      }
      final len = _currentListLength();
      if (len > 0) _cursor = (_cursor + 2).clamp(0, len - 1);
      return;
    }

    if (ev.key != TuiKey.mouseClick) return;
    final mx = ev.mouseX ?? -1;
    final my = ev.mouseY ?? -1;
    if (mx < 0 || my < 0) return;

    if (_commandPalette.isOpen) {
      _commandPalette.close();
      return;
    }
    if (_quickFinder.isOpen) {
      _quickFinder.close();
      return;
    }

    // Bottom dock transport, seek bar, mute & volume bar (both standard & mini-bar)
    if (my == _seekRowY) {
      if (_prevBtnHitbox != null &&
          mx >= _prevBtnHitbox!.x0 &&
          mx < _prevBtnHitbox!.x1) {
        await _safePrevious();
        return;
      }
      if (_playBtnHitbox != null &&
          mx >= _playBtnHitbox!.x0 &&
          mx < _playBtnHitbox!.x1) {
        controller.togglePlayPause();
        _toast = controller.isPlaying ? '▶ Воспроизведение' : '⏸ Пауза';
        return;
      }
      if (_nextBtnHitbox != null &&
          mx >= _nextBtnHitbox!.x0 &&
          mx < _nextBtnHitbox!.x1) {
        await _safeNext();
        return;
      }
      if (_muteBtnHitbox != null &&
          mx >= _muteBtnHitbox!.x0 &&
          mx < _muteBtnHitbox!.x1) {
        controller.toggleMute();
        _toast = controller.isMuted ? 'Звук выключен (MUTE)' : 'Звук включён';
        return;
      }
      if (_volBarHitbox != null &&
          mx >= _volBarHitbox!.x0 &&
          mx < _volBarHitbox!.x1) {
        final span = max(1, _volBarHitbox!.x1 - _volBarHitbox!.x0 - 1);
        final v = ((mx - _volBarHitbox!.x0) / span).clamp(0.05, 1.0);
        if (controller.isMuted) controller.toggleMute();
        controller.setVolume(v);
        _toast = 'Громкость ${(controller.volume * 100).round()}%';
        return;
      }
      if (controller.isMuted &&
          _volBarHitbox != null &&
          mx >= _volBarHitbox!.x1 &&
          mx < _volBarHitbox!.x1 + 7) {
        controller.toggleMute();
        _toast = 'Звук включён';
        return;
      }
      if (_seekBarWidth > 0 &&
          !controller.isLiveStream &&
          controller.durationMs > 0 &&
          mx >= _seekBarStartX &&
          mx < _seekBarStartX + _seekBarWidth) {
        final ratio =
            ((mx - _seekBarStartX) / max(1, _seekBarWidth - 1)).clamp(0.0, 1.0);
        controller.seekMs((controller.durationMs * ratio).round());
        return;
      }
    }

    final isMini = _lastFrameH < 14 || stageView == StudioStageView.miniBar;
    if (!isMini) {
      if (_stageBadgeHitbox != null &&
          my == _stageBadgeHitbox!.y &&
          mx >= _stageBadgeHitbox!.x0 &&
          mx < _stageBadgeHitbox!.x1) {
        stageView = stageView.next;
        controller.db.setSetting('cli_stage_view', stageView.name);
        if (stageView != StudioStageView.split &&
            stageView != StudioStageView.cinemaLyrics) {
          _queueFocused = false;
        }
        _toast = 'Вид сцены: ${stageView.label}';
        return;
      }
      if (_paletteBtnHitbox != null &&
          my == _paletteBtnHitbox!.y &&
          mx >= _paletteBtnHitbox!.x0 &&
          mx < _paletteBtnHitbox!.x1) {
        _openCommandPalette();
        return;
      }
      if (_finderBtnHitbox != null &&
          my == _finderBtnHitbox!.y &&
          mx >= _finderBtnHitbox!.x0 &&
          mx < _finderBtnHitbox!.x1) {
        _openQuickFinder();
        return;
      }
      if (_settingsBtnHitbox != null &&
          my == _settingsBtnHitbox!.y &&
          mx >= _settingsBtnHitbox!.x0 &&
          mx < _settingsBtnHitbox!.x1) {
        _openSettingsModal();
        return;
      }
      if (my == 1) {
        for (final hit in _tabHitboxes) {
          if (mx >= hit.x0 && mx < hit.x1) {
            _switchTab(hit.tab);
            return;
          }
        }
      }
    }

    if (_showSettingsModal && my >= 4 && my < _lastFrameH - 5) {
      final clicked = (_settingsScrollStart + (my - 4)).clamp(0, 23);
      if (clicked == _settingsCursor) {
        _handleSettingsKey(const TuiKeyEvent(TuiKey.right), '');
      } else {
        _settingsCursor = clicked;
      }
      return;
    }

    if (!isMini &&
        !_showHelpModal &&
        !_showSettingsModal &&
        stageView == StudioStageView.split) {
      if (my == _stageHeaderY &&
          mx >= _rightPaneStartX &&
          mx < _rightPaneEndX) {
        _visualizerMode = _visualizerMode.next;
        controller.db.setSetting('cli_visualizer_mode', _visualizerMode.name);
        _toast = 'Визуализатор: ${_visualizerMode.label}';
        return;
      }

      if (my == _companionHeaderY &&
          mx >= _rightPaneStartX &&
          mx < _rightPaneEndX) {
        for (final hit in _companionTabHitboxes) {
          if (mx >= hit.x0 && mx < hit.x1) {
            if (hit.pane == CompanionPane.queue) {
              if (companionPane == CompanionPane.queue) {
                _queueFocused = !_queueFocused;
              } else {
                companionPane = CompanionPane.queue;
                _queueFocused = true;
              }
              if (_queueFocused && controller.queue.isNotEmpty) {
                _queueCursor =
                    (controller.currentIndex >= 0 ? controller.currentIndex : 0)
                        .clamp(0, controller.queue.length - 1);
              }
            } else {
              companionPane = hit.pane;
              _queueFocused = false;
            }
            _toast = 'Панель: ${companionPane.label}';
            return;
          }
        }
        companionPane = companionPane.next;
        _queueFocused = companionPane == CompanionPane.queue;
        _toast = 'Панель: ${companionPane.label}';
        return;
      }

      if (companionPane == CompanionPane.queue &&
          mx >= _rightPaneStartX &&
          mx < _rightPaneEndX &&
          my >= _companionBodyTopY &&
          my <= _companionBodyBotY &&
          controller.queue.isNotEmpty) {
        final clickedQ = _queueScrollStart + (my - _companionBodyTopY);
        if (clickedQ >= 0 && clickedQ < controller.queue.length) {
          if (_queueFocused && clickedQ == _queueCursor) {
            unawaited(_safeJumpToQueue(clickedQ));
          } else {
            _queueFocused = true;
            _queueCursor = clickedQ;
          }
        }
        return;
      }

      final maxLeft = max<int>(20, _lastFrameW - 30);
      final leftW = (_lastFrameW * 0.61).round().clamp(min<int>(44, maxLeft), maxLeft);
      if (mx >= 1 && mx <= leftW && my >= _viewportListTopY && my < _lastFrameH - 5) {
        _queueFocused = false;
        final len = _currentListLength();
        if (len > 0) {
          final clickedIdx = _viewportStartIdx + (my - _viewportListTopY);
          if (clickedIdx >= 0 && clickedIdx < len) {
            if (clickedIdx == _cursor) {
              await _handleTabKey(const TuiKeyEvent(TuiKey.enter));
            } else {
              _cursor = clickedIdx;
            }
          }
        }
      }
    }
  }

  List<RadioStation> _visibleRadioStations() {
    if (_radioFavOnly) return _radioService.getFavorites(controller.db);
    return _radioStations;
  }

  int _currentListLength() {
    return switch (activeTab) {
      StudioTab.wave => _waveTracks.length,
      StudioTab.search => switch (_searchScope) {
          SearchScope.tracks => _searchTracks.length,
          SearchScope.artists => _searchArtists.length,
          SearchScope.playlists => _openedRemotePlaylist != null
              ? _openedRemotePlaylistTracks.length
              : _searchPlaylists.length,
        },
      StudioTab.artist =>
        _insideAlbumView ? _albumTracks.length : _artistAlbums.length,
      StudioTab.library => switch (_librarySubView) {
          LibrarySubView.albums => _openedLibraryGroup == null
              ? _libraryAlbumGroups().length
              : _filteredLibraryTracks().length,
          LibrarySubView.artists => _openedLibraryGroup == null
              ? _libraryArtistGroups().length
              : _filteredLibraryTracks().length,
          _ => _filteredLibraryTracks().length,
        },
      StudioTab.playlists => _openedLocalPlaylist != null
          ? _openedLocalPlaylistTracks.length
          : controller.db.getAllPlaylists().length,
      StudioTab.equalizer => 10,
      StudioTab.stats => 0,
      StudioTab.radio => _visibleRadioStations().length,
    };
  }

  RemoteTrack? _selectedRemoteTrack() {
    if (activeTab == StudioTab.wave &&
        _cursor >= 0 &&
        _cursor < _waveTracks.length) {
      return _waveTracks[_cursor];
    }
    if (activeTab == StudioTab.search &&
        _searchScope == SearchScope.tracks &&
        _cursor >= 0 &&
        _cursor < _searchTracks.length) {
      return _searchTracks[_cursor];
    }
    if (activeTab == StudioTab.search &&
        _searchScope == SearchScope.playlists &&
        _openedRemotePlaylist != null &&
        _cursor >= 0 &&
        _cursor < _openedRemotePlaylistTracks.length) {
      return _openedRemotePlaylistTracks[_cursor];
    }
    if (activeTab == StudioTab.artist &&
        _insideAlbumView &&
        _cursor >= 0 &&
        _cursor < _albumTracks.length) {
      return _albumTracks[_cursor];
    }
    return null;
  }

  List<Track> _rawLibraryTracks() {
    return _libraryFilter.trim().isEmpty
        ? controller.db.getAllTracks()
        : controller.db.searchTracks(_libraryFilter);
  }

  List<({String name, int count, int ldacCount, String artist})>
      _libraryAlbumGroups() {
    final map = <String, List<Track>>{};
    for (final t in _rawLibraryTracks()) {
      final alb = (t.album != null && t.album!.trim().isNotEmpty)
          ? t.album!.trim()
          : 'Синглы / Без альбома';
      map.putIfAbsent(alb, () => []).add(t);
    }
    final out = <({String name, int count, int ldacCount, String artist})>[];
    for (final e in map.entries) {
      final ldac = e.value.where((t) => t.isCdLdac).length;
      final artists = e.value.map((t) => t.artist).toSet();
      final repArtist = artists.length == 1 ? artists.first : 'Разные артисты';
      out.add((
        name: e.key,
        count: e.value.length,
        ldacCount: ldac,
        artist: repArtist,
      ));
    }
    out.sort((a, b) => b.count.compareTo(a.count));
    return out;
  }

  List<({String name, int count, int ldacCount})> _libraryArtistGroups() {
    final map = <String, List<Track>>{};
    for (final t in _rawLibraryTracks()) {
      final art = t.artist.trim().isNotEmpty ? t.artist.trim() : 'Неизвестный';
      map.putIfAbsent(art, () => []).add(t);
    }
    final out = <({String name, int count, int ldacCount})>[];
    for (final e in map.entries) {
      out.add((
        name: e.key,
        count: e.value.length,
        ldacCount: e.value.where((t) => t.isCdLdac).length,
      ));
    }
    out.sort((a, b) => b.count.compareTo(a.count));
    return out;
  }

  List<Track> _filteredLibraryTracks() {
    var raw = _rawLibraryTracks();

    if (_librarySubView == LibrarySubView.albums &&
        _openedLibraryGroup != null) {
      raw = raw.where((t) {
        final alb = (t.album != null && t.album!.trim().isNotEmpty)
            ? t.album!.trim()
            : 'Синглы / Без альбома';
        return alb == _openedLibraryGroup;
      }).toList()
        ..sort((a, b) => a.addedAt.compareTo(b.addedAt));
    } else if (_librarySubView == LibrarySubView.artists &&
        _openedLibraryGroup != null) {
      raw = raw.where((t) {
        final art = t.artist.trim().isNotEmpty ? t.artist.trim() : 'Неизвестный';
        return art == _openedLibraryGroup;
      }).toList();
    } else if (_librarySubView == LibrarySubView.allTracks) {
      // Auto-deduplicate tracks preferring CD (LDAC) & existing local files
      final best = <String, Track>{};
      for (final t in raw) {
        final key =
            '${t.artist.trim().toLowerCase()}|${t.title.trim().toLowerCase()}';
        final existing = best[key];
        if (existing == null) {
          best[key] = t;
          continue;
        }
        final tScore = (t.isCdLdac ? 10000 : 0) +
            (t.bitrateKbps ?? 0) +
            (File(t.filePath).existsSync() ? 500 : 0);
        final eScore = (existing.isCdLdac ? 10000 : 0) +
            (existing.bitrateKbps ?? 0) +
            (File(existing.filePath).existsSync() ? 500 : 0);
        if (tScore > eScore) best[key] = t;
      }
      raw = best.values.toList();
    }

    if (_libraryFavOnly || _librarySubView == LibrarySubView.favorites) {
      final favs = controller.db.loadFavoriteIds();
      return raw.where((t) => favs.contains(t.id)).toList();
    }
    return raw;
  }

  void _toggleFavoriteTrack(Track t) {
    final favs = controller.db.loadFavoriteIds();
    if (favs.contains(t.id)) {
      favs.remove(t.id);
      _toast = '♡ Убрано из любимых: ${t.title}';
    } else {
      favs.add(t.id);
      _toast = '♥ В любимых: ${t.title}';
    }
    controller.db.saveFavoriteIds(favs);
  }

  Future<void> _loadWave({required bool autoPlay}) async {
    final gen = ++_waveGen;
    _isBusy = true;
    _toast = '~ Загрузка «Моей волны» (${_waveMood.label})...';
    try {
      final feed = await controller.waveService.buildFeed(mood: _waveMood);
      if (gen != _waveGen) return;
      _waveTracks = feed.tracks;
      _cursor = 0;
      _toast = feed.tracks.isEmpty
          ? 'Волна пуста — послушайте или импортируйте пару треков'
          : 'Волна (${_waveMood.label}): ${feed.tracks.length} треков';
      if (autoPlay && feed.tracks.isNotEmpty) {
        await _playRemoteList(feed.tracks, 0);
      }
    } catch (e) {
      if (gen == _waveGen) _toast = 'Ошибка волны: $e';
    } finally {
      if (gen == _waveGen) _isBusy = false;
    }
  }

  Future<void> _runSearch(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    controller.db.addSearchHistory(trimmed);
    final gen = ++_searchGen;
    _isBusy = true;
    final srcMode = controller.searchSourceMode;
    _toast = '⌕ Поиск «$trimmed» (${_searchSourceLabel(srcMode)} • ${controller.qualityMode.label})...';
    try {
      if (_searchScope == SearchScope.tracks) {
        final res = await controller.catalog.searchTracks(
          trimmed,
          noCensure: controller.qualityMode.isNoCensure,
          sourceMode: srcMode,
        );
        if (gen != _searchGen) return;
        _searchTracks = res;
        _toast = 'Найдено треков: ${_searchTracks.length}';
      } else if (_searchScope == SearchScope.artists) {
        final res = await controller.catalog.searchArtists(trimmed);
        if (gen != _searchGen) return;
        _searchArtists = res;
        _toast = 'Найдено артистов: ${_searchArtists.length}';
      } else {
        final res = await controller.catalog.searchUserPlaylists(trimmed);
        if (gen != _searchGen) return;
        _searchPlaylists = res;
        _openedRemotePlaylist = null;
        _toast = 'Найдено плейлистов: ${_searchPlaylists.length}';
      }
      _cursor = 0;
    } catch (e) {
      if (gen == _searchGen) _toast = 'Ошибка поиска: $e';
    } finally {
      if (gen == _searchGen) _isBusy = false;
    }
  }

  Future<void> _openArtist(RemoteArtist artist) async {
    final gen = ++_artistGen;
    activeTab = StudioTab.artist;
    _insideAlbumView = false;
    _isBusy = true;
    controller.currentArtist = artist;
    _toast = 'Загрузка дискографии «${artist.name}»...';
    try {
      final res = await Future.wait<dynamic>([
        controller.catalog.getArtistDescription(artist.name),
        controller.catalog.getArtistDiscography(
          artist.id,
          artist.name,
          noCensure: controller.qualityMode.isNoCensure,
        ),
      ]);
      if (gen != _artistGen) return;
      _artistBio = res[0] as String?;
      _artistAlbums = res[1] as List<RemoteAlbum>;
      _cursor = 0;
      final restored = _artistAlbums.where((a) => a.isRestoredAlbum).length;
      _toast = restored > 0
          ? '${artist.name}: ${_artistAlbums.length} релизов ($restored удалённых восстановлено!)'
          : '${artist.name}: ${_artistAlbums.length} релизов';
    } catch (e) {
      if (gen == _artistGen) _toast = 'Ошибка артиста: $e';
    } finally {
      if (gen == _artistGen) _isBusy = false;
    }
  }

  Future<void> _openAlbum(RemoteAlbum album) async {
    final gen = ++_albumGen;
    _isBusy = true;
    controller.currentAlbum = album;
    _toast = 'Загрузка альбома «${album.title}»...';
    try {
      final tracks = await controller.catalog.getAlbumTracks(
        album,
        noCensure: controller.qualityMode.isNoCensure,
      );
      if (gen != _albumGen) return;
      _albumTracks = tracks;
      _insideAlbumView = true;
      _cursor = 0;
      final restored = _albumTracks.where((t) => t.isRestoredTrack).length;
      final unc = _albumTracks.where((t) => t.isUncensoredReplacement).length;
      _toast = (restored > 0 || unc > 0)
          ? '${album.title}: восст. $restored, без ценз. $unc'
          : '${album.title}: ${_albumTracks.length} треков';
    } catch (e) {
      if (gen == _albumGen) _toast = 'Ошибка альбома: $e';
    } finally {
      if (gen == _albumGen) _isBusy = false;
    }
  }

  Future<void> _openRemotePlaylist(RemotePlaylist pl) async {
    _isBusy = true;
    _toast = 'Загрузка плейлиста «${pl.title}»...';
    try {
      _openedRemotePlaylist = pl;
      _openedRemotePlaylistTracks =
          await controller.catalog.getUserPlaylistTracks(pl);
      _cursor = 0;
      _toast = '${pl.title}: ${_openedRemotePlaylistTracks.length} т.';
    } catch (e) {
      _toast = 'Ошибка плейлиста: $e';
    } finally {
      _isBusy = false;
    }
  }

  Future<void> _playRemoteList(
    List<RemoteTrack> list,
    int idx, {
    String? fallbackAlbum,
    String? fallbackArt,
    bool preserveOrder = false,
  }) async {
    final t = list[idx.clamp(0, list.length - 1)];
    _toast = '⟳ Запуск (${controller.qualityMode.label}): ${t.title}...';
    try {
      await controller.playRemoteQueue(
        list,
        index: idx,
        fallbackAlbum: fallbackAlbum,
        fallbackArt: fallbackArt,
        shuffleOverride: preserveOrder ? false : null,
      );
      _toast = '▶ ${t.artist} — ${t.title}';
    } catch (e) {
      _toast = 'Ошибка запуска: $e';
    }
  }

  Future<void> _shufflePlayCurrentView() async {
    try {
      switch (activeTab) {
        case StudioTab.artist:
          if (!_insideAlbumView && _artistAlbums.isNotEmpty) {
            await _openAlbum(_artistAlbums[_clampIdx(_artistAlbums.length)]);
          }
          if (_insideAlbumView && _albumTracks.isNotEmpty) {
            await controller.playRemoteQueueShuffled(
              _albumTracks,
              fallbackAlbum: controller.currentAlbum?.title,
              fallbackArt: controller.currentAlbum?.coverUrl,
            );
            _toast =
                '🔀 Альбом «${controller.currentAlbum?.title ?? ""}» перемешан (${_albumTracks.length} т.)';
            return;
          }
          _toast = 'Откройте артиста или альбом для перемешивания';
        case StudioTab.playlists:
          if (_openedLocalPlaylist == null) {
            final pls = controller.db.getAllPlaylists();
            if (pls.isEmpty) {
              _toast = 'Нет плейлистов для перемешивания';
              return;
            }
            _openedLocalPlaylist = pls[_clampIdx(pls.length)];
            _openedLocalPlaylistTracks =
                controller.db.getTracksByPlaylist(_openedLocalPlaylist!.id);
            _cursor = 0;
          }
          if (_openedLocalPlaylistTracks.isEmpty) {
            _toast = 'Плейлист «${_openedLocalPlaylist!.name}» пуст';
            return;
          }
          await controller.playTracksShuffled(_openedLocalPlaylistTracks);
          _toast =
              '🔀 Плейлист «${_openedLocalPlaylist!.name}» перемешан (${_openedLocalPlaylistTracks.length} т.)';
        case StudioTab.search:
          if (_searchScope == SearchScope.playlists) {
            if (_openedRemotePlaylist == null && _searchPlaylists.isNotEmpty) {
              await _openRemotePlaylist(
                _searchPlaylists[_clampIdx(_searchPlaylists.length)],
              );
            }
            if (_openedRemotePlaylist != null &&
                _openedRemotePlaylistTracks.isNotEmpty) {
              await controller.playRemoteQueueShuffled(
                _openedRemotePlaylistTracks,
                fallbackAlbum: _openedRemotePlaylist?.title,
                fallbackArt: _openedRemotePlaylist?.coverUrl,
              );
              _toast =
                  '🔀 Плейлист «${_openedRemotePlaylist!.title}» перемешан (${_openedRemotePlaylistTracks.length} т.)';
              return;
            }
          } else if (_searchScope == SearchScope.tracks &&
              _searchTracks.isNotEmpty) {
            await controller.playRemoteQueueShuffled(_searchTracks);
            _toast =
                '🔀 Результаты поиска перемешаны (${_searchTracks.length} т.)';
            return;
          }
          _toast = 'Выберите треки или плейлист для перемешивания';
        case StudioTab.library:
          if (_openedLibraryGroup == null &&
              _librarySubView == LibrarySubView.albums) {
            final groups = _libraryAlbumGroups();
            if (groups.isNotEmpty) {
              _openedLibraryGroup = groups[_clampIdx(groups.length)].name;
              _cursor = 0;
            }
          } else if (_openedLibraryGroup == null &&
              _librarySubView == LibrarySubView.artists) {
            final groups = _libraryArtistGroups();
            if (groups.isNotEmpty) {
              _openedLibraryGroup = groups[_clampIdx(groups.length)].name;
              _cursor = 0;
            }
          }
          final tracks = _filteredLibraryTracks();
          if (tracks.isEmpty) {
            _toast = 'Нет треков для перемешивания';
            return;
          }
          await controller.playTracksShuffled(tracks);
          _toast = '🔀 Медиатека перемешана (${tracks.length} т.)';
        case StudioTab.wave:
          if (_waveTracks.isEmpty) {
            _toast = 'Волна ещё загружается';
            return;
          }
          await controller.playRemoteQueueShuffled(_waveTracks);
          _toast = '🔀 Волна перемешана (${_waveTracks.length} т.)';
        default:
          controller.toggleShuffle();
          _toast = controller.shuffle
              ? 'Перемешивание: ВКЛ (очередь перемешана)'
              : 'Перемешивание: ВЫКЛ (исходный порядок)';
      }
    } catch (e) {
      _toast = 'Ошибка перемешивания: $e';
    }
  }

  Future<void> _playRadioStation(RadioStation st) async {
    _toast = '◈ Подключение к ${st.name} (${st.bitrateLabel})...';
    try {
      await controller.playLiveStream(
        id: st.id,
        title: st.name,
        genre: st.genre,
        streamUrl: st.streamUrl,
        bitrateLabel: st.bitrateLabel,
        artworkUrl: st.artworkUrl,
      );
      _toast = '◈ В эфире: ${st.name} [${st.bitrateLabel}]';
    } catch (e) {
      _toast = 'Ошибка радио: $e';
    }
  }

  Future<void> _searchRadio(String query) async {
    final gen = ++_radioGen;
    final q = query.trim();
    if (q.isEmpty) {
      _radioStations = RadioService.curatedStations;
      _cursor = 0;
      _toast = 'Радио: ${_radioStations.length} кураторских станций';
      return;
    }
    _isBusy = true;
    _toast = '◈ Поиск радиостанций «$q»...';
    try {
      final found = await _radioService.searchStations(q);
      if (gen != _radioGen) return;
      _radioStations = found;
      _radioFavOnly = false;
      _cursor = 0;
      _toast = found.isEmpty
          ? 'Станции «$q» не найдены'
          : 'Найдено станций: ${found.length}';
    } catch (e) {
      if (gen == _radioGen) _toast = 'Ошибка поиска радио: $e';
    } finally {
      if (gen == _radioGen) _isBusy = false;
    }
  }

  Future<void> _downloadRemote(RemoteTrack tr) async {
    final entry = _DownloadEntry('${tr.artist} — ${tr.title}', 'В очереди');
    _downloadsLog.insert(0, entry);
    companionPane = CompanionPane.downloads;
    try {
      final saved = await controller.downloadService.downloadTrack(
        tr,
        qualityMode: controller.qualityMode,
        onStatus: (s) => entry.status = s,
        onProgress: (r, total) {
          if (total > 0) {
            entry.status = '${((r * 100) ~/ total).clamp(0, 100)}%';
          }
        },
      );
      entry.status = '✔ ${saved.bitrateKbps ?? 320}k';
      _toast = 'Скачано: ${saved.title}';
    } catch (e) {
      entry.status = '✖ Ошибка';
      _toast = 'Ошибка скачивания: $e';
    }
  }

  Future<void> _downloadAlbum(RemoteAlbum alb) async {
    final entry = _DownloadEntry('Альбом: ${alb.title}', 'Получение треклиста');
    _downloadsLog.insert(0, entry);
    companionPane = CompanionPane.downloads;
    try {
      final tracks = await controller.catalog.getAlbumTracks(
        alb,
        noCensure: controller.qualityMode.isNoCensure,
      );
      final pl = controller.db.createPlaylist(
        name: '${alb.artistName} — ${alb.title}',
        artworkPath: alb.coverUrl,
      );
      final saved = await controller.downloadService.downloadTracksParallel(
        tracks,
        qualityMode: controller.qualityMode,
        targetPlaylistId: pl.id,
        concurrency: 3,
        onProgress: (done, total, title) {
          entry.status = '$done/$total: $title';
        },
      );
      if (saved.length == tracks.length) {
        entry.status = '✔ Готово (${saved.length}/${tracks.length} т.)';
        _toast = 'Альбом «${alb.title}» скачан (${saved.length}/${tracks.length} т.) в плейлист!';
      } else {
        final savedKeys = saved
            .map((t) => '${t.artist.trim().toLowerCase()}|${t.title.trim().toLowerCase()}')
            .toSet();
        final missed = tracks
            .where((rt) => !savedKeys
                .contains('${rt.artist.trim().toLowerCase()}|${rt.title.trim().toLowerCase()}'))
            .map((rt) => rt.title)
            .toList();
        final missedCount = tracks.length - saved.length;
        entry.status = '⚠ ${saved.length}/${tracks.length} т. (ошибка: $missedCount)';
        final sampleMissed = missed.isNotEmpty ? ' — не найден: ${missed.take(2).join(', ')}' : '';
        _toast =
            'Альбом «${alb.title}»: скачано ${saved.length}/${tracks.length}$sampleMissed';
      }
    } catch (e) {
      entry.status = '✖ Ошибка';
      _toast = 'Ошибка скачивания альбома: $e';
    }
  }

  Future<void> _upgradeStandardToLdacPlus() async {
    final sum = controller.downloadService.scanStorage();
    if (sum.standardTracks.isEmpty) {
      _toast = 'Все треки уже в CD (LDAC)!';
      return;
    }
    controller.setQualityMode(AudioQualityMode.ldacPlus);
    companionPane = CompanionPane.downloads;
    final entry =
        _DownloadEntry('Апгрейд ${sum.standardTracks.length} т. -> LDAC+', 'Старт');
    _downloadsLog.insert(0, entry);
    for (var i = 0; i < sum.standardTracks.length; i++) {
      final tr = sum.standardTracks[i];
      entry.status = '${i + 1}/${sum.standardTracks.length}: ${tr.title}';
      try {
        await controller.downloadService.downloadTrack(
          RemoteTrack(
            id: tr.id,
            title: tr.title,
            artist: tr.artist,
            album: tr.album,
            durationMs: tr.durationMs,
            artworkUrl: tr.artworkPath,
            sourceId: 'yt_dlp_yt',
            pageUrl: tr.sourceUrl ?? 'ytsearch1:${tr.artist} - ${tr.title}',
          ),
          qualityMode: AudioQualityMode.ldacPlus,
          replaceTrackId: tr.id,
        );
      } catch (_) {}
    }
    entry.status = '✔ Завершено';
  }

  // ==================== ATOMIC FRAME RENDERER ====================

  double _currentEnergy() {
    final t = controller.currentTrack;
    if (!controller.isPlaying || t == null || controller.isResolving) {
      return 0.14;
    }
    final base = 0.52 +
        0.34 * sin(_frameTick * 0.23).abs() +
        0.14 * cos(_frameTick * 0.41).abs();
    final volMul = 0.45 + 0.55 * controller.volume;
    final hiResMul = t.isCdLdac ? 1.08 : 0.94;
    return (base * volMul * hiResMul).clamp(0.15, 1.0);
  }

  CoverBitmap _coverForCurrentTrack(int pxW, int pxH) {
    final t = controller.currentTrack;
    var art = t?.artworkPath?.trim();
    if (art != null &&
        art.isNotEmpty &&
        !art.startsWith('http://') &&
        !art.startsWith('https://') &&
        !File(art).existsSync()) {
      art = null;
    }

    if (t != null && !t.isStreamUrl && (art == null || art.isEmpty)) {
      final fKey = '${t.artist}|${t.title}';
      if (_fallbackArtCache.containsKey(fKey)) {
        art = _fallbackArtCache[fKey];
      } else if (!_fallbackArtInFlight.contains(fKey) &&
          t.artist.trim().isNotEmpty &&
          t.title.trim().isNotEmpty) {
        _fallbackArtInFlight.add(fKey);
        final reqW = _coverStyle.isGraphicsProtocol ? 320 : pxW;
        final reqH = _coverStyle.isGraphicsProtocol ? 320 : pxH;
        unawaited(
          controller.catalog
              .searchTracks('${t.artist} ${t.title}', limit: 1)
              .then((res) {
                final url = res.isNotEmpty ? res.first.artworkUrl : null;
                _fallbackArtCache[fKey] = url;
                if (url != null && url.isNotEmpty && !_quitRequested) {
                  _coverCache.prefetch(
                    url,
                    reqW,
                    reqH,
                    highPriority: true,
                  );
                }
              })
              .catchError((_) {
                _fallbackArtCache[fKey] = null;
              })
              .whenComplete(() => _fallbackArtInFlight.remove(fKey)),
        );
      }
    }

    final reqW = _coverStyle.isGraphicsProtocol ? 320 : pxW;
    final reqH = _coverStyle.isGraphicsProtocol ? 320 : pxH;
    if (art != null && art.isNotEmpty) {
      _coverCache.prefetch(art, reqW, reqH, highPriority: true);
      final cached = _coverStyle.isGraphicsProtocol
          ? (_coverCache.getBaseCached(art) ??
              _coverCache.getCached(art, reqW, reqH))
          : _coverCache.getCached(art, reqW, reqH);
      if (cached != null) return cached;
    }

    final seed = t == null
        ? 'shirokiy_idle_${controller.profile.name}'
        : '${t.artist}|${t.title}|${controller.liveIcyTitle ?? ''}';
    final fbW = _coverStyle.isGraphicsProtocol ? max(pxW, 240) : pxW;
    final fbH = _coverStyle.isGraphicsProtocol ? max(pxH, 240) : pxH;
    return _coverCache.proceduralFallback(
      seed,
      pal,
      fbW,
      fbH,
      crimson: controller.qualityMode.isNoCensure,
    );
  }

  String _trackSeedKey() {
    final t = controller.currentTrack;
    if (t == null) return 'idle';
    return '${t.id}|${t.title}|${controller.liveIcyTitle ?? ''}';
  }

  String renderFrameWithGraphics(int totalW, int totalH) =>
      _renderFrameWithGraphicsInternal(totalW, totalH, advanceTick: true);

  String _coverStyleDisplayLabel(CoverRenderStyle style) {
    if (style == CoverRenderStyle.hdKitty && !CliConsole.supportsKittyGraphics) {
      return CliConsole.supportsSixelGraphics
          ? 'HD Kitty→Sixel'
          : 'HD Kitty→Pixel ▀';
    }
    if (style == CoverRenderStyle.hdSixel && !CliConsole.supportsSixelGraphics) {
      return 'HD Sixel→Pixel ▀';
    }
    return style.label;
  }

  String _renderFrameWithGraphicsInternal(
    int totalW,
    int totalH, {
    required bool advanceTick,
    bool allowDifferentialPsx = false,
  }) {
    final textFrame = renderFrameString(totalW, totalH, advanceTick: advanceTick);
    if (allowDifferentialPsx &&
        psxCdMode &&
        !_isAnyModalOpen &&
        psxMode.lastDifferentialFrame != null) {
      return '\x1B[?2026h\x1B[?25l${psxMode.lastDifferentialFrame!}\x1B[?2026l';
    }
    final usesNativeKitty = CliConsole.supportsKittyGraphics &&
        (_coverStyle == CoverRenderStyle.hdKitty ||
            (psxCdMode && psxMode.effectiveGraphicsBackend == PsxGraphicsBackend.kitty));
    final clearKitty = usesNativeKitty && _pendingGraphicsOverlays.isNotEmpty
        ? TerminalCoverRenderer.clearKittyGraphics
        : '';
    return '\x1B[?2026h$clearKitty$textFrame${_pendingGraphicsOverlays.join()}\x1B[?2026l';
  }

  void _resetFrameHitboxes() {
    _tabHitboxes.clear();
    _stageBadgeHitbox = null;
    _paletteBtnHitbox = null;
    _finderBtnHitbox = null;
    _settingsBtnHitbox = null;
    _rightPaneStartX = -1;
    _rightPaneEndX = -1;
    _stageHeaderY = -1;
    _companionHeaderY = -1;
    _companionBodyTopY = -1;
    _companionBodyBotY = -1;
    _companionTabHitboxes.clear();
    _seekRowY = -1;
    _seekBarStartX = -1;
    _seekBarWidth = 0;
    _prevBtnHitbox = null;
    _playBtnHitbox = null;
    _nextBtnHitbox = null;
    _muteBtnHitbox = null;
    _volBarHitbox = null;
  }

  String renderFrameString(int totalW, int totalH, {bool advanceTick = true}) {
    if (advanceTick) {
      _frameTick++;
    }
    _pendingGraphicsOverlays.clear();
    _resetFrameHitboxes();
    syncLyricsFromCache();
    _activePalette = _resolveActivePalette();

    final isCompact = totalH < 14 || stageView == StudioStageView.miniBar;
    final w = totalW.clamp(isCompact ? 40 : 76, 400);
    final h = totalH.clamp(3, 160);
    _lastFrameW = w;
    _lastFrameH = h;

    final crimson = controller.qualityMode.isNoCensure;
    final isGlass = controller.designTheme == CliDesignTheme.liquidGlass;
    String bdr(String s) => crimson
        ? _activePalette.crimson(s)
        : (isGlass
            ? CliConsole.rgb(126, 174, 218, s)
            : _activePalette.border(s));

    var lines = <String>[];

    if (psxCdMode && h >= 8) {
      lines = psxMode.renderLines(
        w,
        h,
        palette: _activePalette,
        positionMs: _smoothedPositionMs(),
        advanceTick: advanceTick,
      );
      final psxOverlay = psxMode.lastGraphicsOverlay;
      if (psxOverlay != null && !_isAnyModalOpen) {
        _pendingGraphicsOverlays.add(psxOverlay);
      }
    } else if (isCompact) {
      lines.addAll(_renderMiniBar(w, h, bdr));
    } else {
      // Top bar (2 rows)
      lines.add(_renderTopHeader(w, bdr));
      lines.add(_renderTabsRow(w, bdr));

      // Middle body height = h - 7 (2 top + 1 mid-sep + 4 bottom dock = 7)
      final bodyH = (h - 7).clamp(7, 150);
      if (stageView == StudioStageView.zenStage) {
        final rows = _renderZenStage(w - 2, bodyH);
        for (var i = 0; i < bodyH; i++) {
          final line = CliConsole.fitVisible(i < rows.length ? rows[i] : '', w - 2);
          lines.add('${bdr('│')}$line${bdr('│')}');
        }
        lines.add('${bdr('├')}${bdr('─' * (w - 2))}${bdr('┤')}');
      } else if (stageView == StudioStageView.cinemaLyrics) {
        final rows = _renderCinemaLyrics(w - 2, bodyH, bdr);
        for (var i = 0; i < bodyH; i++) {
          final line = CliConsole.fitVisible(i < rows.length ? rows[i] : '', w - 2);
          lines.add('${bdr('│')}$line${bdr('│')}');
        }
        lines.add('${bdr('├')}${bdr('─' * (w - 2))}${bdr('┤')}');
      } else if (stageView == StudioStageView.cinemaStage) {
        final innerW = w - 2;
        final posMs = _smoothedPositionMs();
        final t = controller.currentTrack;
        final coverPx = max(48, min(140, (innerW * 0.44).round() * 2));
        final CoverBitmap? coverBmp =
            t != null ? _coverForCurrentTrack(coverPx, coverPx) : null;
        final adaptivePal = _resolveAdaptivePalette(coverBmp);
        final spectrum = controller.spectrumService.sample(
          positionMs: posMs,
          isPlaying: controller.isPlaying,
          isStream: controller.isLiveStream,
          frameTick: _frameTick,
          volume: controller.isMuted ? 0.0 : controller.volume,
        );
        final rows = CinemaStageRenderer.renderFrame(
          innerW: innerW,
          bodyH: bodyH,
          cover: coverBmp,
          palette: adaptivePal,
          spectrum: spectrum,
          lyrics: _lyricsResult,
          isLyricsLoading: _lyricsLoading,
          isLiveStream: controller.isLiveStream,
          trackTitle: t?.title,
          trackArtist: t?.artist,
          liveIcyTitle: controller.liveIcyTitle,
          positionMs: posMs,
          durationMs: controller.durationMs,
          lyricsOffsetMs: controller.lyricsOffsetMs,
          isPlaying: controller.isPlaying,
          frameTick: _frameTick,
          discState: _cinemaDiscState,
          cellAspect: CliConsole.cellAspect,
          isNoCensure: crimson,
        );
        for (var i = 0; i < bodyH; i++) {
          final line = CliConsole.fitVisible(i < rows.length ? rows[i] : '', innerW);
          lines.add('${bdr('│')}$line${bdr('│')}');
        }
        lines.add('${bdr('├')}${bdr('─' * innerW)}${bdr('┤')}');
      } else {
        final maxLeft = max<int>(20, w - 30);
        final leftW = (w * 0.61).round().clamp(min<int>(44, maxLeft), maxLeft);
        final rightW = max<int>(10, w - leftW - 3); // left │ right with outer │ │ = 3 chars

        final leftRows = _renderLeftPane(leftW, bodyH);
        final rightRows = _renderRightPane(rightW, bodyH, startCol: leftW + 3);

        for (var i = 0; i < bodyH; i++) {
          final l = CliConsole.fitVisible(leftRows[i], leftW);
          final r = CliConsole.fitVisible(rightRows[i], rightW);
          lines.add('${bdr('│')}$l${bdr('│')}$r${bdr('│')}');
        }

        lines.add(
          '${bdr('├')}${bdr('─' * leftW)}${bdr('┴')}${bdr('─' * rightW)}${bdr('┤')}',
        );
      }

      // Bottom Transport Dock (4 rows, no trailing newline so row h never scrolls)
      lines.addAll(_renderBottomDock(w - 2, bdr, dockStartY: h - 4));
    }

    if (_commandPalette.isOpen) {
      lines = _commandPalette.renderOverlay(
        bgLines: lines,
        totalW: w,
        totalH: h,
        pal: _activePalette,
        theme: controller.designTheme,
      );
    } else if (_quickFinder.isOpen) {
      lines = _quickFinder.renderOverlay(
        bgLines: lines,
        totalW: w,
        totalH: h,
        pal: _activePalette,
        theme: controller.designTheme,
      );
    }

    return '\x1B[H\x1B[?25l${lines.join('\r\n')}';
  }

  List<String> _renderMiniBar(int w, int h, String Function(String) bdr) {
    final isGlass = controller.designTheme == CliDesignTheme.liquidGlass;
    final crimson = controller.qualityMode.isNoCensure;
    final innerW = w - 2;
    final t = controller.currentTrack;
    final icon = (controller.isResolving || controller.isBuffering)
        ? pal.warn(CliConsole.spinnerFrame(_frameTick))
        : (controller.isPlaying ? pal.ok('▶') : pal.warn('⏸'));
    final qBadge = CliConsole.qualityBadge(controller.qualityMode, pal);
    final trackTxt = t == null
        ? pal.muted('Ожидание трека...')
        : controller.isLiveStream
            ? '${pal.ok('● LIVE')} ${pal.bright('${t.title}${controller.liveIcyTitle != null ? ' ▸ ${controller.liveIcyTitle}' : ''}', bold: true)}'
            : pal.bright('${t.artist} — ${t.title}', bold: true);

    if (h <= 3) {
      final topTitle = '${pal.primary('◈ MINI', bold: true)} $qBadge $icon $trackTxt';
      final topTxt = ' $topTitle';
      final midVis = _visualizer.renderLines(
        mode: _visualizerMode,
        controller: controller,
        pal: pal,
        innerWidth: 10,
        rows: 1,
      );
      final volBars = innerW >= 54 ? 6 : 4;
      final volAnsi = CliConsole.volumeMeter(
        controller.volume,
        pal,
        muted: controller.isMuted,
        bars: volBars,
      );
      final volVisLen = CliConsole.visibleLength(volAnsi);
      final barW = max(6, innerW - 14 - volVisLen);
      final progress = CliConsole.gradientProgressBar(
        controller.positionMs,
        controller.durationMs,
        pal,
        width: barW,
        bufferedMs: controller.bufferedMs,
        live: controller.isLiveStream,
        frameTick: _frameTick,
      );
      _seekRowY = 1;
      _seekBarStartX = 13;
      _seekBarWidth = barW;
      _muteBtnHitbox = (x0: 14 + barW, x1: 14 + barW + volVisLen);
      final midTxt = ' ${midVis.first} $progress $volAnsi';
      const botRaw = 'Ctrl+K Палитра • s Сцена • Space Пауза • o Настр. • Q Выход';
      final botTxt = ' ${pal.dim(botRaw)}';
      if (isGlass) {
        return [
          CliConsole.glassBorderTop(w, pal, title: topTitle, crimson: crimson),
          '${bdr('│')}${CliConsole.glassSurfaceRow(midTxt, innerW, pal, topMeniscus: true)}${bdr('│')}',
          CliConsole.glassBorderBottom(w, pal, footer: botRaw, crimson: crimson),
        ];
      }
      return [
        '${bdr('╭')}${CliConsole.fitVisible(topTxt, innerW)}${bdr('╮')}',
        '${bdr('│')}${CliConsole.fitVisible(midTxt, innerW)}${bdr('│')}',
        '${bdr('╰')}${CliConsole.fitVisible(botTxt, innerW)}${bdr('╯')}',
      ];
    }

    final topTitle =
        '${pal.primary('◈ SHIROKIY MINI', bold: true)} $qBadge ${pal.secondary('[${controller.profile.label}]')} ${pal.muted(_visualizerMode.label)}';
    final topTxt = ' $topTitle';
    final titleLine = ' $icon $trackTxt';
    final specRows = max(0, h - 4);
    final visLines = specRows > 0
        ? _visualizer.renderLines(
            mode: _visualizerMode,
            controller: controller,
            pal: pal,
            innerWidth: max(12, innerW - 2),
            rows: min(8, specRows),
          )
        : const <String>[];

    final playLbl = controller.isPlaying ? '[⏸]' : '[▶]';
    final playAnsi = controller.isPlaying ? pal.ok(playLbl) : pal.warn(playLbl);
    final timeAnsi = controller.isLiveStream
        ? ' ${pal.ok('LIVE')}'
        : ' ${pal.bright(formatDurationMs(controller.positionMs))}/${pal.muted(formatDurationMs(controller.durationMs))}';
    final volBars = innerW >= 68 ? 8 : 5;
    final volIconAnsi =
        controller.isMuted ? pal.crimson('♪', bold: true) : pal.accent('♪');
    final volMeter = CliConsole.volumeMeter(
      controller.volume,
      pal,
      muted: controller.isMuted,
      bars: volBars,
    );
    final volVisLen = CliConsole.visibleLength(volMeter);
    final timeVisLen = CliConsole.visibleLength(timeAnsi);
    final seekBarW = (innerW - 8 - timeVisLen - 2 - volVisLen).clamp(8, 60);
    final seekPart = CliConsole.gradientProgressBar(
      controller.positionMs,
      controller.durationMs,
      pal,
      width: seekBarW,
      bufferedMs: controller.bufferedMs,
      live: controller.isLiveStream,
      frameTick: _frameTick,
    );

    _seekRowY = 2 + specRows;
    _playBtnHitbox = (x0: 2, x1: 5);
    _seekBarStartX = 6;
    _seekBarWidth = seekBarW;
    final volIconStart = 6 + seekBarW + timeVisLen + 2;
    _muteBtnHitbox = (x0: volIconStart, x1: volIconStart + 2);
    final volStart = volIconStart + 2;
    _volBarHitbox = (x0: volStart, x1: volStart + volBars);

    final seekLine = ' $playAnsi $seekPart$timeAnsi  $volIconAnsi $volMeter';
    const botRaw =
        'Ctrl+K Палитра • s Сцена • Space Пауза • n/b Трек • v Визуал • o Настр. • Q Выход';
    final botTxt = ' ${pal.dim(botRaw)}';

    if (isGlass) {
      final out = <String>[
        CliConsole.glassBorderTop(w, pal, title: topTitle, crimson: crimson),
        '${bdr('│')}${CliConsole.glassSurfaceRow(titleLine, innerW, pal, topMeniscus: true)}${bdr('│')}',
      ];
      for (var i = 0; i < specRows; i++) {
        final line = i < visLines.length ? ' ${visLines[i]}' : '';
        out.add('${bdr('│')}${CliConsole.glassSurfaceRow(line, innerW, pal)}${bdr('│')}');
      }
      out.add('${bdr('│')}${CliConsole.glassSurfaceRow(seekLine, innerW, pal)}${bdr('│')}');
      out.add(CliConsole.glassBorderBottom(w, pal, footer: botRaw, crimson: crimson));
      return out;
    }

    final out = <String>[
      '${bdr('╭')}${CliConsole.fitVisible(topTxt, innerW)}${bdr('╮')}',
      '${bdr('│')}${CliConsole.fitVisible(titleLine, innerW)}${bdr('│')}',
    ];
    for (var i = 0; i < specRows; i++) {
      final line = i < visLines.length ? ' ${visLines[i]}' : '';
      out.add('${bdr('│')}${CliConsole.fitVisible(line, innerW)}${bdr('│')}');
    }
    out.add('${bdr('│')}${CliConsole.fitVisible(seekLine, innerW)}${bdr('│')}');
    out.add('${bdr('╰')}${CliConsole.fitVisible(botTxt, innerW)}${bdr('╯')}');
    return out;
  }

  String _renderTopHeader(int w, String Function(String) bdr) {
    final isGlass = controller.designTheme == CliDesignTheme.liquidGlass;
    final crimson = controller.qualityMode.isNoCensure;
    final innerW = w - 2;
    final brandText = isGlass ? '◈ SHIROKIY STUDIO 4.0' : ' ◈ SHIROKIY STUDIO 4.0 ';
    final brand = pal.primary(brandText, bold: true);
    final qBadge = CliConsole.qualityBadge(controller.qualityMode, pal);
    final prof = pal.secondary('[${controller.profile.label}]');
    final stagePlain = '[${stageView.label}]';
    final stageBadge = pal.accent(stagePlain);
    final wasapi = controller.wasapiExclusive ? pal.ok('[EX]') : '';
    final dc = _discordWindow.isOpen ? pal.ok('[DC]') : '';
    final thm = pal.muted(controller.designTheme.label);
    final busy = (_isBusy || controller.isResolving || controller.isBuffering)
        ? pal.warn(' ${CliConsole.spinnerFrame(_frameTick)}')
        : '';

    final prefix = '$brand $qBadge $prof ';
    final leftPart = '$prefix$stageBadge $wasapi$dc ${pal.dim('•')} $thm$busy';
    final leftVis = CliConsole.visibleLength(leftPart);

    if (isGlass) {
      final stageX0 = 3 + CliConsole.visibleLength(prefix);
      if (stageX0 + stagePlain.length <= w - 3) {
        _stageBadgeHitbox = (y: 0, x0: stageX0, x1: stageX0 + stagePlain.length);
      }

      final kPill = CliConsole.glassPill('⌘ Ctrl+K', pal, active: true, prismatic: true);
      final fPill = CliConsole.glassPill('⌕ Ctrl+F', pal, prismatic: true);
      final oPill = CliConsole.glassPill('⚙', pal);
      final kLen = CliConsole.visibleLength(kPill);
      final fLen = CliConsole.visibleLength(fPill);
      final oLen = CliConsole.visibleLength(oPill);
      final rightBadge = '$kPill $fPill $oPill';
      final rightVis = kLen + 1 + fLen + 1 + oLen;
      final includeRight = (leftVis + rightVis + 9) <= w;

      if (includeRight) {
        final pillsStart = w - 3 - rightVis;
        _paletteBtnHitbox = (y: 0, x0: pillsStart, x1: pillsStart + kLen);
        final fStart = pillsStart + kLen + 1;
        _finderBtnHitbox = (y: 0, x0: fStart, x1: fStart + fLen);
        final oStart = fStart + fLen + 1;
        _settingsBtnHitbox = (y: 0, x0: oStart, x1: oStart + oLen);
      }

      return CliConsole.glassBorderTop(
        w,
        pal,
        title: leftPart,
        rightBadge: includeRight ? rightBadge : null,
        crimson: crimson,
      );
    }

    final stageX0 = 1 + CliConsole.visibleLength(prefix);
    _stageBadgeHitbox = (y: 0, x0: stageX0, x1: stageX0 + stagePlain.length);

    const kPill = '[⌘ Ctrl+K]';
    const fPill = '[⌕ Ctrl+F]';
    const oPill = '[⚙]';
    final pillsPlainLen = kPill.length + 1 + fPill.length + 1 + oPill.length + 1;
    var full = leftPart;
    if (leftVis + pillsPlainLen + 2 <= innerW) {
      final gap = innerW - leftVis - pillsPlainLen;
      final pillsStart = 1 + leftVis + gap;
      _paletteBtnHitbox = (y: 0, x0: pillsStart, x1: pillsStart + kPill.length);
      final fStart = pillsStart + kPill.length + 1;
      _finderBtnHitbox = (y: 0, x0: fStart, x1: fStart + fPill.length);
      final oStart = fStart + fPill.length + 1;
      _settingsBtnHitbox = (y: 0, x0: oStart, x1: oStart + oPill.length);
      full = '$leftPart${' ' * gap}${pal.primary(kPill)} ${pal.accent(fPill)} ${pal.secondary(oPill)} ';
    }

    final content = CliConsole.fitVisible(full, innerW);
    return '${bdr('╭')}$content${bdr('╮')}';
  }

  String _renderTabsRow(int w, String Function(String) bdr) {
    final isGlass = controller.designTheme == CliDesignTheme.liquidGlass;
    final sb = StringBuffer(' ');
    var xCol = 2;
    for (final tab in StudioTab.values) {
      if (isGlass) {
        final active = tab == activeTab;
        final pill = CliConsole.glassPill(
          tab.shortLabel,
          pal,
          active: active,
          prismatic: active,
        );
        final pillLen = CliConsole.visibleLength(pill);
        _tabHitboxes.add((x0: xCol, x1: xCol + pillLen, tab: tab));
        sb.write(pill);
        sb.write(' ');
        xCol += pillLen + 1;
      } else {
        final label = ' ${tab.shortLabel} ';
        _tabHitboxes.add((x0: xCol, x1: xCol + label.length, tab: tab));
        if (tab == activeTab) {
          sb.write(
            CliConsole.bgRgb(
              pal.pr,
              pal.pg,
              pal.pb,
              label,
              fr: 12,
              fg: 16,
              fb: 26,
              isBold: true,
            ),
          );
        } else {
          sb.write(pal.muted(label));
        }
        sb.write(' ');
        xCol += label.length + 1;
      }
    }
    final inner = isGlass
        ? CliConsole.glassSurfaceRow(sb.toString(), w - 2, pal)
        : CliConsole.fitVisible(sb.toString(), w - 2);
    return '${bdr('├')}$inner${bdr('┤')}';
  }

  // ==================== FULLSCREEN STAGE VIEWS (ZEN / CINEMA) ====================

  String _centerText(String visibleOrAnsi, int width) {
    final vis = CliConsole.visibleLength(visibleOrAnsi);
    if (vis >= width) return CliConsole.fitVisible(visibleOrAnsi, width);
    final leftPad = (width - vis) ~/ 2;
    return CliConsole.fitVisible('${' ' * leftPad}$visibleOrAnsi', width);
  }

  List<String> _renderZenStage(int innerW, int bodyH) {
    final t = controller.currentTrack;
    final aspect = CliConsole.cellAspect;
    final framed = _coverFx != CoverMotionFx.slab3d;
    final pad = framed ? 2 : 0;
    final artMaxBound = max<int>(5, (bodyH * 0.65).round());
    final maxArtRows = min<int>((bodyH - 6).clamp(5, artMaxBound), 24);
    final maxArtCols = max<int>(12, min<int>(innerW - 8, 60));
    final maxInnerR = max<int>(3, maxArtRows - pad);
    final maxInnerC = max<int>(6, maxArtCols - pad);
    final innerRows =
        min(maxInnerR, (maxInnerC / aspect).floor()).clamp(3, maxInnerR);
    final innerCols = (innerRows * aspect).round().clamp(6, maxInnerC);
    final artRows = innerRows + pad;
    final artCols = innerCols + pad;
    final energy = _currentEnergy();
    final bmp = _coverForCurrentTrack(innerCols * 2, innerRows * 4);

    final useFlanks = innerW >= artCols + 18;
    final flankCols = useFlanks ? ((innerW - artCols - 2) ~/ 2).clamp(6, 30) : 0;
    final groupW = useFlanks ? (flankCols * 2 + artCols + 2) : artCols;
    final groupLeftPad = max(0, (innerW - groupW) ~/ 2);
    final coverCol = 2 + groupLeftPad + (useFlanks ? flankCols + 1 : 0);

    final stageRes = _coverRenderer.renderCoverStageWithGraphics(
      bitmap: bmp,
      style: _coverStyle,
      fx: _coverFx,
      pal: pal,
      cols: artCols,
      rows: artRows,
      frameTick: _frameTick,
      energy: energy,
      trackSeed: _trackSeedKey(),
      isNoCensure: controller.qualityMode.isNoCensure,
      overlayRow: 4,
      overlayCol: coverCol,
    );
    if (stageRes.graphicsOverlay != null && !_isAnyModalOpen) {
      _pendingGraphicsOverlays.add(stageRes.graphicsOverlay!);
    }

    final out = <String>[
      _centerText(
        '${pal.primary('◈ ZEN STAGE', bold: true)}  ${pal.muted('${_coverStyle.label} • ${_coverFx.label} • ${_zenBackdrop.label}')}  ${pal.dim('(s вид • G графика • e эффект • H фон • [/] текст • Esc Split)')}',
        innerW,
      ),
    ];

    if (useFlanks) {
      final leftFlank = _coverRenderer.renderZenBackdropFlank(
        backdrop: _zenBackdrop,
        isLeft: true,
        cols: flankCols,
        rows: artRows,
        frameTick: _frameTick,
        energy: energy,
        pal: pal,
        isNoCensure: controller.qualityMode.isNoCensure,
      );
      final rightFlank = _coverRenderer.renderZenBackdropFlank(
        backdrop: _zenBackdrop,
        isLeft: false,
        cols: flankCols,
        rows: artRows,
        frameTick: _frameTick,
        energy: energy,
        pal: pal,
        isNoCensure: controller.qualityMode.isNoCensure,
      );
      for (var i = 0; i < artRows; i++) {
        out.add(_centerText('${leftFlank[i]} ${stageRes.lines[i]} ${rightFlank[i]}', innerW));
      }
    } else {
      for (final line in stageRes.lines) {
        out.add(_centerText(line, innerW));
      }
    }

    if (t == null) {
      out.add(_centerText(pal.muted('Выберите трек или откройте 8 Радио для запуска сцены'), innerW));
    } else if (controller.isLiveStream) {
      final icy = controller.liveIcyTitle ?? 'Ожидание названия трека (ICY)...';
      out.add(_centerText('${pal.ok('● LIVE')} ${pal.bright(t.title, bold: true)} ${pal.dim('—')} ${pal.accent(t.artist)}', innerW));
      out.add(_centerText(pal.secondary('♫ $icy', bold: true), innerW));
    } else {
      out.add(_centerText('${pal.bright('${t.artist} — ${t.title}', bold: true)}  ${pal.accent(controller.currentStreamLabel ?? (t.isCdLdac ? 'CD (LDAC)' : '320k'))}', innerW));
    }

    final remainingRows = max(1, bodyH - out.length);
    final lyricLines = _renderZenLyricsRows(innerW - 4, remainingRows);
    for (final l in lyricLines) {
      out.add(_centerText(l, innerW));
    }

    return _wrapLines(innerW, bodyH, out);
  }

  List<String> _renderZenLyricsRows(int maxW, int rows) {
    if (controller.currentTrack == null) return const [];
    if (controller.isLiveStream) {
      return [
        pal.dim('Подсказка: нажмите 8 -> y чтобы найти текущий трек эфира в каталоге LDAC / No Censure'),
      ];
    }
    if (_lyricsLoading) return [pal.muted('⟳ Поиск синхронного текста (LRCLIB)...')];
    final res = _lyricsResult;
    if (res == null || !res.hasAny) {
      return [pal.dim('Текст (LRCLIB) не найден для этого трека')];
    }
    if (res.hasSynced) {
      final pos = max(0, controller.positionMs + controller.lyricsOffsetMs);
      var active = 0;
      for (var i = 0; i < res.syncedLines.length; i++) {
        if (res.syncedLines[i].timestampMs <= pos) active = i;
      }
      final start = (active - (rows ~/ 2))
          .clamp(0, max(0, res.syncedLines.length - rows))
          .toInt();
      final out = <String>[];
      for (var i = start; i < res.syncedLines.length && out.length < rows; i++) {
        if (i == active) {
          final nextTs = i + 1 < res.syncedLines.length
              ? res.syncedLines[i + 1].timestampMs
              : res.syncedLines[i].timestampMs + 4000;
          out.add(
            _formatProgressiveLyricLine(
              res.syncedLines[i],
              nextTs,
              pos,
              maxW,
              controller.qualityMode.isNoCensure,
            ),
          );
        } else {
          out.add(pal.muted(CliConsole.truncate(res.syncedLines[i].text, maxW)));
        }
      }
      return out;
    }
    return [
      for (final l in res.plainLyrics!.split('\n').take(rows))
        pal.muted(CliConsole.truncate(l, maxW)),
    ];
  }

  List<String> _renderCinemaLyrics(int innerW, int bodyH, String Function(String) bdr) {
    final maxLeft = max<int>(16, innerW - 24);
    final leftW = (innerW * 0.44).round().clamp(min<int>(22, maxLeft), maxLeft);
    final rightW = max<int>(12, innerW - leftW - 1);
    final energy = _currentEnergy();

    final visRows = bodyH >= 16 ? 4 : 0;
    final aspect = CliConsole.cellAspect;
    final framed = _coverFx != CoverMotionFx.slab3d;
    final pad = framed ? 2 : 0;
    final maxArtR = max(5, bodyH - visRows - 4);
    final maxArtC = max(12, leftW - 2);
    final maxInnerR = max(3, maxArtR - pad);
    final maxInnerC = max(6, maxArtC - pad);
    final innerR =
        min(maxInnerR, (maxInnerC / aspect).floor()).clamp(3, maxInnerR);
    final innerC = (innerR * aspect).round().clamp(6, maxInnerC);
    final artRows = innerR + pad;
    final artCols = innerC + pad;
    final coverLeftPad = max(0, (leftW - artCols) ~/ 2);
    final bmp = _coverForCurrentTrack(innerC * 2, innerR * 4);
    final stageRes = _coverRenderer.renderCoverStageWithGraphics(
      bitmap: bmp,
      style: _coverStyle,
      fx: _coverFx,
      pal: pal,
      cols: artCols,
      rows: artRows,
      frameTick: _frameTick,
      energy: energy,
      trackSeed: _trackSeedKey(),
      isNoCensure: controller.qualityMode.isNoCensure,
      overlayRow: 4,
      overlayCol: 2 + coverLeftPad,
    );
    if (stageRes.graphicsOverlay != null && !_isAnyModalOpen) {
      _pendingGraphicsOverlays.add(stageRes.graphicsOverlay!);
    }

    final leftAll = <String>[
      ' ${pal.primary('◈ СЦЕНА (${_coverStyle.label})', bold: true)}',
      for (final l in stageRes.lines) _centerText(l, leftW),
    ];
    if (visRows > 0) {
      leftAll.add(pal.dim('─' * leftW));
      final specBars = _visualizer.renderLines(
        mode: _visualizerMode,
        controller: controller,
        pal: pal,
        innerWidth: leftW - 2,
        rows: visRows,
      );
      for (final b in specBars) {
        leftAll.add(' $b');
      }
    }
    final t = controller.currentTrack;
    if (t != null) {
      leftAll.add(
        ' ${pal.accent(controller.currentStreamLabel ?? (t.isCdLdac ? 'CD (LDAC)' : '320 kbps'))} • ${_coverFx.label}',
      );
    }

    final rightAll = <String>[
      ' ${pal.secondary('◈ КАРАОКЕ (LRCLIB) / ЭФИР', bold: true)} ${pal.dim('(s вид • Esc Split)')}',
      pal.dim('─' * rightW),
      ..._renderCompanionBody(rightW - 2, max(3, bodyH - 2)).map((e) => ' $e'),
    ];

    final leftPad = _wrapLines(leftW, bodyH, leftAll);
    final rightPad = _wrapLines(rightW, bodyH, rightAll);
    return [
      for (var i = 0; i < bodyH; i++)
        '${CliConsole.fitVisible(leftPad[i], leftW)}${bdr('│')}${CliConsole.fitVisible(rightPad[i], rightW)}',
    ];
  }

  // ==================== SPLIT LEFT PANE & MODALS ====================

  List<String> _renderLeftPane(int w, int h) {
    if (_showHelpModal) {
      return _wrapLines(w, h, _helpModalLines());
    }
    if (_showSettingsModal) {
      return _renderSettingsModal(w, h);
    }

    final header = <String>[];
    if (_promptKind != _InputPromptKind.none) {
      final tag = switch (_promptKind) {
        _InputPromptKind.search => switch (activeTab) {
            StudioTab.library => ' ФИЛЬТР: ',
            StudioTab.radio => ' ПОИСК РАДИО: ',
            _ => ' ПОИСК: ',
          },
        _InputPromptKind.command => ' КОМАНДА /: ',
        _InputPromptKind.newPlaylist => ' НОВЫЙ ПЛЕЙЛИСТ: ',
        _InputPromptKind.saveQueuePlaylist => ' СОХРАНИТЬ ОЧЕРЕДЬ КАК: ',
        _InputPromptKind.none => '',
      };
      header.add(
        '${CliConsole.bgRgb(pal.sr, pal.sg, pal.sb, tag, fr: 10, fg: 15, fb: 25, isBold: true)} ${pal.bright('$_promptText█')}',
      );
      header.add(pal.dim('─' * w));
    }

    final bodyAvailH = max(4, h - header.length);
    _bodyPrefixRows = 2;
    final body = switch (activeTab) {
      StudioTab.wave => _renderWavePane(w, bodyAvailH),
      StudioTab.search => _renderSearchPane(w),
      StudioTab.artist => _renderArtistPane(w, bodyAvailH),
      StudioTab.library => _renderLibraryPane(w),
      StudioTab.playlists => _renderPlaylistsPane(w),
      StudioTab.equalizer => _renderEqualizerPane(w),
      StudioTab.stats => _renderStatsPane(w),
      StudioTab.radio => _renderRadioPane(w),
    };
    _viewportListTopY = 2 + header.length + _bodyPrefixRows;

    return _wrapLines(w, h, [...header, ...body]);
  }

  List<String> _renderSettingsModal(int w, int h) {
    final devDesc = _cachedAudioDevices
        .where((d) => d.name == controller.audioDevice)
        .map((d) => d.description)
        .firstOrNull ??
        controller.audioDevice;
    final eqPresetName = controller
            .allEqPresets()
            .where((p) => p.id == controller.eqPresetId)
            .map((p) => p.name)
            .firstOrNull ??
        controller.eqPresetId;

    final sleepStr = controller.sleepEndOfTrack
        ? 'Конец трека'
        : (controller.sleepRemaining != null
            ? '${max(1, (controller.sleepRemaining!.inSeconds / 60).ceil())} мин.'
            : 'ВЫКЛ');

    final rows = <(String key, String val)>[
      ('Качество потока', controller.qualityMode.label),
      (
        'WASAPI Exclusive',
        controller.wasapiExclusive ? 'ВКЛ (Bit-Perfect)' : 'ВЫКЛ (Shared)'
      ),
      ('Аудио-выход (ЦАП)', CliConsole.truncate(devDesc, max(16, w - 30))),
      ('Тема интерфейса', controller.designTheme.label),
      ('Профиль базы (БД)', controller.profile.label),
      ('Графика обложек (G)', _coverStyleDisplayLabel(_coverStyle)),
      ('Эффект обложки (e)', _coverFx.label),
      ('Фон Zen Stage (H)', _zenBackdrop.label),
      ('Визуализатор (v)', _visualizerMode.label),
      (
        'Эквалайзер (EQ)',
        '${controller.eqEnabled ? "ВКЛ" : "ВЫКЛ"} • $eqPresetName'
      ),
      ('Кроссфейд', '${controller.crossfadeSec} сек.'),
      ('Скорость', '${controller.speed.toStringAsFixed(1)}x'),
      (
        'Нормал. / Тишина',
        '${controller.normalizeLoudness ? "ВКЛ" : "ВЫКЛ"} / ${controller.trimSilence ? "ВКЛ" : "ВЫКЛ"}'
      ),
      ('Перемешивание (z)', controller.shuffle ? 'ВКЛ' : 'ВЫКЛ'),
      ('Повтор (r)', controller.repeatMode.label),
      ('Таймер сна', sleepStr),
      (
        'Экспорт Now Playing',
        controller.exportNowPlaying ? 'ВКЛ (OBS / Discord)' : 'ВЫКЛ'
      ),
      (
        'Медиа-клавиши (Win)',
        controller.globalMediaKeys ? 'ВКЛ (Глобально)' : 'ВЫКЛ'
      ),
      (
        'Терминал Discord (w)',
        _discordWindow.isOpen ? 'ОТКРЫТО (Звук OK)' : 'ЗАКРЫТО'
      ),
      (
        'Аудио-драйвер',
        controller.audioBackend == 'openal'
            ? 'OpenAL (Discord alt)'
            : 'WASAPI (Стандарт)'
      ),
      ('Источник поиска (S)', _searchSourceLabel(controller.searchSourceMode)),
      (
        'Яндекс / VK API',
        'YM:${controller.catalog.yandexVk.hasYandexToken ? "OK" : "Гибрид"} • VK:${controller.catalog.yandexVk.hasVkToken ? "OK" : "Гибрид"}'
      ),
      ('Дубликаты в БД', 'Enter — удалить дубликаты'),
      ('Локальные треки (L)', 'Enter — сканировать ПК'),
    ];

    final lines = <String>[
      ' ${pal.primary('НАСТРОЙКИ SHIROKIY STUDIO 4.0', bold: true)} ${pal.dim('(↑/↓ • ←/→/Enter • Esc/o закрыть)')}',
      pal.dim('─' * w),
    ];

    final visibleCap = max(4, h - 2);
    if (_settingsCursor < _settingsScrollStart) {
      _settingsScrollStart = _settingsCursor;
    } else if (_settingsCursor >= _settingsScrollStart + visibleCap) {
      _settingsScrollStart = _settingsCursor - visibleCap + 1;
    }
    _settingsScrollStart =
        _settingsScrollStart.clamp(0, max(0, rows.length - visibleCap));

    for (var i = _settingsScrollStart;
        i < rows.length && lines.length < h;
        i++) {
      final sel = i == _settingsCursor;
      final item = rows[i];
      final raw = '${item.$1.padRight(22)}  < ${item.$2} >';
      lines.add(
        sel
            ? _highlightRow(raw, w, true)
            : '   ${pal.muted(item.$1.padRight(22))}  ${pal.accent(item.$2)}',
      );
    }
    return _wrapLines(w, h, lines);
  }

  List<String> _joinCardsHorizontal(List<List<String>> cards, int totalW) {
    if (cards.isEmpty) return const [];
    final rowCount = cards.first.length;
    final out = <String>[];
    for (var r = 0; r < rowCount; r++) {
      final joined = [
        for (var c = 0; c < cards.length; c++)
          r < cards[c].length ? cards[c][r] : '',
      ].join(' ');
      out.add(CliConsole.fitVisible(' $joined', totalW));
    }
    return out;
  }

  List<String> _renderWavePane(int w, int availH) {
    final isGlass = controller.designTheme == CliDesignTheme.liquidGlass;
    final moods = [
      for (final m in WaveMood.values)
        isGlass
            ? CliConsole.glassPill(
                m.label,
                pal,
                active: m == _waveMood,
                prismatic: m == _waveMood,
              )
            : (m == _waveMood
                ? pal.accent('[${m.label}]', bold: true)
                : pal.muted(m.label)),
    ].join(isGlass ? ' ' : '  ');
    final lines = <String>[
      ' ${pal.primary('МОЯ ВОЛНА', bold: true)}  $moods  ${pal.dim('(←/→ • g обновить)')}',
      pal.dim('─' * w),
    ];
    if (_waveTracks.isEmpty) {
      lines.add('  ${pal.muted('Нажмите g для обновления или перейдите в Поиск (2).')}');
      return lines;
    }

    var listBudget = max(4, availH - 3);
    if (availH >= 19 && w >= 54) {
      final count = min(3, _waveTracks.length);
      final winStart =
          (_cursor - 1).clamp(0, max(0, _waveTracks.length - count)).toInt();
      final cardW = ((w - 4) ~/ count).clamp(14, 30);
      final artRows = availH >= 21 ? 4 : 3;
      final cards = <List<String>>[];
      for (var c = 0; c < count; c++) {
        final idx = winStart + c;
        final tr = _waveTracks[idx];
        _coverCache.prefetch(tr.artworkUrl, (cardW - 2) * 2, artRows * 2);
        final bmp = _coverCache.getCached(tr.artworkUrl, (cardW - 2) * 2, artRows * 2) ??
            _coverCache.proceduralFallback(
              '${tr.artist}|${tr.title}',
              pal,
              (cardW - 2) * 2,
              artRows * 2,
              crimson: controller.qualityMode.isNoCensure,
            );
        cards.add(
          _coverRenderer.renderMiniCard(
            title: '${idx + 1}. ${tr.title}',
            subtitle: tr.artist,
            bitmap: bmp,
            pal: pal,
            cardWidth: cardW,
            artRows: artRows,
            selected: idx == _cursor,
            crimson: tr.isRestoredTrack || tr.isUncensoredReplacement,
            badge: tr.waveReason ?? _waveMood.label,
          ),
        );
      }
      lines.addAll(_joinCardsHorizontal(cards, w));
      lines.add(pal.dim('─' * w));
      listBudget = max(4, availH - lines.length);
    }

    _bodyPrefixRows = lines.length;
    lines.addAll(
      _renderSelectableList<RemoteTrack>(
        _waveTracks,
        w,
        (i, t, sel) => _fmtRemoteRow(i, t, w, sel, extra: t.waveReason),
        maxVisible: listBudget,
      ),
    );
    return lines;
  }

  List<String> _renderSearchPane(int w) {
    final isGlass = controller.designTheme == CliDesignTheme.liquidGlass;
    final scopes = [
      for (final s in SearchScope.values)
        isGlass
            ? CliConsole.glassPill(
                s.label,
                pal,
                active: s == _searchScope,
                prismatic: s == _searchScope,
              )
            : (s == _searchScope
                ? pal.accent('[${s.label}]', bold: true)
                : pal.muted(s.label)),
    ].join(isGlass ? ' ' : '  ');
    final srcBadge = pal.secondary(
      '[${_searchSourceLabel(controller.searchSourceMode)}]',
      bold: true,
    );
    final qText = _searchQuery.isEmpty ? pal.dim('нажмите / для поиска...') : pal.bright(_searchQuery);
    final lines = <String>[
      ' ${pal.primary('ПОИСК:', bold: true)} $qText  $srcBadge ${pal.dim('(S)')}  $scopes ${pal.dim('(←/→)')}',
      pal.dim('─' * w),
    ];

    if (_searchScope == SearchScope.tracks) {
      _bodyPrefixRows = lines.length;
      lines.addAll(
        _renderSelectableList<RemoteTrack>(
          _searchTracks,
          w,
          (i, t, sel) => _fmtRemoteRow(i, t, w, sel),
        ),
      );
    } else if (_searchScope == SearchScope.artists) {
      _bodyPrefixRows = lines.length;
      lines.addAll(
        _renderSelectableList<RemoteArtist>(
          _searchArtists,
          w,
          (i, a, sel) {
            final row = '${(i + 1).toString().padLeft(2)}. ${a.name} • ${a.albumCount} рел.';
            return _highlightRow(row, w, sel);
          },
        ),
      );
    } else if (_openedRemotePlaylist != null) {
      lines.add(' ${pal.secondary('◂ ${_openedRemotePlaylist!.title}')} ${pal.dim('(Backspace назад • Z перемешать)')}');
      _bodyPrefixRows = lines.length;
      lines.addAll(
        _renderSelectableList<RemoteTrack>(
          _openedRemotePlaylistTracks,
          w,
          (i, t, sel) => _fmtRemoteRow(i, t, w, sel),
        ),
      );
    } else {
      _bodyPrefixRows = lines.length;
      lines.addAll(
        _renderSelectableList<RemotePlaylist>(
          _searchPlaylists,
          w,
          (i, p, sel) => _highlightRow(
            '${(i + 1).toString().padLeft(2)}. ${p.title} • ${p.author} (${p.trackCount} т.)',
            w,
            sel,
          ),
        ),
      );
    }
    return lines;
  }

  List<String> _renderArtistPane(int w, int availH) {
    final art = controller.currentArtist;
    if (art == null) {
      return [
        ' ${pal.primary('КАРТОЧКА АРТИСТА', bold: true)}',
        pal.dim('─' * w),
        '  ${pal.muted('Откройте Поиск (2) -> Артисты (←/→) и нажмите Enter,')}',
        '  ${pal.muted('либо выполните :artist ИмяАртиста.')}',
      ];
    }

    if (_insideAlbumView && controller.currentAlbum != null) {
      final alb = controller.currentAlbum!;
      final restored = _albumTracks.where((t) => t.isRestoredTrack).length;
      final unc = _albumTracks.where((t) => t.isUncensoredReplacement).length;
      final lines = <String>[
        ' ${pal.secondary('◂ ${art.name}')} / ${pal.primary(alb.title, bold: true)} ${pal.dim('(Backspace назад • Z перемешать • D скачать)')}',
        if (controller.qualityMode.isNoCensure || alb.isRestoredAlbum)
          ' ${pal.crimson('✦ No Censure: восст. $restored удал., без ценз. $unc')}',
        pal.dim('─' * w),
      ];
      _bodyPrefixRows = lines.length;
      lines.addAll(
        _renderSelectableList<RemoteTrack>(
          _albumTracks,
          w,
          (i, t, sel) => _fmtRemoteRow(i, t, w, sel),
        ),
      );
      return lines;
    }

    final restoredCount = _artistAlbums.where((a) => a.isRestoredAlbum).length;
    final lines = <String>[
      ' ${pal.primary(art.name, bold: true)} ${pal.muted('• ${_artistAlbums.length} релизов')} ${restoredCount > 0 ? pal.crimson('[+$restoredCount восст.]') : ''} ${pal.dim('(Enter открыть • Z перемешать • D скачать)')}',
      if (_artistBio != null && _artistBio!.isNotEmpty)
        ' ${pal.dim(CliConsole.truncate(_artistBio!.replaceAll('\n', ' '), w - 3))}',
      pal.dim('─' * w),
    ];

    var listBudget = max(4, availH - lines.length);
    if (_artistAlbums.isNotEmpty && availH >= 20 && w >= 54) {
      final count = min(3, _artistAlbums.length);
      final winStart =
          (_cursor - 1).clamp(0, max(0, _artistAlbums.length - count)).toInt();
      final cardW = ((w - 4) ~/ count).clamp(14, 30);
      final artRows = availH >= 21 ? 4 : 3;
      final cards = <List<String>>[];
      for (var c = 0; c < count; c++) {
        final idx = winStart + c;
        final alb = _artistAlbums[idx];
        _coverCache.prefetch(alb.coverUrl, (cardW - 2) * 2, artRows * 2);
        final bmp = _coverCache.getCached(alb.coverUrl, (cardW - 2) * 2, artRows * 2) ??
            _coverCache.proceduralFallback(
              '${alb.artistName}|${alb.title}',
              pal,
              (cardW - 2) * 2,
              artRows * 2,
              crimson: alb.isRestoredAlbum,
            );
        cards.add(
          _coverRenderer.renderMiniCard(
            title: '${idx + 1}. ${alb.title}',
            subtitle: alb.releaseYear.isNotEmpty ? '${alb.releaseYear} • ${alb.typeLabel}' : alb.typeLabel,
            bitmap: bmp,
            pal: pal,
            cardWidth: cardW,
            artRows: artRows,
            selected: idx == _cursor,
            crimson: alb.isRestoredAlbum,
            badge: alb.isRestoredAlbum ? 'УДАЛЁН' : null,
          ),
        );
      }
      lines.addAll(_joinCardsHorizontal(cards, w));
      lines.add(pal.dim('─' * w));
      listBudget = max(4, availH - lines.length);
    }

    _bodyPrefixRows = lines.length;
    lines.addAll(
      _renderSelectableList<RemoteAlbum>(
        _artistAlbums,
        w,
        (i, a, sel) {
          final yr = a.releaseYear.isNotEmpty ? a.releaseYear : '—';
          final badge = a.isRestoredAlbum ? ' [ВОССТАНОВЛЕН]' : '';
          final text = '${(i + 1).toString().padLeft(2)}. ${a.title} ($yr • ${a.typeLabel})$badge';
          return sel
              ? _highlightRow(text, w, true)
              : (a.isRestoredAlbum ? ' ${pal.crimson(text)}' : ' $text');
        },
        maxVisible: listBudget,
      ),
    );
    return lines;
  }

  List<String> _renderLibraryPane(int w) {
    if (_showStoragePanel) {
      final s = controller.downloadService.scanStorage();
      String mb(int b) => '${(b / 1048576).toStringAsFixed(1)} МБ';
      return [
        ' ${pal.primary('ХРАНИЛИЩЕ И ОФЛАЙН', bold: true)} ${pal.dim('(S закрыть • C очистить • U апгрейд 320k->LDAC+)')}',
        pal.dim('─' * w),
        '  ${pal.muted('CD (LDAC):')}     ${s.ldacTracks.length} т. (${mb(s.ldacBytes)})',
        '  ${pal.muted('Стандарт 320k:')} ${s.standardTracks.length} т. (${mb(s.standardBytes)})',
        '  ${pal.muted('Обложки / БД:')}  ${mb(s.artworkBytes)} / ${mb(s.dbBytes)}',
        '  ${pal.muted('Всего:')}         ${pal.primary(mb(s.totalBytes), bold: true)}',
      ];
    }

    final viewsRow = [
      for (final sv in LibrarySubView.values)
        sv == _librarySubView
            ? pal.accent('[${sv.label}]', bold: true)
            : pal.muted(sv.label),
    ].join(' ');

    _bodyPrefixRows = 3;
    if (_librarySubView == LibrarySubView.albums &&
        _openedLibraryGroup == null) {
      final groups = _libraryAlbumGroups();
      return [
        ' ${pal.primary('МЕДИАТЕКА • АЛЬБОМЫ (${groups.length})', bold: true)} ${pal.dim('(/ фильтр • Z перемешать • S память)')}',
        ' $viewsRow',
        pal.dim('─' * w),
        ..._renderSelectableList<
            ({String name, int count, int ldacCount, String artist})>(
          groups,
          w,
          (i, g, sel) {
            final badge = g.ldacCount > 0 ? ' [LDAC:${g.ldacCount}]' : '';
            return _highlightRow(
              '${(i + 1).toString().padLeft(2)}. ${g.name} — ${g.artist} (${g.count} т.)$badge',
              w,
              sel,
            );
          },
        ),
      ];
    }

    if (_librarySubView == LibrarySubView.artists &&
        _openedLibraryGroup == null) {
      final groups = _libraryArtistGroups();
      return [
        ' ${pal.primary('МЕДИАТЕКА • АРТИСТЫ (${groups.length})', bold: true)} ${pal.dim('(/ фильтр • Z перемешать • S память)')}',
        ' $viewsRow',
        pal.dim('─' * w),
        ..._renderSelectableList<({String name, int count, int ldacCount})>(
          groups,
          w,
          (i, g, sel) {
            final badge = g.ldacCount > 0 ? ' [LDAC:${g.ldacCount}]' : '';
            return _highlightRow(
              '${(i + 1).toString().padLeft(2)}. ${g.name} (${g.count} т.)$badge',
              w,
              sel,
            );
          },
        ),
      ];
    }

    final tracks = _filteredLibraryTracks();
    final favs = controller.db.loadFavoriteIds();
    final groupTitle = _openedLibraryGroup != null
        ? ' • $_openedLibraryGroup ${pal.dim('(Backspace назад)')}'
        : '';
    final lines = <String>[
      ' ${pal.primary('МЕДИАТЕКА (${tracks.length})', bold: true)}$groupTitle ${pal.dim('(/ фильтр • L скан ПК • Z перемешать • S память)')}',
      ' $viewsRow',
      pal.dim('─' * w),
      ..._renderSelectableList<Track>(
        tracks,
        w,
        (i, t, sel) {
          final heart = favs.contains(t.id) ? '♥ ' : '';
          final q = t.isCdLdac ? 'LDAC' : '${t.bitrateKbps ?? 320}k';
          return _highlightRow(
            '${(i + 1).toString().padLeft(2)}. $heart${t.artist} — ${t.title} [$q]',
            w,
            sel,
          );
        },
      ),
    ];
    return lines;
  }

  List<String> _renderPlaylistsPane(int w) {
    _bodyPrefixRows = 2;
    if (_openedLocalPlaylist != null) {
      return [
        ' ${pal.secondary('◂ ${_openedLocalPlaylist!.name}')} ${pal.dim('(Backspace назад • Z перемешать)')}',
        pal.dim('─' * w),
        ..._renderSelectableList<Track>(
          _openedLocalPlaylistTracks,
          w,
          (i, t, sel) => _highlightRow(
            '${(i + 1).toString().padLeft(2)}. ${t.artist} — ${t.title} ${t.formattedDuration}',
            w,
            sel,
          ),
        ),
      ];
    }
    final pls = controller.db.getAllPlaylists();
    return [
      ' ${pal.primary('МОИ ПЛЕЙЛИСТЫ (${pls.length})', bold: true)} ${pal.dim('(c создать • Z перемешать • a +трек • Del удалить)')}',
      pal.dim('─' * w),
      ..._renderSelectableList<Playlist>(
        pls,
        w,
        (i, p, sel) => _highlightRow(
          '${(i + 1).toString().padLeft(2)}. ${p.name} (${pluralRu(p.trackCount, 'трек', 'трека', 'треков')})',
          w,
          sel,
        ),
      ),
    ];
  }

  List<String> _renderEqualizerPane(int w) {
    final presetName = controller.allEqPresets()
        .where((p) => p.id == controller.eqPresetId)
        .map((p) => p.name)
        .firstOrNull ??
        controller.eqPresetId;

    final lines = <String>[
      ' ${pal.primary('ЭКВАЛАЙЗЕР (10 ПОЛОС)', bold: true)}  ${controller.eqEnabled ? pal.ok('[ВКЛ]') : pal.muted('[ВЫКЛ]')}  ${pal.accent(presetName)}',
      ' ${pal.muted('Нормализация:')} ${controller.normalizeLoudness ? "ВКЛ" : "ВЫКЛ"} (N)  ${pal.muted('Тишина:')} ${controller.trimSilence ? "ВКЛ" : "ВЫКЛ"} (Z)  ${pal.dim('e вкл • [/] пресет • ←→↑↓ полоса')}',
      pal.dim('─' * w),
    ];

    for (var i = 0; i < 10; i++) {
      final g = controller.eqGains[i];
      final sel = i == _eqBandIdx;
      final barW = (w - 28).clamp(12, 34);
      final filled = ((g + 12.0) / 24.0 * barW).round().clamp(0, barW);
      final bar = '${'█' * filled}${'░' * (barW - filled)}';
      final sign = g >= 0 ? '+' : '';
      final raw = '${kEqualizerLabels[i].padRight(4)} [$bar] $sign${g.toStringAsFixed(1)} dB';
      lines.add(sel ? _highlightRow('▶ $raw', w, true) : '  ${pal.muted(raw)}');
    }
    return lines;
  }

  List<String> _renderStatsPane(int w) {
    final periods = [
      for (final p in ListeningStatsPeriod.values)
        p == _statsPeriod ? pal.accent('[${p.label}]', bold: true) : pal.muted(p.label),
    ].join('  ');
    final st = controller.db.getListeningStats(window: _statsPeriod.window);
    final lines = <String>[
      ' ${pal.primary('СТАТИСТИКА', bold: true)}  $periods ${pal.dim('(←/→)')}',
      pal.dim('─' * w),
      '  ${pal.muted('Прослушиваний:')} ${pal.bright('${st.totalPlays}', bold: true)} (${st.uniqueTracks} уник.)   ${pal.muted('Время:')} ${pal.accent(formatDurationMs(st.totalDurationMs))}',
      '',
      '  ${pal.primary('Топ артистов:', bold: true)}',
      for (var i = 0; i < st.topArtists.take(5).length; i++)
        '   ${pal.secondary('${i + 1}.')} ${st.topArtists[i].artist} ${pal.muted('(${st.topArtists[i].playCount}x)')}',
      '',
      '  ${pal.secondary('Топ треков:', bold: true)}',
      for (var i = 0; i < st.topTracks.take(5).length; i++)
        '   ${pal.secondary('${i + 1}.')} ${st.topTracks[i].artist} — ${st.topTracks[i].title} ${pal.muted('(${st.topTracks[i].playCount}x)')}',
    ];
    return lines;
  }

  List<String> _renderRadioPane(int w) {
    final stations = _visibleRadioStations();
    final favIds = _radioService.getFavorites(controller.db).map((e) => e.id).toSet();
    _bodyPrefixRows = controller.isLiveStream ? 3 : 2;
    final lines = <String>[
      ' ${pal.primary('РАДИО ЭФИР', bold: true)}  ${_radioFavOnly ? pal.crimson('[♥ Избранное]') : pal.accent('[Все (${stations.length})]')}  ${pal.dim('(/ поиск • F избр. • f ♥ • y в Поиск • g сброс)')}',
      if (controller.isLiveStream)
        '  ${pal.ok('● LIVE')} ${pal.bright(controller.currentTrack?.title ?? '')} ${pal.dim('▸')} ${pal.accent(controller.liveIcyTitle ?? 'ожидание названия трека (ICY)...')}',
      pal.dim('─' * w),
      ..._renderSelectableList<RadioStation>(
        stations,
        w,
        (i, s, sel) {
          final heart = favIds.contains(s.id) ? '♥ ' : '';
          final ctry = s.country.isNotEmpty ? ' (${s.country})' : '';
          final row = '${(i + 1).toString().padLeft(2)}. $heart[${s.bitrateLabel}] ${s.name} • ${s.genre}$ctry';
          if (sel) return _highlightRow(row, w, true);
          return s.isLossless ? ' ${pal.accent(row)}' : ' $row';
        },
      ),
    ];
    return lines;
  }

  // ==================== RIGHT STAGE (COVER + VISUALIZER + COMPANION) ====================

  List<String> _renderRightPane(int w, int h, {required int startCol}) {
    final stageRows = (h * 0.52).round().clamp(6, 15).toInt();
    final stageBodyH = max(5, stageRows - 1);
    final compH = max(3, h - stageRows - 3);
    final energy = _currentEnergy();
    final innerW = max(16, w - 2);

    final stageHeader =
        ' ${pal.primary('◈ Сцена • ${_coverStyle.label}', bold: true)} ${pal.dim('(G/e/v/s)')}';

    final stageBodyLines = <String>[];
    final aspect = CliConsole.cellAspect;
    final framed = _coverFx != CoverMotionFx.slab3d;
    final pad = framed ? 2 : 0;
    final maxInnerR = max(3, stageBodyH - pad);
    if (innerW >= 36) {
      final maxCoverCols = (innerW * 0.48).round().clamp(12, innerW - 11).toInt();
      final innerCols =
          (maxInnerR * aspect).round().clamp(8, max(8, maxCoverCols - pad)).toInt();
      final coverCols = (innerCols + pad).clamp(10, maxCoverCols).toInt();
      final visCols = max(10, innerW - coverCols - 1);
      final bmp = _coverForCurrentTrack(innerCols * 2, maxInnerR * 4);
      final stageRes = _coverRenderer.renderCoverStageWithGraphics(
        bitmap: bmp,
        style: _coverStyle,
        fx: _coverFx,
        pal: pal,
        cols: coverCols,
        rows: stageBodyH,
        frameTick: _frameTick,
        energy: energy,
        trackSeed: _trackSeedKey(),
        isNoCensure: controller.qualityMode.isNoCensure,
        overlayRow: 4,
        overlayCol: startCol + 1,
      );
      if (stageRes.graphicsOverlay != null && !_isAnyModalOpen) {
        _pendingGraphicsOverlays.add(stageRes.graphicsOverlay!);
      }
      final visLines = _visualizer.renderLines(
        mode: _visualizerMode,
        controller: controller,
        pal: pal,
        innerWidth: visCols,
        rows: stageBodyH,
      );
      for (var i = 0; i < stageBodyH; i++) {
        final c = CliConsole.fitVisible(
          i < stageRes.lines.length ? stageRes.lines[i] : '',
          coverCols,
        );
        final v = CliConsole.fitVisible(i < visLines.length ? visLines[i] : '', visCols);
        stageBodyLines.add(' $c $v');
      }
    } else {
      final innerCols =
          (maxInnerR * aspect).round().clamp(8, max(8, innerW - pad)).toInt();
      final coverCols = min(innerW, innerCols + pad);
      final padLeft = max(0, (innerW - coverCols) ~/ 2);
      final bmp = _coverForCurrentTrack(innerCols * 2, maxInnerR * 4);
      final stageRes = _coverRenderer.renderCoverStageWithGraphics(
        bitmap: bmp,
        style: _coverStyle,
        fx: _coverFx,
        pal: pal,
        cols: coverCols,
        rows: stageBodyH,
        frameTick: _frameTick,
        energy: energy,
        trackSeed: _trackSeedKey(),
        isNoCensure: controller.qualityMode.isNoCensure,
        overlayRow: 4,
        overlayCol: startCol + 1 + padLeft,
      );
      if (stageRes.graphicsOverlay != null && !_isAnyModalOpen) {
        _pendingGraphicsOverlays.add(stageRes.graphicsOverlay!);
      }
      for (final c in stageRes.lines) {
        stageBodyLines.add(' ${' ' * padLeft}$c');
      }
    }

    final rightStartX = startCol - 1;
    _rightPaneStartX = rightStartX;
    _rightPaneEndX = rightStartX + w;
    _stageHeaderY = 2;
    _companionHeaderY = 4 + stageBodyLines.length;
    _companionBodyTopY = _companionHeaderY + 1;
    _companionBodyBotY = 2 + h - 1;

    final lyricsLbl = companionPane == CompanionPane.lyrics
        ? 'Текст (LRCLIB)'
        : 'Текст';
    final queueLbl = 'Очередь(${controller.queue.length})';
    final dlLbl = _downloadsLog.isNotEmpty
        ? 'Загрузки(${_downloadsLog.length})'
        : 'Загрузки';

    final isGlass = controller.designTheme == CliDesignTheme.liquidGlass;
    final compBuf = StringBuffer(' ');
    var cx = rightStartX + 1;
    final compPrefix = _queueFocused ? pal.primary('◈ ', bold: true) : pal.secondary('◈ ');
    compBuf.write(compPrefix);
    cx += 2;

    void addCompTab(CompanionPane p, String text) {
      final active = companionPane == p;
      if (isGlass) {
        final chip = CliConsole.glassPill(
          text,
          pal,
          active: active,
          prismatic: active && (p != CompanionPane.queue || _queueFocused),
        );
        final chipLen = CliConsole.visibleLength(chip);
        _companionTabHitboxes.add((x0: cx, x1: cx + chipLen, pane: p));
        compBuf.write(chip);
        compBuf.write(' ');
        cx += chipLen + 1;
        return;
      }
      final chip = active ? '[$text]' : text;
      _companionTabHitboxes.add((x0: cx, x1: cx + chip.length, pane: p));
      if (active) {
        compBuf.write(
          p == CompanionPane.queue && _queueFocused
              ? pal.primary(chip, bold: true)
              : pal.secondary(chip, bold: true),
        );
      } else {
        compBuf.write(pal.muted(chip));
      }
      compBuf.write(' ');
      cx += chip.length + 1;
    }

    addCompTab(CompanionPane.lyrics, lyricsLbl);
    addCompTab(CompanionPane.queue, queueLbl);
    addCompTab(CompanionPane.downloads, dlLbl);
    if (_queueFocused) {
      compBuf.write(pal.ok('[ФОКУС]'));
    } else if (companionPane == CompanionPane.lyrics &&
        controller.lyricsOffsetMs != 0) {
      compBuf.write(pal.accent('[${_fmtOffsetMs(controller.lyricsOffsetMs)}]'));
    } else {
      compBuf.write(pal.dim('(Tab/q)'));
    }

    final compHeader = isGlass
        ? CliConsole.glassSurfaceRow(compBuf.toString(), w, pal)
        : compBuf.toString();
    final compBody = _renderCompanionBody(innerW, compH);

    final all = <String>[
      stageHeader,
      ...stageBodyLines,
      pal.dim('─' * w),
      compHeader,
      for (final l in compBody) ' $l',
    ];
    return _wrapLines(w, h, all);
  }

  String _formatProgressiveLyricLine(
    LyricLine line,
    int nextTimestampMs,
    int posMs,
    int maxW,
    bool isNoCensure,
  ) {
    final prefix = '▶ ';
    final avail = max(4, maxW - prefix.length);
    final text = CliConsole.truncate(line.text, avail);
    final spanMs = max(700, nextTimestampMs - line.timestampMs);
    final ratio = ((posMs - line.timestampMs) / spanMs).clamp(0.0, 1.0);

    final words = text.split(' ');
    if (words.length <= 1) {
      final col = isNoCensure
          ? pal.crimson('$prefix$text', bold: true)
          : pal.accent('$prefix$text', bold: true);
      return col;
    }

    final sungCount = (words.length * ratio).ceil().clamp(1, words.length);
    final sungPart = words.take(sungCount).join(' ');
    final restPart = sungCount < words.length
        ? ' ${words.skip(sungCount).join(' ')}'
        : '';
    final hi = isNoCensure
        ? pal.crimson('$prefix$sungPart', bold: true)
        : pal.accent('$prefix$sungPart', bold: true);
    return restPart.isEmpty ? hi : '$hi${pal.bright(restPart)}';
  }

  List<String> _renderCompanionBody(int w, int h) {
    if (companionPane == CompanionPane.queue) {
      if (controller.queue.isEmpty) {
        _queueScrollStart = 0;
        return [
          pal.muted('Очередь пуста (a/N на треке чтобы добавить)'),
        ];
      }
      final showHint = _queueFocused && h >= 4;
      final listH = showHint ? h - 1 : h;
      final anchorIdx = _queueFocused
          ? _queueCursor.clamp(0, controller.queue.length - 1)
          : max(0, controller.currentIndex);
      final start = (anchorIdx - max(1, listH ~/ 3))
          .clamp(0, max(0, controller.queue.length - listH))
          .toInt();
      _queueScrollStart = start;
      final out = <String>[];
      for (var i = start;
          i < controller.queue.length && out.length < listH;
          i++) {
        final t = controller.queue[i];
        final cur = i == controller.currentIndex;
        final sel = _queueFocused && i == _queueCursor;
        final mark = cur ? '▶ ' : '  ';
        final rowText = CliConsole.truncate('$mark${i + 1}. ${t.artist} — ${t.title}', max(6, w - 1));
        if (sel) {
          out.add(_highlightRow(rowText, w, true));
        } else if (cur) {
          out.add(pal.accent(rowText, bold: true));
        } else {
          out.add(pal.muted(rowText));
        }
      }
      if (showHint) {
        out.add(
          pal.dim(
            CliConsole.truncate(
              '↑/↓ • Enter игр • J/K двиг • Del уд • C очист • S сохр • q выкл',
              w,
            ),
          ),
        );
      }
      return out;
    }

    if (companionPane == CompanionPane.downloads) {
      if (_downloadsLog.isEmpty) {
        return [pal.muted('Активных загрузок нет (d на любом треке)')];
      }
      return [
        for (final d in _downloadsLog.take(h))
          '${pal.bright(CliConsole.truncate(d.title, (w * 0.55).round()))} ${pal.accent(d.status)}',
      ];
    }

    // Lyrics (or Live ICY info for Radio)
    if (controller.currentTrack == null) {
      return [pal.muted('Запустите трек для синхронного текста (LRCLIB)')];
    }
    if (controller.isLiveStream) {
      final st = controller.currentTrack!;
      final icy = controller.liveIcyTitle ?? 'Ожидание метаданных (ICY)...';
      return [
        pal.ok('● ПРЯМОЙ ЭФИР: ${st.title}'),
        pal.accent('♫ Сейчас в эфире: $icy', bold: true),
        pal.muted('Жанр: ${st.artist} • ${st.album ?? ''}'),
        pal.dim('8 Радио -> y: найти этот трек в каталоге LDAC'),
      ];
    }
    if (_lyricsLoading) return [pal.muted('⟳ Поиск текста...')];
    final res = _lyricsResult;
    if (res == null || !res.hasAny) {
      return [pal.dim('Текст не найден в LRCLIB')];
    }
    if (res.hasSynced) {
      final pos = max(0, controller.positionMs + controller.lyricsOffsetMs);
      var active = 0;
      for (var i = 0; i < res.syncedLines.length; i++) {
        if (res.syncedLines[i].timestampMs <= pos) active = i;
      }
      final start = (active - (h ~/ 2))
          .clamp(0, max(0, res.syncedLines.length - h))
          .toInt();
      final out = <String>[];
      for (var i = start; i < res.syncedLines.length && out.length < h; i++) {
        if (i == active) {
          final nextTs = i + 1 < res.syncedLines.length
              ? res.syncedLines[i + 1].timestampMs
              : res.syncedLines[i].timestampMs + 4000;
          out.add(
            _formatProgressiveLyricLine(
              res.syncedLines[i],
              nextTs,
              pos,
              w,
              controller.qualityMode.isNoCensure,
            ),
          );
        } else {
          final txt = CliConsole.truncate(res.syncedLines[i].text, max(4, w - 2));
          out.add(pal.muted('  $txt'));
        }
      }
      return out;
    }
    return res.plainLyrics!.split('\n').take(h).toList();
  }

  List<String> _renderBottomDock(
    int innerW,
    String Function(String) bdr, {
    required int dockStartY,
  }) {
    final t = controller.currentTrack;
    final icon = (controller.isResolving || controller.isBuffering)
        ? pal.warn(CliConsole.spinnerFrame(_frameTick))
        : (controller.isPlaying ? pal.ok('▶') : pal.warn('⏸'));

    AudioSpecsSnapshot? liveSpecs;
    try {
      liveSpecs = controller.readLiveSpecs();
    } catch (_) {}
    final liveKbps =
        controller.liveBitrateKbps ?? liveSpecs?.bitrateKbps?.toDouble();
    final codec = liveSpecs?.codec?.trim();

    final rightBadges = <String>[];
    if (controller.queue.isNotEmpty && controller.currentIndex >= 0) {
      final qBadge = '[${controller.currentIndex + 1}/${controller.queue.length}]';
      rightBadges.add(pal.secondary(qBadge));
    }
    if (controller.isNextTrackPreloaded) {
      rightBadges.add(pal.accent('⚡'));
    }
    if (controller.lyricsOffsetMs != 0) {
      rightBadges.add(pal.primary('[♪ ${_fmtOffsetMs(controller.lyricsOffsetMs)}]'));
    }
    if (controller.sleepRemaining != null) {
      final rem = controller.sleepRemaining!;
      final mins = rem.inMinutes.toString().padLeft(2, '0');
      final secs = (rem.inSeconds % 60).toString().padLeft(2, '0');
      rightBadges.add(pal.warn('[☾ $mins:$secs]'));
    } else if (controller.sleepEndOfTrack) {
      rightBadges.add(pal.warn('[☾ КОНЕЦ]'));
    }
    final badgesStr = rightBadges.isNotEmpty ? ' ${rightBadges.join(' ')}' : '';
    final badgesVisLen = CliConsole.visibleLength(badgesStr);

    String titleLine;
    if (t == null) {
      titleLine =
          ' ${pal.muted('♪ Ожидание воспроизведения — Ctrl+F Поиск трека или 8 Радио')}$badgesStr';
    } else if (controller.isLiveStream) {
      final icy = controller.liveIcyTitle;
      final trackBit = icy != null && icy.isNotEmpty ? ' ▸ $icy' : '';
      final baseStream = controller.currentStreamLabel ?? 'LIVE';
      final telemetry = (liveKbps != null && liveKbps > 0)
          ? '$baseStream (${liveKbps.round()}k)'
          : baseStream;
      final maxTitleW = max(12, innerW - telemetry.length - badgesVisLen - 14);
      final titleText = CliConsole.truncate('${t.title}$trackBit', maxTitleW);
      titleLine =
          ' $icon ${pal.ok('● LIVE')} ${pal.bright(titleText, bold: true)} ${pal.dim('•')} ${pal.accent(telemetry)}$badgesStr';
    } else {
      var telemetry = controller.currentStreamLabel ??
          (t.isCdLdac ? 'CD (LDAC)' : '${t.bitrateKbps ?? 320} kbps');
      if (codec != null &&
          codec.isNotEmpty &&
          !telemetry.toUpperCase().contains(codec.toUpperCase())) {
        telemetry = '${codec.toUpperCase()} • $telemetry';
      }
      if (liveKbps != null &&
          liveKbps > 0 &&
          !telemetry.contains('${liveKbps.round()}')) {
        telemetry = '$telemetry (${liveKbps.round()} kbps)';
      }
      final maxTitleW = max(12, innerW - telemetry.length - badgesVisLen - 8);
      final titleText =
          CliConsole.truncate('${t.artist} — ${t.title}', maxTitleW);
      titleLine =
          ' $icon ${pal.bright(titleText, bold: true)} ${pal.dim('•')} ${pal.accent(telemetry)}$badgesStr';
    }

    // Transport buttons + Optical Gradient Seek Bar + Volume Meter + Speed + Badges
    final playBtnTxt = controller.isPlaying ? '[⏸]' : '[▶]';
    final playBtnAnsi =
        controller.isPlaying ? pal.ok(playBtnTxt) : pal.warn(playBtnTxt);
    final transportAnsi =
        ' ${pal.muted('[|<]')} $playBtnAnsi ${pal.muted('[>|]')}  ';
    const transportVisLen = 16; // ' [|<] [▶] [>|]  '

    final timeAnsi = controller.isLiveStream
        ? ' ${pal.ok('LIVE')}'
        : ' ${pal.bright(formatDurationMs(controller.positionMs))}/${pal.muted(formatDurationMs(controller.durationMs))}';
    final timeVisLen = CliConsole.visibleLength(timeAnsi);

    final volBars = innerW >= 86 ? 8 : 6;
    final volIconAnsi =
        controller.isMuted ? pal.crimson('♪', bold: true) : pal.accent('♪');
    final volMeterAnsi = CliConsole.volumeMeter(
      controller.volume,
      pal,
      muted: controller.isMuted,
      bars: volBars,
    );
    final volVisLen = CliConsole.visibleLength(volMeterAnsi);
    final speedAnsi = pal.secondary('${controller.speed.toStringAsFixed(1)}x');
    final speedVisLen = CliConsole.visibleLength(speedAnsi);

    final modeBadges = [
      if (controller.shuffle) pal.accent('[SHUF]'),
      if (controller.repeatMode != RepeatMode.off)
        pal.secondary('[${controller.repeatMode.label}]'),
    ].join(' ');
    final badgeSeg = modeBadges.isNotEmpty ? ' $modeBadges' : '';
    final badgeVisLen = CliConsole.visibleLength(badgeSeg);

    final rightControlsAnsi =
        '$timeAnsi  $volIconAnsi $volMeterAnsi  $speedAnsi$badgeSeg';
    final rightControlsVisLen =
        timeVisLen + 2 + 1 + 1 + volVisLen + 2 + speedVisLen + badgeVisLen;

    final barW = (innerW - transportVisLen - rightControlsVisLen - 1).clamp(8, 78);
    final seekBar = CliConsole.gradientProgressBar(
      controller.positionMs,
      controller.durationMs,
      pal,
      width: barW,
      bufferedMs: controller.bufferedMs,
      live: controller.isLiveStream,
      frameTick: _frameTick,
    );

    _seekRowY = dockStartY + 1;
    _prevBtnHitbox = (x0: 2, x1: 6);
    _playBtnHitbox = (x0: 7, x1: 10);
    _nextBtnHitbox = (x0: 11, x1: 15);
    _seekBarStartX = 1 + transportVisLen;
    _seekBarWidth = barW;
    final volIconX = 1 + transportVisLen + barW + timeVisLen + 2;
    _muteBtnHitbox = (x0: volIconX, x1: volIconX + 2);
    final volBarX = volIconX + 2;
    _volBarHitbox = (x0: volBarX, x1: volBarX + volBars);

    final seekLine = '$transportAnsi$seekBar$rightControlsAnsi';

    const hotkeysRaw =
        'Ctrl+K Палитра • Ctrl+F Трек • q Очередь • Space • s Сцена • T Тема • o Настр • [/] Текст • ? • Q Выход';
    final hotkeysLine = ' ${pal.dim(hotkeysRaw)}';
    final statusLine = ' ${pal.secondary(_toast)}';

    if (controller.designTheme == CliDesignTheme.liquidGlass) {
      final crimson = controller.qualityMode.isNoCensure;
      return [
        '${bdr('│')}${CliConsole.glassSurfaceRow(titleLine, innerW, pal, topMeniscus: true)}${bdr('│')}',
        '${bdr('│')}${CliConsole.glassSurfaceRow(seekLine, innerW, pal)}${bdr('│')}',
        '${bdr('│')}${CliConsole.glassSurfaceRow(statusLine, innerW, pal)}${bdr('│')}',
        CliConsole.glassBorderBottom(
          innerW + 2,
          pal,
          footer: hotkeysRaw,
          crimson: crimson,
        ),
      ];
    }

    return [
      '${bdr('│')}${CliConsole.fitVisible(titleLine, innerW)}${bdr('│')}',
      '${bdr('│')}${CliConsole.fitVisible(seekLine, innerW)}${bdr('│')}',
      '${bdr('│')}${CliConsole.fitVisible(statusLine, innerW)}${bdr('│')}',
      '${bdr('╰')}${CliConsole.fitVisible(hotkeysLine, innerW)}${bdr('╯')}',
    ];
  }

  List<String> _renderSelectableList<T>(
    List<T> items,
    int w,
    String Function(int idx, T item, bool selected) builder, {
    int maxVisible = 35,
  }) {
    if (items.isEmpty) return ['  ${pal.dim('(пусто)')}'];
    final clampedCursor = _cursor.clamp(0, items.length - 1);
    _cursor = clampedCursor;
    final anchor = min(6, max(1, maxVisible ~/ 3));
    final start = max(0, clampedCursor - anchor);
    _viewportStartIdx = start;
    final out = <String>[];
    for (var i = start; i < items.length && out.length < maxVisible; i++) {
      out.add(builder(i, items[i], i == clampedCursor));
    }
    return out;
  }

  String _fmtRemoteRow(int i, RemoteTrack t, int w, bool sel, {String? extra}) {
    final badge = t.isRestoredTrack
        ? ' [ВОССТ]'
        : (t.isUncensoredReplacement ? ' [NO CEN]' : '');
    final dur = t.durationMs > 0 ? ' ${t.formattedDuration}' : '';
    final tail = extra != null && extra.isNotEmpty ? ' • $extra' : '';
    final raw = '${(i + 1).toString().padLeft(2)}. ${t.artist} — ${t.title}$dur$badge$tail';
    if (sel) return _highlightRow(raw, w, true);
    if (t.isRestoredTrack || t.isUncensoredReplacement) {
      return ' ${pal.crimson(raw)}';
    }
    return ' $raw';
  }

  String _highlightRow(String raw, int w, bool sel) {
    if (!sel) return ' $raw';
    if (controller.designTheme == CliDesignTheme.liquidGlass) {
      return CliConsole.glassSurfaceRow(' ▸ $raw', w, pal, highlighted: true);
    }
    return CliConsole.bgRgb(
      pal.pr,
      pal.pg,
      pal.pb,
      ' ▸ $raw',
      fr: 10,
      fg: 14,
      fb: 24,
      isBold: true,
    );
  }

  List<String> _wrapLines(int w, int h, List<String> src) {
    final out = <String>[];
    for (var i = 0; i < h; i++) {
      out.add(i < src.length ? src[i] : '');
    }
    return out;
  }

  List<String> _helpModalLines() => [
        ' ${pal.primary('ГОРЯЧИЕ КЛАВИШИ SHIROKIY STUDIO 4.0', bold: true)} ${pal.dim('(Esc / Enter закрыть)')}',
        '─' * 56,
        '  Ctrl+K/P   Плавающая палитра команд (50+ действий с нечётким поиском)',
        '  Ctrl+F     Быстрый поиск по трекам, плейлистам, истории прослушивания',
        '  1..8       Вкладки: Волна, Поиск, Артист, Медиатека, Плейлисты, EQ, Стат, Радио',
        '  q          Фокус на Очередь: ↑/↓ • Enter игр • J/K двиг • Del уд • C очист • S сохр',
        '  a / A / N  Добавить в конец очереди (a/A) или следующим (N); A в Сценах = A-B цикл',
        '  s / Esc    Сцена: Split -> Zen Обложка -> Cinema Текст -> Cinema Stage -> Mini-Bar (h<14)',
        '  G / e / H  Обложка: Sixel/Kitty/Pixel/ASCII • Эффект 3D/Halo/Holo • Фон Zen Stage',
        '  [ / ] / \\  Сдвиг синхронного текста LRCLIB (-250 / +250 / сброс 0 мс)',
        '  T / m / P  Тема (5 тем + Chameleon) • Качество (LDAC+/NoCen) • Профиль БД',
        '  o / O      Настройки: ЦАП, WASAPI, Экспорт OBS, Медиа-клавиши, Таймер сна, Дубли',
        '  F1..F4     Вид 4 Медиа: Все треки / Альбомы / Исполнители / Любимые ♥',
        '  v / Tab    8 визуализаторов  |  Справа: Текст (караоке) / Очередь / Загрузки',
        '  Мышь / RU  Клик по бару перемотки, кнопкам, громкости, вкладкам и очереди; ЙЦУКЕН OK',
        '  Space      Пауза  |  n/b Трек  |  h/l ±5с  |  +/- Громк. |  z/Z Перемеш. |  r Повтор',
        '  w / W      Окно «Shirokiy Terminal» (полный терминал со звуком в Discord)',
        '  f / F / y  В Радио: ♥ станция / Избранное / Найти ICY-трек эфира в каталоге',
        '  /  и  :    Поиск онлайн/фильтр и командная строка (/ym /vk /doctor /scan)',
      ];
}

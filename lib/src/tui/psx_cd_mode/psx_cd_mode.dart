import 'dart:async';
import 'dart:math';

import '../../cli/player_controller.dart';
import '../../terminal/win_console.dart';
import '../../terminal/win_tui_input.dart';
import '../terminal_cover_art.dart';
import 'psx_cd_state.dart';
import 'psx_renderer.dart';
import 'psx_textures.dart';

export 'psx_cd_state.dart';
export 'psx_renderer.dart';
export 'psx_textures.dart';

/// Isolated interactive full-screen **3D PSX-Style CD Player & CD Shelf** mode.
///
/// Renders a pure-Dart software 3D PlayStation 1 / Sony Discman scene with
/// affine texturing, vertex snapping, Z-buffer, Bayer dithering, and Unicode
/// half-blocks (`▀`), while driving playback through the existing
/// [PlayerController] without interrupting active audio when toggled.
class PsxCdModeScreen {
  PsxCdModeScreen({
    required this.controller,
    TerminalCoverCache? coverCache,
    PsxRenderer? renderer,
    PsxGraphicsBackend? graphicsBackend,
  })  : renderer = renderer ?? PsxRenderer(),
        graphicsBackend = graphicsBackend ?? PsxGraphicsBackend.detectDefault() {
    textureLoader = PsxTextureLoader(coverCache: coverCache);
    cdController = PsxCdController(
      db: controller.db,
      textureLoader: textureLoader,
      onStartAlbumPlayback: _startAlbumPlayback,
      onPausePlayback: _pausePlayback,
    );
  }

  final PlayerController controller;
  final PsxRenderer renderer;
  late final PsxTextureLoader textureLoader;
  late final PsxCdController cdController;
  PsxGraphicsBackend graphicsBackend;
  String? lastGraphicsOverlay;
  String? lastDifferentialSixelFrame;
  String? lastDifferentialFrame;
  List<String> _prevRenderedRows = const [];
  int _prevRenderedW = 0;
  int _prevRenderedH = 0;

  /// Resolves [graphicsBackend] against live terminal capabilities so selecting
  /// `HD Kitty` on Windows Terminal (which ignores Kitty APC) automatically
  /// renders crisp HD Sixel instead of a blank black viewport!
  PsxGraphicsBackend get effectiveGraphicsBackend {
    if (graphicsBackend == PsxGraphicsBackend.kitty &&
        !CliConsole.supportsKittyGraphics) {
      return CliConsole.supportsSixelGraphics
          ? PsxGraphicsBackend.sixel
          : PsxGraphicsBackend.halfBlock;
    }
    if (graphicsBackend == PsxGraphicsBackend.sixel &&
        !CliConsole.supportsSixelGraphics) {
      return PsxGraphicsBackend.halfBlock;
    }
    return graphicsBackend;
  }

  void reportFrameTimeMs(double frameMs) => renderer.reportFrameTimeMs(frameMs);

  void resetDifferentialCache() {
    _prevRenderedRows = const [];
    _prevRenderedW = 0;
    _prevRenderedH = 0;
    renderer.invalidateSixelCache();
  }

  DateTime? _lastStepAt;
  bool _pendingExit = false;

  // Screen-space 0-based hitboxes refreshed on every [renderLines] pass.
  int _viewportLeftCol = 1;
  int _viewportTopRow = 1;
  int _viewportWidth = 0;
  int _viewportHeight = 0;
  int _exitBtnColStart = -1;
  int _exitBtnColEnd = -1;
  int _deckBtnColStart = -1;
  int _deckBtnColEnd = -1;
  int _gfxBtnColStart = -1;
  int _gfxBtnColEnd = -1;
  int _shelfBarRow = -1;
  int _shelfLeftArrowStart = -1;
  int _shelfLeftArrowEnd = -1;
  int _shelfRightArrowStart = -1;
  int _shelfRightArrowEnd = -1;
  final List<({int startCol, int endCol, int albumIndex})> _shelfPillHitboxes =
      [];
  final List<({int startCol, int endCol, String actionId})> _actionHitboxes =
      [];
  int? _lastDragX;
  int? _lastDragY;

  int get viewportLeftCol => _viewportLeftCol;
  int get viewportTopRow => _viewportTopRow;
  int get shelfBarRow => _shelfBarRow;

  /// Set when the user presses Escape or clicks `[F5: Выход]` inside PSX mode.
  bool consumeExitRequest() {
    final v = _pendingExit;
    _pendingExit = false;
    return v;
  }

  bool get isAnimating =>
      cdController.isAnimating ||
      controller.isPlaying ||
      textureLoader.hasPendingDecodes;

  /// Called when toggling into PSX mode so any currently playing album is
  /// reflected on the 3D spindle without restarting or interrupting audio.
  void onEnter() {
    _lastStepAt = DateTime.now();
    resetDifferentialCache();
    cdController.syncShelfFromDb(force: true);
    cdController.attachCurrentlyPlayingTrack(
      controller.currentTrack,
      isPlaying: controller.isPlaying,
    );
  }

  /// Advances state machine & animations by elapsed wall time (or explicit [dt]).
  void tick({double? dtSeconds}) {
    final now = DateTime.now();
    final dt = dtSeconds ??
        (_lastStepAt == null
            ? 0.033
            : (now.difference(_lastStepAt!).inMicroseconds / 1000000.0)
                .clamp(0.005, 0.12));
    _lastStepAt = now;
    cdController.step(dt, isAudioPlaying: controller.isPlaying);
  }

  void _startAlbumPlayback(PsxShelfAlbum album) {
    if (album.tracks.isEmpty) return;
    unawaited(
      controller.playTracks(album.tracks, index: 0).catchError((Object e) {
        cdController.lastToast = 'Ошибка воспроизведения: $e';
      }),
    );
  }

  void _pausePlayback() {
    if (controller.isPlaying) {
      controller.pause();
    }
  }

  /// Handles keyboard, mouse-click, mouse-drag, and mouse-wheel input while
  /// `psx_cd_mode` is active.
  Future<bool> handleKey(TuiKeyEvent ev) async {
    if (ev.key == TuiKey.mouseDrag) {
      return _handleMouseDrag(ev.mouseX, ev.mouseY);
    }
    if (ev.key == TuiKey.mouseClick) {
      _lastDragX = ev.mouseX;
      _lastDragY = ev.mouseY;
      return _handleMouseClick(ev.mouseX, ev.mouseY, ev.mouseButton ?? 1);
    }
    if (ev.key == TuiKey.escape) {
      if (cdController.closeCaseOrReturnDisc()) {
        return true;
      }
      _pendingExit = true;
      return true;
    }

    // Dedicated tactile controls while holding & rotating a 3D CD box / Vinyl sleeve in hand
    if (cdController.state == PsxCdState.inspectingCase) {
      if (ev.key == TuiKey.left || ev.key == TuiKey.mouseWheelUp) {
        cdController.rotateHeldCase(dYaw: -0.36);
        return true;
      }
      if (ev.key == TuiKey.right || ev.key == TuiKey.mouseWheelDown) {
        cdController.rotateHeldCase(dYaw: 0.36);
        return true;
      }
      if (ev.key == TuiKey.up) {
        cdController.rotateHeldCase(dPitch: -0.26);
        return true;
      }
      if (ev.key == TuiKey.down) {
        cdController.rotateHeldCase(dPitch: 0.26);
        return true;
      }
      if (ev.key == TuiKey.enter) {
        cdController.loadSelectedAlbum();
        return true;
      }
      if (ev.key == TuiKey.char && ev.char != null && ev.char!.isNotEmpty) {
        final norm = WinTuiInput.normalizeHotkeyRuToEn(ev.char!).toLowerCase();
        switch (norm) {
          case 'a':
          case 'h':
            cdController.rotateHeldCase(dYaw: -0.36);
            return true;
          case 'd':
          case 'l':
            cdController.rotateHeldCase(dYaw: 0.36);
            return true;
          case 'w':
          case 'k':
            cdController.rotateHeldCase(dPitch: -0.26);
            return true;
          case 's':
          case 'j':
            cdController.rotateHeldCase(dPitch: 0.26);
            return true;
          case 'f':
            cdController.flipHeldCase();
            return true;
          case 'o':
          case ' ':
            cdController.toggleHeldCaseOpen();
            return true;
          case 't':
            cdController.takeDiscFromCase();
            return true;
          case 'v':
            cdController.toggleDeckMode();
            return true;
          case 'g':
            cycleGraphicsBackend();
            return true;
        }
      }
      return true;
    }

    // Dedicated tactile controls while holding & rotating a 3D CD / Vinyl disc in hand
    if (cdController.state == PsxCdState.inspectingDisc) {
      if (ev.key == TuiKey.left || ev.key == TuiKey.mouseWheelUp) {
        cdController.rotateInspectedDisc(dYaw: -0.36);
        return true;
      }
      if (ev.key == TuiKey.right || ev.key == TuiKey.mouseWheelDown) {
        cdController.rotateInspectedDisc(dYaw: 0.36);
        return true;
      }
      if (ev.key == TuiKey.up) {
        cdController.rotateInspectedDisc(dPitch: -0.32);
        return true;
      }
      if (ev.key == TuiKey.down) {
        cdController.rotateInspectedDisc(dPitch: 0.32);
        return true;
      }
      if (ev.key == TuiKey.enter) {
        cdController.insertInspectedDisc();
        return true;
      }
      if (ev.key == TuiKey.char && ev.char != null && ev.char!.isNotEmpty) {
        final norm = WinTuiInput.normalizeHotkeyRuToEn(ev.char!).toLowerCase();
        switch (norm) {
          case 'a':
          case 'h':
            cdController.rotateInspectedDisc(dYaw: -0.36);
            return true;
          case 'd':
          case 'l':
            cdController.rotateInspectedDisc(dYaw: 0.36);
            return true;
          case 'w':
          case 'k':
            cdController.rotateInspectedDisc(dPitch: -0.32);
            return true;
          case 's':
          case 'j':
            cdController.rotateInspectedDisc(dPitch: 0.32);
            return true;
          case 'f':
          case ' ':
            cdController.flipInspectedDisc();
            return true;
          case 'r':
            cdController.flickSpinInspectedDisc();
            return true;
          case 'o':
          case 't':
            cdController.closeCaseOrReturnDisc();
            return true;
          case 'v':
            cdController.toggleDeckMode();
            return true;
          case 'g':
            cycleGraphicsBackend();
            return true;
        }
      }
      return true;
    }

    if (ev.key == TuiKey.left || ev.key == TuiKey.mouseWheelUp) {
      cdController.browseShelf(-1);
      return true;
    }
    if (ev.key == TuiKey.right || ev.key == TuiKey.mouseWheelDown) {
      cdController.browseShelf(1);
      return true;
    }
    if (ev.key == TuiKey.enter) {
      cdController.loadSelectedAlbum();
      return true;
    }
    if (ev.key == TuiKey.down || ev.key == TuiKey.mediaNext) {
      cdController.flashButton(PsxButtonId.next);
      await controller.next();
      return true;
    }
    if (ev.key == TuiKey.up || ev.key == TuiKey.mediaPrev) {
      cdController.flashButton(PsxButtonId.prev);
      await controller.previous();
      return true;
    }
    if (ev.key == TuiKey.mediaPlayPause) {
      _togglePlayPauseOrLoad();
      return true;
    }
    if (ev.key == TuiKey.mediaStop) {
      cdController.flashButton(PsxButtonId.stop);
      controller.stop();
      return true;
    }

    if (ev.key == TuiKey.char && ev.char != null && ev.char!.isNotEmpty) {
      final raw = ev.char!;
      final norm = WinTuiInput.normalizeHotkeyRuToEn(raw).toLowerCase();
      switch (norm) {
        case ' ':
          if (cdController.state == PsxCdState.inspectingCase) {
            cdController.takeDiscFromCase();
            return true;
          }
          _togglePlayPauseOrLoad();
          return true;
        case 'o':
          if (cdController.state == PsxCdState.inspectingCase) {
            cdController.takeDiscFromCase();
          } else {
            cdController.openSelectedCase();
          }
          return true;
        case 't':
          cdController.takeDiscFromCase();
          return true;
        case 'v':
          cdController.toggleDeckMode();
          return true;
        case 'g':
          cycleGraphicsBackend();
          return true;
        case 'a':
        case 'h':
          cdController.browseShelf(-1);
          return true;
        case 'd':
        case 'l':
          cdController.browseShelf(1);
          return true;
        case 'e':
          cdController.ejectDisc();
          return true;
        case 'n':
          cdController.flashButton(PsxButtonId.next);
          await controller.next();
          return true;
        case 'p':
          cdController.flashButton(PsxButtonId.prev);
          await controller.previous();
          return true;
        case 's':
          cdController.flashButton(PsxButtonId.stop);
          controller.stop();
          return true;
        case ']':
        case '.':
          _seekBy(10000);
          return true;
        case '[':
        case ',':
          _seekBy(-10000);
          return true;
      }
    }
    return false;
  }

  bool _handleMouseDrag(int? mx, int? my) {
    if (mx == null || my == null) return false;
    final prevX = _lastDragX;
    final prevY = _lastDragY;
    _lastDragX = mx;
    _lastDragY = my;
    if (prevX == null || prevY == null) return false;
    final dx = (mx - prevX).clamp(-12, 12);
    final dy = (my - prevY).clamp(-12, 12);
    if (dx == 0 && dy == 0) return false;

    if (cdController.state == PsxCdState.inspectingCase) {
      cdController.rotateHeldCase(
        dYaw: dx * 0.12,
        dPitch: dy * 0.10,
      );
      return true;
    }
    if (cdController.state == PsxCdState.inspectingDisc) {
      cdController.rotateInspectedDisc(
        dYaw: dx * 0.12,
        dPitch: dy * 0.14,
      );
      return true;
    }
    return false;
  }

  void cycleGraphicsBackend() {
    graphicsBackend = graphicsBackend.next;
    resetDifferentialCache();
    renderer.resetDrs();
    final eff = effectiveGraphicsBackend;
    if (eff != graphicsBackend) {
      cdController.lastToast =
          'Графика 3D: ${graphicsBackend.label} → ${eff.label} (терминал не поддерживает ${graphicsBackend.label})';
    } else {
      cdController.lastToast = 'Графика 3D: ${graphicsBackend.label} (G — переключить)';
    }
  }

  Future<bool> _handleMouseClick(int? mx, int? my, int button) async {
    if (mx == null || my == null) return false;

    // Right-click closes open case or puts held disc back in its case
    if (button == 2) {
      if (cdController.closeCaseOrReturnDisc()) {
        return true;
      }
    }

    // 1. Top header buttons (`[V: Винил/CD]`, `[G: HD Sixel/Блоки]`, `[F5: Выход]`)
    if (my == 0 &&
        _deckBtnColStart >= 0 &&
        mx >= _deckBtnColStart &&
        mx <= _deckBtnColEnd) {
      cdController.toggleDeckMode();
      return true;
    }
    if (my == 0 &&
        _gfxBtnColStart >= 0 &&
        mx >= _gfxBtnColStart &&
        mx <= _gfxBtnColEnd) {
      cycleGraphicsBackend();
      return true;
    }
    if (my == 0 &&
        _exitBtnColStart >= 0 &&
        mx >= _exitBtnColStart &&
        mx <= _exitBtnColEnd) {
      _pendingExit = true;
      return true;
    }

    // 2. Shelf spine strip (◄ / ► arrows + clickable album pills + contextual action buttons)
    if (_shelfBarRow >= 0 && my == _shelfBarRow) {
      for (final act in _actionHitboxes) {
        if (mx >= act.startCol && mx <= act.endCol) {
          _runHudAction(act.actionId);
          return true;
        }
      }
      if (_shelfLeftArrowStart >= 0 &&
          mx >= _shelfLeftArrowStart &&
          mx <= _shelfLeftArrowEnd) {
        cdController.browseShelf(-1);
        return true;
      }
      if (_shelfRightArrowStart >= 0 &&
          mx >= _shelfRightArrowStart &&
          mx <= _shelfRightArrowEnd) {
        cdController.browseShelf(1);
        return true;
      }
      for (final pill in _shelfPillHitboxes) {
        if (mx >= pill.startCol && mx <= pill.endCol) {
          if (pill.albumIndex == cdController.selectedIndex) {
            if (cdController.state == PsxCdState.inspectingCase) {
              cdController.takeDiscFromCase();
            } else if (cdController.state == PsxCdState.inspectingDisc) {
              cdController.insertInspectedDisc();
            } else {
              cdController.openSelectedCase();
            }
          } else {
            cdController.selectAlbumAt(pill.albumIndex);
          }
          return true;
        }
      }
      return true;
    }

    // 3. 3D Software Viewport hit-testing (front-to-back depth order)
    if (mx >= _viewportLeftCol &&
        mx < _viewportLeftCol + _viewportWidth &&
        my >= _viewportTopRow &&
        my < _viewportTopRow + _viewportHeight) {
      final vx = mx - _viewportLeftCol;
      final vy = my - _viewportTopRow;

      // Priority 1: exposed CD/Vinyl peeking out of an opened case/sleeve ALWAYS wins over the case body!
      if (cdController.state == PsxCdState.inspectingCase &&
          cdController.caseLidOpen) {
        for (final hit in renderer.hitRegions) {
          if (hit.kind == PsxHitKind.caseDisc &&
              hit.albumIndex != null &&
              hit.contains(vx, vy)) {
            cdController.takeDiscFromCase();
            return true;
          }
        }
      }

      for (final hit in renderer.hitRegions) {
        if (!hit.contains(vx, vy)) continue;

        if (hit.kind == PsxHitKind.heldDisc &&
            cdController.state == PsxCdState.inspectingDisc) {
          // Clicking held disc flips front cover <-> rainbow optical / Side B!
          cdController.flipInspectedDisc();
          return true;
        }
        if (hit.kind == PsxHitKind.caseDisc && hit.albumIndex != null) {
          cdController.takeDiscFromCase();
          return true;
        }
        if (hit.kind == PsxHitKind.heldCase &&
            cdController.state == PsxCdState.inspectingCase) {
          // Clicking held case/sleeve opens/slides out the CD or vinyl inside!
          cdController.toggleHeldCaseOpen();
          return true;
        }
        if (hit.kind == PsxHitKind.button && hit.button != null) {
          return _activate3dButton(hit.button!);
        }
        if (hit.kind == PsxHitKind.playerBay) {
          if (cdController.state == PsxCdState.inspectingDisc) {
            cdController.insertInspectedDisc();
            return true;
          }
          if (cdController.state == PsxCdState.inspectingCase) {
            cdController.loadSelectedAlbum();
            return true;
          }
          continue;
        }
        if (hit.kind == PsxHitKind.shelfCase && hit.albumIndex != null) {
          if (hit.albumIndex != cdController.selectedIndex) {
            cdController.selectAlbumAt(hit.albumIndex!);
          } else if (cdController.state == PsxCdState.inspectingCase) {
            cdController.toggleHeldCaseOpen();
          } else if (cdController.state == PsxCdState.inspectingDisc) {
            cdController.closeCaseOrReturnDisc();
          } else {
            cdController.openSelectedCase();
          }
          return true;
        }
      }
    }

    return false;
  }

  void _runHudAction(String actionId) {
    switch (actionId) {
      case 'open_case':
        cdController.openSelectedCase();
      case 'toggle_lid':
        cdController.toggleHeldCaseOpen();
      case 'flip_case':
        cdController.flipHeldCase();
      case 'take_disc':
        cdController.takeDiscFromCase();
      case 'flip_disc':
        cdController.flipInspectedDisc();
      case 'spin_disc':
        cdController.flickSpinInspectedDisc();
      case 'insert_disc':
        cdController.loadSelectedAlbum();
      case 'close_inspect':
        cdController.closeCaseOrReturnDisc();
    }
  }

  Future<bool> _activate3dButton(PsxButtonId button) async {
    switch (button) {
      case PsxButtonId.prev:
        cdController.flashButton(PsxButtonId.prev);
        await controller.previous();
        return true;
      case PsxButtonId.next:
        cdController.flashButton(PsxButtonId.next);
        await controller.next();
        return true;
      case PsxButtonId.play:
        if (controller.currentTrack == null &&
            !cdController.hasLoadedDisc &&
            cdController.albums.isNotEmpty) {
          cdController.loadSelectedAlbum();
          return true;
        }
        if (!controller.isPlaying) {
          controller.togglePlayPause();
        }
        cdController.flashButton(PsxButtonId.play);
        return true;
      case PsxButtonId.pause:
        if (controller.isPlaying) {
          controller.togglePlayPause();
        }
        cdController.flashButton(PsxButtonId.pause);
        return true;
      case PsxButtonId.stop:
        cdController.flashButton(PsxButtonId.stop);
        controller.stop();
        return true;
      case PsxButtonId.eject:
        cdController.ejectDisc();
        return true;
      case PsxButtonId.none:
        return false;
    }
  }

  void _togglePlayPauseOrLoad() {
    if (controller.currentTrack == null &&
        !cdController.hasLoadedDisc &&
        cdController.albums.isNotEmpty) {
      cdController.loadSelectedAlbum();
      return;
    }
    controller.togglePlayPause();
    cdController.flashButton(
      controller.isPlaying ? PsxButtonId.play : PsxButtonId.pause,
    );
  }

  void _seekBy(int deltaMs) {
    final dur = controller.durationMs;
    final target = dur > 0
        ? (controller.positionMs + deltaMs).clamp(0, dur)
        : max(0, controller.positionMs + deltaMs);
    controller.seekMs(target);
    cdController.triggerSeekBoost(direction: deltaMs >= 0 ? 1 : -1);
  }

  /// Renders the full PSX 3D CD Player frame with exact dimensions
  /// `totalW x totalH` (zero line wrap/overflow).
  List<String> renderLines(
    int totalW,
    int totalH, {
    required CliPalette palette,
    required int positionMs,
    bool advanceTick = true,
  }) {
    if (advanceTick) {
      tick();
    } else {
      cdController.syncShelfFromDb();
    }

    final w = totalW.clamp(40, 400);
    final h = totalH.clamp(8, 160);
    final innerW = w - 2;

    // Frame budget: 1 top header + viewportH + 1 spine shelf strip + 1 status + 1 footer = h
    final chromeRows = h >= 12 ? 4 : 2;
    final viewportH = max(4, h - chromeRows);
    _viewportLeftCol = 1;
    _viewportTopRow = 1;
    _viewportWidth = innerW;
    _viewportHeight = viewportH;
    _shelfBarRow = chromeRows >= 4 ? 1 + viewportH : -1;
    _shelfLeftArrowStart = -1;
    _shelfLeftArrowEnd = -1;
    _shelfRightArrowStart = -1;
    _shelfRightArrowEnd = -1;
    _shelfPillHitboxes.clear();
    _actionHitboxes.clear();

    final spectrum = controller.spectrumService.sample(
      positionMs: positionMs,
      isPlaying: controller.isPlaying,
      isStream: controller.isLiveStream,
      frameTick: cdController.frameTick,
      volume: controller.isMuted ? 0.0 : controller.volume,
    );

    final scene = cdController.buildSceneSnapshot(
      isAudioPlaying: controller.isPlaying,
      trackIndex: controller.currentIndex < 0 ? 0 : controller.currentIndex,
      trackCount: controller.queue.length,
      positionMs: positionMs,
      durationMs: controller.durationMs,
      audioEnergy: spectrum.rms,
    );

    lastGraphicsOverlay = null;
    lastDifferentialSixelFrame = null;
    lastDifferentialFrame = null;
    final effBackend = effectiveGraphicsBackend;
    late final List<String> viewportRows;
    if (effBackend == PsxGraphicsBackend.sixel) {
      lastGraphicsOverlay = renderer.renderSceneSixel(
        scene,
        termCols: innerW,
        termRows: viewportH,
        cellPxW: CliConsole.cellPixelWidth,
        cellPxH: CliConsole.cellPixelHeight,
        targetRow: 2,
        targetCol: 2,
        allowDirtyRect: CliConsole.cellPixelSizeProbed && _prevRenderedW == w && _prevRenderedH == h,
      );
      final blankRow = '\x1B[48;2;14;16;24m${' ' * innerW}\x1B[0m';
      viewportRows = List<String>.filled(viewportH, blankRow, growable: false);
    } else if (effBackend == PsxGraphicsBackend.kitty) {
      lastGraphicsOverlay = renderer.renderSceneKitty(
        scene,
        termCols: innerW,
        termRows: viewportH,
        cellPxW: CliConsole.cellPixelWidth,
        cellPxH: CliConsole.cellPixelHeight,
        targetRow: 2,
        targetCol: 2,
      );
      final blankRow = '\x1B[48;2;14;16;24m${' ' * innerW}\x1B[0m';
      viewportRows = List<String>.filled(viewportH, blankRow, growable: false);
    } else {
      viewportRows = renderer.renderScene(
        scene,
        termCols: innerW,
        termRows: viewportH,
      );
    }

    final isVinyl = cdController.isVinylMode;
    String bdr(String s) => isVinyl
        ? CliConsole.rgb(196, 152, 108, s)
        : CliConsole.rgb(124, 152, 188, s);
    final out = <String>[];

    // 1. Top PSX Studio Header (active deck + [V: Винил/CD] + [G: HD Sixel/Блоки] + [F5: Выход])
    final badgeColor = switch (cdController.state) {
      PsxCdState.playing =>
        CliConsole.rgb(120, 240, 176, '● ${cdController.state.badge}', isBold: true),
      PsxCdState.openingLid ||
      PsxCdState.insertingDisc ||
      PsxCdState.ejecting =>
        CliConsole.rgb(248, 200, 104, '◐ ${cdController.state.badge}', isBold: true),
      _ => CliConsole.rgb(152, 184, 224, '○ ${cdController.state.badge}', isBold: true),
    };
    final titleLead =
        ' ${CliConsole.rgb(isVinyl ? 248 : 220, isVinyl ? 220 : 232, isVinyl ? 176 : 248, cdController.deckMode.modelName, isBold: true)}'
        ' ${CliConsole.rgb(148, 156, 176, isVinyl ? '3D VINYL HD' : cdController.deckMode.subtitle)} '
        '$badgeColor'
        ' ${CliConsole.rgb(112, 136, 168, '${renderer.fbWidth}x${renderer.fbHeight} ${renderer.estimatedFps}fps')} ';
    final deckToggleLabel = isVinyl
        ? '\x1B[48;2;48;36;26m\x1B[1;38;2;248;204;128m [V: CD] \x1B[0m'
        : '\x1B[48;2;32;44;66m\x1B[1;38;2;168;228;255m [V: Винил] \x1B[0m';
    final gfxBadgeText = effBackend != graphicsBackend
        ? '${graphicsBackend.label}→${effBackend.label}'
        : graphicsBackend.label;
    final gfxLabel =
        '\x1B[48;2;26;46;42m\x1B[1;38;2;144;244;200m [G: $gfxBadgeText] \x1B[0m';
    final exitLabel = CliConsole.rgb(168, 192, 224, '[F5: Выход]');

    final leadVis = CliConsole.visibleLength(titleLead);
    final deckVis = CliConsole.visibleLength(deckToggleLabel);
    final gfxVis = CliConsole.visibleLength(gfxLabel);
    final exitVis = CliConsole.visibleLength(exitLabel);
    var hdrCol = 1 + leadVis;
    if (hdrCol + deckVis <= w - 1) {
      _deckBtnColStart = hdrCol;
      _deckBtnColEnd = hdrCol + deckVis - 1;
      hdrCol += deckVis + 1;
    } else {
      _deckBtnColStart = -1;
      _deckBtnColEnd = -1;
    }
    if (hdrCol + gfxVis <= w - 1) {
      _gfxBtnColStart = hdrCol;
      _gfxBtnColEnd = hdrCol + gfxVis - 1;
      hdrCol += gfxVis + 1;
    } else {
      _gfxBtnColStart = -1;
      _gfxBtnColEnd = -1;
    }
    if (hdrCol + exitVis <= w - 1) {
      _exitBtnColStart = hdrCol;
      _exitBtnColEnd = hdrCol + exitVis - 1;
    } else {
      _exitBtnColStart = -1;
      _exitBtnColEnd = -1;
    }
    final titleText = '$titleLead$deckToggleLabel $gfxLabel $exitLabel ';
    final visTitleLen = CliConsole.visibleLength(titleText);
    final fillLen = max(0, innerW - visTitleLen);
    final topHeader = visTitleLen <= innerW
        ? '${bdr('╭')}$titleText${bdr('─' * fillLen)}${bdr('╮')}'
        : '${bdr('╭')}${CliConsole.fitVisible(titleText, innerW)}${bdr('╮')}';
    out.add(topHeader);

    // 2. 3D Software Rasterizer Viewport
    for (var i = 0; i < viewportH; i++) {
      final row = i < viewportRows.length ? viewportRows[i] : ' ' * innerW;
      out.add('${bdr('│')}$row${bdr('│')}');
    }

    if (chromeRows >= 4) {
      // 3. Interactive CD Shelf / Vinyl Crate Bar
      out.add('${bdr('│')}${_renderShelfSpineBar(innerW)}${bdr('│')}');

      // 4. Mini LCD / Track Status Bar
      out.add('${bdr('│')}${_renderPlayerStatusBar(innerW, positionMs, palette)}${bdr('│')}');
    }

    // 5. Bottom Footer Controls Legend (context-aware for CD vs Vinyl & inspection)
    final controls = switch (cdController.state) {
      PsxCdState.inspectingDisc => isVinyl
          ? ' Тяни мышкой/Стрелки Крутить LP  F/Клик Сторона A/B  R Крутнуть  Enter/Вертушка Поставить  Esc На полку '
          : ' Тяни мышкой/Стрелки Крутить CD  F/Клик Перевернуть  R Крутнуть  Enter/Плеер Вставить  Esc На полку ',
      PsxCdState.inspectingCase => isVinyl
          ? ' Тяни/Стрелки Крутить конверт  F Оборот  O/Клик Выдвинуть LP  T Достать (конверт на полку)  Esc Назад '
          : ' Тяни/Стрелки Крутить коробку  F Оборот  O/Клик Открыть  T Достать CD (коробку на полку)  Esc Назад ',
      _ => isVinyl
          ? ' ←/→·Колесо Ящик LP  Клик/O Взять конверт  T Достать LP  Enter На вертушку  V CD-режим  E Снять  F5 Назад '
          : ' ←/→·Колесо Полка  Клик/O Взять коробку  T Достать CD  Enter Вставить  V Винил HD  E Eject  F5 Назад ',
    };
    final ctrlFitted = CliConsole.truncateVisible(controls, innerW);
    final ctrlVis = CliConsole.visibleLength(ctrlFitted);
    final ctrlPad = max(0, innerW - ctrlVis);
    out.add(
      '${bdr('╰')}${CliConsole.rgb(148, 172, 200, ctrlFitted)}${bdr('─' * ctrlPad)}${bdr('╯')}',
    );

    // Build zero-flicker 60 FPS differential frame for ALL THREE backends:
    // - Sixel & Kitty: updates ONLY changed chrome rows + in-place pixel overlay!
    // - Half-Block (▀): emits ONLY rows that changed since the previous frame!
    final canDiffPrev = _prevRenderedW == w &&
        _prevRenderedH == h &&
        _prevRenderedRows.length == out.length;

    if (effBackend.isPixelGraphics &&
        lastGraphicsOverlay != null &&
        out.length >= 2) {
      final diff = StringBuffer();
      if (!canDiffPrev || _prevRenderedRows[0] != out[0]) {
        diff..write('\x1B[1;1H')..write(out[0]);
      }
      for (var r = 1 + viewportH; r < out.length; r++) {
        if (!canDiffPrev || _prevRenderedRows[r] != out[r]) {
          diff..write('\x1B[${r + 1};1H')..write(out[r]);
        }
      }
      diff.write(lastGraphicsOverlay);
      final built = diff.toString();
      lastDifferentialFrame = built;
      if (effBackend == PsxGraphicsBackend.sixel) {
        lastDifferentialSixelFrame = built;
      }
    } else if (effBackend == PsxGraphicsBackend.halfBlock && canDiffPrev) {
      final diff = StringBuffer();
      for (var r = 0; r < out.length; r++) {
        if (_prevRenderedRows[r] != out[r]) {
          diff..write('\x1B[${r + 1};1H')..write(out[r]);
        }
      }
      diff.write('\x1B[H');
      lastDifferentialFrame = diff.toString();
    }

    _prevRenderedRows = List<String>.of(out, growable: false);
    _prevRenderedW = w;
    _prevRenderedH = h;

    return out;
  }

  String _renderShelfSpineBar(int innerW) {
    final albums = cdController.albums;
    if (albums.isEmpty) {
      return CliConsole.fitVisible(
        CliConsole.rgb(
          168,
          178,
          196,
          ' ПОЛКА CD [0]: пусто — скачайте альбом или сохраните плейлист в основном режиме (F5)',
        ),
        innerW,
      );
    }

    final sel = cdController.selectedIndex.clamp(0, albums.length - 1);
    final selected = albums[sel];
    final kind = selected.isPlaylist ? 'PL' : 'CD';
    final sb = StringBuffer();
    // 0-based screen column offset starts at 1 (right after left border '│')
    var col = 1;

    void appendSeg(String styled) {
      sb.write(styled);
      col += CliConsole.visibleLength(styled);
    }

    void appendActionBtn(String id, String label, int r, int g, int b) {
      final styled = '\x1B[48;2;26;38;58m\x1B[1;38;2;$r;$g;${b}m $label \x1B[0m';
      final vis = CliConsole.visibleLength(styled);
      if (col + vis + 1 <= innerW + 1) {
        appendSeg(' ');
        final s = col;
        appendSeg(styled);
        _actionHitboxes.add((startCol: s, endCol: col - 1, actionId: id));
      }
    }

    final isVinyl = cdController.isVinylMode;
    // Contextual interactive action buttons first when inspecting case/disc
    if (cdController.state == PsxCdState.inspectingDisc) {
      appendSeg(
        CliConsole.rgb(
          isVinyl ? 248 : 120,
          isVinyl ? 212 : 240,
          isVinyl ? 132 : 192,
          ' ◉ ${isVinyl ? 'LP' : 'CD'} «${CliConsole.truncateVisible(selected.spineTitle, 20)}»',
          isBold: true,
        ),
      );
      appendActionBtn('flip_disc', isVinyl ? 'F: Сторона A/B' : 'F: Перевернуть', 168, 224, 255);
      appendActionBtn('spin_disc', 'R: Крутнуть', 248, 212, 120);
      appendActionBtn('insert_disc', isVinyl ? '▶ На вертушку' : '▶ Вставить в плеер', 120, 244, 176);
      appendActionBtn('close_inspect', isVinyl ? '↩ В конверт' : '↩ В коробку', 224, 152, 160);
      return CliConsole.fitVisible(sb.toString(), innerW);
    }

    if (cdController.state == PsxCdState.inspectingCase) {
      appendSeg(
        CliConsole.rgb(
          248,
          208,
          120,
          ' ❏ ${isVinyl ? 'КОНВЕРТ' : 'КОРОБКА'} «${CliConsole.truncateVisible(selected.spineTitle, 18)}»',
          isBold: true,
        ),
      );
      appendActionBtn('flip_case', 'F: Оборот', 168, 224, 255);
      appendActionBtn(
        'toggle_lid',
        isVinyl
            ? (cdController.caseLidOpen ? 'O: Задвинуть' : 'O: Выдвинуть LP')
            : (cdController.caseLidOpen ? 'O: Закрыть' : 'O: Открыть'),
        248,
        212,
        120,
      );
      appendActionBtn('take_disc', isVinyl ? 'T: Достать LP' : 'T: Достать CD', 120, 244, 176);
      appendActionBtn('close_inspect', '↩ На полку', 224, 152, 160);
      return CliConsole.fitVisible(sb.toString(), innerW);
    }

    appendSeg(
      CliConsole.rgb(
        isVinyl ? 244 : 132,
        isVinyl ? 196 : 204,
        isVinyl ? 128 : 248,
        ' ${isVinyl ? 'ВИНИЛ' : 'ПОЛКА'} [${sel + 1}/${albums.length}] ',
        isBold: true,
      ),
    );

    final leftArrow = CliConsole.rgb(
      sel > 0 ? 184 : 84,
      sel > 0 ? 224 : 96,
      sel > 0 ? 255 : 116,
      '[◄]',
      isBold: sel > 0,
    );
    _shelfLeftArrowStart = col;
    appendSeg(leftArrow);
    _shelfLeftArrowEnd = col - 1;
    appendSeg(' ');

    // Reserve space on the right for quick [O: Кейс] button when terminal is wide
    final reserveRight = innerW >= 90 ? 16 : 5;
    final start = max(0, sel - 1);
    final end = min(albums.length - 1, sel + 2);
    for (var i = start; i <= end; i++) {
      final a = albums[i];
      final isSel = i == sel;
      final isLoaded = cdController.loadedAlbumId == a.id;
      final shortName = CliConsole.truncateVisible(a.spineTitle, isSel ? 20 : 12);
      final marker = isLoaded ? '◉ ' : '';
      final seg = isSel
          ? '\x1B[48;2;36;58;88m\x1B[1;38;2;240;248;255m ▸ $marker$shortName ($kind:${a.tracks.length}) \x1B[0m'
          : CliConsole.rgb(124, 138, 158, '[$marker$shortName]');
      final segVis = CliConsole.visibleLength(seg);
      if (col + segVis <= innerW - reserveRight) {
        final pillStart = col;
        appendSeg(seg);
        _shelfPillHitboxes.add(
          (startCol: pillStart, endCol: col - 1, albumIndex: i),
        );
        if (i < end && col + 1 <= innerW - reserveRight) {
          appendSeg(' ');
        }
      }
    }

    final rightArrow = CliConsole.rgb(
      sel < albums.length - 1 ? 184 : 84,
      sel < albums.length - 1 ? 224 : 96,
      sel < albums.length - 1 ? 255 : 116,
      ' [►]',
      isBold: sel < albums.length - 1,
    );
    if (col + CliConsole.visibleLength(rightArrow) <= innerW + 1) {
      _shelfRightArrowStart = col + 1;
      appendSeg(rightArrow);
      _shelfRightArrowEnd = col - 1;
    }

    if (innerW >= 90) {
      appendActionBtn('open_case', isVinyl ? 'O: Конверт' : 'O: Кейс', 248, 212, 128);
    }

    return CliConsole.fitVisible(sb.toString(), innerW);
  }

  String _renderPlayerStatusBar(int innerW, int positionMs, CliPalette palette) {
    final t = controller.currentTrack;
    final loaded = cdController.loadedAlbum;
    final stateTxt = CliConsole.rgb(
      cdController.isVinylMode ? 248 : 136,
      cdController.isVinylMode ? 204 : 240,
      cdController.isVinylMode ? 124 : 184,
      ' [${cdController.state.ruLabelFor(cdController.deckMode)}]',
      isBold: true,
    );

    if (t == null && loaded == null) {
      final toast = cdController.lastToast ?? 'Выберите альбом на полке (←/→) и нажмите Enter';
      return CliConsole.fitVisible(
        '$stateTxt  ${CliConsole.rgb(176, 188, 208, toast)}',
        innerW,
      );
    }

    final durMs = max(0, controller.durationMs);
    final posStr = _fmtClock(positionMs);
    final durStr = _fmtClock(durMs);
    final icon = controller.isPlaying ? '▶' : '❚❚';
    final spinTag = cdController.seekBoostTimer > 0
        ? CliConsole.rgb(248, 208, 104, ' ⏩ 4.5x', isBold: true)
        : '';
    final label = t != null
        ? '${t.artist} — ${t.title}'
        : '${loaded!.artist} — ${loaded.title}';
    final maxLabel = max(12, innerW - 36);
    final truncLabel = CliConsole.truncateVisible(label, maxLabel);

    final line =
        '$stateTxt  ${CliConsole.rgb(236, 244, 252, '$icon $truncLabel', isBold: true)}'
        '  ${CliConsole.rgb(144, 212, 184, '$posStr / $durStr')}$spinTag';
    return CliConsole.fitVisible(line, innerW);
  }

  static String _fmtClock(int ms) {
    final totalSec = max(0, ms ~/ 1000);
    final m = (totalSec ~/ 60).toString().padLeft(2, '0');
    final s = (totalSec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}

import 'dart:math';

import '../../core/models.dart';
import '../../db/library_db.dart';
import 'psx_renderer.dart';
import 'psx_textures.dart';

/// State machine phases for the 3D PSX CD / Vinyl Player & Shelf interaction flow.
enum PsxCdState {
  idle,
  browsingShelf,
  inspectingCase,
  inspectingDisc,
  openingLid,
  insertingDisc,
  playing,
  ejecting;

  String get badge => switch (this) {
        PsxCdState.idle => 'IDLE',
        PsxCdState.browsingShelf => 'SHELF',
        PsxCdState.inspectingCase => 'CASE',
        PsxCdState.inspectingDisc => 'DISC',
        PsxCdState.openingLid => 'OPEN',
        PsxCdState.insertingDisc => 'LOAD',
        PsxCdState.playing => 'PLAY',
        PsxCdState.ejecting => 'EJCT',
      };

  String get ruLabel => switch (this) {
        PsxCdState.idle => 'Ожидание',
        PsxCdState.browsingShelf => 'Выбор на полке',
        PsxCdState.inspectingCase => 'Коробка в руках (крутите)',
        PsxCdState.inspectingDisc => 'Диск в руках (коробка на полке)',
        PsxCdState.openingLid => 'Открытие крышки',
        PsxCdState.insertingDisc => 'Загрузка диска',
        PsxCdState.playing => 'Воспроизведение',
        PsxCdState.ejecting => 'Извлечение диска',
      };

  String ruLabelFor(PsxDeckMode mode) {
    if (mode == PsxDeckMode.vinyl) {
      return switch (this) {
        PsxCdState.idle => 'Ожидание винила (HD)',
        PsxCdState.browsingShelf => 'Выбор пластинки (HD)',
        PsxCdState.inspectingCase => 'Конверт в руках (крутите)',
        PsxCdState.inspectingDisc => 'Пластинка в руках (конверт на полке)',
        PsxCdState.openingLid => 'Подъём тонарма',
        PsxCdState.insertingDisc => 'Установка на вертушку',
        PsxCdState.playing => 'Воспроизведение 33⅓ RPM (HD)',
        PsxCdState.ejecting => 'Снятие пластинки',
      };
    }
    return ruLabel;
  }
}

/// Logical disc/album item on the interactive PSX CD Shelf / Vinyl Crate,
/// synced automatically from downloaded albums and saved playlists in [LibraryDb].
class PsxShelfAlbum {
  const PsxShelfAlbum({
    required this.id,
    required this.title,
    required this.artist,
    required this.tracks,
    required this.isPlaylist,
    this.artworkSource,
  });

  final String id;
  final String title;
  final String artist;
  final List<Track> tracks;
  final bool isPlaylist;
  final String? artworkSource;

  String? get sampleTrackFilePath {
    for (final t in tracks) {
      final fp = t.filePath.trim();
      if (fp.isNotEmpty &&
          !fp.startsWith('http://') &&
          !fp.startsWith('https://')) {
        return fp;
      }
    }
    return tracks.isNotEmpty ? tracks.first.filePath : null;
  }

  /// Short spine text shown on the shelf case / spine HUD.
  String get spineTitle {
    final t = title.trim();
    if (t.isNotEmpty) return t;
    return artist.trim().isNotEmpty ? artist.trim() : 'Untitled CD';
  }
}

/// Manages the interactive CD Shelf / Vinyl Crate, automatic sync with [LibraryDb],
/// deterministic animations (lid angle, articulated vinyl tonearm, Bezier disc
/// transfer, spin physics, shelf slide/pivot, tactile 3D disc inspection), and
/// the PSX CD / Vinyl player state machine.
class PsxCdController {
  PsxCdController({
    required this.db,
    required this.textureLoader,
    this.onStartAlbumPlayback,
    this.onPausePlayback,
  });

  final LibraryDb db;
  final PsxTextureLoader textureLoader;

  /// Invoked when a disc/vinyl finishes loading and should start playing track #1
  /// through the player's existing audio backend.
  final void Function(PsxShelfAlbum album)? onStartAlbumPlayback;

  /// Invoked when the loaded disc/vinyl is ejected or stopped.
  final void Function()? onPausePlayback;

  PsxCdState state = PsxCdState.idle;
  PsxDeckMode deckMode = PsxDeckMode.cd;
  List<PsxShelfAlbum> _albums = const [];
  int _lastDbVersion = -1;

  int selectedIndex = 0;
  String? loadedAlbumId;
  String? pendingAlbumId;
  String? openCaseAlbumId;
  String? inspectedAlbumId;
  bool _ejectAfterOpen = false;
  bool _closingAfterInsert = false;
  bool _closingAfterEject = false;
  bool _insertFromInspect = false;

  // Animation state variables (driven deterministically by [step])
  double lidOpenProgress = 0.0; // 0.0 = closed, 1.0 = fully open
  double tonearmProgress = 0.0; // 0.0 = parked at rest, 1.0 = needle on groove
  double discFlyProgress = 0.0; // 0.0 = inside shelf case, 1.0 = on spindle
  double discSpinRad = 0.0;
  double spindleSpinRad = 0.0;
  double discAngularVel = 0.0;
  double shelfScrollPos = 0.0;
  double seekBoostTimer = 0.0;
  int seekBoostDirection = 1;
  double _buttonFlashTimer = 0.0;
  PsxButtonId activeButton = PsxButtonId.none;
  int frameTick = 0;
  String? lastToast;

  // Interactive 3D hand-held case / vinyl sleeve state
  bool caseLidOpen = false;
  double caseHoldProgress = 0.0; // 0.0 = on shelf, 1.0 = held in foreground hands
  double caseYaw = 0.0;
  double casePitch = 0.08;
  double caseRoll = 0.0;
  double caseYawVel = 0.0;
  double casePitchVel = 0.0;
  double? _targetCaseYaw;

  // Interactive 3D disc / vinyl inspection state
  double inspectPullProgress = 0.0;
  double inspectYaw = 0.0;
  double inspectPitch = 1.28;
  double inspectRoll = 0.0;
  double inspectYawVel = 0.0;
  double inspectPitchVel = 0.0;
  double? _targetInspectPitch;

  final Map<String, double> _caseOpenProgress = {};

  List<PsxShelfAlbum> get albums => _albums;
  bool get hasLoadedDisc => loadedAlbum != null;
  bool get isVinylMode => deckMode == PsxDeckMode.vinyl;
  bool get isInspecting =>
      state == PsxCdState.inspectingCase || state == PsxCdState.inspectingDisc;

  /// Switches seamlessly between PSX CD Discman and SL-1200X Vinyl Turntable
  /// without interrupting active audio playback.
  void setDeckMode(PsxDeckMode mode) {
    if (deckMode == mode) return;
    deckMode = mode;
    if (mode == PsxDeckMode.vinyl) {
      tonearmProgress =
          (loadedAlbumId != null && state == PsxCdState.playing) ? 1.0 : 0.0;
      lastToast = 'Режим винилового проигрывателя (SL-1200X • 33⅓ RPM)';
    } else {
      lastToast = 'Режим PSX CD-плеера (PSX-1000)';
    }
  }

  void toggleDeckMode() =>
      setDeckMode(isVinylMode ? PsxDeckMode.cd : PsxDeckMode.vinyl);

  PsxShelfAlbum? get selectedAlbum {
    if (_albums.isEmpty) return null;
    final idx = selectedIndex.clamp(0, _albums.length - 1);
    return _albums[idx];
  }

  PsxShelfAlbum? get loadedAlbum {
    final id = loadedAlbumId;
    if (id == null) return null;
    for (final a in _albums) {
      if (a.id == id) return a;
    }
    return null;
  }

  PsxShelfAlbum? get pendingAlbum {
    final id = pendingAlbumId;
    if (id == null) return null;
    for (final a in _albums) {
      if (a.id == id) return a;
    }
    return null;
  }

  PsxShelfAlbum? get inspectedAlbum {
    final id = inspectedAlbumId;
    if (id == null) return null;
    for (final a in _albums) {
      if (a.id == id) return a;
    }
    return null;
  }

  /// True while any animation, inspection inertia, tonearm swing, or disc spin
  /// requires continuous rendering.
  bool get isAnimating =>
      state == PsxCdState.openingLid ||
      state == PsxCdState.insertingDisc ||
      state == PsxCdState.ejecting ||
      state == PsxCdState.playing ||
      state == PsxCdState.inspectingCase ||
      state == PsxCdState.inspectingDisc ||
      lidOpenProgress > 0.005 ||
      (tonearmProgress > 0.005 && tonearmProgress < 0.995) ||
      caseHoldProgress > 0.005 ||
      inspectPullProgress > 0.005 ||
      seekBoostTimer > 0.0 ||
      _buttonFlashTimer > 0.0 ||
      caseYawVel.abs() > 0.02 ||
      casePitchVel.abs() > 0.02 ||
      inspectYawVel.abs() > 0.02 ||
      inspectPitchVel.abs() > 0.02 ||
      _caseOpenProgress.values.any((v) => v > 0.01 && v < 0.99) ||
      (shelfScrollPos - selectedIndex).abs() > 0.01;

  /// Rebuilds the CD shelf / Vinyl crate automatically whenever
  /// [LibraryDb.changeVersion] advances.
  bool syncShelfFromDb({bool force = false}) {
    final currentVer = db.changeVersion;
    if (!force && currentVer == _lastDbVersion) return false;
    _lastDbVersion = currentVer;

    final prevSelectedId = selectedAlbum?.id;
    final built = <PsxShelfAlbum>[];
    final coveredTrackSets = <String>{};

    // 1. Saved playlists (which also include downloaded albums created via TUI)
    final playlists = db.getAllPlaylists();
    for (final pl in playlists) {
      final tracks = db.getTracksByPlaylist(pl.id);
      if (tracks.isEmpty) continue;
      final sig = tracks.map((t) => t.id).join(',');
      coveredTrackSets.add(sig);

      String artist = tracks.first.artist;
      String title = pl.name;
      if (pl.name.contains(' — ')) {
        final parts = pl.name.split(' — ');
        if (parts.length >= 2) {
          artist = parts.first.trim();
          title = parts.sublist(1).join(' — ').trim();
        }
      }
      String? art = pl.artworkPath;
      if (art == null || art.trim().isEmpty) {
        for (final t in tracks) {
          if (t.artworkPath != null && t.artworkPath!.trim().isNotEmpty) {
            art = t.artworkPath;
            break;
          }
        }
      }
      built.add(
        PsxShelfAlbum(
          id: 'pl:${pl.id}',
          title: title,
          artist: artist,
          tracks: tracks,
          isPlaylist: true,
          artworkSource: art,
        ),
      );
    }

    // 2. Downloaded / local tracks grouped by album (preserving release order)
    final allTracks = db.getAllTracks();
    final albumGroups = <String, List<Track>>{};
    final albumOrder = <String>[];
    final looseTracks = <Track>[];

    for (final tr in allTracks.reversed) {
      final alb = tr.album?.trim() ?? '';
      if (alb.isEmpty) {
        looseTracks.add(tr);
        continue;
      }
      final key = '${tr.artist.trim().toLowerCase()}|${alb.toLowerCase()}';
      if (!albumGroups.containsKey(key)) {
        albumGroups[key] = <Track>[];
        albumOrder.add(key);
      }
      albumGroups[key]!.add(tr);
    }

    for (final key in albumOrder) {
      final tracks = albumGroups[key]!;
      final sig = tracks.map((t) => t.id).join(',');
      if (coveredTrackSets.contains(sig)) continue;
      String? art;
      for (final t in tracks) {
        if (t.artworkPath != null && t.artworkPath!.trim().isNotEmpty) {
          art = t.artworkPath;
          break;
        }
      }
      built.add(
        PsxShelfAlbum(
          id: 'alb:$key',
          title: tracks.first.album!.trim(),
          artist: tracks.first.artist.trim(),
          tracks: tracks,
          isPlaylist: false,
          artworkSource: art,
        ),
      );
    }

    // 3. Fallback single shelf disc for loose downloaded tracks without album tag
    if (looseTracks.isNotEmpty && built.isEmpty) {
      String? art;
      for (final t in looseTracks) {
        if (t.artworkPath != null && t.artworkPath!.trim().isNotEmpty) {
          art = t.artworkPath;
          break;
        }
      }
      built.add(
        PsxShelfAlbum(
          id: 'lib:singles',
          title: 'Медиатека',
          artist: looseTracks.first.artist,
          tracks: looseTracks,
          isPlaylist: false,
          artworkSource: art,
        ),
      );
    }

    _albums = built;
    if (_albums.isEmpty) {
      selectedIndex = 0;
      shelfScrollPos = 0.0;
    } else if (prevSelectedId != null) {
      final kept = _albums.indexWhere((a) => a.id == prevSelectedId);
      if (kept >= 0) {
        selectedIndex = kept;
      } else {
        selectedIndex = selectedIndex.clamp(0, _albums.length - 1);
      }
    } else {
      selectedIndex = selectedIndex.clamp(0, _albums.length - 1);
    }
    return true;
  }

  /// Syncs loaded disc indicator when entering PSX mode while music is already
  /// playing (never interrupts active audio).
  void attachCurrentlyPlayingTrack(Track? track, {required bool isPlaying}) {
    syncShelfFromDb();
    if (track == null) return;
    if (state == PsxCdState.openingLid ||
        state == PsxCdState.insertingDisc ||
        state == PsxCdState.ejecting) {
      return;
    }
    if (loadedAlbumId == null && _albums.isNotEmpty) {
      final idx = _albums.indexWhere(
        (a) => a.tracks.any((t) => t.id == track.id),
      );
      if (idx >= 0) {
        loadedAlbumId = _albums[idx].id;
        selectedIndex = idx;
        shelfScrollPos = idx.toDouble();
        discFlyProgress = 1.0;
        lidOpenProgress = 0.0;
        if (isPlaying) {
          state = PsxCdState.playing;
          discAngularVel = 0.85;
          if (isVinylMode) tonearmProgress = 1.0;
        }
      }
    }
  }

  /// Moves shelf cursor left (`-1`) or right (`+1`).
  void browseShelf(int delta) {
    syncShelfFromDb();
    if (_albums.isEmpty) {
      lastToast = 'Полка пуста — скачайте альбом или сохраните плейлист';
      return;
    }
    final nextIdx = (selectedIndex + delta).clamp(0, _albums.length - 1);
    if (nextIdx != selectedIndex) {
      openCaseAlbumId = null;
      inspectedAlbumId = null;
      _targetInspectPitch = null;
    }
    selectedIndex = nextIdx;
    if (state == PsxCdState.idle ||
        state == PsxCdState.inspectingCase ||
        state == PsxCdState.inspectingDisc) {
      state = PsxCdState.browsingShelf;
    }
  }

  /// Selects an album directly by index (e.g. via mouse click on 3D shelf or spine bar).
  void selectAlbumAt(int index) {
    syncShelfFromDb();
    if (_albums.isEmpty) {
      lastToast = 'Полка пуста — скачайте альбом или сохраните плейлист';
      return;
    }
    final nextIdx = index.clamp(0, _albums.length - 1);
    if (nextIdx != selectedIndex) {
      openCaseAlbumId = null;
      inspectedAlbumId = null;
      _targetInspectPitch = null;
    }
    selectedIndex = nextIdx;
    if (state == PsxCdState.idle ||
        state == PsxCdState.inspectingCase ||
        state == PsxCdState.inspectingDisc) {
      state = PsxCdState.browsingShelf;
    }
  }

  /// Picks up the currently selected CD jewel case or Vinyl cardboard sleeve
  /// into foreground hands for 360° interactive rotation & disc extraction.
  void openSelectedCase() {
    syncShelfFromDb();
    final target = selectedAlbum;
    if (target == null) {
      lastToast = 'Полка пуста — скачайте альбом или сохраните плейлист';
      return;
    }
    if (state == PsxCdState.openingLid ||
        state == PsxCdState.insertingDisc ||
        state == PsxCdState.ejecting) {
      return;
    }
    openCaseAlbumId = target.id;
    inspectedAlbumId = null;
    caseLidOpen = false;
    caseHoldProgress = 0.0;
    caseYaw = 0.0;
    casePitch = 0.06;
    caseRoll = 0.0;
    caseYawVel = 0.35; // gentle welcoming tilt in hand
    casePitchVel = 0.0;
    _targetCaseYaw = null;
    _targetInspectPitch = null;
    state = PsxCdState.inspectingCase;
    if (isVinylMode) {
      lastToast = loadedAlbumId == target.id
          ? 'Конверт «${target.title}» в руках (пустой — винил на вертушке)'
          : 'Конверт в руках: тяните мышкой, F оборот, O выдвинуть пластинку';
    } else {
      lastToast = loadedAlbumId == target.id
          ? 'Коробка «${target.title}» в руках (пустая — диск в плеере)'
          : 'Коробка в руках: тяните мышкой, F оборот, O открыть крышку';
    }
  }

  /// Opens/closes the held CD jewel-case door OR slides the vinyl LP halfway out
  /// of the held cardboard sleeve.
  void toggleHeldCaseOpen() {
    if (state != PsxCdState.inspectingCase) {
      openSelectedCase();
      return;
    }
    caseLidOpen = !caseLidOpen;
    if (caseLidOpen) {
      // Smoothly square the front toward camera so the opening door / sliding LP is clearly visible
      _targetCaseYaw = 0.0;
      caseYawVel = 0.0;
      lastToast = isVinylMode
          ? 'Пластинка выдвинута: кликните по винилу (или T), чтобы достать и убрать конверт на полку'
          : 'Коробка открыта: кликните по CD (или T), чтобы достать диск и вернуть коробку на полку';
    } else {
      lastToast = isVinylMode ? 'Пластинка убрана в конверт' : 'Крышка коробки закрыта';
    }
  }

  /// Rotates the currently held 3D CD box or Vinyl cardboard sleeve interactively.
  void rotateHeldCase({
    double dYaw = 0.0,
    double dPitch = 0.0,
    double dRoll = 0.0,
  }) {
    if (state != PsxCdState.inspectingCase) return;
    _targetCaseYaw = null;
    caseYaw = (caseYaw + dYaw) % (pi * 2.0);
    casePitch = (casePitch + dPitch).clamp(-0.95, 0.95);
    caseRoll = (caseRoll + dRoll).clamp(-0.55, 0.55);
    caseYawVel = (caseYawVel * 0.4 + dYaw * 2.8).clamp(-6.5, 6.5);
    casePitchVel = (casePitchVel * 0.4 + dPitch * 2.0).clamp(-4.0, 4.0);
  }

  /// Smoothly flips the held 3D box/sleeve 180° between Front Cover and Back Tracklist Cover!
  void flipHeldCase() {
    if (state != PsxCdState.inspectingCase) return;
    final norm = ((caseYaw % (pi * 2.0)) + pi * 2.0) % (pi * 2.0);
    final showingBack = norm > pi * 0.5 && norm < pi * 1.5;
    _targetCaseYaw = showingBack ? 0.0 : pi;
    caseYawVel = 0.0;
    lastToast = showingBack
        ? 'Лицевая обложка альбома'
        : 'Обратная сторона (треклист и штрихкод)';
  }

  /// Pulls the CD / Vinyl record out into foreground 3D inspection mode AND
  /// immediately places the empty case/sleeve back onto its slot on the shelf!
  void takeDiscFromCase() {
    syncShelfFromDb();
    final target = selectedAlbum;
    if (target == null) return;
    if (loadedAlbumId == target.id) {
      lastToast = isVinylMode
          ? 'Эта пластинка уже на вертушке (нажмите E, чтобы снять)'
          : 'Этот диск уже внутри CD-плеера (нажмите E для извлечения)';
      return;
    }
    // Place the empty case/sleeve neatly back onto the shelf/crate!
    openCaseAlbumId = null;
    caseLidOpen = false;
    caseHoldProgress = 0.0;
    _targetCaseYaw = null;

    inspectedAlbumId = target.id;
    inspectPullProgress = 0.0;
    inspectYaw = 0.0;
    inspectPitch = 1.28;
    inspectRoll = 0.0;
    inspectYawVel = 0.45;
    inspectPitchVel = 0.0;
    _targetInspectPitch = null;
    state = PsxCdState.inspectingDisc;
    lastToast = isVinylMode
        ? 'Конверт на полке • винил «${target.title}» в руках (крутите, F A/B, Enter на вертушку)'
        : 'Коробка на полке • диск «${target.title}» в руках (крутите, F оборот, Enter вставить)';
  }

  /// Rotates the currently held 3D CD / Vinyl record interactively.
  void rotateInspectedDisc({
    double dYaw = 0.0,
    double dPitch = 0.0,
    double dRoll = 0.0,
  }) {
    if (state != PsxCdState.inspectingDisc) return;
    _targetInspectPitch = null;
    inspectYaw = (inspectYaw + dYaw) % (pi * 2.0);
    inspectPitch = (inspectPitch + dPitch) % (pi * 2.0);
    inspectRoll = (inspectRoll + dRoll).clamp(-0.65, 0.65);
    inspectYawVel = (inspectYawVel * 0.4 + dYaw * 3.0).clamp(-7.0, 7.0);
    inspectPitchVel = (inspectPitchVel * 0.4 + dPitch * 2.5).clamp(-5.0, 5.0);
  }

  /// Gives the held CD / Vinyl record a tactile spin flick.
  void flickSpinInspectedDisc() {
    if (state != PsxCdState.inspectingDisc) return;
    inspectYawVel = 5.5;
    lastToast = isVinylMode ? 'Раскрутили пластинку!' : 'Раскрутили диск!';
  }

  /// Smoothly flips the held CD / Vinyl record 180° between Front/Side A and Back/Side B.
  void flipInspectedDisc() {
    if (state != PsxCdState.inspectingDisc) return;
    final norm = ((inspectPitch % (pi * 2.0)) + pi * 2.0) % (pi * 2.0);
    final showingBack = norm > 2.85 && norm < 5.95;
    _targetInspectPitch = showingBack ? 1.28 : 4.42;
    inspectPitchVel = 0.0;
    if (isVinylMode) {
      lastToast = showingBack
          ? 'Сторона A (обложка альбома)'
          : 'Сторона B (классический виниловый лейбл)';
    } else {
      lastToast = showingBack
          ? 'Лицевая сторона диска (обложка)'
          : 'Обратная сторона диска (PSX-оптика)';
    }
  }

  /// Inserts the currently held inspected disc/vinyl directly onto the deck.
  void insertInspectedDisc() {
    final held = inspectedAlbum ?? selectedAlbum;
    if (held == null) {
      loadSelectedAlbum();
      return;
    }
    pendingAlbumId = held.id;
    _insertFromInspect = true;
    _closingAfterInsert = false;
    _closingAfterEject = false;
    _targetInspectPitch = null;
    flashButton(PsxButtonId.play);

    if (loadedAlbumId != null) {
      _ejectAfterOpen = true;
      state = PsxCdState.openingLid;
      lastToast = isVinylMode
          ? 'Смена пластинки на «${held.title}»...'
          : 'Замена диска на «${held.title}»...';
    } else {
      _ejectAfterOpen = false;
      discFlyProgress = 0.0;
      state = PsxCdState.openingLid;
      lastToast = isVinylMode
          ? 'Ставим винил «${held.title}» на вертушку...'
          : 'Вставляем диск «${held.title}» в плеер...';
    }
  }

  /// Closes open case/sleeve or returns the held record cleanly into its sleeve on the shelf.
  bool closeCaseOrReturnDisc() {
    if (state == PsxCdState.inspectingDisc) {
      inspectedAlbumId = null;
      _targetInspectPitch = null;
      openCaseAlbumId = null;
      caseLidOpen = false;
      state = loadedAlbumId != null
          ? PsxCdState.playing
          : PsxCdState.browsingShelf;
      lastToast = isVinylMode
          ? 'Пластинка убрана обратно в конверт на полку'
          : 'Диск возвращён в коробку на полку';
      return true;
    }
    if (state == PsxCdState.inspectingCase || openCaseAlbumId != null) {
      openCaseAlbumId = null;
      inspectedAlbumId = null;
      caseLidOpen = false;
      _targetCaseYaw = null;
      _targetInspectPitch = null;
      state = loadedAlbumId != null
          ? PsxCdState.playing
          : PsxCdState.browsingShelf;
      lastToast = isVinylMode ? 'Конверт возвращён в ящик' : 'Коробка возвращена на полку';
      return true;
    }
    return false;
  }

  /// Presses `Enter` on the currently selected shelf album to load & play it.
  void loadSelectedAlbum() {
    syncShelfFromDb();
    if (state == PsxCdState.inspectingDisc) {
      insertInspectedDisc();
      return;
    }
    final target = selectedAlbum;
    if (target == null) {
      lastToast = 'Полка пуста — скачайте альбом или сохраните плейлист';
      return;
    }
    if (state == PsxCdState.openingLid ||
        state == PsxCdState.insertingDisc ||
        state == PsxCdState.ejecting) {
      pendingAlbumId = target.id;
      return;
    }
    if (loadedAlbumId == target.id && state == PsxCdState.playing) {
      flashButton(PsxButtonId.play);
      onStartAlbumPlayback?.call(target);
      return;
    }

    pendingAlbumId = target.id;
    openCaseAlbumId = target.id;
    inspectedAlbumId = null;
    _insertFromInspect = false;
    _closingAfterInsert = false;
    _closingAfterEject = false;
    flashButton(PsxButtonId.play);

    if (loadedAlbumId != null) {
      _ejectAfterOpen = true;
      state = PsxCdState.openingLid;
      lastToast = isVinylMode
          ? 'Смена пластинки: ${target.title}'
          : 'Смена диска: ${target.title}';
    } else {
      _ejectAfterOpen = false;
      discFlyProgress = 0.0;
      state = PsxCdState.openingLid;
      lastToast = isVinylMode
          ? 'Ставим пластинку: ${target.title}'
          : 'Загрузка диска: ${target.title}';
    }
  }

  /// Presses `E` (Eject): lifts tonearm / opens lid, returns record to shelf, pauses audio.
  void ejectDisc() {
    if (loadedAlbumId == null) {
      lastToast = isVinylMode ? 'На вертушке нет пластинки' : 'В плеере нет диска';
      return;
    }
    if (state == PsxCdState.ejecting) return;
    pendingAlbumId = null;
    _ejectAfterOpen = true;
    _closingAfterInsert = false;
    _closingAfterEject = false;
    flashButton(PsxButtonId.eject);
    onPausePlayback?.call();

    if (lidOpenProgress >= 0.98 && tonearmProgress <= 0.02) {
      state = PsxCdState.ejecting;
    } else {
      state = PsxCdState.openingLid;
    }
    lastToast = isVinylMode ? 'Снятие пластинки...' : 'Извлечение диска...';
  }

  /// Temporarily accelerates spin during seek / fast-forward / rewind.
  void triggerSeekBoost({int direction = 1}) {
    seekBoostTimer = 0.65;
    seekBoostDirection = direction >= 0 ? 1 : -1;
    flashButton(direction >= 0 ? PsxButtonId.next : PsxButtonId.prev);
  }

  void flashButton(PsxButtonId btn) {
    activeButton = btn;
    _buttonFlashTimer = 0.28;
  }

  /// Advances state machine and 3D animations by [dtSeconds].
  void step(double dtSeconds, {required bool isAudioPlaying}) {
    final dt = dtSeconds.clamp(0.0, 0.25);
    frameTick++;
    syncShelfFromDb();

    if (_buttonFlashTimer > 0) {
      _buttonFlashTimer = max(0.0, _buttonFlashTimer - dt);
      if (_buttonFlashTimer <= 0) activeButton = PsxButtonId.none;
    }
    if (seekBoostTimer > 0) {
      seekBoostTimer = max(0.0, seekBoostTimer - dt);
    }

    // Smooth shelf slide & case/sleeve hinged open animation
    final scrollDiff = selectedIndex - shelfScrollPos;
    if (scrollDiff.abs() < 0.002) {
      shelfScrollPos = selectedIndex.toDouble();
    } else {
      shelfScrollPos += scrollDiff * min(1.0, dt * 11.5);
    }
    for (var i = 0; i < _albums.length; i++) {
      final id = _albums[i].id;
      final targetOpen =
          (openCaseAlbumId == id && (caseLidOpen || state == PsxCdState.openingLid || state == PsxCdState.insertingDisc))
              ? 1.0
              : 0.0;
      final curOpen = _caseOpenProgress[id] ?? 0.0;
      _caseOpenProgress[id] =
          curOpen + (targetOpen - curOpen) * min(1.0, dt * 9.0);
    }

    // Smooth pick-up & 360° rotation inertia for held CD box / Vinyl cardboard sleeve
    final targetCaseHold =
        (state == PsxCdState.inspectingCase && openCaseAlbumId != null)
            ? 1.0
            : 0.0;
    caseHoldProgress += (targetCaseHold - caseHoldProgress) * min(1.0, dt * 9.0);
    if (state == PsxCdState.inspectingCase) {
      if (_targetCaseYaw != null) {
        final diff = _targetCaseYaw! - caseYaw;
        caseYaw += diff * min(1.0, dt * 8.5);
        if (diff.abs() < 0.015) {
          caseYaw = _targetCaseYaw!;
          _targetCaseYaw = null;
        }
      } else {
        caseYaw = (caseYaw + caseYawVel * dt) % (pi * 2.0);
        caseYawVel *= max(0.0, 1.0 - dt * 2.8);
      }
      casePitch = (casePitch + casePitchVel * dt).clamp(-0.95, 0.95);
      casePitchVel *= max(0.0, 1.0 - dt * 3.8);
      caseRoll *= max(0.0, 1.0 - dt * 2.5);
    }

    // Smooth pull-out / return animation & spin inertia for held 3D disc/vinyl
    final targetInspectPull = (state == PsxCdState.inspectingDisc ||
            (_insertFromInspect && state == PsxCdState.openingLid))
        ? 1.0
        : 0.0;
    inspectPullProgress +=
        (targetInspectPull - inspectPullProgress) * min(1.0, dt * 8.5);
    if (state == PsxCdState.inspectingDisc) {
      inspectYaw = (inspectYaw + inspectYawVel * dt) % (pi * 2.0);
      inspectYawVel *= max(0.0, 1.0 - dt * 2.6);
      if (_targetInspectPitch != null) {
        final diff = _targetInspectPitch! - inspectPitch;
        inspectPitch += diff * min(1.0, dt * 8.5);
        if (diff.abs() < 0.015) {
          inspectPitch = _targetInspectPitch!;
          _targetInspectPitch = null;
        }
      } else {
        inspectPitch = (inspectPitch + inspectPitchVel * dt) % (pi * 2.0);
        inspectPitchVel *= max(0.0, 1.0 - dt * 3.5);
      }
      inspectRoll *= max(0.0, 1.0 - dt * 2.5);
    }

    switch (state) {
      case PsxCdState.idle:
      case PsxCdState.browsingShelf:
        lidOpenProgress = max(0.0, lidOpenProgress - dt * 2.8);
        tonearmProgress = max(0.0, tonearmProgress - dt * 2.6);
        discAngularVel = max(0.0, discAngularVel - dt * 6.0);
        if (loadedAlbumId != null && isAudioPlaying) {
          state = PsxCdState.playing;
        }

      case PsxCdState.inspectingCase:
      case PsxCdState.inspectingDisc:
        lidOpenProgress = max(0.0, lidOpenProgress - dt * 2.8);
        if (loadedAlbumId != null && isAudioPlaying) {
          if (isVinylMode) {
            tonearmProgress = min(1.0, tonearmProgress + dt * 2.4);
          }
          discAngularVel += (0.85 - discAngularVel) * min(1.0, dt * 6.0);
          discSpinRad = (discSpinRad + discAngularVel * dt) % (pi * 2.0);
          spindleSpinRad = (spindleSpinRad + discAngularVel * dt) % (pi * 2.0);
        } else {
          discAngularVel = max(0.0, discAngularVel - dt * 6.0);
        }

      case PsxCdState.openingLid:
        lidOpenProgress = min(1.0, lidOpenProgress + dt * 2.6);
        tonearmProgress = max(0.0, tonearmProgress - dt * 3.0);
        discAngularVel = max(0.0, discAngularVel - dt * 9.0);
        if (lidOpenProgress >= 1.0 && tonearmProgress <= 0.02) {
          tonearmProgress = 0.0;
          if (_ejectAfterOpen && loadedAlbumId != null) {
            state = PsxCdState.ejecting;
            _closingAfterEject = false;
          } else if (pendingAlbumId != null) {
            discFlyProgress = 0.0;
            _closingAfterInsert = false;
            state = PsxCdState.insertingDisc;
          } else {
            state = PsxCdState.browsingShelf;
          }
        }

      case PsxCdState.ejecting:
        tonearmProgress = max(0.0, tonearmProgress - dt * 3.0);
        if (!_closingAfterEject) {
          discFlyProgress = max(0.0, discFlyProgress - dt * 2.1);
          discSpinRad += dt * 1.4;
          if (discFlyProgress <= 0.0) {
            loadedAlbumId = null;
            _ejectAfterOpen = false;
            if (pendingAlbumId != null) {
              _closingAfterInsert = false;
              state = PsxCdState.insertingDisc;
            } else {
              _closingAfterEject = true;
            }
          }
        } else {
          lidOpenProgress = max(0.0, lidOpenProgress - dt * 2.6);
          if (lidOpenProgress <= 0.0) {
            _closingAfterEject = false;
            openCaseAlbumId = null;
            state = _albums.isEmpty ? PsxCdState.idle : PsxCdState.browsingShelf;
          }
        }

      case PsxCdState.insertingDisc:
        if (!_closingAfterInsert) {
          discFlyProgress = min(1.0, discFlyProgress + dt * 1.9);
          discSpinRad += dt * 1.2;
          if (discFlyProgress >= 1.0) {
            loadedAlbumId = pendingAlbumId;
            inspectedAlbumId = null;
            _insertFromInspect = false;
            openCaseAlbumId = null;
            _closingAfterInsert = true;
          }
        } else {
          lidOpenProgress = max(0.0, lidOpenProgress - dt * 2.6);
          if (isVinylMode) {
            tonearmProgress = min(1.0, tonearmProgress + dt * 2.6);
          }
          discAngularVel = min(0.85, discAngularVel + dt * 2.2);
          discSpinRad += discAngularVel * dt;
          spindleSpinRad += discAngularVel * dt;
          final readyToPlay = isVinylMode
              ? (lidOpenProgress <= 0.0 && tonearmProgress >= 1.0)
              : (lidOpenProgress <= 0.0);
          if (readyToPlay) {
            _closingAfterInsert = false;
            final albumToPlay = pendingAlbum ?? loadedAlbum;
            pendingAlbumId = null;
            state = PsxCdState.playing;
            if (albumToPlay != null) {
              onStartAlbumPlayback?.call(albumToPlay);
            }
          }
        }

      case PsxCdState.playing:
        lidOpenProgress = max(0.0, lidOpenProgress - dt * 3.0);
        if (isVinylMode) {
          tonearmProgress = min(1.0, tonearmProgress + dt * 2.6);
        }
        discFlyProgress = 1.0;
        final double targetVel;
        if (seekBoostTimer > 0) {
          targetVel = 8.5 * seekBoostDirection;
        } else if (isAudioPlaying) {
          targetVel = 0.85;
        } else {
          targetVel = 0.0;
        }
        discAngularVel += (targetVel - discAngularVel) * min(1.0, dt * 6.5);
        discSpinRad = (discSpinRad + discAngularVel * dt) % (pi * 2.0);
        spindleSpinRad = (spindleSpinRad + discAngularVel * dt) % (pi * 2.0);
    }
  }

  /// Builds an immutable [PsxSceneSnapshot] for [PsxRenderer.renderScene].
  PsxSceneSnapshot buildSceneSnapshot({
    required bool isAudioPlaying,
    required int trackIndex,
    required int trackCount,
    required int positionMs,
    int durationMs = 0,
    required double audioEnergy,
  }) {
    final hdMode = isVinylMode;
    final isHoldingDisc =
        state == PsxCdState.inspectingDisc && inspectedAlbum != null;
    final discAlbum = isHoldingDisc
        ? inspectedAlbum
        : (state == PsxCdState.insertingDisc
            ? (pendingAlbum ?? loadedAlbum)
            : loadedAlbum);
    final PsxTexture? discTex = discAlbum == null
        ? null
        : textureLoader.getTexture(
            cacheKey: discAlbum.id,
            title: discAlbum.title,
            artist: discAlbum.artist,
            artworkSource: discAlbum.artworkSource,
            sampleTrackFilePath: discAlbum.sampleTrackFilePath,
            highPriority: true,
            hd: hdMode,
          );

    final discVisible = discAlbum != null &&
        (isHoldingDisc ||
            state == PsxCdState.playing ||
            state == PsxCdState.insertingDisc ||
            state == PsxCdState.ejecting ||
            (state == PsxCdState.openingLid && loadedAlbum != null) ||
            (state == PsxCdState.inspectingCase && loadedAlbum != null) ||
            (loadedAlbum != null && discFlyProgress > 0.02));

    final shelfAnchor = PsxRenderer.shelfOrigin + const Vec3(-0.08, 0.25, 0.58);
    final inspectAnchor = PsxRenderer.inspectDiscWorldPos;
    final spindleAnchor = PsxRenderer.spindleWorldPos;

    Vec3 discPos;
    double discTiltX;
    double discTiltZ;
    double discSpinOut;
    double discScale = 1.0;
    bool discSeatedOnSpindle = false;

    if (isHoldingDisc) {
      final pt = inspectPullProgress.clamp(0.0, 1.0);
      final smoothP = pt * pt * (3.0 - 2.0 * pt);
      discPos = Vec3.lerp(PsxRenderer.inspectCaseWorldPos, inspectAnchor, smoothP);
      discTiltX = inspectPitch;
      discTiltZ = inspectRoll;
      discSpinOut = inspectYaw;
      discScale = isVinylMode ? (0.62 + smoothP * 0.42) : (0.65 + smoothP * 0.55);
    } else if (state == PsxCdState.playing ||
        (loadedAlbum != null &&
            discFlyProgress >= 0.99 &&
            state != PsxCdState.ejecting &&
            state != PsxCdState.insertingDisc)) {
      discPos = spindleAnchor;
      discTiltX = PsxRenderer.playerTiltX;
      discTiltZ = 0.0;
      discSpinOut = discSpinRad;
      discSeatedOnSpindle = true;
    } else {
      final t = discFlyProgress.clamp(0.0, 1.0);
      final smoothT = t * t * (3.0 - 2.0 * t);
      final startAnchor = _insertFromInspect ? inspectAnchor : shelfAnchor;
      final arcApex = _insertFromInspect
          ? const Vec3(-0.75, 1.35, 1.35)
          : const Vec3(0.20, 1.45, 0.75);
      final omt = 1.0 - smoothT;
      discPos = startAnchor * (omt * omt) +
          arcApex * (2.0 * omt * smoothT) +
          spindleAnchor * (smoothT * smoothT);
      final startTiltX = _insertFromInspect ? inspectPitch : 1.15;
      final startTiltZ = _insertFromInspect ? inspectRoll : -0.45;
      discTiltX = startTiltX * omt + PsxRenderer.playerTiltX * smoothT;
      discTiltZ = startTiltZ * omt;
      discSpinOut = discSpinRad;
      discScale = _insertFromInspect ? (1.30 * omt + 1.0 * smoothT) : 1.0;
    }

    // Build visible Coverflow window of up to 5 front-facing cases/sleeves
    final shelfVisuals = <PsxShelfCaseVisual>[];
    PsxHeldCaseVisual? heldCaseVisual;

    if (_albums.isEmpty) {
      final demoTex = PsxTexture.procedural(
        title: isVinylMode ? 'EMPTY CRATE' : 'EMPTY SHELF',
        artist: 'SHIROKIY',
        size: 128,
      );
      shelfVisuals.add(
        PsxShelfCaseVisual(
          albumIndex: -1,
          slotOffset: 0.0,
          pullOut: 0.65,
          pivotRad: 0.14,
          caseOpenProgress: 0.0,
          selected: true,
          discInside: true,
          texture: demoTex,
          spineR: demoTex.accentR,
          spineG: demoTex.accentG,
          spineB: demoTex.accentB,
        ),
      );
    } else {
      // Center visible Coverflow window around live animated [shelfScrollPos]
      // so albums glide smoothly on/off the shelf without abrupt popping!
      final centerIdx = shelfScrollPos.round().clamp(0, _albums.length - 1);
      final start = max(0, centerIdx - 2);
      final end = min(_albums.length - 1, centerIdx + 2);
      for (var i = start; i <= end; i++) {
        final a = _albums[i];
        final tex = textureLoader.getTexture(
          cacheKey: a.id,
          title: a.title,
          artist: a.artist,
          artworkSource: a.artworkSource,
          sampleTrackFilePath: a.sampleTrackFilePath,
          highPriority: i == selectedIndex,
          hd: hdMode,
        );
        final backTex = textureLoader.getBackCoverTexture(
          cacheKey: a.id,
          title: a.title,
          artist: a.artist,
          trackTitles: a.tracks.map((tr) => tr.title).toList(),
          accentR: tex.accentR,
          accentG: tex.accentG,
          accentB: tex.accentB,
          isVinyl: isVinylMode,
          hd: hdMode,
        );
        final discStillInTray = loadedAlbumId != a.id &&
            inspectedAlbumId != a.id &&
            !(state == PsxCdState.insertingDisc && pendingAlbumId == a.id);

        if (state == PsxCdState.inspectingCase && openCaseAlbumId == a.id) {
          final ht = caseHoldProgress.clamp(0.0, 1.0);
          final smoothH = ht * ht * (3.0 - 2.0 * ht);
          heldCaseVisual = PsxHeldCaseVisual(
            albumIndex: i,
            position: Vec3.lerp(shelfAnchor, PsxRenderer.inspectCaseWorldPos, smoothH),
            yaw: caseYaw,
            pitch: casePitch,
            roll: caseRoll,
            scale: 0.96 + smoothH * 0.44,
            openProgress: _caseOpenProgress[a.id] ?? 0.0,
            discInside: discStillInTray,
            frontTexture: tex,
            backTexture: backTex,
            spineR: tex.accentR,
            spineG: tex.accentG,
            spineB: tex.accentB,
          );
        }

        // Continuous C1-smooth Coverflow pull-out & yaw directly from [slotOffset]
        // (eliminates discrete snapping and mid-slide collisions!)
        final off = i - shelfScrollPos;
        final focus = (1.0 - off.abs()).clamp(0.0, 1.0);
        final smoothPull = focus * focus * (3.0 - 2.0 * focus);
        final smoothPivot = 0.14 - atan(off * 2.2) * 0.36;

        shelfVisuals.add(
          PsxShelfCaseVisual(
            albumIndex: i,
            slotOffset: off,
            pullOut: smoothPull,
            pivotRad: smoothPivot,
            caseOpenProgress: _caseOpenProgress[a.id] ?? 0.0,
            selected: i == selectedIndex,
            discInside: discStillInTray,
            texture: tex,
            backTexture: backTex,
            spineR: tex.accentR,
            spineG: tex.accentG,
            spineB: tex.accentB,
          ),
        );
      }
    }

    // Mini LCD text (max ~11 chars per line at 4px/char on 48px LCD)
    final totalTr = max(trackCount, loadedAlbum?.tracks.length ?? 0);
    final curTr = totalTr > 0 ? (trackIndex + 1).clamp(1, totalTr) : 0;
    final trStr = curTr.toString().padLeft(2, '0');
    final totStr = totalTr.toString().padLeft(2, '0');
    final statusGlyph = switch (state) {
      PsxCdState.openingLid => 'OPEN',
      PsxCdState.insertingDisc => 'LOAD',
      PsxCdState.ejecting => 'EJCT',
      PsxCdState.playing => isAudioPlaying ? '>' : '|',
      _ => loadedAlbum != null ? (isAudioPlaying ? '>' : '|') : '--',
    };
    final prefix = isVinylMode ? 'LP' : 'CD';
    final lcdLine1 =
        (state == PsxCdState.openingLid ||
                state == PsxCdState.insertingDisc ||
                state == PsxCdState.ejecting)
            ? '$prefix $statusGlyph'
            : (isVinylMode ? '33RPM $trStr$statusGlyph' : 'T$trStr/$totStr $statusGlyph');

    final secTotal = max(0, positionMs ~/ 1000);
    final mm = (secTotal ~/ 60).toString().padLeft(2, '0');
    final ss = (secTotal % 60).toString().padLeft(2, '0');
    final lcdLine2 = '$mm:$ss';
    final trackProg =
        durationMs > 0 ? (positionMs / durationMs).clamp(0.0, 1.0) : 0.0;

    return PsxSceneSnapshot(
      deckMode: deckMode,
      lidOpenProgress: lidOpenProgress,
      tonearmProgress: tonearmProgress,
      trackProgress: trackProg,
      discVisible: discVisible,
      discPosition: discPos,
      discTiltX: discTiltX,
      discTiltZ: discTiltZ,
      discSpinRad: discSpinOut,
      discScale: discScale,
      discSeatedOnSpindle: discSeatedOnSpindle,
      isInspectingDisc: isHoldingDisc,
      heldCase: heldCaseVisual,
      spindleSpinRad: spindleSpinRad,
      discTexture: discTex,
      shelfCases: shelfVisuals,
      isPlaying: state == PsxCdState.playing && isAudioPlaying,
      isPaused: loadedAlbum != null && !isAudioPlaying,
      isSeeking: seekBoostTimer > 0,
      activeButton: activeButton,
      lcdLine1: lcdLine1,
      lcdLine2: lcdLine2,
      audioEnergy: audioEnergy,
      frameTick: frameTick,
    );
  }
}

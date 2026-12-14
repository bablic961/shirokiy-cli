import 'dart:async';
import 'dart:math';

import '../cli/player_controller.dart';
import '../core/models.dart';
import '../terminal/win_console.dart';
import '../terminal/win_tui_input.dart';
import 'shirokiy_tui.dart';
import 'studio_visualizer.dart';

/// Computes a fuzzy match score for [query] against [haystack], returning
/// `null` when [query] does not match. Supports multi-term space-separated
/// queries as well as Latin and Cyrillic text.
int? fuzzyMatchScore(String query, String haystack) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return 0;
  final text = haystack.toLowerCase();
  if (text.isEmpty) return null;

  final terms = q.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
  if (terms.length > 1) {
    var total = 0;
    for (final term in terms) {
      final score = _scoreSingleTerm(term, text);
      if (score == null) return null;
      total += score;
    }
    return total;
  }
  return _scoreSingleTerm(terms.first, text);
}

int? _scoreSingleTerm(String term, String text) {
  final exactIdx = text.indexOf(term);
  if (exactIdx >= 0) {
    final boundaryBonus =
        (exactIdx == 0 || _isWordBoundary(text.codeUnitAt(exactIdx - 1)))
            ? 220
            : 0;
    return 1000 + boundaryBonus - exactIdx * 3 - text.length;
  }

  var ti = 0;
  var score = 0;
  var consecutive = 0;
  var firstIdx = -1;

  for (var hi = 0; hi < text.length && ti < term.length; hi++) {
    if (text.codeUnitAt(hi) == term.codeUnitAt(ti)) {
      if (firstIdx < 0) firstIdx = hi;
      consecutive++;
      score += 18 + consecutive * 14;
      if (hi == 0 || _isWordBoundary(text.codeUnitAt(hi - 1))) {
        score += 36;
      }
      ti++;
    } else {
      consecutive = 0;
    }
  }

  if (ti < term.length) return null;
  return score - (firstIdx < 0 ? 0 : firstIdx * 2) - (text.length ~/ 3);
}

bool _isWordBoundary(int cu) =>
    cu == 0x20 || cu == 0x2F || cu == 0x3A || cu == 0x2D || cu == 0x5F;

/// Single executable action surfaced inside the `Ctrl+K` Command Palette.
class StudioAction {
  const StudioAction({
    required this.id,
    required this.category,
    required this.title,
    required this.keywords,
    required this.onRun,
    this.shortcut = '',
  });

  final String id;
  final String category;
  final String title;
  final String keywords;
  final String shortcut;
  final FutureOr<void> Function() onRun;

  String get searchText => '$category $title $keywords $shortcut $id';
}

enum QuickFinderKind { track, playlist, history, searchQuery }

/// Item indexed by the `Ctrl+F` Quick Fuzzy Track Finder.
class QuickFinderItem {
  const QuickFinderItem({
    required this.kind,
    required this.title,
    required this.subtitle,
    required this.searchText,
    this.track,
    this.playlist,
    this.searchQuery,
    this.badge = '',
  });

  final QuickFinderKind kind;
  final String title;
  final String subtitle;
  final String searchText;
  final Track? track;
  final Playlist? playlist;
  final String? searchQuery;
  final String badge;
}

/// Floating centered Liquid Glass overlay for `Ctrl+K` Studio Command Palette.
class CommandPaletteOverlay {
  bool isOpen = false;
  String query = '';
  int cursor = 0;
  int _scrollStart = 0;
  List<StudioAction> _allActions = const [];
  List<StudioAction> _filtered = const [];

  List<StudioAction> get filteredActions => _filtered;

  void open(List<StudioAction> actions) {
    isOpen = true;
    query = '';
    cursor = 0;
    _scrollStart = 0;
    _allActions = actions;
    _refilter();
  }

  void close() {
    isOpen = false;
    query = '';
    cursor = 0;
    _scrollStart = 0;
  }

  void _refilter() {
    final q = query.trim();
    if (q.isEmpty) {
      _filtered = List<StudioAction>.from(_allActions);
    } else {
      final scored = <({StudioAction action, int score})>[];
      for (final a in _allActions) {
        final s = fuzzyMatchScore(q, a.searchText);
        if (s != null) {
          scored.add((action: a, score: s));
        }
      }
      scored.sort((a, b) => b.score.compareTo(a.score));
      _filtered = [for (final e in scored) e.action];
    }
    if (_filtered.isEmpty) {
      cursor = 0;
      _scrollStart = 0;
    } else {
      cursor = cursor.clamp(0, _filtered.length - 1);
    }
  }

  /// Handles keyboard input inside the Command Palette.
  /// Returns the chosen [StudioAction] when `Enter` is pressed, or `null`.
  StudioAction? handleKey(TuiKeyEvent ev) {
    if (!isOpen) return null;
    if (ev.key == TuiKey.escape ||
        ev.key == TuiKey.ctrlK ||
        ev.key == TuiKey.ctrlP) {
      close();
      return null;
    }
    if (ev.key == TuiKey.enter) {
      if (_filtered.isEmpty) return null;
      final selected = _filtered[cursor.clamp(0, _filtered.length - 1)];
      close();
      return selected;
    }
    if (ev.key == TuiKey.up) {
      if (_filtered.isNotEmpty) {
        cursor = (cursor - 1 + _filtered.length) % _filtered.length;
      }
      return null;
    }
    if (ev.key == TuiKey.down) {
      if (_filtered.isNotEmpty) {
        cursor = (cursor + 1) % _filtered.length;
      }
      return null;
    }
    if (ev.key == TuiKey.pageUp) {
      if (_filtered.isNotEmpty) {
        cursor = (cursor - 6).clamp(0, _filtered.length - 1);
      }
      return null;
    }
    if (ev.key == TuiKey.pageDown) {
      if (_filtered.isNotEmpty) {
        cursor = (cursor + 6).clamp(0, _filtered.length - 1);
      }
      return null;
    }
    if (ev.key == TuiKey.home) {
      cursor = 0;
      return null;
    }
    if (ev.key == TuiKey.end) {
      if (_filtered.isNotEmpty) cursor = _filtered.length - 1;
      return null;
    }
    if (ev.key == TuiKey.backspace) {
      if (query.isNotEmpty) {
        query = query.substring(0, query.length - 1);
        cursor = 0;
        _refilter();
      }
      return null;
    }
    if (ev.key == TuiKey.char && ev.char != null && ev.char!.isNotEmpty) {
      query += ev.char!;
      cursor = 0;
      _refilter();
      return null;
    }
    return null;
  }

  /// Renders and composites the floating Command Palette over [bgLines].
  List<String> renderOverlay({
    required List<String> bgLines,
    required int totalW,
    required int totalH,
    required CliPalette pal,
    required CliDesignTheme theme,
  }) {
    if (!isOpen) return bgLines;

    final modalW = _modalWidth(totalW);
    final modalH = _modalHeight(totalH, preferred: 22);
    final innerW = max(12, modalW - 2);
    final listRows = max(1, modalH - (modalH >= 6 ? 5 : 3));

    if (_filtered.isEmpty) {
      _scrollStart = 0;
    } else {
      cursor = cursor.clamp(0, _filtered.length - 1);
      if (cursor < _scrollStart) {
        _scrollStart = cursor;
      } else if (cursor >= _scrollStart + listRows) {
        _scrollStart = cursor - listRows + 1;
      }
      _scrollStart = _scrollStart.clamp(0, max(0, _filtered.length - listRows));
    }

    final itemRows = <String>[];
    if (_filtered.isEmpty) {
      itemRows.add('  ${pal.muted('Нет совпадений для «$query»')}');
    } else {
      for (var i = 0; i < listRows; i++) {
        final idx = _scrollStart + i;
        if (idx >= _filtered.length) break;
        final a = _filtered[idx];
        final sel = idx == cursor;
        final sc = a.shortcut.isNotEmpty ? ' ${a.shortcut}' : '';
        final cat = '[${a.category}]';
        final maxTitle = max(8, innerW - cat.length - sc.length - 6);
        final title = CliConsole.truncate(a.title, maxTitle);
        if (sel) {
          final leftTxt = ' ▸ $cat $title';
          final gap = max(1, innerW - leftTxt.length - sc.length - 1);
          final full = '$leftTxt${' ' * gap}$sc ';
          itemRows.add(
            theme == CliDesignTheme.liquidGlass
                ? CliConsole.glassSurfaceRow(full, innerW, pal, highlighted: true)
                : CliConsole.bgRgb(
                    pal.pr,
                    pal.pg,
                    pal.pb,
                    CliConsole.fitVisible(full, innerW),
                    fr: 10,
                    fg: 14,
                    fb: 24,
                    isBold: true,
                  ),
          );
        } else {
          final leftTxt =
              '   ${pal.secondary(cat)} ${pal.bright(title)}';
          final leftVis = 3 + cat.length + 1 + title.length;
          final gap = max(1, innerW - leftVis - sc.length - 1);
          itemRows.add('$leftTxt${' ' * gap}${pal.dim(sc)} ');
        }
      }
    }

    final countBadge = '${_filtered.length}/${_allActions.length}';
    final boxLines = _buildGlassBox(
      title: '◈ COMMAND PALETTE [$countBadge]',
      query: query,
      placeholder: 'Введите команду, тему, EQ, вкладку...',
      itemRows: itemRows,
      footer: '↑/↓ навигация • Enter выполнить • Esc закрыть',
      modalW: modalW,
      modalH: modalH,
      pal: pal,
      theme: theme,
    );

    return overlayCenteredGlassBox(
      bgLines: bgLines,
      boxLines: boxLines,
      totalW: totalW,
      totalH: totalH,
    );
  }
}

enum QuickFinderDecisionKind { none, play, queueNext }

class QuickFinderDecision {
  const QuickFinderDecision(this.kind, [this.item]);
  final QuickFinderDecisionKind kind;
  final QuickFinderItem? item;
}

/// Floating centered Liquid Glass overlay for `Ctrl+F` Quick Fuzzy Track Finder.
class QuickTrackFinderOverlay {
  bool isOpen = false;
  String query = '';
  int cursor = 0;
  int _scrollStart = 0;
  List<QuickFinderItem> _allItems = const [];
  List<QuickFinderItem> _filtered = const [];

  List<QuickFinderItem> get filteredItems => _filtered;

  void open(List<QuickFinderItem> items) {
    isOpen = true;
    query = '';
    cursor = 0;
    _scrollStart = 0;
    _allItems = items;
    _refilter();
  }

  void close() {
    isOpen = false;
    query = '';
    cursor = 0;
    _scrollStart = 0;
  }

  void _refilter() {
    final q = query.trim();
    if (q.isEmpty) {
      _filtered = List<QuickFinderItem>.from(_allItems);
    } else {
      final scored = <({QuickFinderItem item, int score})>[];
      for (final item in _allItems) {
        final s = fuzzyMatchScore(q, item.searchText);
        if (s != null) {
          scored.add((item: item, score: s));
        }
      }
      scored.sort((a, b) => b.score.compareTo(a.score));
      _filtered = [for (final e in scored) e.item];
    }
    if (_filtered.isEmpty) {
      cursor = 0;
      _scrollStart = 0;
    } else {
      cursor = cursor.clamp(0, _filtered.length - 1);
    }
  }

  QuickFinderDecision handleKey(TuiKeyEvent ev) {
    if (!isOpen) return const QuickFinderDecision(QuickFinderDecisionKind.none);

    if (ev.key == TuiKey.escape || ev.key == TuiKey.ctrlF) {
      close();
      return const QuickFinderDecision(QuickFinderDecisionKind.none);
    }
    if (ev.key == TuiKey.enter) {
      if (_filtered.isEmpty) {
        return const QuickFinderDecision(QuickFinderDecisionKind.none);
      }
      final picked = _filtered[cursor.clamp(0, _filtered.length - 1)];
      close();
      return QuickFinderDecision(QuickFinderDecisionKind.play, picked);
    }
    if (ev.key == TuiKey.tab || (ev.key == TuiKey.char && ev.char == 'N')) {
      if (_filtered.isEmpty) {
        return const QuickFinderDecision(QuickFinderDecisionKind.none);
      }
      final picked = _filtered[cursor.clamp(0, _filtered.length - 1)];
      return QuickFinderDecision(QuickFinderDecisionKind.queueNext, picked);
    }
    if (ev.key == TuiKey.up) {
      if (_filtered.isNotEmpty) {
        cursor = (cursor - 1 + _filtered.length) % _filtered.length;
      }
      return const QuickFinderDecision(QuickFinderDecisionKind.none);
    }
    if (ev.key == TuiKey.down) {
      if (_filtered.isNotEmpty) {
        cursor = (cursor + 1) % _filtered.length;
      }
      return const QuickFinderDecision(QuickFinderDecisionKind.none);
    }
    if (ev.key == TuiKey.pageUp) {
      if (_filtered.isNotEmpty) {
        cursor = (cursor - 6).clamp(0, _filtered.length - 1);
      }
      return const QuickFinderDecision(QuickFinderDecisionKind.none);
    }
    if (ev.key == TuiKey.pageDown) {
      if (_filtered.isNotEmpty) {
        cursor = (cursor + 6).clamp(0, _filtered.length - 1);
      }
      return const QuickFinderDecision(QuickFinderDecisionKind.none);
    }
    if (ev.key == TuiKey.home) {
      cursor = 0;
      return const QuickFinderDecision(QuickFinderDecisionKind.none);
    }
    if (ev.key == TuiKey.end) {
      if (_filtered.isNotEmpty) cursor = _filtered.length - 1;
      return const QuickFinderDecision(QuickFinderDecisionKind.none);
    }
    if (ev.key == TuiKey.backspace) {
      if (query.isNotEmpty) {
        query = query.substring(0, query.length - 1);
        cursor = 0;
        _refilter();
      }
      return const QuickFinderDecision(QuickFinderDecisionKind.none);
    }
    if (ev.key == TuiKey.char && ev.char != null && ev.char!.isNotEmpty) {
      query += ev.char!;
      cursor = 0;
      _refilter();
      return const QuickFinderDecision(QuickFinderDecisionKind.none);
    }
    return const QuickFinderDecision(QuickFinderDecisionKind.none);
  }

  List<String> renderOverlay({
    required List<String> bgLines,
    required int totalW,
    required int totalH,
    required CliPalette pal,
    required CliDesignTheme theme,
  }) {
    if (!isOpen) return bgLines;

    final modalW = _modalWidth(totalW);
    final modalH = _modalHeight(totalH, preferred: 22);
    final innerW = max(12, modalW - 2);
    final listRows = max(1, modalH - (modalH >= 6 ? 5 : 3));

    if (_filtered.isEmpty) {
      _scrollStart = 0;
    } else {
      cursor = cursor.clamp(0, _filtered.length - 1);
      if (cursor < _scrollStart) {
        _scrollStart = cursor;
      } else if (cursor >= _scrollStart + listRows) {
        _scrollStart = cursor - listRows + 1;
      }
      _scrollStart = _scrollStart.clamp(0, max(0, _filtered.length - listRows));
    }

    final itemRows = <String>[];
    if (_filtered.isEmpty) {
      itemRows.add('  ${pal.muted('Ничего не найдено в медиатеке и истории')}');
    } else {
      for (var i = 0; i < listRows; i++) {
        final idx = _scrollStart + i;
        if (idx >= _filtered.length) break;
        final it = _filtered[idx];
        final sel = idx == cursor;
        final kindTag = switch (it.kind) {
          QuickFinderKind.track => '[Трек]',
          QuickFinderKind.playlist => '[Плейл]',
          QuickFinderKind.history => '[Недав]',
          QuickFinderKind.searchQuery => '[Поиск]',
        };
        final badge = it.badge.isNotEmpty ? ' ${it.badge}' : '';
        final maxMain = max(8, innerW - kindTag.length - badge.length - 6);
        final mainText = CliConsole.truncate(
          it.subtitle.isNotEmpty ? '${it.title} — ${it.subtitle}' : it.title,
          maxMain,
        );
        if (sel) {
          final leftTxt = ' ▸ $kindTag $mainText';
          final gap = max(1, innerW - leftTxt.length - badge.length - 1);
          final full = '$leftTxt${' ' * gap}$badge ';
          itemRows.add(
            theme == CliDesignTheme.liquidGlass
                ? CliConsole.glassSurfaceRow(full, innerW, pal, highlighted: true)
                : CliConsole.bgRgb(
                    pal.pr,
                    pal.pg,
                    pal.pb,
                    CliConsole.fitVisible(full, innerW),
                    fr: 10,
                    fg: 14,
                    fb: 24,
                    isBold: true,
                  ),
          );
        } else {
          final kindColored = switch (it.kind) {
            QuickFinderKind.track => pal.accent(kindTag),
            QuickFinderKind.playlist => pal.secondary(kindTag),
            QuickFinderKind.history => pal.primary(kindTag),
            QuickFinderKind.searchQuery => pal.warn(kindTag),
          };
          final leftTxt = '   $kindColored ${pal.bright(mainText)}';
          final leftVis = 3 + kindTag.length + 1 + mainText.length;
          final gap = max(1, innerW - leftVis - badge.length - 1);
          itemRows.add('$leftTxt${' ' * gap}${pal.muted(badge)} ');
        }
      }
    }

    final countBadge = '${_filtered.length}/${_allItems.length}';
    final boxLines = _buildGlassBox(
      title: '◈ QUICK TRACK FINDER [$countBadge]',
      query: query,
      placeholder: 'Поиск по трекам, плейлистам, истории...',
      itemRows: itemRows,
      footer: 'Enter Играть • N / Tab Следующим • Esc Закрыть',
      modalW: modalW,
      modalH: modalH,
      pal: pal,
      theme: theme,
    );

    return overlayCenteredGlassBox(
      bgLines: bgLines,
      boxLines: boxLines,
      totalW: totalW,
      totalH: totalH,
    );
  }
}

/// Builds the 50+ Studio 4.0 actions indexed by the `Ctrl+K` Command Palette.
List<StudioAction> buildStudioCommandActions({
  required PlayerController controller,
  required void Function(StudioTab tab) switchTab,
  required void Function(StudioStageView view) setStageView,
  required void Function(VisualizerMode mode) setVisualizerMode,
  required void Function() cycleCoverStyle,
  required void Function() cycleCoverFx,
  required void Function() nextCompanionPane,
  required void Function() toggleQueueFocus,
  required void Function() openSettings,
  required void Function() openHelp,
  required void Function() openQuickFinder,
  required void Function() openSearchPrompt,
  required void Function() saveQueueAsPlaylistPrompt,
  required Future<void> Function() toggleDiscordWindow,
  required Future<void> Function() scanLocalMusic,
  required Future<void> Function() refreshWave,
  required void Function() dedupLibrary,
  required void Function() cleanUnusedStorage,
  required void Function() cycleProfile,
  required void Function(String toast) setToast,
  required void Function() requestQuit,
  void Function()? togglePsxCdMode,
  void Function()? openPsxVinylMode,
}) {
  final actions = <StudioAction>[
    // Themes (5)
    for (final th in CliDesignTheme.values)
      StudioAction(
        id: 'theme.${th.storageValue}',
        category: 'Тема',
        title: 'Тема: ${th.label}',
        keywords: 'theme style skin ${th.name} ${th.storageValue} ${th.label}',
        shortcut: 'T',
        onRun: () {
          controller.setTheme(th);
          setToast('Тема: ${th.label}');
        },
      ),

    // Quality modes (4)
    for (final q in AudioQualityMode.values)
      StudioAction(
        id: 'quality.${q.storageValue}',
        category: 'Звук',
        title: 'Качество: ${q.label}',
        keywords: 'quality audio bitrate ${q.name} ${q.shortBadge} ${q.label}',
        shortcut: 'm',
        onRun: () {
          controller.setQualityMode(q);
          setToast('Качество: ${q.label}');
        },
      ),

    // Visualizers (8)
    for (final v in VisualizerMode.values)
      StudioAction(
        id: 'viz.${v.name}',
        category: 'Визуал',
        title: 'Визуализатор: ${v.label}',
        keywords: 'visualizer spectrum analyzer ${v.name} ${v.label}',
        shortcut: 'v',
        onRun: () {
          setVisualizerMode(v);
          setToast('Визуализатор: ${v.label}');
        },
      ),

    // Stage views (5) + isolated 3D PSX CD Player & Vinyl Turntable modes
    if (togglePsxCdMode != null)
      StudioAction(
        id: 'mode.psx_cd',
        category: 'Сцена',
        title: '3D PSX CD-плеер и полка с альбомами (PS1)',
        keywords: 'psx ps1 3d cd player discman shelf полка диск',
        shortcut: 'F5',
        onRun: () {
          togglePsxCdMode();
          setToast('Переключение режима 3D PSX CD-плеера');
        },
      ),
    if (openPsxVinylMode != null)
      StudioAction(
        id: 'mode.psx_vinyl',
        category: 'Сцена',
        title: '3D Виниловый проигрыватель и ящик с пластинками (SL-1200X)',
        keywords: 'vinyl lp turntable record player винил пластинка вертушка проигрыватель 3d psx',
        shortcut: 'F6',
        onRun: () {
          openPsxVinylMode();
          setToast('Переключение режима 3D винилового проигрывателя');
        },
      ),
    for (final sv in StudioStageView.values)
      StudioAction(
        id: 'stage.${sv.name}',
        category: 'Сцена',
        title: 'Вид сцены: ${sv.label}',
        keywords: 'stage layout view ${sv.name} ${sv.label}',
        shortcut: 's',
        onRun: () {
          setStageView(sv);
          setToast('Вид сцены: ${sv.label}');
        },
      ),

    // Tabs (8)
    for (final tab in StudioTab.values)
      StudioAction(
        id: 'tab.${tab.name}',
        category: 'Вкладка',
        title: 'Перейти: ${tab.shortLabel}',
        keywords: 'tab jump navigate ${tab.name} ${tab.shortLabel}',
        shortcut: '${tab.index + 1}',
        onRun: () {
          switchTab(tab);
          setToast('Вкладка: ${tab.shortLabel}');
        },
      ),

    // Sleep timer presets (6)
    StudioAction(
      id: 'sleep.off',
      category: 'Сон',
      title: 'Таймер сна: Выключить',
      keywords: 'sleep timer off cancel stop',
      onRun: () {
        controller.setSleepMinutes(0);
        setToast('Таймер сна выключен');
      },
    ),
    for (final mins in [15, 30, 45, 60])
      StudioAction(
        id: 'sleep.$mins',
        category: 'Сон',
        title: 'Таймер сна: $mins минут',
        keywords: 'sleep timer $mins min minutes',
        onRun: () {
          controller.setSleepMinutes(mins);
          setToast('Таймер сна: $mins мин.');
        },
      ),
    StudioAction(
      id: 'sleep.cycle',
      category: 'Сон',
      title: 'Таймер сна: Переключить режим',
      keywords: 'sleep timer cycle end of track',
      onRun: () {
        controller.cycleSleepTimer();
        final rem = controller.sleepRemaining;
        setToast(
          controller.sleepEndOfTrack
              ? 'Таймер сна: в конце трека'
              : (rem != null
                  ? 'Таймер сна: ${max(1, (rem.inSeconds / 60).ceil())} мин.'
                  : 'Таймер сна: Выкл'),
        );
      },
    ),

    // Playback & Audio DSP (12)
    StudioAction(
      id: 'play.toggle',
      category: 'Плеер',
      title: 'Воспроизведение / Пауза',
      keywords: 'play pause toggle resume',
      shortcut: 'Space',
      onRun: () {
        controller.togglePlayPause();
        setToast(controller.isPlaying ? '▶ Воспроизведение' : '⏸ Пауза');
      },
    ),
    StudioAction(
      id: 'play.next',
      category: 'Плеер',
      title: 'Следующий трек',
      keywords: 'next track skip forward',
      shortcut: 'n',
      onRun: () async {
        await controller.next();
      },
    ),
    StudioAction(
      id: 'play.prev',
      category: 'Плеер',
      title: 'Предыдущий трек',
      keywords: 'previous prev track back',
      shortcut: 'b',
      onRun: () async {
        await controller.previous();
      },
    ),
    StudioAction(
      id: 'audio.mute',
      category: 'Звук',
      title: 'Вкл / Выкл звук (Mute)',
      keywords: 'mute unmute silence volume sound',
      onRun: () {
        controller.toggleMute();
        setToast(controller.isMuted ? 'Звук выключен (MUTE)' : 'Звук включён');
      },
    ),
    StudioAction(
      id: 'play.shuffle',
      category: 'Плеер',
      title: 'Перемешивание (Shuffle)',
      keywords: 'shuffle random order queue',
      shortcut: 'z',
      onRun: () {
        controller.toggleShuffle();
        setToast(
          controller.shuffle ? 'Перемешивание: ВКЛ' : 'Перемешивание: ВЫКЛ',
        );
      },
    ),
    StudioAction(
      id: 'play.repeat',
      category: 'Плеер',
      title: 'Режим повтора (Выкл / Очередь / Трек)',
      keywords: 'repeat loop mode off all one',
      shortcut: 'r',
      onRun: () {
        controller.repeatMode = switch (controller.repeatMode) {
          RepeatMode.off => RepeatMode.all,
          RepeatMode.all => RepeatMode.one,
          RepeatMode.one => RepeatMode.off,
        };
        setToast('Повтор: ${controller.repeatMode.label}');
      },
    ),
    StudioAction(
      id: 'audio.eq_toggle',
      category: 'EQ',
      title: 'Эквалайзер: Вкл / Выкл',
      keywords: 'equalizer eq toggle dsp',
      shortcut: 'e',
      onRun: () {
        controller.applyEqualizer(enabled: !controller.eqEnabled);
        setToast('Эквалайзер: ${controller.eqEnabled ? "ВКЛ" : "ВЫКЛ"}');
      },
    ),
    StudioAction(
      id: 'audio.normalize',
      category: 'EQ',
      title: 'Динамическая нормализация громкости',
      keywords: 'normalize loudness replaygain dynaudnorm',
      shortcut: 'N',
      onRun: () {
        controller.applyEqualizer(normalize: !controller.normalizeLoudness);
        setToast(
          'Нормализация: ${controller.normalizeLoudness ? "ВКЛ" : "ВЫКЛ"}',
        );
      },
    ),
    StudioAction(
      id: 'audio.trim',
      category: 'EQ',
      title: 'Обрезка тишины в треках',
      keywords: 'trim silence remover',
      shortcut: 'Z',
      onRun: () {
        controller.applyEqualizer(trim: !controller.trimSilence);
        setToast('Обрезка тишины: ${controller.trimSilence ? "ВКЛ" : "ВЫКЛ"}');
      },
    ),
    StudioAction(
      id: 'audio.wasapi',
      category: 'Звук',
      title: 'WASAPI Exclusive (Bit-Perfect)',
      keywords: 'wasapi exclusive bit-perfect dac',
      onRun: () {
        controller.setWasapiExclusive(!controller.wasapiExclusive);
        setToast(
          'WASAPI Exclusive: ${controller.wasapiExclusive ? "ВКЛ" : "ВЫКЛ"}',
        );
      },
    ),
    StudioAction(
      id: 'audio.export_np',
      category: 'Студия',
      title: 'Экспорт Now Playing (OBS / Discord)',
      keywords: 'export now playing obs discord json txt',
      onRun: () {
        controller.setExportNowPlaying(!controller.exportNowPlaying);
        setToast(
          'Экспорт Now Playing: ${controller.exportNowPlaying ? "ВКЛ" : "ВЫКЛ"}',
        );
      },
    ),
    StudioAction(
      id: 'audio.media_keys',
      category: 'Студия',
      title: 'Глобальные медиа-клавиши Windows',
      keywords: 'global media keys windows hotkey',
      onRun: () {
        controller.setGlobalMediaKeys(!controller.globalMediaKeys);
        setToast(
          'Медиа-клавиши: ${controller.globalMediaKeys ? "ВКЛ" : "ВЫКЛ"}',
        );
      },
    ),

    // Queue, Library, Lyrics & Studio Tools (18+)
    StudioAction(
      id: 'ui.quick_finder',
      category: 'Поиск',
      title: 'Быстрый поиск треков и плейлистов',
      keywords: 'quick finder search local track playlist history',
      shortcut: 'Ctrl+F',
      onRun: openQuickFinder,
    ),
    StudioAction(
      id: 'ui.online_search',
      category: 'Поиск',
      title: 'Поиск музыки онлайн',
      keywords: 'online search yandex vk youtube soundcloud',
      shortcut: '/',
      onRun: openSearchPrompt,
    ),
    StudioAction(
      id: 'ui.settings',
      category: 'Студия',
      title: 'Настройки Studio 4.0',
      keywords: 'settings preferences config options',
      shortcut: 'o',
      onRun: openSettings,
    ),
    StudioAction(
      id: 'ui.help',
      category: 'Студия',
      title: 'Справка и горячие клавиши',
      keywords: 'help hotkeys shortcuts guide',
      shortcut: '?',
      onRun: openHelp,
    ),
    StudioAction(
      id: 'ui.queue_focus',
      category: 'Очередь',
      title: 'Фокус на менеджер очереди',
      keywords: 'queue focus manager reorder remove',
      shortcut: 'q',
      onRun: toggleQueueFocus,
    ),
    StudioAction(
      id: 'ui.companion_next',
      category: 'Студия',
      title: 'Переключить правую панель (Текст/Очередь/Загрузки)',
      keywords: 'companion pane lyrics queue downloads',
      shortcut: 'Tab',
      onRun: nextCompanionPane,
    ),
    StudioAction(
      id: 'queue.save',
      category: 'Очередь',
      title: 'Сохранить очередь как плейлист',
      keywords: 'save queue playlist export',
      shortcut: 'S',
      onRun: saveQueueAsPlaylistPrompt,
    ),
    StudioAction(
      id: 'queue.clear_keep',
      category: 'Очередь',
      title: 'Очистить очередь (оставить текущий)',
      keywords: 'clear queue keep current',
      shortcut: 'C',
      onRun: () {
        controller.clearQueue(keepCurrent: true);
        setToast('Очередь очищена (текущий трек сохранён)');
      },
    ),
    StudioAction(
      id: 'queue.clear_all',
      category: 'Очередь',
      title: 'Очистить всю очередь и остановить',
      keywords: 'clear all queue stop reset',
      onRun: () {
        controller.clearQueue(keepCurrent: false);
        setToast('Вся очередь очищена');
      },
    ),
    StudioAction(
      id: 'lib.scan',
      category: 'Медиа',
      title: 'Сканировать локальную музыку на ПК',
      keywords: 'scan local pc folder music import',
      shortcut: 'L',
      onRun: scanLocalMusic,
    ),
    StudioAction(
      id: 'lib.dedup',
      category: 'Медиа',
      title: 'Удалить дубликаты треков в медиатеке',
      keywords: 'dedup deduplicate remove duplicate tracks library',
      onRun: dedupLibrary,
    ),
    StudioAction(
      id: 'lib.clean_storage',
      category: 'Медиа',
      title: 'Очистить неиспользуемые обложки и битые записи',
      keywords: 'clean storage artwork missing tracks',
      onRun: cleanUnusedStorage,
    ),
    StudioAction(
      id: 'lyrics.earlier',
      category: 'Текст',
      title: 'Синхр. текста: раньше (-250 мс)',
      keywords: 'lyrics offset sync earlier minus',
      shortcut: '[',
      onRun: () {
        controller.adjustLyricsOffset(-250);
        setToast('Сдвиг текста: ${controller.lyricsOffsetMs} мс');
      },
    ),
    StudioAction(
      id: 'lyrics.later',
      category: 'Текст',
      title: 'Синхр. текста: позже (+250 мс)',
      keywords: 'lyrics offset sync later plus',
      shortcut: ']',
      onRun: () {
        controller.adjustLyricsOffset(250);
        setToast('Сдвиг текста: +${controller.lyricsOffsetMs} мс');
      },
    ),
    StudioAction(
      id: 'lyrics.reset',
      category: 'Текст',
      title: 'Синхр. текста: сброс (0 мс)',
      keywords: 'lyrics offset reset zero',
      shortcut: '\\',
      onRun: () {
        controller.resetLyricsOffset();
        setToast('Сдвиг текста сброшен (0 мс)');
      },
    ),
    StudioAction(
      id: 'wave.refresh',
      category: 'Волна',
      title: 'Обновить «Мою волну»',
      keywords: 'wave refresh generate mix',
      shortcut: 'g',
      onRun: refreshWave,
    ),
    StudioAction(
      id: 'ui.discord',
      category: 'Студия',
      title: 'Окно «Shirokiy Terminal» (Discord)',
      keywords: 'discord stream window hwnd',
      shortcut: 'w',
      onRun: toggleDiscordWindow,
    ),
    StudioAction(
      id: 'cover.style',
      category: 'Визуал',
      title: 'Сменить графику обложки (Sixel/Kitty/Pixel/ASCII)',
      keywords: 'cover style sixel kitty pixel braille ascii',
      shortcut: 'G',
      onRun: cycleCoverStyle,
    ),
    StudioAction(
      id: 'cover.fx',
      category: 'Визуал',
      title: 'Сменить эффект обложки (3D/Halo/Holo/Prism)',
      keywords: 'cover fx effect 3d halo holo prism',
      shortcut: 'E',
      onRun: cycleCoverFx,
    ),
    StudioAction(
      id: 'profile.cycle',
      category: 'Студия',
      title: 'Сменить профиль БД (Standard/Personal/CLI)',
      keywords: 'profile database switch standard personal cli',
      shortcut: 'P',
      onRun: cycleProfile,
    ),
    StudioAction(
      id: 'app.quit',
      category: 'Студия',
      title: 'Выход из Shirokiy Studio',
      keywords: 'quit exit close studio',
      shortcut: 'Q',
      onRun: requestQuit,
    ),
  ];

  return actions;
}

int _modalWidth(int totalW) {
  final target = (totalW * 0.72).round();
  final maxW = max(12, totalW - 2);
  final minW = min(maxW, 34);
  return target.clamp(minW, min(maxW, 84));
}

int _modalHeight(int totalH, {required int preferred}) {
  if (totalH <= 5) return totalH;
  if (totalH <= 12) return max(5, totalH - 2);
  return min(totalH - 4, preferred);
}

(int, int, int) _glassFillRgb(CliPalette pal, CliDesignTheme theme) {
  return switch (theme) {
    CliDesignTheme.liquidGlass => (14, 20, 32),
    CliDesignTheme.synthwave => (22, 10, 34),
    CliDesignTheme.oledMidnight => (5, 7, 12),
    CliDesignTheme.amberHifi => (24, 16, 10),
    CliDesignTheme.chameleon => (
        (pal.pr * 0.10).round().clamp(8, 28),
        (pal.pg * 0.10).round().clamp(8, 28),
        (pal.pb * 0.10).round().clamp(12, 34),
      ),
  };
}

String _paintGlassBackdrop(String ansiContent, int bgR, int bgG, int bgB) {
  if (!CliConsole.ansi) return ansiContent;
  final bgSeq = '\x1B[48;2;$bgR;$bgG;${bgB}m';
  final rebased = ansiContent
      .replaceAll('\x1B[0m', '\x1B[0m$bgSeq')
      .replaceAll('\x1B[m', '\x1B[m$bgSeq')
      .replaceAll('\x1B[0;', '\x1B[0;48;2;$bgR;$bgG;${bgB};');
  return '$bgSeq$rebased\x1B[0m';
}

List<String> _buildGlassBox({
  required String title,
  required String query,
  required String placeholder,
  required List<String> itemRows,
  required String footer,
  required int modalW,
  required int modalH,
  required CliPalette pal,
  required CliDesignTheme theme,
}) {
  final innerW = max(10, modalW - 2);
  final (bgR, bgG, bgB) = _glassFillRgb(pal, theme);
  final isGlass = theme == CliDesignTheme.liquidGlass;

  if (isGlass) {
    String edgeLeft(String s, {bool meniscus = false}) => meniscus
        ? CliConsole.bgRgb(20, 30, 48, s, fr: 204, fg: 236, fb: 255)
        : CliConsole.bgRgb(bgR, bgG, bgB, s, fr: 168, fg: 218, fb: 248);
    String edgeRight(String s, {bool meniscus = false}) => meniscus
        ? CliConsole.bgRgb(20, 30, 48, s, fr: 146, fg: 186, fb: 232)
        : CliConsole.bgRgb(bgR, bgG, bgB, s, fr: 124, fg: 158, fb: 208);

    final out = <String>[
      _paintGlassBackdrop(
        CliConsole.glassBorderTop(modalW, pal, title: title),
        bgR,
        bgG,
        bgB,
      ),
    ];

    final qVis = query.isEmpty
        ? '${pal.accent('⌕ > ')}${pal.bright('█')}${pal.dim(CliConsole.truncate(placeholder, max(4, innerW - 7)))}'
        : '${pal.accent('⌕ > ')}${pal.bright('${CliConsole.truncate(query, max(4, innerW - 6))}█', bold: true)}';
    final inputSurface =
        CliConsole.glassSurfaceRow(' $qVis', innerW, pal, topMeniscus: true);
    out.add(
      '${edgeLeft('│', meniscus: true)}$inputSurface${edgeRight('│', meniscus: true)}',
    );

    final hasChromeExtras = modalH >= 6;
    if (hasChromeExtras) {
      out.add(
        _paintGlassBackdrop(
          '${CliConsole.rgb(168, 218, 248, '├')}${CliConsole.rgb(88, 122, 164, '─' * innerW)}${CliConsole.rgb(124, 158, 208, '┤')}',
          bgR,
          bgG,
          bgB,
        ),
      );
    }

    final reservedRows = hasChromeExtras ? 5 : 3;
    final bodyRows = max(1, modalH - reservedRows);
    for (var i = 0; i < bodyRows; i++) {
      final rawRow = i < itemRows.length ? itemRows[i] : '';
      final isPreHighlighted = rawRow.contains('\x1B[48;2;34;52;78m') &&
          CliConsole.visibleLength(rawRow) == innerW;
      final rowSurface = isPreHighlighted
          ? rawRow
          : CliConsole.glassSurfaceRow(rawRow, innerW, pal);
      out.add('${edgeLeft('│')}$rowSurface${edgeRight('│')}');
    }

    if (hasChromeExtras) {
      final footSurface = CliConsole.glassSurfaceRow(
        ' ${pal.muted(CliConsole.truncate(footer, max(4, innerW - 2)))}',
        innerW,
        pal,
      );
      out.add('${edgeLeft('│')}$footSurface${edgeRight('│')}');
    }

    out.add(
      _paintGlassBackdrop(
        CliConsole.glassBorderBottom(modalW, pal),
        bgR,
        bgG,
        bgB,
      ),
    );

    while (out.length < modalH) {
      out.add(
        '${edgeLeft('│')}${CliConsole.glassSurfaceRow('', innerW, pal)}${edgeRight('│')}',
      );
    }
    return out.take(modalH).toList();
  }

  String bdr(String s) => pal.primary(s, bold: true);
  String bdrSoft(String s) => pal.border(s);

  final out = <String>[];

  // Top specular rim
  final cleanTitle = CliConsole.truncate(' $title ', max(4, innerW - 2));
  final dashCount = max(0, innerW - cleanTitle.length - 1);
  final topInner = CliConsole.fitVisible(
    '${bdr('─')}${pal.bright(cleanTitle, bold: true)}${bdrSoft('─' * dashCount)}',
    innerW,
  );
  out.add(
    _paintGlassBackdrop(
      '${bdr('╭')}$topInner${bdrSoft('╮')}',
      bgR,
      bgG,
      bgB,
    ),
  );

  // Search prompt row
  final qVis = query.isEmpty
      ? '${pal.accent('⌕ > ')}${pal.bright('█')}${pal.dim(CliConsole.truncate(placeholder, max(4, innerW - 7)))}'
      : '${pal.accent('⌕ > ')}${pal.bright('${CliConsole.truncate(query, max(4, innerW - 6))}█', bold: true)}';
  final inputInner = CliConsole.fitVisible(' $qVis', innerW);
  out.add(
    _paintGlassBackdrop(
      '${bdr('│')}$inputInner${bdrSoft('│')}',
      bgR,
      bgG,
      bgB,
    ),
  );

  // Optional divider + footer if tall enough
  final hasChromeExtras = modalH >= 6;
  if (hasChromeExtras) {
    out.add(
      _paintGlassBackdrop(
        '${bdr('├')}${bdrSoft('─' * innerW)}${bdrSoft('┤')}',
        bgR,
        bgG,
        bgB,
      ),
    );
  }

  final reservedRows = hasChromeExtras ? 5 : 3;
  final bodyRows = max(1, modalH - reservedRows);
  for (var i = 0; i < bodyRows; i++) {
    final rowContent = i < itemRows.length ? itemRows[i] : '';
    final rowInner = CliConsole.fitVisible(rowContent, innerW);
    out.add(
      _paintGlassBackdrop(
        '${bdr('│')}$rowInner${bdrSoft('│')}',
        bgR,
        bgG,
        bgB,
      ),
    );
  }

  if (hasChromeExtras) {
    final footInner = CliConsole.fitVisible(
      ' ${pal.dim(CliConsole.truncate(footer, max(4, innerW - 2)))}',
      innerW,
    );
    out.add(
      _paintGlassBackdrop(
        '${bdrSoft('│')}$footInner${bdrSoft('│')}',
        bgR,
        bgG,
        bgB,
      ),
    );
  }

  // Bottom border
  final botInner = CliConsole.fitVisible(bdrSoft('─' * innerW), innerW);
  out.add(
    _paintGlassBackdrop(
      '${bdrSoft('╰')}$botInner${bdrSoft('╯')}',
      bgR,
      bgG,
      bgB,
    ),
  );

  while (out.length < modalH) {
    out.add(
      _paintGlassBackdrop(
        '${bdrSoft('│')}${' ' * innerW}${bdrSoft('│')}',
        bgR,
        bgG,
        bgB,
      ),
    );
  }
  return out.take(modalH).toList();
}

/// Composites a centered [boxLines] modal onto [bgLines] while preserving
/// exact visible terminal line widths (`totalW`) and line counts (`totalH`).
List<String> overlayCenteredGlassBox({
  required List<String> bgLines,
  required List<String> boxLines,
  required int totalW,
  required int totalH,
}) {
  if (boxLines.isEmpty || bgLines.isEmpty) return bgLines;
  final modalW = CliConsole.visibleLength(boxLines.first).clamp(1, totalW);
  final modalH = boxLines.length.clamp(1, totalH);
  final leftCol = max(0, (totalW - modalW) ~/ 2);
  final topRow = max(0, (totalH - modalH) ~/ 2);

  final out = List<String>.from(bgLines);
  for (var r = 0; r < modalH; r++) {
    final targetRow = topRow + r;
    if (targetRow >= out.length) break;
    final bg = CliConsole.fitVisible(out[targetRow], totalW);
    final modalCell = CliConsole.fitVisible(boxLines[r], modalW);
    final prefix = _sliceVisiblePrefix(bg, leftCol);
    final suffix = _sliceVisibleSuffix(bg, leftCol + modalW);
    out[targetRow] = CliConsole.fitVisible('$prefix$modalCell$suffix', totalW);
  }
  return out;
}

final RegExp _csiPattern = RegExp(r'\x1B\[[0-9;?]*[A-Za-z]');

String _sliceVisiblePrefix(String line, int count) {
  if (count <= 0) return '';
  final buf = StringBuffer();
  var vis = 0;
  var i = 0;
  while (i < line.length && vis < count) {
    final m = _csiPattern.matchAsPrefix(line, i);
    if (m != null) {
      buf.write(m.group(0));
      i = m.end;
      continue;
    }
    buf.write(line[i]);
    vis++;
    i++;
  }
  while (vis < count) {
    buf.write(' ');
    vis++;
  }
  if (CliConsole.ansi) buf.write('\x1B[0m');
  return buf.toString();
}

String _sliceVisibleSuffix(String line, int startVis) {
  if (startVis <= 0) return line;
  var vis = 0;
  var i = 0;
  String? activeSgr;
  while (i < line.length && vis < startVis) {
    final m = _csiPattern.matchAsPrefix(line, i);
    if (m != null) {
      final seq = m.group(0)!;
      if (seq.endsWith('m')) {
        activeSgr = (seq == '\x1B[0m' || seq == '\x1B[m') ? null : seq;
      }
      i = m.end;
      continue;
    }
    vis++;
    i++;
  }
  if (i >= line.length) return '';
  final tail = line.substring(i);
  if (CliConsole.ansi && activeSgr != null) {
    return '$activeSgr$tail';
  }
  return tail;
}

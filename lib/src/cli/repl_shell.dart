import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../audio/equalizer_presets.dart';
import '../audio/mpv_ffi_engine.dart';
import '../core/binary_locator.dart';
import '../core/models.dart';
import '../services/doctor_service.dart';
import '../terminal/win_console.dart';
import '../terminal/win_tui_input.dart';
import 'player_controller.dart';

enum _ActiveListContext {
  none,
  remoteTracks,
  localTracks,
  artists,
  albums,
  remotePlaylists,
  localPlaylists,
  queue,
}

/// Claude Code / Antigravity CLI style interactive shell + one-shot command
/// dispatcher for Shirokiy Player.
class ReplShell {
  ReplShell(this.controller, {this.jsonOutput = false});

  static const String cliVersion = '2.0.0';

  final PlayerController controller;
  final bool jsonOutput;
  _ActiveListContext _ctx = _ActiveListContext.none;
  bool _running = false;

  CliPalette get pal => CliConsole.paletteFor(controller.designTheme);

  bool _isJsonMode(List<String> args) =>
      jsonOutput || args.any((a) => a == '--json');

  List<String> _stripJsonFlag(List<String> args) =>
      args.where((a) => a != '--json').toList();

  static List<String> tokenizeCommand(String line) {
    final tokens = <String>[];
    final buf = StringBuffer();
    String? quote;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (quote != null) {
        if (ch == quote) {
          quote = null;
        } else {
          buf.write(ch);
        }
      } else if (ch == '"' || ch == "'") {
        quote = ch;
      } else if (ch == ' ' || ch == '\t') {
        if (buf.isNotEmpty) {
          tokens.add(buf.toString());
          buf.clear();
        }
      } else {
        buf.write(ch);
      }
    }
    if (buf.isNotEmpty) tokens.add(buf.toString());
    return tokens;
  }

  Future<void> runRepl() async {
    _running = true;
    controller.onEvent = (msg) {
      stdout.writeln('\n${pal.warn('⚡ $msg')}');
      _writePrompt();
    };

    CliConsole.clearScreen();
    _printBanner();
    _printNowPlayingBar();

    while (_running) {
      _writePrompt();
      final line = stdin.readLineSync(encoding: utf8);
      if (line == null) break;
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        _printNowPlayingBar();
        continue;
      }
      await executeLine(trimmed);
    }
  }

  void _writePrompt() {
    final badge = CliConsole.qualityBadge(controller.qualityMode, pal);
    final prof = pal.muted(controller.profile.label);
    stdout.write('${pal.primary('shirokiy', bold: true)} $badge ${pal.dim('[')}$prof${pal.dim(']')} ${pal.secondary('❯', bold: true)} ');
  }

  Future<void> executeLine(String rawLine) async {
    try {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) return;

      // Contextual shortcuts: just a number (`3`), or `p 3`, `d 3`, `q 3`, `n 3`, `f 3`
      final tokens = tokenizeCommand(trimmed);
      final firstRaw = tokens.first;
      final cmd = (firstRaw.startsWith('/') ? firstRaw.substring(1) : firstRaw)
          .toLowerCase();
      final rest = tokens.length > 1 ? tokens.sublist(1) : const <String>[];

      if (int.tryParse(cmd) != null && rest.isEmpty) {
        await _openContextualIndex(int.parse(cmd));
        return;
      }

      if ((cmd == 'p' || cmd == 'play') &&
          rest.length == 1 &&
          int.tryParse(rest.first) != null) {
        await _openContextualIndex(int.parse(rest.first), forcePlay: true);
        return;
      }
      if ((cmd == 'd' || cmd == 'dl' || cmd == 'download') &&
          rest.length == 1 &&
          int.tryParse(rest.first) != null) {
        await _downloadContextualIndex(int.parse(rest.first));
        return;
      }
      if ((cmd == 'q' || cmd == 'enqueue') &&
          rest.length == 1 &&
          int.tryParse(rest.first) != null) {
        await _enqueueContextualIndex(int.parse(rest.first), nextUp: false);
        return;
      }
      if ((cmd == 'n' || cmd == 'next-up') &&
          rest.length == 1 &&
          int.tryParse(rest.first) != null) {
        await _enqueueContextualIndex(int.parse(rest.first), nextUp: true);
        return;
      }
      if ((cmd == 'f' || cmd == 'fav') &&
          rest.length == 1 &&
          int.tryParse(rest.first) != null) {
        _toggleFavContextualIndex(int.parse(rest.first));
        return;
      }

      switch (cmd) {
        case 'help' || 'h' || '?':
          _printHelp(rest.isNotEmpty ? rest.first : null);
        case 'clear' || 'cls':
          CliConsole.clearScreen();
          _printBanner();
        case 'quit' || 'exit' || 'bye':
          _running = false;
          stdout.writeln(pal.muted('До встречи!'));
        case 'status' || 'np' || 'now':
          _cmdStatus(rest);
        case 'play' || 'p':
          await _cmdPlay(rest);
        case 'pause':
          controller.pause();
          stdout.writeln(pal.warn('⏸ Пауза.'));
          _printNowPlayingBar();
        case 'resume' || 'r':
          await _cmdResume(rest);
        case 'toggle' || 'pp':
          controller.togglePlayPause();
          _printNowPlayingBar();
        case 'stop':
          controller.stop();
          stdout.writeln(pal.muted('⏹ Остановлено.'));
        case 'mute':
          _cmdMute(rest);
        case 'next' || '>>':
          await controller.next();
          _printNowPlayingBar();
        case 'prev' || '<<':
          await controller.previous();
          _printNowPlayingBar();
        case 'seek':
          _cmdSeek(rest);
        case 'vol' || 'volume':
          _cmdVolume(rest);
        case 'speed' || 'rate':
          _cmdSpeed(rest);
        case 'repeat':
          _cmdRepeat(rest);
        case 'shuffle':
          controller.toggleShuffle();
          stdout.writeln(
            pal.primary('Перемешивание: ${controller.shuffle ? "ВКЛ" : "ВЫКЛ"}'),
          );
        case 'ab' || 'loop':
          _cmdAbLoop(rest);
        case 'sleep':
          _cmdSleep(rest);
        case 'crossfade' || 'fade':
          _cmdCrossfade(rest);
        case 'specs':
          await _cmdSpecs(rest);
        case 'doctor':
          await _cmdDoctor(rest);
        case 'update':
          await _cmdUpdate(rest);
        case 'queue':
          _cmdQueue();
        case 'jump':
          await _cmdJump(rest);
        case 'clear-queue':
          controller.clearQueue(keepCurrent: false);
          stdout.writeln(pal.muted('Очередь очищена.'));
        case 'search' || 's':
          await _cmdSearch(rest);
        case 'ym' || 'yandex':
          await _cmdSearch(['--src', 'yandex', ...rest]);
        case 'vk':
          await _cmdSearch(['--src', 'vk', ...rest]);
        case 'vk-my':
          await _cmdVkMy(rest);
        case 'ym-token':
          await _cmdServiceToken(rest, isYandex: true);
        case 'vk-token':
          await _cmdServiceToken(rest, isYandex: false);
        case 'scan' || 'scan-device':
          await _cmdScan(rest);
        case 'scan-dirs':
          _cmdScanDirs(rest);
        case 'artists':
          await _cmdArtists(rest);
        case 'artist':
          await _cmdArtistOpen(rest);
        case 'album':
          await _cmdAlbumOpen(rest);
        case 'playlists-remote' || 'rpl':
          await _cmdRemotePlaylists(rest);
        case 'quality':
          _cmdQuality(rest);
        case 'wave':
          await _cmdWave(rest);
        case 'dislike':
          await _cmdDislike();
        case 'library' || 'lib':
          _cmdLibrary(rest);
        case 'dedup':
          _cmdDedup(rest);
        case 'history':
          _cmdHistory(rest);
        case 'fav':
          _cmdFav(rest);
        case 'playlists' || 'pls':
          _cmdPlaylists(rest);
        case 'playlist' || 'pl':
          await _cmdPlaylistAction(rest);
        case 'export-playlist':
          await _cmdExportPlaylist(rest);
        case 'import-playlist':
          await _cmdImportPlaylist(rest);
        case 'import':
          await _cmdImport(rest);
        case 'stats':
          _cmdStats(rest);
        case 'storage':
          await _cmdStorage(rest);
        case 'download' || 'dl':
          await _cmdDownload(rest);
        case 'lyrics':
          await _cmdLyrics(rest);
        case 'lyrics-offset':
          _cmdLyricsOffset(rest);
        case 'eq':
          _cmdEq(rest);
        case 'theme':
          _cmdTheme(rest);
        case 'profile':
          _cmdProfile(rest);
        default:
          if (jsonOutput) {
            stdout.writeln(jsonEncode({'error': 'Неизвестная команда: $cmd'}));
          } else {
            stdout.writeln(
              pal.warn('Неизвестная команда «/$cmd». Введите /help для списка команд.'),
            );
          }
      }
    } catch (e) {
      if (jsonOutput) {
        stdout.writeln(jsonEncode({'error': e.toString()}));
      } else {
        stdout.writeln(pal.err('Ошибка: $e'));
      }
    }
  }

  void _printBanner() {
    final db = controller.db;
    final trackCount = db.getAllTracks().length;
    final plCount = db.getAllPlaylists().length;
    final badge = CliConsole.qualityBadge(controller.qualityMode, pal);

    CliConsole.box(
      [
        '${pal.primary('SHIROKIY PLAYER CLI', bold: true)}  ${pal.dim('v$cliVersion (Studio 4.0)')}  ${pal.secondary('• ${controller.designTheme.label}')}  $badge',
        '${pal.muted('Профиль:')} ${pal.bright(controller.profile.label)} ${pal.dim('(${db.resolveDbPath()})')}',
        '${pal.muted('Медиатека:')} ${pal.bright(pluralRu(trackCount, 'трек', 'трека', 'треков'))} ${pal.dim('•')} ${pal.bright(pluralRu(plCount, 'плейлист', 'плейлиста', 'плейлистов'))}',
        pal.dim('─' * 56),
        '${pal.accent('/search')} <запрос>   ${pal.muted('Поиск (YT/SC/Deezer/No Censure)')}  ${pal.accent('/wave')}      ${pal.muted('Моя волна')}',
        '${pal.accent('/artist')} <имя>      ${pal.muted('Карточка + удалённые альбомы')}    ${pal.accent('/album')} <#> ${pal.muted('Открыть релиз')}',
        '${pal.accent('/library')}           ${pal.muted('Скачанные треки и оффлайн')}       ${pal.accent('/lyrics')}    ${pal.muted('Текст + караоке')}',
        '${pal.accent('/doctor')} / ${pal.accent('/history')} ${pal.muted('Диагностика и история')}         ${pal.accent('/quality')}   ${pal.muted('LDAC/LDAC+/NoCen')}',
        '${pal.accent('/theme')} <glass|synthwave|oled|amber|chameleon>  ${pal.accent('/help')}  ${pal.accent('1..N / p 1 / d 1')}',
      ],
      palette: pal,
      title: 'Shirokiy Terminal Audio Studio 4.0',
      crimsonBorder: controller.qualityMode.isNoCensure,
    );
  }

  void _cmdStatus(List<String> rawArgs) {
    if (_isJsonMode(rawArgs)) {
      stdout.writeln(
        jsonEncode({
          'isPlaying': controller.isPlaying,
          'isResolving': controller.isResolving,
          'isBuffering': controller.isBuffering,
          'isMuted': controller.isMuted,
          'volume': controller.volume,
          'speed': controller.speed,
          'positionMs': controller.positionMs,
          'durationMs': controller.durationMs,
          'bufferedMs': controller.bufferedMs,
          'liveBitrateKbps': controller.liveBitrateKbps,
          'streamLabel': controller.currentStreamLabel,
          'liveIcyTitle': controller.liveIcyTitle,
          'qualityMode': controller.qualityMode.storageValue,
          'theme': controller.designTheme.storageValue,
          'profile': controller.profile.label,
          'shuffle': controller.shuffle,
          'repeatMode': controller.repeatMode.name,
          'eqEnabled': controller.eqEnabled,
          'eqPresetId': controller.eqPresetId,
          'lyricsOffsetMs': controller.lyricsOffsetMs,
          'queueLength': controller.queue.length,
          'currentIndex': controller.currentIndex,
          'currentTrack': controller.currentTrack == null
              ? null
              : _trackToJson(controller.currentTrack!),
        }),
      );
      return;
    }
    _printNowPlayingBar();
  }

  void _printNowPlayingBar() {
    if (jsonOutput) return;
    final t = controller.currentTrack;
    if (t == null) {
      stdout.writeln(
        pal.dim('  ♪ Очередь пуста — введите /search <запрос>, /wave или /library'),
      );
      return;
    }
    final icon = controller.isPlaying ? pal.ok('▶') : pal.warn('⏸');
    final bar = CliConsole.gradientProgressBar(
      controller.positionMs,
      controller.durationMs,
      pal,
      width: 28,
      bufferedMs: controller.bufferedMs,
      live: controller.isLiveStream,
    );
    final posStr = formatDurationMs(controller.positionMs);
    final durStr = formatDurationMs(controller.durationMs);
    final streamInfo = controller.currentStreamLabel ??
        (t.isCdLdac ? 'CD (LDAC)' : '${t.bitrateKbps ?? 320} kbps');
    final meter = CliConsole.volumeMeter(
      controller.volume,
      pal,
      muted: controller.isMuted,
      bars: 6,
    );
    final sleepRem = controller.sleepRemaining;
    final flags = <String>[
      if (controller.eqEnabled) 'EQ:${controller.eqPresetId}',
      if ((controller.speed - 1.0).abs() >= 0.05)
        '${controller.speed.toStringAsFixed(2)}x',
      if (controller.shuffle) 'SHUFFLE',
      if (controller.repeatMode != RepeatMode.off)
        'REP:${controller.repeatMode.label}',
      if (controller.lyricsOffsetMs != 0)
        'LRC:${controller.lyricsOffsetMs > 0 ? "+" : ""}${controller.lyricsOffsetMs}ms',
      if (controller.isNextTrackPreloaded) '⚡PRELOAD',
      if (controller.loopAMs != null)
        'A-B:${formatDurationMs(controller.loopAMs!)}-${controller.loopBMs != null ? formatDurationMs(controller.loopBMs!) : '?'}',
      if (sleepRem != null) 'СОН:${sleepRem.inMinutes + 1}м',
      if (controller.sleepEndOfTrack) 'СОН:конец трека',
    ];

    CliConsole.box(
      [
        '$icon ${pal.bright(CliConsole.truncate('${t.artist} — ${t.title}', 64), bold: true)}  ${pal.dim('[${controller.currentIndex + 1}/${controller.queue.length}]')}',
        '$bar ${pal.bright(posStr)} ${pal.dim('/')} ${pal.muted(durStr)}   ${pal.accent(streamInfo)}   $meter',
        if (flags.isNotEmpty) pal.secondary(flags.join(' • ')),
      ],
      palette: pal,
      crimsonBorder: controller.qualityMode.isNoCensure,
    );
  }

  Future<void> _openContextualIndex(int oneBased, {bool forcePlay = false}) async {
    final idx = oneBased - 1;
    switch (_ctx) {
      case _ActiveListContext.remoteTracks:
        if (idx < 0 || idx >= controller.contextRemoteTracks.length) {
          stdout.writeln(pal.warn('Нет трека #$oneBased в текущем списке.'));
          return;
        }
        await _playRemoteWithFeedback(controller.contextRemoteTracks, idx,
            fallbackAlbum: controller.currentAlbum?.title);
      case _ActiveListContext.localTracks:
        if (idx < 0 || idx >= controller.contextLocalTracks.length) {
          stdout.writeln(pal.warn('Нет трека #$oneBased в текущем списке.'));
          return;
        }
        await controller.playTracks(controller.contextLocalTracks, index: idx);
        _printNowPlayingBar();
      case _ActiveListContext.artists:
        if (idx < 0 || idx >= controller.contextArtists.length) {
          stdout.writeln(pal.warn('Нет артиста #$oneBased.'));
          return;
        }
        await _showArtistCard(controller.contextArtists[idx]);
      case _ActiveListContext.albums:
        if (idx < 0 || idx >= controller.contextAlbums.length) {
          stdout.writeln(pal.warn('Нет альбома #$oneBased.'));
          return;
        }
        if (forcePlay) {
          final alb = controller.contextAlbums[idx];
          stdout.writeln(pal.muted('Загрузка «${alb.title}»...'));
          final tracks = await controller.catalog.getAlbumTracks(
            alb,
            noCensure: controller.qualityMode.isNoCensure,
          );
          if (tracks.isEmpty) {
            stdout.writeln(pal.warn('Треки в релизе не найдены.'));
            return;
          }
          controller.currentAlbum = alb;
          controller.contextRemoteTracks = tracks;
          await _playRemoteWithFeedback(tracks, 0, fallbackAlbum: alb.title);
        } else {
          await _showAlbumCard(controller.contextAlbums[idx]);
        }
      case _ActiveListContext.remotePlaylists:
        if (idx < 0 || idx >= controller.contextRemotePlaylists.length) {
          stdout.writeln(pal.warn('Нет плейлиста #$oneBased.'));
          return;
        }
        final pl = controller.contextRemotePlaylists[idx];
        stdout.writeln(pal.muted('Загрузка плейлиста «${pl.title}»...'));
        final tracks = await controller.catalog.getUserPlaylistTracks(pl);
        controller.contextRemoteTracks = tracks;
        _ctx = _ActiveListContext.remoteTracks;
        _printRemoteTracksList(tracks, title: 'Плейлист: ${pl.title}');
        if (forcePlay && tracks.isNotEmpty) {
          await _playRemoteWithFeedback(tracks, 0);
        }
      case _ActiveListContext.localPlaylists:
        if (idx < 0 || idx >= controller.contextPlaylists.length) {
          stdout.writeln(pal.warn('Нет плейлиста #$oneBased.'));
          return;
        }
        final pl = controller.contextPlaylists[idx];
        final tracks = controller.db.getTracksByPlaylist(pl.id);
        controller.currentPlaylist = pl;
        controller.contextLocalTracks = tracks;
        _ctx = _ActiveListContext.localTracks;
        _printLocalTracksList(tracks, title: 'Плейлист: ${pl.name}');
        if (forcePlay && tracks.isNotEmpty) {
          await controller.playTracks(tracks, index: 0);
          _printNowPlayingBar();
        }
      case _ActiveListContext.queue:
        if (idx < 0 || idx >= controller.queue.length) {
          stdout.writeln(pal.warn('Нет трека #$oneBased в очереди.'));
          return;
        }
        await controller.jumpTo(idx);
        _printNowPlayingBar();
      case _ActiveListContext.none:
        stdout.writeln(pal.dim('Сначала выполните /search, /library, /artist или /wave.'));
    }
  }

  Future<void> _downloadContextualIndex(int oneBased) async {
    final idx = oneBased - 1;
    if (_ctx == _ActiveListContext.remoteTracks &&
        idx >= 0 &&
        idx < controller.contextRemoteTracks.length) {
      await _downloadSingleRemote(controller.contextRemoteTracks[idx]);
    } else if (_ctx == _ActiveListContext.albums &&
        idx >= 0 &&
        idx < controller.contextAlbums.length) {
      await _downloadAlbum(controller.contextAlbums[idx]);
    } else {
      stdout.writeln(pal.warn('Откройте треклист или список альбомов перед d <#>.'));
    }
  }

  Future<void> _enqueueContextualIndex(int oneBased, {required bool nextUp}) async {
    final idx = oneBased - 1;
    Track? tr;
    if (_ctx == _ActiveListContext.remoteTracks &&
        idx >= 0 &&
        idx < controller.contextRemoteTracks.length) {
      tr = controller.contextRemoteTracks[idx]
          .toQueuedTrack(fallbackAlbum: controller.currentAlbum?.title);
    } else if (_ctx == _ActiveListContext.localTracks &&
        idx >= 0 &&
        idx < controller.contextLocalTracks.length) {
      tr = controller.contextLocalTracks[idx];
    }
    if (tr == null) {
      stdout.writeln(pal.warn('Нет трека #$oneBased в текущем списке.'));
      return;
    }
    if (nextUp) {
      controller.enqueueNext(tr);
      stdout.writeln(pal.ok('Следующим: ${tr.artist} — ${tr.title}'));
    } else {
      controller.enqueueEnd(tr);
      stdout.writeln(pal.ok('Добавлено в конец очереди: ${tr.artist} — ${tr.title}'));
    }
  }

  void _toggleFavContextualIndex(int oneBased) {
    final idx = oneBased - 1;
    Track? tr;
    if (_ctx == _ActiveListContext.localTracks &&
        idx >= 0 &&
        idx < controller.contextLocalTracks.length) {
      tr = controller.contextLocalTracks[idx];
    } else if (_ctx == _ActiveListContext.remoteTracks &&
        idx >= 0 &&
        idx < controller.contextRemoteTracks.length) {
      tr = controller.contextRemoteTracks[idx].toQueuedTrack();
    }
    if (tr == null) return;
    final favs = controller.db.loadFavoriteIds();
    if (favs.contains(tr.id)) {
      favs.remove(tr.id);
      stdout.writeln(pal.muted('♡ Убрано из любимых: ${tr.title}'));
    } else {
      favs.add(tr.id);
      stdout.writeln(pal.ok('♥ Добавлено в любимые: ${tr.title}'));
    }
    controller.db.saveFavoriteIds(favs);
  }

  Future<void> _playRemoteWithFeedback(
    List<RemoteTrack> tracks,
    int index, {
    String? fallbackAlbum,
  }) async {
    final target = tracks[index];
    stdout.writeln(
      pal.muted(
        '⏳ Поиск потока (${controller.qualityMode.label}): ${target.artist} — ${target.title}...',
      ),
    );
    await controller.playRemoteQueue(
      tracks,
      index: index,
      fallbackAlbum: fallbackAlbum,
    );
    _printNowPlayingBar();
  }

  // ==================== COMMAND HANDLERS ====================

  Future<void> _cmdPlay(List<String> args) async {
    if (args.isEmpty) {
      controller.resume();
      _printNowPlayingBar();
      return;
    }
    final joined = args.join(' ').trim();
    final idx = int.tryParse(joined);
    if (idx != null) {
      await _openContextualIndex(idx, forcePlay: true);
      return;
    }

    stdout.writeln(
      pal.muted('Поиск и запуск (${controller.qualityMode.label}): «$joined»...'),
    );
    final results = await controller.catalog.searchTracks(
      joined,
      noCensure: controller.qualityMode.isNoCensure,
      limit: 15,
    );
    if (results.isEmpty) {
      stdout.writeln(pal.warn('Ничего не найдено по запросу «$joined».'));
      return;
    }
    controller.contextRemoteTracks = results;
    _ctx = _ActiveListContext.remoteTracks;
    await _playRemoteWithFeedback(results, 0);
  }

  void _cmdSeek(List<String> args) {
    if (args.isEmpty) {
      stdout.writeln(pal.muted('Использование: /seek <мм:сс | +15 | -10 | сек>'));
      return;
    }
    final raw = args.first.trim();
    int targetMs;
    if (raw.startsWith('+') || raw.startsWith('-')) {
      final deltaSec = int.tryParse(raw) ?? 0;
      targetMs = controller.positionMs + deltaSec * 1000;
    } else if (raw.contains(':')) {
      final parts = raw.split(':');
      final m = int.tryParse(parts[0]) ?? 0;
      final s = int.tryParse(parts[1]) ?? 0;
      targetMs = (m * 60 + s) * 1000;
    } else {
      targetMs = (int.tryParse(raw) ?? 0) * 1000;
    }
    controller.seekMs(targetMs);
    stdout.writeln(pal.ok('⏩ Перемотка: ${formatDurationMs(controller.positionMs)}'));
  }

  void _cmdVolume(List<String> args) {
    if (args.isEmpty) {
      stdout.writeln(pal.primary('Громкость: ${(controller.volume * 100).round()}%'));
      return;
    }
    final v = int.tryParse(args.first.replaceAll('%', ''));
    if (v == null || v < 0 || v > 100) {
      stdout.writeln(pal.warn('Укажите число 0..100'));
      return;
    }
    controller.setVolume(v / 100.0);
    stdout.writeln(pal.ok('🔊 Громкость: $v%'));
  }

  void _cmdSpeed(List<String> args) {
    if (args.isEmpty) {
      stdout.writeln(pal.primary('Скорость: ${controller.speed.toStringAsFixed(2)}x'));
      return;
    }
    final rate = double.tryParse(args.first.replaceAll('x', ''));
    if (rate == null || rate < 0.5 || rate > 2.5) {
      stdout.writeln(pal.warn('Допустимый диапазон скорости: 0.5 .. 2.5'));
      return;
    }
    controller.setSpeed(rate);
    stdout.writeln(pal.ok('⚡ Скорость: ${controller.speed.toStringAsFixed(2)}x'));
  }

  void _cmdRepeat(List<String> args) {
    if (args.isEmpty) {
      controller.repeatMode = switch (controller.repeatMode) {
        RepeatMode.off => RepeatMode.all,
        RepeatMode.all => RepeatMode.one,
        RepeatMode.one => RepeatMode.off,
      };
    } else {
      final m = RepeatMode.fromInput(args.first);
      if (m == null) {
        stdout.writeln(pal.warn('Укажите: /repeat <off|one|all>'));
        return;
      }
      controller.repeatMode = m;
    }
    stdout.writeln(pal.ok('🔁 Повтор: ${controller.repeatMode.label}'));
  }

  void _cmdAbLoop(List<String> args) {
    final sub = args.isEmpty ? 'toggle' : args.first.toLowerCase();
    if (sub == 'clear' || sub == 'off') {
      controller.loopAMs = null;
      controller.loopBMs = null;
      stdout.writeln(pal.muted('A-B цикл сброшен.'));
      return;
    }
    if (sub == 'a' || (sub == 'toggle' && controller.loopAMs == null)) {
      controller.loopAMs = controller.positionMs;
      controller.loopBMs = null;
      stdout.writeln(
        pal.ok('Точка A установлена: ${formatDurationMs(controller.loopAMs!)}'),
      );
      return;
    }
    if (sub == 'b' || (sub == 'toggle' && controller.loopBMs == null)) {
      final pos = controller.positionMs;
      final a = controller.loopAMs ?? 0;
      if (pos <= a + 400) {
        stdout.writeln(pal.warn('Точка B должна быть позже точки A.'));
        return;
      }
      controller.loopAMs = a;
      controller.loopBMs = pos;
      stdout.writeln(
        pal.ok(
          'A-B цикл активен: ${formatDurationMs(a)} ⇄ ${formatDurationMs(pos)}',
        ),
      );
      return;
    }
    controller.loopAMs = null;
    controller.loopBMs = null;
    stdout.writeln(pal.muted('A-B цикл сброшен.'));
  }

  Future<void> _cmdResume([List<String> rawArgs = const []]) async {
    final isJson = _isJsonMode(rawArgs);
    if (controller.currentTrack == null && controller.queue.isEmpty) {
      final res = controller.restoreSession(autoPlay: true);
      if (isJson) {
        stdout.writeln(
          jsonEncode({
            'restored': res.restored,
            'queueLength': controller.queue.length,
            'currentIndex': controller.currentIndex,
            'currentTrack': controller.currentTrack == null
                ? null
                : _trackToJson(controller.currentTrack!),
          }),
        );
        return;
      }
      if (!res.restored) {
        stdout.writeln(pal.muted('Сохранённая сессия не найдена.'));
        return;
      }
      stdout.writeln(
        pal.ok('▶ Сессия восстановлена (${controller.queue.length} трек.).'),
      );
      _printNowPlayingBar();
      return;
    }
    controller.resume();
    if (isJson) {
      stdout.writeln(
        jsonEncode({
          'restored': false,
          'isPlaying': controller.isPlaying,
          'queueLength': controller.queue.length,
          'currentIndex': controller.currentIndex,
          'currentTrack': controller.currentTrack == null
              ? null
              : _trackToJson(controller.currentTrack!),
        }),
      );
      return;
    }
    stdout.writeln(pal.ok('▶ Воспроизведение продолжено.'));
    _printNowPlayingBar();
  }

  void _cmdMute(List<String> rawArgs) {
    final isJson = _isJsonMode(rawArgs);
    final args = _stripJsonFlag(rawArgs);
    if (args.isNotEmpty) {
      final v = args.first.toLowerCase();
      if (v == 'on' || v == '1' || v == 'true') {
        if (!controller.isMuted) controller.toggleMute();
      } else if (v == 'off' || v == '0' || v == 'false') {
        if (controller.isMuted) controller.toggleMute();
      } else {
        controller.toggleMute();
      }
    } else {
      controller.toggleMute();
    }
    if (isJson) {
      stdout.writeln(
        jsonEncode({
          'isMuted': controller.isMuted,
          'volume': controller.volume,
        }),
      );
      return;
    }
    final meter = CliConsole.volumeMeter(
      controller.volume,
      pal,
      muted: controller.isMuted,
      bars: 8,
    );
    stdout.writeln(
      controller.isMuted
          ? '${pal.warn('🔇 Звук выключен (Mute)')}  $meter'
          : '${pal.ok('🔊 Звук включён (${(controller.volume * 100).round()}%)')}  $meter',
    );
  }

  void _cmdSleep(List<String> args) {
    if (args.isEmpty) {
      final rem = controller.sleepRemaining;
      if (controller.sleepEndOfTrack) {
        stdout.writeln(pal.primary('⏱ Таймер сна: в конце текущего трека.'));
      } else if (rem != null) {
        stdout.writeln(
          pal.primary('⏱ Таймер сна: осталось ${rem.inMinutes + 1} мин.'),
        );
      } else {
        stdout.writeln(pal.muted('Использование: /sleep <минуты | end | off>'));
      }
      return;
    }
    final arg = args.first.toLowerCase();
    if (arg == 'off' || arg == '0') {
      controller.setSleepMinutes(0);
      stdout.writeln(pal.muted('Таймер сна отключён.'));
      return;
    }
    if (arg == 'track' || arg == 'end') {
      controller.sleepUntil = null;
      controller.sleepEndOfTrack = true;
      stdout.writeln(pal.ok('⏱ Таймер сна: в конце текущего трека.'));
      return;
    }
    final mins = int.tryParse(arg);
    if (mins == null || mins <= 0) {
      stdout.writeln(pal.warn('Укажите положительное число минут или end / off'));
      return;
    }
    controller.setSleepMinutes(mins);
    stdout.writeln(pal.ok('⏱ Таймер сна установлен на $mins мин.'));
  }

  void _cmdCrossfade(List<String> args) {
    if (args.isEmpty) {
      stdout.writeln(pal.primary('Кроссфейд: ${controller.crossfadeSec} сек.'));
      return;
    }
    final sec = int.tryParse(args.first);
    if (sec == null || sec < 0 || sec > 12) {
      stdout.writeln(pal.warn('Кроссфейд: от 0 до 12 секунд.'));
      return;
    }
    controller.setCrossfade(sec);
    stdout.writeln(pal.ok('Кроссфейд: $sec сек.'));
  }

  Future<void> _cmdSpecs(List<String> rawArgs) async {
    final isJson = _isJsonMode(rawArgs);
    final t = controller.currentTrack;
    AudioSpecsSnapshot? snap;
    try {
      snap = controller.probeMpvInit();
    } catch (_) {
      snap = controller.readLiveSpecs();
    }
    final ytdlp = await CliBinaryLocator.find('yt-dlp');
    final ffmpeg = await CliBinaryLocator.find('ffmpeg');
    if (isJson) {
      stdout.writeln(
        jsonEncode({
          'track': t == null ? null : _trackToJson(t),
          'mpvInitialized': snap != null,
          'qualityMode': controller.qualityMode.storageValue,
          'streamLabel': controller.currentStreamLabel,
          'codec': snap?.codec,
          'format': snap?.format,
          'sampleRateHz': snap?.sampleRateHz,
          'sampleFormat': snap?.sampleFormat,
          'channelCount': snap?.channelCount,
          'bitrateKbps': snap?.bitrateKbps ?? t?.bitrateKbps,
          'liveBitrateKbps': controller.liveBitrateKbps,
          'tools': {'ytDlp': ytdlp, 'ffmpeg': ffmpeg},
        }),
      );
      return;
    }
    CliConsole.box(
      [
        if (t != null)
          '${pal.muted('Трек:')}       ${pal.bright('${t.artist} — ${t.title}')}'
        else if (snap != null)
          '${pal.muted('Движок:')}     ${pal.ok('libmpv-2.dll инициализирован (готов к воспроизведению)')}'
        else
          '${pal.muted('Движок:')}     ${pal.warn('libmpv-2.dll недоступен в текущем окружении')}',
        '${pal.muted('Режим:')}      ${controller.qualityMode.label}',
        '${pal.muted('Поток:')}      ${pal.accent(controller.currentStreamLabel ?? 'ожидание')}',
        if (snap != null && t != null) ...[
          '${pal.muted('Кодек:')}      ${snap.codec ?? '—'} (${snap.format ?? '—'})',
          '${pal.muted('Частота:')}    ${snap.sampleRateHz != null ? '${snap.sampleRateHz} Hz' : '—'} • ${snap.sampleFormat ?? '—'} • ${snap.channelCount ?? '2'} ch',
          '${pal.muted('Битрейт:')}    ${snap.bitrateKbps ?? t.bitrateKbps ?? '—'} kbps',
        ],
        '${pal.muted('Инструм.:')}   yt-dlp=${ytdlp ?? "нет"} • ffmpeg=${ffmpeg ?? "нет"}',
        if (t != null) '${pal.muted('Источник:')}   ${t.filePath}',
      ],
      palette: pal,
      title: 'Аудио-характеристики (Specs)',
    );
  }

  Future<void> _cmdDoctor(List<String> rawArgs) async {
    final isJson = _isJsonMode(rawArgs);
    final report = await DoctorService.runDiagnostics(controller);
    if (isJson) {
      stdout.writeln(jsonEncode(report.toJson()));
      return;
    }
    CliConsole.box(
      report.formatConsoleLines(pal),
      palette: pal,
      title: 'Диагностика Shirokiy CLI v$cliVersion',
    );
  }

  Future<void> _cmdUpdate(List<String> rawArgs) async {
    final isJson = _isJsonMode(rawArgs);
    final args = _stripJsonFlag(rawArgs);
    final apply = args.any((a) => a == '--apply' || a == 'apply');
    final autoConfirm = args.any((a) => a == '--yes' || a == '-y');

    if (!isJson) {
      stdout.writeln(
        pal.muted('⏳ Проверка обновлений на GitHub (текущая: v$cliVersion)...'),
      );
    }
    final res = await DoctorService.checkLatestRelease(cliVersion);
    if (isJson) {
      stdout.writeln(
        jsonEncode({
          'currentVersion': cliVersion,
          'latestTag': res.latestTag,
          'url': res.url,
          'updateAvailable': res.updateAvailable,
          'error': res.error,
        }),
      );
      return;
    }
    if (res.error != null) {
      stdout.writeln(pal.warn('Не удалось проверить обновления: ${res.error}'));
      stdout.writeln(pal.dim('Релизы: ${res.url}'));
      return;
    }
    if (!res.updateAvailable) {
      stdout.writeln(
        pal.ok(
          '✔ Установлена актуальная версия v$cliVersion (последний релиз: ${res.latestTag}).',
        ),
      );
      return;
    }
    stdout.writeln(
      pal.primary('⬆ Доступно обновление: ${res.latestTag} (установлена v$cliVersion)'),
    );
    stdout.writeln(pal.muted('  Страница релиза: ${res.url}'));
    if (!apply) {
      stdout.writeln(
        pal.dim('  Запустите `shirokiy update --apply` для установки через install.ps1.'),
      );
      return;
    }
    if (!Platform.isWindows) {
      stdout.writeln(pal.warn('Автообновление install.ps1 поддерживается только на Windows.'));
      return;
    }
    var confirmed = autoConfirm;
    if (!confirmed && WinTuiInput.isInteractiveTty) {
      stdout.write(
        pal.bright('Установить ${res.latestTag} через install.ps1? [y/N]: '),
      );
      final ans = (stdin.readLineSync(encoding: utf8) ?? '').trim().toLowerCase();
      confirmed = ans == 'y' || ans == 'yes' || ans == 'д' || ans == 'да';
    }
    if (!confirmed) {
      stdout.writeln(
        pal.muted('Обновление не запущено. Передайте `--apply --yes` или подтвердите [y].'),
      );
      return;
    }
    stdout.writeln(pal.muted('Запуск PowerShell-установщика install.ps1...'));
    final proc = await Process.start(
      'powershell',
      [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        'irm https://raw.githubusercontent.com/bablic961/shirokiy-cli/main/install.ps1 | iex',
      ],
      mode: ProcessStartMode.inheritStdio,
    );
    final code = await proc.exitCode;
    if (code == 0) {
      stdout.writeln(pal.ok('✔ Обновление успешно установлено. Перезапустите shirokiy.'));
    } else {
      stdout.writeln(pal.err('✖ Установщик завершился с кодом $code.'));
    }
  }

  void _cmdQueue() {
    if (controller.queue.isEmpty) {
      stdout.writeln(pal.muted('Очередь пуста.'));
      return;
    }
    _ctx = _ActiveListContext.queue;
    final lines = <String>[];
    for (var i = 0; i < controller.queue.length; i++) {
      final t = controller.queue[i];
      final cur = i == controller.currentIndex;
      final prefix = cur ? pal.ok('▶ ') : pal.dim('  ');
      final numStr = pal.secondary('${(i + 1).toString().padLeft(2)}.');
      final title = cur
          ? pal.bright('${t.artist} — ${t.title}', bold: true)
          : pal.bright('${t.artist} — ${t.title}');
      lines.add('$prefix$numStr $title ${pal.muted(t.formattedDuration)}');
    }
    CliConsole.box(lines, palette: pal, title: 'Очередь воспроизведения (${controller.queue.length})');
  }

  Future<void> _cmdJump(List<String> args) async {
    final idx = args.isNotEmpty ? int.tryParse(args.first) : null;
    if (idx == null) {
      stdout.writeln(pal.warn('Укажите номер трека в очереди: /jump 3'));
      return;
    }
    await controller.jumpTo(idx - 1);
    _printNowPlayingBar();
  }

  Future<void> _cmdSearch(List<String> rawArgs) async {
    final isJson = _isJsonMode(rawArgs);
    final args = _stripJsonFlag(rawArgs);
    if (args.isEmpty) {
      if (isJson) {
        stdout.writeln(jsonEncode({'error': 'Укажите поисковый запрос'}));
      } else {
        stdout.writeln(
          pal.muted(
            'Использование: /search [--src auto|yandex|vk|yt|sc|archive] <запрос>\n'
            'Быстрые алиасы: /ym <запрос> (Яндекс Музыка), /vk <запрос> (VK Музыка), /vk-my',
          ),
        );
      }
      return;
    }
    var src = controller.searchSourceMode;
    final words = <String>[];
    for (var i = 0; i < args.length; i++) {
      if ((args[i] == '--src' || args[i] == '-s') && i + 1 < args.length) {
        src = args[++i].toLowerCase();
      } else {
        words.add(args[i]);
      }
    }
    final query = words.join(' ').trim();
    if (query.isEmpty) return;

    if (!isJson) {
      stdout.writeln(
        pal.muted(
          '🔎 Поиск ($src • ${controller.qualityMode.label}): «$query»...',
        ),
      );
    }
    controller.db.addSearchHistory(query);
    final tracks = await controller.catalog.searchTracks(
      query,
      noCensure: controller.qualityMode.isNoCensure,
      sourceMode: src,
      limit: 25,
    );
    controller.contextRemoteTracks = tracks;
    _ctx = _ActiveListContext.remoteTracks;
    if (isJson) {
      stdout.writeln(
        jsonEncode({
          'query': query,
          'source': src,
          'qualityMode': controller.qualityMode.storageValue,
          'count': tracks.length,
          'tracks': [for (final t in tracks) _remoteTrackToJson(t)],
        }),
      );
      return;
    }
    _printRemoteTracksList(
      tracks,
      title: 'Результаты ($src): $query',
    );
  }

  Future<void> _cmdVkMy(List<String> rawArgs) async {
    final isJson = _isJsonMode(rawArgs);
    if (!isJson) {
      stdout.writeln(pal.muted('🔎 Загрузка «Моих аудиозаписей» VK Музыки...'));
    }
    final tracks = await controller.catalog.yandexVk.getVkMyAudio(limit: 50);
    controller.contextRemoteTracks = tracks;
    _ctx = _ActiveListContext.remoteTracks;
    if (isJson) {
      stdout.writeln(
        jsonEncode({
          'source': 'vk_my',
          'count': tracks.length,
          'tracks': [for (final t in tracks) _remoteTrackToJson(t)],
        }),
      );
      return;
    }
    _printRemoteTracksList(tracks, title: 'VK Музыка — Мои аудиозаписи');
  }

  Future<void> _cmdServiceToken(List<String> args, {required bool isYandex}) async {
    final name = isYandex ? 'Яндекс Музыки' : 'VK Музыки';
    final cmdName = isYandex ? '/ym-token' : '/vk-token';
    if (args.isEmpty || args.first.toLowerCase() == 'status') {
      final has = isYandex
          ? controller.catalog.yandexVk.hasYandexToken
          : controller.catalog.yandexVk.hasVkToken;
      stdout.writeln(
        has
            ? pal.ok('Токен $name: задан (прямой API активен).')
            : pal.warn(
                'Токен $name: не задан (работает гибридный RU-каталог). Укажите: $cmdName <токен>',
              ),
      );
      return;
    }
    final first = args.first.trim();
    if (first.toLowerCase() == 'clear' || first.toLowerCase() == 'remove') {
      if (isYandex) {
        controller.setYandexToken('');
      } else {
        controller.setVkToken('');
      }
      stdout.writeln(pal.warn('Токен $name удалён.'));
      return;
    }
    if (first.toLowerCase() == 'check') {
      final tok = isYandex ? controller.yandexToken : controller.vkToken;
      final label = isYandex
          ? await controller.catalog.yandexVk.verifyYandexToken(tok)
          : await controller.catalog.yandexVk.verifyVkToken(tok);
      stdout.writeln(pal.ok('Подключение $name подтверждено: $label'));
      return;
    }
    final tokenVal = args.join(' ').trim();
    if (isYandex) {
      controller.setYandexToken(tokenVal);
    } else {
      controller.setVkToken(tokenVal);
    }
    stdout.writeln(pal.ok('Токен $name сохранён в общую БД (${controller.profile.label}).'));
    try {
      final label = isYandex
          ? await controller.catalog.yandexVk.verifyYandexToken(tokenVal)
          : await controller.catalog.yandexVk.verifyVkToken(tokenVal);
      stdout.writeln(pal.ok('Проверка прошла успешно: $label'));
    } catch (e) {
      stdout.writeln(pal.warn('Токен сохранён, но проверка не удалась: $e'));
    }
  }

  Future<void> _cmdScan(List<String> args) async {
    final customPath = args.join(' ').trim();
    if (customPath.isNotEmpty) {
      stdout.writeln(pal.muted('Сканирование «$customPath»...'));
      final added = await controller.downloadService.importPath(
        customPath,
        onProgress: (s) => stdout.writeln(pal.dim('  $s')),
      );
      stdout.writeln(
        pal.ok('Добавлено: ${pluralRu(added, 'трек', 'трека', 'треков')}.'),
      );
      return;
    }
    stdout.writeln(pal.muted('Сканирование локальной музыки на устройстве...'));
    final summary = await controller.downloadService.scanDeviceMusic(
      extraFolders: controller.customScanFolders,
      onProgress: (s) => stdout.writeln(pal.dim('  $s')),
    );
    stdout.writeln(
      pal.ok(
        'Готово: проверено ${summary.scannedFiles} файлов, добавлено ${summary.addedCount} новых '
        '(уже в базе: ${summary.skippedExisting}).',
      ),
    );
  }

  void _cmdScanDirs(List<String> args) {
    if (args.isEmpty) {
      stdout.writeln(pal.primary('Дополнительные папки сканирования:'));
      if (controller.customScanFolders.isEmpty) {
        stdout.writeln(pal.muted('  (нет — используются Music, Downloads, Desktop)'));
      } else {
        for (final f in controller.customScanFolders) {
          stdout.writeln('  • $f');
        }
      }
      stdout.writeln(pal.dim('Команды: /scan-dirs add <путь> | remove <путь> | clear'));
      return;
    }
    final sub = args.first.toLowerCase();
    final restPath = args.length > 1 ? args.sublist(1).join(' ').trim() : '';
    if (sub == 'add' && restPath.isNotEmpty) {
      controller.setCustomScanFolders([...controller.customScanFolders, restPath]);
      stdout.writeln(pal.ok('Добавлена папка сканирования: $restPath'));
    } else if ((sub == 'remove' || sub == 'rm') && restPath.isNotEmpty) {
      controller.setCustomScanFolders(
        controller.customScanFolders.where((f) => f != restPath).toList(),
      );
      stdout.writeln(pal.warn('Удалена папка сканирования: $restPath'));
    } else if (sub == 'clear') {
      controller.setCustomScanFolders(const []);
      stdout.writeln(pal.warn('Дополнительные папки сканирования очищены.'));
    } else {
      stdout.writeln(pal.muted('Использование: /scan-dirs add <путь> | remove <путь> | clear'));
    }
  }

  Future<void> _cmdArtists(List<String> args) async {
    final q = args.join(' ').trim();
    if (q.isEmpty) {
      stdout.writeln(pal.muted('Использование: /artists <имя исполнителя>'));
      return;
    }
    final artists = await controller.catalog.searchArtists(q);
    controller.contextArtists = artists;
    _ctx = _ActiveListContext.artists;
    if (artists.isEmpty) {
      stdout.writeln(pal.warn('Артисты не найдены.'));
      return;
    }
    final lines = <String>[];
    for (var i = 0; i < artists.length; i++) {
      final a = artists[i];
      lines.add(
        '${pal.secondary('${(i + 1).toString().padLeft(2)}.')} ${pal.bright(a.name, bold: true)} ${pal.muted('• ${a.albumCount} рел. • ${a.fanCount} слуш.')}',
      );
    }
    CliConsole.box(
      [
        ...lines,
        pal.dim('Введите номер артиста (например: 1), чтобы открыть карточку.'),
      ],
      palette: pal,
      title: 'Артисты: $q',
    );
  }

  Future<void> _cmdArtistOpen(List<String> args) async {
    if (args.isEmpty) {
      if (controller.currentArtist != null) {
        await _showArtistCard(controller.currentArtist!);
        return;
      }
      stdout.writeln(pal.muted('Использование: /artist <имя или номер>'));
      return;
    }
    final raw = args.join(' ').trim();
    final idx = int.tryParse(raw);
    if (idx != null &&
        idx >= 1 &&
        idx <= controller.contextArtists.length) {
      await _showArtistCard(controller.contextArtists[idx - 1]);
      return;
    }
    final found = await controller.catalog.searchArtists(raw, limit: 5);
    if (found.isEmpty) {
      stdout.writeln(pal.warn('Исполнитель «$raw» не найден.'));
      return;
    }
    controller.contextArtists = found;
    await _showArtistCard(found.first);
  }

  Future<void> _showArtistCard(RemoteArtist artist) async {
    final noCen = controller.qualityMode.isNoCensure;
    stdout.writeln(
      pal.muted(
        '⏳ Загрузка карточки «${artist.name}»${noCen ? " + проверка удалённых альбомов (No Censure)..." : "..."}',
      ),
    );
    controller.currentArtist = artist;
    final results = await Future.wait<dynamic>([
      controller.catalog.getArtistDescription(artist.name),
      controller.catalog.getArtistTopTracks(artist.id),
      controller.catalog.getArtistDiscography(
        artist.id,
        artist.name,
        noCensure: noCen,
      ),
    ]);
    final bio = results[0] as String?;
    final top = results[1] as List<RemoteTrack>;
    final albums = results[2] as List<RemoteAlbum>;

    controller.contextAlbums = albums;
    controller.contextRemoteTracks = top;
    _ctx = _ActiveListContext.albums;

    final restoredCount = albums.where((a) => a.isRestoredAlbum).length;
    final lines = <String>[
      if (bio != null && bio.isNotEmpty) ...[
        pal.muted(CliConsole.truncate(bio.replaceAll('\n', ' '), 210)),
        '',
      ],
      if (noCen)
        restoredCount > 0
            ? pal.crimson(
                '✦ NO CENSURE: восстановлено ${pluralRu(restoredCount, 'удалённый релиз', 'удалённых релиза', 'удалённых релизов')} из архивов!',
                bold: true,
              )
            : pal.crimson('✦ NO CENSURE: дискография сверена с архивами (MusicBrainz / iTunes)'),
      if (albums.isNotEmpty) ...[
        pal.primary('Дискография (${albums.length}):', bold: true),
        for (var i = 0; i < albums.length; i++)
          _formatAlbumLine(i + 1, albums[i]),
      ],
      if (top.isNotEmpty) ...[
        '',
        pal.secondary('Популярные треки (${top.length}):', bold: true),
        for (var i = 0; i < top.take(10).length; i++)
          '  ${pal.dim('${(i + 1).toString().padLeft(2)}.')} ${top[i].title} ${pal.muted(top[i].formattedDuration)}',
      ],
      '',
      pal.dim('Команды: 1..N открыть альбом • p 1 слушать альбом • d 1 скачать альбом • /search <имя>'),
    ];
    CliConsole.box(
      lines,
      palette: pal,
      title: 'Артист: ${artist.name}',
      crimsonBorder: noCen,
    );
  }

  String _formatAlbumLine(int num, RemoteAlbum a) {
    final badge = a.isRestoredAlbum ? pal.crimson(' [ВОССТАНОВЛЕН]') : '';
    final year = a.releaseYear.isNotEmpty ? a.releaseYear : '—';
    final trCount = a.trackCount > 0 ? ' • ${a.trackCount} т.' : '';
    return '${pal.secondary(num.toString().padLeft(2))}. ${pal.bright(a.title, bold: a.isRestoredAlbum)} ${pal.muted('($year • ${a.typeLabel}$trCount)')}$badge';
  }

  Future<void> _cmdAlbumOpen(List<String> args) async {
    if (args.isEmpty) {
      if (controller.currentAlbum != null) {
        await _showAlbumCard(controller.currentAlbum!);
        return;
      }
      stdout.writeln(pal.muted('Укажите номер альбома из карточки артиста: /album 1'));
      return;
    }
    final idx = int.tryParse(args.first);
    if (idx != null && idx >= 1 && idx <= controller.contextAlbums.length) {
      await _showAlbumCard(controller.contextAlbums[idx - 1]);
      return;
    }
    stdout.writeln(pal.warn('Альбом не найден. Сначала откройте /artist <имя>.'));
  }

  Future<void> _showAlbumCard(RemoteAlbum album) async {
    final noCen = controller.qualityMode.isNoCensure;
    stdout.writeln(
      pal.muted(
        '⏳ Загрузка альбома «${album.title}»${(noCen || album.isRestoredAlbum) ? " (сверка с архивами No Censure)..." : "..."}',
      ),
    );
    final tracks = await controller.catalog.getAlbumTracks(
      album,
      noCensure: noCen,
    );
    controller.currentAlbum = album;
    controller.contextRemoteTracks = tracks;
    _ctx = _ActiveListContext.remoteTracks;

    final restored = tracks.where((t) => t.isRestoredTrack).length;
    final unc = tracks.where((t) => t.isUncensoredReplacement).length;
    final headerNote = <String>[];
    if (album.isRestoredAlbum) {
      headerNote.add(
        pal.crimson(
          '✦ Удалённый альбом восстановлен из архива (${tracks.length} т. • LDAC → 320k)',
          bold: true,
        ),
      );
    } else if (noCen) {
      if (restored > 0 || unc > 0) {
        headerNote.add(
          pal.crimson(
            '✦ No Censure: восстановлено $restored удалённых, заменено $unc без цензуры',
            bold: true,
          ),
        );
      } else {
        headerNote.add(
          pal.crimson('✦ No Censure: треклист сверен с архивами релизов (LDAC → 320k)'),
        );
      }
    }

    _printRemoteTracksList(
      tracks,
      title: '${album.artistName} — ${album.title} (${album.typeLabel} ${album.releaseYear})',
      extraHeader: headerNote,
      crimson: noCen || album.isRestoredAlbum,
    );
  }

  Future<void> _cmdRemotePlaylists(List<String> args) async {
    final q = args.join(' ').trim();
    if (q.isEmpty) {
      stdout.writeln(pal.muted('Использование: /playlists-remote <запрос>'));
      return;
    }
    final pls = await controller.catalog.searchUserPlaylists(q);
    controller.contextRemotePlaylists = pls;
    _ctx = _ActiveListContext.remotePlaylists;
    if (pls.isEmpty) {
      stdout.writeln(pal.warn('Плейлисты не найдены.'));
      return;
    }
    CliConsole.box(
      [
        for (var i = 0; i < pls.length; i++)
          '${pal.secondary('${(i + 1).toString().padLeft(2)}.')} ${pal.bright(pls[i].title)} ${pal.muted('• ${pls[i].author} • ${pls[i].trackCount} т.')}',
        pal.dim('Введите 1..N чтобы открыть, или p 1 чтобы сразу запустить.'),
      ],
      palette: pal,
      title: 'Плейлисты в сети: $q',
    );
  }

  void _cmdQuality(List<String> args) {
    if (args.isEmpty) {
      CliConsole.box(
        [
          '${pal.muted('Текущий режим:')} ${CliConsole.qualityBadge(controller.qualityMode, pal)} ${pal.bright(controller.qualityMode.label)}',
          '${pal.secondary('ldac')}       — CD (LDAC) без потерь первым + автооткат на 320k',
          '${pal.secondary('ldac+')}      — строгий CD (LDAC) по всем зеркалам без понижения',
          '${pal.secondary('nocensure')}  — удалённые треки/альбомы + версии без цензуры (LDAC → 320k)',
          '${pal.secondary('standard')}   — стандартное качество 320 kbps',
        ],
        palette: pal,
        title: 'Качество звука и No Censure',
      );
      return;
    }
    final mode = AudioQualityMode.fromInput(args.first);
    if (mode == null) {
      stdout.writeln(pal.warn('Доступно: ldac | ldac+ | nocensure | standard'));
      return;
    }
    controller.setQualityMode(mode);
    stdout.writeln(
      'Режим качества: ${CliConsole.qualityBadge(mode, pal)} ${pal.bright(mode.label)}',
    );
  }

  Future<void> _cmdWave(List<String> args) async {
    final mood = args.isEmpty
        ? WaveMood.balanced
        : (WaveMood.fromInput(args.first) ?? WaveMood.balanced);
    stdout.writeln(pal.muted('🌊 Генерация «Моей волны» (${mood.label})...'));
    final feed = await controller.waveService.buildFeed(mood: mood);
    if (feed.tracks.isEmpty) {
      stdout.writeln(
        pal.warn('Волна пока пуста. Послушайте или добавьте пару треков через /search или /import.'),
      );
      return;
    }
    controller.contextRemoteTracks = feed.tracks;
    _ctx = _ActiveListContext.remoteTracks;
    _printRemoteTracksList(
      feed.tracks,
      title:
          'Моя волна • ${mood.label}${feed.isOfflineFallback ? " (Офлайн)" : ""}',
    );
    await _playRemoteWithFeedback(feed.tracks, 0);
  }

  Future<void> _cmdDislike() async {
    final cur = controller.currentTrack;
    if (cur == null) {
      stdout.writeln(pal.muted('Сейчас ничего не играет.'));
      return;
    }
    controller.waveService.dislikeTrack(cur.artist, cur.title);
    stdout.writeln(pal.warn('👎 Дизлайк сохранён: ${cur.artist} — ${cur.title}. Пропуск...'));
    await controller.next();
    _printNowPlayingBar();
  }

  void _cmdLibrary(List<String> rawArgs) {
    final isJson = _isJsonMode(rawArgs);
    final args = _stripJsonFlag(rawArgs);
    final q = args.join(' ').trim();
    final tracks = q.isEmpty
        ? controller.db.getAllTracks()
        : controller.db.searchTracks(q);
    controller.contextLocalTracks = tracks;
    _ctx = _ActiveListContext.localTracks;
    if (isJson) {
      stdout.writeln(
        jsonEncode({
          'profile': controller.profile.label,
          'query': q.isEmpty ? null : q,
          'count': tracks.length,
          'tracks': [for (final t in tracks) _trackToJson(t)],
        }),
      );
      return;
    }
    _printLocalTracksList(
      tracks,
      title: q.isEmpty
          ? 'Медиатека (${controller.profile.label})'
          : 'Поиск в медиатеке: $q',
    );
  }

  void _cmdDedup(List<String> rawArgs) {
    final isJson = _isJsonMode(rawArgs);
    final removed = controller.db.removeDuplicateTracks();
    if (isJson) {
      stdout.writeln(
        jsonEncode({
          'removed': removed,
          'remaining': controller.db.getAllTracks().length,
        }),
      );
      return;
    }
    stdout.writeln(
      removed > 0
          ? pal.ok(
              '✔ Удалено дубликатов: $removed (офлайн и более высокий битрейт сохранены).',
            )
          : pal.muted('Дубликаты в медиатеке не найдены.'),
    );
  }

  void _cmdHistory(List<String> rawArgs) {
    final isJson = _isJsonMode(rawArgs);
    final args = _stripJsonFlag(rawArgs);
    final limit = (args.isNotEmpty ? int.tryParse(args.first) : null) ?? 20;
    final recentTracks =
        controller.db.getRecentHistoryTracks(limit: limit.clamp(1, 100));
    final searchHistory = controller.db.getSearchHistory(limit: 15);
    if (isJson) {
      stdout.writeln(
        jsonEncode({
          'recentTracks': [for (final t in recentTracks) _trackToJson(t)],
          'searchHistory': searchHistory,
        }),
      );
      return;
    }
    if (recentTracks.isEmpty && searchHistory.isEmpty) {
      stdout.writeln(pal.muted('История прослушиваний и поиска пока пуста.'));
      return;
    }
    if (recentTracks.isNotEmpty) {
      controller.contextLocalTracks = recentTracks;
      _ctx = _ActiveListContext.localTracks;
    }
    final lines = <String>[
      if (recentTracks.isNotEmpty) ...[
        pal.primary(
          'Недавно прослушанные (${recentTracks.length}):',
          bold: true,
        ),
        for (var i = 0; i < recentTracks.length; i++)
          '  ${pal.secondary('${(i + 1).toString().padLeft(2)}.')} ${pal.bright('${recentTracks[i].artist} — ${recentTracks[i].title}')} ${pal.muted(recentTracks[i].formattedDuration)}',
      ],
      if (searchHistory.isNotEmpty) ...[
        if (recentTracks.isNotEmpty) '',
        pal.secondary('История поиска (${searchHistory.length}):', bold: true),
        for (final q in searchHistory) '  ${pal.dim('•')} $q',
      ],
      if (recentTracks.isNotEmpty)
        pal.dim('Действия: 1..N слушать • n 1 следующим • q 1 в очередь'),
    ];
    CliConsole.box(
      lines,
      palette: pal,
      title: 'История (${controller.profile.label})',
    );
  }

  void _cmdFav(List<String> args) {
    final favIds = controller.db.loadFavoriteIds();
    if (args.isNotEmpty && args.first.toLowerCase() == 'add') {
      final cur = controller.currentTrack;
      if (cur == null) return;
      favIds.add(cur.id);
      controller.db.saveFavoriteIds(favIds);
      stdout.writeln(pal.ok('♥ Добавлено в любимые: ${cur.title}'));
      return;
    }
    if (args.isNotEmpty && args.first.toLowerCase() == 'remove') {
      final cur = controller.currentTrack;
      if (cur == null) return;
      favIds.remove(cur.id);
      controller.db.saveFavoriteIds(favIds);
      stdout.writeln(pal.muted('♡ Убрано из любимых: ${cur.title}'));
      return;
    }
    final all = controller.db.getAllTracks();
    final favTracks = all.where((t) => favIds.contains(t.id)).toList();
    controller.contextLocalTracks = favTracks;
    _ctx = _ActiveListContext.localTracks;
    _printLocalTracksList(favTracks, title: 'Любимые треки (♥ ${favTracks.length})');
  }

  void _cmdPlaylists([List<String> rawArgs = const []]) {
    final isJson = _isJsonMode(rawArgs);
    final pls = controller.db.getAllPlaylists();
    controller.contextPlaylists = pls;
    _ctx = _ActiveListContext.localPlaylists;
    if (isJson) {
      stdout.writeln(
        jsonEncode({
          'profile': controller.profile.label,
          'count': pls.length,
          'playlists': [for (final pl in pls) _playlistToJson(pl)],
        }),
      );
      return;
    }
    if (pls.isEmpty) {
      stdout.writeln(pal.muted('Плейлистов нет. Создать: /playlist create "Название"'));
      return;
    }
    CliConsole.box(
      [
        for (var i = 0; i < pls.length; i++)
          '${pal.secondary('${(i + 1).toString().padLeft(2)}.')} ${pal.bright(pls[i].name, bold: true)} ${pal.muted('(${pluralRu(pls[i].trackCount, 'трек', 'трека', 'треков')})')}',
        pal.dim('Введите 1..N чтобы открыть плейлист, p 1 чтобы слушать.'),
      ],
      palette: pal,
      title: 'Мои плейлисты (${pls.length})',
    );
  }

  Future<void> _cmdPlaylistAction(List<String> rawArgs) async {
    final isJson = _isJsonMode(rawArgs);
    final args = _stripJsonFlag(rawArgs);
    if (args.isEmpty) {
      _cmdPlaylists(rawArgs);
      return;
    }
    final sub = args.first.toLowerCase();
    final rest = args.sublist(1);
    switch (sub) {
      case 'create' || 'new':
        final name = rest.join(' ').trim();
        if (name.isEmpty) {
          stdout.writeln(pal.warn('Укажите название: /playlist create "Мой сет"'));
          return;
        }
        final created = controller.db.createPlaylist(name: name);
        if (isJson) {
          stdout.writeln(jsonEncode(_playlistToJson(created)));
        } else {
          stdout.writeln(pal.ok('Плейлист «${created.name}» создан.'));
        }
      case 'open':
        final pls = controller.contextPlaylists.isNotEmpty
            ? controller.contextPlaylists
            : controller.db.getAllPlaylists();
        final numIdx = rest.isNotEmpty ? int.tryParse(rest.first) : null;
        if (numIdx != null && numIdx >= 1 && numIdx <= pls.length) {
          final pl = pls[numIdx - 1];
          final tracks = controller.db.getTracksByPlaylist(pl.id);
          controller.currentPlaylist = pl;
          controller.contextLocalTracks = tracks;
          _ctx = _ActiveListContext.localTracks;
          if (isJson) {
            stdout.writeln(
              jsonEncode({
                'playlist': _playlistToJson(pl),
                'tracks': [for (final t in tracks) _trackToJson(t)],
              }),
            );
          } else {
            _printLocalTracksList(tracks, title: 'Плейлист: ${pl.name}');
          }
        }
      case 'play':
        final pls = controller.contextPlaylists.isNotEmpty
            ? controller.contextPlaylists
            : controller.db.getAllPlaylists();
        final numIdx = rest.isNotEmpty ? int.tryParse(rest.first) : null;
        if (numIdx != null && numIdx >= 1 && numIdx <= pls.length) {
          final pl = pls[numIdx - 1];
          final tracks = controller.db.getTracksByPlaylist(pl.id);
          if (tracks.isEmpty) {
            stdout.writeln(pal.warn('В плейлисте «${pl.name}» нет треков.'));
            return;
          }
          await controller.playTracks(tracks, index: 0);
          _printNowPlayingBar();
        }
      case 'add':
        if (rest.isEmpty) {
          stdout.writeln(pal.warn('/playlist add <#плейлиста> [<#трека из текущего списка>]'));
          return;
        }
        final pls = controller.db.getAllPlaylists();
        final pIdx = (int.tryParse(rest[0]) ?? 0) - 1;
        if (pIdx < 0 || pIdx >= pls.length) {
          stdout.writeln(pal.warn('Неверный номер плейлиста.'));
          return;
        }
        final pl = pls[pIdx];
        Track? tr;
        if (rest.length >= 2) {
          final tIdx = (int.tryParse(rest[1]) ?? 0) - 1;
          if (tIdx >= 0 && tIdx < controller.contextLocalTracks.length) {
            tr = controller.contextLocalTracks[tIdx];
          }
        } else {
          tr = controller.currentTrack;
        }
        if (tr == null) {
          stdout.writeln(pal.warn('Откройте библиотеку и укажите номер локального трека.'));
          return;
        }
        if (tr.isRemote) {
          stdout.writeln(pal.warn('Сначала скачайте трек командой /download или d <#>.'));
          return;
        }
        controller.db.addTrackToPlaylist(pl.id, tr.id);
        stdout.writeln(pal.ok('«${tr.title}» добавлен в плейлист «${pl.name}».'));
      case 'rename':
        if (rest.length < 2) return;
        final pls = controller.db.getAllPlaylists();
        final idx = (int.tryParse(rest[0]) ?? 0) - 1;
        if (idx >= 0 && idx < pls.length) {
          controller.db.renamePlaylist(pls[idx].id, rest.sublist(1).join(' '));
          stdout.writeln(pal.ok('Плейлист переименован.'));
        }
      case 'delete' || 'rm':
        final pls = controller.db.getAllPlaylists();
        final idx = rest.isNotEmpty ? (int.tryParse(rest[0]) ?? 0) - 1 : -1;
        if (idx >= 0 && idx < pls.length) {
          controller.db.deletePlaylist(pls[idx].id);
          stdout.writeln(pal.warn('Плейлист «${pls[idx].name}» удалён.'));
        }
      default:
        stdout.writeln(pal.muted('Подкоманды: create, open, play, add, rename, delete'));
    }
  }

  Playlist? _resolvePlaylist(String selector, List<Playlist> allPls) {
    final trimmed = selector.trim();
    if (trimmed.isEmpty) return null;
    final idx = int.tryParse(trimmed);
    if (idx != null) {
      if (controller.contextPlaylists.isNotEmpty &&
          idx >= 1 &&
          idx <= controller.contextPlaylists.length) {
        return controller.contextPlaylists[idx - 1];
      }
      if (idx >= 1 && idx <= allPls.length) {
        return allPls[idx - 1];
      }
    }
    for (final pl in allPls) {
      if (pl.id == trimmed) return pl;
    }
    final lower = trimmed.toLowerCase();
    for (final pl in allPls) {
      if (pl.name.trim().toLowerCase() == lower) return pl;
    }
    for (final pl in allPls) {
      if (pl.name.toLowerCase().contains(lower)) return pl;
    }
    return null;
  }

  Future<void> _cmdExportPlaylist(List<String> rawArgs) async {
    final isJson = _isJsonMode(rawArgs);
    final args = _stripJsonFlag(rawArgs);
    if (args.length < 2) {
      stdout.writeln(
        pal.muted('Использование: /export-playlist <id|#|"Название"> <путь.m3u8|.json>'),
      );
      return;
    }
    final targetPath = args.last.trim();
    final selector = args.sublist(0, args.length - 1).join(' ').trim();
    final pls = controller.db.getAllPlaylists();
    final pl = _resolvePlaylist(selector, pls);
    if (pl == null) {
      if (isJson) {
        stdout.writeln(jsonEncode({'error': 'Плейлист не найден: $selector'}));
      } else {
        stdout.writeln(pal.warn('Плейлист «$selector» не найден.'));
      }
      return;
    }
    final tracks = controller.db.getTracksByPlaylist(pl.id);
    await DoctorService.exportPlaylist(
      tracks,
      targetPath,
      playlistName: pl.name,
    );
    if (isJson) {
      stdout.writeln(
        jsonEncode({
          'playlist': _playlistToJson(pl),
          'exportedTracks': tracks.length,
          'path': targetPath,
        }),
      );
    } else {
      stdout.writeln(
        pal.ok(
          '✔ Экспортировано ${tracks.length} трек. из «${pl.name}» → $targetPath',
        ),
      );
    }
  }

  Future<void> _cmdImportPlaylist(List<String> rawArgs) async {
    final isJson = _isJsonMode(rawArgs);
    final args = _stripJsonFlag(rawArgs);
    if (args.isEmpty) {
      stdout.writeln(
        pal.muted('Использование: /import-playlist <путь.m3u8|.json> [Название]'),
      );
      return;
    }
    final sourcePath = args.first.trim();
    final overrideName =
        args.length > 1 ? args.sublist(1).join(' ').trim() : null;
    final res = await DoctorService.importPlaylist(
      sourcePath,
      controller.db,
      overrideName: overrideName,
    );
    if (isJson) {
      stdout.writeln(
        jsonEncode({
          'playlist': _playlistToJson(res.playlist),
          'addedCount': res.addedCount,
          'skippedCount': res.skippedCount,
        }),
      );
    } else {
      stdout.writeln(
        pal.ok(
          '✔ Импортирован плейлист «${res.playlist.name}»: добавлено ${res.addedCount}, пропущено ${res.skippedCount}.',
        ),
      );
    }
  }

  Future<void> _cmdImport(List<String> args) async {
    final path = args.join(' ').trim();
    if (path.isEmpty) {
      stdout.writeln(pal.muted('Использование: /import "C:\\Music"'));
      return;
    }
    stdout.writeln(pal.muted('Сканирование «$path»...'));
    final added = await controller.downloadService.importPath(path);
    stdout.writeln(
      pal.ok('Импортировано: ${pluralRu(added, 'трек', 'трека', 'треков')}.'),
    );
  }

  void _cmdStats(List<String> rawArgs) {
    final isJson = _isJsonMode(rawArgs);
    final args = _stripJsonFlag(rawArgs);
    final period = args.isEmpty
        ? ListeningStatsPeriod.all
        : ListeningStatsPeriod.fromInput(args.first);
    final st = controller.db.getListeningStats(window: period.window);
    if (isJson) {
      stdout.writeln(
        jsonEncode({
          'profile': controller.profile.label,
          'period': period.name,
          'periodLabel': period.label,
          'totalPlays': st.totalPlays,
          'uniqueTracks': st.uniqueTracks,
          'totalDurationMs': st.totalDurationMs,
          'topArtists': [
            for (final a in st.topArtists)
              {
                'artist': a.artist,
                'playCount': a.playCount,
                'totalMs': a.totalMs,
              },
          ],
          'topTracks': [
            for (final t in st.topTracks)
              {
                'trackId': t.trackId,
                'title': t.title,
                'artist': t.artist,
                'playCount': t.playCount,
                'totalMs': t.totalMs,
              },
          ],
        }),
      );
      return;
    }
    final lines = <String>[
      '${pal.muted('Период:')}           ${pal.bright(period.label, bold: true)}',
      '${pal.muted('Прослушиваний:')}    ${pal.primary('${st.totalPlays}', bold: true)} (${st.uniqueTracks} уник. треков)',
      '${pal.muted('Общее время:')}      ${pal.accent(formatDurationMs(st.totalDurationMs))}',
      if (st.topArtists.isNotEmpty) ...[
        '',
        pal.primary('Топ артистов:', bold: true),
        for (var i = 0; i < st.topArtists.take(5).length; i++)
          '  ${pal.secondary('${i + 1}.')} ${st.topArtists[i].artist} ${pal.muted('(${st.topArtists[i].playCount}x)')}',
      ],
      if (st.topTracks.isNotEmpty) ...[
        '',
        pal.secondary('Топ треков:', bold: true),
        for (var i = 0; i < st.topTracks.take(5).length; i++)
          '  ${pal.secondary('${i + 1}.')} ${st.topTracks[i].artist} — ${st.topTracks[i].title} ${pal.muted('(${st.topTracks[i].playCount}x)')}',
      ],
    ];
    CliConsole.box(lines, palette: pal, title: 'Статистика (${controller.profile.label})');
  }

  Future<void> _cmdStorage(List<String> args) async {
    final sub = args.isEmpty ? 'info' : args.first.toLowerCase();
    if (sub == 'clean') {
      final removed =
          controller.downloadService.cleanUnusedArtworkAndMissingTracks();
      stdout.writeln(
        pal.ok('Очищено неактуальных записей и обложек: $removed.'),
      );
      return;
    }
    final summary = controller.downloadService.scanStorage();
    if (sub == 'upgrade') {
      if (summary.standardTracks.isEmpty) {
        stdout.writeln(pal.ok('Все скачанные треки уже в CD (LDAC)!'));
        return;
      }
      controller.setQualityMode(AudioQualityMode.ldacPlus);
      stdout.writeln(
        pal.primary('Обновление ${summary.standardTracks.length} треков до CD (LDAC+)...'),
      );
      for (final tr in summary.standardTracks) {
        final remote = RemoteTrack(
          id: tr.id,
          title: tr.title,
          artist: tr.artist,
          album: tr.album,
          durationMs: tr.durationMs,
          artworkUrl: tr.artworkPath,
          sourceId: 'yt_dlp_yt',
          pageUrl: tr.sourceUrl ?? 'ytsearch1:${tr.artist} - ${tr.title}',
        );
        try {
          await _downloadSingleRemote(remote, replaceId: tr.id);
        } catch (e) {
          stdout.writeln(pal.warn('Пропуск «${tr.title}»: $e'));
        }
      }
      return;
    }

    String fmtMb(int b) => '${(b / (1024 * 1024)).toStringAsFixed(1)} МБ';
    CliConsole.box(
      [
        '${pal.muted('CD (LDAC) треков:')}     ${summary.ldacTracks.length} ${pal.dim('(${fmtMb(summary.ldacBytes)})')}',
        '${pal.muted('Стандарт 320k:')}        ${summary.standardTracks.length} ${pal.dim('(${fmtMb(summary.standardBytes)})')}',
        '${pal.muted('Обложки / База БД:')}    ${fmtMb(summary.artworkBytes)} / ${fmtMb(summary.dbBytes)}',
        '${pal.muted('Всего на диске:')}       ${pal.primary(fmtMb(summary.totalBytes), bold: true)}',
        pal.dim('Команды: /storage clean • /storage upgrade (обновить 320k -> LDAC+)'),
      ],
      palette: pal,
      title: 'Хранилище и офлайн',
    );
  }

  Future<void> _cmdDownload(List<String> args) async {
    if (args.isEmpty) {
      if (controller.currentAlbum != null) {
        await _downloadAlbum(controller.currentAlbum!);
        return;
      }
      stdout.writeln(pal.muted('Использование: /download <#|album|all|запрос>'));
      return;
    }
    final raw = args.join(' ').trim();
    if (raw.toLowerCase() == 'album' && controller.currentAlbum != null) {
      await _downloadAlbum(controller.currentAlbum!);
      return;
    }
    if (raw.toLowerCase() == 'all' &&
        controller.contextRemoteTracks.isNotEmpty) {
      for (final t in controller.contextRemoteTracks) {
        try {
          await _downloadSingleRemote(t);
        } catch (e) {
          stdout.writeln(pal.err('Ошибка загрузки «${t.title}»: $e'));
        }
      }
      return;
    }
    final idx = int.tryParse(raw);
    if (idx != null) {
      await _downloadContextualIndex(idx);
      return;
    }
    final found = await controller.catalog.searchTracks(
      raw,
      noCensure: controller.qualityMode.isNoCensure,
      limit: 5,
    );
    if (found.isEmpty) {
      stdout.writeln(pal.warn('Ничего не найдено для скачивания: «$raw».'));
      return;
    }
    await _downloadSingleRemote(found.first);
  }

  Future<void> _downloadAlbum(RemoteAlbum album) async {
    stdout.writeln(pal.muted('Получение треклиста «${album.title}»...'));
    final tracks = await controller.catalog.getAlbumTracks(
      album,
      noCensure: controller.qualityMode.isNoCensure,
    );
    if (tracks.isEmpty) {
      stdout.writeln(pal.warn('В альбоме нет доступных треков.'));
      return;
    }
    final pl = controller.db.createPlaylist(
      name: '${album.artistName} — ${album.title}',
      artworkPath: album.coverUrl,
    );
    stdout.writeln(
      pal.primary('Создан плейлист «${pl.name}», скачивание ${tracks.length} треков...'),
    );
    for (var i = 0; i < tracks.length; i++) {
      try {
        await _downloadSingleRemote(
          tracks[i],
          playlistId: pl.id,
          prefix: '[${i + 1}/${tracks.length}] ',
        );
      } catch (e) {
        stdout.writeln(pal.err('  ✖ ${tracks[i].title}: $e'));
      }
    }
    stdout.writeln(pal.ok('✔ Загрузка альбома «${album.title}» завершена!'));
  }

  Future<void> _downloadSingleRemote(
    RemoteTrack remote, {
    String? playlistId,
    String? replaceId,
    String prefix = '',
  }) async {
    var lastPct = -1;
    final saved = await controller.downloadService.downloadTrack(
      remote,
      qualityMode: controller.qualityMode,
      targetPlaylistId: playlistId,
      replaceTrackId: replaceId,
      onStatus: (stage) =>
          stdout.writeln('${pal.dim(prefix)}${pal.muted('$stage (${remote.artist} — ${remote.title})')}'),
      onProgress: (r, t) {
        if (t > 0) {
          final pct = ((r * 100) ~/ t).clamp(0, 100);
          if (pct >= lastPct + 25 || pct == 100) {
            lastPct = pct;
            stdout.writeln('  ${pal.accent('$pct%')} ${(r / 1048576).toStringAsFixed(1)} МБ');
          }
        }
      },
    );
    stdout.writeln(
      pal.ok('✔ Сохранено: ${saved.artist} — ${saved.title} [${saved.bitrateKbps ?? 320} kbps]'),
    );
  }

  Future<void> _cmdLyrics(List<String> args) async {
    final cur = controller.currentTrack;
    final live = args.contains('live');
    final queryArgs = args.where((a) => a != 'live').toList();

    String artist = '';
    String title = '';
    int? dur;
    if (queryArgs.isEmpty && cur != null) {
      artist = cur.artist;
      title = cur.title;
      dur = cur.durationMs;
    } else if (queryArgs.isNotEmpty) {
      final raw = queryArgs.join(' ');
      final dash = raw.indexOf(' - ');
      if (dash > 0) {
        artist = raw.substring(0, dash).trim();
        title = raw.substring(dash + 3).trim();
      } else {
        title = raw.trim();
      }
    } else {
      stdout.writeln(pal.muted('Включите трек или укажите: /lyrics Артист - Название'));
      return;
    }

    stdout.writeln(pal.muted('⏳ Поиск текста: $artist — $title...'));
    final res = await controller.lyricsService.fetchLyrics(
      artist: artist,
      title: title,
      durationMs: dur,
    );
    if (!res.hasAny) {
      stdout.writeln(pal.warn('Текст песни не найден в LRCLIB.'));
      return;
    }
    if (live && res.hasSynced && cur != null) {
      stdout.writeln(pal.primary('🎤 Живой режим текста (Ctrl+C для выхода не нажимать — ждите конец или 20 сек демо)'));
      for (var step = 0; step < 30 && controller.isPlaying; step++) {
        final pos = (controller.positionMs + controller.lyricsOffsetMs).clamp(0, 86400000);
        var activeIdx = 0;
        for (var i = 0; i < res.syncedLines.length; i++) {
          if (res.syncedLines[i].timestampMs <= pos) activeIdx = i;
        }
        final start = (activeIdx - 2).clamp(0, res.syncedLines.length);
        final end = (activeIdx + 4).clamp(0, res.syncedLines.length);
        stdout.writeln(pal.dim('─── ${formatDurationMs(pos)} ───'));
        for (var i = start; i < end; i++) {
          final line = res.syncedLines[i];
          stdout.writeln(
            i == activeIdx
                ? pal.accent('▶ ${line.text}', bold: true)
                : pal.muted('  ${line.text}'),
          );
        }
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      return;
    }

    final lines = res.hasSynced
        ? res.syncedLines
            .map((l) => '${pal.dim('[${formatDurationMs(l.timestampMs)}]')} ${l.text}')
            .toList()
        : res.plainLyrics!.split('\n');
    CliConsole.box(lines, palette: pal, title: 'Текст: $artist — $title');
  }

  void _cmdLyricsOffset(List<String> rawArgs) {
    final isJson = _isJsonMode(rawArgs);
    final args = _stripJsonFlag(rawArgs);
    if (args.isEmpty) {
      if (isJson) {
        stdout.writeln(jsonEncode({'lyricsOffsetMs': controller.lyricsOffsetMs}));
      } else {
        final sign = controller.lyricsOffsetMs >= 0 ? '+' : '';
        stdout.writeln(
          pal.primary(
            'Сдвиг текста (LRCLIB): $sign${controller.lyricsOffsetMs} мс (/lyrics-offset <+250|-250|reset>)',
          ),
        );
      }
      return;
    }
    final raw = args.first.trim().toLowerCase();
    if (raw == 'reset' || raw == '0') {
      controller.resetLyricsOffset();
      if (isJson) {
        stdout.writeln(jsonEncode({'lyricsOffsetMs': controller.lyricsOffsetMs}));
      } else {
        stdout.writeln(pal.ok('⏱ Сдвиг текста сброшен: 0 мс.'));
      }
      return;
    }
    final cleaned = raw.replaceAll('ms', '').replaceAll('мс', '').trim();
    final delta = int.tryParse(cleaned);
    if (delta == null) {
      stdout.writeln(
        pal.warn('Укажите смещение в мс (например: +250, -250) или reset.'),
      );
      return;
    }
    controller.adjustLyricsOffset(delta);
    final sign = controller.lyricsOffsetMs >= 0 ? '+' : '';
    if (isJson) {
      stdout.writeln(jsonEncode({'lyricsOffsetMs': controller.lyricsOffsetMs}));
    } else {
      stdout.writeln(
        pal.ok('⏱ Сдвиг текста (LRCLIB): $sign${controller.lyricsOffsetMs} мс.'),
      );
    }
  }

  void _cmdEq(List<String> args) {
    if (args.isEmpty) {
      _printEqState();
      return;
    }
    final sub = args.first.toLowerCase();
    switch (sub) {
      case 'list':
        final all = controller.allEqPresets();
        CliConsole.box(
          [
            for (final p in all)
              '${pal.secondary(p.id.padRight(20))} ${pal.bright(p.name.padRight(22))} ${pal.muted(p.category)}',
            pal.dim('Применить: /eq <id>  •  Вкл/Выкл: /eq on | off  •  Полоса: /eq band 1 +4'),
          ],
          palette: pal,
          title: 'Пресеты эквалайзера (${all.length})',
        );
      case 'on':
        controller.applyEqualizer(enabled: true);
        stdout.writeln(pal.ok('Эквалайзер ВКЛ (${controller.eqPresetId}).'));
      case 'off':
        controller.applyEqualizer(enabled: false);
        stdout.writeln(pal.muted('Эквалайзер ВЫКЛ.'));
      case 'norm' || 'normalize':
        controller.applyEqualizer(normalize: !controller.normalizeLoudness);
        stdout.writeln(
          pal.ok('Выравнивание громкости: ${controller.normalizeLoudness ? "ВКЛ" : "ВЫКЛ"}'),
        );
      case 'trim':
        controller.applyEqualizer(trim: !controller.trimSilence);
        stdout.writeln(
          pal.ok('Обрезка тишины: ${controller.trimSilence ? "ВКЛ" : "ВЫКЛ"}'),
        );
      case 'preamp':
        final db = args.length > 1 ? double.tryParse(args[1]) : null;
        if (db == null) return;
        controller.applyEqualizer(enabled: true, preampDb: db);
        stdout.writeln(pal.ok('Предусилитель: ${controller.eqPreampDb.toStringAsFixed(1)} dB'));
      case 'band':
        if (args.length < 3) {
          stdout.writeln(pal.warn('/eq band <1..10> <-12..+12>'));
          return;
        }
        final bIdx = (int.tryParse(args[1]) ?? 0) - 1;
        final db = double.tryParse(args[2]);
        if (bIdx < 0 || bIdx >= 10 || db == null) return;
        final nextGains = List<double>.from(controller.eqGains);
        nextGains[bIdx] = db.clamp(-12.0, 12.0);
        controller.applyEqualizer(enabled: true, presetId: 'custom', gains: nextGains);
        _printEqState();
      case 'save':
        final name = args.sublist(1).join(' ').trim();
        if (name.isEmpty) return;
        final id = 'custom_${DateTime.now().millisecondsSinceEpoch}';
        final custom = controller.db.loadCustomEqPresets()
          ..add(
            EqualizerPreset(
              id: id,
              name: name,
              category: 'Свои',
              gains: List<double>.from(controller.eqGains),
              preampDb: controller.eqPreampDb,
            ),
          );
        controller.db.saveCustomEqPresets(custom);
        controller.applyEqualizer(presetId: id);
        stdout.writeln(pal.ok('Пресет «$name» сохранён.'));
      default:
        final match = controller.allEqPresets().where(
              (p) => p.id.toLowerCase() == sub || p.name.toLowerCase() == sub,
            );
        if (match.isEmpty) {
          stdout.writeln(pal.warn('Пресет «$sub» не найден. Смотрите /eq list'));
          return;
        }
        final preset = match.first;
        controller.applyEqualizer(
          enabled: preset.id != 'flat',
          presetId: preset.id,
          gains: preset.gains,
          preampDb: preset.preampDb,
        );
        stdout.writeln(pal.ok('Пресет эквалайзера: ${preset.name}'));
        _printEqState();
    }
  }

  void _printEqState() {
    final lines = <String>[
      '${pal.muted('Статус:')} ${controller.eqEnabled ? pal.ok('ВКЛ') : pal.muted('ВЫКЛ')} • ${pal.muted('Пресет:')} ${pal.bright(controller.eqPresetId)} • ${pal.muted('Preamp:')} ${controller.eqPreampDb.toStringAsFixed(1)} dB',
      '${pal.muted('Фильтры:')} Нормализация=${controller.normalizeLoudness ? "ВКЛ" : "ВЫКЛ"} • Обрезка тишины=${controller.trimSilence ? "ВКЛ" : "ВЫКЛ"}',
      '',
    ];
    for (var i = 0; i < 10; i++) {
      final g = controller.eqGains[i];
      final filled = ((g + 12.0) / 24.0 * 18).round().clamp(0, 18);
      final bar = '${pal.primary('█' * filled)}${pal.dim('░' * (18 - filled))}';
      final sign = g >= 0 ? '+' : '';
      lines.add(
        '${pal.secondary((i + 1).toString().padLeft(2))}. ${kEqualizerLabels[i].padRight(4)} [$bar] ${pal.bright('$sign${g.toStringAsFixed(1)} dB')}',
      );
    }
    CliConsole.box(lines, palette: pal, title: 'Эквалайзер (10 полос)');
  }

  void _cmdTheme(List<String> rawArgs) {
    final isJson = _isJsonMode(rawArgs);
    final args = _stripJsonFlag(rawArgs);
    if (args.isEmpty) {
      if (isJson) {
        stdout.writeln(
          jsonEncode({
            'theme': controller.designTheme.storageValue,
            'label': controller.designTheme.label,
            'available': [
              for (final t in CliDesignTheme.values)
                {'id': t.storageValue, 'label': t.label},
            ],
          }),
        );
      } else {
        stdout.writeln(
          pal.primary(
            'Тема: ${controller.designTheme.label} (/theme glass | synthwave | oled | amber | chameleon)',
          ),
        );
      }
      return;
    }
    final next = CliDesignTheme.fromInput(args.first);
    controller.setTheme(next);
    if (isJson) {
      stdout.writeln(
        jsonEncode({'theme': next.storageValue, 'label': next.label}),
      );
      return;
    }
    stdout.writeln(pal.ok('Тема переключена: ${next.label}'));
    _printBanner();
  }

  void _cmdProfile(List<String> args) {
    if (args.isEmpty) {
      stdout.writeln(
        pal.primary('Профиль: ${controller.profile.label} (/profile standard | personal | cli)'),
      );
      return;
    }
    final next = LibraryProfile.fromInput(args.first);
    if (next == null) {
      stdout.writeln(pal.warn('Укажите: standard | personal | cli'));
      return;
    }
    controller.switchProfile(next);
    stdout.writeln(pal.ok('Профиль переключён на ${next.label} (${controller.db.getAllTracks().length} треков).'));
  }

  void _printRemoteTracksList(
    List<RemoteTrack> tracks, {
    required String title,
    List<String> extraHeader = const [],
    bool crimson = false,
  }) {
    if (tracks.isEmpty) {
      stdout.writeln(pal.warn('Треки не найдены.'));
      return;
    }
    final lines = <String>[
      ...extraHeader,
      for (var i = 0; i < tracks.length; i++) _formatRemoteTrackLine(i + 1, tracks[i]),
      pal.dim('Действия: 1..N слушать • d 1 скачать • n 1 следующим • q 1 в очередь • /download all'),
    ];
    CliConsole.box(lines, palette: pal, title: title, crimsonBorder: crimson);
  }

  String _formatRemoteTrackLine(int num, RemoteTrack t) {
    final badge = t.isRestoredTrack
        ? pal.crimson(' [ВОССТАНОВЛЕН]')
        : (t.isUncensoredReplacement ? pal.crimson(' [БЕЗ ЦЕНЗУРЫ]') : '');
    final reason =
        t.waveReason != null ? pal.dim(' • ${t.waveReason}') : '';
    final dur = t.durationMs > 0 ? ' ${pal.muted(t.formattedDuration)}' : '';
    return '${pal.secondary(num.toString().padLeft(2))}. ${pal.bright('${t.artist} — ${t.title}')}$dur$badge$reason';
  }

  void _printLocalTracksList(List<Track> tracks, {required String title}) {
    if (tracks.isEmpty) {
      stdout.writeln(pal.muted('Список пуст.'));
      return;
    }
    final favs = controller.db.loadFavoriteIds();
    final cap = tracks.take(40).toList();
    final lines = <String>[
      for (var i = 0; i < cap.length; i++)
        '${pal.secondary((i + 1).toString().padLeft(2))}. ${favs.contains(cap[i].id) ? pal.crimson('♥ ') : ''}${pal.bright('${cap[i].artist} — ${cap[i].title}')} ${pal.muted('${cap[i].formattedDuration} • ${cap[i].isCdLdac ? "LDAC" : "${cap[i].bitrateKbps ?? 320}k"}')}',
      if (tracks.length > 40)
        pal.dim('... и ещё ${tracks.length - 40} (фильтр: /library <текст>)'),
      pal.dim('Действия: 1..N слушать • f 1 избранное • n 1 следующим • q 1 в очередь'),
    ];
    CliConsole.box(lines, palette: pal, title: title);
  }

  void _printHelp(String? topic) {
    CliConsole.box(
      [
        pal.primary('ВОСПРОИЗВЕДЕНИЕ И ОЧЕРЕДЬ', bold: true),
        '  /play [запрос|#]   Запуск трека       /pause /resume /stop  Пауза / Сессия / Стоп',
        '  /next /prev        След / Пред трек   /seek <мм:сс|+15|-10> Перемотка',
        '  /vol <0..100>      Громкость          /mute [on|off]        Без звука',
        '  /speed <0.5..2.5>  Скорость           /repeat <off|one|all> /shuffle',
        '  /ab [a|b|clear]    A-B повтор         /sleep <мин|end|off>  Таймер сна',
        '  /crossfade <0..12> Кроссфейд          /specs                Спеки потока',
        '  /queue /jump <#>   Очередь            /lyrics [live]        Текст песни',
        '  /lyrics-offset <мс|reset>             Сдвиг синхронных субтитров LRCLIB',
        '',
        pal.primary('ПОИСК, АРТИСТЫ, NO CENSURE И ВОЛНА', bold: true),
        '  /search [--src auto|ym|vk|yt|sc|archive] <запрос>   Поиск (также /ym, /vk, /vk-my)',
        '  /artists <имя>  | /artist <имя|#>             Карточка + удалённые альбомы',
        '  /album <#>                                    Открыть альбом + восст. треков',
        '  /playlists-remote <запрос>                    Плейлисты YouTube & Deezer',
        '  /wave [all|discovery|familiar|energetic|chill] + /dislike',
        '  /quality <ldac|ldac+|nocensure|standard>',
        '',
        pal.primary('БИБЛИОТЕКА, ИМПОРТ/ЭКСПОРТ, ЭКВАЛАЙЗЕР И СИСТЕМА', bold: true),
        '  /download <#|album|all|запрос>   /import <путь>      /library [фильтр]',
        '  /fav [add|remove|#]              /history            /dedup (удалить дубли)',
        '  /playlists                       /playlist <create|open|play|add|rename|delete>',
        '  /export-playlist <id|#|"имя"> <файл.m3u8|.json>      /import-playlist <файл> [имя]',
        '  /stats [today|week|month|all]    /storage [clean|upgrade]',
        '  /doctor                          /update [--apply]   Флаг --json для JSON-вывода',
        '  /eq [list|on|off|<id>|band <1-10> <dB>|preamp <dB>|norm|trim|save <имя>]',
        '  /theme <glass|synthwave|oled|amber|chameleon>        /profile <standard|personal|cli>',
      ],
      palette: pal,
      title: 'Справка Shirokiy CLI v$cliVersion',
    );
  }

  Map<String, dynamic> _trackToJson(Track t) => <String, dynamic>{
        'id': t.id,
        'title': t.title,
        'artist': t.artist,
        'album': t.album,
        'filePath': t.filePath,
        'artworkPath': t.artworkPath,
        'durationMs': t.durationMs,
        'bitrateKbps': t.bitrateKbps,
        'sourceUrl': t.sourceUrl,
        'isRemote': t.isRemote,
        'isStreamUrl': t.isStreamUrl,
        'isCdLdac': t.isCdLdac,
        'addedAt': t.addedAt.toUtc().toIso8601String(),
      };

  Map<String, dynamic> _remoteTrackToJson(RemoteTrack t) => <String, dynamic>{
        'id': t.id,
        'title': t.title,
        'artist': t.artist,
        'album': t.album,
        'durationMs': t.durationMs,
        'artworkUrl': t.artworkUrl,
        'sourceId': t.sourceId,
        'pageUrl': t.pageUrl,
        'isRestoredTrack': t.isRestoredTrack,
        'isUncensoredReplacement': t.isUncensoredReplacement,
        'waveReason': t.waveReason,
      };

  Map<String, dynamic> _playlistToJson(Playlist p) => <String, dynamic>{
        'id': p.id,
        'name': p.name,
        'description': p.description,
        'artworkPath': p.artworkPath,
        'trackCount': p.trackCount,
        'createdAt': p.createdAt.toUtc().toIso8601String(),
        'updatedAt': p.updatedAt.toUtc().toIso8601String(),
      };
}

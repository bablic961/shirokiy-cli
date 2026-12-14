import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:shirokiy_cli/src/cli/player_controller.dart';
import 'package:shirokiy_cli/src/cli/repl_shell.dart';
import 'package:shirokiy_cli/src/core/models.dart';
import 'package:shirokiy_cli/src/terminal/win_console.dart';
import 'package:shirokiy_cli/src/terminal/win_tui_input.dart';
import 'package:shirokiy_cli/src/tui/shirokiy_tui.dart';

const String kCliVersion = '2.2.0';

Future<void> main(List<String> rawArgs) async {
  await runZonedGuarded(
    () => _runMain(rawArgs),
    (Object error, StackTrace stack) {
      _logCrash(error, stack);
    },
  );
}

void _logCrash(Object error, StackTrace stack) {
  try {
    final base = Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['TEMP'] ??
        Directory.systemTemp.path;
    final dir = Directory('$base${Platform.pathSeparator}ShirokiyCLI');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final logFile = File('${dir.path}${Platform.pathSeparator}crash.log');
    logFile.writeAsStringSync(
      '[${DateTime.now().toIso8601String()}] UNHANDLED: $error\n$stack\n\n',
      mode: FileMode.append,
      flush: true,
    );
  } catch (_) {}
}

Future<void> _runMain(List<String> rawArgs) async {
  CliConsole.init();

  final parser = ArgParser(allowTrailingOptions: false)
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Показать справку.')
    ..addFlag('version', abbr: 'v', negatable: false, help: 'Версия Shirokiy CLI.')
    ..addOption(
      'profile',
      abbr: 'p',
      help: 'Профиль БД: standard (по умолчанию), personal, cli.',
      defaultsTo: 'standard',
    )
    ..addOption(
      'quality',
      abbr: 'q',
      help: 'Качество: ldac, ldac+, nocensure, standard.',
    )
    ..addOption(
      'theme',
      abbr: 't',
      help: 'Тема интерфейса: glass, synthwave, oled, amber, chameleon.',
    )
    ..addFlag(
      'repl',
      negatable: false,
      help: 'Классический построчный режим REPL вместо Studio 4.0 TUI.',
    )
    ..addFlag(
      'json',
      negatable: false,
      help: 'Вывод результатов команд в машиночитаемом формате JSON.',
    )
    ..addFlag(
      'terminal',
      negatable: false,
      help: 'Запустить в собственном окне «Shirokiy Terminal» (звук работает при стриме терминала в Discord).',
    )
    ..addFlag(
      'discord',
      negatable: false,
      help: 'Открыть окно «Shirokiy Terminal» для трансляции со звуком в Discord.',
    )
    ..addFlag(
      'psx',
      negatable: false,
      help: 'Запустить сразу в режиме 3D PSX CD-плеера и полки с альбомами (F5).',
    )
    ..addFlag(
      'vinyl',
      negatable: false,
      help: 'Запустить сразу в режиме 3D винилового проигрывателя и пластинок (F6).',
    );

  late ArgResults parsed;
  try {
    parsed = parser.parse(rawArgs);
  } catch (e) {
    stderr.writeln('Ошибка аргументов: $e');
    _printTopHelp(parser);
    exitCode = 64;
    return;
  }

  final jsonOutput = parsed['json'] == true;

  if (parsed['version'] == true) {
    if (jsonOutput) {
      stdout.writeln(
        jsonEncode({
          'name': 'shirokiy_cli',
          'version': kCliVersion,
          'edition': 'Studio 4.0',
        }),
      );
    } else {
      stdout.writeln('shirokiy CLI v$kCliVersion (Shirokiy Player Studio 4.0)');
    }
    return;
  }

  if (parsed['help'] == true) {
    _printTopHelp(parser);
    return;
  }

  final profile = LibraryProfile.fromInput(parsed['profile'] as String?) ??
      LibraryProfile.standard;
  final quality = AudioQualityMode.fromInput(parsed['quality'] as String?);
  final themeOpt = parsed['theme'] != null
      ? CliDesignTheme.fromInput(parsed['theme'] as String?)
      : null;

  final controller = PlayerController(
    initialProfile: profile,
    overrideQuality: quality,
    overrideTheme: themeOpt,
  );
  final shell = ReplShell(controller, jsonOutput: jsonOutput);

  try {
    final rest = parsed.rest;
    if (rest.isEmpty) {
      if (parsed['terminal'] == true || parsed['discord'] == true) {
        await ShirokiyTui(
          controller,
          shell,
          startDiscordWindow: true,
          standaloneWindow:
              parsed['terminal'] == true || !WinTuiInput.isInteractiveTty,
          startPsxCdMode: parsed['psx'] == true,
          startPsxVinylMode: parsed['vinyl'] == true,
        ).run();
      } else if (parsed['repl'] != true && WinTuiInput.isInteractiveTty) {
        await ShirokiyTui(
          controller,
          shell,
          startPsxCdMode: parsed['psx'] == true,
          startPsxVinylMode: parsed['vinyl'] == true,
        ).run();
      } else {
        await shell.runRepl();
      }
      return;
    }

    // One-shot CLI command mode (`shirokiy search "..."`, `shirokiy play "..."`, etc.)
    final cmdLine = rest
        .map((a) => (a.isEmpty || a.contains(' ') || a.contains('\t')) ? '"$a"' : a)
        .join(' ');
    await shell.executeLine(cmdLine);

    // If the one-shot command started playback (e.g. `shirokiy play "..."`,
    // `shirokiy wave`, or `shirokiy resume`), keep playing cleanly until queue
    // ends or the user stops/quits.
    final rawSub = rest.first.toLowerCase();
    final sub = rawSub.startsWith('/') ? rawSub.substring(1) : rawSub;
    if (!jsonOutput &&
        (sub == 'play' ||
            sub == 'p' ||
            sub == 'wave' ||
            sub == 'resume' ||
            sub == 'r') &&
        (controller.isPlaying || controller.isResolving) &&
        controller.currentTrack != null) {
      await _waitForOneShotPlayback(controller, shell);
    }
  } finally {
    controller.dispose();
  }
}

Future<void> _waitForOneShotPlayback(
  PlayerController controller,
  ReplShell shell,
) async {
  final pal = shell.pal;
  final completer = Completer<void>();
  late final StreamSubscription<ProcessSignal> sigSub;
  sigSub = ProcessSignal.sigint.watch().listen((_) {
    controller.stop();
    if (!completer.isCompleted) completer.complete();
  });

  WinTuiInput? input;
  var rawAttached = false;
  if (WinTuiInput.isInteractiveTty) {
    input = WinTuiInput();
    rawAttached = input.attach();
  }

  Timer? poll;
  var manuallyPaused = false;
  var tick = 0;

  void finish() {
    if (!completer.isCompleted) completer.complete();
  }

  String buildStatusLine() {
    final maxW = (CliConsole.width - 2).clamp(48, 112);
    final t = controller.currentTrack;
    final spin = (controller.isResolving || controller.isBuffering)
        ? '${pal.warn(CliConsole.spinnerFrame(tick))} '
        : '';
    final icon = controller.isPlaying ? pal.ok('▶') : pal.warn('⏸');
    final timePart = controller.isLiveStream
        ? pal.ok('LIVE')
        : '${pal.bright(formatDurationMs(controller.positionMs))}/${pal.muted(formatDurationMs(controller.durationMs))}';
    final meter = CliConsole.volumeMeter(
      controller.volume,
      pal,
      muted: controller.isMuted,
      bars: 6,
    );
    final fixedW = CliConsole.visibleLength('$spin$icon  $timePart  $meter');
    final barW = (maxW - fixedW - 2).clamp(12, 36);
    final bar = CliConsole.gradientProgressBar(
      controller.positionMs,
      controller.durationMs,
      pal,
      width: barW,
      bufferedMs: controller.bufferedMs,
      live: controller.isLiveStream,
      frameTick: tick,
    );
    if (t != null) {
      final stateGlyph = controller.isPlaying ? '▶' : '⏸';
      CliConsole.setWindowTitle('$stateGlyph ${t.artist} — ${t.title} • Shirokiy CLI');
    }
    return CliConsole.fitVisible(' $spin$icon $bar $timePart  $meter', maxW);
  }

  try {
    if (rawAttached && input != null) {
      stdout.writeln(
        pal.dim(
          '  Управление: Space пауза • n/b трек • ←/→ ±5с • +/- громк. • m mute • q/Ctrl+C выход',
        ),
      );
      stdout.write('\r${buildStatusLine()}');

      poll = Timer.periodic(const Duration(milliseconds: 120), (_) {
        tick++;
        final events = <TuiKeyEvent>[
          ...input!.pollKeys(),
          if (controller.globalMediaKeys) ...input.pollGlobalMediaKeys(),
        ];

        for (final ev in events) {
          final normChar = ev.char != null
              ? WinTuiInput.normalizeHotkeyRuToEn(ev.char!)
              : null;
          if (ev.key == TuiKey.ctrlC ||
              ev.key == TuiKey.escape ||
              ev.key == TuiKey.mediaStop ||
              normChar == 'q' ||
              normChar == 'Q') {
            controller.stop();
            finish();
            return;
          }
          if (ev.key == TuiKey.mediaPlayPause || normChar == ' ') {
            controller.togglePlayPause();
            manuallyPaused = !controller.isPlaying && controller.currentTrack != null;
          } else if (ev.key == TuiKey.mediaNext ||
              normChar == 'n' ||
              normChar == 'N') {
            manuallyPaused = false;
            unawaited(controller.next().catchError((Object _) {}));
          } else if (ev.key == TuiKey.mediaPrev ||
              normChar == 'b' ||
              normChar == 'B') {
            manuallyPaused = false;
            unawaited(controller.previous().catchError((Object _) {}));
          } else if (ev.key == TuiKey.left) {
            controller.seekMs(controller.positionMs - 5000);
          } else if (ev.key == TuiKey.right) {
            controller.seekMs(controller.positionMs + 5000);
          } else if (normChar == '+' || normChar == '=') {
            controller.setVolume(controller.volume + 0.05);
          } else if (normChar == '-' || normChar == '_') {
            controller.setVolume(controller.volume - 0.05);
          } else if (normChar == 'm' || normChar == 'M') {
            controller.toggleMute();
          }
        }

        if (controller.isPlaying) {
          manuallyPaused = false;
        }
        if (controller.currentTrack == null ||
            (!manuallyPaused &&
                !controller.isPlaying &&
                !controller.isResolving)) {
          finish();
          return;
        }

        stdout.write('\r${buildStatusLine()}');
      });
    } else {
      stdout.writeln(
        pal.dim('Воспроизведение активно. Нажмите Ctrl+C чтобы остановить и выйти.'),
      );
      poll = Timer.periodic(const Duration(seconds: 2), (_) {
        tick++;
        if (!controller.isPlaying && !controller.isResolving) {
          finish();
          return;
        }
        stdout.write('\r${buildStatusLine()}');
      });
    }

    await completer.future;
  } finally {
    poll?.cancel();
    input?.detach();
    await sigSub.cancel();
    stdout.writeln();
  }
}

void _printTopHelp(ArgParser parser) {
  stdout.writeln('''
SHIROKIY CLI v$kCliVersion (Studio 4.0) — Терминальный музыкальный плеер (cmd.exe & PowerShell)

Использование:
  shirokiy [флаги]                 Запуск интерактивного Studio 4.0 TUI (или REPL при --repl)
  shirokiy <команда> [аргументы]   Разовый запуск команды в терминале

Флаги:
${parser.usage}

Примеры:
  shirokiy                                      Интерактивный Studio 4.0 TUI (Ctrl+K палитра, Ctrl+F поиск, мышь)
  shirokiy --terminal                           Собственный «Shirokiy Terminal» (звук при стриме в Discord)
  shirokiy --discord                            То же, что --terminal / открытие окна «Shirokiy Terminal»
  shirokiy --repl                               Классический построчный REPL (/команды)
  shirokiy -p personal -t chameleon             Профиль Personal + динамическая тема из обложки трека
  shirokiy -q nocensure play "KSB muzic Отчим"  Играть с живым управлением (Space, n/b, ←/→, +/-, m, q)
  shirokiy resume                               Продолжить прошлую сохранённую сессию
  shirokiy doctor                               Проверка DLL, утилит, БД, аудиоустройств и терминала
  shirokiy --json stats                         Статистика прослушиваний в JSON
  shirokiy export-playlist 1 mix.m3u8           Экспорт плейлиста в M3U8 или JSON
  shirokiy import-playlist mix.m3u8 "Mix"       Импорт плейлиста из M3U8/JSON
  shirokiy update                               Проверить обновления на GitHub (--apply для установки)
''');
}

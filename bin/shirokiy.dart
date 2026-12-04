import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';
import 'package:shirokiy_cli/src/cli/player_controller.dart';
import 'package:shirokiy_cli/src/cli/repl_shell.dart';
import 'package:shirokiy_cli/src/core/models.dart';
import 'package:shirokiy_cli/src/terminal/win_console.dart';
import 'package:shirokiy_cli/src/terminal/win_tui_input.dart';
import 'package:shirokiy_cli/src/tui/shirokiy_tui.dart';

const String kCliVersion = '1.0.0';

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

  final parser = ArgParser()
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
      help: 'Тема интерфейса: glass или synthwave.',
    )
    ..addFlag(
      'repl',
      negatable: false,
      help: 'Классический построчный режим REPL вместо Studio TUI.',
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

  if (parsed['version'] == true) {
    stdout.writeln('shirokiy CLI v$kCliVersion (Shirokiy Player Terminal Studio)');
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
  final shell = ReplShell(controller);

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
        ).run();
      } else if (parsed['repl'] != true && WinTuiInput.isInteractiveTty) {
        await ShirokiyTui(controller, shell).run();
      } else {
        await shell.runRepl();
      }
      return;
    }

    // One-shot CLI command mode (`shirokiy search "..."`, `shirokiy play "..."`, etc.)
    final cmdLine = rest.map((a) => a.contains(' ') ? '"$a"' : a).join(' ');
    await shell.executeLine(cmdLine);

    // If the one-shot command started playback (e.g. `shirokiy play "..."` or
    // `shirokiy wave`), keep playing cleanly until queue ends or Ctrl+C!
    final sub = rest.first.toLowerCase();
    if ((sub == 'play' || sub == 'p' || sub == 'wave') &&
        controller.isPlaying &&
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
  stdout.writeln(
    pal.dim('Воспроизведение активно. Нажмите Ctrl+C чтобы остановить и выйти.'),
  );
  final completer = Completer<void>();
  late final StreamSubscription<ProcessSignal> sigSub;
  sigSub = ProcessSignal.sigint.watch().listen((_) {
    controller.stop();
    if (!completer.isCompleted) completer.complete();
  });

  final poll = Timer.periodic(const Duration(seconds: 2), (_) {
    if (!controller.isPlaying && !controller.isResolving) {
      if (!completer.isCompleted) completer.complete();
      return;
    }
    final bar = CliConsole.progressBar(
      controller.positionMs,
      controller.durationMs,
      pal,
      width: 24,
    );
    stdout.write(
      '\r  $bar ${formatDurationMs(controller.positionMs)} / ${formatDurationMs(controller.durationMs)}  ',
    );
  });

  await completer.future;
  stdout.writeln();
  poll.cancel();
  await sigSub.cancel();
}

void _printTopHelp(ArgParser parser) {
  stdout.writeln('''
SHIROKIY CLI v$kCliVersion — Терминальный музыкальный плеер (cmd.exe & PowerShell)

Использование:
  shirokiy [флаги]                 Запуск интерактивного Studio TUI (или REPL при --repl)
  shirokiy <команда> [аргументы]   Разовый запуск команды в терминале

Флаги:
${parser.usage}

Примеры:
  shirokiy --terminal                           Собственный «Shirokiy Terminal» (звук при стриме в Discord)
  shirokiy                                      Интерактивный Studio TUI (8 вкладок, обложки, радио, настройки)
  shirokiy --discord                            То же, что --terminal / открытие окна «Shirokiy Terminal»
  shirokiy --repl                               Классический построчный REPL (/команды)
  shirokiy -p personal -t synthwave             Запуск с профилем Personal и темой Synthwave
  shirokiy -q nocensure play "KSB muzic Отчим"  Играть удалённый/без цензуры трек
  shirokiy -q nocensure artist "KSB muzic"      Карточка артиста с удалёнными альбомами
  shirokiy search "Daft Punk"                   Поиск треков
  shirokiy wave                                 Запустить Мою волну
  shirokiy download "Кишлак"                    Скачать трек в CD (LDAC) -> 320k
  shirokiy stats                                Статистика прослушиваний
  shirokiy eq list                              Список 30 пресетов эквалайзера
''');
}

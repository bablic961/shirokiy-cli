import 'dart:io';

import 'package:path/path.dart' as p;

/// Locates `yt-dlp.exe`, `ffmpeg.exe`, and `ffprobe.exe` next to
/// `shirokiy.exe`, in `E:\shirokiy_player\bin`, or on system `PATH`.
class CliBinaryLocator {
  CliBinaryLocator._();

  static final Map<String, String?> _cache = {};

  static Future<String?> find(String toolName) async {
    if (_cache.containsKey(toolName)) return _cache[toolName];

    final exeName = Platform.isWindows && !toolName.endsWith('.exe')
        ? '$toolName.exe'
        : toolName;
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final candidates = <String>[
      p.join(exeDir, 'bin', exeName),
      p.join(exeDir, exeName),
      p.join(r'E:\shirokiy_cli\bin', exeName),
      p.join(r'E:\shirokiy_player\bin', exeName),
      p.join(r'E:\shirokiy_player_personal\bin', exeName),
    ];

    for (final c in candidates) {
      if (File(c).existsSync()) {
        _cache[toolName] = c;
        return c;
      }
    }

    try {
      final res = await Process.run(
        Platform.isWindows ? 'where' : 'which',
        [exeName],
      );
      if (res.exitCode == 0) {
        final lines = (res.stdout as String)
            .split(RegExp(r'[\r\n]+'))
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty);
        for (final line in lines) {
          if (File(line).existsSync()) {
            _cache[toolName] = line;
            return line;
          }
        }
      }
    } catch (_) {}

    _cache[toolName] = null;
    return null;
  }
}

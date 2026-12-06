import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/models.dart';

/// Atomically exports current playback state to `now_playing.json` and
/// `now_playing.txt` for OBS, Discord Rich Presence, and external widgets.
class NowPlayingExporter {
  NowPlayingExporter({String? overrideDir}) : _overrideDir = overrideDir;

  final String? _overrideDir;

  String resolveOutputDir() {
    final override = _overrideDir;
    if (override != null && override.trim().isNotEmpty) {
      return override.trim();
    }
    final localAppData = Platform.environment['LOCALAPPDATA'];
    if (localAppData != null && localAppData.trim().isNotEmpty) {
      return p.join(localAppData.trim(), 'ShirokiyCLI');
    }
    final home = Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'];
    if (home != null && home.trim().isNotEmpty) {
      return p.join(home.trim(), '.shirokiy_cli');
    }
    return p.join(Directory.systemTemp.path, 'ShirokiyCLI');
  }

  String get jsonPath => p.join(resolveOutputDir(), 'now_playing.json');
  String get txtPath => p.join(resolveOutputDir(), 'now_playing.txt');

  void write({
    Track? track,
    required bool isPlaying,
    int positionMs = 0,
    int durationMs = 0,
    String? streamLabel,
    String? liveIcyTitle,
  }) {
    if (track == null) {
      clear();
      return;
    }

    final cleanIcy = liveIcyTitle?.trim();
    final hasIcy = cleanIcy != null && cleanIcy.isNotEmpty;

    final String quality;
    if (track.isStreamUrl) {
      quality = (track.album != null && track.album!.trim().isNotEmpty)
          ? track.album!.trim()
          : (streamLabel?.trim().isNotEmpty == true
              ? streamLabel!.trim()
              : 'LIVE');
    } else if (streamLabel != null && streamLabel.trim().isNotEmpty) {
      quality = streamLabel.trim();
    } else if (track.isCdLdac) {
      quality = 'CD (LDAC) ${track.bitrateKbps ?? 990} kbps';
    } else {
      quality = '${track.bitrateKbps ?? 320} kbps';
    }

    final payload = <String, dynamic>{
      'title': track.title,
      'artist': track.artist,
      'album': track.album,
      'isPlaying': isPlaying,
      'positionMs': positionMs < 0 ? 0 : positionMs,
      'durationMs': durationMs < 0 ? 0 : durationMs,
      'streamLabel': streamLabel,
      'liveIcyTitle': hasIcy ? cleanIcy : null,
      'quality': quality,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    };

    final txtLine = track.isStreamUrl
        ? (hasIcy ? 'LIVE: ${track.title} — $cleanIcy' : 'LIVE: ${track.title}')
        : '${track.artist} — ${track.title}';

    _atomicWriteString(
      jsonPath,
      const JsonEncoder.withIndent('  ').convert(payload),
    );
    _atomicWriteString(txtPath, txtLine);
  }

  void clear() {
    final payload = <String, dynamic>{
      'title': null,
      'artist': null,
      'album': null,
      'isPlaying': false,
      'positionMs': 0,
      'durationMs': 0,
      'streamLabel': null,
      'liveIcyTitle': null,
      'quality': null,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    };
    _atomicWriteString(
      jsonPath,
      const JsonEncoder.withIndent('  ').convert(payload),
    );
    _atomicWriteString(txtPath, '');
  }

  void _atomicWriteString(String targetPath, String content) {
    final target = File(targetPath);
    final dir = target.parent;
    try {
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
    } catch (_) {
      return;
    }

    final tmpPath =
        '$targetPath.tmp.$pid.${DateTime.now().microsecondsSinceEpoch}';
    final tmp = File(tmpPath);
    try {
      tmp.writeAsStringSync(content, flush: true);
      try {
        tmp.renameSync(targetPath);
      } catch (_) {
        try {
          target.writeAsStringSync(content, flush: true);
        } catch (_) {}
        try {
          if (tmp.existsSync()) tmp.deleteSync();
        } catch (_) {}
      }
    } catch (_) {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
    }
  }
}

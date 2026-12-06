import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'equalizer_presets.dart';

// C signatures for libmpv-2.dll
typedef _MpvCreateNative = Pointer<Void> Function();
typedef _MpvCreate = Pointer<Void> Function();
typedef _MpvInitNative = Int32 Function(Pointer<Void> ctx);
typedef _MpvInit = int Function(Pointer<Void> ctx);
typedef _MpvTerminateNative = Void Function(Pointer<Void> ctx);
typedef _MpvTerminate = void Function(Pointer<Void> ctx);
typedef _MpvFreeNative = Void Function(Pointer<Void> data);
typedef _MpvFree = void Function(Pointer<Void> data);
typedef _MpvSetOptStrNative = Int32 Function(
  Pointer<Void> ctx,
  Pointer<Utf8> name,
  Pointer<Utf8> data,
);
typedef _MpvSetOptStr = int Function(
  Pointer<Void> ctx,
  Pointer<Utf8> name,
  Pointer<Utf8> data,
);
typedef _MpvSetPropStrNative = Int32 Function(
  Pointer<Void> ctx,
  Pointer<Utf8> name,
  Pointer<Utf8> data,
);
typedef _MpvSetPropStr = int Function(
  Pointer<Void> ctx,
  Pointer<Utf8> name,
  Pointer<Utf8> data,
);
typedef _MpvGetPropStrNative = Pointer<Utf8> Function(
  Pointer<Void> ctx,
  Pointer<Utf8> name,
);
typedef _MpvGetPropStr = Pointer<Utf8> Function(
  Pointer<Void> ctx,
  Pointer<Utf8> name,
);
typedef _MpvSetPropNative = Int32 Function(
  Pointer<Void> ctx,
  Pointer<Utf8> name,
  Int32 format,
  Pointer<Void> data,
);
typedef _MpvSetProp = int Function(
  Pointer<Void> ctx,
  Pointer<Utf8> name,
  int format,
  Pointer<Void> data,
);
typedef _MpvGetPropNative = Int32 Function(
  Pointer<Void> ctx,
  Pointer<Utf8> name,
  Int32 format,
  Pointer<Void> data,
);
typedef _MpvGetProp = int Function(
  Pointer<Void> ctx,
  Pointer<Utf8> name,
  int format,
  Pointer<Void> data,
);
typedef _MpvCommandNative = Int32 Function(
  Pointer<Void> ctx,
  Pointer<Pointer<Utf8>> args,
);
typedef _MpvCommand = int Function(
  Pointer<Void> ctx,
  Pointer<Pointer<Utf8>> args,
);

/// Headless pure-Dart audio engine powered directly by `libmpv-2.dll` via
/// `dart:ffi`. Zero Flutter runtime required.
class MpvFfiEngine {
  MpvFfiEngine._({
    required DynamicLibrary lib,
    required Pointer<Void> ctx,
    required this.dllPath,
  })  : _ctx = ctx,
        _mpvTerminate =
            lib.lookupFunction<_MpvTerminateNative, _MpvTerminate>('mpv_terminate_destroy'),
        _mpvFree = lib.lookupFunction<_MpvFreeNative, _MpvFree>('mpv_free'),
        _mpvSetPropStr = lib.lookupFunction<_MpvSetPropStrNative, _MpvSetPropStr>(
          'mpv_set_property_string',
        ),
        _mpvGetPropStr = lib.lookupFunction<_MpvGetPropStrNative, _MpvGetPropStr>(
          'mpv_get_property_string',
        ),
        _mpvSetProp =
            lib.lookupFunction<_MpvSetPropNative, _MpvSetProp>('mpv_set_property'),
        _mpvGetProp =
            lib.lookupFunction<_MpvGetPropNative, _MpvGetProp>('mpv_get_property'),
        _mpvCommand =
            lib.lookupFunction<_MpvCommandNative, _MpvCommand>('mpv_command');

  static const int _mpvFormatFlag = 3;
  static const int _mpvFormatDouble = 5;

  final Pointer<Void> _ctx;
  final String dllPath;
  final _MpvTerminate _mpvTerminate;
  final _MpvFree _mpvFree;
  final _MpvSetPropStr _mpvSetPropStr;
  final _MpvGetPropStr _mpvGetPropStr;
  final _MpvSetProp _mpvSetProp;
  final _MpvGetProp _mpvGetProp;
  final _MpvCommand _mpvCommand;
  bool _disposed = false;

  static String? locateMpvDll() {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final candidates = <String>[
      p.join(exeDir, 'libmpv-2.dll'),
      p.join(Directory.current.path, 'libmpv-2.dll'),
      r'E:\shirokiy_cli\libmpv-2.dll',
      r'E:\shirokiy_player\libmpv-2.dll',
      r'E:\shirokiy_player_personal\libmpv-2.dll',
      'libmpv-2.dll',
    ];
    for (final c in candidates) {
      if (c == 'libmpv-2.dll' || File(c).existsSync()) {
        return c;
      }
    }
    return null;
  }

  static MpvFfiEngine create() {
    final path = locateMpvDll();
    if (path == null) {
      throw StateError(
        'libmpv-2.dll не найден. Поместите libmpv-2.dll рядом с shirokiy.exe или в E:\\shirokiy_player.',
      );
    }
    final lib = DynamicLibrary.open(path);
    final mpvCreate =
        lib.lookupFunction<_MpvCreateNative, _MpvCreate>('mpv_create');
    final mpvInit =
        lib.lookupFunction<_MpvInitNative, _MpvInit>('mpv_initialize');
    final setOpt = lib.lookupFunction<_MpvSetOptStrNative, _MpvSetOptStr>(
      'mpv_set_option_string',
    );

    final ctx = mpvCreate();
    if (ctx == nullptr) {
      throw StateError('Не удалось создать контекст libmpv');
    }

    void opt(String k, String v) {
      final kp = k.toNativeUtf8();
      final vp = v.toNativeUtf8();
      try {
        setOpt(ctx, kp, vp);
      } finally {
        calloc.free(kp);
        calloc.free(vp);
      }
    }

    // Pure headless audio configuration matching MediaKitAudioEngine defaults.
    opt('vid', 'no');
    opt('vo', 'null');
    opt('audio-display', 'no');
    opt('terminal', 'no');
    opt('msg-level', 'all=fatal');
    opt('user-agent',
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36');
    opt('network-timeout', '15');
    opt('demuxer-max-bytes', '48MiB');
    opt('stream-lavf-o', 'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5');
    opt('ao', 'wasapi,openal,winmm');
    opt('audio-client-name', 'Shirokiy Player');
    opt('audio-exclusive', 'no');
    opt('audio-channels', 'stereo');
    opt('audio-buffer', '0.5');
    opt('audio-format', 'float');
    opt('audio-resample-cutoff', '0.98');
    opt('gapless-audio', 'yes');
    opt('keep-open', 'yes');

    final initCode = mpvInit(ctx);
    if (initCode < 0) {
      throw StateError('Ошибка инициализации libmpv: код $initCode');
    }

    return MpvFfiEngine._(lib: lib, ctx: ctx, dllPath: path);
  }

  void setPropertyString(String name, String value) {
    if (_disposed) return;
    final np = name.toNativeUtf8();
    final vp = value.toNativeUtf8();
    try {
      _mpvSetPropStr(_ctx, np, vp);
    } finally {
      calloc.free(np);
      calloc.free(vp);
    }
  }

  String? getPropertyString(String name) {
    if (_disposed) return null;
    final np = name.toNativeUtf8();
    try {
      final res = _mpvGetPropStr(_ctx, np);
      if (res == nullptr) return null;
      try {
        return _decodeCStringSafe(res);
      } finally {
        _mpvFree(res.cast<Void>());
      }
    } catch (_) {
      return null;
    } finally {
      calloc.free(np);
    }
  }

  /// Safely decodes a NUL-terminated C string allowing malformed/non-UTF-8
  /// bytes (such as CP1251 Russian radio ICY titles or legacy ID3 tags)
  /// without throwing [FormatException].
  static String _decodeCStringSafe(Pointer<Utf8> ptr) {
    final raw = ptr.cast<Uint8>();
    var len = 0;
    while (len < 65536 && raw[len] != 0) {
      len++;
    }
    if (len == 0) return '';
    final bytes = raw.asTypedList(len);
    return utf8.decode(bytes, allowMalformed: true);
  }

  void setFlag(String name, bool value) {
    if (_disposed) return;
    final np = name.toNativeUtf8();
    final ptr = calloc<Int32>();
    ptr.value = value ? 1 : 0;
    try {
      _mpvSetProp(_ctx, np, _mpvFormatFlag, ptr.cast<Void>());
    } finally {
      calloc.free(np);
      calloc.free(ptr);
    }
  }

  bool getFlag(String name) {
    if (_disposed) return false;
    final np = name.toNativeUtf8();
    final ptr = calloc<Int32>();
    try {
      final rc = _mpvGetProp(_ctx, np, _mpvFormatFlag, ptr.cast<Void>());
      if (rc < 0) return false;
      return ptr.value != 0;
    } finally {
      calloc.free(np);
      calloc.free(ptr);
    }
  }

  void setDouble(String name, double value) {
    if (_disposed) return;
    final np = name.toNativeUtf8();
    final ptr = calloc<Double>();
    ptr.value = value;
    try {
      _mpvSetProp(_ctx, np, _mpvFormatDouble, ptr.cast<Void>());
    } finally {
      calloc.free(np);
      calloc.free(ptr);
    }
  }

  double? getDouble(String name) {
    if (_disposed) return null;
    final np = name.toNativeUtf8();
    final ptr = calloc<Double>();
    try {
      final rc = _mpvGetProp(_ctx, np, _mpvFormatDouble, ptr.cast<Void>());
      if (rc < 0) return null;
      return ptr.value;
    } finally {
      calloc.free(np);
      calloc.free(ptr);
    }
  }

  int command(List<String> args) {
    if (_disposed) return -1;
    final ptrs = args.map((a) => a.toNativeUtf8()).toList();
    final arr = calloc<Pointer<Utf8>>(ptrs.length + 1);
    for (var i = 0; i < ptrs.length; i++) {
      arr[i] = ptrs[i];
    }
    arr[ptrs.length] = nullptr;
    try {
      return _mpvCommand(_ctx, arr);
    } finally {
      for (final p in ptrs) {
        calloc.free(p);
      }
      calloc.free(arr);
    }
  }

  void open(String uriOrPath, {bool autoPlay = true}) {
    final lower = uriOrPath.toLowerCase();
    if (lower.contains('hitmotop.com')) {
      setPropertyString(
        'http-header-fields',
        'Referer: https://rus.hitmotop.com/',
      );
    } else if (lower.contains('monochrome.st')) {
      setPropertyString(
        'http-header-fields',
        'Origin: https://monochrome.st,Referer: https://monochrome.st/',
      );
    } else if (lower.contains('tabs-vs-spaces.wtf')) {
      setPropertyString(
        'http-header-fields',
        'Origin: https://monochrome.tf,Referer: https://monochrome.tf/',
      );
    } else {
      setPropertyString('http-header-fields', '');
    }

    setFlag('pause', !autoPlay);
    final rc = command(['loadfile', uriOrPath, 'replace']);
    if (rc < 0) {
      throw StateError('libmpv loadfile error ($rc) для $uriOrPath');
    }
  }

  void play() => setFlag('pause', false);
  void pause() => setFlag('pause', true);
  void stop() => command(['stop']);

  void seekMs(int ms) {
    final sec = (ms / 1000.0).clamp(0.0, 86400.0);
    command(['seek', sec.toStringAsFixed(3), 'absolute']);
  }

  void setVolume(double zeroToOne) {
    setDouble('volume', (zeroToOne.clamp(0.0, 1.0) * 100.0));
  }

  void setSpeed(double rate) {
    setDouble('speed', rate.clamp(0.5, 2.5));
  }

  void setEqualizer({
    required bool enabled,
    required List<double> bandGainsDb,
    double preampDb = 0.0,
    bool normalizeLoudness = false,
    bool trimSilence = false,
  }) {
    final af = buildMpvAudioFilterGraph(
      enabled: enabled,
      bandGainsDb: bandGainsDb,
      preampDb: preampDb,
      normalizeLoudness: normalizeLoudness,
      trimSilence: trimSilence,
    );
    setPropertyString('af', af);
  }

  List<({String name, String description})> listAudioDevices() {
    const fallback = [(name: 'auto', description: 'Авто (система)')];
    if (_disposed) return fallback;
    final raw = getPropertyString('audio-device-list');
    if (raw == null || raw.trim().isEmpty) return fallback;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return fallback;
      final out = <({String name, String description})>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final name = item['name']?.toString().trim() ?? '';
        if (name.isEmpty) continue;
        final desc = item['description']?.toString().trim() ?? '';
        out.add((
          name: name,
          description: desc.isNotEmpty ? desc : name,
        ));
      }
      return out.isEmpty ? fallback : out;
    } catch (_) {
      return fallback;
    }
  }

  void setAudioDevice(String deviceName) {
    final target = deviceName.trim().isEmpty ? 'auto' : deviceName.trim();
    setPropertyString('audio-device', target);
  }

  void setWasapiExclusive(bool enabled) {
    setPropertyString('audio-exclusive', enabled ? 'yes' : 'no');
  }

  void setAudioBackend(String backend) {
    final target = backend.trim().toLowerCase() == 'openal'
        ? 'openal,wasapi,winmm'
        : 'wasapi,openal,winmm';
    setPropertyString('ao', target);
  }

  int? get positionMsOrNull {
    final sec = getDouble('time-pos');
    if (sec == null || sec.isNaN || sec < 0) return null;
    return (sec * 1000).round();
  }

  int get positionMs => positionMsOrNull ?? 0;
  int get durationMs {
    final d = getDouble('duration');
    if (d == null || !d.isFinite || d < 0) return 0;
    return (d * 1000).round();
  }

  bool get isPaused => getFlag('pause');
  bool get isIdle => getFlag('idle-active');
  bool get isEof => getFlag('eof-reached');

  bool get isBuffering {
    if (_disposed) return false;
    try {
      if (getFlag('paused-for-cache')) return true;
      return !isPaused && !isIdle && !isEof && getFlag('core-idle');
    } catch (_) {
      return false;
    }
  }

  int get cacheDurationMs {
    if (_disposed) return 0;
    try {
      final sec = getDouble('demuxer-cache-duration');
      if (sec == null || !sec.isFinite) return 0;
      return (sec * 1000).round().clamp(0, 3600000);
    } catch (_) {
      return 0;
    }
  }

  double? get audioBitrateKbps {
    if (_disposed) return null;
    try {
      final bps = getDouble('audio-bitrate');
      if (bps != null && bps.isFinite && bps > 0) {
        return bps / 1000.0;
      }
      final raw = getPropertyString('audio-bitrate');
      if (raw != null) {
        final parsed = double.tryParse(raw.trim());
        if (parsed != null && parsed.isFinite && parsed > 0) {
          return parsed / 1000.0;
        }
      }
    } catch (_) {}
    return null;
  }

  void setMuted(bool muted) {
    if (_disposed) return;
    setFlag('mute', muted);
  }
  int? get sampleRateHz => getDouble('audio-params/samplerate')?.round();
  String? get audioCodec => getPropertyString('audio-codec-name');
  String? get fileFormat => getPropertyString('file-format');
  int? get bitrateKbps {
    final bps = getDouble('audio-bitrate');
    if (bps == null || bps <= 0) return null;
    return (bps / 1000.0).round();
  }

  AudioSpecsSnapshot readSpecs() {
    return AudioSpecsSnapshot(
      codec: audioCodec,
      format: fileFormat,
      sampleRateHz: sampleRateHz,
      bitrateKbps: bitrateKbps,
      channelCount: getPropertyString('audio-params/channel-count'),
      sampleFormat: getPropertyString('audio-params/format'),
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _mpvTerminate(_ctx);
  }
}

class AudioSpecsSnapshot {
  const AudioSpecsSnapshot({
    this.codec,
    this.format,
    this.sampleRateHz,
    this.bitrateKbps,
    this.channelCount,
    this.sampleFormat,
  });

  final String? codec;
  final String? format;
  final int? sampleRateHz;
  final int? bitrateKbps;
  final String? channelCount;
  final String? sampleFormat;
}

/// Core data entities and settings enums shared across `shirokiy_cli`.
library;

enum AudioQualityMode {
  standard,
  ldac,
  ldacPlus,
  noCensure;

  bool get usesCdLdac =>
      this == AudioQualityMode.ldac ||
      this == AudioQualityMode.ldacPlus ||
      this == AudioQualityMode.noCensure;

  bool get isStrictLdacPlus => this == AudioQualityMode.ldacPlus;
  bool get isNoCensure => this == AudioQualityMode.noCensure;

  String get label => switch (this) {
        AudioQualityMode.standard => '320k Standard',
        AudioQualityMode.ldac => 'CD (LDAC)',
        AudioQualityMode.ldacPlus => 'LDAC+ (Строгий)',
        AudioQualityMode.noCensure => 'No Censure',
      };

  String get shortBadge => switch (this) {
        AudioQualityMode.standard => '320K',
        AudioQualityMode.ldac => 'LDAC',
        AudioQualityMode.ldacPlus => 'LDAC+',
        AudioQualityMode.noCensure => 'NO CEN',
      };

  String get storageValue => switch (this) {
        AudioQualityMode.standard => 'standard',
        AudioQualityMode.ldac => 'ldac',
        AudioQualityMode.ldacPlus => 'ldac_plus',
        AudioQualityMode.noCensure => 'no_censure',
      };

  static AudioQualityMode? fromInput(String? raw) {
    final s = raw?.trim().toLowerCase();
    return switch (s) {
      'standard' || 'std' || '320' || '320k' || '0' || 'false' =>
        AudioQualityMode.standard,
      'ldac' || 'cd' || '1' || 'true' => AudioQualityMode.ldac,
      'ldac+' || 'ldac_plus' || 'ldacplus' || 'strict' || '2' =>
        AudioQualityMode.ldacPlus,
      'no_censure' ||
      'nocensure' ||
      'nocen' ||
      'no-censure' ||
      'no censure' ||
      'explicit' ||
      '3' =>
        AudioQualityMode.noCensure,
      _ => null,
    };
  }
}

enum RepeatMode {
  off,
  one,
  all;

  String get label => switch (this) {
        RepeatMode.off => 'Выкл',
        RepeatMode.one => 'Трек',
        RepeatMode.all => 'Очередь',
      };

  static RepeatMode? fromInput(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'off' || 'none' || '0' => RepeatMode.off,
      'one' || 'track' || '1' => RepeatMode.one,
      'all' || 'queue' || 'on' => RepeatMode.all,
      _ => null,
    };
  }
}

enum CliDesignTheme {
  liquidGlass,
  synthwave,
  oledMidnight,
  amberHifi,
  chameleon;

  String get label => switch (this) {
        CliDesignTheme.liquidGlass => 'Liquid Glass',
        CliDesignTheme.synthwave => 'Neon Synthwave',
        CliDesignTheme.oledMidnight => 'OLED Midnight',
        CliDesignTheme.amberHifi => 'Amber Hi-Fi',
        CliDesignTheme.chameleon => 'Chameleon Cover',
      };

  String get storageValue => switch (this) {
        CliDesignTheme.liquidGlass => 'liquid_glass',
        CliDesignTheme.synthwave => 'synthwave',
        CliDesignTheme.oledMidnight => 'oled_midnight',
        CliDesignTheme.amberHifi => 'amber_hifi',
        CliDesignTheme.chameleon => 'chameleon',
      };

  CliDesignTheme get next {
    const vals = CliDesignTheme.values;
    return vals[(index + 1) % vals.length];
  }

  static CliDesignTheme fromInput(String? raw) {
    final s = raw?.trim().toLowerCase() ?? '';
    if (s.contains('oled') || s.contains('midnight')) {
      return CliDesignTheme.oledMidnight;
    }
    if (s.contains('amber') ||
        s.contains('hifi') ||
        s.contains('hi-fi') ||
        s.contains('tube')) {
      return CliDesignTheme.amberHifi;
    }
    if (s.contains('chameleon') || s.contains('cover') || s == 'auto') {
      return CliDesignTheme.chameleon;
    }
    if (s.contains('synth') || s == 'neon') {
      return CliDesignTheme.synthwave;
    }
    return CliDesignTheme.liquidGlass;
  }
}

enum WaveMood {
  balanced,
  discovery,
  familiar,
  energetic,
  chill;

  String get label => switch (this) {
        WaveMood.balanced => 'Баланс',
        WaveMood.discovery => 'Открытия',
        WaveMood.familiar => 'Любимое',
        WaveMood.energetic => 'Энергия',
        WaveMood.chill => 'Чилл',
      };

  static WaveMood? fromInput(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      '' || 'all' || 'balanced' || 'баланс' => WaveMood.balanced,
      'discovery' || 'new' || 'discover' || 'открытия' => WaveMood.discovery,
      'familiar' || 'fav' || 'loved' || 'любимое' => WaveMood.familiar,
      'energetic' || 'energy' || 'rock' || 'энергия' => WaveMood.energetic,
      'chill' || 'lofi' || 'calm' || 'чилл' => WaveMood.chill,
      _ => null,
    };
  }
}

enum ListeningStatsPeriod {
  today,
  week,
  month,
  all;

  String get label => switch (this) {
        ListeningStatsPeriod.today => 'Сегодня',
        ListeningStatsPeriod.week => '7 дней',
        ListeningStatsPeriod.month => '30 дней',
        ListeningStatsPeriod.all => 'Всё время',
      };

  Duration? get window => switch (this) {
        ListeningStatsPeriod.today => const Duration(hours: 24),
        ListeningStatsPeriod.week => const Duration(days: 7),
        ListeningStatsPeriod.month => const Duration(days: 30),
        ListeningStatsPeriod.all => null,
      };

  static ListeningStatsPeriod fromInput(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'today' || 'day' || '1d' || 'сегодня' => ListeningStatsPeriod.today,
      'week' || '7d' || 'неделя' => ListeningStatsPeriod.week,
      'month' || '30d' || 'месяц' => ListeningStatsPeriod.month,
      _ => ListeningStatsPeriod.all,
    };
  }
}

enum LibraryProfile {
  standard,
  personal,
  cli;

  String get label => switch (this) {
        LibraryProfile.standard => 'Standard',
        LibraryProfile.personal => 'Personal',
        LibraryProfile.cli => 'CLI Isolated',
      };

  String get dbFileName => switch (this) {
        LibraryProfile.standard => 'auralis_library.db',
        LibraryProfile.personal => 'shirokiy_personal.db',
        LibraryProfile.cli => 'shirokiy_cli.db',
      };

  static LibraryProfile? fromInput(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'standard' || 'std' || 'default' || 'main' => LibraryProfile.standard,
      'personal' || 'per' || 'p' => LibraryProfile.personal,
      'cli' || 'isolated' => LibraryProfile.cli,
      _ => null,
    };
  }
}

class Track {
  const Track({
    required this.id,
    required this.title,
    required this.artist,
    required this.filePath,
    required this.addedAt,
    this.album,
    this.artworkPath,
    this.durationMs = 0,
    this.bitrateKbps,
    this.sourceUrl,
  });

  final String id;
  final String title;
  final String artist;
  final String? album;
  final String filePath;
  final String? artworkPath;
  final int durationMs;
  final int? bitrateKbps;
  final String? sourceUrl;
  final DateTime addedAt;

  bool get isRemote => filePath.startsWith('resolve://');

  bool get isStreamUrl =>
      filePath.startsWith('http://') || filePath.startsWith('https://');

  bool get isCdLdac => (bitrateKbps ?? 0) >= 600;

  String get formattedDuration => formatDurationMs(durationMs);

  Track copyWith({
    String? title,
    String? artist,
    String? album,
    String? filePath,
    String? artworkPath,
    int? durationMs,
    int? bitrateKbps,
    String? sourceUrl,
  }) {
    return Track(
      id: id,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      filePath: filePath ?? this.filePath,
      artworkPath: artworkPath ?? this.artworkPath,
      durationMs: durationMs ?? this.durationMs,
      bitrateKbps: bitrateKbps ?? this.bitrateKbps,
      sourceUrl: sourceUrl ?? this.sourceUrl,
      addedAt: addedAt,
    );
  }
}

class Playlist {
  const Playlist({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
    this.description,
    this.artworkPath,
    this.trackCount = 0,
  });

  final String id;
  final String name;
  final String? description;
  final String? artworkPath;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int trackCount;
}

class AudioStreamInfo {
  const AudioStreamInfo({
    required this.url,
    required this.codec,
    required this.extension,
    required this.bitrateKbps,
    this.sizeBytes,
    this.isCdQuality = false,
    this.qualityLabel,
    this.sampleRateHz,
    this.bitDepth,
  });

  final String url;
  final String codec;
  final String extension;
  final int bitrateKbps;
  final int? sizeBytes;
  final bool isCdQuality;
  final String? qualityLabel;
  final int? sampleRateHz;
  final int? bitDepth;

  bool get isLossless =>
      isCdQuality ||
      bitrateKbps >= 600 ||
      extension.toLowerCase() == 'flac' ||
      extension.toLowerCase() == 'wav' ||
      codec.toLowerCase() == 'alac';

  String get displayLabel {
    if (isLossless) {
      final sr = sampleRateHz != null
          ? ' ${(sampleRateHz! / 1000).toStringAsFixed(sampleRateHz! % 1000 == 0 ? 0 : 1)}kHz'
          : '';
      final bd = bitDepth != null ? ' $bitDepth-bit' : '';
      return 'CD (LDAC)$bd$sr ($bitrateKbps kbps)';
    }
    return '${codec.toUpperCase()} $bitrateKbps kbps';
  }

  int get qualityScore {
    if (isLossless) return 10000 + bitrateKbps;
    final codecBonus = switch (codec.toLowerCase()) {
      'opus' || 'mp3' || 'aac' || 'mp4a' || 'm4a' => 40,
      _ => 10,
    };
    return bitrateKbps * 10 + codecBonus;
  }
}

class RemoteTrack {
  const RemoteTrack({
    required this.id,
    required this.title,
    required this.artist,
    required this.sourceId,
    required this.pageUrl,
    this.album,
    this.durationMs = 0,
    this.artworkUrl,
    this.streams = const [],
    this.isRestoredTrack = false,
    this.isUncensoredReplacement = false,
    this.waveReason,
  });

  final String id;
  final String title;
  final String artist;
  final String? album;
  final int durationMs;
  final String? artworkUrl;
  final String sourceId;
  final String pageUrl;
  final List<AudioStreamInfo> streams;
  final bool isRestoredTrack;
  final bool isUncensoredReplacement;
  final String? waveReason;

  AudioStreamInfo? get bestStream {
    if (streams.isEmpty) return null;
    final sorted = List<AudioStreamInfo>.from(streams)
      ..sort((a, b) => b.qualityScore.compareTo(a.qualityScore));
    return sorted.first;
  }

  String get formattedDuration => formatDurationMs(durationMs);

  Track toQueuedTrack({String? fallbackAlbum, String? fallbackArt}) {
    final art = (artworkUrl != null && artworkUrl!.trim().isNotEmpty)
        ? artworkUrl!.trim()
        : (fallbackArt != null && fallbackArt.trim().isNotEmpty
            ? fallbackArt.trim()
            : null);
    return Track(
      id: 'remote_$id',
      title: title,
      artist: artist,
      album: album ?? fallbackAlbum,
      filePath: 'resolve://$sourceId|$pageUrl',
      artworkPath: art,
      durationMs: durationMs,
      sourceUrl: pageUrl,
      addedAt: DateTime.now(),
    );
  }
}

class RemoteArtist {
  const RemoteArtist({
    required this.id,
    required this.name,
    required this.sourceId,
    this.pictureUrl,
    this.albumCount = 0,
    this.fanCount = 0,
  });

  final String id;
  final String name;
  final String sourceId;
  final String? pictureUrl;
  final int albumCount;
  final int fanCount;
}

class RemoteAlbum {
  const RemoteAlbum({
    required this.id,
    required this.title,
    required this.artistName,
    required this.sourceId,
    this.coverUrl,
    this.releaseDate,
    this.recordType = 'album',
    this.trackCount = 0,
    this.isRestoredAlbum = false,
  });

  final String id;
  final String title;
  final String artistName;
  final String sourceId;
  final String? coverUrl;
  final String? releaseDate;
  final String recordType;
  final int trackCount;
  final bool isRestoredAlbum;

  bool get isSingleOrEp {
    final t = recordType.toLowerCase();
    return t == 'single' || t == 'ep';
  }

  String get releaseYear =>
      (releaseDate != null && releaseDate!.length >= 4)
          ? releaseDate!.substring(0, 4)
          : '';

  String get typeLabel => switch (recordType.toLowerCase()) {
        'single' => 'Сингл',
        'ep' => 'EP',
        'compile' => 'Сборник',
        _ => 'Альбом',
      };
}

class RemotePlaylist {
  const RemotePlaylist({
    required this.id,
    required this.title,
    required this.author,
    required this.sourceId,
    required this.url,
    this.coverUrl,
    this.trackCount = 0,
  });

  final String id;
  final String title;
  final String author;
  final String sourceId;
  final String url;
  final String? coverUrl;
  final int trackCount;
}

class TopTrackStat {
  const TopTrackStat({
    required this.trackId,
    required this.title,
    required this.artist,
    required this.playCount,
    required this.totalMs,
  });

  final String trackId;
  final String title;
  final String artist;
  final int playCount;
  final int totalMs;
}

class TopArtistStat {
  const TopArtistStat({
    required this.artist,
    required this.playCount,
    required this.totalMs,
  });

  final String artist;
  final int playCount;
  final int totalMs;
}

class ListeningStats {
  const ListeningStats({
    required this.totalPlays,
    required this.uniqueTracks,
    required this.totalDurationMs,
    required this.topTracks,
    required this.topArtists,
  });

  final int totalPlays;
  final int uniqueTracks;
  final int totalDurationMs;
  final List<TopTrackStat> topTracks;
  final List<TopArtistStat> topArtists;
}

String formatDurationMs(int ms) {
  if (ms <= 0) return '0:00';
  final totalSec = (ms ~/ 1000).clamp(0, 86400);
  final h = totalSec ~/ 3600;
  final m = (totalSec % 3600) ~/ 60;
  final s = totalSec % 60;
  if (h > 0) {
    return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
  return '$m:${s.toString().padLeft(2, '0')}';
}

String pluralRu(int count, String one, String few, String many) {
  final n = count.abs() % 100;
  final n1 = n % 10;
  if (n > 10 && n < 20) return '$count $many';
  if (n1 > 1 && n1 < 5) return '$count $few';
  if (n1 == 1) return '$count $one';
  return '$count $many';
}

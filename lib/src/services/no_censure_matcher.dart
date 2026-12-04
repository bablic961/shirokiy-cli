import '../core/models.dart';

/// Shared matching, scoring, and query-expansion helpers for **No Censure**
/// mode across tracks and album restorations.
class NoCensureMatcher {
  NoCensureMatcher._();

  static const _censoredMarkers = <String>[
    'clean version',
    'clean edit',
    '(clean)',
    '[clean]',
    'radio edit',
    'radio version',
    'censored',
    'цензура',
    'зацензурено',
    'без мата',
    'edited version',
    '(edited)',
    '[edited]',
    'tv edit',
    'broadcast edit',
    'cut version',
    'kidz bop',
    'pg version',
  ];

  static const _uncensoredMarkers = <String>[
    'без цензуры',
    'uncensored',
    'no censure',
    'explicit',
    'с матом',
    'до цензуры',
    'оригинал',
    'original version',
    'unreleased',
    'удаленный',
    'удалённый',
    'удален',
    'удалён',
    'deleted',
    'перезалив',
    'reupload',
    'слив',
    'старая версия',
    'old version',
    'полная версия',
    'full version',
  ];

  static final _cyrillicRe = RegExp(r'[а-яА-ЯёЁ]');

  static bool hasCyrillic(String text) => _cyrillicRe.hasMatch(text);

  static bool looksCensored(String text) {
    final lower = text.toLowerCase();
    for (final marker in _censoredMarkers) {
      if (lower.contains(marker)) return true;
    }
    return RegExp(r'(?:^|[\s\-\(\[])clean(?:$|[\s\-\)\]])').hasMatch(lower);
  }

  static bool looksUncensoredOrDeleted(String text) {
    final lower = text.toLowerCase();
    for (final marker in _uncensoredMarkers) {
      if (lower.contains(marker)) return true;
    }
    return false;
  }

  static String stripCensoredMarkers(String raw) {
    final cleaned = raw
        .replaceAll(
          RegExp(
            r'\s*[\(\[][^\)\]]*(clean|radio\s*edit|radio\s*version|censored|edited|tv\s*edit|broadcast\s*edit|cut\s*version|pg\s*version|цензур\w*|зацензурен\w*|без\s*мата)[^\)\]]*[\)\]]',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(
            r'\s*[-–—]\s*(clean(\s+version|\s+edit)?|radio\s*(edit|version)|censored|edited(\s+version)?|цензура|без\s*мата)\s*$',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isEmpty ? raw.trim() : cleaned;
  }

  static double scoreAdjustment({
    required String title,
    String? artist,
    bool? explicitFlag,
    required String targetQuery,
  }) {
    final targetLower = targetQuery.toLowerCase();
    final combined = artist == null ? title : '$title $artist';
    var delta = 0.0;

    if (explicitFlag == true) delta += 0.55;
    if (looksUncensoredOrDeleted(combined)) delta += 0.70;
    if (looksCensored(combined) && !looksCensored(targetLower)) delta -= 1.35;
    return delta;
  }

  static List<String> buildUncensoredQueries({
    required String artist,
    required String title,
  }) {
    final cleanArtist = _stripNoise(artist);
    final cleanTitle = _stripNoise(title);
    final base = [
      if (cleanArtist.isNotEmpty) cleanArtist,
      if (cleanTitle.isNotEmpty) cleanTitle,
    ].join(' ').trim();
    if (base.isEmpty) return const [];

    final cyrillic = hasCyrillic(base);
    final variants = <String>{};
    if (cyrillic) {
      variants.add('$base без цензуры');
      variants.add('$base оригинал');
      variants.add('$base uncensored');
    } else {
      variants.add('$base explicit');
      variants.add('$base uncensored');
      variants.add('$base без цензуры');
    }
    variants.add(base);
    return variants.toList(growable: false);
  }

  static List<RemoteTrack> rankSearchResults(
    List<RemoteTrack> tracks,
    String query,
  ) {
    if (tracks.length <= 1) return tracks;

    final indexed = <({RemoteTrack track, double score, int order})>[];
    final queryTokens = _tokenize(query);

    for (var i = 0; i < tracks.length; i++) {
      final t = tracks[i];
      var score = scoreAdjustment(
        title: t.title,
        artist: t.artist,
        targetQuery: query,
      );

      if (queryTokens.isNotEmpty) {
        final hayTokens = _tokenize('${t.artist} ${t.title}');
        final matched = queryTokens.where(hayTokens.contains).length;
        score += (matched / queryTokens.length) * 1.4;
      }

      if (t.id.startsWith('sc_') || t.id.startsWith('hm_')) {
        score += 0.18;
      }
      score -= i * 0.008;

      indexed.add((track: t, score: score, order: i));
    }

    indexed.sort((a, b) {
      final cmp = b.score.compareTo(a.score);
      return cmp != 0 ? cmp : a.order.compareTo(b.order);
    });
    return indexed.map((e) => e.track).toList(growable: false);
  }

  static String _stripNoise(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower.isEmpty ||
        lower == 'локальный трек' ||
        lower == 'неизвестный исполнитель') {
      return '';
    }
    return raw
        .replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ' ')
        .replaceAll(
          RegExp(
            r'\b(feat\.?|ft\.?|prod\.?|official|audio|video)\b',
            caseSensitive: false,
          ),
          ' ',
        )
        .replaceAll(RegExp(r'[^a-zA-Zа-яА-ЯёЁ0-9\s\-]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static Set<String> _tokenize(String raw) {
    final cleaned = raw
        .toLowerCase()
        .replaceAll('ё', 'е')
        .replaceAll(RegExp(r'[^a-zа-я0-9]+'), ' ')
        .trim();
    if (cleaned.isEmpty) return const {};
    return cleaned.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toSet();
  }
}

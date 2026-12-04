import '../core/models.dart';
import 'no_censure_matcher.dart';

/// Strict track identity matcher used across `CdLdacResolver` (NetEase, Joox,
/// Monochrome, HiFi mirrors, Deezer Lossless, Internet Archive) and
/// `CatalogService` (YouTube / SoundCloud stream resolution) to prevent playing
/// a wrong track, cover, remix, or different artist.
class TrackMatchScorer {
  TrackMatchScorer._();

  static const Map<String, List<String>> artistAliases = {
    'плм': ['полматери', 'polmateri'],
    'полматери': ['плм', 'polmateri'],
    'монеточка': ['monetochka'],
    'пошлая молли': ['poshlaya molly'],
    'валентин стрыкало': ['valentin strykalo'],
    'слава кпсс': ['slava kpss', 'гнойный'],
    'серега пират': ['serega pirat'],
    'папин олимпос': ['papin olympos', 'papin olimpos'],
    'кишлак': ['kishlak'],
    'три дня дождя': ['tri dnya dozhdya'],
    'порнофильмы': ['pornofilmy'],
    'конец солнечных дней': ['konets solnechnykh dney'],
    'кино': ['kino', 'виктор цой', 'viktor tsoi'],
    'виктор цой': ['кино', 'kino', 'viktor tsoi'],
    'король и шут': ['киш', 'korol i shut'],
    'киш': ['король и шут', 'korol i shut'],
    'земфира': ['zemfira'],
    'нойз мс': ['noize mc', 'ноиз мс'],
    'ноиз мс': ['noize mc', 'нойз мс'],
    'noize mc': ['нойз мс', 'ноиз мс'],
    'скриптонит': ['skriptonit', 'scriptonite'],
    'оксимирон': ['oxxxymiron'],
    'oxxxymiron': ['оксимирон'],
    'лсп': ['lsp'],
    'моргенштерн': ['morgenshtern'],
    'ксб музик': ['ksb muzic'],
    'ksb muzic': ['ксб музик'],
    'лида': ['lida'],
    'lida': ['лида'],
    'баста': ['basta'],
    'мукка': ['mukka'],
    'нервы': ['nervy'],
    'сплин': ['splean', 'splin'],
    'би-2': ['bi-2', 'би 2', 'bi 2'],
    'би 2': ['би-2', 'bi-2', 'bi 2'],
    'ддт': ['ddt'],
    'ария': ['aria'],
    'ленинград': ['leningrad'],
    'тату': ['tatu', 't.a.t.u.'],
    't.a.t.u.': ['тату', 'tatu'],
  };

  static const Set<String> _noiseTokens = {
    'official',
    'audio',
    'video',
    'music',
    'lyric',
    'lyrics',
    'hd',
    'hq',
    '4k',
    'remastered',
    'remaster',
    'explicit',
    'clean',
    'version',
    'original',
    'single',
    'album',
    'feat',
    'ft',
    'prod',
    'клип',
    'аудио',
    'текст',
    'официальный',
    'премьера',
    'трек',
  };

  static const List<String> _unwantedVersionTags = [
    'remix',
    'ремикс',
    'slowed',
    'sped up',
    'speed up',
    'nightcore',
    'reverb',
    '8d',
    'karaoke',
    'караоке',
    'instrumental',
    'инструментал',
    'минус',
    'минусовка',
    'cover',
    'кавер',
    'tribute',
    'mashup',
    'мэшап',
    'type beat',
    'live',
    'концерт',
    'acoustic',
    'акустика',
    'piano version',
    'guitar cover',
    'bass boosted',
    'earrape',
    'parody',
    'пародия',
    'ai cover',
  ];

  /// Returns a match score (`>= 2.0` is a verified match; `< 0` means rejected).
  ///
  /// [allowArtistInTitle] should be `true` for YouTube/SoundCloud uploads where
  /// the channel name may be a re-uploader and the real artist appears inside
  /// the video title (e.g. `"Кино - Группа крови"`).
  static double scoreCandidate({
    required RemoteTrack target,
    required String candTitle,
    required String candArtist,
    int candDurationMs = 0,
    bool allowArtistInTitle = false,
    bool noCensure = false,
    bool explicitFlag = false,
    int rankIndex = 0,
  }) {
    final expectFull = target.durationMs == 0 || target.durationMs >= 55000;
    if (expectFull && candDurationMs > 0 && candDurationMs < 45000) {
      return -1.0;
    }

    // Hard duration sanity guard when both durations are known.
    var durationDeltaScore = 0.0;
    if (target.durationMs > 15000 && candDurationMs > 15000) {
      final diffSec = (target.durationMs - candDurationMs).abs() / 1000.0;
      final ratio = diffSec / (target.durationMs / 1000.0);
      if (diffSec > 45 && ratio > 0.30) {
        return -1.0;
      }
      if (diffSec <= 6) {
        durationDeltaScore = 0.40;
      } else if (diffSec <= 14) {
        durationDeltaScore = 0.15;
      } else if (diffSec > 25) {
        durationDeltaScore = -0.35;
      }
    }

    final wantTitleRaw = normalizeTokens(target.title);
    final wantTitlePhon = normalizeTokens(phoneticKey(target.title));
    if (wantTitleRaw.isEmpty) return -1.0;

    final rawArtist = target.artist.trim();
    final isRealArtist = rawArtist.isNotEmpty &&
        rawArtist.toLowerCase() != 'локальный трек' &&
        rawArtist.toLowerCase() != 'неизвестный исполнитель' &&
        rawArtist.toLowerCase() != 'неизвестный' &&
        rawArtist.toLowerCase() != 'unknown artist';

    final wantArtistVariants = <Set<String>>[];
    if (isRealArtist) {
      wantArtistVariants.add(normalizeTokens(rawArtist));
      wantArtistVariants.add(normalizeTokens(phoneticKey(rawArtist)));
      final aliases = artistAliases[rawArtist.toLowerCase()];
      if (aliases != null) {
        for (final a in aliases) {
          wantArtistVariants.add(normalizeTokens(a));
          wantArtistVariants.add(normalizeTokens(phoneticKey(a)));
        }
      }
      // Split collaborative artists ("Artist A, Artist B", "A & B", "A x B")
      final primaryArtist = rawArtist
          .split(RegExp(r'\s*(?:,|&|feat\.?|ft\.?|x|×)\s*', caseSensitive: false))
          .first
          .trim();
      if (primaryArtist.isNotEmpty && primaryArtist.length >= 2) {
        wantArtistVariants.add(normalizeTokens(primaryArtist));
        wantArtistVariants.add(normalizeTokens(phoneticKey(primaryArtist)));
        final pAliases = artistAliases[primaryArtist.toLowerCase()];
        if (pAliases != null) {
          for (final a in pAliases) {
            wantArtistVariants.add(normalizeTokens(a));
            wantArtistVariants.add(normalizeTokens(phoneticKey(a)));
          }
        }
      }
      wantArtistVariants.removeWhere((s) => s.isEmpty);
    }

    final gotTitleRaw = normalizeTokens(candTitle);
    final gotTitlePhon = normalizeTokens(phoneticKey(candTitle));
    final gotTitleCombined = {...gotTitleRaw, ...gotTitlePhon};

    final gotArtistRaw = normalizeTokens(candArtist);
    final gotArtistPhon = normalizeTokens(phoneticKey(candArtist));
    final gotArtistCombined = {...gotArtistRaw, ...gotArtistPhon};

    final gotArtistSearchPool = allowArtistInTitle
        ? {...gotArtistCombined, ...gotTitleCombined}
        : gotArtistCombined;

    // 1. Strict Title Recall (matched strictly against candidate TITLE!)
    final rRaw =
        wantTitleRaw.where(gotTitleCombined.contains).length / wantTitleRaw.length;
    final rPhon = wantTitlePhon.isEmpty
        ? 0.0
        : wantTitlePhon.where(gotTitleCombined.contains).length /
            wantTitlePhon.length;
    final titleRecall = rRaw > rPhon ? rRaw : rPhon;

    final minTitleRecall = wantTitleRaw.length <= 2 ? 0.99 : 0.72;
    if (titleRecall < minTitleRecall) return -1.0;

    // 2. Title Precision (rejects candidates with lots of unrelated extra words)
    final allWantTokens = <String>{
      ...wantTitleRaw,
      ...wantTitlePhon,
      if (allowArtistInTitle)
        for (final v in wantArtistVariants) ...v,
    };
    final coreCandTitle = gotTitleRaw.where((t) => !_noiseTokens.contains(t)).toList();
    var titlePrecision = 1.0;
    if (coreCandTitle.isNotEmpty) {
      var matched = 0;
      for (final tok in coreCandTitle) {
        if (allWantTokens.contains(tok) ||
            allWantTokens.contains(phoneticKey(tok))) {
          matched++;
        }
      }
      titlePrecision = matched / coreCandTitle.length;
    }
    // For single-word titles (e.g. "Мама"), reject completely different multi-word songs.
    if (wantTitleRaw.length == 1 && !allowArtistInTitle && titlePrecision < 0.45) {
      return -1.0;
    }
    if (!allowArtistInTitle && titlePrecision < 0.30) {
      return -1.0;
    }

    // 3. Strict Artist Match (NO bypass for multi-word titles!)
    var bestArtistRatio = 1.0;
    if (wantArtistVariants.isNotEmpty) {
      bestArtistRatio = 0.0;
      final candArtistPhonStr = phoneticKey(candArtist);
      final candTitlePhonStr = phoneticKey(candTitle);
      for (final variant in wantArtistVariants) {
        final matched = variant.where(gotArtistSearchPool.contains).length;
        var ratio = matched / variant.length;
        // Also allow joined-word match (e.g. "noizemc" vs "noize mc")
        if (ratio < 0.5) {
          final joined = variant.join();
          if (joined.length >= 4 &&
              (candArtistPhonStr.replaceAll(' ', '').contains(joined) ||
                  (allowArtistInTitle &&
                      candTitlePhonStr.replaceAll(' ', '').contains(joined)))) {
            ratio = 0.85;
          }
        }
        if (ratio > bestArtistRatio) bestArtistRatio = ratio;
      }
      if (bestArtistRatio < 0.50) return -1.0;
    }

    // 4. Unwanted version penalties (remix/cover/karaoke/slowed/live/etc.)
    var versionPenalty = 0.0;
    final wantLower = '${target.title} ${target.artist}'.toLowerCase();
    final candLower = '$candTitle $candArtist'.toLowerCase();
    for (final tag in _unwantedVersionTags) {
      if (candLower.contains(tag) && !wantLower.contains(tag)) {
        versionPenalty += 0.85;
      }
    }

    final rankBonus = rankIndex == 0 ? 0.12 : 0.0;
    final noCensureDelta = noCensure
        ? NoCensureMatcher.scoreAdjustment(
            title: candTitle,
            artist: candArtist,
            explicitFlag: explicitFlag,
            targetQuery: target.title,
          )
        : 0.0;

    final score = titleRecall * 2.4 +
        titlePrecision * 0.9 +
        bestArtistRatio * 2.0 +
        durationDeltaScore +
        rankBonus +
        noCensureDelta -
        versionPenalty;

    return score >= 2.2 ? score : -1.0;
  }

  /// Phonetic Cyrillic -> Latin normalization so RU & EN transliterations match
  /// reliably (`Кино` <-> `Kino`, `Нойз МС` <-> `Noize MC`, `Кишлак` <-> `Kishlak`).
  static String phoneticKey(String input) {
    const map = <String, String>{
      'а': 'a', 'б': 'b', 'в': 'v', 'г': 'g', 'д': 'd', 'е': 'e', 'ё': 'e',
      'ж': 'zh', 'з': 'z', 'и': 'i', 'й': 'i', 'к': 'k', 'л': 'l', 'м': 'm',
      'н': 'n', 'о': 'o', 'п': 'p', 'р': 'r', 'с': 's', 'т': 't', 'у': 'u',
      'ф': 'f', 'х': 'h', 'ц': 'c', 'ч': 'ch', 'ш': 'sh', 'щ': 'sh',
      'ъ': '', 'ы': 'i', 'ь': '', 'э': 'e', 'ю': 'iu', 'я': 'ia',
    };
    final buf = StringBuffer();
    for (final rune in input.toLowerCase().runes) {
      final ch = String.fromCharCode(rune);
      buf.write(map[ch] ?? ch);
    }
    return buf
        .toString()
        .replaceAll('kh', 'h')
        .replaceAll('ph', 'f')
        .replaceAll('w', 'v')
        .replaceAll('y', 'i')
        .replaceAll('j', 'i')
        .replaceAll('ts', 'c')
        .replaceAll('x', 'ks')
        .replaceAll('q', 'k')
        .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static Set<String> normalizeTokens(String text) {
    final cleaned = text
        .toLowerCase()
        .replaceAll('ё', 'е')
        .replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ' ')
        .replaceAll(RegExp(r'[^a-zа-я0-9]+'), ' ')
        .trim();
    if (cleaned.isEmpty) return const {};
    return cleaned.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toSet();
  }
}

/// Exact port of all 30 10-band equalizer presets & `lavfi` filter builder
/// from the Shirokiy Player Flutter app.
library;

class EqualizerPreset {
  const EqualizerPreset({
    required this.id,
    required this.name,
    required this.category,
    required this.gains,
    this.preampDb = 0.0,
  });

  final String id;
  final String name;
  final String category;
  final List<double> gains;
  final double preampDb;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'category': category,
        'gains': gains,
        'preampDb': preampDb,
      };

  static EqualizerPreset? fromJson(Map<String, dynamic> map) {
    final id = map['id']?.toString() ?? '';
    final name = map['name']?.toString() ?? '';
    final rawGains = map['gains'];
    if (id.isEmpty || name.isEmpty || rawGains is! List) return null;
    final gains = rawGains
        .whereType<num>()
        .map((n) => n.toDouble().clamp(-12.0, 12.0))
        .toList();
    if (gains.length != kEqualizerFrequenciesHz.length) return null;
    return EqualizerPreset(
      id: id,
      name: name,
      category: (map['category'] ?? 'Свои').toString(),
      gains: gains,
      preampDb: ((map['preampDb'] as num?)?.toDouble() ?? 0.0).clamp(-12.0, 12.0),
    );
  }
}

const kEqualizerFrequenciesHz = <int>[
  31,
  62,
  125,
  250,
  500,
  1000,
  2000,
  4000,
  8000,
  16000,
];

const kEqualizerLabels = <String>[
  '31',
  '62',
  '125',
  '250',
  '500',
  '1K',
  '2K',
  '4K',
  '8K',
  '16K',
];

const kEqualizerPresets = <EqualizerPreset>[
  EqualizerPreset(
    id: 'flat',
    name: 'Плоский (Flat)',
    category: 'Базовые',
    gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
  ),
  EqualizerPreset(
    id: 'bass_boost',
    name: 'Усиление басов',
    category: 'Бас',
    gains: [6, 5.5, 4, 2, 0.5, 0, 0, 0.5, 1, 1],
    preampDb: -1.5,
  ),
  EqualizerPreset(
    id: 'deep_sub_bass',
    name: 'Глубокий суб-бас',
    category: 'Бас',
    gains: [8, 6.5, 4, 1.5, -0.5, -0.5, 0, 0.5, 1.5, 1.5],
    preampDb: -2.0,
  ),
  EqualizerPreset(
    id: 'rock',
    name: 'Рок',
    category: 'Рок и Метал',
    gains: [4.5, 3, 1.5, 0, -1, 0.5, 2.5, 3.5, 4, 3.5],
    preampDb: -1.0,
  ),
  EqualizerPreset(
    id: 'classic_rock',
    name: 'Классический рок',
    category: 'Рок и Метал',
    gains: [3.5, 2.5, 1, 0.5, 0, 1, 2, 3, 3.5, 2.5],
  ),
  EqualizerPreset(
    id: 'metal',
    name: 'Метал',
    category: 'Рок и Метал',
    gains: [5, 4, 2, -1, -2.5, -1, 2.5, 4.5, 5, 4],
    preampDb: -1.5,
  ),
  EqualizerPreset(
    id: 'punk',
    name: 'Панк-рок',
    category: 'Рок и Метал',
    gains: [4, 3.5, 2, 0.5, 1.5, 2, 3, 3.5, 2.5, 1.5],
  ),
  EqualizerPreset(
    id: 'pop',
    name: 'Поп',
    category: 'Поп и Вокал',
    gains: [-1, 1.5, 3, 3.5, 2, 0.5, -0.5, 1, 2, 2.5],
  ),
  EqualizerPreset(
    id: 'hip_hop',
    name: 'Хип-хоп',
    category: 'Рэп и Бас',
    gains: [5.5, 4.5, 2.5, 1, -1, -0.5, 1, 1.5, 2.5, 3],
    preampDb: -1.5,
  ),
  EqualizerPreset(
    id: 'trap',
    name: 'Трэп (Trap)',
    category: 'Рэп и Бас',
    gains: [7, 5.5, 2, -0.5, -1.5, 0, 1.5, 3, 4, 3.5],
    preampDb: -2.0,
  ),
  EqualizerPreset(
    id: 'phonk',
    name: 'Фонк (Phonk)',
    category: 'Рэп и Бас',
    gains: [7.5, 6, 3.5, 0.5, -1, 1, 2.5, 4, 3, 2],
    preampDb: -2.0,
  ),
  EqualizerPreset(
    id: 'electronic',
    name: 'Электроника',
    category: 'Электроника',
    gains: [4.5, 3.5, 1.5, 0, -1.5, 1, 2, 3.5, 4.5, 4],
    preampDb: -1.0,
  ),
  EqualizerPreset(
    id: 'techno',
    name: 'Техно',
    category: 'Электроника',
    gains: [5.5, 4.5, 2.5, 0.5, -1, 0, 2, 3.5, 4, 3],
    preampDb: -1.5,
  ),
  EqualizerPreset(
    id: 'house',
    name: 'Хаус (House)',
    category: 'Электроника',
    gains: [5, 4, 2, 1, 0, 1.5, 2.5, 3, 3.5, 2.5],
    preampDb: -1.0,
  ),
  EqualizerPreset(
    id: 'dnb',
    name: 'Drum & Bass',
    category: 'Электроника',
    gains: [6.5, 5, 2, -0.5, -1, 0.5, 2.5, 4, 4.5, 4],
    preampDb: -1.5,
  ),
  EqualizerPreset(
    id: 'dubstep',
    name: 'Дабстеп',
    category: 'Электроника',
    gains: [7, 6, 3.5, 1, -1.5, 1, 3, 3.5, 4, 3],
    preampDb: -2.0,
  ),
  EqualizerPreset(
    id: 'synthwave',
    name: 'Синтвейв',
    category: 'Электроника',
    gains: [4, 3, 2, 0.5, 1, 2, 3, 3.5, 4.5, 4],
    preampDb: -1.0,
  ),
  EqualizerPreset(
    id: 'lofi',
    name: 'Lo-Fi Chill',
    category: 'Атмосфера',
    gains: [3, 3.5, 2.5, 1.5, 0.5, -0.5, -1.5, -2.5, -3.5, -4],
  ),
  EqualizerPreset(
    id: 'jazz',
    name: 'Джаз',
    category: 'Инструментал',
    gains: [2.5, 2, 1, 1.5, -0.5, 0, 1.5, 2.5, 3, 3],
  ),
  EqualizerPreset(
    id: 'blues',
    name: 'Блюз',
    category: 'Инструментал',
    gains: [2.5, 3, 2, 1.5, 0.5, 1, 1.5, 2, 1.5, 1],
  ),
  EqualizerPreset(
    id: 'classical',
    name: 'Классика',
    category: 'Инструментал',
    gains: [3.5, 2.5, 1.5, 0.5, 0, 0, 0.5, 2, 3, 3.5],
  ),
  EqualizerPreset(
    id: 'acoustic',
    name: 'Акустика',
    category: 'Инструментал',
    gains: [2, 1.5, 1, 1, 1.5, 1.5, 2, 2.5, 3, 2],
  ),
  EqualizerPreset(
    id: 'indie',
    name: 'Инди',
    category: 'Рок и Метал',
    gains: [2.5, 2, 1, 0, 0.5, 1.5, 2.5, 3, 2.5, 1.5],
  ),
  EqualizerPreset(
    id: 'rnb_soul',
    name: 'R&B / Соул',
    category: 'Поп и Вокал',
    gains: [4, 4.5, 2.5, 1, -0.5, 0.5, 2, 2.5, 3, 2.5],
    preampDb: -1.0,
  ),
  EqualizerPreset(
    id: 'vocal_boost',
    name: 'Чистый вокал',
    category: 'Поп и Вокал',
    gains: [-2, -1.5, -0.5, 1.5, 3.5, 4.5, 4, 2.5, 1, 0],
  ),
  EqualizerPreset(
    id: 'podcast',
    name: 'Подкаст / Речь',
    category: 'Поп и Вокал',
    gains: [-4, -3, -1, 2, 4, 4.5, 3.5, 1.5, -1, -2],
  ),
  EqualizerPreset(
    id: 'club',
    name: 'Клуб',
    category: 'Устройства',
    gains: [5, 4.5, 3, 1, 0, 1.5, 2.5, 3, 3.5, 3],
    preampDb: -1.5,
  ),
  EqualizerPreset(
    id: 'live_concert',
    name: 'Концертный зал',
    category: 'Атмосфера',
    gains: [3, 2.5, 1.5, 0.5, 1, 2, 3, 3.5, 3, 2],
  ),
  EqualizerPreset(
    id: 'car_audio',
    name: 'В машине',
    category: 'Устройства',
    gains: [4.5, 4, 2, -1, -1.5, 0, 2, 3.5, 4, 3.5],
    preampDb: -1.0,
  ),
  EqualizerPreset(
    id: 'headphones_clarity',
    name: 'Наушники (Hi-Fi)',
    category: 'Устройства',
    gains: [2.5, 2, 0.5, 0, 0.5, 1, 2, 3, 3.5, 4],
  ),
];

String buildMpvAudioFilterGraph({
  required bool enabled,
  required List<double> bandGainsDb,
  double preampDb = 0.0,
  bool normalizeLoudness = false,
  bool trimSilence = false,
}) {
  final filters = <String>[];
  if (enabled) {
    if (preampDb.abs() >= 0.1) {
      filters.add('volume=${preampDb.clamp(-12.0, 12.0).toStringAsFixed(1)}dB');
    }
    final count = bandGainsDb.length < kEqualizerFrequenciesHz.length
        ? bandGainsDb.length
        : kEqualizerFrequenciesHz.length;
    for (var i = 0; i < count; i++) {
      final gain = bandGainsDb[i].clamp(-12.0, 12.0);
      if (gain.abs() < 0.1) continue;
      final freq = kEqualizerFrequenciesHz[i];
      filters.add('equalizer=f=$freq:width_type=o:width=1:g=${gain.toStringAsFixed(1)}');
    }
  }
  if (normalizeLoudness) {
    filters.add('dynaudnorm=f=150:g=15:p=0.92:m=6.0');
  }
  if (trimSilence) {
    filters.add(
      'silenceremove=start_periods=1:start_duration=0.15:start_threshold=-50dB:stop_periods=-1:stop_duration=0.8:stop_threshold=-55dB',
    );
  }
  if (filters.isEmpty) return '';
  return 'lavfi=[${filters.join(',')}]';
}

# Shirokiy Player CLI (`shirokiy`) — v2.1.0 (Studio 4.0)

Терминальный Hi-Fi аудиоплеер (**Studio 4.0 TUI + CLI + REPL**) для Windows x64 с поддержкой **CD/LDAC (FLAC/ALAC)**, **Яндекс Музыки**, **VK Музыки**, **YouTube**, **SoundCloud**, **Internet Archive**, **Радио**, **Моей волны**, **10-полосного EQ (libmpv)**, синхронных текстов (**LRCLIB**), автообнаружения локальной музыки, **5 тем оформления** (**Optical Liquid Glass 2.0**) и встроенного окна **Shirokiy Terminal** для стрима со звуком в Discord.

## Быстрая установка в 1 команду (Windows 10/11)

Откройте **PowerShell** на любом компьютере с интернетом и выполните:

```powershell
irm https://raw.githubusercontent.com/bablic961/shirokiy-cli/main/install.ps1 | iex
```

Если запускаете из **CMD**:

```cmd
powershell -NoProfile -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/bablic961/shirokiy-cli/main/install.ps1 | iex"
```

Скрипт скачает готовый автономный бандл (`shirokiy.exe`, `libmpv-2.dll`, `sqlite3.dll`, `yt-dlp.exe`, `ffmpeg.exe`, `ffprobe.exe`) в `%LOCALAPPDATA%\ShirokiyCLI` и автоматически добавит его в `PATH`. Права администратора не требуются.

---

## Что нового в v2.1.0 (Optical Liquid Glass 2.0)

- **Optical Liquid Glass 2.0 (24-bit TrueColor ANSI)**:
  - Зеркальные Fresnel-рамки `╭...╮` / `╰...╯` с ледяным бликом и призматическим циан-лавандовым переливом.
  - Матовые капсулы (`glassPill`) с оптическим выделением для вкладок `1..8`, режимов Волны, областей поиска и переключения правой панели (`Текст` / `Очередь` / `Загрузки`).
  - Полупрозрачные стеклянные поверхности (`glassSurfaceRow`) для нижнего транспорт-дока и плавающих оверлеев `Ctrl+K` / `Ctrl+F`.
  - Призматический перелив `ice-cyan → pearl → lavender → rose-amber` в полосе прогресса и визуализаторах **Liquid Prism** / **Mirror Wave**.

## Возможности Studio 4.0 (v2.0.0+)

- **5 тем оформления** (`-t` / `/theme`):
  - `glass` — оптический **Liquid Glass 2.0** (TrueColor Fresnel-блики + матовые капсулы)
  - `synthwave` — **Neon Synthwave** (неон-маджента + циан)
  - `oled` — **OLED Midnight** (глубокий чёрный контраст)
  - `amber` — **Amber Hi-Fi** (тёплое ламповое золото)
  - `chameleon` — **Chameleon** (динамическая палитра из обложки текущего трека)
- **`Ctrl+K` Command Palette** — плавающая палитра с нечётким поиском по 40+ действиям студии.
- **`Ctrl+F` Quick Finder** — мгновенный нечёткий поиск по локальной медиатеке, плейлистам и истории запросов.
- **Интерактивная очередь (`q`)** — перестановка треков (`J` / `K`), удаление (`Del`), очистка (`C`), сохранение в плейлист (`S`).
- **Мышь в TUI** — клик по полосе прогресса для точной перемотки, клики по вкладкам, панели и кнопкам транспорта/громкости.
- **`now_playing.json` и `now_playing.txt`** — атомарный экспорт текущего трека в `%LOCALAPPDATA%\ShirokiyCLI\` для OBS, Discord и виджетов.
- **Автосохранение сессии и префетч** — быстрое восстановление очереди (`shirokiy resume`), кеш и предзагрузка следующего трека.
- **Машиночитаемый вывод `--json`** и диагностика **`doctor`**, импорт/экспорт плейлистов **`.json` / `.m3u` / `.m3u8`**.

---

## Запуск и основные команды

```bash
shirokiy                                  # Интерактивный Studio 4.0 TUI
shirokiy --terminal                       # Окно Shirokiy Terminal (звук при стриме в Discord)
shirokiy -p personal -t chameleon         # Профиль Personal + динамическая тема Chameleon
shirokiy play "Noize MC Выдыхай"          # One-shot воспроизведение с живым управлением
shirokiy resume                           # Восстановить прошлую сессию и продолжить
shirokiy wave                             # Моя волна
shirokiy ym "Кино Группа крови"           # Поиск в Яндекс Музыке
shirokiy vk "Noize MC"                    # Поиск в VK Музыке
shirokiy scan                             # Найти локальные треки на ПК (Music, Downloads, Desktop)
shirokiy doctor                           # Проверка DLL, утилит, БД, аудиоустройств и терминала
shirokiy --json stats                     # Вывод в JSON (search, library, playlists, stats, status, doctor, specs, history)
shirokiy export-playlist 1 mix.m3u8       # Экспорт плейлиста в M3U8 или JSON
shirokiy import-playlist mix.m3u8 "Mix"   # Импорт плейлиста из M3U/M3U8 или JSON
shirokiy update                           # Проверка обновлений на GitHub (--apply для установки)
```

### Настройка токенов (по желанию)
Без токенов для Яндекс и VK Музыки работает гибридный RU-каталог. Для прямого доступа к официальному API и «Моим аудиозаписям» VK:

```text
shirokiy ym-token <OAuth_токен_Яндекс>
shirokiy vk-token <access_token_VK>
```

### Горячие клавиши Studio 4.0 TUI
- `1..8` — Вкладки: Волна, Поиск, Артист, Медиатека, Плейлисты, EQ, Стат, Радио
- `Ctrl+K` — Command Palette | `Ctrl+F` — Quick Track Finder | `q` — фокус на Очередь (`J`/`K`/`Del`/`C`/`S`)
- `Space` — Пауза/Старт | `n` / `b` — След./Пред. | `←` / `→` — Перемотка ±5с | `+` / `-` — Громкость | `m` — Mute
- `[` / `]` / `\` — Сдвиг синхронных текстов LRCLIB (`-250 мс` / `+250 мс` / сброс)
- `S` (в Поиске) — Переключить источник (`Авто` / `Яндекс Музыка` / `VK Музыка` / `YouTube` / `SoundCloud` / `Archive`)
- `L` (в Медиатеке) — Сканировать локальную музыку на ПК
- `z` / `Z` / `r` — Перемешать / Перемешать текущий список / Повтор
- `s` / `G` / `e` / `H` / `v` — Сцена / HD Sixel обложка / 3D-эффекты / Фон / Визуализатор (8 режимов)
- `w` — Окно **Shirokiy Terminal** (Discord) | `o` — Настройки | `?` — Справка | `Q` — Выход

> В режиме `shirokiy play` / `wave` / `resume` в интерактивном терминале также работают `Space`, `n`/`b`, `←`/`→`, `+`/`-`, `m`, `q`/`Ctrl+C`.

---

## Сборка из исходников (Dart >= 3.5)

```bash
dart pub get
dart test
dart build cli --output=./build_cli
```

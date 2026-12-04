# Shirokiy Player CLI (`shirokiy`)

Терминальный Hi-Fi аудиоплеер (**Studio 3.0 TUI + CLI + REPL**) для Windows x64 с поддержкой **CD/LDAC (FLAC/ALAC)**, **Яндекс Музыки**, **VK Музыки**, **YouTube**, **SoundCloud**, **Internet Archive**, **Радио**, **Моей волны**, **10-полосного EQ (libmpv)**, синхронных текстов (**LRCLIB**), автообнаружения локальной музыки на ПК и встроенного окна **Shirokiy Terminal** для стрима со звуком в Discord.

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

## Запуск и основные команды

```bash
shirokiy                          # Интерактивный Studio 3.0 TUI
shirokiy --terminal               # Окно Shirokiy Terminal (звук при стриме в Discord)
shirokiy -p personal              # Профиль базы (standard / personal / cli)
shirokiy ym "Кино Группа крови"   # Поиск в Яндекс Музыке
shirokiy vk "Noize MC"            # Поиск в VK Музыке
shirokiy scan                     # Найти локальные треки на ПК (Music, Downloads, Desktop)
shirokiy play "Noize MC Выдыхай"  # Быстрое воспроизведение трека
shirokiy wave                     # Моя волна
```

### Настройка токенов (по желанию)
Без токенов для Яндекс и VK Музыки работает гибридный RU-каталог. Для прямого доступа к официальному API и «Моим аудиозаписям» VK:

```text
shirokiy ym-token <OAuth_токен_Яндекс>
shirokiy vk-token <access_token_VK>
```

### Горячие клавиши TUI
- `1..8` — Вкладки: Волна, Поиск, Артист, Медиатека, Плейлисты, EQ, Стат, Радио
- `S` (в Поиске) — Переключить источник (`Авто` / `Яндекс Музыка` / `VK Музыка` / `YouTube` / `SoundCloud` / `Archive`)
- `L` (в Медиатеке) — Сканировать локальную музыку на ПК
- `Space` — Пауза/Старт | `n` / `b` — След./Пред. | `+` / `-` — Громкость
- `z` / `Z` / `r` — Перемешать / Перемешать текущий список / Повтор
- `s` / `G` / `e` / `H` / `v` — Сцена / HD Sixel обложка / 3D-эффекты / Фон / Визуализатор
- `w` — Открыть окно **Shirokiy Terminal** (для трансляции со звуком в Discord)
- `o` — Настройки | `?` — Справка | `Q` — Выход

---

## Сборка из исходников (Dart >= 3.5)

```bash
dart pub get
dart test
dart build cli --output=./build_cli
```

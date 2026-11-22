# GumimiCGM (iOS)

Нативное iOS-приложение (SwiftUI + ANSI C99) для прямого мониторинга уровня глюкозы по Bluetooth с датчиков **Sibionics** — включая китайскую раздельную систему **硅基轻享 / Sibionics 2**, **GS1 CN/EU**, **Hematonix** и **GS3**.

Портировано и расширено на основе открытого проекта [JugglucoNG](https://github.com/ctqvva/JugglucoNG) и оригинального [Juggluco](https://github.com/j-kaltes/Juggluco) под лицензией **GNU GPL v3.0**.

> [!WARNING]
> **Медицинский дисклеймер:** GumimiCGM — открытое экспериментальное программное обеспечение и **не является сертифицированным медицинским изделием**. Все решения о дозировках инсулина и лечении обязательно сверяйте по глюкометру и согласуйте с врачом.

> [!IMPORTANT]
> **100% совместимо с бесплатной установкой на iPhone без платного аккаунта разработчика Apple (\$99/год):** оба файла прав (`Config/GumimiCGM.entitlements` и `Config/GumimiCGMWidget.entitlements`) намеренно пустые (`<dict/>`), поэтому приложение вместе с виджетами и Dynamic Island устанавливается через **SideStore**, **Sideloadly** или **Xcode (Personal Team)** с первой попытки.

---

## Возможности (v3.1)

### Прямая работа с датчиками Sibionics на iPhone
- **Нативный BLE-клиент (`SibionicsBleManager`)**: поддержка протоколов **V120** (`Sibionics 2 / 硅基轻享`, `GS1 EU`, `Hematonix`) и китайского **AA55** (`GS1 CN`, `GS3`) с автоматической подкачкой пропущенных точек.
- **Побайтно сверенные C99-ядра `V116A` и `V115G`**: алгоритмы пересчёта полностью соответствуют JugglucoNG (проверено 14 модульными тестами, включая 7 эталонных 64-битных хэшей FNV-1a и 15 765 исторических шагов).
- **Продление датчика и настраиваемый авто-сброс (1–22 дня)**: ручной сброс и автоматический сброс таймера на выбранный день с сохранением непрерывной истории по ключу `(sensor_id, session_epoch, minute_index)`.
- **Удобное управление подключением**: сканирование DataMatrix/QR с камеры или **из галереи фото**, временное отключение Bluetooth («освободить датчик» для переключения на другой телефон) и полная отвязка датчика.

### Экран блокировки, Dynamic Island, Виджеты и 24/7 работа в фоне
- **Dynamic Island и Live Activity**: живое значение глюкозы, стрелка тренда, дельта и время с последнего замера прямо на «островке» и на экране блокировки iPhone.
- **Нативные виджеты iOS (`GumimiCGMWidget`)**: малый и средний (с мини-графиком) виджеты для рабочего стола, а также 3 формата для экрана блокировки (`Circular`, `Rectangular`, `Inline`).
- **Надёжная работа в фоне 24/7**: неслышный фоновый keep-alive (`-90 dBFS` аудио-поток с `mixWithOthers`, не мешает музыке и звонкам), сторожевой таймер CoreBluetooth, фоновые задачи iOS и авто-восстановление локального HTTP-сервера.
- **Apple Watch и CarPlay**: синхронизация живого значения в локальный календарь (`CalendarBridgeService`) для отображения на любом циферблате Apple Watch.

### Прогноз, калибровка, дневник и тревоги
- **Калибровка и анти-артефакт фильтр**: калибровка по глюкометру с 30-минутным плавным переходом (`CalibrationMath`) и адаптивный фильтр с 90% коридором достоверности (`SibionicsAdaptiveFilter`).
- **Персональный ИИ-прогноз (`AdaptiveGlucoseForecast`)**: 8-признаковая модель Ridge Regression на горизонты `+30 мин` и `+60 мин` + **проверка фактической точности за 14 дней** (`MAE`, `RMSE`, `Clarke Error Grid A+B%`, сравнение Стандарт vs ML).
- **Дневник, 232 продукта на русском и калькулятор болюса**: офлайн-справочник БЖУ (`staples.tsv`), конструктор «Тарелки», «Свои блюда» в SQLite, расчёт IOB/COB с суб-графиком и подсказка болюса.
- **Умные тревоги и тихий режим**: кнопки прямо на уведомлении (**«Тише на 30 мин»** и **«+15 г быстрых углеводов»**), настраиваемое тихое окно (экстренная гипогликемия `< 3.1 ммоль/л` звучит всегда), голосовая озвучка TTS и ночной прикроватный режим (🌙).
- **Siri, Nightscout, Импорт и PDF-отчёты**:
  - Локальный HTTP API `127.0.0.1:17580` (`/spoken.txt` для **Siri и «Команд»**, `/sgv.json`, `/pebble`).
  - Отправка в **Nightscout** и режим **«Nightscout Наблюдатель» (Follower)**.
  - Импорт истории из Android **JugglucoNG (CSV)** и **Juggluco (TSV)** в один тап.
  - Векторный **PDF-отчёт (A4)** с `TIR%`, `GMI`, `CV%`, `AGP` и бэкап в JSON/CSV.

---

## Установка на iPhone

Подробная пошаговая инструкция на русском языке (SideStore, Sideloadly, Xcode, подключение `Sibionics 2 / 硅基轻享`, настройка Dynamic Island, Apple Watch и Siri) находится в файле:

👉 **[ИНСТРУКЦИЯ_УСТАНОВКА_НА_АЙФОН.md](ИНСТРУКЦИЯ_УСТАНОВКА_НА_АЙФОН.md)**

### Кратко
1. **Без Mac (через готовый `.ipa`)**: скачайте `GumimiCGM-unsigned.ipa` из раздела **[Releases](../../releases)** (или из артефактов последней сборки во вкладке **[Actions](../../actions)**) и установите на iPhone через **[SideStore](https://sidestore.io/)** (автопродление по Wi-Fi) или **[Sideloadly](https://sideloadly.io/)**.
2. **С Mac (через Xcode)**:
   ```bash
   git clone https://github.com/xardlin/GumimiCGM.git
   cd GumimiCGM
   ./build_on_mac.command
   ```
   В открывшемся Xcode выберите свой Apple ID в **Signing & Capabilities** для целей `GumimiCGM` и `GumimiCGMWidget`, подключите iPhone и нажмите **Run (⌘R)**.

---

## Проверка и сборка из терминала (macOS)

Требования: macOS 15+, Xcode 16+, [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
# 1. Запуск C99 + Swift unit-тестов (14 тестов)
swift test

# 2. Генерация GumimiCGM.xcodeproj
xcodegen generate

# 3. Неподписанная Release-сборка (как в GitHub Actions CI)
xcodebuild \
  -project GumimiCGM.xcodeproj \
  -scheme GumimiCGM \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  AD_HOC_CODE_SIGNING_ALLOWED=NO \
  build
```

## Лицензия и благодарности

Проект распространяется под лицензией **GNU General Public License v3.0** — см. [LICENSE](LICENSE).

Основано на исследованиях и коде проектов:
- [ctqvva/JugglucoNG](https://github.com/ctqvva/JugglucoNG)
- [j-kaltes/Juggluco](https://github.com/j-kaltes/Juggluco)

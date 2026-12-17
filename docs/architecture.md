# Архитектура

## 1. Схема

```text
┌──────────── приложение network-scanner-macos (SwiftUI) ────────────┐
│ Views ← AppModel (@Observable, MainActor): состояние и команды     │
└───────────────┬───────────────────────────────┬────────────────────┘
                │ команды, события              │ наблюдение за базой
┌───────────────┴──── Packages/ScannerKit ──────┴────────────────────┐
│ ScannerNet   интерфейсы, скан, ping, порты, пробы → AsyncStream    │
│ ScannerData  GRDB: схема, запись событий, снимок сети              │
│ ScannerCore  модели, разборщики пакетов, правила, OUI (без I/O)    │
└────────────────────────────────────────────────────────────────────┘
```

Зависимости: `ScannerNet → ScannerCore`, `ScannerData → ScannerCore + GRDB`. `ScannerNet` и `ScannerData` друг о друге не знают, их связывает приложение.

Зачем отдельный пакет: `swift test` проверяет логику за секунды без запуска приложения, а `project.pbxproj` почти не меняется. Исходники приложения Xcode подхватывает из папки сам (synchronized groups).

## 2. Целевая структура

```text
network-scanner-macos/            приложение: App, AppModel, Views, ресурсы
Packages/ScannerKit/
  Package.swift                   swift-tools-version 6.0, macOS 15
  Sources/ScannerCore/            + Resources: oui.tsv, *_rules.json
  Sources/ScannerNet/
  Sources/ScannerData/
  Tests/…Tests/                   Swift Testing
docs/
```

Пакет — в режиме языка Swift 6. В приложении остаются текущие настройки: изоляция `MainActor` по умолчанию.

## 3. Поток данных

1. `AppModel` проверяет, что операция не идёт, и просит `ScannerNet` начать.
2. Движок отдаёт `AsyncStream` событий: начало, найдено, сведения, прогресс, конец. Последнее событие всегда одно: `done`, `cancelled` или `failed(код)`.
3. Каждое событие по порядку получают `ScanRecorder` (пишет в базу) и `AppModel` (прогресс).
4. Список и карточка читают базу через `ValueObservation`. Прямо из сетевых событий они не строятся.

Сеть в истории ищет одна функция, `NetworkMatcher`: при записи скана и в левой колонке, чтобы отделить «Сейчас» от «Истории». `ScanRecorder` создаётся на каждый скан. Если база не открылась, файл не меняется, история этого запуска живёт в памяти, а над списком об этом сказано.

Скан и ping возвращают `OperationSession` (`ScanSession`, `PingSession`): поток `events`, `cancel()` и `interrupt(код)` для внешних причин (сон, смена сети). Отменяется задача движка, а не та, что читает события: иначе `AsyncStream` закроется раньше, чем придёт `cancelled`. Движок закрывает сокеты и сам отправляет завершающее событие.

`ScanEngine` живёт всё время работы приложения: он помнит узлы, которые умеют отвечать ([scanning.md](scanning.md) §4.1). Он же запускает ping. Систему от логики отделяет `ScanTransport`, в тестах вместо него подставная сеть с виртуальным временем.

События повторяют `ScanEvent` и `PortEvent` из `session/BoardSession.kt`. Вместо JSON-полей `device_info` — типизированное значение на каждый источник (`DeviceInfo`: ICMP, DNS, mDNS, NetBIOS, SSDP, UPnP, WSD); правила `EnrichmentParser` применяются к нему в `ScanRecorder`, а `recordInfo` пишет наблюдение, имена, сервисы и атрибуты одной транзакцией. MAC в сведениях может быть неизвестен: узел ответил раньше, чем нашёлся по ARP. Повторы одного наблюдения за скан отсекает движок (`InfoDeduplicator`), как `sent_` в прошивке.

Скан один (`NetworkScan`), режим задаёт `ScanRecord.Mode`: быстрый — проходы, ICMP, reverse DNS; полный — ещё три повтора, пробуждение известных устройств, mDNS, NetBIOS, SSDP с описаниями UPnP и WS-Discovery с WS-Transfer Get. Адреса для пробуждения `AppModel` берёт из истории (`HistoryStore.knownAddresses`). Источники имён — этапы в `NameStages.swift` на общем окне `HostSweep`; UDP-сокеты даёт `ScanTransport.openUDP`. Не открылся сокет — этап пропускается, как в прошивке. SSDP, UPnP и WS-Discovery — в `DiscoveryStages.swift`; описания читает `HttpFetch` через `ScanTransport.connectTCP`, разбор XML — потоковый `XmlExtractor`. Имена хранятся в таблицах миграции `v2-names`; отображаемое имя выбирает `NameChooser`, а тип и модель — `Recognizer` по `recognition_rules.json` при чтении снимка сети. Распознавание в базу не пишется: новые правила сразу действуют на всю историю, как на Android.

## 4. Состояние приложения

```text
нет сети ─ нужна «Локальная сеть» ─ готово → скан | ping | порты → готово
```

- Выбранный и доступные интерфейсы, SSID, состояние разрешений.
- Текущая операция (`nil` — свободно). Это основа текста «занято» и блокировки кнопок, как `SessionState.busy`.
- Последний скан, ping и скан портов текущего сеанса.

На время операции — `ProcessInfo.beginActivity`, чтобы App Nap и сон по бездействию не прервали долгий скан портов. Принудительный сон завершает операцию с `NETWORK_LOST`.

## 5. База

Файл `scanner.db` в Application Support (внутри контейнера песочницы). Внешние ключи включены, миграции — `DatabaseMigrator`.

Таблицы и SQL — из `data/Entities.kt` и `data/Daos.kt` (схема Room v4), имена и типы колонок те же. Отличия:

| Таблица | Изменение |
|---|---|
| `wifi_profile` | Не создаётся |
| `network` | `ssid` может быть `NULL`; новые `gatewayMac`, `userName`, `kind` (`wifi` / `ethernet` / `other`). Уникального ключа (`ssid`, `subnet`) нет, поиск — по [requirements.md](requirements.md) §4 |
| остальные 11 | Без изменений |

Порядок вставки наблюдения, объединение и история IP — самая хитрая часть Android-кода. `HistoryDao.recordFound`, `merge`, `recordInfo` и `HistoryMerger` переносятся построчно, вместе с тестами.

Все таблицы создаются этапами: каждая новая группа — отдельной миграцией. Уже применённую миграцию не менять: на Mac пользователя к этому моменту есть история.

Миграции: `v1-history` (этап 3) — сети, устройства, MAC, сканы, наблюдения, история IP; `v2-names` (этап 5) — `device_name`, `device_service`, `device_attr`. Перенос записи при объединении для новых таблиц — `UPDATE OR IGNORE`, совпавшие строки уходят каскадом вместе с удалённой записью, как в `HistoryDao`.

## 6. Разрешения и настройки проекта

| Что | Настройка |
|---|---|
| Минимальная версия | `MACOSX_DEPLOYMENT_TARGET = 15.0` (сейчас 26.5) |
| Исходящие соединения | `ENABLE_OUTGOING_NETWORK_CONNECTIONS = YES` |
| Приём UDP | `ENABLE_INCOMING_NETWORK_CONNECTIONS = YES` |
| Геолокация в песочнице | `ENABLE_RESOURCE_ACCESS_LOCATION = YES` |
| Текст «Локальная сеть» | `INFOPLIST_KEY_NSLocalNetworkUsageDescription` |
| Текст геолокации | `INFOPLIST_KEY_NSLocationWhenInUseUsageDescription`, `INFOPLIST_KEY_NSLocationUsageDescription` |

Названия настроек проверены в Xcode 26.5.

Разрешение «Локальная сеть» macOS привязывает к приложению и его подписи. Проверять его нужно в собранном приложении: программа, запущенная из терминала, пользуется разрешением терминала.

## 7. Что откуда переносить

Пути — от `~/projects/network-scanner-nodemcu-android`. `K` = `android/app/src/main/java/ru/dmitriyt/nodemcunetscanner`, `T` = `android/app/src/test/java/ru/dmitriyt/nodemcunetscanner`, `F` = `nodemcu`.

| Источник | Куда | Этап |
|---|---|---|
| `F/lib/netcore/src/subnet.cpp`, `F/src/scanner.cpp`, `F/src/icmp_probe.cpp` | ScannerNet: обнаружение, ICMP | 2 |
| `K/data/HistoryMerger.kt`, `T/data/HistoryMergerTest.kt` | ScannerCore | 3 |
| `K/data/Entities.kt`, `Daos.kt`, `ScanRecorder.kt`, `HistoryRepository.kt` | ScannerData | 3 |
| `K/data/OuiDatabase.kt`, `assets/oui.tsv`, `T/data/OuiDatabaseTest.kt` | ScannerCore | 3 |
| `K/ui/NetworkScreen.kt`, `HomeScreen.kt` | Views: сети и список | 3 |
| `F/src/ping.cpp`, `F/lib/netcore/src/ping_stats.cpp` | ScannerNet: ping | 4 |
| `K/ui/DeviceScreen.kt`, `DeviceViewModel.kt`, `DeviceTypes.kt` | Views: карточка | 4 |
| `F/lib/netcore/src/dns_msg.cpp`, `nbstat.cpp`, `F/src/enricher.cpp` | ScannerCore: разбор, ScannerNet: этапы | 5 |
| `K/data/Enrichment.kt`, `NameChooser` из `Recognition.kt`, `T/data/EnrichmentTest.kt` | ScannerCore | 5 |
| `F/lib/netcore/src/ssdp.cpp`, `xml_extract.cpp`, `url.cpp` | ScannerCore | 6 |
| `Recognizer` из `K/data/Recognition.kt`, `assets/recognition_rules.json` | ScannerCore | 6 |
| `F/src/port_scan.cpp`, `F/lib/netcore/src/port_table.cpp`, `http_head.cpp` | ScannerNet, ScannerCore | 7 |
| `K/data/PopularPorts.kt`, `PortLinks.kt`, `PortRecorder.kt`, `PortDetails.kt`, `ServiceRules.kt`, `assets/service_rules.json` и их тесты | ScannerCore, ScannerData | 7 |
| `K/ui/PortsScreen.kt`, `PortsUi.kt` | Views: порты | 7 |
| `android/app/src/debug/…/demo/DemoData.kt` | Демо-режим debug-сборки | 8 |

`assets` = `android/app/src/main/assets`. Тесты прошивки (`F/test/test_netcore`) содержат готовые байты пакетов DNS, NBSTAT, SSDP и XML — их удобно переиспользовать.

Не переносятся: `usb/`, `wifi/`, `protocol/`, `tls_cert.cpp` (сертификат разбирает система), `K/session/BoardSession.kt` (кроме событий и правил «одна операция»).

Файлы `oui.tsv` и `*_rules.json` копируются как есть. Формат не меняем, чтобы правила можно было обновлять в обоих проектах.

# Архитектура YotaVPN

Факт на `origin/main`, коммит `848c2c7`. Это описание того, как код устроен сейчас, а не целевая схема из задания.

## Состав

Три процесса на рабочем столе и один на Android.

```
Windows / Linux
  yotavpn (Flutter)
      |  IPC: Windows \\.\pipe\yotavpn-control , Linux user socket
      v
  yotavpnd (Go, CGO выключен)
      |
      v
  sing-box 1.14.9 через yotacore

Android
  Flutter
      |  MethodChannel
      v
  YotaVpnService + gomobile yotacore
      |
      v
  sing-box, TUN fd от VpnService
```

Обход демона есть только как сборка `YOTAVPN_CORE_TRANSPORT=ffi`: библиотека `yotacore` грузится в процесс окна (`app/lib/core/core_factory.dart:18-23`, `40-44`). На Windows этот путь по-прежнему требует права для TUN. Обычный выпуск так не собран.

Второго сетевого процесса нет. Xray-core не встроен.

## Граница UI и ядра

`CoreService` (`app/lib/core/core_service.dart:36-65`) — единственная абстракция ядра в Dart:

- `start` / `reconnect` / `stop`
- поток статуса и логов
- `diagnosticsPort` для Clash API
- `observe` для туннеля, который переживает окно
- `elevatesWindowsTun`

Реализации: `AndroidCoreService`, `DaemonCoreService`, `DesktopCoreService`, `FakeCoreService`, `UnavailableCoreService`. Отдельных `CoreManager`, `SingBoxEngine` и `XrayEngine` нет. Выбор платформы зашит в `createCoreService`.

Демон принимает уже собранный JSON sing-box. Протокол кадров и методов описан в `docs/daemon-ipc.md`. Сессия демона: `core/internal/daemon/session.go`. Проверка конфига до старта: `core/internal/daemon/validate.go`.

## Кто собирает конфиг

`ConfigGenerator` (`app/lib/config/config_generator.dart`) превращает `Profile` и `AppSettings` в JSON sing-box 1.14. Ядро этот JSON не интерпретирует как ссылку. Поэтому новый транспорт обязан появиться и в парсере, и в генераторе, и в самом sing-box. На `main` третьего звена для XHTTP нет, первые два звена ссылку отвергают.

Генератор сам выбирает inbound:

- Android и режим TUN: `tun`, на Android стек `gvisor` и MTU 1500, на рабочем столе `mixed` и MTU 9000.
- Системный прокси рабочего стола: `mixed` на `127.0.0.1` и порт из настроек.

Исходящий трафик — цепочка `detour` выбранного профиля, плюс outbound `direct`. Финал маршрута — `proxy`.

## Данные

| Что | Где |
|---|---|
| Метаданные профилей, выбранный id, настройки, список подписок | SharedPreferences, ключи `profiles.v1`, `selected.v1`, `settings.v1`, `subscriptions.v1` (`profile_store.dart:29-32`) |
| UUID, пароль, obfs-пароль | `SecretStore`, ключ `yotavpn.profile.secrets.<id>` |
| URL подписки | `SecretStore`, ключ `yotavpn.subscription.url.<id>` |
| Снимок системного прокси | файл снимка платформы, чтобы `recoverStale` мог откатить |
| Журнал окна | `yotavpn.log` и `yotavpn-perf.log`, не телефон домой |

`AppState` только склеивает срезы: профили, подписки, настройки, соединение, логи (`app_state.dart:31`). Запись сериализует `MutationGate`.

## Сеть вокруг туннеля

DNS в конфиге: DoH через прокси (`dns-remote`) и локальный резолвер (`dns-local`). Порт 53 и протокол DNS перехватываются. Пока IPv6 выключен, стратегия `ipv4_only`.

Clash API поднимается, когда нужны диагностика и счётчики. UI читает `/traffic`, задержку и `/connections`. Экран «Трафик» только показывает факты (`routes_screen.dart`). Правил он не пишет.

Системный прокси применяет `ProxyController` поверх Windows, GNOME или KDE. Android этот путь не использует (`core_factory` и комментарий генератора на строке 165).

## Что архитектура сознательно не содержит

- Редактор правил как данные пользователя. Правила — ветки `if` в генераторе.
- Несколько ядер и выбор ядра у профиля.
- URLTest и Selector в маршруте трафика. URLTest умеет выбрать исходящий по HTTP-задержке, но меняет рабочий сервер из-за допуска в 50 мс и проверяет всю группу. Selector дублировал бы ручной выбор профиля. Полная проверка — Clash API `GET /proxies/{tag}/delay` через настоящий исходящий. Пока туннель поднят, так измеряется только активный тег `proxy`, и запрос идёт внутри туннеля: до трёх HTTPS-страниц, при общем молчании ещё `/dns/query` через DNS-роутер ядра. Прямой DNS устройства в этот момент не вызывается. Остальные профили не проверяются вторым ядром и вторым TUN: окно показывает ограничение. При выключенном туннеле одна сессия без входящих измеряет до трёх исходящих и останавливается. Локальный `mixed` ей не нужен. Старый DNS/TCP-зонд (`profile_check.dart`) не означает, что VPN работает. Статистика проверок лежит в `profile-stats.v1`, отдельно от списка профилей.
- Второй механизм восстановления. Автовыбор и резерв остаются в `RecoveryController`. Ручной режим поднимает тот же снимок. Автоматический держит источник, выбранный в момент подключения: окна по три кандидата, не больше трёх окон, 12 запусков и две минуты поиска. Молчание контрольной страницы работающий туннель не заменяет.
- Постоянную историю соединений и график. Счётчики живут в памяти сессии (`traffic_account.dart`).
- Kill Switch средствами ОС, трей и автозапуск.

## Ветка xhttp

Не меняет границу процессов. Меняется содержимое модуля sing-box: `replace` на публичный форк с клиентом XHTTP. Парсер и генератор на этой ветке начинают отдавать `transport: xhttp`. Демон, TUN, прокси, Clash и Kotlin остаются прежними. Пока ветка не в `main`, релиз этой схемы не видит.

# Аудит YotaVPN

Дата: 2026-12-19. Объект: `origin/main` на коммите `848c2c7` (`Release YotaVPN v0.1.20`, версия `0.1.20+21` в `app/pubspec.yaml:19`). Рабочий код приложения в этом проходе не менялся.

Отдельно отмечена неслитая ветка `xhttp` (`ddac53b` поверх того же `848c2c7`). Её нет в опубликованном релизе.

Файла `AGENTS.md` в репозитории нет. Опорные документы: `README.md`, `docs/daemon-ipc.md`, `docs/releases/v0.1.20.md`.

Статусы ниже подтверждены чтением указанных строк. Живой прогон на чужой ОС в этом проходе не выполнялся: такие пункты помечены «требует проверки», даже если рядом есть тест.

## Сводка

| Область | Статус |
|---|---|
| Flutter UI, русские строки, справка | Реализовано |
| Профили VLESS, VMess, Trojan, Hysteria2, TUIC, Shadowsocks | Реализовано |
| XHTTP на `main` | Отсутствует: ссылка отклоняется |
| XHTTP на ветке `xhttp` | Реализовано частично: клиент в форке sing-box, не в релизе, живой сервер не подтверждён |
| Второе ядро Xray-core | Отсутствует |
| Подписки HTTPS | Реализовано частично |
| Системный прокси и его восстановление | Реализовано, живое восстановление требует проверки |
| TUN: Android VpnService, Windows-служба, Linux-демон | Реализовано, служба Windows и пользовательские сеансы Linux требуют проверки |
| DNS, IPv6, QUIC | Реализовано частично, утечки требуют проверки |
| Автопереподключение одного профиля | Реализовано |
| Выбор другого сервера, Smart Connect | Отсутствует |
| Редактор маршрутов | Отсутствует |
| Диагностика соединения | Реализовано частично |
| Релизная подпись Android | Требует исправления: release подписан debug-ключом |
| Трей, QR, избранное, Kill Switch, графики | Отсутствует |

## Ядра и процессы

Одно ядро: sing-box `1.14.9`. Версия зафиксирована в `core/yotacore/core.go:26-27` и `app/lib/config/config_generator.dart:9`. `core/go.mod` на `main` требует `github.com/sagernet/sing-box v1.14.9` без `replace`.

`yotacore` — общая обёртка для c-shared, Android gomobile и `yotacheck` (`core/yotacore/core.go:1-4`).

Выбор транспорта UI (`app/lib/core/core_factory.dart:31-51`):

- Android: `AndroidCoreService`.
- Windows и Linux по умолчанию: `DaemonCoreService` и `yotavpnd`.
- `YOTAVPN_CORE_TRANSPORT=ffi`: ядро внутри процесса окна, `DesktopCoreService`.
- `YOTAVPN_FAKE_CORE`: только явный тестовый фейк.
- Иная ОС: `UnavailableCoreService`.

Команды демона: `run`, `install`, `uninstall` (`core/cmd/yotavpnd/main.go:18-42`). На Windows служба `YotaVPND` описана в `docs/daemon-ipc.md`. На Linux сокет активирует пользовательский unit `packaging/linux/yotavpn.socket`. iOS, macOS и FreeBSD в фабрике ядра не предусмотрены.

Xray-core в дереве `main` не подключён. `README.md:265-267` прямо оставляет его на будущее.

Ветка `xhttp` не добавляет второй процесс. Она принимает `type=xhttp` и `splithttp` для VLESS, VMess и Trojan и подменяет модуль на `github.com/assassins377/sing-box v1.14.9-yotavpn.1`. Форк: https://github.com/assassins377/sing-box , тег `v1.14.9-yotavpn.1`. В `main` этого нет.

## Профили и ссылки

Типы: `vless`, `hysteria2`, `tuic`, `shadowsocks`, `trojan`, `vmess` (`app/lib/profiles/profile.dart:3`).

Разбор одной ссылки (`app/lib/profiles/link_parser.dart:596-618`):

- Принимаются `vless`, `hy2`/`hysteria2`, `tuic`, `ss`, `trojan`, `vmess`.
- `http` и `https` отправляют пользователя в раздел подписок.
- Hysteria 1 (`hysteria`, `hy`) отклоняется отдельным текстом.
- Остальные схемы из широкого шаблона строки 32 (`ssr`, `anytls`, `wireguard`, `socks`, `mieru`, `naive+https`) попадают в общую ошибку «пока не поддерживается».

На `main` `type=xhttp` и `splithttp` дают текст про Xray-core (`link_parser.dart:221`, ветка `case 'xhttp'` около строки 251). Тесты: `app/test/link_parser_test.dart:86`, `app/test/real_world_links_test.dart:118`.

Уже отвергаются, с причиной на русском: `pinSHA256`, VLESS `encryption` кроме `none`, mKCP, QUIC-транспорт, TCP с HTTP-обфускацией (`README.md:269`, разбор в `link_parser.dart`).

Каскад есть: поле `detourId` (`profile.dart:38`). Генератор собирает цепочку hop (`config_generator.dart:60-64`).

Секреты профиля (`uuid`, `password`, `obfsPassword`) вынесены из SharedPreferences в `SecretStore` (`profile_store.dart:19-23`, ключ `secretKey` на строке 68). Если хранилище недоступно, код оставляет предупреждение и может временно сохранить пароль в настройках (`profile_store.dart:45-59`). Это запасной путь, а не обычный режим. Ссылки подписок тоже идут в секретное хранилище (`profile_store.dart:82-88`). Реализация: `flutter_secure_storage`, Android Keystore, Windows Credential/DPAPI, Linux libsecret (`secret_store.dart:3-17`).

Логи режут `password`, `uuid`, `obfs-password` и `Bearer` (`work_log.dart:5-14`). Имя сервера остаётся.

## Подписки

Экран и контроллер: `app/lib/ui/subscriptions_screen.dart`, `subscriptions_controller.dart`. Обновление по таймеру только у источников с `autoRefresh` (`subscriptions_controller.dart:152-163`, вызов из `app_state.dart:361`).

Ошибка загрузки не затирает сохранённый список: исключение пишется в `subscriptionErrors`, `replaceSaved` не вызывается (`subscriptions_controller.dart:127-132`).

Смешанное тело не импортируется частично. Если `parseMany` вернул хотя бы одну ошибку или ноль профилей, обновление целиком отвергается (`subscription.dart:100-103`). Дубликаты внутри одной подписки схлопываются по ключу соединения (`subscription.dart:117-121`). Поиска дубликатов между подписками, групп, избранного, срока действия, трафика подписки и QR нет.

## Конфигурация, DNS и маршруты

Генератор пишет sing-box 1.14: DNS `type/server`, `sniff`, `hijack-dns`, TUN `address` (`config_generator.dart:1-3`, правила `66-82`).

Режимы пользователя — два, не четыре из задания: `tun` и `systemProxy` (`app_settings.dart:13`). На Android генератор всегда строит TUN (`config_generator.dart:165-167`).

Постоянные правила: частные IP в `direct`, финал `proxy` (`config_generator.dart:81-87`). Отдельного редактора правил, импорта правил и категорий сервисов нет.

«Российские сайты напрямую» добавляет суффиксы `ru`/`su`/`xn--p1ai` и удалённые rule-set SagerNet (`config_generator.dart:18-21` и `118-151`). Обновление баз делает сам sing-box по URL. Отдельного менеджера баз в приложении нет.

IPv6 выключен по умолчанию: DNS `ipv4_only` и адрес TUN только IPv4 (`config_generator.dart:96-97`, `172-175`; настройка `app_settings.dart:49`). QUIC можно отклонить правилом `reject` (`config_generator.dart:82`, настройка `app_settings.dart:50`). Это настройки генератора. Замер утечки DNS или IPv6 на живой сети этим аудитом не делался.

Приложения:

- Windows, только TUN: пути `.exe` в `process_path_regex` и `find_process` (`config_generator.dart:70-80`, `88-89`).
- Android: `include_package` / `exclude_package`, пакет самого приложения не исключается (`app_settings.dart:28-38`, `config_generator.dart:182-192`).
- Режим системного прокси и Linux: обхода по приложению нет.

Экран «Трафик» показывает соединения Clash API, до 200 штук в памяти окна (`routes_screen.dart:19`, `34-56`). Это наблюдение, не редактор маршрутов.

## Подключение и восстановление

Состояния ядра: `stopped`, `starting`, `running`, `stopping`, `error` (`core_service.dart:3`).

Системный прокси: Windows (реестр), GNOME (`gsettings`), KDE (`kde_system_proxy.dart`). Перед включением снимок сохраняется. `recoverStale` возвращает его, если окно умерло (`system_proxy.dart:16-28`, `337-360`). Выход окна тоже вызывает `restore` (`connection_controller.dart:375-391`). Покрытие тестами есть (`app/test/system_proxy_test.dart`, `kde_system_proxy_test.dart`). README всё ещё относит живую проверку Windows и Linux к ближайшим задачам (`README.md:255`). Статус: реализовано, требует проверки на машине.

Автопереподключение включено по умолчанию (`app_settings.dart:51`, `190`). Повтор идёт по тому же снимку профиля, паузы 2, 4, 8, 16, 32, затем 60 секунд (`recovery_controller.dart:127-148`). Отдельного обхода списка серверов и закрепления сервера нет. Здоровье сессии смотрит задержку через Clash (`recovery_controller.dart:86`).

Проверка профиля до подключения — это DNS и TCP до входного хоста, для Hysteria2 и TUIC только DNS (`profile_check.dart:37-77`). Отчёт в буфер не содержит адреса и секретов (`profile_check.dart:28-34`). Полного прохода трафика через VPN эта проверка не делает.

Окно умеет увидеть уже поднятый туннель демона: `CoreService.observe` (`core_service.dart:60-64`) и усыновление в контроллере. Счётчики трафика сессии при этом начинаются заново: старый секрет Clash не сохраняется. Это следует из устройства сессии, отдельного бага в коде аудита не найдено.

Смена сети на Android отдаётся в ядро через `NetworkMonitor` (`NetworkMonitor.kt:20-38`). На рабочем столе в генераторе стоит `auto_detect_interface` (`config_generator.dart:90`). Поведение при смене Wi-Fi на Windows и Linux требует проверки.

## Интерфейс

Нижняя навигация включает справку. Темы разделов перечислены в `guide_screen.dart:9-73`: окно и служба, момент применения настроек, TUN, системный прокси, приложения, российские сайты, DNS, IPv6, QUIC, скорость Hysteria2, автопереподключение, тема, логи, главный экран, серверы, трафик.

На главном экране объём сессии и скорость идут из Clash `/traffic` (`traffic_account.dart`). Графика истории, трея, автозапуска и QR в `app/lib` нет: поиск по этим словам пустой.

## Android

`YotaVpnService` и `CoreBridge` живут в `app/android/app/src/main/kotlin/io/yotavpn/yotavpn/`. Если AAR ядра нет, сборка берёт заглушку `src/noCore` (`app/android/app/build.gradle.kts:35-39`).

Без файла `key.properties` release-тип подписывается debug-ключом. Если файл есть, Gradle берёт из него alias, пароли и `storeFile`. Самого ключа в репозитории нет. Для публикации вне тестовой установки это по-прежнему пробел.

## CI

`.github/workflows/ci.yml` собирает Go, Flutter analyze/test, Android APK, Windows, Ubuntu, Arch, Fedora. Релиз создаётся только если сообщение коммита в `main` начинается с `Release YotaVPN v`, либо при ручном запуске. Опубликованный набор v0.1.20: Windows ZIP, APK arm64-v8a, DEB, RPM, пакет Arch, AppImage, TAR.GZ, `SHA256SUMS`.

## Тесты, которые уже есть

Dart: разбор ссылок, генератор, подписки, прокси, восстановление соединения, журнал, маршрутный экран, Android split, демон. Go: кадры IPC, сессия демона, validate, yotacore. Kotlin: `CoreLifecycleTest.kt`.

Тесты не заменяют проверку TUN на Windows-службе и в пользовательском сеансе Ubuntu, Fedora и Arch. Это прямо записано в `README.md:255-260`.

## Приоритеты этапа 1

Проверено по коду `docs/audit` после аудита `848c2c7`. Живые машины в этом проходе не поднимались.

### P0

Релизная подпись Android. `app/android/app/build.gradle.kts` больше не зашивает debug-ключ безусловно: если рядом лежит не попадающий в git `key.properties`, release берёт его. Файла ключа в репозитории нет и здесь он не создавался. Пока файла нет, сборка, включая CI, остаётся на debug-подписи. На этой машине нет Android SDK, поэтому `flutter build apk` не запускался.

### P1, исправлено

Android при выключенном IPv6 отдавал в VpnService только адрес IPv4. Семейство без адреса система пускает мимо туннеля. Теперь Android всегда получает `fdfe:dcba:9876::1/126`, а при выключенном IPv6 после перехвата DNS стоит `ip_version: 6` с действием `reject`. DNS по-прежнему `ipv4_only`. На рабочем столе адрес остаётся только IPv4: `strict_route` sing-box уже отсекает отсутствующее семейство (WFP на Windows, unreachable на Linux). Сгенерированный Android-конфиг прошёл `yotacheck -check`.

Служба Windows после падения слушателя сообщала чистую остановку и не имела политики перезапуска. У Linux в `packaging/linux/yotavpn.service` уже стоит `Restart=on-failure`. Установка и каждый запуск `YotaVPND` задают перезапуск через 5, 30 и 60 секунд, сброс счётчика через сутки и учёт остановки с ненулевым кодом. Команда остановки от SCM по-прежнему завершает службу с кодом 0. Уже установленная служба получит политику при следующем своём старте. Сама служба в этом проходе не устанавливалась.

Снимок системного прокси Windows или GNOME с верным JSON, но чужими типами полей, ронял восстановление приведением типа. Теперь такое состояние даёт понятную ошибку до записи в реестр или gsettings, а снимок остаётся на следующую попытку. Нечитаемый JSON по-прежнему стирается.

### P1, нужна машина

Живой откат системного прокси после убийства окна, служба `YotaVPND` на установленной копии, TUN в пользовательском сеансе Ubuntu, Fedora и Arch. Замер утечки DNS. Сон компьютера и смена Wi-Fi: в коде есть `onResume` → проверка здоровья и Android `NetworkMonitor`, на устройстве это не прогонялось. Режим системного прокси не забирает трафик, который игнорирует прокси; это граница режима.

### P2, код оставлен как есть

Остановка sing-box обнуляет экземпляр даже если `Close` вернул ошибку, чтобы следующий старт не упирался в «already running». Отдельного зависания `Close` не воспроизведено. Очередь демона — 8 операций, IPC — 4 соединения. Windows-канал ограничен SYSTEM и SID установки и отвергает удалённых клиентов. Linux смотрит `SO_PEERCRED` и пускает только свой uid.

Автопереподключение крутит тот же профиль. Секреты профиля и URL подписки лежат в `SecretStore`. Токен Clash в SharedPreferences — локальный токен диагностики, не пароль. `redactLog` режет поля в форме `имя: значение`; журнал ядра не пишет JSON конфига. Битые профили уже не затирались. Битые настройки и список подписок тоже не затираются, это закрыто тестом. Журнал окна — 1000 строк, файл — 1 МБ. Горутина Android DNS завершается, когда `LookupHost` возвращается; отдельного таймаута этого вызова нет.

### P3, не этот этап

Второе ядро, перенос XHTTP в `main`, частичный импорт подписок, Smart Connect, редактор маршрутов, Kill Switch, трей и QR.

## Чего аудит не утверждает

Не найден отдельный дефект, из-за которого системный прокси гарантированно не восстанавливается: код и тесты восстановления есть. Не найден замер утечки DNS. Не утверждается, что форк XHTTP не работает: локальные тесты ветки проходили раньше, а два внешних адреса не ответили ни клиенту, ни Xray. Это ограничение серверов, не вывод о всём транспорте.

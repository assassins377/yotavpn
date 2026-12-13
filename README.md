# Yotavpn

Собственный кроссплатформенный VPN-клиент: **Flutter UI + ядро sing-box**, встроенное как библиотека.
Протоколы: **VLESS** (TCP / gRPC / WebSocket / HTTPUpgrade / H2, TLS и Reality), **Hysteria2** (salamander, port hopping), **TUIC v5**, **Shadowsocks** (в т.ч. 2022, плагины v2ray-plugin / obfs), **Trojan**, **VMess**.

> Стабильная версия — [v0.1.9](https://github.com/assassins377/yotavpn/releases/tag/v0.1.9).
> Предварительная версия — [v0.1.12](https://github.com/assassins377/yotavpn/releases/tag/v0.1.12).
> Доступны Windows x64, Android arm64-v8a и Linux x64. Способы установки указаны на странице релиза.

## Архитектура

```
yotavpn/
  core/                     Go-модуль поверх sing-box v1.14.9
    yotacore/               Start(configJSON) / Stop() / Status() / лог-колбэк
    cshared/                C ABI для dart:ffi → yotacore.dll / libyotacore.so
    mobile/                 gomobile API для Android → yotacore.aar
    cmd/yotacheck/          CLI: запуск/проверка конфига тем же ядром
    Makefile
  app/                      Flutter (android, windows, linux)
    lib/profiles/           модель Profile, парсеры vless:// hy2:// tuic:// ss:// trojan:// vmess://, подписки base64;
                            метаданные в shared_preferences, пароли — в защищённом хранилище системы
    lib/config/             генератор Profile → JSON-конфиг sing-box 1.14, настройки приложения
    lib/core/               CoreService: Android (MethodChannel), Desktop (dart:ffi, start/stop в отдельном изоляте),
                            Unavailable (ядро не загрузилось — явная ошибка), Fake (только по явному флагу)
    lib/platform/           системный прокси: Windows (реестр + InternetSetOptionW), GNOME (gsettings);
                            сохранение и восстановление прежних настроек
    lib/ui/                 экраны: Главная, Профили, Логи, Настройки (Material 3, тема: системная / светлая / тёмная)
    android/.../YotaVpnService.kt   VpnService (только TUN) + foreground-уведомление
    android/.../NetworkMonitor.kt   монитор сети по умолчанию через ConnectivityManager
    linux/                          .desktop (генерируется CMake с абсолютным путём) и hicolor-значки
    tool/gen_samples.dart   примеры конфигов для проверки через yotacheck
```

UI ничего не знает о протоколах: он хранит профили, генерирует из них JSON sing-box и отдаёт ядру
через `start(config)`.

### Конфиг (формат sing-box 1.14)

* inbound: `tun` (`address`, `auto_route`, `strict_route`; стек `gvisor` и MTU 1500 на Android, `mixed` и MTU 9000 на десктопе)
  или `mixed` на `127.0.0.1:2080` (режим системного прокси, только Windows/Linux — на Android всегда TUN);
* outbound на профиль + `direct`; каскад через поле `detour` (профиль A → через профиль B, цепочки любой длины, циклы отклоняются);
* route: rule actions `sniff` и `hijack-dns`, `auto_detect_interface`, `default_domain_resolver`;
* DNS: новый формат серверов, DoH (`1.1.1.1`) через прокси, `local` для резолва адресов серверов;
* по умолчанию только IPv4 (TUN и DNS, `ipv4_only`) — IPv6 включается опцией «Поддержка IPv6»;
  опция «Блокировать QUIC (UDP 443)» переводит браузеры на TCP; скорость канала Hysteria2 up/down (Мбит/с) берётся из ссылки, иначе из настроек,
  а если не задана нигде — авто (BBR);
* приложение использует локальный Clash API на `127.0.0.1:9090` с токеном для отображения скорости и проверки задержки через активный профиль;
* опция «Российские сайты напрямую» (по умолчанию выключена): `.ru/.su/.рф` + remote rule-set `geoip-ru` и `geosite-category-ru`, скачиваются через прокси (`http_clients`).
  Если прокси недоступен при первом запуске, rule-set не скачается и ядро не стартует; потом он берётся из `cache_file`.

Для каскада выходной узел лучше делать на VLESS: Hysteria2 работает по UDP и плохо ходит внутри другого туннеля.

## Сборка

Нужны: Go ≥ 1.26, Flutter stable, для Android — Android SDK + NDK, JDK 17.

### Ядро

```bash
cd core
make vet            # go vet с тегами with_quic,with_utls,with_gvisor,with_clash_api
make check          # bin/yotacheck
make linux          # ../app/native/linux/libyotacore.so
make windows        # ../app/native/windows/yotacore.dll (на Windows с MinGW или кросс-компиляция)
make android        # ../app/android/app/libs/yotacore.aar (gomobile)
```

Для `make android` один раз: `go install golang.org/x/mobile/cmd/gomobile@latest && gomobile init`.
Эталон полноценной Android/iOS-обвязки — собственный `libbox` sing-box (`go run ./cmd/internal/build_libbox -target android` в репозитории sing-box), им пользуются официальные клиенты SFA/SFI.

Проверить свой сервер без приложения:

```bash
./bin/yotacheck -check -c my-config.json   # только проверка
./bin/yotacheck -c my-config.json          # запуск до Ctrl+C
```

### Приложение

```bash
cd app
flutter pub get
flutter test && flutter analyze
flutter run -d linux      # нужна libyotacore.so (make -C ../core linux); без неё приложение покажет ошибку ядра
flutter build apk         # если нет libs/yotacore.aar, собирается заглушка ядра
flutter build windows     # yotacore.dll кладётся рядом с exe
```

Запуск UI без ядра: `flutter run --dart-define=YOTAVPN_FAKE_CORE=true` (прежнее имя `YOTA_FAKE_CORE` тоже работает).

### Установка на Linux x64

| Система | Пакет и запуск |
|---|---|
| Ubuntu 24.04 | `.deb` через `sudo apt install ./yotavpn-*.deb` |
| Arch Linux | `.pkg.tar.zst` через `sudo pacman -U ./yotavpn-*.pkg.tar.zst` |
| Fedora 44 | `.rpm` через `sudo dnf install ./yotavpn-*.rpm` |
| Linux с glibc 2.39 или новее | `.AppImage` либо переносимый `.tar.gz` |

В Ubuntu, Arch и Fedora пакет добавляет YotaVPN в меню приложений. Для AppImage
дайте файлу право на запуск командой `chmod +x ./yotavpn-*.AppImage` и откройте его.
Если FUSE недоступен, передайте при запуске `--appimage-extract-and-run`.
Переносимые сборки используют системные GTK 3 и libsecret. Для защищённого
хранилища подходит GNOME Keyring или другая служба Secret Service.

### Windows TUN и исключения приложений

Выберите TUN в настройках. При первой попытке подключения Windows может потребовать перезапуск приложения с правами администратора. После перезапуска нажмите «Подключить». Драйвер Wintun встроен в используемую сборку sing-tun.

В разделе «Приложения напрямую» выберите файл `.exe`. Если игра и её лаунчер обмениваются трафиком сами, добавьте нужные файлы отдельно. Для вступления изменений в силу переподключитесь. Обычные маршруты для локальной сети и опция «Российские сайты напрямую» продолжают действовать. DNS в TUN обрабатывается правилами DNS приложения.

Для проверки сравните внешний IP у двух программ, одна из которых в списке исключений. Затем проверьте трафик Warface в матче, включая UDP и сетевые процессы лаунчера. Проверьте восстановление доступа к сети после отключения.

### Подписки и диагностика

В «Профили → Подписки» добавьте HTTPS-ссылку на текстовый или base64-список. Подписку можно обновить вручную и включить автообновление раз в сутки, пока приложение запущено. Если новый список пуст, не загрузился или содержит неподдерживаемую ссылку, сохраняется предыдущий рабочий список. URL хранится в защищённом хранилище.

В «Настройки → Диагностика» до подключения можно проверить профиль, DNS и доступность TCP-порта входного узла. В UDP-профилях до подключения проверяется DNS. В отчёте для буфера обмена указаны протокол, режим и результат проверки. При активном подключении в этом же разделе доступны скорость и задержка через профиль, включая его каскад.

### Автопереподключение

Пока приложение запущено, оно повторяет подключение с последним активным профилем и настройками после сбоя. Для проверки связи используется тот же контрольный HTTPS-адрес, что для замера задержки. Попытку можно отменить на главном экране, а функцию — выключить в настройках. Новые настройки применяются при ручном переподключении.

## Что готово и что нет

| Часть | Статус |
|---|---|
| Парсеры `vless://`, `hy2://`/`hysteria2://`, `tuic://`, `ss://` (SIP002, 2022, legacy), `trojan://`, `vmess://` (base64 JSON и URI), многострочная вставка, base64-подписка, понятная ошибка по каждой ссылке | ✅ с тестами |
| Генератор конфига sing-box 1.14 (TUN, прокси, каскад, РФ напрямую, IPv4/IPv6, блокировка QUIC, Hysteria2 up/down) | ✅ с тестами, проверен реальным ядром (`yotacheck -check`) |
| Go-ядро: yotacore, c-shared ABI, gomobile AAR, yotacheck | ✅ собирается, конфиги стартуют, тесты в CI |
| Android: VpnService (только TUN), уведомление, MethodChannel/EventChannel, .aar | ✅ проверено на реальном телефоне в сети Yota (Hysteria2) |
| Android: монитор сети по умолчанию через ConnectivityManager и список интерфейсов без netlink (`core/mobile/platform.go`, `monitor.go`, `NetworkMonitor.kt`) | ✅ реализовано |
| Android: проверка, что ядро действительно открыло TUN (иначе ошибка запуска вместо «Подключено»), отмена запуска быстрой остановкой | ✅ с тестами |
| Пароли профилей (`uuid`, `password`, `obfsPassword`) в защищённом хранилище системы (Android Keystore, DPAPI на Windows, libsecret на Linux), перенос старых профилей | ✅ с тестами |
| Десктоп без тихой подмены ядра: если библиотека не загрузилась — явная ошибка; фейковое ядро только по `YOTAVPN_FAKE_CORE=true` | ✅ с тестами |
| Системный прокси Windows и GNOME: прежние настройки сохраняются и восстанавливаются при отключении, закрытии окна и после сбоя; откат при ошибке применения | ✅ с тестами, на живых Windows/Linux не проверено |
| Десктоп: запуск и остановка ядра в отдельном изоляте (UI не зависает) | ✅ с тестами |
| Главный экран показывает активный профиль и подсказку о ручном переподключении. Режим виден в диагностике | ✅ с тестами |
| Тема оформления: системная / светлая / тёмная | ✅ с тестами |
| Linux: `.desktop` (генерируется CMake, `Exec` — абсолютный путь к бинарнику) и hicolor-значки | ✅ сборка, запуск интерфейса и упаковка проверяются в CI |
| Desktop: dart:ffi к libyotacore.so / yotacore.dll, режим системного прокси | 🟡 Windows и Linux собираются в CI; подключение на пользовательских системах требует проверки |
| Windows TUN и исключения приложений по пути к .exe | 🟡 Реализованы запрос прав и генерация правил. Маршрутизация на реальной Windows требует проверки |
| Системный прокси в KDE | ⏳ TODO |
| Скорость и задержка через активный профиль (Clash API) | ✅ Интерфейс в разделе диагностики |
| Подписки по HTTPS с ручным и автоматическим обновлением | ✅ При ошибке загрузки или разбора сохраняется предыдущий список |

## Дорожная карта

### Ближайшие задачи

1. Сравнение доступности нескольких выбранных профилей.
2. Проверка десктопных сборок на живых Windows и Linux: подключение, режим системного прокси, восстановление прежних настроек прокси.
3. Проверка установки Linux-пакета и запуска VPN на Ubuntu.

### Среднесрочные задачи

5. Windows TUN через wintun с запросом повышения прав.
6. Linux TUN: `CAP_NET_ADMIN` (`setcap cap_net_admin+ep`) или polkit-хелпер; системный прокси для KDE.
7. Правила маршрутизации, раздельное туннелирование по приложениям на Android.

### На будущее

8. iOS/macOS: Network Extension, нужен платный аккаунт Apple Developer.
9. Публикация в F-Droid.
10. Второе ядро Xray-core для XHTTP (`type=xhttp`): sing-box его не поддерживает.

**XHTTP** (`type=xhttp` / `splithttp`): такие ссылки сейчас отклоняются с понятной ошибкой на русском, где указано, какая именно ссылка не подошла.

Известные ограничения парсеров: ссылки с `pinSHA256` (прикрепление по хэшу сертификата, в sing-box его нет) отклоняются с ошибкой, VLESS `encryption` кроме `none`, mKCP/QUIC-транспорты и TCP с HTTP-обфускацией не поддерживаются.

## Безопасность

В репозитории только плейсхолдеры (`example.com`, `11111111-2222-…`). Не коммитьте реальные адреса, UUID, пароли и ключи.

## Лицензия

GPL-3.0 (как и sing-box). См. [LICENSE](LICENSE).

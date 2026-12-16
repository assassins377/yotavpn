# Yotavpn

Собственный кроссплатформенный VPN-клиент: **Flutter UI + ядро sing-box**, встроенное как библиотека.
Протоколы: **VLESS** (TCP / gRPC / WebSocket / HTTPUpgrade / H2, TLS и Reality), **Hysteria2** (salamander, port hopping), **TUIC v5**, **Shadowsocks** (в т.ч. 2022, плагины v2ray-plugin / obfs), **Trojan**, **VMess**.

> Стабильная версия — [v0.1.9](https://github.com/assassins377/yotavpn/releases/tag/v0.1.9).
> Предварительная версия — [v0.1.17](https://github.com/assassins377/yotavpn/releases/tag/v0.1.17).
> Доступны Windows x64, Android arm64-v8a и Linux x64. Способы установки указаны на странице релиза.

## Проверка скачанных файлов

Для выпусков с `SHA256SUMS` скачайте пакет и манифест из одной версии. Для проверки происхождения манифеста используйте актуальный GitHub CLI.

```sh
gh attestation verify SHA256SUMS --repo assassins377/yotavpn --signer-workflow assassins377/yotavpn/.github/workflows/ci.yml --source-ref refs/heads/main
```

Можно подставить имя скачанного пакета вместо `SHA256SUMS`, чтобы проверить аттестацию самого файла. Чтобы сверить контрольную сумму пакета с манифестом, используйте `sha256sum --check --ignore-missing SHA256SUMS` на Linux. В PowerShell выполните `Get-FileHash -Algorithm SHA256 -LiteralPath '<имя файла>'` и сравните результат со строкой этого файла в манифесте.

Аттестация подтверждает происхождение файла из GitHub Actions. Для подписи Android APK в Preview используется отладочный ключ Gradle.

## Архитектура

```
yotavpn/
  core/                     Go-модуль поверх sing-box v1.14.9
    yotacore/               Start(configJSON) / Stop() / Status() / лог-колбэк
    cshared/                C ABI для dart:ffi → yotacore.dll / libyotacore.so
    mobile/                 gomobile API для Android → yotacore.aar
    cmd/yotacheck/          CLI: запуск/проверка конфига тем же ядром
    cmd/yotavpnd/           демон рабочего стола: IPC к UI, сам открывает TUN
    Makefile
  app/                      Flutter (android, windows, linux)
    lib/profiles/           модель Profile, парсеры vless:// hy2:// tuic:// ss:// trojan:// vmess://, подписки base64;
                            метаданные в shared_preferences, пароли — в защищённом хранилище системы
    lib/config/             генератор Profile → JSON-конфиг sing-box 1.14, настройки приложения
    lib/core/               CoreService: Android (MethodChannel), рабочий стол — клиент yotavpnd,
                            ffi только с --dart-define=YOTAVPN_CORE_TRANSPORT=ffi
                            (Windows/Linux-прокси через dart:ffi, Linux TUN — отдельный процесс с CAP_NET_ADMIN),
                            Unavailable (ядро не загрузилось — явная ошибка), Fake (только по явному флагу)
    lib/platform/           системный прокси: Windows (реестр + InternetSetOptionW), GNOME (gsettings)
                            и KDE Plasma (KConfig и D-Bus);
                            сохранение и восстановление прежних настроек
    lib/ui/                 экраны: Главная, Профили, Логи, Настройки (Material 3, тема: системная / светлая / тёмная)
    android/.../YotaVpnService.kt   VpnService (только TUN) + foreground-уведомление
    android/.../NetworkMonitor.kt   монитор сети по умолчанию через ConnectivityManager
    linux/                          .desktop (генерируется CMake с абсолютным путём) и hicolor-значки
    tool/gen_samples.dart   примеры конфигов для проверки через yotacheck
  packaging/linux/          пользовательские yotavpn.service и yotavpn.socket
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
* приложение использует локальный Clash API для отображения скорости и проверки задержки через активный профиль. ОС назначает свободный порт на `127.0.0.1` при запуске ядра, а приложение создаёт отдельный токен для каждого подключения.
* опция «Российские сайты напрямую» (по умолчанию выключена): `.ru/.su/.рф` + remote rule-set `geoip-ru` и `geosite-category-ru`, скачиваются через прокси (`http_clients`).
  Если прокси недоступен при первом запуске, rule-set не скачается и ядро не стартует; потом он берётся из `cache_file`.

Для каскада выходной узел лучше делать на VLESS: Hysteria2 работает по UDP и плохо ходит внутри другого туннеля.

## Сборка

Нужны Go версии из `core/go.mod` и Flutter stable. Для Android также нужны Android SDK, NDK и JDK 17.

### Ядро

```bash
cd core
make vet            # go vet с тегами with_quic,with_utls,with_gvisor,with_clash_api
make test           # тесты Go с теми же настройками проверки linkname, что и сборка
make check          # bin/yotacheck
make daemon         # bin/yotavpnd (CGO выключен; в пакет Linux попадает, если скопирован в app/native/linux/)
make linux          # ../app/native/linux/{libyotacore.so,yotavpn-tun}
make windows        # ../app/native/windows/yotacore.dll (на Windows с MinGW или кросс-компиляция)
make android        # ../app/android/app/libs/yotacore.aar (gomobile)
```

Флаг `-checklinkname=0` совпадает с настройкой сборки закреплённой версии sing-box. Параметры `-s -w` уменьшают размер релизных файлов, убирая отладочную информацию. Команда `make test LINKNAME_FLAGS=` запускает проверку с обычными ограничениями Go и помогает при обновлении ядра выяснить, нужен ли ещё флаг совместимости. CI проверяет запуск и остановку ядра через FFI на готовых библиотеках Linux и Windows.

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

### Системный прокси в KDE Plasma

В «Настройки → Режим подключения» выберите «Системный прокси» и подключитесь.
YotaVPN автоматически определяет Plasma 5 или 6. Приложения, которые учитывают
прокси KDE, получают адрес локального HTTP(S) и SOCKS-прокси. Локальные адреса
и частные сети IPv4 входят в список исключений. Права администратора не нужны.

YotaVPN меняет параметры группы `Proxy Settings` в `kioslaverc` и уведомляет
KIO через D-Bus. Прежние настройки восстанавливаются при отключении, закрытии
окна или следующем запуске в KDE после сбоя.

В сеансе Plasma нужны `dbus-send` и пара `kreadconfig` и `kwriteconfig` с
суффиксом `5` или `6`. Пакет с утилитами KConfig в Arch Linux называется
`kconfig`, в Fedora — `kf6-kconfig`, в Kubuntu 24.04 — `libkf5config-bin`.

### Linux TUN

Интерфейс и ядро работают от имени пользователя. Компонент `yotavpn-tun` получает
`CAP_NET_ADMIN` для создания TUN и настройки маршрутов. Доступ к нему есть у
участников группы `yotavpn`. Ядру нужен доступ к `/dev/net/tun`.

Пакеты DEB, RPM и pacman устанавливают компонент с нужными правами.
Добавьте свою учётную запись в группу один раз, выйдите из сеанса Linux и войдите снова.

```sh
sudo usermod -aG yotavpn "$USER"
```

Откройте YotaVPN из меню, выберите «Настройки → Режим подключения → TUN» и
подключитесь. При отключении или выходе ядро закрывает TUN и удаляет свои
маршруты. Системный прокси доступен без членства в группе.

Для AppImage или TAR.GZ используйте `lib/yotavpn-tun` из проверенного TAR.GZ
той же версии. Для сборки из исходников используйте `app/native/linux/yotavpn-tun`,
созданный командой `make -C core linux`. Установите компонент в системный каталог
на файловой системе с поддержкой файловых capabilities. Команда `setcap` входит в
`libcap2-bin` на Ubuntu и `libcap` на Arch и Fedora.

```sh
sudo groupadd -f --system yotavpn
sudo install -D -o root -g yotavpn -m 0750 lib/yotavpn-tun /usr/local/libexec/yotavpn/yotavpn-tun
sudo setcap cap_net_admin=ep /usr/local/libexec/yotavpn/yotavpn-tun
sudo usermod -aG yotavpn "$USER"
```

При обновлении переносимой сборки обновите компонент TUN из того же архива.

### Демон рабочего стола

Рабочий стол по умолчанию говорит с демоном `yotavpnd`, а не поднимает TUN внутри окна.
Протокол описан в [docs/daemon-ipc.md](docs/daemon-ipc.md). На Linux включите пользовательский сокет:

```sh
systemctl --user daemon-reload
systemctl --user enable --now yotavpn.socket
```

Служба получает `CAP_NET_ADMIN` и `CAP_NET_RAW` через `AmbientCapabilities` и не запускается от root.
На Ubuntu 24.04 (systemd 255) пользовательский менеджер эту строку отвергает. Тогда уберите её drop-in-ом
`AmbientCapabilities=` и выполните `sudo setcap cap_net_admin,cap_net_raw+ep /usr/bin/yotavpnd`.
После обновления пакета `setcap` повторяют. На Windows TUN открывает служба `YotaVPND` (`yotavpnd install` от администратора).
Окно из-за этого не перезапускается с повышением прав. Если службы нет, интерфейс пишет «Служба YotaVPN не запущена».
Старый путь, где библиотека ядра загружена в само окно, остаётся флагом `--dart-define=YOTAVPN_CORE_TRANSPORT=ffi`:
на Windows он по-прежнему просит права администратора для TUN.

Для отладки демон можно запустить в терминале: `yotavpnd run` или `yotavpnd run --socket <путь>`.
Ошибка сокета печатается в stderr. Под systemd те же строки смотрит `journalctl --user -u yotavpn -e`.
Строки sing-box демон на диск не пишет: они приходят в экран «Логи» событием протокола.
На Windows службу ставят командой `yotavpnd install` из каталога с `yotavpnd.exe`, а снимают `yotavpnd uninstall`.
Обе команды пишут ошибку в консоль и сами канал не открывают.

### Windows TUN и исключения приложений

Выберите TUN в настройках. При обычном запуске туннель открывает служба, и окно остаётся без прав администратора.
С `--dart-define=YOTAVPN_CORE_TRANSPORT=ffi` первая попытка подключения может потребовать перезапуск приложения с правами администратора. После перезапуска нажмите «Подключить». Драйвер Wintun встроен в используемую сборку sing-tun.

В разделе «Приложения напрямую» выберите файл `.exe`. Если игра и её лаунчер обмениваются трафиком сами, добавьте нужные файлы отдельно. Для вступления изменений в силу переподключитесь. Обычные маршруты для локальной сети и опция «Российские сайты напрямую» продолжают действовать. DNS в TUN обрабатывается правилами DNS приложения.

Для проверки сравните внешний IP у двух программ, одна из которых в списке исключений. Затем проверьте трафик Warface в матче, включая UDP и сетевые процессы лаунчера. Проверьте восстановление доступа к сети после отключения.

### Подписки и диагностика

На вкладке «Защита» видны статус VPN, выбранный профиль, скорость приёма и отдачи и задержка. При подключении отображается замаскированный IP активного сервера. Карточка профиля открывает выбор сохранённого сервера.

В «Профили → Подписки» добавьте HTTPS-ссылку на текстовый или base64-список. Подписку можно обновить вручную и включить автообновление раз в сутки, пока приложение запущено. Если новый список пуст, не загрузился или содержит неподдерживаемую ссылку, сохраняется предыдущий рабочий список. URL хранится в защищённом хранилище.

В «Настройки → Диагностика» до подключения можно проверить профиль, DNS и доступность TCP-порта входного узла. В UDP-профилях до подключения проверяется DNS. В отчёте для буфера обмена указаны протокол, режим и результат проверки. При активном подключении в этом же разделе доступны скорость и задержка через профиль, включая его каскад.

Кнопка «Сравнить профили» запускает ту же проверку для нескольких выбранных профилей и показывает результат рядом с каждым из них.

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
| Рабочий стол: UI без прав говорит с yotavpnd; ffi остаётся по `YOTAVPN_CORE_TRANSPORT=ffi` | 🟡 Клиент и демон покрыты тестами. Живое подключение на Windows и Linux требует проверки |
| Windows TUN и исключения приложений по пути к .exe | 🟡 Служба открывает TUN без перезапуска окна. С флагом ffi окно по-прежнему просит права администратора. Маршрутизация на реальной Windows требует проверки |
| Linux TUN | ✅ Отдельное ядро с `CAP_NET_ADMIN`, установка DEB/RPM/pacman и проверка маршрутов в CI |
| Системный прокси в KDE Plasma 5 и 6 | ✅ Выбор по окружению, откат при ошибке, восстановление после сбоя. KConfig и D-Bus проверяются в CI |
| Скорость и задержка через активный профиль (Clash API) | ✅ Интерфейс в разделе диагностики |
| Подписки по HTTPS с ручным и автоматическим обновлением | ✅ При ошибке загрузки или разбора сохраняется предыдущий список |

## Дорожная карта

### Ближайшие задачи

1. Проверка десктопных сборок на живых Windows и Linux: подключение, режим системного прокси, восстановление прежних настроек прокси.
2. Проверка установки Linux-пакетов и работы TUN в пользовательских сеансах Ubuntu, Fedora и Arch.

### Среднесрочные задачи

1. Проверка службы Windows `YotaVPND`: установка, TUN и второй пользователь.
2. Проверка пользовательского unit Linux на systemd новее 255 и обход через `setcap` на Ubuntu 24.04.
3. Правила маршрутизации, раздельное туннелирование по приложениям на Android.

### На будущее

1. iOS/macOS: Network Extension, нужен платный аккаунт Apple Developer.
2. Публикация в F-Droid.
3. Второе ядро Xray-core для XHTTP (`type=xhttp`): sing-box его не поддерживает.

**XHTTP** (`type=xhttp` / `splithttp`): такие ссылки сейчас отклоняются с понятной ошибкой на русском, где указано, какая именно ссылка не подошла.

Известные ограничения парсеров: ссылки с `pinSHA256` (прикрепление по хэшу сертификата, в sing-box его нет) отклоняются с ошибкой, VLESS `encryption` кроме `none`, mKCP/QUIC-транспорты и TCP с HTTP-обфускацией не поддерживаются.

## Безопасность

В репозитории только плейсхолдеры (`example.com`, `11111111-2222-…`). Не коммитьте реальные адреса, UUID, пароли и ключи.

## Лицензия

GPL-3.0 (как и sing-box). См. [LICENSE](LICENSE).

# Yotavpn

Собственный кроссплатформенный VPN-клиент: **Flutter UI + ядро sing-box**, встроенное как библиотека.
Протоколы: **VLESS** (TCP / gRPC / WebSocket / HTTPUpgrade / H2, TLS и Reality), **Hysteria2** (salamander, port hopping), **TUIC v5**, **Shadowsocks** (в т.ч. 2022, плагины v2ray-plugin / obfs), **Trojan**, **VMess**.

> Статус: каркас (scaffold). Парсер ссылок, генератор конфига, UI и ядро для десктопа работают;
> Android-сервис собран, но ещё не проверен на устройстве. См. «Что готово» ниже.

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
    lib/profiles/           модель Profile, парсеры vless:// hy2:// tuic:// ss:// trojan:// vmess://, подписки base64, хранение
    lib/config/             генератор Profile → JSON-конфиг sing-box 1.14
    lib/core/               CoreService: Android (MethodChannel), Desktop (dart:ffi), Fake (тесты/UI)
    lib/platform/           системный прокси: Windows (реестр + InternetSetOptionW), GNOME (gsettings)
    lib/ui/                 экраны: Главная, Профили, Логи, Настройки (Material 3, тёмная тема)
    android/.../YotaVpnService.kt   VpnService + foreground-уведомление
    tool/gen_samples.dart   примеры конфигов для проверки через yotacheck
```

UI ничего не знает о протоколах: он хранит профили, генерирует из них JSON sing-box и отдаёт ядру
через `start(config)`.

### Конфиг (формат sing-box 1.14)

* inbound: `tun` (`address`, `auto_route`, `strict_route`, `stack: mixed`) или `mixed` на `127.0.0.1:2080` (режим системного прокси);
* outbound на профиль + `direct`; каскад через поле `detour` (профиль A → через профиль B, цепочки любой длины, циклы отклоняются);
* route: rule actions `sniff` и `hijack-dns`, `auto_detect_interface`, `default_domain_resolver`;
* DNS: новый формат серверов, DoH (`1.1.1.1`) через прокси, `local` для резолва адресов серверов;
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
flutter run -d linux      # нужна libyotacore.so (make -C ../core linux); без неё используется фейковое ядро
flutter build apk         # если нет libs/yotacore.aar, собирается заглушка ядра
flutter build windows     # yotacore.dll кладётся рядом с exe
```

Запуск UI без ядра: `flutter run --dart-define=YOTAVPN_FAKE_CORE=true` (прежнее имя `YOTA_FAKE_CORE` тоже работает).

## Что готово и что нет

| Часть | Статус |
|---|---|
| Парсеры `vless://`, `hy2://`/`hysteria2://`, `tuic://`, `ss://` (SIP002, 2022, legacy), `trojan://`, `vmess://` (base64 JSON и URI), многострочная вставка, base64-подписка, понятная ошибка по каждой ссылке | ✅ с тестами |
| Генератор конфига sing-box 1.14 (TUN, прокси, каскад, РФ напрямую) | ✅ с тестами, проверен реальным ядром (`yotacheck -check`) |
| Go-ядро: yotacore, c-shared ABI, yotacheck | ✅ собирается, конфиги стартуют |
| Desktop: dart:ffi к libyotacore.so / yotacore.dll, режим системного прокси | ✅ код есть, на живом Windows не проверено |
| Android: VpnService, уведомление, MethodChannel/EventChannel, .aar | 🟡 собирается, на устройстве не проверено |
| Android: монитор сети через ConnectivityManager (как в libbox) | ⏳ TODO (`core/mobile/platform.go`) |
| Windows TUN (wintun, нужны права администратора) | ⏳ TODO |
| Скорость up/down на главном экране (Clash API) | ⏳ TODO |

## Дорожная карта

1. Подписки по URL с автообновлением.
2. Проверка пинга и выбор лучшего сервера через Clash API (`127.0.0.1:9090`, уже включён в конфиге).
3. Windows TUN через wintun с запросом повышения прав.
4. Linux TUN: `CAP_NET_ADMIN` (`setcap cap_net_admin+ep`) или polkit-хелпер; KDE-прокси.
5. Правила маршрутизации, раздельное туннелирование по приложениям на Android.
6. iOS/macOS: Network Extension, нужен платный аккаунт Apple Developer.
7. Публикация в F-Droid.
8. Второе ядро Xray-core для XHTTP (`type=xhttp`): sing-box его не поддерживает.

**XHTTP** (`type=xhttp` / `splithttp`): такие ссылки сейчас отклоняются с понятной ошибкой на русском, где указано, какая именно ссылка не подошла.

Известные ограничения парсеров: ссылки с `pinSHA256` (прикрепление по хэшу сертификата, в sing-box его нет) отклоняются с ошибкой, VLESS `encryption` кроме `none`, mKCP/QUIC-транспорты и TCP с HTTP-обфускацией не поддерживаются; подписки по URL (`https://…`) пока нужно открыть в браузере и вставить содержимое.

## Безопасность

В репозитории только плейсхолдеры (`example.com`, `11111111-2222-…`). Не коммитьте реальные адреса, UUID, пароли и ключи.

## Лицензия

GPL-3.0 (как и sing-box). См. [LICENSE](LICENSE).

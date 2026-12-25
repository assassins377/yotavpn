# Сборка YotaVPN

Версия приложения `0.1.32+33`. Ядро — sing-box 1.14.9 с форком `v1.14.9-yotavpn.2`. Теги Go: `with_quic,with_utls,with_gvisor,with_clash_api,badlinkname,tfogo_checklinkname0`. К флагам линковки добавляется `-checklinkname=0`.

Команды ядра описаны в `README.md` (`make -C core`). Ниже — что реально собрано 2026-12-19 на Windows и как владелец подключает свой ключ Android. Каталоги `core/bin/` и `app/native/` в Git не входят.

## Что есть на машине разработки

| Инструмент | Результат |
|---|---|
| Flutter 3.50.3, Dart 3.14.3 | Есть, `C:\src\flutter` |
| Go 1.27.4 | Есть. `core/go.mod` указывает 1.27.3 |
| CMake 4.4.4 | Есть |
| Visual Studio Community 2026 Insiders 18.13, Windows 10 SDK 10.0.26100.0 | Есть. Flutter помечает установку как предварительную |
| gcc (WinLibs) | Есть, им собран `yotacore.dll` |
| JDK | Нет в `PATH` |
| Android SDK, `ANDROID_HOME` | Нет |
| gomobile | Нет |
| Компилятор Linux / `libyotacore.so` | Нет. Кросс-сборка чистого Go для Linux выполнена |

Глобальные SDK в этом проходе не ставились.

## Windows

Собрано:

- `core/bin/yotacheck.exe` — проверка конфига и `yotacheck -ruleset file.srs`
- `core/bin/yotavpnd.exe` и копия `app/native/windows/yotavpnd.exe`, `CGO_ENABLED=0`, версия демона 0.1.20
- `app/native/windows/yotacore.dll`, `CGO_ENABLED=1`, `CC=gcc`, `-buildmode=c-shared`

Окно:

```bash
cd app
flutter build windows --release
```

Каталог `app/build/windows/x64/runner/Release` собран командой `flutter build windows --release`. Zip этого каталога: `app/build/yotavpn-0.1.20-windows-x64.zip`, 44464799 байт, SHA256 `45F1E683E1E848F3A99C2F432463E71C2BB87EA2AA259B52AF7A4DD6EF0C4813`. В архиве 29 записей, сумма несжатых размеров 118553695 байт. Каталог `app/build` в Git не входит. Это локальная Release-сборка, не опубликованный релиз GitHub. Публикация и теги в этом проходе не запускались.

Размеры бинарников ядра: `yotacheck.exe` 42686976, SHA256 `50C7326D253FA9FECCE62A5BF63A07031F6700090E6E64DE764356FA9ECF6788` (в zip его нет); `yotavpnd.exe` 42865152, SHA256 `E77770B7D006EB89E6E92CCAA856E9753EC2B40C7A2511DF5A272997A7579191`; `yotacore.dll` 42707456, SHA256 `8EA96CA7AA2EF29C780279D6AD67CE4C438C11D49EF4D3BF326C9FCAC6CA52A7`. Linux `yotavpnd` 43290748, SHA256 `0EB404C3CBD2138B8E09E57F3AFB1B068E70CA1871E8C3E0EB8DF991EC7551FB`. Linux `yotavpn-tun` 43212924, SHA256 `50A838B4E2AC335F069A432D1ACBAEDC4AFDCC3E515D84BEB5691B9FC4075CA4`.

### Состав zip

Размер в таблице — несжатый. Сжатый размер указан там, где он важен для оценки пакета.

| Файл | Назначение | Размер, байт | Нужен обычному пользователю | Обязателен для стандартной сборки | Только для разработки |
|---|---|---:|---|---|---|
| `yotavpn.exe` | Окно Flutter | 175616 | да | да | нет |
| `yotavpnd.exe` | Демон, владеет туннелем и системным прокси | 42865152 | да | да | нет |
| `yotacore.dll` | Парсер sing-box для тела `.srs` и запасной путь FFI | 42707456 | да, для проверки списка правил | да: CI требует непустой файл, окно открывает его при наличии | нет |
| `flutter_windows.dll` | Движок Flutter | 21333504 | да | да | нет |
| `flutter_secure_storage_windows_plugin.dll` | Хранение секретов профиля | 161280 | да | да | нет |
| `data/app.so` | Снимок Dart AOT | 7668696 | да | да | нет |
| `data/icudtl.dat` | Данные ICU | 864880 | да | да | нет |
| `data/flutter_assets/` | Шрифты, иконка, шейдеры, `NOTICES.Z`, манифест | остальное содержимое архива | да: Flutter читает манифест | да в том виде, как его кладёт `flutter build` | нет |
| `yotacheck.exe` | Проверка конфига и `.srs` из командной строки | 42686976, в архиве отсутствует | нет | нет | да |

Импорты PE, снятые с этих файлов:

- `yotavpn.exe` и плагин хранения зависят от `MSVCP140.dll`, `VCRUNTIME140.dll`, `VCRUNTIME140_1.dll`. Этих трёх файлов в zip нет. На этой Windows 10 они лежат в `%WINDIR%\System32`, и окно из Release запустилось. Чистая система без VC++ Runtime 2015–2022 окно не откроет. Демон и `yotacore.dll` эти библиотеки не импортируют: DLL зависит от `KERNEL32` и UCRT, демон — только от `kernel32`.
- `flutter_windows.dll` тянет системные `OPENGL32`, `dxgi`, `WS2_32`, `IPHLPAPI`, `UIAutomationCore` и соседние DLL Windows. Отдельной поставки они не требуют.

`yotacore.dll` стандартному туннелю демона не нужна. Рабочий путь окна — именованный канал `\\.\pipe\yotavpn-control`. FFI (`YOTAVPN_CORE_TRANSPORT=ffi`) — отдельный режим. При этом `main.dart` открывает DLL рядом с exe и вызывает `YotaCheckRuleSet` до замены файла списка. Нет файла или символа — остаётся проверка заголовка на Dart. Поддержку FFI из исходников не убирать. Из стандартного пакета DLL не исключать: job Windows в CI проверяет непустой `yotacore.dll` и гоняет `flutter test` с `YOTACORE_LIB`.

Уменьшение пакета возможно и в этом проходе не делалось:

- Выкинуть DLL — минус 15354062 сжатых байта из 44464799. Пропадёт разбор тела `.srs` парсером sing-box, сломается проверка CI.
- Пять неиспользуемых начертаний Phosphor (Bold, Duotone, Fill, Light, Thin) сжимаются в 1027473 байта. Код окна берёт только `PhosphorIconsRegular`. Файлы входят в `AssetManifest`. Вырезать их без смены манифеста нельзя.
- `yotacheck.exe` в пакет уже не входит.

### Проверка содержимого

Поиск по дереву Release, без вывода найденных строк наружу:

- Нет блоков `BEGIN PRIVATE KEY`, `BEGIN RSA PRIVATE KEY`, `BEGIN OPENSSH PRIVATE KEY`, нет `key.properties`, `storePassword=`, `id_rsa`, `vmess://`, `trojan://`, `hysteria2://`.
- Строки `vless://` и `hy2://` есть внутри `app.so`. Это литералы разбора ссылок в снимке Dart, не сохранённая подписка.
- В `yotavpnd.exe` и `yotacore.dll` есть путь PDB Wintun вида `C:\Users\<имя>\Projects\wintun\Release\amd64\wintun.pdb`. Это след сборки Wintun, не профиль и не подписка пользователя. В этом проходе путь не вычищался.
- Пользовательских настроек, списков профилей и keystore в архиве нет. `yotacheck.exe` и отладочных `.pdb` нет.

Контрольная сумма локального zip приведена выше. Job публикации CI считает `SHA256SUMS` уже существующих артефактов. Этот проход workflow не запускал и релиз не публиковал.

## Сборка с форком XHTTP

Снято 2026-12-19 на `feature/xhttp-integration` после `replace` на `github.com/assassins377/sing-box v1.14.9-yotavpn.1`. Теги и флаги линковки те же. Числа «до» — upstream-сборка той же машины до подмены. Время «после» снято с тёплого кэша и со временем «до» не сравнивается.

| Файл | До, байт | После, байт |
|---|---:|---:|
| `yotavpnd.exe` | 42865152 | 42904576 |
| `yotacore.dll` | 42707456 | 42747904 |
| Linux `yotavpnd` | 43290748 | 43331708 |
| Linux `yotavpn-tun` | 43212924 | 43253884 |
| `yotacheck.exe` | 42686976 | 42726912 |

`flutter build windows --release` завершился с кодом 0 за 43.5 с. Новый zip `app/build/yotavpn-0.1.20-xhttp-windows-x64.zip`: 44500677 байт, 24 записи, несжатых 118633612. Прежний zip 44464799 байт не перезаписывался. В новом архиве выросли только демон и DLL; добавился `native_assets.json` на 45 байт. `yotavpn.exe` остался 175616 байт. Старый архив хранил пустые каталоги отдельными записями.

`libyotacore.so`, окно Linux и Android в этом проходе не собирались. Отдельный upstream `sing-box.exe` для пары размеров не собирался. Форк `cmd/sing-box` собрался в `sing-box.exe` на 44434944 байт за 34.354 с. Это одиночная сборка, не сравнение.

## Linux

На этой машине собраны только бинарники без CGO:

- `app/native/linux/yotavpnd`
- `app/native/linux/yotavpn-tun`

`app/native/linux/libyotacore.so` отсутствует. `flutter build linux` здесь не запускался: нет Linux-компилятора и нет Linux-окружения Flutter. Кросс-сборка двух файлов Go полную сборку Linux не закрывает.

CI, который в этом проходе не запускался:

- Job `linux` на `ubuntu-24.04` ставит `clang`, `cmake`, `ninja-build`, `pkg-config`, `libgtk-3-dev`, `liblzma-dev`, `libsecret-1-dev`, `libjsoncpp-dev`, `desktop-file-utils`, `xvfb`, `xauth`, `xdotool`, `libgl1-mesa-dri`, `imagemagick`, `squashfs-tools`, `libkf5config-bin`, `dbus-bin` и `dbus-daemon`, забирает артефакт ядра (`yotacheck`, `libyotacore.so`, `yotavpn-tun`, `yotavpnd`), выполняет `flutter build linux --release`, проверяет `ldd`, окно, `package_linux.sh`, тест TUN в namespace и AppImage.
- `linux-arch` собирает пакет в контейнере `archlinux:base-devel` через `makepkg`.
- `linux-rpm` собирает пакет в `fedora:44` через `rpmbuild`.

Зависимости пакетов, как они записаны в репозитории:

- Deb (`app/tool/package_linux.sh`): `libc6 (>= 2.39)`, `libgtk-3-0t64`, `libsecret-1-0`, `libstdc++6`, `liblzma5`, `libegl1`, `libgl1`, `libgles2`, `libjsoncpp25`, `passwd`, `libcap2-bin`; рекомендует `gnome-keyring`.
- Fedora (`yotavpn.spec`): `glibc >= 2.39`, `gtk3`, `libsecret`, `libstdc++`, `xz-libs`, `libglvnd-egl`, `libglvnd-gles`, `libglvnd-glx`, `gsettings-desktop-schemas`.
- Arch (`PKGBUILD`): `glibc>=2.39`, `gtk3`, `libsecret`, `libgcc`, `libstdc++`, `xz`, `libglvnd`, `gsettings-desktop-schemas`, `shadow`, `libcap`.

CMake Linux требует `gtk+-3.0`. Метаданные deb рассчитаны на имя `libgtk-3-0t64` и glibc не ниже 2.39. Ubuntu 22.04 с glibc 2.35 и пакетом `libgtk-3-0` под эту строку Depends не подходит. Это чтение метаданных, не прогон на этих дистрибутивах.

Службы `packaging/linux/yotavpn.service` и `yotavpn.socket` ставятся в пользовательский systemd (`/usr/lib/systemd/user`). У unit нет `AmbientCapabilities`: пользовательский systemd отклоняет их с кодом 218. Права записаны на файлах: помощник `cap_net_admin=ep`, демон `cap_net_admin,cap_net_raw=ep`. CI проверяет отсутствие `AmbientCapabilities`.

## Android

Локально не собрано. На машине разработки нет `java` в `PATH`, нет `ANDROID_HOME` и `ANDROID_SDK_ROOT`, нет `gomobile`, нет `app/android/app/libs/yotacore.aar`, нет `app/android/key.properties`. `app/android/local.properties` содержит только `flutter.sdk`. Глобальные SDK в этом проходе не ставились, ключ подписи не создавался.

Версии, которые уже заданы проектом и CI:

| Инструмент | Версия |
|---|---|
| Gradle Wrapper | 9.5.0 |
| Android Gradle Plugin | 9.3.1 |
| Kotlin | 2.4.20 |
| JDK | Temurin 17, цель JVM 17 |
| compileSdk / targetSdk | 36, из Flutter 3.50.3 |
| minSdk приложения | 24 |
| NDK | 28.2.13676358 |
| gomobile | `@latest` на момент job, затем `gomobile init` |
| AAR API | 21 (`-androidapi 21`), ниже minSdk 24 |
| `mobile_scanner` | ^7.5.1 |

Команды воспроизводимой сборки, когда SDK уже есть. Их здесь не запускали:

```bash
go install golang.org/x/mobile/cmd/gomobile@latest golang.org/x/mobile/cmd/gobind@latest
gomobile init
make -C core android
```

`make android` пишет `app/android/app/libs/yotacore.aar` командой `gomobile bind -target=android/arm64,android/arm,android/amd64 -androidapi 21 -javapkg=io.yotavpn.core`. Без AAR исходники берутся из `src/noCore/kotlin`, и APK остаётся заглушкой. С AAR подключается `src/withCore/kotlin`. `jniLibs.useLegacyPackaging = true` из-за размера `libgojni.so`.

Дальше, из каталога `app`:

```bash
flutter build apk --debug
```

Release:

```bash
# preview, debug-ключ, только при явном флаге
set YOTAVPN_PREVIEW=true
flutter build apk --release --target-platform=android-arm64 --split-per-abi
```

Стабильная подпись читает `app/android/key.properties` и keystore владельца. Файла нет и `YOTAVPN_PREVIEW` не задан — `assembleRelease` и `bundleRelease` останавливаются текстом `Stable release is not signed with the debug key`. Flutter может не прокинуть `-P`, поэтому надёжный переключатель — переменная окружения.

Существующий workflow это умеет и в этом проходе не запускался. Job Android на обычном прогоне собирает debug APK и гоняет `:app:testDebugUnitTest`. Preview release APK (`YOTAVPN_PREVIEW=true`, arm64) собирается только когда публикация включена: сообщение коммита на `main` начинается с `Release YotaVPN v` либо ручной `workflow_dispatch`. Комментарий CI предупреждает, что распаковка NDK 28.2 на runner занимала весь диск. Позже в job Android добавлена релизная подпись из секретов GitHub Actions (см. ниже).

Манифест `app/android/app/src/main/AndroidManifest.xml`: `INTERNET`, `CAMERA`, `ACCESS_NETWORK_STATE`, `CHANGE_NETWORK_STATE`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_SYSTEM_EXEMPTED`, `POST_NOTIFICATIONS`. Камера объявлена с `required=false`. `QUERY_ALL_PACKAGES` нет. `allowBackup=false`. Служба `.YotaVpnService` не экспортируется, тип `systemExempted`, permission `BIND_VPN_SERVICE`, action `android.net.VpnService`, `SUPPORTS_ALWAYS_ON=true`. Пакет `io.yotavpn.yotavpn`. Разбор тела `.srs` парсером sing-box на Android появится после нового AAR с экспортом. До этого остаётся структурная проверка на Dart.

### Свой ключ и preview

`app/android/key.properties` и сам keystore в Git не кладутся. Файл лежит в `app/android/` и в репозиторий не попадает. Пример содержимого, пароли только у владельца:

```properties
storePassword=...
keyPassword=...
keyAlias=...
storeFile=../keys/yotavpn.jks
```

`storeFile` считается от модуля `android/app` либо задаётся абсолютным путём. Каталог с ключом лучше держать вне рабочей копии.

Поведение `assembleRelease` и `bundleRelease`:

- есть `key.properties` — подпись `signingConfigs.release`;
- файла нет, но задано `YOTAVPN_PREVIEW=true` или `-Pyotavpn.preview=true` — подпись debug и сборка явно предварительная;
- файла нет и флаг не задан — Gradle останавливается текстом `Stable release is not signed with the debug key`.

Job `Android AAR + APK` в `.github/workflows/ci.yml` читает секреты репозитория `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` и `ANDROID_KEY_PASSWORD`. Если заданы все четыре, keystore декодируется в `${{ runner.temp }}/yotavpn-release.jks`, рядом создаётся `app/android/key.properties` с абсолютным `storeFile`, и `flutter build apk --release` запускается без `YOTAVPN_PREVIEW`. Так собирается release APK и на pull request, и при публикации prerelease. Шаг проверки сверяет SHA-256 сертификата APK через `apksigner` с отпечатком релизного ключа и отвергает `CN=Android Debug`. Файлы подписи удаляются шагом с `if: always()`. Если секретов нет (например, pull request из форка), публикация собирает preview с `YOTAVPN_PREVIEW=true`, а обычный прогон — только debug APK. Если задана только часть секретов, job останавливается и не откатывается на отладочный ключ. Keystore и пароли в репозиторий не попадают.

Смена ключа: APK до v0.1.32 подписаны отладочным ключом. Android не обновляет приложение ключом с другой подписью, поэтому при первом переходе на APK с релизной подписью нужна переустановка: сохранить ссылки профилей, удалить старую установку, поставить новую.

### Установщик Windows

После сборки `flutter build windows --release` выполните из корня проекта в PowerShell `./app/tool/build_installer.ps1`. Нужен Inno Setup 6 в стандартной папке Program Files (x86). Результат находится в `app/build/installer`. CI загружает компилятор 6.7.4 с проверкой SHA-256, дважды устанавливает приложение в тестовую папку и удаляет его. Версия клиента в `app/lib/platform/releases.dart` должна совпадать с `app/pubspec.yaml`. Это проверяет `app/test/releases_test.dart`.

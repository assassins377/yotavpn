# Сборка YotaVPN

Версия приложения `0.1.20+21`. Ядро — sing-box 1.14.9. Теги Go: `with_quic,with_utls,with_gvisor,with_clash_api,badlinkname,tfogo_checklinkname0`. К флагам линковки добавляется `-checklinkname=0`.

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

Каталог `app/build/windows/x64/runner/Release` собран командой `flutter build windows --release`. В нём есть `yotavpn.exe` (175616 байт), `yotavpnd.exe` и `yotacore.dll`. Zip этого каталога: `app/build/yotavpn-0.1.20-windows-x64.zip` (44464799 байт). Каталог `app/build` в Git не входит.

Размеры бинарников ядра: `yotacheck.exe` 42686976, `yotavpnd.exe` 42865152, `yotacore.dll` 42707456, Linux `yotavpnd` 43290748, Linux `yotavpn-tun` 43212924.

## Linux

На этой машине собраны только бинарники без CGO:

- `app/native/linux/yotavpnd`
- `app/native/linux/yotavpn-tun`

`libyotacore.so` и `flutter build linux` здесь не собирались: нет Linux-компилятора и нет Linux-окружения Flutter. Их собирает CI на Linux.

## Android

Не собрано. Нужны Android SDK, NDK, JDK 17 и `gomobile`, затем:

```bash
make -C core android
cd app
flutter build apk --release --target-platform=android-arm64 --split-per-abi
```

Без AAR Gradle берёт заглушку Kotlin. Такой APK не содержит боевое ядро. `mobile_scanner` в дереве есть, но APK этой машиной не проверялся.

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

Текущий job публикации в `.github/workflows/ci.yml` — prerelease. Он ставит `YOTAVPN_PREVIEW=true`. Стабильную подпись этот workflow не выпускает: для неё переменную убирают и передают `key.properties` через секрет CI, не через файл в Git. Долгоживущий ключ в этом проходе не создавался. Сам Gradle на этой машине не запускался: нет Android SDK и JDK.

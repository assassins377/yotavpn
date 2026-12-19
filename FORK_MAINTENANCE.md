# Сопровождение форка sing-box

Ветка `feature/xhttp-integration`. Это экспериментальная сборка. В `docs/audit` и в опубликованный релиз замена модуля не входит.

## Исходный upstream

- Репозиторий: https://github.com/SagerNet/sing-box
- Тег: `v1.14.9`
- Коммит тега: `45705f2fd5aaece9b64ee55802b5ec04e658c6a0`
- `go` в `go.mod` upstream: `1.26.0`
- Лицензия: GPL-3.0-or-later. Дополнительное условие в `LICENSE`: производная работа не использует имя приложения и не намекает на связь с ним без предварительного согласия.

## Текущий тег форка

- Репозиторий: https://github.com/assassins377/sing-box
- Тег: `v1.14.9-yotavpn.1`
- Коммит тега: `bb0be98eb3a34ab6ca6641b2cf99bed2464d5bfa`
- Единственный коммит поверх upstream: `b7fdf392957bd368668eef62a51ab524a0d879e3`, сообщение «Add a client for the XHTTP transport.», автор assassins377, 2026-12-17 19:27:13 +0300
- `git merge-base` тегов `v1.14.9` и `v1.14.9-yotavpn.1` равен `45705f2fd5aaece9b64ee55802b5ec04e658c6a0`. Форк — это upstream v1.14.9 плюс один коммит.
- В `core/go.mod` YotaVPN строка требования остаётся `github.com/sagernet/sing-box v1.14.9`. Подмена:

```
replace github.com/sagernet/sing-box => github.com/assassins377/sing-box v1.14.9-yotavpn.1
```

`core/yotacore/core.go` по-прежнему сообщает `SingBoxVersion = "1.14.9"`. Это версия upstream. `yotacheck -version` отдельно печатает версию YotaVPN, версию upstream, версию форка, если модуль подменён известным путём модуля, и строку `experimental yes` или `experimental no`. Сборка через `go.work` без записи replace получает `sing-box (devel)` и `experimental yes`: Go не записывает путь рабочего каталога. Поле `core` в hello демона остаётся `1.14.9`.

В этом этапе форк не обновлялся до другой версии sing-box. Upstream 1.14.10 в сборку не входил.

## Локальная ветка жизненного цикла

Тег `v1.14.9-yotavpn.1` не переписывался и не публиковался заново. Исправления этапа 5.1.1 лежат только в локальной ветке `fix/xhttp-lifecycle` клона форка, коммит `8074e2ac69209e423f8954c6d638a345129dbe26`, родитель `b7fdf392957bd368668eef62a51ab524a0d879e3`. На GitHub ветка не отправлялась. Нового тега нет.

`core/go.mod` YotaVPN по-прежнему указывает опубликованный тег. Сборка без локального `go.work` воспроизводит тег и не содержит этих исправлений. Чтобы они попали в распространяемый бинарник, нужен новый опубликованный тег форка и смена `replace`. Этот этап тег не создаёт.

Локальная проверка против ветки делается отдельным `go.work` вне репозитория YotaVPN. Файл с абсолютным путём в коммит не входит.

## Изменённые файлы

`git diff --stat v1.14.9 v1.14.9-yotavpn.1`: 9 файлов, 902 вставки, 1 удаление. `go.mod`, `go.sum` и `LICENSE` форка не отличаются от upstream.

| Файл | Что изменилось |
|---|---|
| `constant/v2ray.go` | Константа `V2RayTransportTypeXHTTP = "xhttp"` |
| `option/v2ray_transport.go` | Значение перечисления, `MarshalJSON`, `UnmarshalJSON`, схема |
| `option/v2ray_xhttp.go` | Новая модель `V2RayXHTTPOptions` |
| `transport/v2ray/transport.go` | Клиент вызывает `v2rayxhttp.NewClient`. Сервер возвращает ошибку «xhttp server transport is not implemented» |
| `transport/v2rayxhttp/client.go` | Новый клиент |
| `transport/v2rayxhttp/client_test.go` | Локальные тесты клиента |
| `transport/v2rayxhttp/conn.go` | Соединения stream и packet |
| `transport/v2rayxhttp/reality.go` | `//go:build with_utls`, определение Reality |
| `transport/v2rayxhttp/reality_stub.go` | `//go:build !with_utls`, `isReality` всегда ложен |

Другие реализации протоколов этим diff не редактировались. Новая ветка `switch` стоит рядом с http, ws, quic, grpc и httpupgrade.

## Сторонние зависимости

В модуле форка новых требований `go.mod` нет.

В `core/go.mod` YotaVPN после `go mod tidy` пакет `github.com/miekg/dns v1.1.72` перешёл из indirect в прямой `require`. Его уже импортирует `core/mobile/dns.go`. Это не зависимость, добавленная коммитом форка.

Суммы модуля форка в `core/go.sum`:

- `github.com/assassins377/sing-box v1.14.9-yotavpn.1 h1:DI1143ZVoiPdq5ZppLf7PfIQCqJC9STU5/u470LkC30=`
- `github.com/assassins377/sing-box v1.14.9-yotavpn.1/go.mod h1:JJVmOp0mWRQtRxpNaU2/7Bh9M4G9gDAORr4K10dexNE=`

Запись upstream `github.com/sagernet/sing-box v1.14.9` из `go.sum` убрана, потому что модуль подменён.

## Лицензии и происхождение кода

Форк остаётся под GPL-3.0-or-later вместе с условием upstream об имени. YotaVPN тоже GPL-3.0, поэтому объединение модулей по лицензии GPL допустимо. Имя sing-box и намёк на связь с SagerNet в названии продукта не используются.

В каталоге `transport/v2rayxhttp` нет заголовка copyright Xray и нет заголовка MPL. Комментарий пакета говорит, что кадрирование повторяет текущего клиента Xray. Отсутствие чужого заголовка не доказывает, что текст написан с нуля. Существующие уведомления, включая `LICENSE` upstream и комментарий пакета, на этапе 5.1.1 не удалялись.

Публичный клиент Xray-core в `transport/internet/splithttp` устроен иначе: там `DialerClient`, пул загрузок HTTP/1.1, `WaitReadCloser`, HTTP/3 и браузерный набор. Репозиторий Xray-core публикует MPL-2.0. Построчного сравнения с этим деревом не было. Совпадают идеи кадра: идентификатор сессии в пути, отступ в `Referer`, режимы `packet-up`, `stream-up` и `stream-one`. Этого недостаточно, чтобы назвать файлы форка независимыми или производными от MPL.

Неподтверждённые вопросы, отдельно от сделанных правок:

- Является ли клиент форка пересказом исходника Xray или самостоятельной записью того же кадра. Заголовок MPL из-за этого не добавлялся и не снимался.
- Нужны ли файлу форка обязанности MPL-2.0, если часть текста когда-либо была перенесена. Этот этап такое происхождение не установил и не опроверг.
- Полный `go test ./...` дерева sing-box по-прежнему не запускался.

## Порядок обновления upstream

1. Не подменять тег молча. Сначала снять diff `v1.14.9..v1.14.9-yotavpn.1` и перенести только клиент XHTTP на новый тег upstream отдельным коммитом форка.
2. Сохранить отказ серверного транспорта, пока сервер не реализован и не проверен.
3. Не отключать проверку сертификата. `InsecureSkipVerify` в библиотечном `NewClient` отсутствует. В тестах httptest он допустим только у клиента, который обходит `NewClient`.
4. Прогнать `go test` пакета `transport/v2rayxhttp` с тегами CI YotaVPN и без `with_utls`.
5. Обновить `replace` в `core/go.mod` на новый тег и выполнить `go mod tidy` в `core/`.
6. Прогнать `go vet`, `go test ./...` и `yotacheck -check` на документах VLESS, VMess, Trojan, Shadowsocks, Hysteria2, TUIC и XHTTP.
7. Повторить `flutter analyze` и `flutter test`.
8. Собрать бинарники и сравнить размеры с предыдущей записью в `BUILD.md`.

Полный `go test ./...` всего дерева sing-box в этом этапе не запускался. Перед обновлением upstream его стоит прогнать на машине, где это занимает приемлемое время.

## Проверка регрессий

Теги CI: `with_quic,with_utls,with_gvisor,with_clash_api,badlinkname,tfogo_checklinkname0`, линковка `-checklinkname=0`.

Минимум после каждого обновления форка:

- существующие тесты `core/yotacore`, включая `xhttp_config_test.go`;
- документы `yotacheck -check` для шести уже поддерживаемых протоколов и для `type: xhttp`;
- отказ неизвестного режима, ALPN `h3` и `stream-one` без TLS;
- `flutter test` парсера, генератора, шаринга и Smart Connect;
- старт и стоп ядра без TUN, повторный старт, занятый порт, освобождение порта.

`yotacheck` подтверждает только то, что ядро принимает документ. Живой сервер XHTTP этим не заменяется.

## Порядок возврата на upstream

1. Удалить строку `replace` из `core/go.mod`.
2. В `core/` выполнить `go mod tidy`.
3. Пересобрать `yotavpnd`, `yotacore.dll` и пакеты Linux.
4. Пользовательские данные не удалять. Профили лежат в SharedPreferences, секреты в `SecretStore`.

Генератор этой ветки пишет `transport.type = xhttp`. Upstream sing-box 1.14.9 такой документ отвергает при старте. Старый путь, который молча подменял неизвестный транспорт на TCP, сюда не возвращался: молчаливый TCP изменил бы смысл ссылки. Остальные сохранённые профили на upstream собираются как раньше.

Ветка `docs/audit` этой подмены не содержит. Переключение сборки на неё тоже возвращает upstream, не трогая файлы пользователя.

## Ответственность за обновления безопасности

Пока в сборке стоит `replace`, исправления upstream sing-box не попадают в YotaVPN сами. Их переносит тот, кто обновляет тег форка. Окно между релизом upstream и новым тегом `v1.14.9-yotavpn.*` — это окно, в котором экспериментальная сборка отстаёт.

Минимум отличий: один клиентский транспорт и его регистрация. Новые зависимости не добавлять. Второй процесс ядра этим файлом не вводится.

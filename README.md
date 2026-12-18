# Интеграционный репозиторий Авантюры

Репозиторий хранит Compose, сквозную проверку и закреплённые версии сервисов. Для сборки нужны Git, Python 3, Docker с Compose и PowerShell 7. Запускайте команды из корня репозитория.

```powershell
python scripts/fetch-sources.py
docker compose up -d --build
pwsh -File smoke.ps1 -CheckImport
```

Compose собирает `personal`, `events` и `chat`, поднимает Traefik, PostGIS и Redpanda. В одном PostGIS создаются отдельные базы и журналы Goose. Источники подгружаются в `sources/` по SHA из `sources.lock.json`. Для обновления сервиса внесите в lock новый SHA из его репозитория и откройте PR в `adventure-dev`.

API доступен на `http://127.0.0.1:8090`, панель Traefik — на `http://127.0.0.1:8091`. При смене `ADVENTURE_HTTP_PORT` укажите новый адрес через `-BaseUrl`. Скрипт создаёт тестовую учётную запись в локальной базе. Ключ `-CheckImport` публикует тестовую встречу и проверяет цепочку Redpanda → геолента → вступление → REST-история чата.

Crawler включается отдельным профилем, поскольку обращается к Timepad. `TIMEPAD_CITY` и `TIMEPAD_TOKEN` передаются через окружение запуска. `ADVENTURE_EVENTS_TOPIC` применяется к обоим сервисам, по умолчанию это `events.raw`.

```powershell
docker compose --profile crawler up -d --build
```

Для веб-превью установите зависимости через `npm ci` в `sources/frontend` и выполните `npm run web -- --localhost --port 8182`. Превью использует мок API. Уведомления пока проходят только Go-проверки.

Конфигурация рассчитана на локальную машину. У API и брокера привязка к loopback, у PostGIS нет опубликованного порта. Учётные данные являются локальными значениями для разработки.

## GitHub Actions

На PR в репозиторий и push в `main` запускаются `go test` и `go vet` для пяти модулей, проверка типов и экспорт Expo web, сборка четырёх Docker-образов и сквозной тест Compose. В Actions можно скачать артефакт `expo-web`. Crawler собирается, но в интеграционной проверке его заменяет тестовая запись в Redpanda.

Для публикации запустите **Adventure CI → Run workflow** на `main` с флагом `publish`. После успешных проверок job публикует четыре образа в GHCR с тегом `sha-<полный SHA adventure-dev>`. У аккаунта, с которого скачиваются пакеты, должен быть доступ к ним.

Чтобы поднять опубликованную сборку из клона `adventure-dev`, укажите тег из итогов workflow.

```powershell
$env:ADVENTURE_IMAGE_PREFIX = 'ghcr.io/vsemogosi-adventure/adventure-dev-'
$env:ADVENTURE_IMAGE_TAG = 'sha-<полный SHA из Actions>'
docker compose pull
docker compose up -d --no-build
```

Для контейнеров в отдельном окружении предусмотрены `COMPOSE_PROJECT_NAME`, `ADVENTURE_HTTP_PORT`, `ADVENTURE_DASHBOARD_PORT` и `ADVENTURE_KAFKA_PORT`. Runtime-конфигурация рассчитана на локальный запуск.

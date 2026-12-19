# Интеграционный репозиторий Авантюры

Репозиторий хранит Compose, сквозную проверку и закреплённые версии сервисов. Для сборки нужны Git, Python 3, Docker с Compose и PowerShell 7. Запускайте команды из корня репозитория.

```powershell
python scripts/fetch-sources.py
docker compose up -d --build
pwsh -File smoke.ps1 -CheckImport -CheckNotifications
```

Compose собирает `personal`, `events`, `chat` и `notifications`, поднимает Traefik, PostGIS и Redpanda. Сервисы используют отдельные базы и журналы Goose. Служебный контейнер `notifications-db` создаёт базу уведомлений при необходимости, в том числе в уже существующем томе PostGIS. Источники подгружаются в `sources/` по SHA из `sources.lock.json`. Для обновления сервиса внесите в lock новый SHA из его репозитория и откройте PR в `adventure-dev`.

API доступен на `http://127.0.0.1:8090`, панель Traefik — на `http://127.0.0.1:8091`. При смене `ADVENTURE_HTTP_PORT` укажите новый адрес через `-BaseUrl`. Скрипт создаёт тестовую учётную запись в локальной базе. Ключ `-CheckImport` публикует тестовую встречу и проверяет цепочку Redpanda → геолента → вступление → REST-история чата.

Ключ `-CheckNotifications` создаёт двух пользователей и проверяет Kafka → inbox → WebSocket через Traefik, изоляцию пользователей и отметку о прочтении. Топик задаётся через `ADVENTURE_NOTIFICATIONS_TOPIC`, по умолчанию `notifications.requested.v1`. В общем стеке Expo Push выключен. Smoke сам публикует тестовую команду, подключение реальных источников событий и мобильного клиента выполняется отдельно.

Crawler включается отдельным профилем, поскольку обращается к Timepad. `TIMEPAD_CITY` и `TIMEPAD_TOKEN` передаются через окружение запуска. `ADVENTURE_EVENTS_TOPIC` применяется к обоим сервисам, по умолчанию это `events.raw`.

```powershell
docker compose --profile crawler up -d --build
```

Для веб-превью установите зависимости через `npm ci` в `sources/frontend` и выполните `npm run web -- --localhost --port 8182`. Превью использует мок API.

Конфигурация рассчитана на локальную машину. У API и брокера привязка к loopback, у PostGIS нет опубликованного порта. Учётные данные являются локальными значениями для разработки.

## GitHub Actions

На PR в репозиторий и push в `main` запускаются `go test` и `go vet` для пяти модулей, проверка типов и экспорт Expo web, сборка пяти Docker-образов и сквозной тест Compose. В Actions можно скачать артефакт `expo-web`. Crawler собирается. Импорт в smoke использует тестовую запись в Redpanda.

CI собирает `expo-web` с реальной регистрацией, входом, профилем и онбордингом через `personal`. По умолчанию браузер отправляет запросы на тот же origin. При размещении артефакта направьте в Traefik маршруты `/v1/auth/*`, `/v1/profile`, `/v1/profile/*` и `/v1/interests`. Для отдельного API задайте его публичный HTTPS-адрес в переменной репозитория `EXPO_PUBLIC_API_URL` в GitHub Actions, разрешите origin фронта в CORS и пересоберите артефакт.

Для публикации запустите **Adventure CI → Run workflow** на `main` с флагом `publish`. После успешных проверок job публикует пять образов в GHCR с тегом `sha-<полный SHA adventure-dev>`. У аккаунта, с которого скачиваются пакеты, должен быть доступ к ним.

Чтобы поднять опубликованную сборку из клона `adventure-dev`, укажите тег из итогов workflow.

```powershell
$env:ADVENTURE_IMAGE_PREFIX = 'ghcr.io/vsemogosi-adventure/adventure-dev-'
$env:ADVENTURE_IMAGE_TAG = 'sha-<полный SHA из Actions>'
docker compose pull
docker compose up -d --no-build
```

Для контейнеров в отдельном окружении предусмотрены `COMPOSE_PROJECT_NAME`, `ADVENTURE_HTTP_PORT`, `ADVENTURE_DASHBOARD_PORT` и `ADVENTURE_KAFKA_PORT`. Runtime-конфигурация рассчитана на локальный запуск.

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

## Быстрый запуск живого стенда на Windows

Понадобятся CMake 3.19+, Windows PowerShell 5.1 или PowerShell 7, Docker Desktop, Git, Python 3, Node.js 22 и `llama-server` в `PATH`. По умолчанию модель берётся из `../.local-models/qwen2.5-0.5b-instruct-q4_k_m.gguf`. Для другого пути задайте `ADVENTURE_QWEN_MODEL`.

Из `adventure-dev` запустите:

```powershell
cmake -P live.cmake -- up
```

Скрипт поднимет проект `adventure-real`, Qwen и веб-клиент в фоне. Откройте [веб-клиент](http://localhost:8492), войдите и сохраните интересы и геопозицию до первого импорта. API доступен на `http://127.0.0.1:8490`, логи Qwen и веб-клиента пишутся в `.live/`.

Из того же каталога выполните нужную команду. Короткая форма тоже поддерживается, например `cmake -P live.cmake --push`.

| Команда | Действие |
| --- | --- |
| `cmake -P live.cmake --iphone` | Запускает Expo Go для iPhone поверх работающего локального стенда. |
| `cmake -P live.cmake -- timepad` | Запускает живой импорт и воркер. Берёт `TIMEPAD_TOKEN` из окружения или `../crawler/internal/config/.env`, затем при необходимости запрашивает его. Город задаётся через `TIMEPAD_CITY`, по умолчанию Москва. Повторный запуск начинает новый цикл импорта. |
| `cmake -P live.cmake -- push` | Включает доставку через Expo. Для защищённого Expo API предварительно задайте `NOTIFY_EXPO_ACCESS_TOKEN`. [Подготовка приложения для телефона](../frontend/README.md#фоновые-уведомления-на-телефоне). |
| `cmake -P live.cmake -- logs` | Показывает логи контейнеров. |
| `cmake -P live.cmake -- down` | Останавливает Qwen, веб-клиент и контейнеры с сохранением данных. |

Для запуска на iPhone установите [Expo Go](https://expo.dev/go), войдите в тот же аккаунт Expo, что и на ПК, и подключите оба устройства к одной доверенной сети Wi‑Fi. После `up` выполните `cmake -P live.cmake --iphone` и откройте выведенный адрес в Safari на телефоне. Если ПК выбрал другой сетевой интерфейс, перед запуском укажите его IPv4 через `ADVENTURE_PHONE_HOST`. Прокси Expo Go слушает этот адрес на порту `8495` и подключается к API того же стенда. Для отдельной внутренней сборки на iPhone потребуется [Apple Developer Program и регистрация устройства](https://docs.expo.dev/build/internal-distribution/).

Чтобы проверить локальную ветку фронтенда на iPhone, укажите её каталог в `ADVENTURE_PHONE_FRONTEND` перед командой `--iphone`. Для этого каталога предварительно выполните `npm ci`.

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

## Локальная интеграция из соседних репозиториев

`compose.local.yaml` собирает сервисы из соседних каталогов `personal`, `events`, `chat`, `notifications` и `crawler`. Для этого режима нужны локальные ветки с изменениями интеграции. Закреплённые версии для CI остаются в `sources.lock.json`.

Из корня `adventure-dev` в PowerShell:

```powershell
$env:ADVENTURE_HTTP_PORT = '8290'
$env:ADVENTURE_DASHBOARD_PORT = '8291'
$env:ADVENTURE_KAFKA_PORT = '19292'
$env:ADVENTURE_IMAGE_PREFIX = 'adventure-live-'
docker compose -p adventure-live -f docker-compose.yaml -f compose.local.yaml up -d --build --wait
```

Для воспроизводимого теста импорта запустите в отдельном терминале `node scripts/timepad-fixture.mjs` из `adventure-dev`. В терминале Compose выполните:

```powershell
$env:TIMEPAD_URL = 'http://host.docker.internal:8305/events.json'
$env:TIMEPAD_CITY = 'Москва'
# На чистом брокере создайте топики до первого запуска краулера.
docker compose -p adventure-live exec -T redpanda rpk topic create events.raw notifications.requested.v1
docker compose -p adventure-live -f docker-compose.yaml -f compose.local.yaml --profile crawler up -d --build crawler
node scripts/smoke-live.mjs
```

Скрипт регистрирует тестовые аккаунты и проверяет импорт, гостевой просмотр, вступление и выход, пинг, сообщения и уведомления. Доставка в inbox идёт через Kafka. Для живого Timepad уберите `TIMEPAD_URL` и настройте `TIMEPAD_CITY` и `TIMEPAD_TOKEN` при необходимости.

### Классификация Timepad

Краулер публикует карточки в `events.raw`. Сервис `events` применяет правила по тегам и заголовку. Если правила не определили категорию, он сохраняет встречу и задание на классификацию в одной транзакции. Встреча доступна в ленте сразу. Отдельный процесс `events-category-worker` читает очередь из Postgres и обновляет категорию и теги интересов. Изменение карточки создаёт новую версию задания. При недоступной модели воркер повторяет попытку позже.

После классификации новой встречи `events` отправляет уведомление пользователям в радиусе `TIMEPAD_NOTIFICATION_RADIUS_METERS` с хотя бы одним совпавшим интересом. По умолчанию радиус равен 3000 м. Повторный импорт и обновление карточки не создают новую рассылку. Карточки, ожидающие модель, остаются в очереди до классификации или окончания встречи.

Когда до начала активной встречи остаётся 30 минут или меньше, `events` ставит напоминание в очередь для каждого пользователя со статусом участия `joined`. Напоминание ставится в очередь один раз на пользователя и встречу. Вступившие в последние 30 минут также получают напоминание, пока встреча ещё не началась.

Для [Qwen2.5-0.5B-Instruct Q4_K_M](https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF) запустите `llama-server` с моделью GGUF, алиасом `qwen2.5-0.5b-instruct`, аргументами `--reasoning off -c 1024 -np 1` и адресом, доступным контейнеру воркера. Из `adventure-dev` укажите полный URL сервера и запустите воркер.

```powershell
$env:CATEGORY_MODEL_URL = 'http://host.docker.internal:8477/v1/chat/completions'
docker compose -p adventure-live -f docker-compose.yaml -f compose.local.yaml up -d --build events-category-worker
```

`node scripts/smoke-categories.mjs` проверяет неблокирующий импорт на отдельном Compose-проекте `adventure-category-check` с запущенным `events`. Проверка временно запускает имитатор модели и публикует тестовые карточки. Для другого имени проекта задайте `ADVENTURE_CATEGORY_TEST_PROJECT`.

После подключения Qwen `node scripts/smoke-event-notifications.mjs` проверяет классификацию карточки без категорий, отбор получателей по расстоянию и интересам, отсутствие дубля при повторном импорте, напоминания для текущих участников и сохранение аватара. Используйте отдельный Compose-проект с запущенными сервисами и Qwen-воркером. По умолчанию сценарий обращается к `adventure-mvp` через `http://127.0.0.1:8490`. Для другого стенда задайте `ADVENTURE_NOTIFICATION_TEST_PROJECT` и `ADVENTURE_LIVE_URL`.

Встреча завершается в `ends_at` или через 12 часов после начала, если время окончания отсутствует. `events` переводит встречу в `finished` и публикует её UUID в топик `event.finished`. `chat` подписывается через `LIFECYCLE_BROKERS` и переводит чат в режим чтения. Для проверки на отдельном тестовом проекте Compose запустите `node scripts/smoke-lifecycle.mjs`, указав имя проекта в `ADVENTURE_LIFECYCLE_PROJECT` и URL шлюза в `ADVENTURE_LIVE_URL`. По умолчанию используются `adventure-lifecycle` и `http://127.0.0.1:8390`. Скрипт создаёт тестовые аккаунты и встречи.

Для проверки экранов запустите из `frontend` Metro и общий HTTP/WS-прокси в двух терминалах:

```powershell
$env:EXPO_PUBLIC_API_URL = '/'
npm run web -- --localhost --port 8189
```

```powershell
$env:ADVENTURE_HTTP_PORT = '8290'
node scripts/live-preview.js
```

Откройте `http://localhost:8188`. Traefik и PostgreSQL доступны только локальному стенду. Для Expo Go можно запустить прокси на Wi‑Fi-интерфейсе через `ADVENTURE_PREVIEW_HOST` и указать его HTTP-адрес в `EXPO_PUBLIC_API_URL`. Для отдельного развёртывания используйте HTTPS и WSS, настройку исходного адреса WebSocket и маршруты из `traefik/dynamic/routes.yml`.

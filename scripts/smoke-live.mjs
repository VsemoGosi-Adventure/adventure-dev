import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';

const origin = process.env.ADVENTURE_LIVE_URL || 'http://127.0.0.1:8290';
const fixtureTitle = process.env.ADVENTURE_FIXTURE_TITLE || 'Локальная встреча · Настолки';
const eventList = '/api/events/nearby?lat=55.7603&lng=37.6465&radius=3000';

async function request(path, { method = 'GET', token, data, status = 200 } = {}) {
  const response = await fetch(origin + path, {
    method,
    headers: {
      ...(token ? { Authorization: 'Bearer ' + token } : {}),
      ...(data ? { 'Content-Type': 'application/json' } : {}),
    },
    body: data ? JSON.stringify(data) : undefined,
    signal: AbortSignal.timeout(8000),
  });
  assert.equal(response.status, status, method + ' ' + path + ' → ' + response.status);
  if (response.headers.get('content-type')?.includes('application/json')) return response.json();
}

async function register() {
  const username = 'live_' + randomUUID().slice(0, 8);
  return request('/v1/auth/register', {
    method: 'POST', status: 201,
    data: { username, email: username + '@example.test', password: 'LocalSmoke!2026' },
  });
}

async function awaitEvent() {
  for (let attempt = 0; attempt < 30; attempt++) {
    const items = await request(eventList);
    const match = items.find(({ title }) => title === fixtureTitle);
    if (match) return match;
    await new Promise((resolve) => setTimeout(resolve, 1000));
  }
  throw new Error('Встреча из crawler не появилась в геоленте');
}

function openSocket(path, token) {
  return new Promise((resolve, reject) => {
    const url = new URL(path, origin);
    url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:';
    const socket = new WebSocket(url, ['adventure.v1', 'bearer.' + token]);
    const timeout = setTimeout(() => { socket.close(); reject(new Error('WebSocket timeout: ' + path)); }, 8000);
    socket.addEventListener('open', () => { clearTimeout(timeout); resolve(socket); }, { once: true });
    socket.addEventListener('error', () => { clearTimeout(timeout); reject(new Error('WebSocket error: ' + path)); }, { once: true });
  });
}

function whenSocketReceives(socket, label, test) {
  return new Promise((resolve, reject) => {
    const timeout = setTimeout(() => {
      socket.removeEventListener('message', receive);
      reject(new Error('No matching WebSocket message: ' + label));
    }, 35000);
    function receive({ data }) {
      const event = JSON.parse(data);
      if (!test(event)) return;
      clearTimeout(timeout);
      socket.removeEventListener('message', receive);
      resolve(event);
    }
    socket.addEventListener('message', receive);
  });
}

const event = await awaitEvent();
assert.equal(event.category, 'Игры и квизы');
assert.ok(event.tags.includes('interest:board-games'));
const matchingCategory = encodeURIComponent('Игры и квизы');
const recommendations = await request(eventList + '&category=' + matchingCategory + '&interest=board-games&interest=board-games');
assert.equal(recommendations.find(({ id }) => id === event.id)?.interest_matches, 1);
const otherCategory = await request(eventList + '&category=' + encodeURIComponent('Кино') + '&interest=board-games');
assert.ok(!otherCategory.some(({ id }) => id === event.id));
const chronological = await request(eventList + '&sort=time&category=' + matchingCategory + '&interest=board-games');
const chronologicalEvent = chronological.find(({ id }) => id === event.id);
assert.ok(chronologicalEvent);
assert.equal(chronologicalEvent.interest_matches ?? 0, 0);
const filteredByInterest = await request(eventList + '&sort=time&filter_interest=cinema&filter_interest=board-games');
assert.ok(filteredByInterest.some(({ id }) => id === event.id));
const excludedByInterest = await request(eventList + '&interest=board-games&filter_interest=cinema');
assert.ok(!excludedByInterest.some(({ id }) => id === event.id));
assert.equal(event.address, '');
const first = (await register()).access_token;
const second = (await register()).access_token;
const third = (await register()).access_token;
const distant = (await register()).access_token;
const catalog = await request('/v1/interests', { token: second });
const boardGames = catalog.find(({ slug }) => slug === 'board-games');
const cinema = catalog.find(({ slug }) => slug === 'cinema');
assert.ok(boardGames && cinema);
for (const [token, interest, latitude] of [
  [second, boardGames, 55.7603], [third, cinema, 55.7603], [distant, boardGames, 55.8603],
]) {
  await request('/v1/profile/interests/' + interest.id, { method: 'PUT', status: 204, token });
  await request('/v1/profile/location', {
    method: 'PUT', status: 204, token, data: { latitude, longitude: 37.6465 },
  });
}
await request('/internal/v1/profiles/nearby-by-interest?lat=55.7603&lng=37.6465&radius=500&interest=board-games', { status: 404 });
const meeting = '/api/events/' + event.id;
const chat = '/api/v1/chats/' + event.id;
const notifications = '/api/v1/notifications';
await request(chat + '/messages', { token: third, status: 403 });
await request(meeting + '/join', { method: 'POST', status: 200, token: first });
await request(meeting + '/join', { method: 'POST', status: 200, token: second });
assert.equal((await request(meeting, { token: first })).is_participant, true);
assert.ok((await request(meeting, { token: first })).address);
assert.equal((await request(meeting + '/participants', { token: first })).length >= 2, true);
assert.equal((await request('/api/events/my', { token: first })).some(({ id }) => id === event.id), true);

const sockets = [];
try {
  await request(meeting + '/join', { method: 'POST', token: third });
  const full = await request(meeting + '/ping', {
    method: 'POST', token: first, status: 409, data: { radius_meters: 500, message: 'Мест нет' },
  });
  assert.equal(full.error, 'event has reached maximum participants');
  await request(meeting + '/leave', { method: 'POST', token: third });
  const inbox = await openSocket(notifications + '/ws', second);
  sockets.push(inbox);
  const pingNotice = whenSocketReceives(inbox, 'nearby ping notification', (row) => row.notification?.type === 'nearby_ping' && row.notification.body === 'Идём играть');
  const ping = await request(meeting + '/ping', {
    method: 'POST', token: first, status: 201, data: { radius_meters: 500, message: 'Идём играть' },
  });
  assert.ok(ping.expires_at);
  const pings = await request('/api/events/pings/nearby?lat=55.7603&lng=37.6465', { token: second });
  assert.ok(pings.some(({ id }) => id === ping.id));
  const pingDelivered = await pingNotice;
  assert.equal(pingDelivered.notification.payload.ping_id, ping.id);
  await request(notifications + '/' + pingDelivered.notification.id + '/read', { method: 'PATCH', token: second });
  await request('/v1/profile/location', { method: 'DELETE', status: 204, token: second });
  const listener = await openSocket(chat + '/ws', second);
  sockets.push(listener);
  const sender = await openSocket(chat + '/ws', first);
  sockets.push(sender);
  const nonce = randomUUID();
  const text = 'Сообщение для локальной проверки ' + nonce;
  const incoming = whenSocketReceives(listener, 'chat delivery', (row) => row.event_type === 'message.new' && row.body === text);
  const delivered = whenSocketReceives(inbox, 'chat notification', (row) => row.notification?.type === 'chat_message' &&
    row.notification.payload?.event_id === event.id);
  const confirmed = whenSocketReceives(sender, 'sender confirmation', (row) => row.client_message_id === nonce && row.body === text);
  sender.send(JSON.stringify({ type: 'text', body: text, client_message_id: nonce }));
  const [message, notice, ack] = await Promise.all([incoming, delivered, confirmed]);
  assert.equal(message.id, ack.id);
  assert.equal(notice.notification.payload.message_id, message.id);
  assert.ok((await request(chat + '/messages', { token: second })).messages.some(({ id }) => id === message.id));
  assert.equal((await request(notifications + '/unread-count', { token: second })).unread_count, 1);
  assert.ok((await request(notifications, { token: second })).items.some(({ id }) => id === notice.notification.id));
  await request(notifications + '/' + notice.notification.id + '/read', { method: 'PATCH', token: second });
  assert.equal((await request(notifications + '/unread-count', { token: second })).unread_count, 0);
  assert.equal((await request(notifications + '/unread-count', { token: third })).unread_count, 0);
  assert.equal((await request(notifications + '/unread-count', { token: distant })).unread_count, 0);
  await request(meeting + '/leave', { method: 'POST', status: 200, token: second });
  await request(chat + '/messages', { token: second, status: 403 });
} finally {
  sockets.forEach((socket) => socket.close());
  await Promise.allSettled([first, second, third].map((token) => request(meeting + '/leave', { method: 'POST', token })));
  await Promise.allSettled([third, distant].map((token) => request('/v1/profile/location', {
    method: 'DELETE', status: 204, token,
  })));
}

console.log('Passed: crawler → геолента → карточка → участие → пинг → чат → Kafka → уведомление → прочтение → выход');

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { setTimeout as sleep } from 'node:timers/promises';

// Use a disposable Compose project. This check inserts test events and users.
const project = process.env.ADVENTURE_LIFECYCLE_PROJECT || 'adventure-lifecycle';
const origin = process.env.ADVENTURE_LIVE_URL || 'http://127.0.0.1:8390';
const coordinates = 'lat=55.7603&lng=37.6465';
const nonce = randomUUID();

function sql(database, statement) {
  return execFileSync('docker', [
    'exec', '-i', project + '-postgres-1', 'psql',
    '-U', 'postgres', '-d', database, '-XAtq', '-v', 'ON_ERROR_STOP=1',
  ], { input: statement, encoding: 'utf8' }).trim();
}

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

async function register(suffix) {
  const username = 'ttl_' + nonce.slice(0, 8) + suffix;
  return (await request('/v1/auth/register', {
    method: 'POST', status: 201,
    data: { username, email: username + '@example.test', password: 'LocalSmoke!2026' },
  })).access_token;
}

const member = await register('a');
const guest = await register('b');
const [fallback, expired, explicit] = [randomUUID(), randomUUID(), randomUUID()];
sql('adventure_events', `
  WITH location AS (
    INSERT INTO events.locations (name, address, fuzzy_district, coordinates)
    VALUES ('Lifecycle', 'Test address', 'Test district', ST_MakePoint(37.6465, 55.7603)::geography)
    RETURNING id
  )
  INSERT INTO events.events (id, location_id, title, starts_at, ends_at, external_source, external_source_id)
  SELECT fixture.id, location.id, 'Lifecycle check', fixture.starts_at, fixture.ends_at, 'smoke', fixture.id::text
  FROM location CROSS JOIN (VALUES
    ('${fallback}'::uuid, NOW() - INTERVAL '11 hours', NULL::timestamptz),
    ('${expired}'::uuid, NOW() - INTERVAL '13 hours', NULL::timestamptz),
    ('${explicit}'::uuid, NOW() - INTERVAL '1 hour', NOW() + INTERVAL '20 seconds')
  ) AS fixture(id, starts_at, ends_at);
`);

const items = await request('/api/events/nearby?' + coordinates);
const fallbackItem = items.find(({ id }) => id === fallback);
assert.ok(fallbackItem, 'T+11h with no end should be visible');
assert.equal(Date.parse(fallbackItem.ends_at) - Date.parse(fallbackItem.starts_at), 12 * 3600_000);
assert.ok(!items.some(({ id }) => id === expired), 'T+13h with no end should be hidden');

const eventPath = '/api/events/' + explicit;
const chatPath = '/api/v1/chats/' + explicit;
await request(eventPath + '/join', { method: 'POST', token: member });
const ping = await request(eventPath + '/ping', {
  method: 'POST', status: 201, token: member, data: { radius_meters: 500, message: 'Test ping' },
});
assert.equal(Date.parse(ping.expires_at), Date.parse((await request(eventPath)).ends_at));

const socket = new WebSocket(origin.replace(/^http/, 'ws') + chatPath + '/ws', [
  'adventure.v1', 'bearer.' + member,
]);
const signal = AbortSignal.timeout(35_000);
function nextSocketEvent(type) {
  return new Promise((resolve, reject) => {
    signal.addEventListener('abort', () => reject(signal.reason), { once: true });
    socket.addEventListener(type, resolve, { once: true });
  });
}
try {
  await nextSocketEvent('open');
  const closed = nextSocketEvent('close');
  const message = nextSocketEvent('message');
  socket.send(JSON.stringify({ type: 'text', body: 'Saved before the archive' }));
  assert.equal(JSON.parse((await message).data).body, 'Saved before the archive');
  await closed;
} finally {
  socket.close();
}

let archived;
for (let attempt = 0; attempt < 30; attempt++) {
  archived = sql('adventure_chat', `
    SELECT count(*) FROM chat.event_chats WHERE event_id IN ('${explicit}', '${expired}') AND NOT is_active;
  `);
  if (archived === '2') break;
  await sleep(1000);
}
assert.equal(archived, '2');
assert.equal(sql('adventure_events', `
  SELECT count(*) FROM events.events WHERE id IN ('${explicit}', '${expired}') AND status = 'finished';
`), '2');
await request(eventPath + '/join', { method: 'POST', status: 409, token: guest });
await request(eventPath + '/ping', {
  method: 'POST', status: 409, token: member, data: { radius_meters: 500, message: 'Too late' },
});
assert.ok(!(await request('/api/events/nearby?' + coordinates)).some(({ id }) => id === explicit));
assert.ok(!(await request('/api/events/pings/nearby?' + coordinates, { token: member }))
  .some(({ id }) => id === ping.id));
await request(chatPath + '/ws', { token: member, status: 409 });
assert.ok((await request(chatPath + '/messages', { token: member })).messages
  .some(({ body }) => body === 'Saved before the archive'));
await request(chatPath + '/messages', { token: guest, status: 403 });
console.log('Passed: 12-hour fallback, explicit expiry, closed WebSocket, readable history and persisted archives');

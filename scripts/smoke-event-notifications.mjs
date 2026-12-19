import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { setTimeout as sleep } from 'node:timers/promises';

const project = process.env.ADVENTURE_NOTIFICATION_TEST_PROJECT || 'adventure-mvp';
const origin = process.env.ADVENTURE_LIVE_URL || 'http://127.0.0.1:8490';
const nonce = randomUUID();
const inbox = '/api/v1/notifications';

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
  const username = 'notice_' + nonce.slice(0, 8) + suffix;
  const credentials = { email: username + '@example.test', password: 'LocalSmoke!2026' };
  const account = await request('/v1/auth/register', { method: 'POST', status: 201, data: { username, ...credentials } });
  return { token: account.access_token, username, credentials };
}

async function until(check, label, timeout = 25000) {
  const deadline = Date.now() + timeout;
  do {
    const result = await check();
    if (result) return result;
    await sleep(350);
  } while (Date.now() < deadline);
  throw new Error(label);
}

function docker(container, args, input) {
  return execFileSync('docker', ['exec', '-i', project + '-' + container + '-1', ...args], { input, encoding: 'utf8' });
}

function publish(event) {
  docker('redpanda', ['rpk', 'topic', 'produce', 'events.raw', '-p', '0'], JSON.stringify(event) + '\n');
}

async function notices(token, eventID, type) {
  return (await request(inbox, { token })).items.filter((item) => item.type === type && item.payload.event_id === eventID);
}

const [matching, different, distant] = await Promise.all(['a', 'b', 'c'].map(register));
const catalog = await request('/v1/interests', { token: matching.token });
const getInterest = (slug) => catalog.find((item) => item.slug === slug).id;
for (const [account, slug, latitude] of [
  [matching, 'workshops', 55.7603], [different, 'cinema', 55.7603], [distant, 'workshops', 55.8603],
]) {
  await request('/v1/profile/interests/' + getInterest(slug), { method: 'PUT', status: 204, token: account.token });
  await request('/v1/profile/location', {
    method: 'PUT', status: 204, token: account.token, data: { latitude, longitude: 37.6465 },
  });
}

const avatar = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aA3kAAAAASUVORK5CYII=';
await request('/v1/profile', { method: 'PUT', token: matching.token, data: { username: matching.username, avatarUrl: avatar } });
const login = await request('/v1/auth/login', { method: 'POST', data: matching.credentials });
assert.equal((await request('/v1/profile', { token: login.access_token })).avatarUrl, avatar);

const event = {
  external_source: 'timepad', external_source_id: nonce, title: 'Суббота в студии',
  description: 'Под руководством керамиста каждый участник слепит чашку из глины и украсит её ангобами.',
  starts_at: new Date(Date.now() + 7200000).toISOString(),
  location: { name: 'Студия ' + nonce, latitude: 55.7603, longitude: 37.6465 },
};
publish(event);
const list = '/api/events/nearby?lat=55.7603&lng=37.6465&radius=3000&filter_interest=workshops';
const classified = await until(async () =>
  (await request(list)).find(({ location_name }) => location_name === event.location.name), 'Timepad event did not receive the workshop tag');
assert.equal(classified.category, 'Мастер-классы');
const id = classified.id;
await until(async () => (await notices(matching.token, id, 'nearby_event')).length === 1, 'No nearby event notification');
publish(event);
publish({ ...event, title: 'Суббота в студии ' + nonce });
const meeting = '/api/events/' + id;
await until(async () => (await request(meeting)).title.endsWith(nonce), 'The reimport did not reach events');

for (const account of [matching, different, distant]) await request(meeting + '/join', { method: 'POST', token: account.token });
await request(meeting + '/leave', { method: 'POST', token: distant.token });
docker('postgres', ['psql', '-U', 'postgres', '-d', 'adventure_events', '-v', 'ON_ERROR_STOP=1'],
  `UPDATE events.events SET starts_at = NOW() + INTERVAL '29 minutes' WHERE id = '${id}';\n`);
await until(async () => (await notices(matching.token, id, 'event_reminder')).length === 1 &&
  (await notices(different.token, id, 'event_reminder')).length === 1, 'No reminder for both current participants');
await sleep(5500);
assert.equal((await notices(matching.token, id, 'nearby_event')).length, 1);
assert.equal((await notices(different.token, id, 'nearby_event')).length, 0);
assert.equal((await notices(distant.token, id, 'nearby_event')).length, 0);
assert.equal((await notices(matching.token, id, 'event_reminder')).length, 1);
assert.equal((await notices(different.token, id, 'event_reminder')).length, 1);
assert.equal((await notices(distant.token, id, 'event_reminder')).length, 0);
console.log('Passed: model classification, matching nearby recipients, reimport deduplication, reminders and avatar persistence');

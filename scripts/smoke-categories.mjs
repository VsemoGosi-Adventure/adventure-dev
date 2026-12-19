import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { createServer } from 'node:http';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';

const project = process.env.ADVENTURE_CATEGORY_TEST_PROJECT || 'adventure-category-check';
const cwd = fileURLToPath(new URL('../', import.meta.url));
const marker = randomUUID();
const first = 'classification-' + marker;
const second = 'concurrent-' + marker;
const replay = 'replay-' + marker;
const retry = 'retry-' + marker;
let release;
const responseGate = new Promise((resolve) => { release = resolve; });
let calls = 0;
let failedOnce = false;
const mock = createServer(async (request, response) => {
  const chunks = [];
  for await (const chunk of request) chunks.push(chunk);
  const input = JSON.parse(Buffer.concat(chunks).toString('utf8'));
  if (!input.messages.at(-1)?.content.includes(marker)) {
    response.writeHead(400).end();
    return;
  }
  calls++;
  if (!failedOnce && input.messages.at(-1).content.includes('retry fixture')) {
    failedOnce = true;
    response.writeHead(503).end();
    return;
  }
  await responseGate;
  response.writeHead(200, { 'Content-Type': 'application/json' });
  response.end(JSON.stringify({ choices: [{ message: { content: 'Мастер-классы' } }] }));
});

function docker(args, { input, env } = {}) {
  return execFileSync('docker', args, { cwd, env, input, encoding: 'utf8' }).trim();
}

function sql(query) {
  return docker(['exec', '-i', project + '-postgres-1', 'psql',
    '-U', 'postgres', '-d', 'adventure_events', '-XAtq', '-v', 'ON_ERROR_STOP=1'], { input: query });
}

function publish(id, title, description = '') {
  docker(['exec', '-i', project + '-redpanda-1', 'rpk', 'topic', 'produce', 'events.raw', '-p', '0'], {
    input: JSON.stringify({
      external_source: 'timepad', external_source_id: id, title, description,
      starts_at: new Date(Date.now() + 3600000).toISOString(),
      location: { name: 'Test venue', latitude: 55.76, longitude: 37.65 },
    }) + '\n',
  });
}

function tags(id) {
  return sql(`SELECT array_to_string(tags, '|') FROM events.events WHERE external_source_id = '${id}'`);
}

async function until(check, label, timeout = 10000) {
  const deadline = Date.now() + timeout;
  do {
    if (check()) return;
    await sleep(200);
  } while (Date.now() < deadline);
  throw new Error(label);
}

await new Promise((resolve, reject) => {
  mock.once('error', reject);
  mock.listen(0, '0.0.0.0', resolve);
});

try {
  const brokers = project + '-redpanda-1';
  if (!docker(['exec', brokers, 'rpk', 'topic', 'list']).includes('events.raw')) {
    docker(['exec', brokers, 'rpk', 'topic', 'create', 'events.raw']);
  }
  docker(['compose', '-p', project, '-f', 'docker-compose.yaml', '-f', 'compose.local.yaml',
    'up', '-d', '--no-deps', '--no-build', 'events-category-worker'], {
    env: {
      ...process.env,
      ADVENTURE_IMAGE_PREFIX: process.env.ADVENTURE_IMAGE_PREFIX || project + '-',
      CATEGORY_MODEL_URL: 'http://host.docker.internal:' + mock.address().port + '/v1/chat/completions',
      CATEGORY_MODEL: 'category-test',
    },
  });
  assert.equal(docker(['inspect', '-f', '{{index .Args 0}}', project + '-events-category-worker-1']), 'classify-timepad');

  const description = 'Каждый слепит чашку из глины. ' + marker;
  publish(first, 'Суббота в студии', description);
  await until(() => calls === 1, 'Worker did not call the model', 15000);
  assert.equal(tags(first), 'category:Без категории');
  publish(second, 'Квиз по кино');
  await until(() => tags(second).includes('category:Игры и квизы'), 'Kafka import waited for the blocked model');
  assert.equal(calls, 1);
  assert.equal(tags(first), 'category:Без категории');

  release();
  await until(() => tags(first).includes('category:Мастер-классы'), 'Worker did not persist the model result');
  assert.ok(tags(first).includes('interest:workshops'));
  publish(first, 'Суббота в студии', description);
  publish(replay, 'Квиз по кино');
  await until(() => tags(replay).includes('category:Игры и квизы'), 'Kafka did not process the replay');
  assert.equal(tags(first), 'category:Мастер-классы|interest:workshops');
  assert.equal(calls, 1);

  publish(retry, 'Суббота в студии', 'retry fixture ' + marker);
  await until(() => sql(`
      SELECT lease_token IS NULL AND available_at > NOW() + INTERVAL '30 seconds'
      FROM events.category_jobs JOIN events.events e ON e.id = event_id
      WHERE e.external_source_id = '${retry}';
    `) === 't', 'Unavailable model did not leave the task scheduled for retry');
  assert.equal(tags(retry), 'category:Без категории');
  sql(`
    UPDATE events.category_jobs SET available_at = NOW()
    WHERE event_id = (SELECT id FROM events.events WHERE external_source_id = '${retry}');
  `);
  await until(() => tags(retry).includes('category:Мастер-классы'), 'Retry did not finish classification');
  console.log('Passed: separate worker, nonblocking import, category persistence, replay deduplication and recovery after HTTP 503');
} finally {
  release();
  mock.closeAllConnections();
  mock.close();
}

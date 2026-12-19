import { createServer } from 'node:http';

const now = Date.now();
const event = {
  id: 987600001,
  name: 'Локальная встреча · Настолки',
  url: 'https://example.test/events/987600001',
  description_short: 'Открытый вечер настольных игр.',
  starts_at: new Date(now + 3_600_000).toISOString(),
  ends_at: new Date(now + 7_200_000).toISOString(),
  access_status: 'public',
  tickets_limit: 3,
  categories: [{ id: 7, name: 'Настольные игры', tag: 'Настольные игры' }],
  location: { name: 'Чистые пруды', city: 'Москва', address: 'Мясницкая улица, 24', latitude: 55.7603, longitude: 37.6465 },
};

createServer((req, res) => {
  const query = new URL(req.url, 'http://localhost').searchParams;
  const empty = Number(query.get('skip') || 0) > 0;
  res.writeHead(200, { 'Content-Type': 'application/json' });
  res.end(JSON.stringify({ total: 1, values: empty ? [] : [event] }));
}).listen(Number(process.env.TIMEPAD_FIXTURE_PORT || 8305), '0.0.0.0');

import { test } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { WebSocket } from 'ws';
import { attachStand } from './relay.mjs';

const recipientToken = 'r'.repeat(64);
const helperToken = 'h'.repeat(64);

async function fixture(t, extra = {}) {
  const server = http.createServer();
  const stand = attachStand(server, { recipientToken, helperToken, expiresAt: Date.now() + 60_000, ...extra });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  const url = `ws://127.0.0.1:${server.address().port}/signal`;
  const clients = [];
  t.after(async () => {
    for (const client of clients) client.terminate();
    stand.close();
    await new Promise(resolve => server.close(resolve));
  });
  function connect(token) {
    return new Promise((resolve, reject) => {
      const ws = new WebSocket(url, { headers: { Authorization: `Bearer ${token}` } });
      clients.push(ws);
      const events = [];
      ws.on('message', bytes => {
        const value = JSON.parse(bytes.toString());
        if (value.type === 'ping') ws.send(JSON.stringify({ type: 'pong' }));
        else events.push(value);
      });
      ws.on('open', () => resolve({ ws, events, send: value => ws.send(JSON.stringify(value)) }));
      ws.on('error', reject);
    });
  }
  return { connect, stand };
}

async function until(predicate) {
  const deadline = Date.now() + 1500;
  while (!predicate()) {
    if (Date.now() > deadline) throw new Error('Expected event did not arrive');
    await new Promise(resolve => setTimeout(resolve, 5));
  }
}

test('rejects unauthenticated, duplicate-role and expired connections', async t => {
  const f = await fixture(t);
  await assert.rejects(f.connect('invalid'), /403/);
  await f.connect(helperToken);
  await assert.rejects(f.connect(helperToken), /403/);
});

test('expired session rejects even valid role token', async t => {
  const f = await fixture(t, { expiresAt: Date.now() - 1 });
  await assert.rejects(f.connect(recipientToken), /403/);
});

test('helper alone cannot start voice or share recipient screen', async t => {
  const f = await fixture(t);
  const helper = await f.connect(helperToken);
  const recipient = await f.connect(recipientToken);
  helper.send({ type: 'start' });
  helper.send({ type: 'shareStarted', epoch: 1 });
  recipient.send({ type: 'start' });
  await until(() => recipient.events.some(e => e.type === 'notReady'));
  helper.send({ type: 'ready' });
  await until(() => recipient.events.some(e => e.type === 'helperReady'));
  assert.equal(recipient.events.some(e => e.type === 'started'), false);
  assert.equal(recipient.events.some(e => e.type === 'shareStarted'), false);
  recipient.send({ type: 'start' });
  await until(() => helper.events.some(e => e.type === 'started'));
});

test('helper readiness survives joining recipient later', async t => {
  const f = await fixture(t);
  const helper = await f.connect(helperToken);
  helper.send({ type: 'ready' });
  await until(() => helper.events.some(e => e.type === 'helperReady'));
  const recipient = await f.connect(recipientToken);
  await until(() => recipient.events.some(e => e.type === 'helperReady'));
});

test('offers and share epochs are role-bound; stale stop cannot stop new share', async t => {
  const f = await fixture(t);
  const helper = await f.connect(helperToken);
  const recipient = await f.connect(recipientToken);
  helper.send({ type: 'ready' });
  await until(() => recipient.events.some(e => e.type === 'helperReady'));
  recipient.send({ type: 'start' });
  await until(() => helper.events.some(e => e.type === 'started'));
  helper.send({ type: 'offer', sdp: 'wrong-role' });
  recipient.send({ type: 'offer', sdp: 'offer' });
  await until(() => helper.events.some(e => e.type === 'offer'));
  assert.equal(recipient.events.some(e => e.type === 'offer'), false);
  helper.send({ type: 'answer', sdp: 'answer' });
  await until(() => recipient.events.some(e => e.type === 'answer'));
  recipient.send({ type: 'shareStarted', epoch: 1 });
  recipient.send({ type: 'shareStopped', epoch: 1 });
  recipient.send({ type: 'shareStarted', epoch: 2 });
  recipient.send({ type: 'shareStopped', epoch: 1 });
  await until(() => helper.events.filter(e => e.type === 'shareStarted').length === 2);
  assert.deepEqual(helper.events.filter(e => e.type === 'shareStopped').map(e => e.epoch), [1]);
  const revisions = helper.events.map(e => e.revision);
  assert.ok(revisions.every((r, i) => i === 0 || r > revisions[i - 1]));
});

test('end and abrupt disconnect permanently close the single-use session', async t => {
  const f = await fixture(t);
  const helper = await f.connect(helperToken);
  const recipient = await f.connect(recipientToken);
  recipient.send({ type: 'end' });
  await until(() => helper.events.some(e => e.type === 'ended'));
  assert.equal(f.stand.ended, true);
  await assert.rejects(f.connect(recipientToken), /403/);
});

test('disconnect before conversation also closes session', async t => {
  const f = await fixture(t);
  const helper = await f.connect(helperToken);
  const recipient = await f.connect(recipientToken);
  helper.ws.terminate();
  await until(() => recipient.events.some(e => e.type === 'ended'));
  await assert.rejects(f.connect(helperToken), /403/);
});

test('helper screen proposal is deduplicated and never grants screen access', async t => {
  const f = await fixture(t);
  const helper = await f.connect(helperToken), recipient = await f.connect(recipientToken);
  helper.send({ type: 'ready' });
  await until(() => recipient.events.some(e => e.type === 'helperReady'));
  recipient.send({ type: 'start' });
  await until(() => helper.events.some(e => e.type === 'started'));
  recipient.send({ type: 'offer', sdp: 'offer' });
  await until(() => helper.events.some(e => e.type === 'offer'));
  helper.send({ type: 'answer', sdp: 'answer' });
  await until(() => recipient.events.some(e => e.type === 'answer'));
  helper.send({ type: 'requestShare' });
  helper.send({ type: 'requestShare' });
  await until(() => recipient.events.some(e => e.type === 'shareRequested'));
  assert.equal(recipient.events.filter(e => e.type === 'shareRequested').length, 1);
  assert.equal(helper.events.some(e => e.type === 'shareStarted'), false);
  recipient.send({ type: 'declineShare' });
  await until(() => helper.events.some(e => e.type === 'shareDeclined'));
  assert.equal(helper.events.some(e => e.type === 'shareStarted'), false);
});

test('camera requires helper request and recipient consent; mode switch needs stop and new consent', async t => {
  const events = [];
  const f = await fixture(t, { onShare: type => events.push(type) });
  const helper = await f.connect(helperToken), recipient = await f.connect(recipientToken);
  helper.send({ type: 'ready' });
  await until(() => recipient.events.some(e => e.type === 'helperReady'));
  recipient.send({ type: 'start' });
  await until(() => helper.events.some(e => e.type === 'started'));
  recipient.send({ type: 'offer', sdp: 'offer' });
  await until(() => helper.events.some(e => e.type === 'offer'));
  helper.send({ type: 'answer', sdp: 'answer' });
  await until(() => recipient.events.some(e => e.type === 'answer'));
  recipient.send({ type: 'cameraStarted', epoch: 1 });
  helper.send({ type: 'requestCamera' });
  await until(() => recipient.events.some(e => e.type === 'cameraRequested'));
  assert.equal(helper.events.some(e => e.type === 'cameraStarted'), false);
  recipient.send({ type: 'declineCamera' });
  await until(() => helper.events.some(e => e.type === 'cameraDeclined'));
  recipient.send({ type: 'cameraStarted', epoch: 1 });
  helper.send({ type: 'requestCamera' });
  await until(() => recipient.events.filter(e => e.type === 'cameraRequested').length === 2);
  recipient.send({ type: 'cameraStarted', epoch: 1 });
  await until(() => helper.events.some(e => e.type === 'cameraStarted'));
  recipient.send({ type: 'shareStarted', epoch: 2 });
  recipient.send({ type: 'shareStopped', epoch: 1 });
  await until(() => helper.events.some(e => e.type === 'cameraStopped'));
  assert.equal(helper.events.some(e => e.type === 'shareStarted'), false);
  assert.deepEqual(events, ['cameraConsent', 'cameraStopped']);
});

test('screenVisible reaches recipient only from helper, for the active screen epoch', async t => {
  const f = await fixture(t);
  const helper = await f.connect(helperToken), recipient = await f.connect(recipientToken);
  helper.send({ type: 'ready' });
  await until(() => recipient.events.some(e => e.type === 'helperReady'));
  recipient.send({ type: 'start' });
  await until(() => helper.events.some(e => e.type === 'started'));
  recipient.send({ type: 'offer', sdp: 'offer' });
  await until(() => helper.events.some(e => e.type === 'offer'));
  helper.send({ type: 'answer', sdp: 'answer' });
  await until(() => recipient.events.some(e => e.type === 'answer'));
  helper.send({ type: 'screenVisible', epoch: 1 });
  recipient.send({ type: 'shareStarted', epoch: 1 });
  await until(() => helper.events.some(e => e.type === 'shareStarted'));
  recipient.send({ type: 'screenVisible', epoch: 1 });
  helper.send({ type: 'screenVisible', epoch: 7 });
  helper.send({ type: 'screenVisible', epoch: 1 });
  await until(() => recipient.events.some(e => e.type === 'screenVisible'));
  assert.equal(recipient.events.filter(e => e.type === 'screenVisible').length, 1);
  assert.equal(helper.events.some(e => e.type === 'screenVisible'), false);
});

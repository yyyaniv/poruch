import { timingSafeEqual } from 'node:crypto';
import { WebSocketServer, WebSocket } from 'ws';

const equalToken = (left, right) => {
  const a = Buffer.from(left ?? '');
  const b = Buffer.from(right);
  return a.length === b.length && timingSafeEqual(a, b);
};

export function attachStand(server, { recipientToken, helperToken, expiresAt, now = Date.now, signalPath = '/signal', onEnded = () => {}, onStarted = () => {}, onShare = (_type, _epoch) => {}, onMediaConnected = () => {} }) {
  if (!recipientToken || !helperToken || recipientToken.length < 32 || helperToken.length < 32 || recipientToken === helperToken) {
    throw new Error('Two distinct strong role tokens required');
  }
  const sockets = new Map();
  const connected = new Set();
  const wss = new WebSocketServer({ noServer: true, maxPayload: 128 * 1024 });
  let terminal = false;
  let started = false;
  let helperReady = false;
  let offered = false;
  let answered = false;
  let sharing = false;
  let videoMode = null;
  let shareRequested = false;
  let requestedMode = null;
  let epoch = 0;
  let revision = 0;
  const send = (ws, value) => { if (ws.bufferedAmount > 262144) ws.terminate(); else if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(value)); };
  const broadcast = value => {
    const event = { ...value, revision: ++revision };
    for (const ws of sockets.values()) send(ws, event);
  };
  const finish = () => {
    if (terminal) return;
    terminal = true;
    onEnded();
    broadcast({ type: 'ended' });
    for (const ws of sockets.values()) ws.close(1000, 'Session ended');
  };
  const handleUpgrade = (request, socket, head) => {
    const token = request.headers.authorization?.replace(/^Bearer /, '');
    const role = equalToken(token, recipientToken) ? 'recipient' : equalToken(token, helperToken) ? 'helper' : null;
    if (request.url !== signalPath || !role || terminal || now() >= expiresAt || sockets.has(role)) {
      socket.end('HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n');
      return;
    }
    wss.handleUpgrade(request, socket, head, ws => {
      sockets.set(role, ws);
      wss.emit('connection', ws, role);
    });
  };
  server?.on('upgrade', handleUpgrade);
  wss.on('connection', (ws, role) => {
    let count = 0;
    let windowStart = now();
    let lastAck = now();
    send(ws, { type: 'joined', revision: ++revision });
    if (sockets.size === 2) broadcast({ type: 'peerJoined' });
    if (helperReady) broadcast({ type: 'helperReady' });
    ws.on('message', (data, binary) => {
      if (terminal) return;
      if (now() >= expiresAt) { finish(); return; }
      if (now() - windowStart > 1000) { count = 0; windowStart = now(); }
      if (++count > 200 || binary) { finish(); return; }
      let value;
      try { value = JSON.parse(data.toString()); } catch { finish(); return; }
      if (!value || typeof value !== 'object' || Array.isArray(value)) { finish(); return; }
      const peer = sockets.get(role === 'recipient' ? 'helper' : 'recipient');
      const forward = event => { if (peer) send(peer, { ...event, revision: ++revision }); };
      switch (value.type) {
        case 'pong': lastAck = now(); break;
        case 'ready':
          if (role !== 'helper' || started) break;
          helperReady = true;
          broadcast({ type: 'helperReady' });
          break;
        case 'start':
          if (role !== 'recipient' || started) break;
          if (!helperReady || sockets.size !== 2) { send(ws, { type: 'notReady' }); break; }
          started = true;
          onStarted();
          broadcast({ type: 'started' });
          break;
        case 'connected':
          if (!started) break;
          connected.add(role);
          if (connected.size === 2) onMediaConnected();
          break;
        case 'offer':
          if (role !== 'recipient' || !started || offered || typeof value.sdp !== 'string') break;
          offered = true;
          forward({ type: 'offer', sdp: value.sdp });
          break;
        case 'answer':
          if (role !== 'helper' || !offered || answered || typeof value.sdp !== 'string') break;
          answered = true;
          forward({ type: 'answer', sdp: value.sdp });
          break;
        case 'candidate':
          if (!started || typeof value.candidate !== 'string' || !Number.isInteger(value.sdpMLineIndex)
              || value.sdpMLineIndex < 0 || value.sdpMLineIndex > 20
              || !(value.sdpMid == null || typeof value.sdpMid === 'string')) break;
          forward({ type: 'candidate', candidate: value.candidate, sdpMid: value.sdpMid,
            sdpMLineIndex: value.sdpMLineIndex });
          break;
        case 'requestShare':
          if (role !== 'helper' || !started || !answered || sharing || shareRequested) break;
          shareRequested = true;
          requestedMode = 'screen';
          broadcast({ type: 'shareRequested' });
          break;
        case 'requestCamera':
          if (role !== 'helper' || !started || !answered || sharing || shareRequested) break;
          shareRequested = true;
          requestedMode = 'camera';
          broadcast({ type: 'cameraRequested' });
          break;
        case 'declineShare':
          if (role !== 'recipient' || !shareRequested || requestedMode !== 'screen') break;
          shareRequested = false;
          requestedMode = null;
          broadcast({ type: 'shareDeclined' });
          break;
        case 'declineCamera':
          if (role !== 'recipient' || !shareRequested || requestedMode !== 'camera') break;
          shareRequested = false;
          requestedMode = null;
          broadcast({ type: 'cameraDeclined' });
          break;
        case 'shareStarted':
          if (role !== 'recipient' || !started || !answered || sharing || !Number.isSafeInteger(value.epoch) || value.epoch <= epoch) break;
          epoch = value.epoch;
          sharing = true;
          videoMode = 'screen';
          shareRequested = false;
          requestedMode = null;
          onShare('screenConsent', epoch);
          broadcast({ type: 'shareStarted', epoch });
          break;
        case 'cameraStarted':
          if (role !== 'recipient' || !started || !answered || sharing || requestedMode !== 'camera' || !Number.isSafeInteger(value.epoch) || value.epoch <= epoch) break;
          epoch = value.epoch;
          sharing = true;
          videoMode = 'camera';
          shareRequested = false;
          requestedMode = null;
          onShare('cameraConsent', epoch);
          broadcast({ type: 'cameraStarted', epoch });
          break;
        case 'screenVisible':
          if (role === 'helper' && sharing && videoMode === 'screen' && value.epoch === epoch) {
            forward({ type: 'screenVisible', epoch });
          }
          break;
        case 'shareStopped':
          if (role !== 'recipient' || !sharing || value.epoch !== epoch) break;
          sharing = false;
          onShare(videoMode === 'camera' ? 'cameraStopped' : 'screenStopped', epoch);
          broadcast({ type: videoMode === 'camera' ? 'cameraStopped' : 'shareStopped', epoch });
          videoMode = null;
          break;
        case 'end': finish(); break;
        default: break;
      }
    });
    const heartbeat = setInterval(() => {
      if (now() >= expiresAt || now() - lastAck > 5000) { finish(); return; }
      send(ws, { type: 'ping' });
    }, 1000);
    ws.on('close', () => { clearInterval(heartbeat); finish(); });
    ws.on('error', () => finish());
  });
  return { handleUpgrade, close: () => { finish(); wss.close(); }, get ended() { return terminal; } };
}

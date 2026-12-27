/**
 * Nunu Snowball Survival - Lightweight WebSocket Relay Server (Node.js)
 * Deployable on Render, Fly.io, Cloudtype, Railway, or local PC.
 * Cloud platforms automatically terminate TLS on port 443 (wss://) and forward to process.env.PORT.
 */

const http = require("http");
const { WebSocketServer, WebSocket } = require("ws");

const PORT = parseInt(process.env.PORT || "3000", 10);
const MAX_ROOMS = 200;
const HEARTBEAT_MS = 25000;

/** @type {Map<string, Room>} */
const rooms = new Map();

function sanitizeName(name) {
  const s = String(name || "플레이어").trim().slice(0, 16);
  return s.length > 0 ? s : "플레이어";
}

function clampMaxPlayers(n) {
  const allowed = [8, 16, 24, 30];
  const val = parseInt(n, 10) || 8;
  for (const a of allowed) {
    if (val <= a) return a;
  }
  return 30;
}

function sendJson(ws, obj) {
  if (ws && ws.readyState === WebSocket.OPEN) {
    ws.send(JSON.stringify(obj));
  }
}

class Room {
  constructor(code, hostWs, hostPeerId, hostName, maxPlayers, fillBots, hostSpectator) {
    this.code = code;
    this.hostPeerId = hostPeerId;
    this.maxPlayers = clampMaxPlayers(maxPlayers);
    this.fillBots = Boolean(fillBots);
    this.hostSpectator = Boolean(hostSpectator);
    this.inGame = false;
    this.nextPeerNum = 2;
    this.createdAt = Date.now();
    /** @type {Map<string, { ws: WebSocket, id: string, name: string, isHost: boolean }>} */
    this.peers = new Map();
    this.peers.set(hostPeerId, {
      ws: hostWs,
      id: hostPeerId,
      name: sanitizeName(hostName),
      isHost: true,
    });
  }

  getHost() {
    return this.peers.get(this.hostPeerId) || null;
  }

  getLobbyPayload() {
    const players = [];
    for (const p of this.peers.values()) {
      players.push({ id: p.id, name: p.name, host: p.isHost });
    }
    return {
      room: this.code,
      host_id: this.hostPeerId,
      max_players: this.maxPlayers,
      fill_bots: this.fillBots,
      host_spectator: this.hostSpectator,
      in_game: this.inGame,
      players,
    };
  }

  broadcast(obj, excludePeerId = null) {
    const payload = JSON.stringify(obj);
    for (const p of this.peers.values()) {
      if (p.id === excludePeerId) continue;
      if (p.ws.readyState === WebSocket.OPEN) {
        p.ws.send(payload);
      }
    }
  }

  broadcastRaw(rawString, excludePeerId = null) {
    for (const p of this.peers.values()) {
      if (p.id === excludePeerId) continue;
      if (p.ws.readyState === WebSocket.OPEN) {
        p.ws.send(rawString);
      }
    }
  }
}

const server = http.createServer((req, res) => {
  res.setHeader("Access-Control-Allow-Origin", "*");
  res.setHeader("Access-Control-Allow-Methods", "GET, OPTIONS");
  res.setHeader("Access-Control-Allow-Headers", "Content-Type");

  if (req.method === "OPTIONS") {
    res.writeHead(204);
    res.end();
    return;
  }

  if (req.url && req.url.startsWith("/health")) {
    let totalPlayers = 0;
    for (const r of rooms.values()) totalPlayers += r.peers.size;
    res.writeHead(200, { "Content-Type": "application/json" });
    res.end(
      JSON.stringify({
        ok: true,
        service: "nunu-node-relay",
        rooms: rooms.size,
        players: totalPlayers,
        ts: Date.now(),
      })
    );
    return;
  }

  res.writeHead(200, { "Content-Type": "text/plain; charset=utf-8" });
  res.end("Nunu Snowball Survival WebSocket Relay Server is running.\n");
});

const wss = new WebSocketServer({ server, maxPayload: 64 * 1024 });

wss.on("connection", (ws) => {
  ws.isAlive = true;
  ws.roomCode = null;
  ws.peerId = null;

  ws.on("pong", () => {
    ws.isAlive = true;
  });

  ws.on("message", (data, isBinary) => {
    if (isBinary) return;
    const raw = data.toString();
    let msg;
    try {
      msg = JSON.parse(raw);
    } catch {
      return;
    }

    const type = msg.t;

    if (type === "ping") {
      sendJson(ws, { t: "pong", ts: msg.ts || 0 });
      return;
    }

    // Fast path: Host state snapshot relay to all guests
    if (type === "st") {
      const room = ws.roomCode ? rooms.get(ws.roomCode) : null;
      if (!room || room.hostPeerId !== ws.peerId) return;
      room.broadcastRaw(raw, ws.peerId);
      return;
    }

    // Fast path: Guest input relay to host only
    if (type === "in") {
      const room = ws.roomCode ? rooms.get(ws.roomCode) : null;
      if (!room || !ws.peerId) return;
      const host = room.getHost();
      if (host && host.ws.readyState === WebSocket.OPEN) {
        msg.p = ws.peerId;
        host.ws.send(JSON.stringify(msg));
      }
      return;
    }

    // Discrete game event from host -> all guests
    if (type === "ev") {
      const room = ws.roomCode ? rooms.get(ws.roomCode) : null;
      if (!room || room.hostPeerId !== ws.peerId) return;
      if (msg.ev === "back_to_lobby") {
        room.inGame = false;
      }
      room.broadcastRaw(raw, ws.peerId);
      return;
    }

    if (type === "create") {
      if (rooms.size >= MAX_ROOMS) {
        sendJson(ws, { t: "error", msg: "서버 방이 가득 찼습니다. 다른 서버를 이용해 주세요." });
        return;
      }
      const code = String(msg.room || "").trim().toUpperCase().slice(0, 8);
      if (!code) {
        sendJson(ws, { t: "error", msg: "잘못된 방 코드입니다." });
        return;
      }
      if (rooms.has(code)) {
        sendJson(ws, { t: "error", code: "ROOM_EXISTS", msg: "이미 사용 중인 방 코드입니다." });
        return;
      }
      const peerId = "p1";
      const room = new Room(
        code,
        ws,
        peerId,
        msg.name,
        msg.max_players,
        msg.fill_bots !== false,
        Boolean(msg.host_spectator)
      );
      rooms.set(code, room);
      ws.roomCode = code;
      ws.peerId = peerId;
      sendJson(ws, {
        t: "room_created",
        room: code,
        peer_id: peerId,
        lobby: room.getLobbyPayload(),
      });
      return;
    }

    if (type === "join") {
      const code = String(msg.room || "").trim().toUpperCase().slice(0, 8);
      const room = rooms.get(code);
      if (!room) {
        sendJson(ws, { t: "error", msg: "방을 찾을 수 없습니다. 방 코드를 확인하세요." });
        return;
      }
      if (room.inGame) {
        sendJson(ws, { t: "error", msg: "이미 게임이 진행 중인 방입니다." });
        return;
      }
      const effectiveCap = room.hostSpectator ? room.maxPlayers + 1 : room.maxPlayers;
      if (room.peers.size >= effectiveCap) {
        sendJson(ws, { t: "error", msg: "방 인원이 가득 찼습니다." });
        return;
      }
      const peerId = `p${room.nextPeerNum++}`;
      room.peers.set(peerId, {
        ws,
        id: peerId,
        name: sanitizeName(msg.name),
        isHost: false,
      });
      ws.roomCode = code;
      ws.peerId = peerId;

      const lobby = room.getLobbyPayload();
      sendJson(ws, { t: "room_joined", room: code, peer_id: peerId, lobby });
      room.broadcast({ t: "lobby", lobby }, peerId);
      return;
    }

    if (type === "settings") {
      const room = ws.roomCode ? rooms.get(ws.roomCode) : null;
      if (!room || room.hostPeerId !== ws.peerId || room.inGame) return;
      if (msg.max_players !== undefined) room.maxPlayers = clampMaxPlayers(msg.max_players);
      if (msg.fill_bots !== undefined) room.fillBots = Boolean(msg.fill_bots);
      if (msg.host_spectator !== undefined) room.hostSpectator = Boolean(msg.host_spectator);
      room.broadcast({ t: "lobby", lobby: room.getLobbyPayload() });
      return;
    }

    if (type === "start") {
      const room = ws.roomCode ? rooms.get(ws.roomCode) : null;
      if (!room || room.hostPeerId !== ws.peerId) return;
      room.inGame = true;
      room.broadcastRaw(raw, ws.peerId);
      return;
    }
  });

  ws.on("close", () => {
    if (!ws.roomCode || !ws.peerId) return;
    const room = rooms.get(ws.roomCode);
    if (!room) return;

    const wasHost = room.hostPeerId === ws.peerId;
    room.peers.delete(ws.peerId);

    if (wasHost || room.peers.size === 0) {
      room.broadcast({ t: "host_left", msg: "방장이 나가서 방이 종료되었습니다." });
      rooms.delete(ws.roomCode);
    } else {
      const host = room.getHost();
      if (host) {
        sendJson(host.ws, { t: "peer_left", peer_id: ws.peerId });
      }
      room.broadcast({ t: "lobby", lobby: room.getLobbyPayload() });
    }
  });
});

const interval = setInterval(() => {
  for (const ws of wss.clients) {
    if (ws.isAlive === false) {
      ws.terminate();
      continue;
    }
    ws.isAlive = false;
    ws.ping();
  }
}, HEARTBEAT_MS);

wss.on("close", () => clearInterval(interval));

server.listen(PORT, "0.0.0.0", () => {
  console.log(`[nunu-node-relay] Listening on 0.0.0.0:${PORT}`);
});

/**
 * Nunu Snowball Survival - Cloudflare Workers + Durable Objects Relay Server
 * Always served over standard HTTPS/WSS port 443 with global edge routing & zero cold start.
 */

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type",
};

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

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    if (url.pathname === "/health") {
      return new Response(
        JSON.stringify({
          ok: true,
          service: "nunu-cloudflare-relay",
          ts: Date.now(),
        }),
        { status: 200, headers: { "Content-Type": "application/json", ...CORS_HEADERS } }
      );
    }

    if (request.headers.get("Upgrade") === "websocket") {
      const roomCode = (url.searchParams.get("room") || "GLOBAL").trim().toUpperCase().slice(0, 8);
      const id = env.ROOMS.idFromName(roomCode);
      const stub = env.ROOMS.get(id);
      return stub.fetch(request);
    }

    return new Response("Nunu Snowball Survival Cloudflare Relay is running.\n", {
      status: 200,
      headers: { "Content-Type": "text/plain; charset=utf-8", ...CORS_HEADERS },
    });
  },
};

export class GameRoom {
  constructor(state, env) {
    this.state = state;
    this.env = env;
    this.code = "";
    this.hostPeerId = null;
    this.maxPlayers = 8;
    this.fillBots = true;
    this.hostSpectator = false;
    this.inGame = false;
    this.nextPeerNum = 2;
    /** @type {Map<string, { ws: WebSocket, id: string, name: string, isHost: boolean }>} */
    this.peers = new Map();
  }

  async fetch(request) {
    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);
    server.accept();

    const meta = { peerId: null };

    server.addEventListener("message", (event) => {
      if (typeof event.data !== "string") return;
      this._handleMessage(server, meta, event.data);
    });

    server.addEventListener("close", () => {
      this._handleClose(meta.peerId);
    });

    server.addEventListener("error", () => {
      this._handleClose(meta.peerId);
    });

    return new Response(null, { status: 101, webSocket: client });
  }

  _send(ws, obj) {
    try {
      ws.send(JSON.stringify(obj));
    } catch {}
  }

  _broadcast(obj, excludePeerId = null) {
    this._broadcastRaw(JSON.stringify(obj), excludePeerId);
  }

  _broadcastRaw(raw, excludePeerId = null) {
    for (const p of this.peers.values()) {
      if (p.id === excludePeerId) continue;
      try {
        p.ws.send(raw);
      } catch {}
    }
  }

  _getLobbyPayload() {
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

  _handleMessage(ws, meta, raw) {
    let msg;
    try {
      msg = JSON.parse(raw);
    } catch {
      return;
    }

    const type = msg.t;

    if (type === "ping") {
      this._send(ws, { t: "pong", ts: msg.ts || 0 });
      return;
    }

    if (type === "st") {
      if (!meta.peerId || meta.peerId !== this.hostPeerId) return;
      this._broadcastRaw(raw, meta.peerId);
      return;
    }

    if (type === "in") {
      if (!meta.peerId || !this.hostPeerId) return;
      const host = this.peers.get(this.hostPeerId);
      if (host) {
        msg.p = meta.peerId;
        this._send(host.ws, msg);
      }
      return;
    }

    if (type === "ev") {
      if (!meta.peerId || meta.peerId !== this.hostPeerId) return;
      if (msg.ev === "back_to_lobby") {
        this.inGame = false;
      }
      this._broadcastRaw(raw, meta.peerId);
      return;
    }

    if (type === "create") {
      if (this.peers.size > 0 && this.hostPeerId) {
        this._send(ws, { t: "error", code: "ROOM_EXISTS", msg: "이미 사용 중인 방 코드입니다." });
        return;
      }
      this.code = String(msg.room || "").trim().toUpperCase().slice(0, 8);
      this.hostPeerId = "p1";
      this.maxPlayers = clampMaxPlayers(msg.max_players);
      this.fillBots = msg.fill_bots !== false;
      this.hostSpectator = Boolean(msg.host_spectator);
      this.inGame = false;
      this.nextPeerNum = 2;
      this.peers.clear();

      meta.peerId = "p1";
      this.peers.set("p1", {
        ws,
        id: "p1",
        name: sanitizeName(msg.name),
        isHost: true,
      });

      this._send(ws, {
        t: "room_created",
        room: this.code,
        peer_id: "p1",
        lobby: this._getLobbyPayload(),
      });
      return;
    }

    if (type === "join") {
      if (!this.hostPeerId || this.peers.size === 0) {
        this._send(ws, { t: "error", msg: "방을 찾을 수 없습니다. 방 코드를 확인하세요." });
        return;
      }
      if (this.inGame) {
        this._send(ws, { t: "error", msg: "이미 게임이 진행 중인 방입니다." });
        return;
      }
      const effectiveCap = this.hostSpectator ? this.maxPlayers + 1 : this.maxPlayers;
      if (this.peers.size >= effectiveCap) {
        this._send(ws, { t: "error", msg: "방 인원이 가득 찼습니다." });
        return;
      }
      const peerId = `p${this.nextPeerNum++}`;
      meta.peerId = peerId;
      this.peers.set(peerId, {
        ws,
        id: peerId,
        name: sanitizeName(msg.name),
        isHost: false,
      });

      const lobby = this._getLobbyPayload();
      this._send(ws, { t: "room_joined", room: this.code, peer_id: peerId, lobby });
      this._broadcast({ t: "lobby", lobby }, peerId);
      return;
    }

    if (type === "settings") {
      if (meta.peerId !== this.hostPeerId || this.inGame) return;
      if (msg.max_players !== undefined) this.maxPlayers = clampMaxPlayers(msg.max_players);
      if (msg.fill_bots !== undefined) this.fillBots = Boolean(msg.fill_bots);
      if (msg.host_spectator !== undefined) this.hostSpectator = Boolean(msg.host_spectator);
      this._broadcast({ t: "lobby", lobby: this._getLobbyPayload() });
      return;
    }

    if (type === "start") {
      if (meta.peerId !== this.hostPeerId) return;
      this.inGame = true;
      this._broadcastRaw(raw, meta.peerId);
      return;
    }
  }

  _handleClose(peerId) {
    if (!peerId || !this.peers.has(peerId)) return;
    const wasHost = peerId === this.hostPeerId;
    this.peers.delete(peerId);

    if (wasHost || this.peers.size === 0) {
      this._broadcast({ t: "host_left", msg: "방장이 나가서 방이 종료되었습니다." });
      this.peers.clear();
      this.hostPeerId = null;
      this.inGame = false;
    } else {
      const host = this.peers.get(this.hostPeerId);
      if (host) {
        this._send(host.ws, { t: "peer_left", peer_id: peerId });
      }
      this._broadcast({ t: "lobby", lobby: this._getLobbyPayload() });
    }
  }
}

extends Node

# =============================================================================
# NetworkManager (Autoload) - Hybrid 3-Tier Firewall-Safe Failover
# - Server 1 (Primary · Port 443): Live Cloudflare Workers WSS Relay (wss://nunu-relay.kcd6488.workers.dev/ws)
# - Server 2 (Backup A · 8084):    Public EMQX MQTT-over-WSS
# - Server 3 (Backup B · 8884):    Public HiveMQ MQTT-over-WSS
# - Automatic failover + Room code prefix routing ("1-4829", "2-4829", "3-4829")
# =============================================================================

signal status_changed(status_text: String, is_error: bool)
signal room_created(full_code: String, lobby: Dictionary)
signal room_joined(full_code: String, lobby: Dictionary)
signal lobby_updated(lobby: Dictionary)
signal match_started(payload: Dictionary)
signal snapshot_received(payload: Dictionary)
signal input_received(peer_id: String, move_dir: Vector2, aim_dir: Vector2, charge_held: bool)
signal event_received(payload: Dictionary)
signal peer_left(peer_id: String)
signal room_closed(reason: String)
signal ping_updated(ms: int)

const MQTT_SCRIPT := preload("res://scripts/mqtt_ws_client.gd")
const CONFIG_PATH: String = "user://nunu_hybrid_servers.json"
const TOPIC_PREFIX: String = "nunu_snow_v1/r/"
const CONNECT_TIMEOUT_SEC: float = 3.5
const HEARTBEAT_INTERVAL_SEC: float = 3.0
const PEER_STALE_SEC: float = 12.0

const DEFAULT_SERVERS := [
	{"id": 1, "type": "relay", "label": "서버 1 (Cloudflare 443)", "url": "wss://nunu-relay.kcd6488.workers.dev/ws"},
	{"id": 2, "type": "mqtt",  "label": "서버 2 (EMQX 8084 백업)", "url": "wss://broker.emqx.io:8084/mqtt"},
	{"id": 3, "type": "mqtt",  "label": "서버 3 (HiveMQ 8884 비상)", "url": "wss://broker.hivemq.com:8884/mqtt"},
]

var servers: Array[Dictionary] = []
var custom_server_url: String = ""

# Active transport ("relay" or "mqtt")
var active_mode: String = "relay"
var ws: WebSocketPeer = null
var mqtt: RefCounted = null

var active_server_idx: int = -1 # 0..2 for servers[], 99 for custom URL
var active_server_label: String = ""
var is_connected_to_server: bool = false
var is_in_room: bool = false
var is_host: bool = false
var my_peer_id: String = ""
var my_name: String = "플레이어"
var raw_room_code: String = ""
var full_room_code: String = ""
var current_lobby: Dictionary = {}
var ping_ms: int = -1

# Host-side room state (used in MQTT mode & for create payload)
var _host_players: Dictionary = {}
var _host_max_players: int = 8
var _host_fill_bots: bool = true
var _host_spectator: bool = false
var _host_in_game: bool = false

# Connection / Failover state
var _pending_action: String = "" # "create" or "join"
var _pending_relay_payload: Dictionary = {}
var _sent_relay_pending: bool = false
var _create_retry_count: int = 0
var _failover_queue: Array[int] = []
var _connect_timer: float = 0.0
var _join_retry_timer: float = 0.0
var _join_wait_total: float = 0.0
var _heartbeat_timer: float = 0.0
var _initial_url_room_code: String = ""


func _ready() -> void:
	my_peer_id = "p_%d_%d" % [randi_range(100000, 999999), Time.get_ticks_msec() % 10000]
	mqtt = MQTT_SCRIPT.new()
	mqtt.mqtt_connected.connect(_on_mqtt_connected)
	mqtt.mqtt_subscribed.connect(_on_mqtt_subscribed)
	mqtt.mqtt_disconnected.connect(_on_mqtt_disconnected)
	mqtt.mqtt_message.connect(_on_mqtt_message)

	_load_server_config()
	_apply_web_query_params()


func _load_server_config() -> void:
	servers.clear()
	for s in DEFAULT_SERVERS:
		servers.append(s.duplicate())

	if FileAccess.file_exists(CONFIG_PATH):
		var f := FileAccess.open(CONFIG_PATH, FileAccess.READ)
		if f:
			var parsed = JSON.parse_string(f.get_as_text())
			if parsed is Dictionary:
				var saved_list = parsed.get("servers", [])
				if saved_list is Array:
					for i in range(mini(saved_list.size(), servers.size())):
						if saved_list[i] is Dictionary and saved_list[i].has("url"):
							var u := String(saved_list[i]["url"]).strip_edges()
							if not u.is_empty():
								servers[i]["url"] = u
								servers[i]["type"] = _detect_server_type(u)
				if parsed.has("custom_url"):
					custom_server_url = String(parsed["custom_url"]).strip_edges()


func save_server_config() -> void:
	var f := FileAccess.open(CONFIG_PATH, FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify({"servers": servers, "custom_url": custom_server_url}, "\t"))


func set_server_url(idx: int, new_url: String) -> void:
	if idx >= 0 and idx < servers.size():
		var u := new_url.strip_edges()
		servers[idx]["url"] = u
		servers[idx]["type"] = _detect_server_type(u)
		save_server_config()


func set_custom_server_url(new_url: String) -> void:
	custom_server_url = new_url.strip_edges()
	save_server_config()


static func _detect_server_type(url: String) -> String:
	var lower := url.to_lower()
	if lower.contains("/mqtt") or lower.contains(":8084") or lower.contains(":8884") or lower.contains(":8081") or lower.contains("emqx") or lower.contains("hivemq") or lower.contains("mosquitto"):
		return "mqtt"
	return "relay"


func _apply_web_query_params() -> void:
	if not OS.has_feature("web"):
		return
	var search_str: Variant = JavaScriptBridge.eval("window.location.search || ''")
	if not (search_str is String) or search_str.is_empty():
		return
	var query := String(search_str).trim_prefix("?")
	for part in query.split("&"):
		var kv := part.split("=", true, 1)
		if kv.size() != 2:
			continue
		var k := kv[0].uri_decode().to_lower()
		var v := kv[1].uri_decode().strip_edges()
		if v.is_empty():
			continue
		if k == "s1" and servers.size() >= 1:
			servers[0]["url"] = v
			servers[0]["type"] = _detect_server_type(v)
		elif k == "s2" and servers.size() >= 2:
			servers[1]["url"] = v
			servers[1]["type"] = _detect_server_type(v)
		elif k == "s3" and servers.size() >= 3:
			servers[2]["url"] = v
			servers[2]["type"] = _detect_server_type(v)
		elif k == "server" or k == "custom":
			custom_server_url = v
		elif k == "room":
			_initial_url_room_code = v.to_upper()


func get_initial_url_room_code() -> String:
	return _initial_url_room_code


func _topic_to_host() -> String:
	return "%s%s/h" % [TOPIC_PREFIX, raw_room_code]


func _topic_to_all() -> String:
	return "%s%s/a" % [TOPIC_PREFIX, raw_room_code]


func _generate_room_code() -> String:
	return "%04d" % randi_range(1000, 9999)


func _build_relay_ws_url(base_url: String, room_code: String) -> String:
	var u := base_url.strip_edges()
	if u.is_empty():
		return ""
	if not (u.begins_with("ws://") or u.begins_with("wss://")):
		if u.begins_with("https://"):
			u = "wss://" + u.substr(8)
		elif u.begins_with("http://"):
			u = "ws://" + u.substr(7)
		else:
			u = "wss://" + u
	var sep := "&" if u.contains("?") else "?"
	return "%s%sroom=%s" % [u, sep, room_code]


func create_room(player_name: String, max_players: int, fill_bots: bool, host_spectator: bool, preferred_idx: int = -1) -> void:
	leave_room(false)
	my_name = player_name.strip_edges()
	if my_name.is_empty():
		my_name = "방장"

	raw_room_code = _generate_room_code()
	_host_max_players = max_players
	_host_fill_bots = fill_bots
	_host_spectator = host_spectator
	_host_in_game = false
	_host_players.clear()
	_create_retry_count = 0
	_pending_action = "create"
	_pending_relay_payload = {
		"t": "create",
		"room": raw_room_code,
		"name": my_name,
		"max_players": max_players,
		"fill_bots": fill_bots,
		"host_spectator": host_spectator,
	}

	_failover_queue.clear()
	if preferred_idx == 99 and not custom_server_url.is_empty():
		_failover_queue.append(99)
	elif preferred_idx >= 0 and preferred_idx < servers.size():
		_failover_queue.append(preferred_idx)
		for i in range(servers.size()):
			if i != preferred_idx:
				_failover_queue.append(i)
	else:
		for i in range(servers.size()):
			_failover_queue.append(i)
		if not custom_server_url.is_empty():
			_failover_queue.append(99)

	_try_next_server()


func join_room(input_code: String, player_name: String, preferred_idx: int = -1) -> void:
	leave_room(false)
	my_name = player_name.strip_edges()
	if my_name.is_empty():
		my_name = "플레이어"

	var cleaned := input_code.strip_edges().to_upper()
	if cleaned.is_empty():
		status_changed.emit("방 코드를 입력해 주세요.", true)
		return

	var target_idx := preferred_idx
	var room_part := cleaned
	if cleaned.contains("-"):
		var parts := cleaned.split("-", true, 1)
		if parts.size() == 2:
			room_part = parts[1]

	raw_room_code = room_part
	_pending_action = "join"
	_pending_relay_payload = {
		"t": "join",
		"room": raw_room_code,
		"name": my_name,
	}
	_join_retry_timer = 0.0
	_join_wait_total = 0.0

	_failover_queue.clear()
	if target_idx == 99 and not custom_server_url.is_empty():
		_failover_queue.append(99)
	elif target_idx >= 0 and target_idx < servers.size():
		_failover_queue.append(target_idx)
	else:
		for i in range(servers.size()):
			_failover_queue.append(i)
		if not custom_server_url.is_empty():
			_failover_queue.append(99)

	_try_next_server()


func _close_transports() -> void:
	if ws != null:
		ws.close()
		ws = null
	if mqtt != null:
		mqtt.close()


func _try_next_server() -> void:
	_close_transports()
	if _failover_queue.is_empty():
		is_connected_to_server = false
		_pending_action = ""
		status_changed.emit("모든 서버 연결에 실패했습니다. 네트워크 상태를 확인해 주세요.", true)
		return

	var idx: int = _failover_queue.pop_front()
	active_server_idx = idx
	var url := ""
	if idx == 99:
		url = custom_server_url
		active_mode = _detect_server_type(url)
		active_server_label = "직접 입력 서버"
	else:
		url = servers[idx]["url"]
		active_mode = String(servers[idx].get("type", _detect_server_type(url)))
		active_server_label = servers[idx]["label"]

	if url.is_empty():
		_try_next_server()
		return

	status_changed.emit("%s 연결 시도 중..." % active_server_label, false)
	_connect_timer = CONNECT_TIMEOUT_SEC

	if active_mode == "relay":
		var full_url := _build_relay_ws_url(url, raw_room_code)
		ws = WebSocketPeer.new()
		ws.inbound_buffer_size = 262144
		ws.outbound_buffer_size = 262144
		_sent_relay_pending = false
		var err := ws.connect_to_url(full_url)
		if err != OK:
			ws = null
			_try_next_server()
	else:
		var err: Error = mqtt.connect_broker(url)
		if err != OK:
			_try_next_server()


func _process(delta: float) -> void:
	if active_mode == "relay":
		_process_relay(delta)
	else:
		_process_mqtt(delta)


# =============================================================================
# Transport 1: Cloudflare / Node.js 443 WebSocket Relay
# =============================================================================

func _process_relay(delta: float) -> void:
	if ws == null:
		return
	ws.poll()
	var state := ws.get_ready_state()

	if state == WebSocketPeer.STATE_CONNECTING:
		_connect_timer -= delta
		if _connect_timer <= 0.0:
			ws.close()
			ws = null
			if not _pending_action.is_empty():
				status_changed.emit("%s 응답 없음 - 다음 백업 서버로 전환..." % active_server_label, false)
				_try_next_server()
		return

	if state == WebSocketPeer.STATE_OPEN:
		is_connected_to_server = true
		if not _sent_relay_pending and not _pending_action.is_empty():
			_sent_relay_pending = true
			_send_relay_json(_pending_relay_payload)

		while ws.get_available_packet_count() > 0:
			var pkt := ws.get_packet()
			if ws.was_string_packet():
				_handle_relay_message(pkt.get_string_from_utf8())

		_heartbeat_timer += delta
		if _heartbeat_timer >= HEARTBEAT_INTERVAL_SEC:
			_heartbeat_timer = 0.0
			_send_relay_json({"t": "ping", "ts": Time.get_ticks_msec()})
		return

	if state == WebSocketPeer.STATE_CLOSED:
		var was_in_room := is_in_room
		var had_pending := not _pending_action.is_empty() and not _sent_relay_pending
		ws = null
		is_connected_to_server = false
		if had_pending:
			status_changed.emit("%s 연결 실패 - 다음 서버로 자동 우회..." % active_server_label, false)
			_try_next_server()
		elif was_in_room:
			is_in_room = false
			is_host = false
			current_lobby.clear()
			room_closed.emit("서버와의 연결이 끊어졌습니다.")


func _handle_relay_message(raw: String) -> void:
	var parsed = JSON.parse_string(raw)
	if not (parsed is Dictionary):
		return
	var msg: Dictionary = parsed
	var t: String = String(msg.get("t", ""))

	match t:
		"pong":
			var ts := int(msg.get("ts", 0))
			if ts > 0:
				ping_ms = maxi(1, Time.get_ticks_msec() - ts)
				ping_updated.emit(ping_ms)

		"room_created":
			_pending_action = ""
			is_in_room = true
			is_host = true
			my_peer_id = String(msg.get("peer_id", "p1"))
			raw_room_code = String(msg.get("room", raw_room_code))
			full_room_code = _format_full_code(raw_room_code)
			current_lobby = msg.get("lobby", {})
			status_changed.emit("%s 연결 성공! 방 코드: %s" % [active_server_label, full_room_code], false)
			room_created.emit(full_room_code, current_lobby)

		"room_joined":
			_pending_action = ""
			is_in_room = true
			is_host = false
			my_peer_id = String(msg.get("peer_id", ""))
			raw_room_code = String(msg.get("room", raw_room_code))
			full_room_code = _format_full_code(raw_room_code)
			current_lobby = msg.get("lobby", {})
			status_changed.emit("%s 방 입장 완료 (%s)" % [active_server_label, full_room_code], false)
			room_joined.emit(full_room_code, current_lobby)

		"lobby":
			current_lobby = msg.get("lobby", {})
			lobby_updated.emit(current_lobby)

		"start":
			match_started.emit(msg)

		"st":
			snapshot_received.emit(msg)

		"in":
			var pid := String(msg.get("p", ""))
			var mv := Vector2(float(msg.get("mx", 0.0)), float(msg.get("my", 0.0)))
			var av := Vector2(float(msg.get("ax", 0.0)), float(msg.get("ay", 0.0)))
			var ch := int(msg.get("c", 0)) != 0
			input_received.emit(pid, mv, av, ch)

		"ev":
			event_received.emit(msg)

		"peer_left":
			peer_left.emit(String(msg.get("peer_id", "")))

		"host_left":
			var reason := String(msg.get("msg", "방장이 나가서 방이 종료되었습니다."))
			leave_room(false)
			room_closed.emit(reason)

		"error":
			var err_code := String(msg.get("code", ""))
			var err_msg := String(msg.get("msg", "오류가 발생했습니다."))
			if err_code == "ROOM_EXISTS" and _pending_action == "create" and _create_retry_count < 3:
				_create_retry_count += 1
				var new_code := _generate_room_code()
				raw_room_code = new_code
				_pending_relay_payload["room"] = new_code
				_failover_queue.push_front(active_server_idx)
				_try_next_server()
				return
			# If joining by 4-digit code and room isn't on this server, auto-check backup servers
			if _pending_action == "join" and not _failover_queue.is_empty() and err_msg.contains("찾을 수 없습니다"):
				status_changed.emit("%s에 방 없음 - 백업 서버 검색 중..." % active_server_label, false)
				_try_next_server()
				return
			_pending_action = ""
			status_changed.emit(err_msg, true)
			if not is_in_room and ws != null:
				ws.close()
				ws = null


func _send_relay_json(obj: Dictionary) -> void:
	if ws != null and ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		ws.send_text(JSON.stringify(obj))


# =============================================================================
# Transport 2: Public MQTT-over-WSS Backup (EMQX / HiveMQ)
# =============================================================================

func _process_mqtt(delta: float) -> void:
	if mqtt == null:
		return
	mqtt.poll(delta)

	if mqtt.connecting and not mqtt.is_mqtt_ready:
		_connect_timer -= delta
		if _connect_timer <= 0.0:
			mqtt.close()
			if not _pending_action.is_empty():
				status_changed.emit("%s 응답 없음 - 다음 서버로 자동 우회..." % active_server_label, false)
				_try_next_server()
		return

	if not mqtt.is_mqtt_ready:
		return

	if _pending_action == "join" and not is_in_room:
		_join_retry_timer += delta
		_join_wait_total += delta
		if _join_retry_timer >= 1.2:
			_join_retry_timer = 0.0
			_publish_to_host({"t": "join", "p": my_peer_id, "name": my_name})
		if _join_wait_total >= 4.2:
			if not _failover_queue.is_empty():
				status_changed.emit("%s에 방 없음 - 다음 백업 서버 검색 중..." % active_server_label, false)
				_try_next_server()
			else:
				_pending_action = ""
				mqtt.close()
				status_changed.emit("방을 찾을 수 없습니다. 방 코드(%s)를 확인해 주세요." % raw_room_code, true)
		return

	if not is_in_room:
		return

	_heartbeat_timer += delta
	if _heartbeat_timer >= HEARTBEAT_INTERVAL_SEC:
		_heartbeat_timer = 0.0
		if is_host:
			_prune_stale_peers()
		else:
			_publish_to_host({"t": "hb", "p": my_peer_id, "ts": Time.get_ticks_msec()})


func _on_mqtt_connected() -> void:
	is_connected_to_server = true
	if _pending_action == "create":
		mqtt.subscribe(_topic_to_host())
	elif _pending_action == "join":
		mqtt.subscribe(_topic_to_all())


func _on_mqtt_subscribed() -> void:
	if _pending_action == "create":
		_pending_action = ""
		is_in_room = true
		is_host = true
		full_room_code = _format_full_code(raw_room_code)
		var now := Time.get_ticks_msec() / 1000.0
		_host_players[my_peer_id] = {"id": my_peer_id, "name": my_name, "host": true, "last_seen": now}
		current_lobby = _build_host_lobby_payload()
		status_changed.emit("%s 연결 성공! 방 코드: %s" % [active_server_label, full_room_code], false)
		room_created.emit(full_room_code, current_lobby)
	elif _pending_action == "join":
		status_changed.emit("%s 연결됨! 방(%s) 입장 요청 중..." % [active_server_label, raw_room_code], false)
		_join_retry_timer = 0.0
		_join_wait_total = 0.0
		_publish_to_host({"t": "join", "p": my_peer_id, "name": my_name})


func _on_mqtt_disconnected() -> void:
	var was_in_room := is_in_room
	var still_connecting := not _pending_action.is_empty() and not is_in_room
	is_connected_to_server = false

	if still_connecting:
		status_changed.emit("%s 차단/실패 - 다음 서버로 자동 우회..." % active_server_label, false)
		_try_next_server()
	elif was_in_room:
		is_in_room = false
		is_host = false
		current_lobby.clear()
		room_closed.emit("서버와의 연결이 끊어졌습니다.")


func _on_mqtt_message(_topic: String, raw: String) -> void:
	var parsed = JSON.parse_string(raw)
	if not (parsed is Dictionary):
		return
	var msg: Dictionary = parsed
	var t: String = String(msg.get("t", ""))
	var sender := String(msg.get("p", ""))

	if not sender.is_empty() and sender == my_peer_id and is_host:
		return

	if is_host:
		_handle_mqtt_host_message(t, sender, msg)
	else:
		_handle_mqtt_guest_message(t, msg)


func _handle_mqtt_host_message(t: String, sender: String, msg: Dictionary) -> void:
	var now := Time.get_ticks_msec() / 1000.0
	if _host_players.has(sender):
		_host_players[sender]["last_seen"] = now

	match t:
		"in":
			var mv := Vector2(float(msg.get("mx", 0.0)), float(msg.get("my", 0.0)))
			var av := Vector2(float(msg.get("ax", 0.0)), float(msg.get("ay", 0.0)))
			var ch := int(msg.get("c", 0)) != 0
			input_received.emit(sender, mv, av, ch)
		"hb":
			var ts := int(msg.get("ts", 0))
			if ts > 0:
				_publish_to_all({"t": "pong", "to": sender, "ts": ts})
		"join":
			if sender.is_empty():
				return
			if _host_in_game and not _host_players.has(sender):
				_publish_to_all({"t": "join_err", "to": sender, "msg": "이미 게임이 진행 중인 방입니다."})
				return
			var cap := _host_max_players + 1 if _host_spectator else _host_max_players
			if not _host_players.has(sender) and _host_players.size() >= cap:
				_publish_to_all({"t": "join_err", "to": sender, "msg": "방 인원이 가득 찼습니다."})
				return
			var pname := String(msg.get("name", "플레이어")).strip_edges().substr(0, 14)
			if pname.is_empty():
				pname = "플레이어"
			_host_players[sender] = {"id": sender, "name": pname, "host": false, "last_seen": now}
			current_lobby = _build_host_lobby_payload()
			_publish_to_all({"t": "lobby", "lobby": current_lobby})
			lobby_updated.emit(current_lobby)
		"leave":
			if _host_players.has(sender):
				_host_players.erase(sender)
				peer_left.emit(sender)
				current_lobby = _build_host_lobby_payload()
				_publish_to_all({"t": "lobby", "lobby": current_lobby})
				lobby_updated.emit(current_lobby)


func _handle_mqtt_guest_message(t: String, msg: Dictionary) -> void:
	match t:
		"st":
			if is_in_room:
				snapshot_received.emit(msg)
		"pong":
			if String(msg.get("to", "")) == my_peer_id:
				var ts := int(msg.get("ts", 0))
				if ts > 0:
					ping_ms = maxi(1, Time.get_ticks_msec() - ts)
					ping_updated.emit(ping_ms)
		"join_err":
			if String(msg.get("to", "")) == my_peer_id and not is_in_room:
				_pending_action = ""
				mqtt.close()
				status_changed.emit(String(msg.get("msg", "입장할 수 없습니다.")), true)
		"lobby":
			var lobby: Dictionary = msg.get("lobby", {})
			var players_arr: Array = lobby.get("players", [])
			var i_am_in := false
			for p in players_arr:
				if String(p.get("id", "")) == my_peer_id:
					i_am_in = true
					break
			if not i_am_in:
				return
			current_lobby = lobby
			if not is_in_room:
				_pending_action = ""
				is_in_room = true
				is_host = false
				full_room_code = _format_full_code(raw_room_code)
				status_changed.emit("%s 방 입장 완료 (%s)" % [active_server_label, full_room_code], false)
				room_joined.emit(full_room_code, current_lobby)
			else:
				lobby_updated.emit(current_lobby)
		"start":
			if is_in_room:
				match_started.emit(msg)
		"ev":
			if is_in_room:
				event_received.emit(msg)
		"host_left":
			if is_in_room:
				var reason := String(msg.get("msg", "방장이 나가서 방이 종료되었습니다."))
				leave_room(false)
				room_closed.emit(reason)


func _prune_stale_peers() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	var removed: Array[String] = []
	for pid in _host_players.keys():
		if pid == my_peer_id:
			continue
		if now - float(_host_players[pid].get("last_seen", now)) > PEER_STALE_SEC:
			removed.append(pid)
	if not removed.is_empty():
		for pid in removed:
			_host_players.erase(pid)
			peer_left.emit(pid)
		current_lobby = _build_host_lobby_payload()
		_publish_to_all({"t": "lobby", "lobby": current_lobby})
		lobby_updated.emit(current_lobby)


func _build_host_lobby_payload() -> Dictionary:
	var players_arr: Array = []
	for pid in _host_players.keys():
		var info: Dictionary = _host_players[pid]
		players_arr.append({"id": info["id"], "name": info["name"], "host": info["host"]})
	return {
		"room": raw_room_code,
		"host_id": my_peer_id,
		"max_players": _host_max_players,
		"fill_bots": _host_fill_bots,
		"host_spectator": _host_spectator,
		"in_game": _host_in_game,
		"players": players_arr,
	}


func _publish_to_host(obj: Dictionary) -> void:
	if mqtt != null and mqtt.is_mqtt_ready:
		mqtt.publish(_topic_to_host(), JSON.stringify(obj))


func _publish_to_all(obj: Dictionary) -> void:
	if mqtt != null and mqtt.is_mqtt_ready:
		mqtt.publish(_topic_to_all(), JSON.stringify(obj))


# =============================================================================
# Unified Public API (identical for Relay & MQTT!)
# =============================================================================

func _format_full_code(code: String) -> String:
	return code


func update_room_settings(max_players: int, fill_bots: bool, host_spectator: bool) -> void:
	if not is_in_room or not is_host:
		return
	if active_mode == "relay":
		_send_relay_json({
			"t": "settings",
			"max_players": max_players,
			"fill_bots": fill_bots,
			"host_spectator": host_spectator,
		})
	else:
		_host_max_players = max_players
		_host_fill_bots = fill_bots
		_host_spectator = host_spectator
		current_lobby = _build_host_lobby_payload()
		_publish_to_all({"t": "lobby", "lobby": current_lobby})
		lobby_updated.emit(current_lobby)


func start_match(roster: Array, arena_scale: float) -> void:
	if not is_in_room or not is_host:
		return
	var payload := {"t": "start", "roster": roster, "arena_scale": snappedf(arena_scale, 0.02)}
	if active_mode == "relay":
		_send_relay_json(payload)
	else:
		_host_in_game = true
		_publish_to_all(payload)


func send_guest_input(move_dir: Vector2, aim_dir: Vector2, charge_held: bool) -> void:
	if not is_in_room or is_host or not is_connected_to_server:
		return
	var payload := {
		"t": "in",
		"mx": snappedf(move_dir.x, 0.05),
		"my": snappedf(move_dir.y, 0.05),
		"ax": snappedf(aim_dir.x, 0.05),
		"ay": snappedf(aim_dir.y, 0.05),
		"c": 1 if charge_held else 0,
	}
	if active_mode == "relay":
		_send_relay_json(payload)
	else:
		payload["p"] = my_peer_id
		_publish_to_host(payload)


func send_host_snapshot(fighters_arr: Array, arena_arr: Array, alive_count: int) -> void:
	if not is_in_room or not is_host or not is_connected_to_server:
		return
	var payload := {"t": "st", "f": fighters_arr, "a": arena_arr, "al": alive_count}
	if active_mode == "relay":
		_send_relay_json(payload)
	else:
		_publish_to_all(payload)


func send_host_event(ev_dict: Dictionary) -> void:
	if not is_in_room or not is_host or not is_connected_to_server:
		return
	var payload := ev_dict.duplicate()
	payload["t"] = "ev"
	if active_mode == "relay":
		_send_relay_json(payload)
	else:
		var is_back := String(ev_dict.get("ev", "")) == "back_to_lobby"
		if is_back:
			_host_in_game = false
			current_lobby = _build_host_lobby_payload()
		_publish_to_all(payload)
		if is_back:
			_publish_to_all({"t": "lobby", "lobby": current_lobby})
			lobby_updated.emit(current_lobby)


func leave_room(emit_closed: bool = false) -> void:
	if is_in_room and active_mode == "mqtt" and mqtt != null and mqtt.is_mqtt_ready:
		if is_host:
			_publish_to_all({"t": "host_left", "msg": "방장이 나가서 방이 종료되었습니다."})
		else:
			_publish_to_host({"t": "leave", "p": my_peer_id})
	_pending_action = ""
	_failover_queue.clear()
	is_in_room = false
	is_host = false
	is_connected_to_server = false
	_host_in_game = false
	_host_players.clear()
	raw_room_code = ""
	full_room_code = ""
	current_lobby.clear()
	ping_ms = -1
	_close_transports()
	if emit_closed:
		room_closed.emit("")

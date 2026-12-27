extends Node3D
class_name GameManager

const FIGHTER_SCENE: PackedScene = preload("res://scenes/fighter.tscn")
const SplashEffectsScript = preload("res://scripts/water_splash.gd")

const DEFAULT_SOLO_FIGHTERS: int = 8
const BASE_SPAWN_RADIUS: float = 10.5
const SNAPSHOT_INTERVAL: float = 1.0 / 15.0 # 15Hz host -> guests snapshot
const INPUT_SEND_INTERVAL: float = 1.0 / 20.0 # 20Hz guest -> host input

enum GameMode { SINGLE, MULTI_HOST, MULTI_GUEST }

const PLAYER_RING_COLOR := Color(0.2, 0.86, 1.0, 0.95)
const BOT_RING_COLORS := [
	Color(1.0, 0.28, 0.28, 0.95),
	Color(1.0, 0.58, 0.16, 0.95),
	Color(1.0, 0.86, 0.2, 0.95),
	Color(0.96, 0.34, 0.76, 0.95),
	Color(0.36, 0.9, 0.38, 0.95),
	Color(0.68, 0.4, 1.0, 0.95),
	Color(1.0, 0.42, 0.52, 0.95),
]

static var skip_title_once: bool = false

@onready var arena: IceArena = $IceArena
@onready var fighters_root: Node3D = $Fighters
@onready var camera: Camera3D = $Camera3D
@onready var hud: GameHUD = $HUD

var game_mode: GameMode = GameMode.SINGLE
var total_fighters: int = DEFAULT_SOLO_FIGHTERS
var host_is_spectator: bool = false

var player: Fighter = null
var fighters: Array[Fighter] = []
var fighters_by_id: Dictionary = {} # int -> Fighter
var fighters_by_peer: Dictionary = {} # String -> Fighter
var alive_count: int = DEFAULT_SOLO_FIGHTERS
var in_title: bool = true
var in_lobby: bool = false
var match_over: bool = false
var title_prop_snowball: MeshInstance3D = null
var title_orbit_time: float = 0.0
var snowfall: CPUParticles3D = null

var _snapshot_accum: float = 0.0
var _input_accum: float = 0.0
var _last_sent_charge: bool = false

# Camera follow + shake
const CAM_OFFSET := Vector3(0.0, 11.5, 10.2)
var cam_target: Vector3 = Vector3.ZERO
var shake_trauma: float = 0.0


func _ready() -> void:
	add_to_group("game_manager")
	arena.add_to_group("ice_arena")
	arena.ring_warning.connect(_on_ring_warning)
	arena.ring_collapsed.connect(_on_ring_collapsed)

	hud.start_requested.connect(_start_solo_from_title)
	hud.multiplayer_requested.connect(_open_multiplayer_lobby)
	hud.lobby_closed_requested.connect(_close_multiplayer_lobby)
	hud.host_start_match_requested.connect(_host_start_multiplayer_match)
	hud.restart_requested.connect(_restart_match)
	hud.title_requested.connect(_return_to_title)

	NetworkManager.match_started.connect(_on_net_match_started)
	NetworkManager.snapshot_received.connect(_on_net_snapshot_received)
	NetworkManager.input_received.connect(_on_net_input_received)
	NetworkManager.event_received.connect(_on_net_event_received)
	NetworkManager.peer_left.connect(_on_net_peer_left)
	NetworkManager.room_closed.connect(_on_net_room_closed)

	_spawn_snowfall()

	if skip_title_once:
		skip_title_once = false
		_begin_solo_gameplay()
	else:
		_setup_title_screen()
		# If Web URL contains ?room=1-4829, open lobby directly with code prefilled
		var url_room := NetworkManager.get_initial_url_room_code()
		if not url_room.is_empty():
			_open_multiplayer_lobby()
			hud.prefill_room_code(url_room)


func _spawn_snowfall() -> void:
	snowfall = CPUParticles3D.new()
	snowfall.name = "Snowfall"
	var is_light := OS.has_feature("web") or OS.has_feature("mobile")
	snowfall.amount = 80 if is_light else 200
	snowfall.lifetime = 5.5
	snowfall.preprocess = 4.0
	snowfall.emitting = true
	snowfall.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	snowfall.emission_box_extents = Vector3(28.0, 1.5, 28.0)
	snowfall.direction = Vector3(0.28, -1.0, 0.14)
	snowfall.spread = 18.0
	snowfall.gravity = Vector3(0.45, -0.35, 0.18)
	snowfall.initial_velocity_min = 2.4
	snowfall.initial_velocity_max = 4.0
	snowfall.scale_amount_min = 0.14
	snowfall.scale_amount_max = 0.30
	snowfall.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	var flake := SphereMesh.new()
	flake.radius = 0.5
	flake.height = 1.0
	flake.radial_segments = 5
	flake.rings = 2
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = Color(1.0, 1.0, 1.0, 0.9)
	flake.material = mat
	snowfall.mesh = flake

	snowfall.position = Vector3(0.0, 14.5, 0.0)
	add_child(snowfall)


func _apply_performance_profile(count: int) -> void:
	var is_heavy_match := count >= 16 or OS.has_feature("web") or OS.has_feature("mobile")
	SplashEffectsScript.low_fx_mode = is_heavy_match
	Fighter.large_match_lod = count >= 16
	if snowfall != null and is_instance_valid(snowfall):
		snowfall.amount = 65 if count >= 16 else (90 if is_heavy_match else 200)


static func _compute_arena_scale(count: int) -> float:
	if count <= 8:
		return 1.0
	elif count <= 16:
		return 1.35
	elif count <= 24:
		return 1.65
	else:
		return 1.92


static func _pick_ring_color(index: int, is_local_player: bool) -> Color:
	if is_local_player:
		return PLAYER_RING_COLOR
	if index < BOT_RING_COLORS.size():
		return BOT_RING_COLORS[index]
	var hue := fmod(float(index) * 0.61803398875, 1.0)
	var c := Color.from_hsv(hue, 0.78, 0.98, 0.95)
	return c


func _clear_fighters_and_props() -> void:
	if title_prop_snowball != null and is_instance_valid(title_prop_snowball):
		title_prop_snowball.queue_free()
		title_prop_snowball = null
	for child in fighters_root.get_children():
		child.queue_free()
	fighters.clear()
	fighters_by_id.clear()
	fighters_by_peer.clear()
	player = null


func _setup_title_screen() -> void:
	_clear_fighters_and_props()
	game_mode = GameMode.SINGLE
	in_title = true
	in_lobby = false
	match_over = false
	host_is_spectator = false
	arena.is_remote_synced = false
	arena.set_arena_scale(1.0)
	arena.reset_arena()
	arena.active = false
	hud.set_title_mode(true)
	hud.set_lobby_visible(false)

	var hero := FIGHTER_SCENE.instantiate() as Fighter
	hero.is_player = true
	hero.fighter_name = ""
	hero.ring_color = PLAYER_RING_COLOR
	hero.title_showcase_push = true
	hero.position = Vector3(1.85, 0.05, 0.0)
	fighters_root.add_child(hero)
	player = hero
	if hero.name_label:
		hero.name_label.visible = false
	var hero_yaw := -1.35
	if hero.model_pivot:
		hero.model_pivot.rotation.y = hero_yaw

	title_prop_snowball = MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.56
	sm.height = 1.12
	sm.radial_segments = 16
	sm.rings = 8
	var sm_mat := StandardMaterial3D.new()
	sm_mat.albedo_color = Color(0.96, 0.99, 1.0, 1.0)
	sm_mat.roughness = 0.85
	sm.material = sm_mat
	title_prop_snowball.mesh = sm
	title_prop_snowball.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var hero_forward := Vector3(sin(hero_yaw), 0.0, cos(hero_yaw))
	title_prop_snowball.position = hero.position + hero_forward * 1.05 + Vector3(0.0, 0.56, 0.0)
	add_child(title_prop_snowball)

	cam_target = Vector3(-0.35, 1.15, 0.0)
	camera.global_position = Vector3(-0.55, 2.35, 5.2)
	camera.look_at(cam_target, Vector3.UP)


func _open_multiplayer_lobby() -> void:
	in_lobby = true
	hud.set_lobby_visible(true)


func _close_multiplayer_lobby() -> void:
	in_lobby = false
	NetworkManager.leave_room(false)
	hud.set_lobby_visible(false)
	if not in_title:
		_setup_title_screen()


func _start_solo_from_title() -> void:
	if not in_title or in_lobby:
		return
	in_title = false
	_clear_fighters_and_props()
	_begin_solo_gameplay()


func _begin_solo_gameplay() -> void:
	game_mode = GameMode.SINGLE
	total_fighters = DEFAULT_SOLO_FIGHTERS
	host_is_spectator = false
	in_title = false
	in_lobby = false
	match_over = false
	_apply_performance_profile(total_fighters)

	arena.is_remote_synced = false
	arena.set_arena_scale(1.0)
	arena.reset_arena()
	arena.active = true
	hud.set_title_mode(false)
	hud.set_lobby_visible(false)
	hud.set_multiplayer_context(false, false)

	var roster: Array = []
	roster.append({"id": 0, "peer": "local", "name": "나 (Player)", "bot": false})
	for i in range(1, total_fighters):
		roster.append({"id": i, "peer": "", "name": "봇 %d" % i, "bot": true})
	_spawn_fighters_from_roster(roster, 1.0, true)

	hud.update_stats(alive_count, total_fighters, 0)
	hud.show_toast("눈덩이를 굴려 상대를 빙판 밖으로 밀어내세요!", 3.2)


# =============================================================================
# Multiplayer Match Start (Host & Guest)
# =============================================================================

func _host_start_multiplayer_match() -> void:
	if not NetworkManager.is_in_room or not NetworkManager.is_host:
		return
	var lobby := NetworkManager.current_lobby
	var lobby_players: Array = lobby.get("players", [])
	var max_p: int = int(lobby.get("max_players", 8))
	var fill_bots: bool = bool(lobby.get("fill_bots", true))
	var spectator: bool = bool(lobby.get("host_spectator", false))

	var roster: Array = []
	var next_id := 0
	for p in lobby_players:
		var pid := String(p.get("id", ""))
		var pname := String(p.get("name", "플레이어"))
		var p_is_host := bool(p.get("host", false))
		if p_is_host and spectator:
			continue
		roster.append({"id": next_id, "peer": pid, "name": pname, "bot": false})
		next_id += 1

	if fill_bots:
		var bot_num := 1
		while roster.size() < max_p:
			roster.append({"id": next_id, "peer": "", "name": "봇 %d" % bot_num, "bot": true})
			next_id += 1
			bot_num += 1
	elif roster.size() < 2:
		# Ensure at least 2 fighters for a valid match
		var bot_num := 1
		while roster.size() < 2:
			roster.append({"id": next_id, "peer": "", "name": "봇 %d" % bot_num, "bot": true})
			next_id += 1
			bot_num += 1

	var a_scale := _compute_arena_scale(roster.size())
	host_is_spectator = spectator
	NetworkManager.start_match(roster, a_scale)
	_begin_multiplayer_match(roster, a_scale, true)


func _on_net_match_started(payload: Dictionary) -> void:
	var roster: Array = payload.get("roster", [])
	var a_scale: float = float(payload.get("arena_scale", 1.0))
	host_is_spectator = false
	_begin_multiplayer_match(roster, a_scale, false)


func _begin_multiplayer_match(roster: Array, arena_scale: float, is_host_mode: bool) -> void:
	_clear_fighters_and_props()
	game_mode = GameMode.MULTI_HOST if is_host_mode else GameMode.MULTI_GUEST
	total_fighters = roster.size()
	in_title = false
	in_lobby = false
	match_over = false
	_snapshot_accum = 0.0
	_input_accum = 0.0
	_apply_performance_profile(total_fighters)

	arena.is_remote_synced = not is_host_mode
	arena.set_arena_scale(arena_scale)
	arena.reset_arena()
	arena.active = true

	hud.set_title_mode(false)
	hud.set_lobby_visible(false)
	hud.set_multiplayer_context(true, is_host_mode)

	_spawn_fighters_from_roster(roster, arena_scale, is_host_mode)
	hud.update_stats(alive_count, total_fighters, 0)

	if host_is_spectator:
		hud.show_toast("방장 관전 모드 (%d인 매치 진행 중)" % total_fighters, 3.0)
	else:
		hud.show_toast("멀티플레이 시작! (%d인 서바이벌)" % total_fighters, 3.0)


func _spawn_fighters_from_roster(roster: Array, arena_scale: float, authoritative: bool) -> void:
	fighters.clear()
	fighters_by_id.clear()
	fighters_by_peer.clear()
	alive_count = roster.size()
	var count := maxi(1, roster.size())
	var spawn_r := BASE_SPAWN_RADIUS * arena_scale

	for i in range(roster.size()):
		var entry: Dictionary = roster[i]
		var fid: int = int(entry.get("id", i))
		var pid: String = String(entry.get("peer", ""))
		var fname: String = String(entry.get("name", "플레이어"))
		var is_bot: bool = bool(entry.get("bot", false))

		var angle := (float(i) / float(count)) * TAU + PI * 0.5
		var spawn_pos := Vector3(cos(angle) * spawn_r, 0.1, sin(angle) * spawn_r)

		var is_local := false
		if game_mode == GameMode.SINGLE:
			is_local = (pid == "local")
		else:
			is_local = (not pid.is_empty() and pid == NetworkManager.my_peer_id)

		var f := FIGHTER_SCENE.instantiate() as Fighter
		f.fighter_id = fid
		f.peer_id = pid
		f.fighter_name = fname
		f.is_player = is_local
		f.is_remote_puppet = not authoritative
		f.ring_color = _pick_ring_color(i, is_local)
		f.position = spawn_pos
		f.add_to_group("fighters")

		if is_local:
			var pc := PlayerController.new()
			pc.name = "PlayerController"
			f.add_child(pc)
			player = f
		elif authoritative and is_bot:
			var ai := BotAI.new()
			ai.name = "BotAI"
			f.add_child(ai)

		if authoritative:
			f.eliminated.connect(_on_fighter_eliminated)
			f.kill_scored.connect(_on_kill_scored)

		fighters_root.add_child(f)
		fighters.append(f)
		fighters_by_id[fid] = f
		if not pid.is_empty():
			fighters_by_peer[pid] = f

		var inward := Vector3(-spawn_pos.x, 0.0, -spawn_pos.z).normalized()
		f.facing_dir = inward
		if f.model_pivot:
			f.model_pivot.rotation.y = atan2(inward.x, inward.z)

	if player != null:
		cam_target = player.global_position
		camera.global_position = cam_target + CAM_OFFSET
		camera.look_at(cam_target, Vector3.UP)
	else:
		cam_target = Vector3.ZERO
		camera.global_position = Vector3(0.0, 22.0 * arena_scale, 18.0 * arena_scale)
		camera.look_at(cam_target, Vector3.UP)


# =============================================================================
# Frame Update & Network Sync Loops
# =============================================================================

func _process(delta: float) -> void:
	if in_title:
		title_orbit_time += delta
		if title_prop_snowball != null and is_instance_valid(title_prop_snowball):
			var roll_dir := Vector3(sin(-1.35), 0.0, cos(-1.35))
			var roll_axis := Vector3.UP.cross(roll_dir).normalized()
			title_prop_snowball.rotate(roll_axis, delta * 2.4)
		var sway_x := sin(title_orbit_time * 0.45) * 0.45
		var sway_y := sin(title_orbit_time * 0.7) * 0.12
		var desired_pos := Vector3(-0.55 + sway_x, 2.35 + sway_y, 5.2)
		camera.global_position = camera.global_position.lerp(desired_pos, minf(1.0, 3.0 * delta))
		camera.look_at(Vector3(-0.35, 1.15, 0.0), Vector3.UP)
		return

	if arena and hud:
		hud.update_collapse(arena.get_next_collapse_info())

	_update_camera(delta)

	# Network sync
	if game_mode == GameMode.MULTI_HOST and NetworkManager.is_in_room:
		_snapshot_accum += delta
		if _snapshot_accum >= SNAPSHOT_INTERVAL:
			_snapshot_accum = 0.0
			_broadcast_host_snapshot()
	elif game_mode == GameMode.MULTI_GUEST and NetworkManager.is_in_room:
		_input_accum += delta
		if player != null and is_instance_valid(player) and player.is_alive and not match_over:
			var charge_changed := player.input_charge_held != _last_sent_charge
			if _input_accum >= INPUT_SEND_INTERVAL or charge_changed:
				_input_accum = 0.0
				_last_sent_charge = player.input_charge_held
				NetworkManager.send_guest_input(player.input_move_dir, player.input_aim_dir, player.input_charge_held)


func _broadcast_host_snapshot() -> void:
	var packed_fighters: Array = []
	for f in fighters:
		if is_instance_valid(f):
			packed_fighters.append(f.pack_network_state())
	NetworkManager.send_host_snapshot(packed_fighters, arena.get_network_state(), alive_count)


func _on_net_input_received(peer_id: String, move_dir: Vector2, aim_dir: Vector2, charge_held: bool) -> void:
	if game_mode != GameMode.MULTI_HOST:
		return
	if fighters_by_peer.has(peer_id):
		var f: Fighter = fighters_by_peer[peer_id]
		if is_instance_valid(f) and f.is_alive:
			f.input_move_dir = move_dir
			f.input_aim_dir = aim_dir
			f.input_charge_held = charge_held


func _on_net_snapshot_received(payload: Dictionary) -> void:
	if game_mode != GameMode.MULTI_GUEST:
		return
	var f_list: Array = payload.get("f", [])
	for item in f_list:
		if item is Array and item.size() >= 10:
			var fid := int(item[0])
			if fighters_by_id.has(fid):
				var f: Fighter = fighters_by_id[fid]
				if is_instance_valid(f):
					f.apply_network_snapshot(item)

	var arena_arr = payload.get("a", [])
	if arena_arr is Array and arena_arr.size() >= 4:
		arena.apply_network_state(arena_arr)

	alive_count = int(payload.get("al", alive_count))
	var my_kills := player.kills if (player != null and is_instance_valid(player)) else 0
	hud.update_stats(alive_count, total_fighters, my_kills)


func _on_net_event_received(payload: Dictionary) -> void:
	if game_mode != GameMode.MULTI_GUEST:
		return
	var ev := String(payload.get("ev", ""))
	match ev:
		"elim":
			var victim_peer := String(payload.get("vp", ""))
			var killer_peer := String(payload.get("kp", ""))
			var victim_name := String(payload.get("vn", ""))
			var killer_name := String(payload.get("kn", ""))
			var rank := int(payload.get("rank", alive_count))
			alive_count = int(payload.get("al", maxi(0, alive_count - 1)))
			var my_kills := player.kills if (player != null and is_instance_valid(player)) else 0
			hud.update_stats(alive_count, total_fighters, my_kills)

			if victim_peer == NetworkManager.my_peer_id:
				shake_trauma = 0.85
				match_over = true
				hud.show_end_screen(false, rank, total_fighters, my_kills)
			elif killer_peer == NetworkManager.my_peer_id:
				hud.show_toast("%s 풍덩! (+1 풍덩 / 크기, 충전 버프!)" % victim_name, 2.4)
				shake_trauma = minf(1.0, shake_trauma + 0.5)
			elif not killer_name.is_empty():
				hud.show_toast("%s > %s 풍덩!" % [killer_name, victim_name], 1.5)
			else:
				hud.show_toast("%s 바다로 추락!" % victim_name, 1.4)

		"win":
			var winner_peer := String(payload.get("wp", ""))
			var winner_name := String(payload.get("wn", ""))
			var winner_kills := int(payload.get("wk", 0))
			arena.active = false
			match_over = true
			if winner_peer == NetworkManager.my_peer_id:
				hud.show_end_screen(true, 1, total_fighters, winner_kills)
			else:
				hud.show_toast("[우승] %s 승리!" % winner_name, 4.0)
				if player != null and is_instance_valid(player) and player.is_alive:
					hud.show_end_screen(false, 2, total_fighters, player.kills)

		"back_to_lobby":
			_return_to_multiplayer_lobby()


func _on_net_peer_left(peer_id: String) -> void:
	if game_mode != GameMode.MULTI_HOST:
		return
	if fighters_by_peer.has(peer_id):
		var f: Fighter = fighters_by_peer[peer_id]
		if is_instance_valid(f) and f.is_alive and not f.has_node("BotAI"):
			var ai := BotAI.new()
			ai.name = "BotAI"
			f.add_child(ai)
			hud.show_toast("%s 퇴장 - AI가 대신 이어갑니다" % f.fighter_name, 2.0)


func _on_net_room_closed(reason: String) -> void:
	if game_mode != GameMode.SINGLE:
		_setup_title_screen()
		if not reason.is_empty():
			hud.show_toast(reason, 3.5)


func _return_to_multiplayer_lobby() -> void:
	_clear_fighters_and_props()
	in_title = true
	in_lobby = true
	match_over = false
	arena.active = false
	arena.set_arena_scale(1.0)
	arena.reset_arena()
	hud.set_title_mode(true)
	hud.set_lobby_visible(true)
	hud.refresh_lobby_view()


func _unhandled_input(event: InputEvent) -> void:
	if in_title and not in_lobby and event is InputEventKey and event.pressed:
		if event.keycode == KEY_ENTER or event.keycode == KEY_SPACE:
			_start_solo_from_title()
	elif match_over and game_mode == GameMode.SINGLE and event is InputEventKey and event.pressed and event.keycode == KEY_R:
		_restart_match()


func _update_camera(delta: float) -> void:
	if camera == null:
		return

	var desired_target := Vector3.ZERO
	var desired_offset := CAM_OFFSET

	if player != null and is_instance_valid(player) and player.is_alive and not host_is_spectator:
		desired_target = Vector3(player.global_position.x, 0.0, player.global_position.z)
		if player.is_victory:
			desired_offset = Vector3(0.0, 2.8, 5.2)
			desired_target.y = 1.15
	else:
		# Overview camera for eliminated players or Host Spectator Mode
		desired_target = Vector3.ZERO
		var sc := arena.arena_scale if arena else 1.0
		desired_offset = Vector3(0.0, 23.0 * sc, 18.0 * sc)

	cam_target = cam_target.lerp(desired_target, minf(1.0, 6.5 * delta))
	var target_pos := cam_target + desired_offset

	if shake_trauma > 0.0:
		shake_trauma = maxf(0.0, shake_trauma - 2.6 * delta)
		var shake := shake_trauma * shake_trauma * 0.65
		target_pos += Vector3(randf_range(-shake, shake), randf_range(-shake, shake), 0.0)

	camera.global_position = camera.global_position.lerp(target_pos, minf(1.0, 7.5 * delta))
	camera.look_at(cam_target, Vector3.UP)


func on_snowball_impact(attacker: Node3D, victim: Node3D, ratio: float) -> void:
	if attacker == player or victim == player:
		shake_trauma = minf(1.0, shake_trauma + 0.35 + ratio * 0.45)


func _on_fighter_eliminated(victim: Fighter, killer: Fighter) -> void:
	var rank := alive_count
	alive_count = maxf(0, alive_count - 1) as int
	var player_kills := player.kills if (player != null and is_instance_valid(player)) else 0
	hud.update_stats(alive_count, total_fighters, player_kills)

	if game_mode == GameMode.MULTI_HOST:
		NetworkManager.send_host_event({
			"ev": "elim",
			"vp": victim.peer_id,
			"kp": killer.peer_id if killer != null else "",
			"vn": victim.fighter_name,
			"kn": killer.fighter_name if killer != null else "",
			"rank": rank,
			"al": alive_count,
		})

	if victim == player:
		shake_trauma = 0.85
		match_over = true
		hud.show_end_screen(false, rank, total_fighters, player_kills)
	elif killer == player:
		hud.show_toast("%s 풍덩! (+1 풍덩 / 크기, 충전 버프!)" % victim.fighter_name, 2.4)
		shake_trauma = minf(1.0, shake_trauma + 0.5)
	elif killer != null:
		hud.show_toast("%s > %s 풍덩!" % [killer.fighter_name, victim.fighter_name], 1.5)
	else:
		hud.show_toast("%s 바다로 추락!" % victim.fighter_name, 1.4)

	# Check victory for last survivor
	if alive_count == 1:
		for f in fighters:
			if is_instance_valid(f) and f.is_alive:
				f.trigger_victory()
				arena.active = false
				if game_mode == GameMode.MULTI_HOST:
					NetworkManager.send_host_event({
						"ev": "win",
						"wp": f.peer_id,
						"wn": f.fighter_name,
						"wk": f.kills,
					})
				if f == player:
					match_over = true
					hud.show_end_screen(true, 1, total_fighters, player.kills)
				elif host_is_spectator or (game_mode == GameMode.MULTI_HOST and match_over):
					match_over = true
					hud.show_toast("[우승] %s 최후의 승리! (풍덩 %d회)" % [f.fighter_name, f.kills], 5.0)
					if host_is_spectator:
						hud.show_end_screen(false, 1, total_fighters, 0, "[우승] %s!" % f.fighter_name)
				break


func _on_kill_scored(killer: Fighter, _victim: Fighter) -> void:
	if killer == player:
		hud.update_stats(alive_count, total_fighters, player.kills)


func _on_ring_warning(ring_label: String) -> void:
	hud.show_toast("[경고] %s 3초 후 붕괴! 안쪽으로 이동하세요!" % ring_label, 2.8)


func _on_ring_collapsed(ring_label: String) -> void:
	hud.show_toast("%s 붕괴됨!" % ring_label, 1.8)
	shake_trauma = minf(1.0, shake_trauma + 0.45)


func _restart_match() -> void:
	if game_mode == GameMode.MULTI_HOST and NetworkManager.is_in_room:
		NetworkManager.send_host_event({"ev": "back_to_lobby"})
		_return_to_multiplayer_lobby()
	elif game_mode == GameMode.SINGLE:
		skip_title_once = true
		get_tree().reload_current_scene()


func _return_to_title() -> void:
	if game_mode != GameMode.SINGLE:
		NetworkManager.leave_room(false)
		_setup_title_screen()
	else:
		skip_title_once = false
		get_tree().reload_current_scene()

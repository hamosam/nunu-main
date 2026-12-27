extends CharacterBody3D
class_name Fighter

signal eliminated(fighter: Fighter, killer: Fighter)
signal kill_scored(killer: Fighter, victim: Fighter)

const SplashEffectsScript = preload("res://scripts/water_splash.gd")
const MERGED_ANIM_LIB_PATH: String = "res://assets/characters/girl_anims.res"

@export var is_player: bool = false
@export var fighter_name: String = "Player"
@export var ring_color: Color = Color(0.25, 0.82, 1.0, 0.95)

# Multiplayer identity & remote puppet mode
var fighter_id: int = 0
var peer_id: String = "" # Empty for bots, network peer id for human players
var is_remote_puppet: bool = false
var _net_target_pos: Vector3 = Vector3.ZERO
var _net_target_yaw: float = 0.0
var _net_has_snapshot: bool = false
var _net_hit_flash: bool = false
var _lod_frame_counter: int = 0

# Movement & ice physics
const BASE_MOVE_SPEED: float = 8.2
const ICE_ACCEL: float = 7.5
const ICE_FRICTION: float = 4.2
const KNOCKBACK_DECAY: float = 5.5
const GRAVITY: float = 28.0
const BASE_ROLL_SLOWDOWN: float = 0.22
const MAX_ROLL_SLOWDOWN: float = 0.42

# Snowball charging
const SNOWBALL_SCENE_PATH: String = "res://scenes/snowball.tscn"
const MIN_CHARGE_RADIUS: float = 0.28
const MAX_CHARGE_RADIUS: float = 1.35
const BASE_CHARGE_PER_METER: float = 0.085
const MIN_LAUNCH_CHARGE: float = 0.08

# Buffs per kill
const SCALE_BUFF_PER_KILL: float = 0.05
const MAX_SCALE_BUFF: float = 0.35
const CHARGE_BUFF_PER_KILL: float = 0.12

const ANIM_NAMES := ["idle", "run", "push", "victory"]

# State
var is_alive: bool = true
var is_victory: bool = false
var title_showcase_push: bool = false
var kills: int = 0
var charge_speed_mult: float = 1.0
var base_scale_mult: float = 1.0

var facing_dir: Vector3 = Vector3.FORWARD
var knockback_vel: Vector3 = Vector3.ZERO
var hit_stun_timer: float = 0.0
var last_attacker: Fighter = null
var last_attack_time: float = -100.0

# Charging state
var is_charging: bool = false
var charge_ratio: float = 0.0
var active_snowball: Node3D = null
var last_pos_xz: Vector2 = Vector2.ZERO
var shoot_cooldown: float = 0.0

# Input state (driven by Player, BotAI, or Network Host)
var input_move_dir: Vector2 = Vector2.ZERO
var input_aim_dir: Vector2 = Vector2.ZERO
var input_charge_held: bool = false

# Nodes
@onready var model_pivot: Node3D = $ModelPivot
@onready var blob_shadow: MeshInstance3D = $BlobShadow
@onready var ring_mesh: MeshInstance3D = $TeamRing
@onready var name_label: Label3D = $NameLabel

var anim_player: AnimationPlayer = null
var current_anim: String = ""
var model_root: Node3D = null
var hit_flash_timer: float = 0.0
var cached_meshes: Array[MeshInstance3D] = []

static var _cached_fbx_paths: Dictionary = {}
static var _cached_anim_library: AnimationLibrary = null
static var _snowball_scene: PackedScene = null
static var _cached_idle_scene: PackedScene = null
static var _cached_blob_shadow_mat: StandardMaterial3D = null
static var _cached_hit_flash_mat: StandardMaterial3D = null
static var large_match_lod: bool = false


func _ready() -> void:
	if is_remote_puppet:
		collision_layer = 0
		collision_mask = 0
		if has_node("CollisionShape3D"):
			($CollisionShape3D as CollisionShape3D).disabled = true
	else:
		collision_layer = 2
		collision_mask = 1 | 2 # 1 = Ice arena, 2 = Other fighters

	last_pos_xz = Vector2(global_position.x, global_position.z)
	_net_target_pos = global_position

	if _snowball_scene == null and ResourceLoader.exists(SNOWBALL_SCENE_PATH):
		_snowball_scene = load(SNOWBALL_SCENE_PATH)

	_setup_visuals()
	_setup_character_fbx()
	_play_anim("idle")


func _setup_visuals() -> void:
	# Shared blob shadow material (created once for all fighters)
	if blob_shadow:
		if _cached_blob_shadow_mat == null:
			_cached_blob_shadow_mat = StandardMaterial3D.new()
			_cached_blob_shadow_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			_cached_blob_shadow_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			_cached_blob_shadow_mat.albedo_texture = _create_blob_shadow_texture()
			_cached_blob_shadow_mat.albedo_color = Color(0.0, 0.04, 0.1, 0.55)
			_cached_blob_shadow_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
		blob_shadow.material_override = _cached_blob_shadow_mat
		blob_shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	# Team/Player indicator ring around feet
	if ring_mesh:
		var ring_mat := StandardMaterial3D.new()
		ring_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		ring_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		ring_mat.albedo_color = ring_color
		ring_mesh.material_override = ring_mat
		ring_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	if name_label:
		name_label.text = fighter_name
		name_label.modulate = ring_color.lightened(0.25)


static func _create_blob_shadow_texture() -> ImageTexture:
	var size := 48
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	var center := Vector2(size * 0.5, size * 0.5)
	var radius := size * 0.48
	for y in range(size):
		for x in range(size):
			var d := Vector2(x + 0.5, y + 0.5).distance_to(center) / radius
			var a := clampf(1.0 - smoothstep(0.25, 1.0, d), 0.0, 1.0)
			img.set_pixel(x, y, Color(1.0, 1.0, 1.0, a * a))
	return ImageTexture.create_from_image(img)


static func _get_hit_flash_material() -> StandardMaterial3D:
	if _cached_hit_flash_mat == null:
		_cached_hit_flash_mat = StandardMaterial3D.new()
		_cached_hit_flash_mat.albedo_color = Color(1.0, 0.45, 0.45)
		_cached_hit_flash_mat.emission_enabled = true
		_cached_hit_flash_mat.emission = Color(1.0, 0.3, 0.3)
		_cached_hit_flash_mat.emission_energy_multiplier = 0.7
	return _cached_hit_flash_mat


static func _detect_fbx_paths() -> Dictionary:
	if not _cached_fbx_paths.is_empty():
		return _cached_fbx_paths

	var candidate_dirs := [
		"res://assets/characters/girl",
		"res://girl"
	]
	var chosen_dir := ""
	for d in candidate_dirs:
		if DirAccess.dir_exists_absolute(d):
			chosen_dir = d
			break

	if chosen_dir == "":
		push_warning("Fighter: Could not find girl character FBX directory.")
		return {}

	var dir := DirAccess.open(chosen_dir)
	if dir == null:
		return {}

	var fbx_files: Array[String] = []
	dir.list_dir_begin()
	var fname := dir.get_next()
	while fname != "":
		if not dir.current_is_dir() and fname.to_lower().ends_with(".fbx"):
			fbx_files.append(chosen_dir + "/" + fname)
		fname = dir.get_next()
	dir.list_dir_end()

	var result := {}
	for path in fbx_files:
		var lower := path.get_file().to_lower()
		if lower.contains("idle"):
			result["idle"] = path
		elif lower.contains("run"):
			result["run"] = path
		elif lower.contains("push"):
			result["push"] = path
		elif lower.contains("victory") or lower.contains("win"):
			result["victory"] = path

	if not result.has("idle") and fbx_files.size() > 0:
		result["idle"] = fbx_files[0]

	_cached_fbx_paths = result
	return result


func _setup_character_fbx() -> void:
	var paths := _detect_fbx_paths()
	if not paths.has("idle"):
		push_error("Fighter: No idle FBX found!")
		return

	if _cached_idle_scene == null:
		_cached_idle_scene = load(paths["idle"])
	if _cached_idle_scene == null:
		push_error("Fighter: Failed to load " + paths["idle"])
		return

	model_root = _cached_idle_scene.instantiate()
	model_pivot.add_child(model_root)

	cached_meshes.clear()
	_collect_and_optimize_meshes(model_root)

	anim_player = _find_node_by_type(model_root, "AnimationPlayer") as AnimationPlayer
	if anim_player == null:
		anim_player = AnimationPlayer.new()
		model_root.add_child(anim_player)

	# Prefer pre-extracted lightweight AnimationLibrary (.res) to avoid loading redundant FBX files
	if _cached_anim_library == null:
		if ResourceLoader.exists(MERGED_ANIM_LIB_PATH):
			_cached_anim_library = load(MERGED_ANIM_LIB_PATH) as AnimationLibrary
		if _cached_anim_library == null:
			_cached_anim_library = _build_merged_animation_library(paths, anim_player)

	for lib_name in anim_player.get_animation_library_list():
		anim_player.remove_animation_library(lib_name)
	anim_player.add_animation_library("", _cached_anim_library)


func _collect_and_optimize_meshes(node: Node) -> void:
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		cached_meshes.append(mi)
	for child in node.get_children():
		_collect_and_optimize_meshes(child)


static func _find_node_by_type(node: Node, type_name: String) -> Node:
	if node.get_class() == type_name:
		return node
	for child in node.get_children():
		var found := _find_node_by_type(child, type_name)
		if found != null:
			return found
	return null


static func _extract_primary_animation(ap: AnimationPlayer) -> Animation:
	if ap == null:
		return null
	var anim_list := ap.get_animation_list()
	for anim_name in anim_list:
		if anim_name != "RESET":
			return ap.get_animation(anim_name)
	if anim_list.size() > 0:
		return ap.get_animation(anim_list[0])
	return null


static func _build_merged_animation_library(paths: Dictionary, base_ap: AnimationPlayer) -> AnimationLibrary:
	var lib := AnimationLibrary.new()
	var loop_map := {
		"idle": Animation.LOOP_LINEAR,
		"run": Animation.LOOP_LINEAR,
		"push": Animation.LOOP_LINEAR,
		"victory": Animation.LOOP_LINEAR,
	}

	var idle_anim := _extract_primary_animation(base_ap)
	if idle_anim != null:
		var dup_idle := idle_anim.duplicate(true) as Animation
		dup_idle.loop_mode = loop_map["idle"]
		lib.add_animation("idle", dup_idle)

	for key in ["run", "push", "victory"]:
		if not paths.has(key):
			continue
		var packed: PackedScene = load(paths[key])
		if packed == null:
			continue
		var temp_inst := packed.instantiate()
		var temp_ap := _find_node_by_type(temp_inst, "AnimationPlayer") as AnimationPlayer
		var src_anim := _extract_primary_animation(temp_ap)
		if src_anim != null:
			var dup_anim := src_anim.duplicate(true) as Animation
			dup_anim.loop_mode = loop_map[key]
			_strip_root_xz_motion(dup_anim)
			lib.add_animation(key, dup_anim)
		temp_inst.free()

	return lib


static func _strip_root_xz_motion(anim: Animation) -> void:
	for i in range(anim.get_track_count()):
		if anim.track_get_type(i) == Animation.TYPE_POSITION_3D:
			var path_str := String(anim.track_get_path(i)).to_lower()
			if path_str.contains("hips") or path_str.ends_with(":root"):
				var key_count := anim.track_get_key_count(i)
				if key_count > 0:
					var first_pos := anim.track_get_key_value(i, 0) as Vector3
					for k in range(key_count):
						var pos := anim.track_get_key_value(i, k) as Vector3
						anim.track_set_key_value(i, k, Vector3(first_pos.x, pos.y, first_pos.z))


func _play_anim(anim_name: String, blend: float = 0.15) -> void:
	if anim_player == null:
		return
	if not anim_player.has_animation(anim_name):
		return
	if current_anim == anim_name and anim_player.is_playing():
		return
	current_anim = anim_name
	anim_player.play(anim_name, blend)


func _physics_process(delta: float) -> void:
	if is_remote_puppet:
		_process_remote_puppet(delta)
		return

	if not is_alive:
		velocity.y -= GRAVITY * delta
		move_and_slide()
		return

	if title_showcase_push:
		if anim_player:
			anim_player.speed_scale = 0.9
		_play_anim("push", 0.15)
		return

	if is_victory:
		velocity.x = lerpf(velocity.x, 0.0, 8.0 * delta)
		velocity.z = lerpf(velocity.z, 0.0, 8.0 * delta)
		if not is_on_floor():
			velocity.y -= GRAVITY * delta
		move_and_slide()
		model_pivot.rotation.y = lerp_angle(model_pivot.rotation.y, 0.0, minf(1.0, 8.0 * delta))
		_play_anim("victory", 0.2)
		return

	if shoot_cooldown > 0.0:
		shoot_cooldown -= delta
	if hit_stun_timer > 0.0:
		hit_stun_timer -= delta
	if hit_flash_timer > 0.0:
		hit_flash_timer -= delta
		if hit_flash_timer <= 0.0:
			_set_hit_flash(false)

	# 1. Compute desired velocity with ice inertia & clear rolling slowdown
	var speed_factor := 1.0
	if is_charging:
		speed_factor = 1.0 - lerpf(BASE_ROLL_SLOWDOWN, MAX_ROLL_SLOWDOWN, charge_ratio)
	var target_speed := BASE_MOVE_SPEED * speed_factor
	var desired_dir := Vector3(input_move_dir.x, 0.0, input_move_dir.y)
	if desired_dir.length_squared() > 1.0:
		desired_dir = desired_dir.normalized()

	var control_strength := 0.25 if hit_stun_timer > 0.0 else 1.0
	var horiz_vel := Vector3(velocity.x, 0.0, velocity.z)
	if desired_dir.length_squared() > 0.01:
		horiz_vel = horiz_vel.lerp(desired_dir * target_speed, ICE_ACCEL * control_strength * delta)
	else:
		horiz_vel = horiz_vel.lerp(Vector3.ZERO, ICE_FRICTION * delta)

	knockback_vel = knockback_vel.lerp(Vector3.ZERO, KNOCKBACK_DECAY * delta)
	if knockback_vel.length_squared() < 0.02:
		knockback_vel = Vector3.ZERO

	velocity.x = horiz_vel.x + knockback_vel.x
	velocity.z = horiz_vel.z + knockback_vel.z

	if is_on_floor():
		velocity.y = -0.1
	else:
		velocity.y -= GRAVITY * delta

	move_and_slide()

	# 2. Facing direction
	var look_vec := Vector3.ZERO
	if input_aim_dir.length_squared() > 0.04:
		look_vec = Vector3(input_aim_dir.x, 0.0, input_aim_dir.y).normalized()
	elif desired_dir.length_squared() > 0.04:
		look_vec = desired_dir.normalized()

	if look_vec.length_squared() > 0.01:
		var curr_yaw := atan2(facing_dir.x, facing_dir.z)
		var target_yaw := atan2(look_vec.x, look_vec.z)
		var new_yaw := lerp_angle(curr_yaw, target_yaw, minf(1.0, 14.0 * delta))
		facing_dir = Vector3(sin(new_yaw), 0.0, cos(new_yaw))
		model_pivot.rotation.y = new_yaw

	# 3. Distance moved this frame
	var curr_pos_xz := Vector2(global_position.x, global_position.z)
	var moved_dist := curr_pos_xz.distance_to(last_pos_xz)
	last_pos_xz = curr_pos_xz

	# 4. Snowball charging & release
	_process_snowball(delta, moved_dist)

	# 5. Update animation (with distant LOD throttling for 16-30 player matches)
	_update_animation_lod(delta)

	# 6. Check fall into ocean
	if global_position.y < -0.65:
		_eliminate()


func _update_animation_lod(_delta: float) -> void:
	if large_match_lod and not is_player:
		var cam := get_viewport().get_camera_3d()
		if cam != null:
			var dist_sq := cam.global_position.distance_squared_to(global_position)
			if anim_player:
				anim_player.active = dist_sq < 2400.0 # Pause skeletal anim if very far
				if not anim_player.active:
					return

	var speed_xz := Vector2(velocity.x, velocity.z).length()
	if is_charging:
		_play_anim("push", 0.12)
		if anim_player:
			anim_player.speed_scale = clampf(speed_xz / 5.5, 0.35, 1.35)
	elif speed_xz > 0.65:
		_play_anim("run", 0.12)
		if anim_player:
			anim_player.speed_scale = clampf(speed_xz / 6.5, 0.6, 1.5)
	else:
		_play_anim("idle", 0.18)
		if anim_player:
			anim_player.speed_scale = 1.0


func _process_remote_puppet(delta: float) -> void:
	if not _net_has_snapshot:
		return

	var prev_xz := Vector2(global_position.x, global_position.z)
	if global_position.distance_squared_to(_net_target_pos) > 36.0:
		global_position = _net_target_pos
	else:
		global_position = global_position.lerp(_net_target_pos, minf(1.0, 15.0 * delta))

	if model_pivot:
		model_pivot.rotation.y = lerp_angle(model_pivot.rotation.y, _net_target_yaw, minf(1.0, 16.0 * delta))
		facing_dir = Vector3(sin(model_pivot.rotation.y), 0.0, cos(model_pivot.rotation.y))

	var moved_dist := Vector2(global_position.x, global_position.z).distance_to(prev_xz)

	# Visual-only snowball sync
	if is_charging and is_alive and not is_victory:
		if active_snowball == null or not is_instance_valid(active_snowball):
			if _snowball_scene != null:
				active_snowball = _snowball_scene.instantiate()
				get_parent().add_child(active_snowball)
				active_snowball.call("init_charging", self, MIN_CHARGE_RADIUS * base_scale_mult, true)
		if active_snowball != null and is_instance_valid(active_snowball):
			var radius := lerpf(MIN_CHARGE_RADIUS, MAX_CHARGE_RADIUS, charge_ratio) * base_scale_mult
			var forward_offset := 0.72 * base_scale_mult + radius
			active_snowball.global_position = global_position + Vector3(facing_dir.x * forward_offset, radius, facing_dir.z * forward_offset)
			active_snowball.call("set_snowball_radius", radius, charge_ratio)
			if moved_dist > 0.002:
				active_snowball.call("roll_visual", facing_dir, moved_dist)
	else:
		if active_snowball != null and is_instance_valid(active_snowball):
			active_snowball.call("dissolve")
			active_snowball = null

	# Distant LOD for 16-30 player tablet performance
	if large_match_lod and not is_player:
		_lod_frame_counter += 1
		if (_lod_frame_counter & 7) == 0:
			var cam := get_viewport().get_camera_3d()
			if cam != null and anim_player != null:
				anim_player.active = cam.global_position.distance_squared_to(global_position) < 2400.0


func pack_network_state() -> Array:
	var anim_idx := ANIM_NAMES.find(current_anim)
	if anim_idx < 0:
		anim_idx = 0
	var flags := 0
	if is_alive:
		flags |= 1
	if is_charging:
		flags |= 2
	if is_victory:
		flags |= 4
	if hit_flash_timer > 0.0:
		flags |= 8
	var yaw := model_pivot.rotation.y if model_pivot else 0.0
	return [
		fighter_id,
		snappedf(global_position.x, 0.02),
		snappedf(global_position.y, 0.02),
		snappedf(global_position.z, 0.02),
		snappedf(yaw, 0.03),
		snappedf(charge_ratio, 0.02),
		anim_idx,
		flags,
		kills,
		snappedf(base_scale_mult, 0.02),
	]


func apply_network_snapshot(arr: Array) -> void:
	if arr.size() < 10:
		return
	var new_pos := Vector3(float(arr[1]), float(arr[2]), float(arr[3]))
	var new_yaw := float(arr[4])
	var new_charge := float(arr[5])
	var anim_idx := int(arr[6])
	var flags := int(arr[7])
	var new_kills := int(arr[8])
	var new_scale := float(arr[9])

	var new_alive := (flags & 1) != 0
	var new_charging := (flags & 2) != 0
	var new_victory := (flags & 4) != 0
	var new_flash := (flags & 8) != 0

	if not _net_has_snapshot:
		global_position = new_pos
		if model_pivot:
			model_pivot.rotation.y = new_yaw
	_net_target_pos = new_pos
	_net_target_yaw = new_yaw
	_net_has_snapshot = true

	charge_ratio = new_charge
	is_charging = new_charging
	kills = new_kills

	if absf(new_scale - base_scale_mult) > 0.01:
		base_scale_mult = new_scale
		if model_pivot:
			model_pivot.scale = Vector3.ONE * (1.15 * base_scale_mult)
		if ring_mesh:
			ring_mesh.scale = Vector3.ONE * base_scale_mult
		if blob_shadow:
			blob_shadow.scale = Vector3.ONE * base_scale_mult

	if new_flash != _net_hit_flash:
		_net_hit_flash = new_flash
		_set_hit_flash(new_flash)

	if new_victory and not is_victory:
		is_victory = true
		cancel_snowball()
		_play_anim("victory", 0.2)
	elif anim_idx >= 0 and anim_idx < ANIM_NAMES.size():
		_play_anim(ANIM_NAMES[anim_idx], 0.14)

	if is_alive and not new_alive:
		is_alive = false
		cancel_snowball()
		SplashEffectsScript.spawn_water_splash(get_parent(), Vector3(global_position.x, -0.7, global_position.z))
		if blob_shadow:
			blob_shadow.visible = false
		if ring_mesh:
			ring_mesh.visible = false
		if name_label:
			name_label.visible = false


func _process_snowball(delta: float, moved_dist: float) -> void:
	if input_charge_held and hit_stun_timer <= 0.0 and shoot_cooldown <= 0.0 and is_on_floor():
		if not is_charging:
			_start_charging()
		if active_snowball != null and is_instance_valid(active_snowball):
			var growth := (moved_dist * BASE_CHARGE_PER_METER + 0.06 * delta) * charge_speed_mult
			charge_ratio = clampf(charge_ratio + growth, 0.0, 1.0)
			var radius := lerpf(MIN_CHARGE_RADIUS, MAX_CHARGE_RADIUS, charge_ratio) * base_scale_mult
			var forward_offset := 0.72 * base_scale_mult + radius
			active_snowball.global_position = global_position + Vector3(facing_dir.x * forward_offset, radius, facing_dir.z * forward_offset)
			active_snowball.call("set_snowball_radius", radius, charge_ratio)
			if moved_dist > 0.001:
				active_snowball.call("roll_visual", facing_dir, moved_dist)
	else:
		if is_charging:
			_release_snowball()


func _start_charging() -> void:
	if _snowball_scene == null:
		return
	is_charging = true
	charge_ratio = 0.05
	active_snowball = _snowball_scene.instantiate()
	get_parent().add_child(active_snowball)
	active_snowball.call("init_charging", self, MIN_CHARGE_RADIUS * base_scale_mult, false)


func _release_snowball() -> void:
	is_charging = false
	if active_snowball != null and is_instance_valid(active_snowball):
		active_snowball.call("dissolve")
	active_snowball = null
	charge_ratio = 0.0


func on_snowball_hit_target() -> void:
	is_charging = false
	active_snowball = null
	charge_ratio = 0.0
	shoot_cooldown = 0.35


func shrink_snowball(new_ratio: float) -> void:
	if not is_charging or active_snowball == null or not is_instance_valid(active_snowball):
		return
	charge_ratio = clampf(new_ratio, 0.05, 1.0)
	var radius := lerpf(MIN_CHARGE_RADIUS, MAX_CHARGE_RADIUS, charge_ratio) * base_scale_mult
	var forward_offset := 0.72 * base_scale_mult + radius
	active_snowball.global_position = global_position + Vector3(facing_dir.x * forward_offset, radius, facing_dir.z * forward_offset)
	active_snowball.call("set_snowball_radius", radius, charge_ratio)


func cancel_snowball() -> void:
	is_charging = false
	charge_ratio = 0.0
	if active_snowball != null and is_instance_valid(active_snowball):
		active_snowball.queue_free()
	active_snowball = null


func apply_knockback(direction: Vector3, strength: float, attacker: Fighter) -> void:
	if is_remote_puppet or not is_alive or is_victory:
		return
	var dir_xz := Vector3(direction.x, 0.0, direction.z)
	if dir_xz.length_squared() < 0.001:
		dir_xz = Vector3.FORWARD
	else:
		dir_xz = dir_xz.normalized()

	knockback_vel += dir_xz * strength
	if strength > 9.0:
		var lift := clampf((strength - 9.0) * 0.35, 0.5, 2.4)
		velocity.y = maxf(velocity.y, lift)
	hit_stun_timer = clampf(0.05 + (strength / 13.5) * 0.21, 0.05, 0.26)

	if attacker != null and attacker != self:
		last_attacker = attacker
		last_attack_time = Time.get_ticks_msec() / 1000.0

	if strength > 10.0 and is_charging:
		cancel_snowball()

	hit_flash_timer = 0.16
	_set_hit_flash(true)


func _set_hit_flash(enabled: bool) -> void:
	var flash_mat := _get_hit_flash_material() if enabled else null
	for mi in cached_meshes:
		if not is_instance_valid(mi):
			continue
		mi.material_override = flash_mat


func on_kill_awarded(victim: Fighter) -> void:
	if not is_alive:
		return
	kills += 1
	base_scale_mult = minf(1.0 + kills * SCALE_BUFF_PER_KILL, 1.0 + MAX_SCALE_BUFF)
	charge_speed_mult = 1.0 + kills * CHARGE_BUFF_PER_KILL

	if is_charging and active_snowball != null and is_instance_valid(active_snowball):
		active_snowball.call("dissolve")
	is_charging = false
	active_snowball = null
	charge_ratio = 0.0
	shoot_cooldown = 0.25

	var tween := create_tween()
	tween.tween_property(model_pivot, "scale", Vector3.ONE * (1.15 * base_scale_mult), 0.3).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	if ring_mesh:
		tween.parallel().tween_property(ring_mesh, "scale", Vector3.ONE * base_scale_mult, 0.3)
	if blob_shadow:
		tween.parallel().tween_property(blob_shadow, "scale", Vector3.ONE * base_scale_mult, 0.3)

	kill_scored.emit(self, victim)


func trigger_victory() -> void:
	is_victory = true
	cancel_snowball()
	_play_anim("victory", 0.2)


func _eliminate() -> void:
	if not is_alive:
		return
	is_alive = false
	cancel_snowball()

	SplashEffectsScript.spawn_water_splash(get_parent(), Vector3(global_position.x, -0.7, global_position.z))

	var now := Time.get_ticks_msec() / 1000.0
	var killer: Fighter = null
	if last_attacker != null and is_instance_valid(last_attacker) and (now - last_attack_time) <= 6.0:
		killer = last_attacker
		killer.on_kill_awarded(self)

	eliminated.emit(self, killer)

	if blob_shadow:
		blob_shadow.visible = false
	if ring_mesh:
		ring_mesh.visible = false
	if name_label:
		name_label.visible = false

	if not is_remote_puppet:
		get_tree().create_timer(2.2).timeout.connect(queue_free)

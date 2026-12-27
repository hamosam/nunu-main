extends Area3D
class_name Snowball

const SplashEffectsScript = preload("res://scripts/water_splash.gd")

var owner_fighter: Node3D = null
var move_dir: Vector3 = Vector3.FORWARD
var radius: float = 0.3
var charge_ratio: float = 0.05
var is_active: bool = true
var is_visual_only: bool = false
var clash_cooldown: float = 0.0

const MIN_KNOCKBACK: float = 1.8
const MAX_KNOCKBACK: float = 13.5

@onready var mesh_instance: MeshInstance3D = $MeshInstance3D
@onready var collision_shape: CollisionShape3D = $CollisionShape3D


func _ready() -> void:
	if is_visual_only:
		collision_layer = 0
		collision_mask = 0
		monitoring = false
		monitorable = false
		if collision_shape:
			collision_shape.disabled = true
		return

	collision_layer = 4
	collision_mask = 2 | 4 # Detect fighters (2) and other rolling snowballs (4)
	monitoring = true
	monitorable = true
	add_to_group("rolling_snowballs")
	body_entered.connect(_on_body_entered)
	area_entered.connect(_on_area_entered)


func _physics_process(delta: float) -> void:
	if is_visual_only:
		return
	if clash_cooldown > 0.0:
		clash_cooldown -= delta


func init_charging(fighter: Node3D, start_radius: float, visual_only: bool = false) -> void:
	owner_fighter = fighter
	is_active = true
	is_visual_only = visual_only
	if visual_only:
		collision_layer = 0
		collision_mask = 0
		monitoring = false
		monitorable = false
		if collision_shape:
			collision_shape.disabled = true
	else:
		monitoring = true
		monitorable = true
	set_snowball_radius(start_radius, 0.05)


func set_snowball_radius(new_radius: float, new_ratio: float) -> void:
	radius = new_radius
	charge_ratio = new_ratio
	if mesh_instance:
		mesh_instance.scale = Vector3.ONE * radius
	if not is_visual_only and collision_shape and collision_shape.shape is SphereShape3D:
		(collision_shape.shape as SphereShape3D).radius = maxf(0.28, radius * 1.08)


func roll_visual(dir: Vector3, dist: float) -> void:
	if dir.length_squared() > 0.001:
		move_dir = Vector3(dir.x, 0.0, dir.z).normalized()
	if mesh_instance == null or radius <= 0.01:
		return
	var roll_axis := Vector3.UP.cross(move_dir)
	if roll_axis.length_squared() > 0.001:
		mesh_instance.rotate(roll_axis.normalized(), dist / radius)


func dissolve() -> void:
	if not is_active:
		return
	is_active = false
	if charge_ratio > 0.15:
		SplashEffectsScript.spawn_snow_burst(get_parent(), global_position, clampf(0.45 + charge_ratio * 0.7, 0.45, 1.2))
	queue_free()


func _on_body_entered(body: Node3D) -> void:
	if is_visual_only or not is_active:
		return
	if body == owner_fighter:
		return
	if body.has_method("apply_knockback"):
		var push_dir := Vector3(body.global_position.x - global_position.x, 0.0, body.global_position.z - global_position.z)
		if push_dir.length_squared() < 0.01:
			push_dir = move_dir
		else:
			push_dir = (push_dir.normalized() * 0.65 + move_dir * 0.35).normalized()

		var curved := pow(clampf(charge_ratio, 0.0, 1.0), 2.0)
		var knockback_strength := lerpf(MIN_KNOCKBACK, MAX_KNOCKBACK, curved)
		body.call("apply_knockback", push_dir, knockback_strength, owner_fighter)

		var gm := get_tree().get_first_node_in_group("game_manager")
		if gm and gm.has_method("on_snowball_impact"):
			gm.call("on_snowball_impact", owner_fighter, body, charge_ratio)

		if owner_fighter != null and is_instance_valid(owner_fighter) and owner_fighter.has_method("on_snowball_hit_target"):
			owner_fighter.call("on_snowball_hit_target")

		_burst_and_free()


func _on_area_entered(area: Area3D) -> void:
	if is_visual_only or not is_active or clash_cooldown > 0.0:
		return
	if area is Snowball and area != self:
		var other := area as Snowball
		if other.is_visual_only or not other.is_active or other.clash_cooldown > 0.0 or other.owner_fighter == owner_fighter:
			return
		if get_instance_id() > other.get_instance_id():
			return

		var my_r := charge_ratio
		var other_r := other.charge_ratio
		var diff := absf(my_r - other_r)
		var clash_pos := (global_position + other.global_position) * 0.5

		if diff <= 0.06:
			_apply_clash_push(owner_fighter, other.global_position, 2.0, other.owner_fighter)
			_apply_clash_push(other.owner_fighter, global_position, 2.0, owner_fighter)
			_notify_owner_shattered(owner_fighter)
			_notify_owner_shattered(other.owner_fighter)
			_burst_and_free()
			other._burst_and_free()
		elif my_r > other_r:
			var remaining := maxf(0.05, my_r - other_r)
			var loser_kb := lerpf(MIN_KNOCKBACK, MAX_KNOCKBACK, pow(clampf(diff, 0.0, 1.0), 2.0))
			clash_cooldown = 0.25
			if owner_fighter != null and is_instance_valid(owner_fighter) and owner_fighter.has_method("shrink_snowball"):
				owner_fighter.call("shrink_snowball", remaining)
			_apply_clash_push(owner_fighter, other.global_position, 1.2, other.owner_fighter)
			_apply_clash_push(other.owner_fighter, global_position, loser_kb, owner_fighter)
			_notify_owner_shattered(other.owner_fighter)
			SplashEffectsScript.spawn_snow_burst(get_parent(), clash_pos, clampf(0.5 + other_r * 0.9, 0.5, 1.4))
			other._burst_and_free()
		else:
			var remaining := maxf(0.05, other_r - my_r)
			var loser_kb := lerpf(MIN_KNOCKBACK, MAX_KNOCKBACK, pow(clampf(diff, 0.0, 1.0), 2.0))
			other.clash_cooldown = 0.25
			if other.owner_fighter != null and is_instance_valid(other.owner_fighter) and other.owner_fighter.has_method("shrink_snowball"):
				other.owner_fighter.call("shrink_snowball", remaining)
			_apply_clash_push(other.owner_fighter, global_position, 1.2, owner_fighter)
			_apply_clash_push(owner_fighter, other.global_position, loser_kb, other.owner_fighter)
			_notify_owner_shattered(owner_fighter)
			SplashEffectsScript.spawn_snow_burst(get_parent(), clash_pos, clampf(0.5 + my_r * 0.9, 0.5, 1.4))
			_burst_and_free()


func _notify_owner_shattered(fighter: Node3D) -> void:
	if fighter != null and is_instance_valid(fighter) and fighter.has_method("on_snowball_hit_target"):
		fighter.call("on_snowball_hit_target")


func _apply_clash_push(fighter: Node3D, from_pos: Vector3, strength: float, attacker: Node3D) -> void:
	if fighter != null and is_instance_valid(fighter) and fighter.has_method("apply_knockback"):
		var recoil := Vector3(fighter.global_position.x - from_pos.x, 0.0, fighter.global_position.z - from_pos.z)
		fighter.call("apply_knockback", recoil, strength, attacker)


func _burst_and_free() -> void:
	if not is_active:
		return
	is_active = false
	SplashEffectsScript.spawn_snow_burst(get_parent(), global_position, clampf(0.6 + charge_ratio * 1.15, 0.6, 1.85))
	queue_free()

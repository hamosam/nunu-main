extends Node
class_name BotAI

var fighter: Fighter = null
var arena: IceArena = null

# Per-bot personality parameters
var desired_charge_ratio: float = 0.55
var strafe_sign: float = 1.0
var think_timer: float = 0.0
var roam_angle: float = 0.0
var target_fighter: Fighter = null


func _ready() -> void:
	fighter = get_parent() as Fighter
	desired_charge_ratio = randf_range(0.42, 0.85)
	strafe_sign = 1.0 if randf() > 0.5 else -1.0
	roam_angle = randf_range(0.0, TAU)
	think_timer = randf_range(0.05, 0.35)


func _physics_process(delta: float) -> void:
	if fighter == null or not fighter.is_alive or fighter.is_victory:
		return

	if arena == null:
		arena = get_tree().get_first_node_in_group("ice_arena") as IceArena

	think_timer -= delta
	if think_timer <= 0.0:
		think_timer = randf_range(0.18, 0.36)
		_pick_target()
		if randf() < 0.22:
			strafe_sign *= -1.0

	var pos_xz := Vector2(fighter.global_position.x, fighter.global_position.z)
	var dist_from_center := pos_xz.length()
	var safe_r := arena.get_safe_radius() if arena != null else 18.0

	# 1. Highest priority: retreat inward if near edge or on a warning/collapsing ring
	if dist_from_center > safe_r - 3.0:
		var inward := (-pos_xz).normalized()
		var tangent := Vector2(-inward.y, inward.x) * strafe_sign * 0.25
		fighter.input_move_dir = (inward + tangent).normalized()
		fighter.input_aim_dir = fighter.input_move_dir
		# Drop snowball if dangerously close to edge so we run back at full speed
		if fighter.is_charging and dist_from_center > safe_r - 1.5:
			fighter.input_charge_held = false
		return

	# 2. Avoid giant enemy rolling snowballs heading right at us if ours is smaller
	var dodge_dir := _compute_dodge_vector(pos_xz)
	if dodge_dir.length_squared() > 0.01:
		var test_pos := pos_xz + dodge_dir * 2.5
		if test_pos.length() < safe_r - 1.5:
			fighter.input_move_dir = dodge_dir
			fighter.input_aim_dir = dodge_dir
			return

	# 3. Roll snowball to grow it, then ram directly into the target!
	if target_fighter != null and is_instance_valid(target_fighter) and target_fighter.is_alive:
		var target_pos := Vector2(target_fighter.global_position.x, target_fighter.global_position.z)
		var lead_pos := target_pos + Vector2(target_fighter.velocity.x, target_fighter.velocity.z) * 0.18
		var to_target := lead_pos - pos_xz
		var dist_to_target := to_target.length()
		var dir_to_target := to_target / maxf(dist_to_target, 0.001)

		fighter.input_charge_held = true

		if fighter.charge_ratio >= desired_charge_ratio or dist_to_target < 3.8:
			# Charge straight into the target to ram them with the rolling snowball!
			var ram_dir := dir_to_target
			if (pos_xz + ram_dir * 2.0).length() > safe_r - 1.4:
				ram_dir = (-pos_xz).normalized()
			fighter.input_move_dir = ram_dir
			fighter.input_aim_dir = ram_dir
		else:
			# Curve/orbit while growing the snowball bigger before ramming
			var orbit := Vector2(-dir_to_target.y, dir_to_target.x) * strafe_sign
			var move_v := (dir_to_target * 0.55 + orbit * 0.72).normalized()
			if (pos_xz + move_v * 2.2).length() > safe_r - 2.0:
				move_v = (-pos_xz).normalized()
			fighter.input_move_dir = move_v
			fighter.input_aim_dir = move_v
	else:
		# Patrol around center
		roam_angle += delta * 0.9 * strafe_sign
		var patrol_pt := Vector2(cos(roam_angle), sin(roam_angle)) * minf(safe_r * 0.55, 7.0)
		var to_pt := patrol_pt - pos_xz
		fighter.input_move_dir = to_pt.normalized() if to_pt.length() > 0.5 else Vector2.ZERO
		fighter.input_aim_dir = fighter.input_move_dir
		fighter.input_charge_held = false


func _pick_target() -> void:
	var best: Fighter = null
	var best_score: float = INF
	var my_pos := Vector2(fighter.global_position.x, fighter.global_position.z)

	for node in get_tree().get_nodes_in_group("fighters"):
		if node == fighter or not (node is Fighter):
			continue
		var other := node as Fighter
		if not other.is_alive:
			continue
		var other_pos := Vector2(other.global_position.x, other.global_position.z)
		var dist := my_pos.distance_to(other_pos)
		var edge_bonus := other_pos.length() * 0.3
		var score := dist - edge_bonus
		if score < best_score:
			best_score = score
			best = other

	target_fighter = best


func _compute_dodge_vector(my_pos: Vector2) -> Vector2:
	for node in get_tree().get_nodes_in_group("rolling_snowballs"):
		if not is_instance_valid(node) or not (node is Snowball):
			continue
		var sb := node as Snowball
		if sb.owner_fighter == fighter:
			continue
		# Only dodge if enemy snowball is noticeably bigger than ours
		if sb.charge_ratio <= fighter.charge_ratio + 0.15:
			continue
		var sb_pos := Vector2(sb.global_position.x, sb.global_position.z)
		var to_me := my_pos - sb_pos
		var dist := to_me.length()
		if dist > 4.5 or dist < 0.2:
			continue
		var sb_dir := Vector2(sb.move_dir.x, sb.move_dir.z).normalized()
		if sb_dir.dot(to_me / dist) > 0.78:
			var perp := Vector2(-sb_dir.y, sb_dir.x)
			if perp.dot(to_me) < 0.0:
				perp = -perp
			return perp.normalized()
	return Vector2.ZERO

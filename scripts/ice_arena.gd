extends Node3D
class_name IceArena

signal ring_warning(ring_label: String)
signal ring_collapsed(ring_label: String)

const COLLAPSE_INTERVAL: float = 15.0
const WARNING_DURATION: float = 3.0
const RING_THICKNESS: float = 1.1
const RING_SEGMENTS: int = 36

# Concentric ring specs: inner -> outer
const RING_SPECS := [
	{"name": "CenterCore", "label": "중앙 코어", "inner": 0.0, "outer": 7.5, "color": Color(0.82, 0.93, 1.0), "collapsible": false},
	{"name": "MiddleRing", "label": "중간 링", "inner": 7.62, "outer": 14.0, "color": Color(0.60, 0.83, 0.96), "collapsible": true},
	{"name": "OuterRing", "label": "외곽 링", "inner": 14.12, "outer": 20.5, "color": Color(0.42, 0.72, 0.93), "collapsible": true},
]

var ring_bodies: Array[StaticBody3D] = []
var ring_materials: Array[StandardMaterial3D] = []
var ring_states: Array[int] = [] # 0 = intact, 1 = warning, 2 = collapsed

var active: bool = true
var is_remote_synced: bool = false
var arena_scale: float = 1.0
var collapse_timer: float = COLLAPSE_INTERVAL
var warning_ring_idx: int = -1
var warning_timer: float = 0.0


func _ready() -> void:
	_build_ocean()
	_build_rings()


func _build_ocean() -> void:
	var ocean := MeshInstance3D.new()
	ocean.name = "Ocean"
	var plane := PlaneMesh.new()
	plane.size = Vector2(320.0, 320.0)
	ocean.mesh = plane
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.06, 0.36, 0.66, 1.0)
	mat.roughness = 0.25
	mat.metallic = 0.08
	ocean.material_override = mat
	ocean.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ocean.position = Vector3(0.0, -0.85, 0.0)
	add_child(ocean)


func _build_rings() -> void:
	ring_bodies.clear()
	ring_materials.clear()
	ring_states.clear()

	for spec in RING_SPECS:
		var body := StaticBody3D.new()
		body.name = spec["name"]
		body.collision_layer = 1
		body.collision_mask = 0

		var mesh := _create_annulus_mesh(spec["inner"], spec["outer"], RING_THICKNESS, RING_SEGMENTS)
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

		var mat := StandardMaterial3D.new()
		mat.albedo_color = spec["color"]
		mat.roughness = 0.28
		mat.metallic = 0.04
		mi.material_override = mat
		body.add_child(mi)

		var col := CollisionShape3D.new()
		col.shape = mesh.create_trimesh_shape()
		body.add_child(col)

		add_child(body)
		ring_bodies.append(body)
		ring_materials.append(mat)
		ring_states.append(0)


func set_arena_scale(new_scale: float) -> void:
	arena_scale = clampf(new_scale, 1.0, 2.2)
	for body in ring_bodies:
		if is_instance_valid(body):
			body.scale = Vector3(arena_scale, 1.0, arena_scale)


func reset_arena() -> void:
	collapse_timer = COLLAPSE_INTERVAL
	warning_ring_idx = -1
	warning_timer = 0.0
	for i in range(ring_bodies.size()):
		ring_states[i] = 0
		var body := ring_bodies[i]
		if is_instance_valid(body):
			body.visible = true
			body.position.y = 0.0
			body.collision_layer = 1
			body.scale = Vector3(arena_scale, 1.0, arena_scale)
		var mat := ring_materials[i]
		if mat:
			mat.emission_enabled = false
			mat.albedo_color = RING_SPECS[i]["color"]


func _create_annulus_mesh(inner_r: float, outer_r: float, thickness: float, segments: int) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var y_top := 0.0
	var y_bot := -thickness

	for i in range(segments):
		var a0 := (float(i) / float(segments)) * TAU
		var a1 := (float(i + 1) / float(segments)) * TAU
		var c0 := cos(a0)
		var s0 := sin(a0)
		var c1 := cos(a1)
		var s1 := sin(a1)

		var o0_top := Vector3(c0 * outer_r, y_top, s0 * outer_r)
		var o1_top := Vector3(c1 * outer_r, y_top, s1 * outer_r)
		var o0_bot := Vector3(c0 * outer_r, y_bot, s0 * outer_r)
		var o1_bot := Vector3(c1 * outer_r, y_bot, s1 * outer_r)

		if inner_r <= 0.001:
			var center_top := Vector3(0.0, y_top, 0.0)
			st.set_normal(Vector3.UP)
			st.add_vertex(center_top)
			st.add_vertex(o0_top)
			st.add_vertex(o1_top)
		else:
			var i0_top := Vector3(c0 * inner_r, y_top, s0 * inner_r)
			var i1_top := Vector3(c1 * inner_r, y_top, s1 * inner_r)
			var i0_bot := Vector3(c0 * inner_r, y_bot, s0 * inner_r)
			var i1_bot := Vector3(c1 * inner_r, y_bot, s1 * inner_r)

			st.set_normal(Vector3.UP)
			st.add_vertex(i0_top)
			st.add_vertex(o0_top)
			st.add_vertex(o1_top)

			st.add_vertex(i0_top)
			st.add_vertex(o1_top)
			st.add_vertex(i1_top)

			var n_in0 := Vector3(-c0, 0.0, -s0)
			var n_in1 := Vector3(-c1, 0.0, -s1)
			st.set_normal(n_in0)
			st.add_vertex(i0_top)
			st.set_normal(n_in1)
			st.add_vertex(i1_top)
			st.set_normal(n_in1)
			st.add_vertex(i1_bot)

			st.set_normal(n_in0)
			st.add_vertex(i0_top)
			st.set_normal(n_in1)
			st.add_vertex(i1_bot)
			st.set_normal(n_in0)
			st.add_vertex(i0_bot)

		var n_out0 := Vector3(c0, 0.0, s0)
		var n_out1 := Vector3(c1, 0.0, s1)
		st.set_normal(n_out0)
		st.add_vertex(o0_top)
		st.set_normal(n_out0)
		st.add_vertex(o0_bot)
		st.set_normal(n_out1)
		st.add_vertex(o1_bot)

		st.set_normal(n_out0)
		st.add_vertex(o0_top)
		st.set_normal(n_out1)
		st.add_vertex(o1_bot)
		st.set_normal(n_out1)
		st.add_vertex(o1_top)

	return st.commit()


func _process(delta: float) -> void:
	if not active:
		return

	if warning_ring_idx != -1:
		if not is_remote_synced:
			warning_timer -= delta
		else:
			warning_timer = maxf(0.0, warning_timer - delta)
		_update_warning_visuals(warning_ring_idx)

		if not is_remote_synced and warning_timer <= 0.0:
			_sink_ring(warning_ring_idx)
			warning_ring_idx = -1
			collapse_timer = COLLAPSE_INTERVAL
		return

	if is_remote_synced:
		collapse_timer = maxf(0.0, collapse_timer - delta)
		return

	var next_idx := _find_next_collapsible_ring()
	if next_idx == -1:
		return

	collapse_timer -= delta
	if collapse_timer <= 0.0:
		warning_ring_idx = next_idx
		warning_timer = WARNING_DURATION
		ring_states[next_idx] = 1
		ring_warning.emit(RING_SPECS[next_idx]["label"])


func _update_warning_visuals(idx: int) -> void:
	if idx < 0 or idx >= ring_materials.size():
		return
	var pulse := 0.5 + 0.5 * sin(warning_timer * 18.0)
	var base_col: Color = RING_SPECS[idx]["color"]
	var mat := ring_materials[idx]
	mat.albedo_color = base_col.lerp(Color(1.0, 0.18, 0.18), 0.35 + pulse * 0.65)
	mat.emission_enabled = true
	mat.emission = Color(1.0, 0.15, 0.15)
	mat.emission_energy_multiplier = 0.25 + pulse * 0.55

	var body := ring_bodies[idx]
	body.position.y = sin(warning_timer * 45.0) * 0.04


func get_network_state() -> Array:
	var mask := 0
	for i in range(ring_states.size()):
		mask |= (ring_states[i] & 0x3) << (i * 2)
	return [warning_ring_idx, snappedf(warning_timer, 0.05), snappedf(collapse_timer, 0.05), mask]


func apply_network_state(data: Array) -> void:
	if data.size() < 4:
		return
	var new_w_idx: int = int(data[0])
	warning_timer = float(data[1])
	collapse_timer = float(data[2])
	var mask: int = int(data[3])

	for i in range(ring_states.size()):
		var st := (mask >> (i * 2)) & 0x3
		if st == 1 and ring_states[i] == 0:
			ring_states[i] = 1
			ring_warning.emit(RING_SPECS[i]["label"])
		elif st == 2 and ring_states[i] != 2:
			_sink_ring(i)

	warning_ring_idx = new_w_idx


func _find_next_collapsible_ring() -> int:
	for i in range(RING_SPECS.size() - 1, -1, -1):
		if RING_SPECS[i]["collapsible"] and ring_states[i] == 0:
			return i
	return -1


func _sink_ring(idx: int) -> void:
	ring_states[idx] = 2
	var body := ring_bodies[idx]
	body.collision_layer = 0
	var mat := ring_materials[idx]
	mat.emission_enabled = false
	mat.albedo_color = Color(0.75, 0.3, 0.3)

	ring_collapsed.emit(RING_SPECS[idx]["label"])

	var tw := body.create_tween()
	tw.tween_property(body, "position:y", -4.5, 1.35).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tw.tween_property(body, "visible", false, 0.0)


func get_safe_radius() -> float:
	for i in range(RING_SPECS.size() - 1, -1, -1):
		if ring_states[i] == 0:
			return float(RING_SPECS[i]["outer"]) * arena_scale
	return float(RING_SPECS[0]["outer"]) * arena_scale


func get_physical_radius() -> float:
	for i in range(RING_SPECS.size() - 1, -1, -1):
		if ring_states[i] != 2:
			return float(RING_SPECS[i]["outer"]) * arena_scale
	return float(RING_SPECS[0]["outer"]) * arena_scale


func get_next_collapse_info() -> Dictionary:
	if warning_ring_idx != -1:
		return {
			"state": "warning",
			"label": RING_SPECS[warning_ring_idx]["label"],
			"time": maxf(0.0, warning_timer),
		}
	var next_idx := _find_next_collapsible_ring()
	if next_idx == -1:
		return {
			"state": "final",
			"label": "최종 중앙 빙판",
			"time": 0.0,
		}
	return {
		"state": "countdown",
		"label": RING_SPECS[next_idx]["label"],
		"time": maxf(0.0, collapse_timer),
	}

extends Node
class_name SplashEffects

static var low_fx_mode: bool = false

static var _water_mesh: SphereMesh = null
static var _ripple_mesh: TorusMesh = null
static var _snow_mesh: SphereMesh = null


static func _get_water_mesh() -> SphereMesh:
	if _water_mesh == null:
		_water_mesh = SphereMesh.new()
		_water_mesh.radius = 0.35
		_water_mesh.height = 0.7
		_water_mesh.radial_segments = 6
		_water_mesh.rings = 3
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.albedo_color = Color(0.72, 0.93, 1.0, 0.95)
		_water_mesh.material = mat
	return _water_mesh


static func _get_ripple_mesh() -> TorusMesh:
	if _ripple_mesh == null:
		_ripple_mesh = TorusMesh.new()
		_ripple_mesh.inner_radius = 0.7
		_ripple_mesh.outer_radius = 1.0
		_ripple_mesh.rings = 16
		_ripple_mesh.ring_segments = 4
	return _ripple_mesh


static func _get_snow_mesh() -> SphereMesh:
	if _snow_mesh == null:
		_snow_mesh = SphereMesh.new()
		_snow_mesh.radius = 0.28
		_snow_mesh.height = 0.56
		_snow_mesh.radial_segments = 6
		_snow_mesh.rings = 3
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.albedo_color = Color(0.95, 0.98, 1.0, 1.0)
		_snow_mesh.material = mat
	return _snow_mesh


static func spawn_water_splash(parent: Node, pos: Vector3) -> void:
	if parent == null:
		return
	var particles := CPUParticles3D.new()
	particles.emitting = true
	particles.one_shot = true
	particles.explosiveness = 0.88
	particles.amount = 12 if low_fx_mode else 24
	particles.lifetime = 0.85
	particles.direction = Vector3(0.0, 1.0, 0.0)
	particles.spread = 38.0
	particles.initial_velocity_min = 5.5
	particles.initial_velocity_max = 10.5
	particles.gravity = Vector3(0.0, -19.0, 0.0)
	particles.scale_amount_min = 0.2
	particles.scale_amount_max = 0.55
	particles.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	particles.mesh = _get_water_mesh()

	parent.add_child(particles)
	particles.global_position = pos

	# Expanding white water ripple ring on the ocean surface
	var ring := MeshInstance3D.new()
	ring.mesh = _get_ripple_mesh()
	var ring_mat := StandardMaterial3D.new()
	ring_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	ring_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	ring_mat.albedo_color = Color(0.85, 0.97, 1.0, 0.85)
	ring.material_override = ring_mat
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(ring)
	ring.global_position = Vector3(pos.x, pos.y + 0.06, pos.z)
	ring.scale = Vector3(0.4, 0.1, 0.4)

	var tw := ring.create_tween()
	tw.tween_property(ring, "scale", Vector3(3.2, 0.1, 3.2), 0.7).set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_QUAD)
	tw.parallel().tween_property(ring_mat, "albedo_color:a", 0.0, 0.7)
	tw.tween_callback(ring.queue_free)

	var p_tw := particles.create_tween()
	p_tw.tween_interval(1.2)
	p_tw.tween_callback(particles.queue_free)


static func spawn_snow_burst(parent: Node, pos: Vector3, scale_mult: float = 1.0) -> void:
	if parent == null:
		return
	var particles := CPUParticles3D.new()
	particles.emitting = true
	particles.one_shot = true
	particles.explosiveness = 0.92
	particles.amount = 8 if low_fx_mode else 16
	particles.lifetime = 0.5
	particles.direction = Vector3(0.0, 0.6, 0.0)
	particles.spread = 75.0
	particles.initial_velocity_min = 3.0 * scale_mult
	particles.initial_velocity_max = 7.5 * scale_mult
	particles.gravity = Vector3(0.0, -14.0, 0.0)
	particles.scale_amount_min = 0.15 * scale_mult
	particles.scale_amount_max = 0.4 * scale_mult
	particles.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	particles.mesh = _get_snow_mesh()

	parent.add_child(particles)
	particles.global_position = pos

	var p_tw := particles.create_tween()
	p_tw.tween_interval(0.75)
	p_tw.tween_callback(particles.queue_free)

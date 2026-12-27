extends Node
class_name PlayerController

var fighter: Fighter = null
var camera: Camera3D = null
var hud: GameHUD = null


func _ready() -> void:
	fighter = get_parent() as Fighter


func _physics_process(_delta: float) -> void:
	if fighter == null or not fighter.is_alive or fighter.is_victory:
		return
	if camera == null:
		camera = get_viewport().get_camera_3d()
	if hud == null:
		var gm := get_tree().get_first_node_in_group("game_manager")
		if gm and gm.has_node("HUD"):
			hud = gm.get_node("HUD") as GameHUD

	# 0. Tablet / Touch virtual joystick & Roll button (highest priority when active)
	var touch_active := hud != null and hud.touch_controls_root != null and hud.touch_controls_root.visible
	var touch_dir := hud.touch_move_dir if touch_active else Vector2.ZERO
	var touch_roll := hud.touch_roll_held if touch_active else false

	# 1. Keyboard movement (WASD + Arrow keys)
	var key_dir := Vector2.ZERO
	if Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		key_dir.y -= 1.0
	if Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		key_dir.y += 1.0
	if Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		key_dir.x -= 1.0
	if Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		key_dir.x += 1.0
	if key_dir.length_squared() > 0.01:
		key_dir = key_dir.normalized()

	# 2. Mouse world projection onto y = 0 ice plane (desktop only; disabled while touch pad is active)
	var mouse_dir := Vector2.ZERO
	var mouse_dist := 0.0
	if not touch_active and camera != null:
		var mouse_pos := get_viewport().get_mouse_position()
		var ray_origin := camera.project_ray_origin(mouse_pos)
		var ray_dir := camera.project_ray_normal(mouse_pos)
		if absf(ray_dir.y) > 0.001:
			var t := -ray_origin.y / ray_dir.y
			if t > 0.0:
				var hit := ray_origin + ray_dir * t
				var delta_xz := Vector2(hit.x - fighter.global_position.x, hit.z - fighter.global_position.z)
				mouse_dist = delta_xz.length()
				if mouse_dist > 0.35:
					mouse_dir = delta_xz / mouse_dist

	var lmb_held := (not touch_active) and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
	var rmb_held := (not touch_active) and Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	var space_held := Input.is_key_pressed(KEY_SPACE)

	# 3. Combine touch, keyboard, and mouse cleanly
	if touch_dir.length_squared() > 0.01:
		fighter.input_move_dir = touch_dir
		fighter.input_aim_dir = touch_dir.normalized()
	elif key_dir.length_squared() > 0.01:
		fighter.input_move_dir = key_dir
		if lmb_held and mouse_dir.length_squared() > 0.01:
			fighter.input_aim_dir = mouse_dir
		else:
			fighter.input_aim_dir = key_dir
	elif (lmb_held or rmb_held) and mouse_dist > 0.85:
		fighter.input_move_dir = mouse_dir
		fighter.input_aim_dir = mouse_dir
	else:
		fighter.input_move_dir = Vector2.ZERO
		if mouse_dir.length_squared() > 0.01 and (lmb_held or space_held):
			fighter.input_aim_dir = mouse_dir
		else:
			fighter.input_aim_dir = Vector2.ZERO

	fighter.input_charge_held = touch_roll or space_held or lmb_held

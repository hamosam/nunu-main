extends CanvasLayer
class_name GameHUD

signal start_requested
signal multiplayer_requested
signal lobby_closed_requested
signal host_start_match_requested
signal restart_requested
signal title_requested

var top_hud_margin: MarginContainer
var hint_margin: MarginContainer

var alive_label: Label
var kills_label: Label
var collapse_label: Label
var collapse_panel: PanelContainer
var toast_label: Label
var toast_timer: float = 0.0

var title_layer: Control
var end_overlay: ColorRect
var end_title: Label
var end_stats: Label
var end_restart_btn: Button
var end_title_btn: Button

var victory_layer: Control
var victory_stats: Label
var victory_restart_btn: Button
var victory_title_btn: Button

var _is_multiplayer: bool = false
var _is_mp_host: bool = false
var _mp_unlocked: bool = false
var _showing_host_password: bool = false

const GAME_VERSION: String = "v1.2"
const MP_PASSWORD_SHA256: String = "806397523dcc6c0d891a57fa90329e3250e3af4d9c373ee6afe0a86cb9c56f0a"

# Multiplayer Lobby UI
var lobby_overlay: ColorRect
var lobby_status_label: Label
var lobby_password_box: VBoxContainer
var lobby_pass_input: LineEdit
var lobby_pass_error: Label
var lobby_entry_box: VBoxContainer
var lobby_room_box: VBoxContainer
var nick_input: LineEdit
var max_players_opt: OptionButton
var fill_bots_chk: CheckBox
var spectator_chk: CheckBox
var server_select_opt: OptionButton
var join_code_input: LineEdit
var _web_input_target: LineEdit = null
var _web_input_auto_submit_pw: bool = false
var _web_input_last_open_ms: int = 0

# Waiting room widgets
var room_code_label: Label
var room_server_label: Label
var room_count_label: Label
var room_players_grid: GridContainer
var room_start_btn: Button
var room_wait_label: Label

# Tablet / Touch controls state (read by PlayerController)
var touch_move_dir: Vector2 = Vector2.ZERO
var touch_roll_held: bool = false
var touch_controls_root: Control
var touch_toggle_btn: Button
var host_lobby_btn: Button
var joy_base: Control
var joy_knob: Control
var roll_btn_visual: PanelContainer
var roll_btn_label: Label
var _joy_touch_id: int = -1
var _roll_touch_id: int = -1
var _joy_center: Vector2 = Vector2.ZERO
const JOY_RADIUS: float = 68.0
const ROLL_RADIUS: float = 64.0
var _touch_ui_enabled: bool = false


func _ready() -> void:
	_build_ui()
	_connect_network_signals()


func _connect_network_signals() -> void:
	NetworkManager.status_changed.connect(_on_net_status_changed)
	NetworkManager.room_created.connect(_on_net_room_ready)
	NetworkManager.room_joined.connect(_on_net_room_ready)
	NetworkManager.lobby_updated.connect(_on_net_lobby_updated)
	NetworkManager.ping_updated.connect(_on_net_ping_updated)
	NetworkManager.room_closed.connect(_on_net_room_closed)


func _process(delta: float) -> void:
	if toast_timer > 0.0:
		toast_timer -= delta
		if toast_timer <= 0.0 and toast_label:
			toast_label.visible = false

	if _web_input_target != null and OS.has_feature("web"):
		var raw_res: Variant = JavaScriptBridge.eval("window.nunuPollInput ? window.nunuPollInput() : ''")
		if raw_res is String and not raw_res.is_empty():
			var parsed = JSON.parse_string(raw_res)
			var target := _web_input_target
			var submit_pw := _web_input_auto_submit_pw
			_web_input_target = null
			_web_input_auto_submit_pw = false
			if parsed is Dictionary and bool(parsed.get("ok", false)):
				target.text = String(parsed.get("value", ""))
				if submit_pw:
					_on_password_submit()


func _bind_web_native_input(field: LineEdit, title: String, placeholder: String, mode: String, max_len: int, auto_submit_pw: bool = false) -> void:
	if not OS.has_feature("web"):
		return
	# Prevent Godot's built-in Web IME / experimental virtual keyboard from stealing focus from our HTML modal
	field.focus_mode = Control.FOCUS_NONE
	field.virtual_keyboard_enabled = false
	field.gui_input.connect(func(event: InputEvent):
		var triggered := false
		if event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.button_index == MOUSE_BUTTON_LEFT and not mb.pressed:
				if Rect2(Vector2.ZERO, field.size).has_point(mb.position):
					triggered = true
		elif event is InputEventScreenTouch:
			var st := event as InputEventScreenTouch
			if not st.pressed:
				if Rect2(Vector2.ZERO, field.size).has_point(st.position):
					triggered = true
		if not triggered:
			return
		var now_ms := Time.get_ticks_msec()
		if now_ms - _web_input_last_open_ms < 250:
			return
		if _web_input_target != null:
			var is_open: Variant = JavaScriptBridge.eval("window.nunuIsInputOpen ? window.nunuIsInputOpen() : false")
			if bool(is_open):
				return
			_web_input_target = null
			_web_input_auto_submit_pw = false
		_web_input_last_open_ms = now_ms
		_web_input_target = field
		_web_input_auto_submit_pw = auto_submit_pw
		field.accept_event()
		var cur_val := "" if mode == "password" else field.text
		var js := "window.nunuOpenInput && window.nunuOpenInput(%s, %s, %s, %s, %d)" % [
			JSON.stringify(title),
			JSON.stringify(cur_val),
			JSON.stringify(placeholder),
			JSON.stringify(mode),
			max_len
		]
		JavaScriptBridge.eval(js)
	)


func _build_ui() -> void:
	_build_title_ui()
	_build_gameplay_hud()
	_build_touch_controls()
	_build_end_overlays()
	_build_multiplayer_lobby()


func _make_styled_button(text: String, bg: Color, hover: Color, pressed: Color, border: Color, font_size: int = 22, min_size: Vector2 = Vector2(200, 54)) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.custom_minimum_size = min_size
	btn.add_theme_font_size_override("font_size", font_size)

	var s_norm := StyleBoxFlat.new()
	s_norm.bg_color = bg
	s_norm.corner_radius_top_left = 12
	s_norm.corner_radius_top_right = 12
	s_norm.corner_radius_bottom_left = 12
	s_norm.corner_radius_bottom_right = 12
	s_norm.border_width_left = 2
	s_norm.border_width_right = 2
	s_norm.border_width_top = 2
	s_norm.border_width_bottom = 4
	s_norm.border_color = border
	btn.add_theme_stylebox_override("normal", s_norm)

	var s_hov := s_norm.duplicate() as StyleBoxFlat
	s_hov.bg_color = hover
	btn.add_theme_stylebox_override("hover", s_hov)

	var s_prs := s_norm.duplicate() as StyleBoxFlat
	s_prs.bg_color = pressed
	btn.add_theme_stylebox_override("pressed", s_prs)
	return btn


func _build_title_ui() -> void:
	title_layer = Control.new()
	title_layer.set_anchors_preset(Control.PRESET_FULL_RECT)
	title_layer.visible = true
	add_child(title_layer)

	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_LEFT_WIDE)
	margin.custom_minimum_size = Vector2(520, 0)
	margin.add_theme_constant_override("margin_left", 52)
	margin.add_theme_constant_override("margin_top", 36)
	margin.add_theme_constant_override("margin_bottom", 36)
	title_layer.add_child(margin)

	var vbox := VBoxContainer.new()
	vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	vbox.add_theme_constant_override("separation", 14)
	margin.add_child(vbox)

	var badge_pill := _make_pill(Color(0.08, 0.28, 0.52, 0.85))
	badge_pill.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	var badge := _make_label("빙판 위 데굴데굴 서바이벌 (최대 30인)", 18, Color(0.84, 0.96, 1.0))
	badge_pill.add_child(badge)
	vbox.add_child(badge_pill)

	var logo_vbox := VBoxContainer.new()
	logo_vbox.add_theme_constant_override("separation", -8)
	vbox.add_child(logo_vbox)

	var pre_title := _make_label("하모쌤의", 36, Color(1.0, 0.92, 0.42))
	pre_title.add_theme_constant_override("outline_size", 10)
	pre_title.add_theme_color_override("font_outline_color", Color(0.07, 0.24, 0.48, 0.98))
	pre_title.add_theme_constant_override("shadow_offset_x", 0)
	pre_title.add_theme_constant_override("shadow_offset_y", 4)
	pre_title.add_theme_color_override("font_shadow_color", Color(0.03, 0.12, 0.28, 0.6))
	logo_vbox.add_child(pre_title)

	var title_lbl := _make_label("눈덩이 대소동!", 64, Color(1.0, 1.0, 1.0))
	title_lbl.add_theme_constant_override("outline_size", 16)
	title_lbl.add_theme_color_override("font_outline_color", Color(0.08, 0.30, 0.60, 1.0))
	title_lbl.add_theme_constant_override("shadow_offset_x", 0)
	title_lbl.add_theme_constant_override("shadow_offset_y", 6)
	title_lbl.add_theme_color_override("font_shadow_color", Color(0.03, 0.14, 0.32, 0.65))
	logo_vbox.add_child(title_lbl)

	var sub_lbl := _make_label("눈덩이를 굴려 상대를 바다로 밀어내고\n빙판 위 최후의 1인이 되어보세요!", 20, Color(0.95, 0.98, 1.0))
	sub_lbl.add_theme_constant_override("outline_size", 6)
	sub_lbl.add_theme_color_override("font_outline_color", Color(0.05, 0.16, 0.32, 0.92))
	vbox.add_child(sub_lbl)

	var info_card := _make_pill(Color(0.05, 0.13, 0.24, 0.8))
	var info_vbox := VBoxContainer.new()
	info_vbox.add_theme_constant_override("separation", 5)
	info_card.add_child(info_vbox)
	info_vbox.add_child(_make_label("- 이동: WASD / 마우스 / 태블릿 조이스틱", 15, Color(0.88, 0.95, 1.0)))
	info_vbox.add_child(_make_label("- 눈덩이 굴리기: Space / 좌클릭 / 우측 버튼 홀드", 15, Color(0.88, 0.95, 1.0)))
	info_vbox.add_child(_make_label("- 15초마다 외곽 빙판이 붕괴합니다!", 15, Color(1.0, 0.85, 0.55)))
	vbox.add_child(info_card)

	var btn_col := VBoxContainer.new()
	btn_col.add_theme_constant_override("separation", 12)
	btn_col.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	vbox.add_child(btn_col)

	var start_btn := _make_styled_button(
		"싱글플레이 (봇 대전)",
		Color(0.14, 0.62, 0.96, 0.96),
		Color(0.24, 0.72, 1.0, 1.0),
		Color(0.08, 0.48, 0.82, 1.0),
		Color(0.72, 0.94, 1.0, 0.9),
		24,
		Vector2(310, 62)
	)
	start_btn.pressed.connect(func(): start_requested.emit())
	btn_col.add_child(start_btn)

	var mp_btn := _make_styled_button(
		"멀티플레이 (최대 30인)",
		Color(0.10, 0.66, 0.52, 0.96),
		Color(0.16, 0.76, 0.60, 1.0),
		Color(0.07, 0.52, 0.40, 1.0),
		Color(0.70, 1.0, 0.90, 0.9),
		24,
		Vector2(310, 62)
	)
	mp_btn.pressed.connect(func(): multiplayer_requested.emit())
	btn_col.add_child(mp_btn)

	# Bottom-right version badge on title screen
	var ver_margin := MarginContainer.new()
	ver_margin.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	ver_margin.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	ver_margin.grow_vertical = Control.GROW_DIRECTION_BEGIN
	ver_margin.add_theme_constant_override("margin_right", 20)
	ver_margin.add_theme_constant_override("margin_bottom", 16)
	title_layer.add_child(ver_margin)
	var ver_pill := _make_pill(Color(0.05, 0.14, 0.26, 0.75))
	var ver_lbl := _make_label("버전 " + GAME_VERSION, 15, Color(0.82, 0.94, 1.0))
	ver_pill.add_child(ver_lbl)
	ver_margin.add_child(ver_pill)


# =============================================================================
# Multiplayer Lobby Overlay (Tablet-Friendly, Clean & No Nested Scroll)
# =============================================================================

func _build_multiplayer_lobby() -> void:
	lobby_overlay = ColorRect.new()
	lobby_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	lobby_overlay.color = Color(0.02, 0.07, 0.14, 0.78)
	lobby_overlay.visible = false
	add_child(lobby_overlay)

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	lobby_overlay.add_child(center)

	var card := _make_pill(Color(0.06, 0.13, 0.23, 0.97))
	card.custom_minimum_size = Vector2(700, 480)
	center.add_child(card)

	var root_vbox := VBoxContainer.new()
	root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vbox.add_theme_constant_override("separation", 12)
	card.add_child(root_vbox)

	# Header
	var header := HBoxContainer.new()
	root_vbox.add_child(header)

	var title_lbl := _make_label("멀티플레이 로비 (최대 30인)", 24, Color(0.88, 0.97, 1.0))
	title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title_lbl)

	var close_btn := _make_styled_button(
		"X 닫기",
		Color(0.45, 0.18, 0.22, 0.9),
		Color(0.60, 0.24, 0.28, 1.0),
		Color(0.35, 0.12, 0.16, 1.0),
		Color(1.0, 0.65, 0.65, 0.6),
		16,
		Vector2(90, 40)
	)
	close_btn.pressed.connect(func(): lobby_closed_requested.emit())
	header.add_child(close_btn)

	# Live status bar
	var status_pill := _make_pill(Color(0.04, 0.09, 0.17, 0.9))
	lobby_status_label = _make_label("방 만들기 또는 방 코드 입력으로 바로 접속하세요 (자동 3중 서버 연결)", 15, Color(0.75, 0.92, 1.0))
	lobby_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status_pill.add_child(lobby_status_label)
	root_vbox.add_child(status_pill)

	# --- VIEW 0: HOST-ONLY PASSWORD GATE (Shown only when clicking Create Room) ---
	lobby_password_box = VBoxContainer.new()
	lobby_password_box.alignment = BoxContainer.ALIGNMENT_CENTER
	lobby_password_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	lobby_password_box.add_theme_constant_override("separation", 16)
	lobby_password_box.visible = false
	root_vbox.add_child(lobby_password_box)

	var pw_card := _make_pill(Color(0.08, 0.18, 0.30, 0.92))
	pw_card.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	pw_card.custom_minimum_size = Vector2(460, 260)
	lobby_password_box.add_child(pw_card)

	var pw_vbox := VBoxContainer.new()
	pw_vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	pw_vbox.add_theme_constant_override("separation", 14)
	pw_card.add_child(pw_vbox)

	var pw_title := _make_label("방 만들기 비밀번호", 24, Color(1.0, 0.92, 0.45))
	pw_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	pw_vbox.add_child(pw_title)

	var pw_sub := _make_label("방장(선생님) 비밀번호를 입력해 주세요.", 16, Color(0.86, 0.95, 1.0))
	pw_sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	pw_vbox.add_child(pw_sub)

	lobby_pass_input = LineEdit.new()
	lobby_pass_input.placeholder_text = "비밀번호 입력"
	lobby_pass_input.secret = true
	lobby_pass_input.virtual_keyboard_enabled = true
	lobby_pass_input.alignment = HORIZONTAL_ALIGNMENT_CENTER
	lobby_pass_input.custom_minimum_size = Vector2(320, 50)
	lobby_pass_input.add_theme_font_size_override("font_size", 22)
	lobby_pass_input.text_submitted.connect(func(_t): _on_password_submit())
	_bind_web_native_input(lobby_pass_input, "방 만들기 비밀번호", "비밀번호 입력", "password", 24, true)
	pw_vbox.add_child(lobby_pass_input)

	lobby_pass_error = _make_label("", 15, Color(1.0, 0.45, 0.45))
	lobby_pass_error.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lobby_pass_error.visible = false
	pw_vbox.add_child(lobby_pass_error)

	var pw_btn_row := HBoxContainer.new()
	pw_btn_row.alignment = BoxContainer.ALIGNMENT_CENTER
	pw_btn_row.add_theme_constant_override("separation", 12)
	pw_vbox.add_child(pw_btn_row)

	var pw_back_btn := _make_styled_button(
		"돌아가기",
		Color(0.32, 0.36, 0.44, 0.92),
		Color(0.42, 0.48, 0.58, 1.0),
		Color(0.24, 0.28, 0.36, 1.0),
		Color(0.76, 0.84, 0.94, 0.7),
		18,
		Vector2(130, 50)
	)
	pw_back_btn.pressed.connect(func():
		_showing_host_password = false
		refresh_lobby_view()
	)
	pw_btn_row.add_child(pw_back_btn)

	var pw_btn := _make_styled_button(
		"확인 및 방 만들기",
		Color(0.10, 0.66, 0.52, 0.96),
		Color(0.16, 0.76, 0.60, 1.0),
		Color(0.07, 0.52, 0.40, 1.0),
		Color(0.70, 1.0, 0.90, 0.9),
		18,
		Vector2(200, 50)
	)
	pw_btn.pressed.connect(_on_password_submit)
	pw_btn_row.add_child(pw_btn)

	# --- VIEW 1: ENTRY (Create / Join) ---
	lobby_entry_box = VBoxContainer.new()
	lobby_entry_box.add_theme_constant_override("separation", 12)
	root_vbox.add_child(lobby_entry_box)

	var nick_row := HBoxContainer.new()
	nick_row.add_theme_constant_override("separation", 10)
	lobby_entry_box.add_child(nick_row)
	nick_row.add_child(_make_label("내 닉네임:", 18, Color(0.92, 0.97, 1.0)))
	nick_input = LineEdit.new()
	nick_input.text = "플레이어%d" % randi_range(10, 99)
	nick_input.max_length = 14
	nick_input.virtual_keyboard_enabled = true
	nick_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	nick_input.custom_minimum_size = Vector2(220, 44)
	nick_input.add_theme_font_size_override("font_size", 18)
	_bind_web_native_input(nick_input, "내 닉네임 입력", "한글/영문 닉네임", "text", 14, false)
	nick_row.add_child(nick_input)

	var split_hbox := HBoxContainer.new()
	split_hbox.add_theme_constant_override("separation", 14)
	lobby_entry_box.add_child(split_hbox)

	# Left card: Create Room
	var create_card := _make_pill(Color(0.08, 0.18, 0.30, 0.9))
	create_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	split_hbox.add_child(create_card)

	var create_vbox := VBoxContainer.new()
	create_vbox.add_theme_constant_override("separation", 10)
	create_card.add_child(create_vbox)
	create_vbox.add_child(_make_label("방 만들기 (방장)", 20, Color(1.0, 0.92, 0.55)))

	var cap_row := HBoxContainer.new()
	cap_row.add_theme_constant_override("separation", 8)
	create_vbox.add_child(cap_row)
	cap_row.add_child(_make_label("최대 인원:", 16, Color(0.88, 0.95, 1.0)))
	max_players_opt = OptionButton.new()
	max_players_opt.add_item("8명 (기본)", 8)
	max_players_opt.add_item("16명 (중형)", 16)
	max_players_opt.add_item("24명 (대형)", 24)
	max_players_opt.add_item("30명 (학급 전체)", 30)
	max_players_opt.selected = 0
	max_players_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	max_players_opt.add_theme_font_size_override("font_size", 16)
	cap_row.add_child(max_players_opt)

	var srv_row := HBoxContainer.new()
	srv_row.add_theme_constant_override("separation", 8)
	create_vbox.add_child(srv_row)
	srv_row.add_child(_make_label("연결 서버:", 16, Color(0.88, 0.95, 1.0)))
	server_select_opt = OptionButton.new()
	server_select_opt.add_item("자동 (443 / 백업 우회)", -1)
	server_select_opt.add_item("서버 1 (443 기본)", 0)
	server_select_opt.add_item("서버 2 (백업 A)", 1)
	server_select_opt.add_item("서버 3 (백업 B)", 2)
	server_select_opt.selected = 0
	server_select_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	server_select_opt.add_theme_font_size_override("font_size", 15)
	srv_row.add_child(server_select_opt)

	fill_bots_chk = CheckBox.new()
	fill_bots_chk.text = "빈 자리 봇(AI)으로 자동 채우기"
	fill_bots_chk.button_pressed = true
	fill_bots_chk.add_theme_font_size_override("font_size", 15)
	create_vbox.add_child(fill_bots_chk)

	spectator_chk = CheckBox.new()
	spectator_chk.text = "방장 관전 모드 (선생님 PC 추천)"
	spectator_chk.button_pressed = false
	spectator_chk.add_theme_font_size_override("font_size", 15)
	create_vbox.add_child(spectator_chk)

	var create_btn := _make_styled_button(
		"방 만들기",
		Color(0.14, 0.62, 0.96, 0.96),
		Color(0.24, 0.72, 1.0, 1.0),
		Color(0.08, 0.48, 0.82, 1.0),
		Color(0.72, 0.94, 1.0, 0.9),
		20,
		Vector2(0, 52)
	)
	create_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	create_btn.pressed.connect(_on_create_room_pressed)
	create_vbox.add_child(create_btn)

	# Right card: Join Room
	var join_card := _make_pill(Color(0.08, 0.18, 0.30, 0.9))
	join_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	split_hbox.add_child(join_card)

	var join_vbox := VBoxContainer.new()
	join_vbox.add_theme_constant_override("separation", 12)
	join_card.add_child(join_vbox)
	join_vbox.add_child(_make_label("방 코드로 입장", 20, Color(0.55, 0.96, 0.82)))

	join_code_input = LineEdit.new()
	join_code_input.placeholder_text = "숫자 4자리 (예: 4829)"
	join_code_input.max_length = 6
	join_code_input.virtual_keyboard_enabled = true
	join_code_input.custom_minimum_size = Vector2(0, 52)
	join_code_input.alignment = HORIZONTAL_ALIGNMENT_CENTER
	join_code_input.add_theme_font_size_override("font_size", 24)
	_bind_web_native_input(join_code_input, "방 코드 입력", "숫자 4자리 (예: 4829)", "code", 6, false)
	join_vbox.add_child(join_code_input)

	var join_hint := _make_label("방장 화면에 표시된 방 코드를\n그대로 입력하면 자동 입장합니다.", 15, Color(0.76, 0.88, 0.96))
	join_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	join_vbox.add_child(join_hint)

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	join_vbox.add_child(spacer)

	var join_btn := _make_styled_button(
		"입장하기",
		Color(0.10, 0.66, 0.52, 0.96),
		Color(0.16, 0.76, 0.60, 1.0),
		Color(0.07, 0.52, 0.40, 1.0),
		Color(0.70, 1.0, 0.90, 0.9),
		20,
		Vector2(0, 52)
	)
	join_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	join_btn.pressed.connect(_on_join_room_pressed)
	join_vbox.add_child(join_btn)

	# --- VIEW 2: WAITING ROOM (Dedicated Tablet-Friendly Scrollable 2-Column List) ---
	lobby_room_box = VBoxContainer.new()
	lobby_room_box.add_theme_constant_override("separation", 12)
	lobby_room_box.visible = false
	root_vbox.add_child(lobby_room_box)

	var room_banner := _make_pill(Color(0.08, 0.22, 0.38, 0.95))
	lobby_room_box.add_child(room_banner)
	var banner_hbox := HBoxContainer.new()
	banner_hbox.add_theme_constant_override("separation", 12)
	room_banner.add_child(banner_hbox)

	var code_col := VBoxContainer.new()
	code_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	banner_hbox.add_child(code_col)
	room_code_label = _make_label("방 코드: 0000", 30, Color(1.0, 0.94, 0.45))
	code_col.add_child(room_code_label)
	room_server_label = _make_label("연결 서버: 서버 1", 15, Color(0.78, 0.94, 1.0))
	code_col.add_child(room_server_label)

	var copy_btn := _make_styled_button(
		"코드 복사",
		Color(0.18, 0.48, 0.76, 0.95),
		Color(0.26, 0.58, 0.88, 1.0),
		Color(0.12, 0.36, 0.62, 1.0),
		Color(0.7, 0.9, 1.0, 0.8),
		16,
		Vector2(118, 46)
	)
	copy_btn.pressed.connect(_on_copy_room_code)
	banner_hbox.add_child(copy_btn)

	room_count_label = _make_label("참가자 (1 / 8명)", 18, Color(0.92, 0.97, 1.0))
	lobby_room_box.add_child(room_count_label)

	var list_panel := _make_pill(Color(0.04, 0.10, 0.18, 0.9))
	list_panel.custom_minimum_size = Vector2(0, 230)
	lobby_room_box.add_child(list_panel)

	var list_scroll := ScrollContainer.new()
	list_scroll.custom_minimum_size = Vector2(0, 208)
	list_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	list_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	list_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	list_scroll.scroll_deadzone = 8
	list_panel.add_child(list_scroll)

	room_players_grid = GridContainer.new()
	room_players_grid.columns = 2
	room_players_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	room_players_grid.add_theme_constant_override("h_separation", 20)
	room_players_grid.add_theme_constant_override("v_separation", 8)
	list_scroll.add_child(room_players_grid)

	var room_btn_row := HBoxContainer.new()
	room_btn_row.alignment = BoxContainer.ALIGNMENT_CENTER
	room_btn_row.add_theme_constant_override("separation", 14)
	lobby_room_box.add_child(room_btn_row)

	room_start_btn = _make_styled_button(
		"게임 시작!",
		Color(0.14, 0.66, 0.42, 0.96),
		Color(0.20, 0.78, 0.50, 1.0),
		Color(0.10, 0.52, 0.32, 1.0),
		Color(0.72, 1.0, 0.85, 0.9),
		22,
		Vector2(240, 56)
	)
	room_start_btn.pressed.connect(func(): host_start_match_requested.emit())
	room_btn_row.add_child(room_start_btn)

	room_wait_label = _make_label("방장이 게임을 시작할 때까지 대기 중...", 18, Color(0.88, 0.95, 1.0))
	room_wait_label.visible = false
	room_btn_row.add_child(room_wait_label)

	var leave_btn := _make_styled_button(
		"방 나가기",
		Color(0.45, 0.20, 0.24, 0.9),
		Color(0.58, 0.26, 0.30, 1.0),
		Color(0.35, 0.14, 0.18, 1.0),
		Color(1.0, 0.65, 0.65, 0.6),
		18,
		Vector2(140, 56)
	)
	leave_btn.pressed.connect(_on_leave_room_pressed)
	room_btn_row.add_child(leave_btn)


func set_lobby_visible(vis: bool) -> void:
	if not vis:
		_showing_host_password = false
	if lobby_overlay:
		lobby_overlay.visible = vis
	if vis:
		refresh_lobby_view()
	elif OS.has_feature("web"):
		_web_input_target = null
		_web_input_auto_submit_pw = false
		JavaScriptBridge.eval("window.nunuCloseInput && window.nunuCloseInput()")


func prefill_room_code(code: String) -> void:
	if join_code_input:
		join_code_input.text = code


func refresh_lobby_view() -> void:
	if lobby_entry_box == null or lobby_room_box == null:
		return
	var in_room := NetworkManager.is_in_room
	if in_room:
		_showing_host_password = false
		if lobby_password_box:
			lobby_password_box.visible = false
		lobby_entry_box.visible = false
		lobby_room_box.visible = true
		_update_waiting_room_ui(NetworkManager.current_lobby)
		return

	if _showing_host_password and not _mp_unlocked:
		if lobby_password_box:
			lobby_password_box.visible = true
		lobby_entry_box.visible = false
		lobby_room_box.visible = false
		if lobby_pass_error:
			lobby_pass_error.visible = false
		if lobby_pass_input:
			lobby_pass_input.text = ""
			if not OS.has_feature("web"):
				lobby_pass_input.grab_focus()
		return

	if lobby_password_box:
		lobby_password_box.visible = false
	lobby_entry_box.visible = true
	lobby_room_box.visible = false


func _on_password_submit() -> void:
	if lobby_pass_input == null:
		return
	var entered := lobby_pass_input.text.strip_edges()
	if entered.sha256_text() == MP_PASSWORD_SHA256:
		_mp_unlocked = true
		_showing_host_password = false
		if lobby_pass_error:
			lobby_pass_error.visible = false
		refresh_lobby_view()
		_on_create_room_pressed()
	else:
		if lobby_pass_error:
			lobby_pass_error.text = "비밀번호가 올바르지 않습니다. 다시 입력해 주세요."
			lobby_pass_error.visible = true
		lobby_pass_input.text = ""
		if not OS.has_feature("web"):
			lobby_pass_input.grab_focus()


func _on_create_room_pressed() -> void:
	if not _mp_unlocked:
		_showing_host_password = true
		refresh_lobby_view()
		return
	var max_p := max_players_opt.get_selected_id()
	var srv_idx := server_select_opt.get_selected_id()
	NetworkManager.create_room(
		nick_input.text,
		max_p,
		fill_bots_chk.button_pressed,
		spectator_chk.button_pressed,
		srv_idx
	)


func _on_join_room_pressed() -> void:
	var srv_idx := server_select_opt.get_selected_id()
	NetworkManager.join_room(join_code_input.text, nick_input.text, srv_idx)


func _on_copy_room_code() -> void:
	DisplayServer.clipboard_set(NetworkManager.full_room_code)
	_on_net_status_changed("방 코드 %s 가 클립보드에 복사되었습니다!" % NetworkManager.full_room_code, false)


func _on_leave_room_pressed() -> void:
	NetworkManager.leave_room(false)
	refresh_lobby_view()
	_on_net_status_changed("방에서 나왔습니다.", false)


func _on_net_status_changed(msg: String, is_error: bool) -> void:
	if lobby_status_label:
		lobby_status_label.text = msg
		lobby_status_label.add_theme_color_override(
			"font_color",
			Color(1.0, 0.48, 0.48) if is_error else Color(0.75, 0.94, 1.0)
		)


func _on_net_room_ready(_full_code: String, lobby: Dictionary) -> void:
	refresh_lobby_view()
	_update_waiting_room_ui(lobby)


func _on_net_lobby_updated(lobby: Dictionary) -> void:
	_update_waiting_room_ui(lobby)


func _on_net_ping_updated(ms: int) -> void:
	if room_server_label and NetworkManager.is_in_room:
		room_server_label.text = "연결 서버: %s  (핑 %dms)" % [NetworkManager.active_server_label, ms]


func _on_net_room_closed(reason: String) -> void:
	refresh_lobby_view()
	if not reason.is_empty():
		_on_net_status_changed(reason, true)


func _update_waiting_room_ui(lobby: Dictionary) -> void:
	if lobby.is_empty():
		return
	var players: Array = lobby.get("players", [])
	var max_p: int = int(lobby.get("max_players", 8))
	var fill_bots: bool = bool(lobby.get("fill_bots", true))
	var spec: bool = bool(lobby.get("host_spectator", false))

	if room_code_label:
		room_code_label.text = "방 코드: %s" % NetworkManager.full_room_code
	if room_server_label:
		var ping_txt := ("  (핑 %dms)" % NetworkManager.ping_ms) if NetworkManager.ping_ms > 0 else ""
		room_server_label.text = "연결 서버: %s%s" % [NetworkManager.active_server_label, ping_txt]
	if room_count_label:
		var bot_txt := "봇 채우기 ON" if fill_bots else "봇 없음"
		var spec_txt := " / 방장 관전" if spec else ""
		room_count_label.text = "참가자: %d / %d명  (%s%s)" % [players.size(), max_p, bot_txt, spec_txt]

	if room_players_grid:
		for c in room_players_grid.get_children():
			c.queue_free()
		for i in range(players.size()):
			var p: Dictionary = players[i]
			var pname := String(p.get("name", "플레이어"))
			var is_h := bool(p.get("host", false))
			var is_me := String(p.get("id", "")) == NetworkManager.my_peer_id
			var tag := ""
			if is_h:
				tag += " [방장]"
			if is_me:
				tag += " (나)"
			var lbl := _make_label("%d. %s%s" % [i + 1, pname, tag], 17, Color(1.0, 0.94, 0.55) if is_me else Color(0.90, 0.96, 1.0))
			lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			lbl.mouse_filter = Control.MOUSE_FILTER_PASS
			room_players_grid.add_child(lbl)

	if room_start_btn:
		room_start_btn.visible = NetworkManager.is_host
	if room_wait_label:
		room_wait_label.visible = not NetworkManager.is_host


# =============================================================================
# Gameplay HUD & Touch Controls
# =============================================================================

func _build_gameplay_hud() -> void:
	top_hud_margin = MarginContainer.new()
	top_hud_margin.set_anchors_preset(Control.PRESET_TOP_WIDE)
	top_hud_margin.add_theme_constant_override("margin_left", 20)
	top_hud_margin.add_theme_constant_override("margin_right", 20)
	top_hud_margin.add_theme_constant_override("margin_top", 16)
	add_child(top_hud_margin)

	var top_hbox := HBoxContainer.new()
	top_hbox.alignment = BoxContainer.ALIGNMENT_CENTER
	top_hbox.add_theme_constant_override("separation", 18)
	top_hud_margin.add_child(top_hbox)

	var alive_pill := _make_pill(Color(0.06, 0.14, 0.24, 0.82))
	alive_label = _make_label("생존자: 8 / 8", 22, Color(0.88, 0.96, 1.0))
	alive_pill.add_child(alive_label)
	top_hbox.add_child(alive_pill)

	var kills_pill := _make_pill(Color(0.06, 0.14, 0.24, 0.82))
	kills_label = _make_label("풍덩: 0", 22, Color(1.0, 0.88, 0.42))
	kills_pill.add_child(kills_label)
	top_hbox.add_child(kills_pill)

	collapse_panel = _make_pill(Color(0.06, 0.14, 0.24, 0.82))
	collapse_label = _make_label("다음 붕괴: 15s", 22, Color(0.7, 0.92, 1.0))
	collapse_panel.add_child(collapse_label)
	top_hbox.add_child(collapse_panel)

	toast_label = _make_label("", 26, Color(1.0, 0.96, 0.72))
	toast_label.set_anchors_preset(Control.PRESET_CENTER_TOP)
	toast_label.position = Vector2(-260, 88)
	toast_label.custom_minimum_size = Vector2(520, 44)
	toast_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	toast_label.add_theme_constant_override("outline_size", 6)
	toast_label.add_theme_color_override("font_outline_color", Color(0.04, 0.08, 0.14, 0.95))
	toast_label.visible = false
	add_child(toast_label)

	hint_margin = MarginContainer.new()
	hint_margin.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	hint_margin.grow_vertical = Control.GROW_DIRECTION_BEGIN
	hint_margin.add_theme_constant_override("margin_left", 18)
	hint_margin.add_theme_constant_override("margin_right", 18)
	hint_margin.add_theme_constant_override("margin_bottom", 14)
	add_child(hint_margin)

	var hint_center := CenterContainer.new()
	hint_margin.add_child(hint_center)

	var hint_pill := _make_pill(Color(0.04, 0.1, 0.18, 0.78))
	var hint_lbl := _make_label("이동: WASD / 방향키 / 마우스   |   눈덩이 굴려 밀어내기: Space 또는 좌클릭 홀드", 15, Color(0.88, 0.95, 1.0))
	hint_pill.add_child(hint_lbl)
	hint_center.add_child(hint_pill)


func _build_end_overlays() -> void:
	end_overlay = ColorRect.new()
	end_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	end_overlay.color = Color(0.02, 0.07, 0.14, 0.65)
	end_overlay.visible = false
	add_child(end_overlay)

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	end_overlay.add_child(center)

	var card := _make_pill(Color(0.07, 0.14, 0.24, 0.94))
	card.custom_minimum_size = Vector2(460, 270)
	center.add_child(card)

	var vbox := VBoxContainer.new()
	vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	vbox.add_theme_constant_override("separation", 18)
	card.add_child(vbox)

	end_title = _make_label("바다로 탈락!", 40, Color(0.55, 0.85, 1.0))
	end_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vbox.add_child(end_title)

	end_stats = _make_label("순위: 1 / 8   |   풍덩: 0", 22, Color(0.9, 0.96, 1.0))
	end_stats.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vbox.add_child(end_stats)

	var btn_row := HBoxContainer.new()
	btn_row.alignment = BoxContainer.ALIGNMENT_CENTER
	btn_row.add_theme_constant_override("separation", 14)
	vbox.add_child(btn_row)

	end_restart_btn = Button.new()
	end_restart_btn.text = "다시 시작 (R)"
	end_restart_btn.custom_minimum_size = Vector2(190, 50)
	end_restart_btn.add_theme_font_size_override("font_size", 20)
	end_restart_btn.pressed.connect(func(): restart_requested.emit())
	btn_row.add_child(end_restart_btn)

	end_title_btn = Button.new()
	end_title_btn.text = "시작 화면"
	end_title_btn.custom_minimum_size = Vector2(140, 50)
	end_title_btn.add_theme_font_size_override("font_size", 20)
	end_title_btn.pressed.connect(func(): title_requested.emit())
	btn_row.add_child(end_title_btn)

	# Non-blocking Victory HUD
	victory_layer = Control.new()
	victory_layer.set_anchors_preset(Control.PRESET_FULL_RECT)
	victory_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	victory_layer.visible = false
	add_child(victory_layer)

	var v_top := MarginContainer.new()
	v_top.set_anchors_preset(Control.PRESET_TOP_WIDE)
	v_top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v_top.add_theme_constant_override("margin_top", 72)
	victory_layer.add_child(v_top)

	var v_top_center := CenterContainer.new()
	v_top_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v_top.add_child(v_top_center)

	var v_banner := _make_pill(Color(0.06, 0.14, 0.24, 0.86))
	var v_vbox := VBoxContainer.new()
	v_vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	v_vbox.add_theme_constant_override("separation", 6)
	v_banner.add_child(v_vbox)

	var v_title := _make_label("최후의 승리!", 38, Color(1.0, 0.9, 0.32))
	v_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v_vbox.add_child(v_title)

	victory_stats = _make_label("최종 순위: #1 / 8   |   풍덩 수: 0", 20, Color(0.92, 0.97, 1.0))
	victory_stats.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v_vbox.add_child(victory_stats)
	v_top_center.add_child(v_banner)

	var v_bot := MarginContainer.new()
	v_bot.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	v_bot.grow_vertical = Control.GROW_DIRECTION_BEGIN
	v_bot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v_bot.add_theme_constant_override("margin_bottom", 62)
	victory_layer.add_child(v_bot)

	var v_bot_center := CenterContainer.new()
	v_bot_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	v_bot.add_child(v_bot_center)

	var v_btn_row := HBoxContainer.new()
	v_btn_row.alignment = BoxContainer.ALIGNMENT_CENTER
	v_btn_row.add_theme_constant_override("separation", 14)
	v_bot_center.add_child(v_btn_row)

	victory_restart_btn = Button.new()
	victory_restart_btn.text = "다시 시작 (R)"
	victory_restart_btn.custom_minimum_size = Vector2(190, 50)
	victory_restart_btn.add_theme_font_size_override("font_size", 20)
	victory_restart_btn.pressed.connect(func(): restart_requested.emit())
	v_btn_row.add_child(victory_restart_btn)

	victory_title_btn = Button.new()
	victory_title_btn.text = "시작 화면"
	victory_title_btn.custom_minimum_size = Vector2(140, 50)
	victory_title_btn.add_theme_font_size_override("font_size", 20)
	victory_title_btn.pressed.connect(func(): title_requested.emit())
	v_btn_row.add_child(victory_title_btn)


func set_multiplayer_context(is_mp: bool, is_host: bool) -> void:
	_is_multiplayer = is_mp
	_is_mp_host = is_host
	if host_lobby_btn:
		host_lobby_btn.visible = is_mp and is_host and (top_hud_margin != null and top_hud_margin.visible)
	if end_restart_btn:
		end_restart_btn.visible = (not is_mp) or is_host
		end_restart_btn.text = "전원 로비로 복귀" if is_mp else "다시 시작 (R)"
	if victory_restart_btn:
		victory_restart_btn.visible = (not is_mp) or is_host
		victory_restart_btn.text = "전원 로비로 복귀" if is_mp else "다시 시작 (R)"
	if end_title_btn:
		end_title_btn.text = "방 나가기" if is_mp else "시작 화면"
	if victory_title_btn:
		victory_title_btn.text = "방 나가기" if is_mp else "시작 화면"


func _build_touch_controls() -> void:
	var toggle_margin := MarginContainer.new()
	toggle_margin.set_anchors_preset(Control.PRESET_TOP_RIGHT)
	toggle_margin.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	toggle_margin.add_theme_constant_override("margin_right", 18)
	toggle_margin.add_theme_constant_override("margin_top", 16)
	add_child(toggle_margin)

	var top_right_row := HBoxContainer.new()
	top_right_row.add_theme_constant_override("separation", 10)
	toggle_margin.add_child(top_right_row)

	host_lobby_btn = _make_styled_button(
		"로비로 복귀",
		Color(0.84, 0.50, 0.12, 0.94),
		Color(0.95, 0.60, 0.18, 1.0),
		Color(0.68, 0.38, 0.08, 1.0),
		Color(1.0, 0.88, 0.62, 0.9),
		16,
		Vector2(124, 40)
	)
	host_lobby_btn.focus_mode = Control.FOCUS_NONE
	host_lobby_btn.visible = false
	host_lobby_btn.pressed.connect(func(): restart_requested.emit())
	top_right_row.add_child(host_lobby_btn)

	touch_toggle_btn = Button.new()
	touch_toggle_btn.text = "터치패드"
	touch_toggle_btn.custom_minimum_size = Vector2(106, 40)
	touch_toggle_btn.add_theme_font_size_override("font_size", 16)
	touch_toggle_btn.focus_mode = Control.FOCUS_NONE
	touch_toggle_btn.pressed.connect(_on_toggle_touch_ui)
	top_right_row.add_child(touch_toggle_btn)

	touch_controls_root = Control.new()
	touch_controls_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	touch_controls_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(touch_controls_root)

	joy_base = Control.new()
	joy_base.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	joy_base.grow_vertical = Control.GROW_DIRECTION_BEGIN
	joy_base.offset_left = 44
	joy_base.offset_bottom = -44
	joy_base.offset_right = 44 + JOY_RADIUS * 2.0
	joy_base.offset_top = -44 - JOY_RADIUS * 2.0
	joy_base.mouse_filter = Control.MOUSE_FILTER_IGNORE
	touch_controls_root.add_child(joy_base)

	var base_circle := Panel.new()
	base_circle.set_anchors_preset(Control.PRESET_FULL_RECT)
	base_circle.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var base_sb := StyleBoxFlat.new()
	base_sb.bg_color = Color(0.06, 0.16, 0.28, 0.42)
	base_sb.border_color = Color(0.7, 0.92, 1.0, 0.65)
	base_sb.border_width_left = 3
	base_sb.border_width_right = 3
	base_sb.border_width_top = 3
	base_sb.border_width_bottom = 3
	base_sb.corner_radius_top_left = int(JOY_RADIUS)
	base_sb.corner_radius_top_right = int(JOY_RADIUS)
	base_sb.corner_radius_bottom_left = int(JOY_RADIUS)
	base_sb.corner_radius_bottom_right = int(JOY_RADIUS)
	base_circle.add_theme_stylebox_override("panel", base_sb)
	joy_base.add_child(base_circle)

	joy_knob = Panel.new()
	var knob_r := 30.0
	joy_knob.size = Vector2(knob_r * 2.0, knob_r * 2.0)
	joy_knob.position = Vector2(JOY_RADIUS - knob_r, JOY_RADIUS - knob_r)
	joy_knob.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var knob_sb := StyleBoxFlat.new()
	knob_sb.bg_color = Color(0.72, 0.94, 1.0, 0.85)
	knob_sb.corner_radius_top_left = int(knob_r)
	knob_sb.corner_radius_top_right = int(knob_r)
	knob_sb.corner_radius_bottom_left = int(knob_r)
	knob_sb.corner_radius_bottom_right = int(knob_r)
	joy_knob.add_theme_stylebox_override("panel", knob_sb)
	joy_base.add_child(joy_knob)

	roll_btn_visual = PanelContainer.new()
	roll_btn_visual.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	roll_btn_visual.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	roll_btn_visual.grow_vertical = Control.GROW_DIRECTION_BEGIN
	roll_btn_visual.offset_right = -44
	roll_btn_visual.offset_bottom = -44
	roll_btn_visual.offset_left = -44 - ROLL_RADIUS * 2.0
	roll_btn_visual.offset_top = -44 - ROLL_RADIUS * 2.0
	roll_btn_visual.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var roll_sb := StyleBoxFlat.new()
	roll_sb.bg_color = Color(0.12, 0.56, 0.92, 0.72)
	roll_sb.border_color = Color(0.85, 0.97, 1.0, 0.9)
	roll_sb.border_width_left = 4
	roll_sb.border_width_right = 4
	roll_sb.border_width_top = 4
	roll_sb.border_width_bottom = 4
	roll_sb.corner_radius_top_left = int(ROLL_RADIUS)
	roll_sb.corner_radius_top_right = int(ROLL_RADIUS)
	roll_sb.corner_radius_bottom_left = int(ROLL_RADIUS)
	roll_sb.corner_radius_bottom_right = int(ROLL_RADIUS)
	roll_btn_visual.add_theme_stylebox_override("panel", roll_sb)
	touch_controls_root.add_child(roll_btn_visual)

	roll_btn_label = _make_label("눈 굴리기\n(홀드)", 20, Color(1.0, 1.0, 1.0))
	roll_btn_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	roll_btn_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	roll_btn_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	roll_btn_visual.add_child(roll_btn_label)

	_touch_ui_enabled = DisplayServer.is_touchscreen_available() or OS.has_feature("web_android") or OS.has_feature("web_ios") or OS.has_feature("mobile")
	touch_controls_root.visible = false


func _on_toggle_touch_ui() -> void:
	_touch_ui_enabled = not _touch_ui_enabled
	if touch_controls_root and top_hud_margin and top_hud_margin.visible:
		touch_controls_root.visible = _touch_ui_enabled
		if hint_margin:
			hint_margin.visible = not _touch_ui_enabled
	if not _touch_ui_enabled:
		_reset_touch_input()


func _reset_touch_input() -> void:
	_joy_touch_id = -1
	_roll_touch_id = -1
	touch_move_dir = Vector2.ZERO
	touch_roll_held = false
	_update_joy_knob(Vector2.ZERO)
	_update_roll_visual(false)


func _input(event: InputEvent) -> void:
	if event is InputEventScreenTouch and not _touch_ui_enabled:
		_touch_ui_enabled = true
		if top_hud_margin and top_hud_margin.visible and touch_controls_root:
			touch_controls_root.visible = true
			if hint_margin:
				hint_margin.visible = false

	if touch_controls_root == null or not touch_controls_root.visible:
		return

	if event is InputEventScreenTouch:
		var te := event as InputEventScreenTouch
		var vp_size := get_viewport().get_visible_rect().size
		if te.pressed:
			var roll_center := roll_btn_visual.get_global_rect().get_center()
			if te.position.distance_to(roll_center) <= ROLL_RADIUS * 1.45 and _roll_touch_id == -1:
				_roll_touch_id = te.index
				touch_roll_held = true
				_update_roll_visual(true)
			elif te.position.x < vp_size.x * 0.55 and _joy_touch_id == -1:
				_joy_touch_id = te.index
				_joy_center = joy_base.get_global_rect().get_center()
				_update_joystick_from_pos(te.position)
		else:
			if te.index == _roll_touch_id:
				_roll_touch_id = -1
				touch_roll_held = false
				_update_roll_visual(false)
			elif te.index == _joy_touch_id:
				_joy_touch_id = -1
				touch_move_dir = Vector2.ZERO
				_update_joy_knob(Vector2.ZERO)

	elif event is InputEventScreenDrag:
		var de := event as InputEventScreenDrag
		if de.index == _joy_touch_id:
			_update_joystick_from_pos(de.position)


func _update_joystick_from_pos(pos: Vector2) -> void:
	var delta := pos - _joy_center
	var dist := delta.length()
	if dist < 8.0:
		touch_move_dir = Vector2.ZERO
		_update_joy_knob(Vector2.ZERO)
		return
	var clamped := delta.limit_length(JOY_RADIUS)
	touch_move_dir = clamped / JOY_RADIUS
	_update_joy_knob(clamped)


func _update_joy_knob(offset: Vector2) -> void:
	if joy_knob == null:
		return
	var knob_r := 30.0
	joy_knob.position = Vector2(JOY_RADIUS - knob_r, JOY_RADIUS - knob_r) + offset


func _update_roll_visual(pressed: bool) -> void:
	if roll_btn_visual == null:
		return
	var sb := roll_btn_visual.get_theme_stylebox("panel") as StyleBoxFlat
	if sb:
		sb.bg_color = Color(0.28, 0.80, 1.0, 0.92) if pressed else Color(0.12, 0.56, 0.92, 0.72)


func set_title_mode(is_title: bool) -> void:
	if title_layer:
		title_layer.visible = is_title
	if top_hud_margin:
		top_hud_margin.visible = not is_title
	if touch_toggle_btn:
		touch_toggle_btn.visible = not is_title
	if host_lobby_btn:
		host_lobby_btn.visible = (not is_title) and _is_multiplayer and _is_mp_host
	if touch_controls_root:
		touch_controls_root.visible = (not is_title) and _touch_ui_enabled
	if hint_margin:
		hint_margin.visible = (not is_title) and (not _touch_ui_enabled)
	if is_title:
		_reset_touch_input()
		if end_overlay:
			end_overlay.visible = false
		if victory_layer:
			victory_layer.visible = false
		if toast_label:
			toast_label.visible = false


func _make_pill(bg_color: Color) -> PanelContainer:
	var panel := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg_color
	sb.corner_radius_top_left = 12
	sb.corner_radius_top_right = 12
	sb.corner_radius_bottom_left = 12
	sb.corner_radius_bottom_right = 12
	sb.content_margin_left = 16
	sb.content_margin_right = 16
	sb.content_margin_top = 10
	sb.content_margin_bottom = 10
	sb.border_width_left = 2
	sb.border_width_right = 2
	sb.border_width_top = 2
	sb.border_width_bottom = 2
	sb.border_color = Color(0.55, 0.82, 1.0, 0.35)
	panel.add_theme_stylebox_override("panel", sb)
	return panel


func _make_label(text: String, font_size: int, color: Color) -> Label:
	var lbl := Label.new()
	lbl.text = text
	lbl.add_theme_font_size_override("font_size", font_size)
	lbl.add_theme_color_override("font_color", color)
	return lbl


func update_stats(alive: int, total: int, player_kills: int) -> void:
	if alive_label:
		alive_label.text = "생존자: %d / %d" % [alive, total]
	if kills_label:
		kills_label.text = "풍덩: %d" % player_kills


func update_collapse(info: Dictionary) -> void:
	if collapse_label == null or collapse_panel == null:
		return
	var sb := collapse_panel.get_theme_stylebox("panel") as StyleBoxFlat
	match info.get("state", "countdown"):
		"warning":
			collapse_label.text = "[경고] %s 붕괴 임박! (%.1fs)" % [info["label"], info["time"]]
			collapse_label.add_theme_color_override("font_color", Color(1.0, 0.35, 0.35))
			if sb:
				sb.border_color = Color(1.0, 0.25, 0.25, 0.9)
		"final":
			collapse_label.text = "최종 중앙 빙판"
			collapse_label.add_theme_color_override("font_color", Color(1.0, 0.85, 0.45))
			if sb:
				sb.border_color = Color(1.0, 0.8, 0.3, 0.6)
		_:
			collapse_label.text = "%s 붕괴까지: %ds" % [info["label"], int(ceil(info["time"]))]
			collapse_label.add_theme_color_override("font_color", Color(0.72, 0.93, 1.0))
			if sb:
				sb.border_color = Color(0.55, 0.82, 1.0, 0.35)


func show_toast(msg: String, duration: float = 2.2) -> void:
	if toast_label == null:
		return
	toast_label.text = msg
	toast_label.visible = true
	toast_timer = duration


func show_end_screen(victory: bool, rank: int, total: int, kills: int, custom_title: String = "") -> void:
	_reset_touch_input()
	if touch_controls_root:
		touch_controls_root.visible = false
	var guest_wait_hint := "\n방장이 로비로 복귀하면 자동으로 대기실로 이동합니다." if (_is_multiplayer and not _is_mp_host) else ""
	if victory:
		if end_overlay:
			end_overlay.visible = false
		if victory_layer:
			victory_layer.visible = true
		if victory_stats:
			victory_stats.text = "최종 순위: #%d / %d   |   풍덩 수: %d%s" % [rank, total, kills, guest_wait_hint]
	else:
		if victory_layer:
			victory_layer.visible = false
		if end_overlay:
			end_overlay.visible = true
		if end_title:
			end_title.text = custom_title if not custom_title.is_empty() else "바다로 탈락!"
			end_title.add_theme_color_override("font_color", Color(1.0, 0.9, 0.35) if not custom_title.is_empty() else Color(0.55, 0.85, 1.0))
		if end_stats:
			end_stats.text = "최종 순위: #%d / %d   |   풍덩 수: %d%s" % [rank, total, kills, guest_wait_hint]

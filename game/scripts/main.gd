extends Control
## Witch Trials: the screen layout, the title intro, and the glue between the parts.
##
##   +---------------------------+-----------+
##   |                           | GI's eyes |  <- the exact small picture sent to GI
##   |        the game           | keys held |  <- lit while GI holds them
##   |                           | mouse     |
##   +---------------------------+ form      |
##   |  ORDER TO GI: "..."       | stats     |
##   +---------------------------+-----------+
##
## Only the game area is sent to GI, never the panels, so the panels cannot
## confuse it.
##
## Keys for you: click to grab the mouse, Esc to let it go, F5 to restart.
## With no GI bridge running you can play it yourself.
##
## Test options (after "--" on the command line):
##   --stage=N        start at step N (0 is the start)
##   --shot=PATH      save a picture of the window, then quit
##   --wait=SECONDS   how long to wait before that picture (default 3)
##   --no-gi          do not look for the GI bridge

const World = preload("res://scripts/world.gd")
const Player = preload("res://scripts/player.gd")
const Director = preload("res://scripts/director.gd")

const GAME_W := 1440
const GAME_H := 810
const PANEL_W := 480
const SCREEN_H := 1080
const REPLAY_SECONDS := 8
const INTRO_SECONDS := 6.0
const TITLE_GOLD := Color(1.0, 0.84, 0.55)

# The title intro plays once per launch, not again on each replay.
static var _intro_done := false
## "guided" (the game's orders steer GI) or "you" (only your voice does).
## Static, so F5 and the replay after a win keep it; M goes back to the menu.
static var _mode := ""

const BG := Color(0.07, 0.07, 0.1)
const CARD := Color(0.12, 0.12, 0.17)
const TEXT := Color(0.93, 0.93, 0.96)
const MUTED := Color(0.6, 0.62, 0.7)
const LIT := Color(0.3, 0.85, 1.0)
const WITCH_PLUM := Color(0.075, 0.035, 0.12, 0.94)
const WITCH_GOLD := Color(0.88, 0.66, 0.28)
const WITCH_GREEN := Color(0.33, 1.0, 0.57)
const SPLIT_NAMES := ["Yellow Door", "Green Troll", "Red Broom", "Blue Ring 1", "Blue Ring 2",
	"Blue Ring 3", "Blue Ring 4", "Blue Ring 5", "Purple Platform", "Brown Door", "Wall Hole",
	"Blue Lantern", "Green Potion", "Red Lantern", "Yellow Portal"]
const PB_SPLITS := [4.0, 9.0, 12.0, 15.0, 18.0, 21.0, 24.0, 27.0, 29.0, 31.0, 34.0, 36.0, 37.5, 39.0, 40.0]

# GI key name -> the key on your keyboard, so you can play too.
const KEY_CODES := {
	"KeyW": KEY_W, "KeyA": KEY_A, "KeyS": KEY_S, "KeyD": KEY_D,
	"ArrowUp": KEY_UP, "ArrowDown": KEY_DOWN, "ArrowLeft": KEY_LEFT, "ArrowRight": KEY_RIGHT,
	"Space": KEY_SPACE, "ShiftLeft": KEY_SHIFT,
}
# The key boxes shown in the panel: label, GI key name.
const KEY_BOXES := [
	["W", "KeyW"], ["A", "KeyA"], ["S", "KeyS"], ["D", "KeyD"],
	["SPACE", "Space"], ["SHIFT", "ShiftLeft"], ["CLICK", "MouseLeft"],
]
const FORM_HINTS := [
	"WITCH  -  run, jump, click casts a spell",
	"BROOM  -  fly: Space up, Shift down",
	"CAT  -  small and quick, climbs walls",
]

var world: Node3D
var player: CharacterBody3D
var link: Node
var director: Node
var _voice: Node
var _mic_on := false
var _mic_button: Button
var _ptt_held := false   # push-to-talk: hold V to speak an order

var _game_view: SubViewport
var _eyes_texture: ImageTexture
var _eyes: TextureRect
var _key_boxes := {}
var _mouse_dot: Panel
var _mouse_motion := Vector2.ZERO
var _status: Label
var _stats: Label
var _form: Label
var _order: Label
var _step: Label
var _banner: Label
var _run_timer: Label
var _run_progress: ProgressBar
var _split_timer: Label
var _split_rows: Array[Label] = []
var _run_elapsed := 0.0
var _segment_started := 0.0
var _run_active := false
var _waiting_to_move := false    # the clock starts when the hero first moves
var _start_spot := Vector3.ZERO
var _run_step := 0
var _run_total := 1
var _has_started_split := false
var _frame_clock := 0.0
var _options := {}
var _crosshair: Control
var _menu: Control


func _ready() -> void:
	_options = _read_options()
	if _options.has("duel"):
		# The duel is its own scene, with one link per wizard: the shared one steps aside.
		GI.enabled = false
		get_tree().change_scene_to_file.call_deferred("res://duel.tscn")
		return
	if _options.has("coop"):
		# The co-op castle is its own scene too, with one GI link per witch.
		GI.enabled = false
		get_tree().change_scene_to_file.call_deferred("res://coop.tscn")
		return
	_build_layout()

	world = World.new()
	_game_view.add_child(world)
	player = Player.new()
	player.is_down = _is_down
	player.position = Vector3(0, 0.1, 6)
	world.add_child(player)
	player.cast_spell.connect(world.spawn_bolt)

	# The shared link (an autoload) outlives this scene, so a restart keeps the GI session.
	link = GI
	link.enabled = not _options.has("no-gi")
	link.button.connect(_on_gi_button)
	link.moved.connect(_on_gi_moved)
	link.status_changed.connect(_on_status)
	link.hello_received.connect(_on_new_gi)
	if link.live:
		_status.text = "GI connected"

	director = Director.new()
	add_child(director)
	director.setup(world, player, link)
	director.order_changed.connect(_on_order)
	director.form_changed.connect(_on_form)
	director.finished.connect(_on_finished)
	_build_crosshair()
	_on_form(player.form)
	var stage := int(_options.get("stage", "0"))
	director._go_home(director.steps[stage])   # start facing the way to go
	if _options.has("mode"):
		_mode = "you" if str(_options["mode"]) in ["you", "voice"] else "guided"
	elif _options.has("menu"):
		_mode = ""                         # --menu: always open on the menu
	elif _mode == "" and (_options.has("shot") or stage != 0):
		_mode = "guided"
	if _mode == "":
		_show_menu.call_deferred(stage)
	else:
		_start_mode(stage)

	# Voice steering: game/voice_steer.py sends spoken orders over UDP.
	_voice = preload("res://scripts/voice.gd").new()
	add_child(_voice)
	_voice.heard.connect(_on_voice)
	_voice.set_mic(_mic_on)

	if _options.has("shot"):
		_take_test_shot(str(_options["shot"]), float(_options.get("wait", "3")))


## The main menu, over the game picture: pick who tells GI what to do.
func _show_menu(stage: int) -> void:
	player.frozen_for = INF
	_crosshair.visible = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_order.text = "Choose a mode"
	_step.text = "MAIN MENU"
	var menu := ColorRect.new()
	menu.color = Color(0.03, 0.02, 0.06, 0.82)
	menu.size = Vector2(GAME_W, GAME_H)
	add_child(menu)
	var title := _label("WITCH TRIALS", 110, TITLE_GOLD, menu, Vector2(0, 120), GAME_W)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_color_override("font_outline_color", Color(0.15, 0.08, 0.02))
	title.add_theme_constant_override("outline_size", 16)
	var sub := _label("played live by General Intuition", 30, Color(0.95, 0.9, 0.82), menu, Vector2(0, 260), GAME_W)
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var choices := [
		["guided", "GUIDED", "The game tells GI each step: \"Run to the yellow door\" ..."],
		["you", "YOU TALK", "No game orders. Hold V and tell GI what to do yourself."],
	]
	for i in choices.size():
		var pick: String = choices[i][0]
		var button := Button.new()
		button.text = choices[i][1]
		button.position = Vector2(GAME_W / 2.0 - 260, 360 + i * 170)
		button.size = Vector2(520, 96)
		button.add_theme_font_size_override("font_size", 44)
		button.pressed.connect(func():
			menu.queue_free()
			_mode = pick
			_start_mode(stage))
		menu.add_child(button)
		var hint := _label(choices[i][2], 24, Color(0.8, 0.8, 0.88), menu, Vector2(0, 462 + i * 170), GAME_W)
		hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var keys := _label("1 or 2 picks a mode    -    M comes back here", 20, MUTED, menu, Vector2(0, GAME_H - 60), GAME_W)
	keys.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_menu = menu


## Start the level in the chosen mode (after the menu, or straight away on F5).
func _start_mode(stage: int) -> void:
	_menu = null
	director.speak = _mode != "you"
	_crosshair.visible = true
	player.frozen_for = 0.0
	if _mode == "you":
		link.steer("")                 # clear any order left from guided play
	var want_intro := _options.has("intro") or (not _intro_done and stage == 0 and not _options.has("shot"))
	if want_intro:
		_play_intro(stage)
	else:
		director.start(stage)


## The opening: the camera swoops down over the castle to the witch while the
## title "Witch Trials" fades in and out. The witch waits, and GI gets no
## orders, until it ends.
func _play_intro(stage: int) -> void:
	_intro_done = true
	player.frozen_for = INTRO_SECONDS + 1.0
	var cam := Camera3D.new()
	cam.fov = 60
	world.add_child(cam)
	var end_view: Transform3D = player.camera.global_transform
	var start_view := Transform3D(Basis(), end_view.origin + Vector3(-30, 38, 46))
	start_view = start_view.looking_at(player.global_position + Vector3(25, 0, -20), Vector3.UP)
	cam.global_transform = start_view
	cam.current = true

	var shade := ColorRect.new()
	shade.color = Color(0, 0, 0, 1)
	shade.size = Vector2(GAME_W, GAME_H)
	add_child(shade)
	var title := _label("WITCH TRIALS", 120, TITLE_GOLD, self, Vector2(0, 280), GAME_W)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_color_override("font_outline_color", Color(0.15, 0.08, 0.02))
	title.add_theme_constant_override("outline_size", 18)
	title.add_theme_color_override("font_shadow_color", Color(1.0, 0.6, 0.2, 0.6))
	title.add_theme_constant_override("shadow_offset_x", 0)
	title.add_theme_constant_override("shadow_offset_y", 0)
	title.add_theme_constant_override("shadow_outline_size", 40)
	title.pivot_offset = Vector2(GAME_W / 2.0, 70)
	title.modulate.a = 0.0
	title.scale = Vector2(0.85, 0.85)
	var sub := _label("a magical trial, played live by General Intuition", 30, Color(0.95, 0.9, 0.82), self, Vector2(0, 440), GAME_W)
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sub.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	sub.add_theme_constant_override("outline_size", 8)
	sub.modulate.a = 0.0
	_crosshair.visible = false

	var t := create_tween().set_parallel(true)
	t.tween_property(shade, "color:a", 0.0, 1.2)
	t.tween_property(cam, "global_transform", end_view, INTRO_SECONDS).set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	t.tween_property(title, "modulate:a", 1.0, 1.2).set_delay(0.6)
	t.tween_property(title, "scale", Vector2(1, 1), 3.0).set_delay(0.6).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	t.tween_property(sub, "modulate:a", 1.0, 1.0).set_delay(1.6)
	t.tween_property(title, "modulate:a", 0.0, 0.8).set_delay(INTRO_SECONDS - 1.2)
	t.tween_property(sub, "modulate:a", 0.0, 0.8).set_delay(INTRO_SECONDS - 1.2)
	await get_tree().create_timer(INTRO_SECONDS).timeout
	player.camera.current = true
	cam.queue_free()
	shade.queue_free()
	title.queue_free()
	sub.queue_free()
	player.frozen_for = 0.0
	director.start(stage)


## A crosshair drawn INSIDE the game picture, so GI sees it too. It sits where
## the spell's straight path is 15 m ahead, so a target under it gets hit.
func _build_crosshair() -> void:
	var layer := CanvasLayer.new()
	_game_view.add_child(layer)
	_crosshair = Control.new()
	layer.add_child(_crosshair)
	for colour_and_size in [[Color(0, 0, 0, 0.7), 8.0], [Color(1, 1, 1, 0.95), 4.0]]:
		var colour: Color = colour_and_size[0]
		var thick: float = colour_and_size[1]
		var arm := 22.0 + (thick - 4.0)
		for r in [Rect2(-arm - 8, -thick / 2, arm, thick), Rect2(8, -thick / 2, arm, thick),
				Rect2(-thick / 2, -arm - 8, thick, arm), Rect2(-thick / 2, 8, thick, arm)]:
			var bar := ColorRect.new()
			bar.color = colour
			bar.position = r.position
			bar.size = r.size
			bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
			_crosshair.add_child(bar)
	var dot := ColorRect.new()
	dot.color = Color(1, 1, 1, 0.95)
	dot.position = Vector2(-3, -3)
	dot.size = Vector2(6, 6)
	_crosshair.add_child(dot)


func _read_options() -> Dictionary:
	var found := {}
	for arg in OS.get_cmdline_user_args():
		var text: String = arg.trim_prefix("--")
		if "=" in text:
			found[text.get_slice("=", 0)] = text.get_slice("=", 1)
		else:
			found[text] = true
	return found


## Is a key held, by GI or by you? Uses GI's key names, e.g. "KeyW".
func _is_down(key_name: String) -> bool:
	if link and link.held.has(key_name):
		return true
	if key_name == "MouseLeft":
		return Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
	if KEY_CODES.has(key_name):
		return Input.is_physical_key_pressed(KEY_CODES[key_name])
	return false


func _on_gi_button(key_name: String, pressed: bool) -> void:
	if key_name == "MouseLeft" and pressed:
		player.cast()


func _on_gi_moved(dx: float, dy: float) -> void:
	player.look(dx, dy)
	_mouse_motion += Vector2(dx, dy)


func _input(event: InputEvent) -> void:
	if _menu != null and event is InputEventMouseButton:
		return                             # the menu's buttons take the clicks
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		else:
			player.cast()
	elif event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		player.look(event.relative.x, event.relative.y)
		_mouse_motion += event.relative
	elif event is InputEventKey and event.physical_keycode == KEY_V and not event.echo:
		# Push-to-talk: the sidecar records while V is down and sends on release.
		_ptt_held = event.pressed
		if _voice != null:
			_voice.set_ptt(_ptt_held)
		_update_mic_button()
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.physical_keycode == KEY_ESCAPE:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		elif event.physical_keycode == KEY_F5:
			get_tree().reload_current_scene()
		elif event.physical_keycode == KEY_R and _menu == null:
			_reset()
		elif event.physical_keycode == KEY_M:
			_open_menu()
		elif _menu != null and event.physical_keycode in [KEY_1, KEY_2]:
			var buttons := _menu.find_children("*", "Button", false, false)
			buttons[0 if event.physical_keycode == KEY_1 else 1].pressed.emit()


func _process(delta: float) -> void:
	# Keep the crosshair on the spell's path; show it only while the hero can cast.
	if _crosshair and player.camera.current:
		var aim: Vector3 = player.aim_point()
		var can_cast: bool = player.form == Player.Form.WIZARD and not player.camera.is_position_behind(aim)
		_crosshair.visible = can_cast
		if can_cast:
			_crosshair.position = player.camera.unproject_position(aim)
	if _waiting_to_move:
		var moved := player.global_position - _start_spot
		moved.y = 0.0
		if moved.length() > 0.3:       # GI (or you) has set off: start the clock
			_waiting_to_move = false
			_run_active = true
	if _run_active:
		_run_elapsed += delta
		if _run_timer:
			_run_timer.text = "✦  %02d:%02d.%d" % [int(_run_elapsed) / 60, int(_run_elapsed) % 60, int(fmod(_run_elapsed, 1.0) * 10.0)]
		_update_split_display()
	# Grab the game picture at GI's frame rate (20 a second), shrink it to
	# GI's size, send it, and show that same picture in the panel.
	_frame_clock += delta
	var every: float = 1.0 / maxf(link.fps, 1.0)
	if _frame_clock >= every:
		_frame_clock = fmod(_frame_clock, every)
		var picture := _game_view.get_texture().get_image()
		picture.resize(link.width, link.height, Image.INTERPOLATE_BILINEAR)
		picture.convert(Image.FORMAT_RGB8)
		link.send_frame(picture)
		if _eyes_texture == null or _eyes_texture.get_size() != Vector2(picture.get_size()):
			_eyes_texture = ImageTexture.create_from_image(picture)
			_eyes.texture = _eyes_texture
		else:
			_eyes_texture.update(picture)

	for key_name in _key_boxes:
		var box: Panel = _key_boxes[key_name]
		var by_gi: bool = link.held.has(key_name)
		var style: StyleBoxFlat = box.get_theme_stylebox("panel")
		style.bg_color = LIT if by_gi else (Color(0.55, 0.55, 0.6) if _is_down(key_name) else CARD)
		var label: Label = box.get_child(0)
		label.add_theme_color_override("font_color", BG if (by_gi or _is_down(key_name)) else MUTED)

	# The mouse dot shows which way the mouse moved just now, then drifts back.
	_mouse_motion = _mouse_motion.lerp(Vector2.ZERO, clampf(6.0 * delta, 0.0, 1.0))
	var push := _mouse_motion.limit_length(60.0)
	_mouse_dot.position = Vector2(70, 50) + push - Vector2(9, 9)

	var mode := "GI is playing" if link.live else "you are playing"
	_stats.text = "%s\npicture %dx%d at %d fps\nframes sent %d   actions %d" % [
		mode, link.width, link.height, int(link.fps), link.frames_sent, link.actions_seen]


func _on_status(text: String) -> void:
	_status.text = text


func _exit_tree() -> void:
	# The link outlives this scene: let go of it before the next round connects again.
	if link == null:
		return
	for connection in [[link.button, _on_gi_button], [link.moved, _on_gi_moved], [link.status_changed, _on_status], [link.hello_received, _on_new_gi]]:
		if connection[0].is_connected(connection[1]):
			connection[0].disconnect(connection[1])


func _on_voice(text: String) -> void:
	# voice.gd lets a line through only with the MIC on or push-to-talk (V) held.
	link.steer(text)
	director.hold(5.0)   # the spoken order rules briefly; step changes still speak at once
	_order.text = "\"%s\"" % text


## Back to the main menu (keeps the GI session; pick a mode to play again).
func _open_menu() -> void:
	if _menu != null:
		return
	_mode = ""
	link.steer("")
	get_tree().reload_current_scene()


## Restart the level from step 1 in the same mode, with a brand-new GI: the
## old session ends ("Q"), play.sh starts a fresh one, and the link finds it
## by itself a few seconds later. Without play.sh (no bridge restarts), use
## --keep-gi to only clear GI's context instead.
func _reset() -> void:
	if _options.has("keep-gi") or not link.live:
		link.reset()
	else:
		link.quit()
		_status.text = "starting a new GI..."
	get_tree().reload_current_scene()


## A (new) GI session just came up, e.g. after RESET: give it the current
## order at once instead of waiting for the next repeat.
func _on_new_gi(_hello: Dictionary) -> void:
	if director != null and director.speak and director.step >= 0 and not director.done:
		director._say()


func _toggle_mic() -> void:
	_mic_on = not _mic_on
	if _voice != null:
		_voice.set_mic(_mic_on)
	_update_mic_button()


func _update_mic_button() -> void:
	if _ptt_held:
		_mic_button.text = "TALKING"
		_mic_button.modulate = Color(1.0, 0.85, 0.4)
		return
	_mic_button.text = "MIC ON" if _mic_on else "MIC OFF  (hold V)"
	_mic_button.modulate = Color(0.55, 1.0, 0.6) if _mic_on else Color(1.0, 0.55, 0.55)


func _on_order(text: String, step: int, total: int) -> void:
	if _mode == "you":
		_order.text = "Goal: %s" % text
		_step.text = "STEP %d OF %d   -   HOLD V AND TELL GI" % [step, total]
	else:
		_order.text = "\"%s\"" % text
		_step.text = "STEP %d OF %d   -   ORDER TO GI" % [step, total]
	if not _has_started_split:
		_waiting_to_move = true        # not yet: the clock waits for the first move
		_start_spot = player.global_position
	if _has_started_split and step - 1 > _run_step:
		_record_split(_run_step)
		_segment_started = _run_elapsed
	_has_started_split = true
	_run_step = step - 1
	_run_total = maxi(total, 1)
	if _run_progress:
		_run_progress.value = 100.0 * float(_run_step) / float(_run_total)
	_update_split_display()


func _on_form(form: int) -> void:
	_form.text = FORM_HINTS[form]


func _on_finished(_seconds: float) -> void:
	# Our own clock, which started at the first move, not at the first order.
	var seconds := _run_elapsed
	_run_active = false
	_waiting_to_move = false
	_run_timer.text = "✦  %02d:%02d.%d" % [int(seconds) / 60, int(seconds) % 60, int(fmod(seconds, 1.0) * 10.0)]
	if _has_started_split:
		_record_split(_run_step)
	_run_progress.value = 100.0
	_banner.visible = true
	_order.text = "Level complete"
	_update_split_display()
	# Play again by itself, so GI keeps going while you record.
	for left in range(REPLAY_SECONDS, 0, -1):
		_banner.text = "MISCHIEF MANAGED!\n%d:%02d\nagain in %d" % [int(seconds) / 60, int(seconds) % 60, left]
		await get_tree().create_timer(1.0).timeout
	get_tree().reload_current_scene()


func _record_split(index: int) -> void:
	if index < 0 or index >= _split_rows.size():
		return
	var delta: float = _run_elapsed - float(PB_SPLITS[index])
	var sign_text := "+" if delta > 0.0 else "−"
	var color := Color(1.0, 0.43, 0.38) if delta > 0.0 else WITCH_GREEN
	_split_rows[index].text = "%s   %s%05.1f" % [SPLIT_NAMES[index], sign_text, absf(delta)]
	_split_rows[index].add_theme_color_override("font_color", color)


func _update_split_display() -> void:
	if _split_timer == null or not _has_started_split or _run_step >= PB_SPLITS.size():
		return
	var segment_time := _run_elapsed - _segment_started
	var prior_pb: float = 0.0 if _run_step == 0 else float(PB_SPLITS[_run_step - 1])
	var target_segment: float = float(PB_SPLITS[_run_step]) - prior_pb
	var ahead: bool = segment_time <= target_segment
	_split_timer.text = "SEGMENT  %02d:%02d.%d" % [int(segment_time) / 60, int(segment_time) % 60, int(fmod(segment_time, 1.0) * 10.0)]
	_split_timer.add_theme_color_override("font_color", WITCH_GREEN if ahead else Color(1.0, 0.43, 0.38))
	for i in _split_rows.size():
		if i == _run_step and _run_active:
			_split_rows[i].text = "%s   ▶  %05.1f / %05.1f" % [SPLIT_NAMES[i], segment_time, target_segment]
			_split_rows[i].add_theme_color_override("font_color", Color(0.88, 0.78, 1.0))


func _take_test_shot(path: String, wait: float) -> void:
	await get_tree().create_timer(wait).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(path)
	print("saved ", path)
	get_tree().quit()


# -------------------------------------------------------------- layout ----

func _style(color: Color, radius := 10) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.set_corner_radius_all(radius)
	return style


func _label(text: String, size: int, color: Color, parent: Control, pos: Vector2, width := 440.0) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.position = pos
	label.size = Vector2(width, 0)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	parent.add_child(label)
	return label


func _build_layout() -> void:
	var background := ColorRect.new()
	background.color = BG
	background.size = Vector2(GAME_W + PANEL_W, SCREEN_H)
	add_child(background)

	# The game itself, drawn into its own picture so we can send just that to GI.
	var holder := SubViewportContainer.new()
	holder.position = Vector2.ZERO
	holder.size = Vector2(GAME_W, GAME_H)
	holder.stretch = true
	add_child(holder)
	_game_view = SubViewport.new()
	_game_view.size = Vector2i(GAME_W, GAME_H)
	_game_view.own_world_3d = true
	_game_view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_game_view.msaa_3d = Viewport.MSAA_2X
	holder.add_child(_game_view)

	_banner = _label("", 72, Color(1.0, 0.85, 0.25), self, Vector2(0, 300), GAME_W)
	_banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_banner.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	_banner.add_theme_constant_override("outline_size", 14)
	_banner.visible = false

	# Run clock, visible to the human without entering the picture sent to GI.
	var timer_card := Panel.new()
	timer_card.position = Vector2(24, 20)
	timer_card.size = Vector2(220, 62)
	var timer_style := _style(WITCH_PLUM, 10)
	timer_style.border_width_left = 1
	timer_style.border_width_top = 1
	timer_style.border_width_right = 1
	timer_style.border_width_bottom = 1
	timer_style.border_color = WITCH_GOLD
	timer_card.add_theme_stylebox_override("panel", timer_style)
	add_child(timer_card)
	_run_timer = _label("✦  00:00.0", 30, WITCH_GOLD, timer_card, Vector2(16, 12), 200)
	_run_timer.add_theme_font_size_override("font_size", 28)

	# A compact speedrun split board. The 40-second reference is sample data.
	var records := Panel.new()
	records.position = Vector2(GAME_W - 310, 20)
	records.size = Vector2(286, 370)
	records.add_theme_stylebox_override("panel", _style(WITCH_PLUM, 12))
	add_child(records)
	_label("✧  WITCH'S SPLITS", 17, WITCH_GOLD, records, Vector2(14, 10), 258)
	_label("SAMPLE PB  00:40.0", 14, MUTED, records, Vector2(14, 34), 258)
	_split_timer = _label("SEGMENT  00:00.0", 20, WITCH_GREEN, records, Vector2(14, 56), 258)
	_split_timer.add_theme_font_size_override("font_size", 18)
	for i in SPLIT_NAMES.size():
		var row := _label("%s   %05.1f" % [SPLIT_NAMES[i], PB_SPLITS[i]], 12, Color(0.72, 0.67, 0.78), records, Vector2(14, 84 + i * 18), 258)
		row.add_theme_font_size_override("font_size", 12)
		_split_rows.append(row)

	# Witch-themed segmented quest bar spans the bottom edge of the window.
	var progress_back := Panel.new()
	progress_back.position = Vector2(24, SCREEN_H - 24)
	progress_back.size = Vector2(GAME_W + PANEL_W - 48, 18)
	var bar_frame := _style(Color(0.035, 0.025, 0.07, 0.98), 8)
	bar_frame.border_width_left = 1
	bar_frame.border_width_top = 1
	bar_frame.border_width_right = 1
	bar_frame.border_width_bottom = 1
	bar_frame.border_color = WITCH_GOLD
	progress_back.add_theme_stylebox_override("panel", bar_frame)
	add_child(progress_back)
	_run_progress = ProgressBar.new()
	_run_progress.position = Vector2(4, 4)
	_run_progress.size = progress_back.size - Vector2(8, 8)
	_run_progress.min_value = 0
	_run_progress.max_value = 100
	_run_progress.value = 0
	_run_progress.show_percentage = false
	_run_progress.add_theme_stylebox_override("background", _style(Color(0.16, 0.09, 0.23), 5))
	_run_progress.add_theme_stylebox_override("fill", _style(WITCH_GREEN, 5))
	progress_back.add_child(_run_progress)
	for i in range(1, SPLIT_NAMES.size()):
		var tick := ColorRect.new()
		tick.color = Color(0.9, 0.78, 0.52, 0.8)
		tick.position = Vector2(4 + _run_progress.size.x * float(i) / float(SPLIT_NAMES.size()), 3)
		tick.size = Vector2(2, 12)
		progress_back.add_child(tick)

	# Bottom bar: the order GI was given.
	var bar := Panel.new()
	bar.position = Vector2(24, GAME_H + 20)
	bar.size = Vector2(GAME_W - 48, SCREEN_H - GAME_H - 44)
	bar.add_theme_stylebox_override("panel", _style(CARD, 14))
	add_child(bar)
	_step = _label("", 22, MUTED, bar, Vector2(32, 26), GAME_W - 110)
	_order = _label("", 44, TEXT, bar, Vector2(32, 62), GAME_W - 110)
	_label("WITCH TRIALS  -  played live by General Intuition", 18, MUTED, bar, Vector2(32, 182), GAME_W - 110)

	# Mic toggle: while on, spoken orders (game/voice_steer.py) steer GI.
	_mic_button = Button.new()
	_mic_button.position = Vector2(bar.size.x - 300, 24)
	_mic_button.size = Vector2(268, 56)
	_mic_button.focus_mode = Control.FOCUS_NONE
	_mic_button.add_theme_font_size_override("font_size", 24)
	_mic_button.pressed.connect(_toggle_mic)
	bar.add_child(_mic_button)
	_update_mic_button()

	# Reset: start the level again and wipe GI's memory, in the same mode.
	var reset_button := Button.new()
	reset_button.text = "RESET (R)"
	reset_button.position = Vector2(bar.size.x - 300, 92)
	reset_button.size = Vector2(268, 56)
	reset_button.focus_mode = Control.FOCUS_NONE
	reset_button.add_theme_font_size_override("font_size", 24)
	reset_button.pressed.connect(_reset)
	bar.add_child(reset_button)

	var menu_button := Button.new()
	menu_button.text = "MENU (M)"
	menu_button.position = Vector2(bar.size.x - 300, 160)
	menu_button.size = Vector2(268, 44)
	menu_button.focus_mode = Control.FOCUS_NONE
	menu_button.add_theme_font_size_override("font_size", 20)
	menu_button.pressed.connect(_open_menu)
	bar.add_child(menu_button)

	# Right panel: what GI sees and does.
	var x := GAME_W + 20.0
	_label("GI'S EYES", 22, MUTED, self, Vector2(x, 22))
	var frame := Panel.new()
	frame.position = Vector2(x - 4, 58)
	frame.size = Vector2(448, 260)
	frame.add_theme_stylebox_override("panel", _style(LIT, 6))
	add_child(frame)
	_eyes = TextureRect.new()
	_eyes.position = Vector2(x, 62)
	_eyes.size = Vector2(440, 248)
	_eyes.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_eyes.stretch_mode = TextureRect.STRETCH_SCALE
	_eyes.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	add_child(_eyes)
	_label("the exact 512 x 288 picture GI gets", 16, MUTED, self, Vector2(x, 322))

	_label("KEYS GI IS HOLDING", 22, MUTED, self, Vector2(x, 372))
	var spots := [Vector2(70, 0), Vector2(0, 70), Vector2(70, 70), Vector2(140, 70),
		Vector2(0, 150), Vector2(0, 210), Vector2(230, 150)]
	var sizes := [Vector2(64, 60), Vector2(64, 60), Vector2(64, 60), Vector2(64, 60),
		Vector2(204, 52), Vector2(204, 52), Vector2(150, 112)]
	for i in KEY_BOXES.size():
		var box := Panel.new()
		box.position = Vector2(x, 410) + spots[i]
		box.size = sizes[i]
		box.add_theme_stylebox_override("panel", _style(CARD, 8))
		add_child(box)
		var label := _label(KEY_BOXES[i][0], 20, MUTED, box, Vector2.ZERO, sizes[i].x)
		label.size = sizes[i]
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_key_boxes[KEY_BOXES[i][1]] = box

	_label("MOUSE", 22, MUTED, self, Vector2(x, 700))
	var pad := Panel.new()
	pad.position = Vector2(x, 738)
	pad.size = Vector2(140, 100)
	pad.add_theme_stylebox_override("panel", _style(CARD, 8))
	add_child(pad)
	_mouse_dot = Panel.new()
	_mouse_dot.size = Vector2(18, 18)
	_mouse_dot.add_theme_stylebox_override("panel", _style(LIT, 9))
	pad.add_child(_mouse_dot)

	_label("FORM", 22, MUTED, self, Vector2(x + 170, 700), 270)
	_form = _label("", 22, TEXT, self, Vector2(x + 170, 738), 270)

	_status = _label("GI not connected", 18, MUTED, self, Vector2(x, 880))
	_stats = _label("", 18, MUTED, self, Vector2(x, 910))

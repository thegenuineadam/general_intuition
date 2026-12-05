extends Control
## Wizard GI: the screen layout, and the glue between the parts.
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

const BG := Color(0.07, 0.07, 0.1)
const CARD := Color(0.12, 0.12, 0.17)
const TEXT := Color(0.93, 0.93, 0.96)
const MUTED := Color(0.6, 0.62, 0.7)
const LIT := Color(0.3, 0.85, 1.0)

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
	"WIZARD  -  run, jump, click casts a spell",
	"BROOM  -  fly: Space up, Shift down",
	"CAT  -  small, quick, fits under tables",
]

var world: Node3D
var player: CharacterBody3D
var link: Node
var director: Node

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
var _frame_clock := 0.0
var _options := {}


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
	if link.live:
		_status.text = "GI connected: model %s" % link.model_id

	director = Director.new()
	add_child(director)
	director.setup(world, player, link)
	director.order_changed.connect(_on_order)
	director.form_changed.connect(_on_form)
	director.finished.connect(_on_finished)
	director.start(int(_options.get("stage", "0")))
	_on_form(player.form)

	if _options.has("shot"):
		_take_test_shot(str(_options["shot"]), float(_options.get("wait", "3")))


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
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		else:
			player.cast()
	elif event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		player.look(event.relative.x, event.relative.y)
		_mouse_motion += event.relative
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.physical_keycode == KEY_ESCAPE:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		elif event.physical_keycode == KEY_F5:
			get_tree().reload_current_scene()


func _process(delta: float) -> void:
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
	for connection in [[link.button, _on_gi_button], [link.moved, _on_gi_moved], [link.status_changed, _on_status]]:
		if connection[0].is_connected(connection[1]):
			connection[0].disconnect(connection[1])


func _on_order(text: String, step: int, total: int) -> void:
	_order.text = "\"%s\"" % text
	_step.text = "STEP %d OF %d   -   ORDER TO GI" % [step, total]


func _on_form(form: int) -> void:
	_form.text = FORM_HINTS[form]


func _on_finished(seconds: float) -> void:
	_banner.visible = true
	_order.text = "Level complete"
	# Play again by itself, so GI keeps going while you record.
	for left in range(REPLAY_SECONDS, 0, -1):
		_banner.text = "MISCHIEF MANAGED!\n%d:%02d\nagain in %d" % [int(seconds) / 60, int(seconds) % 60, left]
		await get_tree().create_timer(1.0).timeout
	get_tree().reload_current_scene()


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

	# Bottom bar: the order GI was given.
	var bar := Panel.new()
	bar.position = Vector2(24, GAME_H + 20)
	bar.size = Vector2(GAME_W - 48, SCREEN_H - GAME_H - 44)
	bar.add_theme_stylebox_override("panel", _style(CARD, 14))
	add_child(bar)
	_step = _label("", 22, MUTED, bar, Vector2(32, 26), GAME_W - 110)
	_order = _label("", 44, TEXT, bar, Vector2(32, 62), GAME_W - 110)
	_label("WIZARD GI  -  played live by General Intuition", 18, MUTED, bar, Vector2(32, 182), GAME_W - 110)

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

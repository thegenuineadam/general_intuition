extends Control
## Castle Co-op: 2 to 4 wizards, each played by its own GI session, must work
## together. Every wizard only gets a simple one-step order ("Stand on the red
## plate", "Walk through the blue gate"), but the plates and gates are linked,
## so nobody can finish alone. See coop_room.gd for the puzzle chain.
##
## Orders follow GI's PROMPTS.md: one move, verb first, by colour, sent the
## moment the step changes, and said again every 4 seconds in a second wording.
##
## Command-line options (after "--"):
##   --coop              (main.gd switches to this scene)
##   --agents=N          2 to 4 wizards (default 2)
##   --me                you also steer the first wizard (red) with keys and mouse
##   --shot=PATH, --wait=SECONDS   save a picture of the window, then quit
##   --no-gi             do not look for bridges

const Room = preload("res://scripts/coop_room.gd")
const Player = preload("res://scripts/player.gd")
const GILink = preload("res://scripts/gi_link.gd")

const SCREEN := Vector2(1920, 1080)
const BG := Color(0.07, 0.07, 0.1)
const CARD := Color(0.12, 0.12, 0.17, 0.88)
const TEXT := Color(0.94, 0.94, 0.97)
const MUTED := Color(0.62, 0.64, 0.72)
const LIT := Color(0.3, 0.85, 1.0)
const SAY_AGAIN := 4.0

const NAMES := ["RED", "BLUE", "YELLOW", "PURPLE"]
const WORDS := ["red", "blue", "yellow", "purple"]
const KEY_CODES := {
	"KeyW": KEY_W, "KeyA": KEY_A, "KeyS": KEY_S, "KeyD": KEY_D,
	"Space": KEY_SPACE, "ShiftLeft": KEY_SHIFT,
}
const KEY_CHIPS := [["W", "KeyW"], ["A", "KeyA"], ["S", "KeyS"], ["D", "KeyD"], ["SPC", "Space"]]

var room: Node3D
var heroes: Array[CharacterBody3D] = []
var links: Array[Node] = []
var orders: Array[String] = []       # what each witch was last told (for tests)
var _views: Array[SubViewport] = []
var _cameras: Array[Camera3D] = []
var _order_labels: Array[Label] = []
var _chips: Array[Dictionary] = []
var _targets: Array = []
var _say_timer: Array[float] = []
var _say_index: Array[int] = []
var _last_text: Array[String] = []
var _gate_rows: Array[Label] = []
var _exit_label: Label
var _exit_bar: ColorRect
var _exit_fill: ColorRect
var _clock_label: Label
var _feed: Label
var _banner: Label
var _feed_lines: Array[String] = []
var _was_open: Array[bool] = []
var _was_back: Array[bool] = []
var _frame_clock := 0.0
var _elapsed := 0.0
var _announced_win := false
var _options := {}
var _human := false
var count := 2


func _ready() -> void:
	_options = _read_options()
	count = clampi(int(_options.get("agents", "2")), 2, 4)
	_human = _options.has("me")

	var background := ColorRect.new()
	background.color = BG
	background.size = SCREEN
	add_child(background)

	room = Room.new()
	var cells := _cells(count)
	for i in count:
		var holder := SubViewportContainer.new()
		holder.position = cells[i].position
		holder.size = cells[i].size
		holder.stretch = true
		add_child(holder)
		var view := SubViewport.new()
		view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		view.msaa_3d = Viewport.MSAA_2X
		holder.add_child(view)
		if i == 0:
			view.own_world_3d = true
			view.add_child(room)
		else:
			view.world_3d = _views[0].find_world_3d()   # same castle, another camera
		var cam := Camera3D.new()
		cam.fov = 72
		cam.cull_mask = 1 | (1 << (i + 1))   # the world, plus this witch's own marker
		view.add_child(cam)
		cam.current = true
		_views.append(view)
		_cameras.append(cam)
	room.build(count)
	room.make_markers(count)

	for i in count:
		var hero: CharacterBody3D = Player.new()
		hero.robe_color = Room.COLORS[i]
		hero.own_camera = false
		hero.position = room.start_spot(i)
		var index := i
		hero.is_down = func(key_name: String) -> bool: return _is_down(index, key_name)
		hero.add_to_group("coop_heroes")
		room.add_child(hero)
		heroes.append(hero)

		var link: Node = GILink.new()
		link.port = 7777 + i
		link.enabled = not _options.has("no-gi")
		add_child(link)
		link.moved.connect(hero.look)
		links.append(link)

		_targets.append(null)
		_say_timer.append(0.0)
		_say_index.append(0)
		_last_text.append("")
		orders.append("")
		_was_open.append(false)
		_was_back.append(false)
		_build_card(i, cells[i])
	_build_team_panel()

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


## Where each witch's view goes. Two witches: side by side. Three or four: 2 x 2.
func _cells(n: int) -> Array[Rect2]:
	var cells: Array[Rect2] = []
	if n <= 2:
		for i in n:
			cells.append(Rect2(Vector2(960 * i, 0), Vector2(960, 540)))
	else:
		for i in n:
			cells.append(Rect2(Vector2(800 * (i % 2), 450 * (i / 2)), Vector2(800, 450)))
	return cells


func _is_down(i: int, key_name: String) -> bool:
	if links.size() > i and links[i].held.has(key_name):
		return true
	if _human and i == 0 and KEY_CODES.has(key_name):
		return Input.is_physical_key_pressed(KEY_CODES[key_name])
	return false


func _input(event: InputEvent) -> void:
	if not _human:
		return
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	elif event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		heroes[0].look(event.relative.x, event.relative.y)
	elif event is InputEventKey and event.pressed and event.physical_keycode == KEY_ESCAPE:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


# -------------------------------------------------------------- orders ----

## Pick what witch i should do now, from the shared puzzle state:
## [target, first wording, second wording].
func _choose(i: int) -> Array:
	var word: String = WORDS[i]
	if room.in_back(heroes[i]):
		return [room.plate_back[i], "Stand on the %s plate" % word, "Walk onto the %s plate" % word]
	# Still in the front hall. Witch 0 first holds the gate for the others.
	if i == 0 and not room.gate_open[0]:
		return [room.plate_front, "Stand on the %s plate" % word, "Walk onto the %s plate" % word]
	if room.gate_open[i]:
		return [room.gates[i], "Walk through the %s gate" % word, "Go through the %s gate" % word]
	return [room.gates[i], "Walk to the %s gate" % word, "Go to the %s gate" % word]


func _update_orders(delta: float) -> void:
	var lit: Array = []
	for i in count:
		var choice := _choose(i)
		var target = choice[0]
		var text_a: String = choice[1]
		lit.append(target)
		# A new target or new wording is a new order: send it now.
		if target != _targets[i] or text_a != _last_text[i]:
			_last_text[i] = text_a
			_targets[i] = target
			_say_index[i] = 0
			_say_timer[i] = 0.0
			room.mark(i, target)
		_say_timer[i] -= delta
		if _say_timer[i] <= 0.0:
			var text: String = choice[1 + _say_index[i] % 2]
			_say_index[i] += 1
			_say_timer[i] = SAY_AGAIN
			links[i].steer(text)
			orders[i] = text
			_order_labels[i].text = "\"%s\"" % text
	room.set_lit(lit)


# -------------------------------------------------------------- events ----

func _log(line: String) -> void:
	_feed_lines.push_front(line)
	if _feed_lines.size() > 5:
		_feed_lines.resize(5)
	_feed.text = "\n".join(_feed_lines)


## Compare the puzzle with last frame and write the changes into the feed.
func _watch_puzzle() -> void:
	for k in count:
		var is_open: bool = room.gate_open[k]
		if is_open != _was_open[k]:
			_was_open[k] = is_open
			var h: int = room.holder_of(k)
			if is_open and not room.in_back(heroes[k]):
				_log("%s is holding the gate for %s" % [NAMES[h], NAMES[k]])
			elif is_open:
				pass
			else:
				_log("The %s gate closed" % WORDS[k])
		var back: bool = room.in_back(heroes[k])
		if back and not _was_back[k]:
			_log("%s is through the %s gate" % [NAMES[k], WORDS[k]])
		_was_back[k] = back
	if room.won and not _announced_win:
		_announced_win = true
		_log("Everybody is on a plate: the exit is open!")
		_banner.text = "Teamwork!"
		_banner.visible = true
		for i in count:
			links[i].steer("Wave")
			orders[i] = "Wave"
			heroes[i].frozen_for = 9999.0


# --------------------------------------------------------------- frame ----

func _process(delta: float) -> void:
	for i in count:
		_cameras[i].global_transform = heroes[i].camera.global_transform

	if not room.won:
		_elapsed += delta
		_update_orders(delta)
	_watch_puzzle()
	_clock_label.text = "%d:%02d" % [int(_elapsed) / 60, int(_elapsed) % 60]
	_update_team_panel()
	for i in count:
		for key_name in _chips[i]:
			var chip: Panel = _chips[i][key_name]
			var style: StyleBoxFlat = chip.get_theme_stylebox("panel")
			style.bg_color = LIT if links[i].held.has(key_name) else Color(0.2, 0.2, 0.26, 0.9)

	# Send each GI player the picture from its own camera, 20 times a second.
	_frame_clock += delta
	if _frame_clock >= 1.0 / 20.0:
		_frame_clock = 0.0
		for i in count:
			if links[i].live:
				var picture := _views[i].get_texture().get_image()
				picture.resize(links[i].width, links[i].height, Image.INTERPOLATE_BILINEAR)
				picture.convert(Image.FORMAT_RGB8)
				links[i].send_frame(picture)


func _take_test_shot(path: String, wait: float) -> void:
	await get_tree().create_timer(wait).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(path)
	print("saved ", path)
	get_tree().quit()


# -------------------------------------------------------------- layout ----

func _style(color: Color, radius := 8) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = color
	style.set_corner_radius_all(radius)
	return style


func _label(text: String, size: int, color: Color, parent: Control, pos: Vector2, width := 400.0) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.position = pos
	label.size = Vector2(width, 0)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	parent.add_child(label)
	return label


## A strip over the top of a witch's view: name, order and the keys its GI holds.
## It sits over the view on screen but is never sent to GI.
func _build_card(i: int, cell: Rect2) -> void:
	var strip := Panel.new()
	strip.position = cell.position + Vector2(10, 10)
	strip.size = Vector2(cell.size.x - 20, 72)
	strip.add_theme_stylebox_override("panel", _style(CARD, 10))
	add_child(strip)
	var swatch := Panel.new()
	swatch.position = Vector2(10, 10)
	swatch.size = Vector2(10, 52)
	swatch.add_theme_stylebox_override("panel", _style(Room.COLORS[i], 4))
	strip.add_child(swatch)
	_label("%s'S EYES" % NAMES[i], 15, MUTED, strip, Vector2(32, 8), 200)
	_order_labels.append(_label("", 26, TEXT, strip, Vector2(32, 28), cell.size.x - 260))
	var chips := {}
	for k in KEY_CHIPS.size():
		var chip := Panel.new()
		chip.position = Vector2(cell.size.x - 20 - 5 * 40 - 8 + k * 40, 20)
		chip.size = Vector2(36, 32)
		chip.add_theme_stylebox_override("panel", _style(Color(0.2, 0.2, 0.26, 0.9), 6))
		strip.add_child(chip)
		var label := _label(KEY_CHIPS[k][0], 12, TEXT, chip, Vector2.ZERO, 36)
		label.size = Vector2(36, 32)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		chips[KEY_CHIPS[k][1]] = chip
	_chips.append(chips)


## The TEAM panel: timer, one row per gate (who holds it), the exit bar and a feed.
func _build_team_panel() -> void:
	var wide := count <= 2
	var area := Rect2(Vector2(0, 540), Vector2(1920, 540)) if wide else Rect2(Vector2(1600, 0), Vector2(320, 1080))
	var board := Panel.new()
	board.position = area.position + Vector2(20, 20)
	board.size = area.size - Vector2(40, 40)
	board.add_theme_stylebox_override("panel", _style(Color(0.12, 0.12, 0.17), 14))
	add_child(board)
	_label("CASTLE CO-OP", 22 if wide else 18, MUTED, board, Vector2(30, 24))
	_label("one team, %d GI players" % count, 16, MUTED, board, Vector2(30, 54), 260)
	_clock_label = _label("0:00", 72 if wide else 48, TEXT, board, Vector2(30, 84))
	var x := 380.0 if wide else 30.0
	var y := 24.0 if wide else 170.0
	_label("TEAM", 18, MUTED, board, Vector2(x, y), 300)
	for k in count:
		var row := _label("", 28 if wide else 17, TEXT, board, Vector2(x, y + (36 if wide else 26) + k * (46 if wide else 44)), 760 if wide else 260)
		_gate_rows.append(row)
	var by := y + (36 if wide else 26) + count * (46 if wide else 44) + 6
	_exit_label = _label("", 24 if wide else 16, TEXT, board, Vector2(x, by), 760 if wide else 260)
	_exit_bar = ColorRect.new()
	_exit_bar.color = Color(0.2, 0.2, 0.26)
	_exit_bar.position = Vector2(x, by + (40 if wide else 44))
	_exit_bar.size = Vector2(700 if wide else 240, 18)
	board.add_child(_exit_bar)
	_exit_fill = ColorRect.new()
	_exit_fill.color = Color(1.0, 0.9, 0.55)
	_exit_fill.size = Vector2(0, 18)
	_exit_bar.add_child(_exit_fill)
	var fx := 1200.0 if wide else 30.0
	var fy := 24.0 if wide else by + 90
	_label("WHAT HAPPENED", 18, MUTED, board, Vector2(fx, fy), 600)
	_feed = _label("", 22 if wide else 16, TEXT, board, Vector2(fx, fy + 30), 640 if wide else 260)
	_banner = _label("", 110, Color(1.0, 0.85, 0.25), self, Vector2(0, 200), SCREEN.x)
	_banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_banner.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	_banner.add_theme_constant_override("outline_size", 18)
	_banner.visible = false


## Refresh the gate rows and the exit bar from the puzzle state.
func _update_team_panel() -> void:
	for k in count:
		var h: int = room.holder_of(k)
		var plate_down: bool = room.plate_front_pressed if h == 0 else room.plate_back_pressed[h]
		var text := "%s gate:  " % NAMES[k]
		if count > 2:   # narrow side panel: short rows
			text += ("OPEN" if room.gate_open[k] else "shut") + (" <- %s" % NAMES[h])
		elif room.gate_open[k]:
			text += "OPEN" + ("  (%s holds it)" % NAMES[h] if plate_down else "")
		else:
			text += "shut  (needs %s on the %s plate)" % [NAMES[h], WORDS[h]]
		_gate_rows[k].text = text
		var color: Color = Room.COLORS[k].lightened(0.3)
		_gate_rows[k].add_theme_color_override("font_color", color if room.gate_open[k] else MUTED)
	_exit_label.text = "EXIT:  %d of %d on their plates" % [room.witches_on_plates(), count]
	var share: float = 1.0 if room.won else room.hold / Room.HOLD_SECONDS
	_exit_fill.size.x = _exit_bar.size.x * share

extends Control
## Wizard Duel: 2 to 4 wizards in one arena, each played by its own GI session.
##
## Each wizard has its own camera, its own GI bridge (ports 7777, 7778, ...)
## and its own orders. A spell turns another wizard into a cat, frog or sheep.
## An animal is told to run to a green potion to turn back.
##
## Orders follow GI's PROMPTS.md: one move, verb first, by colour, sent the
## moment the target changes, said again every 4 seconds in a second wording,
## one target at a time.
##
## Command-line options (after "--"):
##   --duel              (main.gd switches to this scene)
##   --agents=N          2 to 4 wizards (default 2)
##   --seconds=S         length of the duel (default 180)
##   --me                you also steer the first wizard with keys and mouse
##   --shot=PATH, --wait=SECONDS   save a picture of the window, then quit
##   --no-gi             do not look for bridges

const Arena = preload("res://scripts/arena.gd")
const Player = preload("res://scripts/player.gd")
const GILink = preload("res://scripts/gi_link.gd")

const SCREEN := Vector2(1920, 1080)
const BG := Color(0.07, 0.07, 0.1)
const CARD := Color(0.12, 0.12, 0.17, 0.88)
const TEXT := Color(0.94, 0.94, 0.97)
const MUTED := Color(0.62, 0.64, 0.72)
const LIT := Color(0.3, 0.85, 1.0)
const SAY_AGAIN := 4.0
const KEEP_TARGET := 6.0

const TEAMS := [
	{"name": "RED", "word": "red", "color": Color(0.85, 0.12, 0.1)},
	{"name": "BLUE", "word": "blue", "color": Color(0.12, 0.35, 0.95)},
	{"name": "YELLOW", "word": "yellow", "color": Color(0.95, 0.78, 0.08)},
	{"name": "PURPLE", "word": "purple", "color": Color(0.55, 0.18, 0.85)},
]
# What each animal is called in an order.
const ANIMAL_WORDS := {Player.Form.CAT: "black cat", Player.Form.FROG: "frog", Player.Form.SHEEP: "white sheep"}
const KEY_CODES := {
	"KeyW": KEY_W, "KeyA": KEY_A, "KeyS": KEY_S, "KeyD": KEY_D,
	"Space": KEY_SPACE, "ShiftLeft": KEY_SHIFT,
}
const KEY_CHIPS := [["W", "KeyW"], ["A", "KeyA"], ["S", "KeyS"], ["D", "KeyD"],
	["SPC", "Space"], ["CLK", "MouseLeft"]]

var arena: Node3D
var heroes: Array[CharacterBody3D] = []
var links: Array[Node] = []
var _views: Array[SubViewport] = []
var _cameras: Array[Camera3D] = []
var _orders: Array[Label] = []
var _forms: Array[Label] = []
var _chips: Array[Dictionary] = []
var _score_labels: Array[Label] = []
var _scores: Array[int] = []
var _targets: Array = []
var _target_age: Array[float] = []
var _say_timer: Array[float] = []
var _say_index: Array[int] = []
var _last_text: Array[String] = []
var _clock_label: Label
var _feed: Label
var _banner: Label
var _feed_lines: Array[String] = []
var _frame_clock := 0.0
var _time_left := 180.0
var _over := false
var _options := {}
var _human := false


func _ready() -> void:
	_options = _read_options()
	var count := clampi(int(_options.get("agents", "2")), 2, 4)
	_time_left = float(_options.get("seconds", "180"))
	_human = _options.has("me")

	var background := ColorRect.new()
	background.color = BG
	background.size = SCREEN
	add_child(background)

	arena = Arena.new()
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
			view.add_child(arena)
		else:
			view.world_3d = _views[0].find_world_3d()   # same arena, another camera
		var cam := Camera3D.new()
		cam.fov = 72
		cam.cull_mask = 1 | (1 << (i + 1))   # the world, plus this hero's own marker
		view.add_child(cam)
		cam.current = true
		_views.append(view)
		_cameras.append(cam)
	arena.make_markers(count)

	for i in count:
		var hero: CharacterBody3D = Player.new()
		hero.robe_color = TEAMS[i]["color"]
		hero.own_camera = false
		var angle := TAU * i / count   # potions sit between the spawn points
		hero.position = Vector3(cos(angle), 0, sin(angle)) * 15.0 + Vector3(0, 0.2, 0)
		hero.rotation.y = atan2(hero.position.x, hero.position.z)   # face the middle
		var index := i
		hero.is_down = func(key_name: String) -> bool: return _is_down(index, key_name)
		arena.add_child(hero)
		hero.cast_spell.connect(arena.spawn_bolt)
		heroes.append(hero)
		arena.agents.append(hero)

		var link: Node = GILink.new()
		link.port = 7777 + i
		link.enabled = not _options.has("no-gi")
		add_child(link)
		link.button.connect(func(key_name: String, pressed: bool) -> void:
			if key_name == "MouseLeft" and pressed:
				hero.cast())
		link.moved.connect(hero.look)
		links.append(link)

		_scores.append(0)
		_targets.append(null)
		_target_age.append(0.0)
		_say_timer.append(0.0)
		_say_index.append(0)
		_last_text.append("")
		_build_card(i, cells[i])

	arena.cursed.connect(_on_cursed)
	arena.bonked.connect(_on_bonked)
	arena.potion_drunk.connect(_on_potion)
	_build_scoreboard(count)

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


## Where each hero's view goes on screen. Two heroes: side by side, big.
## Three or four: a 2 x 2 grid, with the scoreboard on the right.
func _cells(count: int) -> Array[Rect2]:
	var cells: Array[Rect2] = []
	if count <= 2:
		for i in count:
			cells.append(Rect2(Vector2(960 * i, 0), Vector2(960, 540)))
	else:
		for i in count:
			cells.append(Rect2(Vector2(800 * (i % 2), 450 * (i / 2)), Vector2(800, 450)))
	return cells


func _is_down(i: int, key_name: String) -> bool:
	if links.size() > i and links[i].held.has(key_name):
		return true
	if _human and i == 0:
		if key_name == "MouseLeft":
			return Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
		if KEY_CODES.has(key_name):
			return Input.is_physical_key_pressed(KEY_CODES[key_name])
	return false


func _input(event: InputEvent) -> void:
	if not _human:
		return
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		if Input.mouse_mode != Input.MOUSE_MODE_CAPTURED:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		else:
			heroes[0].cast()
	elif event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		heroes[0].look(event.relative.x, event.relative.y)
	elif event is InputEventKey and event.pressed and event.physical_keycode == KEY_ESCAPE:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


# -------------------------------------------------------------- orders ----

## Pick what hero i should do now: a target and the two wordings of the order.
func _choose(i: int) -> Array:
	var me := heroes[i]
	if me.is_animal():
		var potion: Node3D = _nearest(me, arena.potions.filter(func(p: Node3D) -> bool: return p.visible))
		return [potion, "Run to the green potion", "Go to the green potion"]
	# Keep the current target for a while (switching targets makes GI dither).
	var current = _targets[i]
	if current is CharacterBody3D and _target_age[i] < KEEP_TARGET and current != me:
		return _shoot_order(current)
	var others: Array = heroes.filter(func(h: CharacterBody3D) -> bool: return h != me)
	var wizards: Array = others.filter(func(h: CharacterBody3D) -> bool: return not h.is_animal())
	var target: CharacterBody3D = _nearest(me, wizards if wizards.size() > 0 else others)
	return _shoot_order(target)


func _shoot_order(target: CharacterBody3D) -> Array:
	var i := heroes.find(target)
	if target.is_animal():
		var word: String = ANIMAL_WORDS[target.form]
		return [target, "Shoot the %s" % word, "Shoot at the %s" % word]
	var colour: String = TEAMS[i]["word"]
	return [target, "Shoot the %s wizard" % colour, "Shoot at the %s wizard" % colour]


func _nearest(me: Node3D, things: Array) -> Node3D:
	var best: Node3D = null
	var best_distance := INF
	for thing in things:
		var d: float = me.global_position.distance_to(thing.global_position)
		if d < best_distance:
			best_distance = d
			best = thing
	return best


func _update_orders(delta: float) -> void:
	for i in heroes.size():
		_target_age[i] += delta
		var choice := _choose(i)
		var target = choice[0]
		var text_a: String = choice[1]
		# A new target, or the same target in a new body, is a new order: send it now.
		var changed: bool = target != _targets[i] or text_a != _last_text[i]
		if changed:
			_last_text[i] = text_a
			_targets[i] = target
			_target_age[i] = 0.0
			_say_index[i] = 0
			_say_timer[i] = 0.0
			arena.mark(i, target)
		_say_timer[i] -= delta
		if _say_timer[i] <= 0.0:
			var text: String = choice[1 + _say_index[i] % 2]
			_say_index[i] += 1
			_say_timer[i] = SAY_AGAIN
			links[i].steer(text)
			_orders[i].text = "\"%s\"" % text
		_forms[i].text = Player.FORM_NAMES[heroes[i].form]


# -------------------------------------------------------------- events ----

func _on_cursed(target: Node3D, caster: Node3D, animal: int) -> void:
	var c := heroes.find(caster)
	var t := heroes.find(target)
	if c >= 0:
		_scores[c] += 1
	_log("%s turned %s into a %s!" % [TEAMS[c]["name"], TEAMS[t]["name"], ANIMAL_WORDS[animal].split(" ")[-1]])
	# A new body: let that hero's GI forget what it was doing.
	if t >= 0:
		_targets[t] = null


func _on_bonked(target: Node3D, caster: Node3D) -> void:
	var c := heroes.find(caster)
	if c >= 0:
		_scores[c] += 1
	_log("%s bonked the %s %s" % [TEAMS[c]["name"], TEAMS[heroes.find(target)]["name"].to_lower(),
		ANIMAL_WORDS[target.form].split(" ")[-1]])


func _on_potion(drinker: Node3D) -> void:
	var t := heroes.find(drinker)
	_log("%s drank a potion and is a wizard again" % TEAMS[t]["name"])
	_targets[t] = null


func _log(line: String) -> void:
	_feed_lines.push_front(line)
	if _feed_lines.size() > 5:
		_feed_lines.resize(5)
	_feed.text = "\n".join(_feed_lines)


# --------------------------------------------------------------- frame ----

func _process(delta: float) -> void:
	# Each camera follows its hero's chase camera.
	for i in heroes.size():
		_cameras[i].global_transform = heroes[i].camera.global_transform

	if not _over:
		_update_orders(delta)
		_time_left -= delta
		if _time_left <= 0.0:
			_finish()
	_clock_label.text = "%d:%02d" % [int(maxf(_time_left, 0.0)) / 60, int(maxf(_time_left, 0.0)) % 60]
	for i in heroes.size():
		_score_labels[i].text = "%s   %d" % [TEAMS[i]["name"], _scores[i]]
		for key_name in _chips[i]:
			var chip: Panel = _chips[i][key_name]
			var style: StyleBoxFlat = chip.get_theme_stylebox("panel")
			style.bg_color = LIT if links[i].held.has(key_name) else Color(0.2, 0.2, 0.26, 0.9)

	# Send each GI player the picture from its own camera, 20 times a second.
	_frame_clock += delta
	if _frame_clock >= 1.0 / 20.0:
		_frame_clock = 0.0
		for i in heroes.size():
			if links[i].live:
				var picture := _views[i].get_texture().get_image()
				picture.resize(links[i].width, links[i].height, Image.INTERPOLATE_BILINEAR)
				picture.convert(Image.FORMAT_RGB8)
				links[i].send_frame(picture)


func _finish() -> void:
	_over = true
	var best := 0
	for i in heroes.size():
		if _scores[i] > _scores[best]:
			best = i
		links[i].steer("Wave")
		heroes[i].frozen_for = 9999.0
	var tied := _scores.count(_scores[best]) > 1
	_banner.text = "IT'S A DRAW!" if tied else "%s WINS!" % TEAMS[best]["name"]
	_banner.visible = true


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


## A strip over the top of a hero's view: name, order, form and the keys
## its GI is holding. It sits over the view on screen but is never sent to GI.
func _build_card(i: int, cell: Rect2) -> void:
	var strip := Panel.new()
	strip.position = cell.position + Vector2(10, 10)
	strip.size = Vector2(cell.size.x - 20, 72)
	strip.add_theme_stylebox_override("panel", _style(CARD, 10))
	add_child(strip)
	var swatch := Panel.new()
	swatch.position = Vector2(10, 10)
	swatch.size = Vector2(10, 52)
	swatch.add_theme_stylebox_override("panel", _style(TEAMS[i]["color"], 4))
	strip.add_child(swatch)
	_label("%s'S EYES" % TEAMS[i]["name"], 15, MUTED, strip, Vector2(32, 8), 200)
	_forms.append(_label("WIZARD", 15, MUTED, strip, Vector2(200, 8), 120))
	_orders.append(_label("", 26, TEXT, strip, Vector2(32, 28), cell.size.x - 300))
	var chips := {}
	for k in KEY_CHIPS.size():
		var chip := Panel.new()
		chip.position = Vector2(cell.size.x - 20 - 6 * 40 - 8 + k * 40, 20)
		chip.size = Vector2(36, 32)
		chip.add_theme_stylebox_override("panel", _style(Color(0.2, 0.2, 0.26, 0.9), 6))
		strip.add_child(chip)
		var label := _label(KEY_CHIPS[k][0], 12, TEXT, chip, Vector2.ZERO, 36)
		label.size = Vector2(36, 32)
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		chips[KEY_CHIPS[k][1]] = chip
	_chips.append(chips)


func _build_scoreboard(count: int) -> void:
	var area := Rect2(Vector2(0, 540), Vector2(1920, 540)) if count <= 2 else Rect2(Vector2(1600, 0), Vector2(320, 1080))
	var board := Panel.new()
	board.position = area.position + Vector2(20, 20)
	board.size = area.size - Vector2(40, 40)
	board.add_theme_stylebox_override("panel", _style(Color(0.12, 0.12, 0.17), 14))
	add_child(board)
	var wide := count <= 2
	_label("WIZARD DUEL", 22 if wide else 18, MUTED, board, Vector2(30, 24))
	_label("each wizard is its own GI", 16, MUTED, board, Vector2(30, 54), 260)
	_clock_label = _label("3:00", 72 if wide else 48, TEXT, board, Vector2(30, 84))
	for i in count:
		var pos := Vector2(520 + 330 * i, 40) if wide else Vector2(30, 200 + 60 * i)
		var score := _label("", 44 if wide else 30, TEAMS[i]["color"].lightened(0.25), board, pos, 300)
		_score_labels.append(score)
	_label("WHAT HAPPENED", 18, MUTED, board, Vector2(520, 150) if wide else Vector2(30, 470), 600)
	_feed = _label("", 22 if wide else 16, TEXT, board, Vector2(520, 180) if wide else Vector2(30, 500), 1300 if wide else 260)
	_banner = _label("", 96, Color(1.0, 0.85, 0.25), self, Vector2(0, 180), SCREEN.x)
	_banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_banner.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	_banner.add_theme_constant_override("outline_size", 16)
	_banner.visible = false

extends Node
## Talks to the GI bridge from this repository (python -m gi_harness.bridge),
## which listens on 127.0.0.1:7777 (or the port set in `port`).
##
## Out to the bridge: binary messages, type (1 byte) | length (uint32, big-endian) | payload
##   "F" one frame, tightly packed RGB8 at the hello's width x height
##   "S" an instruction for GI (UTF-8)
##   "Q" end the session
## Back from the bridge: one JSON object per line (hello, action, release_all, error, end).
##
## If no bridge is running, the link keeps trying quietly, so a person can play.

signal hello_received(hello: Dictionary)
signal button(name: String, pressed: bool)   # e.g. ("KeyW", true), ("MouseLeft", false)
signal moved(dx: float, dy: float)           # mouse movement, already smoothed by the bridge
signal status_changed(text: String)

const HOST := "127.0.0.1"
const RETRY_SECONDS := 2.0

var port := 7777            # one bridge per GI player: 7777, 7778, ...
var enabled := true
var live := false            # true once the bridge has said hello
var width := 512             # the picture size GI wants (from the hello)
var height := 288
var fps := 20.0
var model_id := ""
var held := {}               # GI key name -> true, for every key GI is holding now
var frames_sent := 0
var actions_seen := 0
var last_error := ""

var _tcp := StreamPeerTCP.new()
var _buffer := PackedByteArray()
var _retry_in := 0.0
var _connecting := false


func _process(delta: float) -> void:
	if not enabled:
		if live or _tcp.get_status() != StreamPeerTCP.STATUS_NONE:
			_lost("switched off")
		return
	_tcp.poll()
	var status := _tcp.get_status()
	if status == StreamPeerTCP.STATUS_CONNECTED:
		_connecting = false
		_read()
	elif status == StreamPeerTCP.STATUS_CONNECTING:
		pass
	else:
		# Not connected (never was, or the bridge went away): try again soon.
		if live:
			_lost("bridge closed")
		_retry_in -= delta
		if _retry_in <= 0.0:
			_retry_in = RETRY_SECONDS
			_tcp = StreamPeerTCP.new()
			_tcp.big_endian = true
			_tcp.connect_to_host(HOST, port)
			_connecting = true


## Send one picture to GI. The image must already be width x height, RGB8.
func send_frame(image: Image) -> void:
	if not live:
		return
	var data := image.get_data()
	if data.size() != width * height * 3:
		return
	_send(70, data)   # "F"
	frames_sent += 1


## Give GI a new instruction (an empty string clears it).
func steer(text: String) -> void:
	if live:
		_send(83, text.to_utf8_buffer())   # "S"


## Make GI forget what it has seen (it keeps its instruction).
func reset() -> void:
	if live:
		_send(82, PackedByteArray())   # "R"


## Tell the bridge to end the session.
func quit() -> void:
	if live:
		_send(81, PackedByteArray())   # "Q"


func _send(kind: int, payload: PackedByteArray) -> void:
	_tcp.big_endian = true
	_tcp.put_u8(kind)
	_tcp.put_u32(payload.size())
	if payload.size() > 0:
		_tcp.put_data(payload)


func _read() -> void:
	var available := _tcp.get_available_bytes()
	if available <= 0:
		return
	var result: Array = _tcp.get_data(available)
	if result[0] != OK:
		return
	_buffer.append_array(result[1])
	# Handle every complete line; keep a half-received one for next time.
	var newline := _buffer.find(10)
	while newline >= 0:
		var line := _buffer.slice(0, newline).get_string_from_utf8()
		_buffer = _buffer.slice(newline + 1)
		if line.strip_edges() != "":
			_handle(JSON.parse_string(line))
		newline = _buffer.find(10)


func _handle(message: Variant) -> void:
	if typeof(message) != TYPE_DICTIONARY:
		return
	var kind: String = message.get("type", "")
	match kind:
		"hello":
			var video: Dictionary = message.get("video", {})
			width = int(video.get("width", 512))
			height = int(video.get("height", 288))
			fps = float(video.get("fps", 20))
			model_id = str(message.get("model_id", "?"))
			live = true
			status_changed.emit("GI connected")
			hello_received.emit(message)
		"action":
			actions_seen += 1
			var action_kind: String = message.get("kind", "")
			if action_kind == "button":
				var key_name: String = message.get("name", "")
				var pressed: bool = message.get("pressed", false)
				if pressed:
					held[key_name] = true
				else:
					held.erase(key_name)
				button.emit(key_name, pressed)
			elif action_kind == "move":
				moved.emit(float(message.get("dx", 0)), float(message.get("dy", 0)))
		"release_all":
			_release_all()
		"error":
			last_error = str(message.get("message", ""))
			# The mock server cannot steer: that error is expected there, so stay quiet.
			if not last_error.contains("needs a real session"):
				push_warning("GI bridge: " + last_error)
		"end":
			_lost("session over: " + str(message.get("reason", "")))


func _release_all() -> void:
	for key_name in held.keys():
		button.emit(key_name, false)
	held.clear()


func _lost(why: String) -> void:
	live = false
	_release_all()
	_tcp.disconnect_from_host()
	status_changed.emit("GI not connected (%s)" % why)


func _notification(what: int) -> void:
	# Closing the game ends the GI session cleanly.
	if what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_PREDELETE:
		quit()

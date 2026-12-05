extends Node
## Voice steering: listens on UDP 8790 for lines from game/voice_steer.py
## (local whisper speech-to-text) and hands each one on as a GI order.
## The packet is plain UTF-8 text; anything over 120 characters is cut.

signal heard(text: String)

const PORT := 8790
const MAX_CHARS := 120

var muted := true    # the MIC button in main.gd flips this
var _udp := PacketPeerUDP.new()


func _ready() -> void:
	if _udp.bind(PORT, "127.0.0.1") != OK:
		push_warning("voice: could not bind 127.0.0.1:%d (is another game running?)" % PORT)


func _process(_delta: float) -> void:
	while _udp.get_available_packet_count() > 0:
		var text := _udp.get_packet().get_string_from_utf8().strip_edges()
		if muted:
			continue   # keep draining so old words never fire later
		if text.length() > MAX_CHARS:
			text = text.substr(0, MAX_CHARS)
		if text != "":
			print("[voice] ", text)
			heard.emit(text)


func _exit_tree() -> void:
	_udp.close()

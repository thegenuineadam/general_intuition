extends Node
## Voice steering: listens on UDP 8790 for lines from game/voice_steer.py
## (local whisper speech-to-text) and hands each one on as a GI order.
## The packet is plain UTF-8 text; anything over 120 characters is cut.
##
## It also tells the sidecar (UDP 8791) whether to listen at all: "mic 1/0"
## for hands-free mode and "ptt 1/0" while the push-to-talk key is held, so
## nothing is transcribed while both are off and room chatter never queues up.

signal heard(text: String)

const PORT := 8790
const CONTROL_PORT := 8791
const MAX_CHARS := 120
const PTT_GRACE_MS := 3000   # a push-to-talk order may arrive this long after release

var muted := true    # the MIC button in main.gd flips this (use set_mic)
var _udp := PacketPeerUDP.new()
var _control := PacketPeerUDP.new()
var _ptt_held := false
var _ptt_until_ms := 0
var _resend := 0.0


func _ready() -> void:
	if _udp.bind(PORT, "127.0.0.1") != OK:
		push_warning("voice: could not bind 127.0.0.1:%d (is another game running?)" % PORT)
	_control.set_dest_address("127.0.0.1", CONTROL_PORT)
	_send_state()


func set_mic(on: bool) -> void:
	muted = not on
	_send_state()


func set_ptt(held: bool) -> void:
	if held == _ptt_held:
		return
	_ptt_held = held
	_ptt_until_ms = Time.get_ticks_msec() + PTT_GRACE_MS
	_control.put_packet(("ptt %d" % int(held)).to_utf8_buffer())


func _send_state() -> void:
	_control.put_packet(("mic %d" % int(not muted)).to_utf8_buffer())


func _process(delta: float) -> void:
	# Say the mic state again now and then, so a sidecar that started late agrees.
	_resend -= delta
	if _resend <= 0.0:
		_resend = 2.0
		_send_state()
	while _udp.get_available_packet_count() > 0:
		var text := _udp.get_packet().get_string_from_utf8().strip_edges()
		var by_ptt := _ptt_held or Time.get_ticks_msec() < _ptt_until_ms
		if muted and not by_ptt:
			continue   # keep draining so old words never fire later
		if text.length() > MAX_CHARS:
			text = text.substr(0, MAX_CHARS)
		if text != "":
			print("[voice] ", text)
			heard.emit(text)


func _exit_tree() -> void:
	_control.put_packet("ptt 0".to_utf8_buffer())
	_udp.close()
	_control.close()

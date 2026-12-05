extends RefCounted
## Poses the skinned hero (models/character.glb) in code, every frame: a walk
## cycle, breathing, a cast pose, a tuck in the air and a seated pose for the broom.
##
## The model comes in a T-pose with no animations. Each bone is turned by a
## rotation given in skeleton space (the model faces +Z, Y is up), which is
## turned into the bone's own frame through its parent's rest pose, so one
## rotation about X swings a leg forward or back whatever the bone's own axes are.

var skeleton: Skeleton3D
var _bone := {}           # name -> index
var _rest := {}           # name -> local rest Transform3D
var _parent_rot := {}     # name -> parent's global rest rotation (Quaternion)
var _arm_down := {}       # "Left"/"Right" -> rotation that lowers the T-pose arm to the side
var _arm_forward := {}    # "Left"/"Right" -> rotation that points the arm straight ahead
var _arm_broom := {}      # "Left"/"Right" -> rotation that reaches forward and down to a broom handle

const BONES := ["Hips", "Spine02", "Spine01", "Spine", "neck", "Head",
	"LeftUpLeg", "LeftLeg", "LeftFoot", "RightUpLeg", "RightLeg", "RightFoot",
	"LeftArm", "LeftForeArm", "RightArm", "RightForeArm"]


func _init(the_skeleton: Skeleton3D) -> void:
	skeleton = the_skeleton
	for name in BONES:
		var i := skeleton.find_bone(name)
		if i < 0:
			push_warning("hero rig: no bone named %s" % name)
			continue
		_bone[name] = i
		_rest[name] = skeleton.get_bone_rest(i)
		var parent := skeleton.get_bone_parent(i)
		_parent_rot[name] = skeleton.get_bone_global_rest(parent).basis.get_rotation_quaternion() if parent >= 0 else Quaternion.IDENTITY
	for side in ["Left", "Right"]:
		var out := 1.0 if side == "Left" else -1.0    # the model's left is +X (it faces +Z)
		var from := _bone_dir(side + "Arm", side + "ForeArm")
		_arm_down[side] = Quaternion(from, Vector3(out * 0.32, -1.0, 0.0).normalized())
		_arm_forward[side] = Quaternion(from, Vector3(out * 0.08, 0.12, 1.0).normalized())
		_arm_broom[side] = Quaternion(from, Vector3(out * 0.25, -0.75, 0.75).normalized())


## The direction a bone points in its rest pose, in skeleton space.
func _bone_dir(bone: String, child: String) -> Vector3:
	var a := skeleton.get_bone_global_rest(skeleton.find_bone(bone)).origin
	var b := skeleton.get_bone_global_rest(skeleton.find_bone(child)).origin
	return (b - a).normalized()


## Turn a bone by a rotation given in skeleton space, on top of its rest pose.
func _turn(name: String, q: Quaternion) -> void:
	if not _bone.has(name):
		return
	var p: Quaternion = _parent_rot[name]
	var local: Quaternion = (p.inverse() * q * p) * _rest[name].basis.get_rotation_quaternion()
	skeleton.set_bone_pose_rotation(_bone[name], local.normalized())


func _about_x(angle: float) -> Quaternion:
	return Quaternion(Vector3.RIGHT, angle)


## One frame of the pose.
##   phase: walk-cycle angle; run: 0 standing to 1 full speed; t: clock for idle motion
##   cast_k: 0 to 1 as the right arm raises the wand; air: 0 on the ground to 1 in the air
##   seated: on the broom (fly: 0 to 1 with flying speed)
func pose(phase: float, run: float, t: float, cast_k: float, air: float, seated: bool, fly := 0.0) -> void:
	var breathe := sin(t * 2.2)
	if seated:
		_pose_seated(t, cast_k, fly, breathe)
		return
	var s := sin(phase)                 # +1: left leg forward, right arm forward
	var c := cos(phase)
	var stride := 0.55 * run
	# Legs: the thigh swings (forward is a negative turn about X for a +Z-facing body),
	# the knee bends while the leg swings through, the foot stays level-ish.
	var tuck := air * 0.5
	var thigh_l := -s * stride - tuck
	var thigh_r := s * stride - tuck
	var knee_l := 0.08 + maxf(c, 0.0) * 0.9 * run + air * 0.8
	var knee_r := 0.08 + maxf(-c, 0.0) * 0.9 * run + air * 0.8
	_turn("LeftUpLeg", _about_x(thigh_l))
	_turn("RightUpLeg", _about_x(thigh_r))
	_turn("LeftLeg", _about_x(knee_l))
	_turn("RightLeg", _about_x(knee_r))
	_turn("LeftFoot", _about_x(-(thigh_l + knee_l) * 0.5))
	_turn("RightFoot", _about_x(-(thigh_r + knee_r) * 0.5))
	# Hips: bob twice per stride, sway and twist with the step; the spine twists back.
	if _bone.has("Hips"):
		var bob := -absf(c) * 0.045 * run + breathe * 0.004
		skeleton.set_bone_pose_position(_bone["Hips"], _rest["Hips"].origin + Vector3(0, bob, 0))
	var twist := s * 0.12 * run
	_turn("Hips", Quaternion(Vector3.UP, twist) * Quaternion(Vector3.BACK, s * 0.04 * run))
	_turn("Spine02", _about_x(0.06 * run) * Quaternion(Vector3.UP, -twist * 0.5))
	_turn("Spine01", _about_x(breathe * 0.012))
	_turn("Spine", Quaternion(Vector3.UP, -twist * 0.5))
	_turn("Head", _about_x(-0.05 * run + breathe * 0.01))
	# Arms: lowered from the T-pose, swinging against the legs, elbows a little bent.
	var swing_l := s * 0.5 * run
	var swing_r := -s * 0.5 * run
	var spread := air * 0.5             # arms lift out a little in the air
	_turn("LeftArm", _about_x(swing_l) * Quaternion(Vector3.BACK, spread) * _arm_down["Left"])
	_turn("LeftForeArm", _about_x(-0.25 - maxf(-swing_l, 0.0) * 0.6))
	var right_walk: Quaternion = _about_x(swing_r) * Quaternion(Vector3.BACK, -spread) * _arm_down["Right"]
	_turn("RightArm", right_walk.slerp(_arm_forward["Right"], cast_k))
	_turn("RightForeArm", _about_x(lerpf(-0.25 - maxf(-swing_r, 0.0) * 0.6, 0.0, cast_k)))


func _pose_seated(t: float, cast_k: float, fly: float, breathe: float) -> void:
	# Sitting side-saddle-free: thighs forward along the broom, shins hanging.
	var dangle := sin(t * 3.0) * 0.08
	_turn("LeftUpLeg", _about_x(-1.35) * Quaternion(Vector3.UP, 0.15))
	_turn("RightUpLeg", _about_x(-1.35) * Quaternion(Vector3.UP, -0.15))
	_turn("LeftLeg", _about_x(1.25 + dangle))
	_turn("RightLeg", _about_x(1.25 - dangle))
	_turn("LeftFoot", _about_x(-0.1))
	_turn("RightFoot", _about_x(-0.1))
	if _bone.has("Hips"):
		skeleton.set_bone_pose_position(_bone["Hips"], _rest["Hips"].origin + Vector3(0, breathe * 0.004, 0))
	_turn("Hips", Quaternion.IDENTITY)
	# Lean into the flight.
	_turn("Spine02", _about_x(0.15 + fly * 0.2))
	_turn("Spine01", _about_x(breathe * 0.012))
	_turn("Spine", Quaternion.IDENTITY)
	_turn("Head", _about_x(-0.2 - fly * 0.15))
	# Both hands on the handle in front; the right one lifts to cast.
	_turn("LeftArm", _arm_broom["Left"])
	_turn("LeftForeArm", _about_x(-0.3))
	_turn("RightArm", _arm_broom["Right"].slerp(_arm_forward["Right"], cast_k))
	_turn("RightForeArm", _about_x(lerpf(-0.3, 0.0, cast_k)))

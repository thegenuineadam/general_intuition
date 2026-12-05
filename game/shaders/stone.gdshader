// Castle stone, drawn by maths in world space, so any box or cylinder can use it.
//   walls:  blocks in running bond (each row shifted half a block)
//   floors: big flagstones (or planks, for the wooden floor)
// Each block gets its own shade, grain and chipped lighter edges; grooves
// between blocks are sunk in with bump mapping; walls get darker grime near
// the ground. (Per-cell shading like Peccy in Seattle's street ground.)
shader_type spatial;
render_mode blend_mix, cull_back, diffuse_burley;

#include "res://shaders/noise.gdshaderinc"

uniform vec3 base_color : source_color = vec3(0.56, 0.54, 0.51);
uniform vec3 mortar_color : source_color = vec3(0.28, 0.27, 0.26);
uniform vec2 block_size = vec2(1.2, 0.5);    // wall blocks: width, height (metres)
uniform vec2 floor_size = vec2(1.4, 1.1);    // floor stones (or planks: long and thin)
uniform float variation = 0.16;              // how much one block differs from the next
uniform float grain_amount = 0.3;
uniform float grime = 0.35;
uniform float groove_width = 0.035;          // metres
uniform float bump_depth = 0.016;            // metres
uniform float wood = 0.0;                    // 1 = planks: grain lines, knots, varnish
uniform float wetness = 0.0;                 // floors: damp puddles in low patches
uniform float soot = 0.35;                   // dark smoke stains, large scale

varying vec3 world_pos;
varying vec3 world_normal;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec3 n = abs(world_normal);
	bool is_floor = n.y > 0.7;
	vec2 p;
	vec2 size;
	if (is_floor) {
		p = world_pos.xz;
		size = floor_size;
	} else if (n.x > n.z) {
		p = world_pos.zy;
		size = block_size;
	} else {
		p = world_pos.xy;
		size = block_size;
	}

	// Which block are we on, and how far from its edge (in metres)?
	vec2 q = p / size;
	float row = floor(q.y);
	q.x += mod(row, 2.0) * 0.5 + hash12(vec2(row, 3.0)) * 5.0;
	// Irregular blocks: stretch each row differently and warp the joints sideways.
	q.x *= 0.75 + 0.5 * hash12(vec2(row, 8.0));
	if (!is_floor) q.x += (vnoise(vec2(q.x * 0.8, row * 7.3)) - 0.5) * 0.7;
	vec2 cell = floor(q);
	vec2 f = fract(q);
	vec2 edge = min(f, 1.0 - f) * size;
	float to_edge = min(edge.x, edge.y);
	// Wobble the groove a little so it is not ruler-straight.
	float wobble = (vnoise(p * 6.0) - 0.5) * 0.02;
	float groove = 1.0 - smoothstep(groove_width * 0.4, groove_width, to_edge + wobble);

	float near = 1.0 - smoothstep(8.0, 30.0, length(VERTEX));   // micro detail fades with distance
	float id = hash12(cell);
	float grain = fbm(p * 2.5 + id * 13.0);
	float speck = vnoise(p * 45.0);

	vec3 col = base_color * (1.0 + (id - 0.5) * 2.0 * variation);
	col *= mix(vec3(0.97, 1.0, 1.03), vec3(1.04, 1.0, 0.95), hash12(cell + 7.0));   // warm or cool stones
	col *= 1.0 - grain_amount * 0.5 + grain_amount * grain;
	col *= mix(1.0, 0.94 + 0.12 * speck, near);
	col *= 1.0 + 0.1 * (1.0 - smoothstep(groove_width, groove_width * 3.0, to_edge));  // worn edges
	vec3 mort = mortar_color * (0.8 + 0.5 * vnoise(p * 14.0));   // mortar has its own sandy tone
	col = mix(col, mort, groove);
	if (!is_floor) {
		// Grime and damp creep up from the ground.
		float dirt = 1.0 - smoothstep(0.0, 1.8 + grain, world_pos.y);
		col *= 1.0 - grime * dirt;
		col = mix(col, col * vec3(0.8, 0.78, 0.76), (1.0 - smoothstep(0.0, 0.7, world_pos.y)) * 0.5);   // damp, no moss
		// Sun-bleached tops, and soot streaks running down from torch height.
		col *= 1.0 + 0.14 * smoothstep(3.5, 7.0, world_pos.y);
		float streak = vnoise(vec2(p.x * 1.6, 2.0)) * fbm(vec2(p.x * 3.0, p.y * 0.35));
		col *= 1.0 - 0.28 * smoothstep(0.28, 0.6, streak) * smoothstep(0.5, 2.6, world_pos.y) * (1.0 - smoothstep(2.6, 5.5, world_pos.y));
	}
	// Big slow colour drift and soot, so long walls and floors are not repetitive.
	float large = fbm(p * 0.13 + 4.0);
	col *= 0.85 + 0.3 * large;
	col = mix(col, col * vec3(0.55, 0.52, 0.5), soot * smoothstep(0.55, 0.85, fbm(p * 0.35 + 11.0)));
	float rough = mix(0.82, 1.0, groove) - speck * 0.08;
	float extra_bump = 0.0;
	if (wood > 0.5) {
		// Grain runs along the long side of each plank.
		vec2 gp = size.x > size.y ? vec2(p.x * 0.5, p.y * 22.0) : vec2(p.x * 22.0, p.y * 0.5);
		float rings = sin((gp.y + gp.x * 0.0) + fbm(gp * 0.7 + id * 9.0) * 7.0);
		float lines = smoothstep(0.7, 1.0, rings);
		col *= 1.0 - 0.18 * lines - 0.08 * fbm(gp * 2.0);
		// A knot now and then.
		vec2 kc = cell + vec2(hash12(cell + 2.0), hash12(cell + 5.0));
		float knot = step(0.82, hash12(cell + 9.0)) * (1.0 - smoothstep(0.02, 0.1, length((q - kc) * size)));
		col = mix(col, col * 0.45, knot);
		rough = 0.45 + 0.25 * speck;           // varnish sheen
		extra_bump = lines * 0.2;
	}
	if (is_floor && wetness > 0.0) {
		float puddle = smoothstep(0.52, 0.62, fbm(p * 0.22 + 31.0)) * wetness;
		col *= 1.0 - 0.45 * puddle;
		rough = mix(rough, 0.08, puddle);
		extra_bump -= puddle * 0.8;
	}
	ALBEDO = col;
	ROUGHNESS = clamp(rough, 0.04, 1.0);

	// Rounded block edges sloping into a deep joint, plus chips and pits.
	float round_edge = smoothstep(0.0, groove_width * 3.5, to_edge);
	float chip = smoothstep(0.62, 0.85, vnoise(p * 9.0 + id * 20.0)) * (1.0 - round_edge);
	float height = round_edge * (1.0 - groove) * (0.6 + 0.4 * grain) - groove * 0.8 - chip * 0.4
		- speck * 0.12 * near + (vnoise(p * 4.0 + id * 5.0) - 0.5) * 0.3 + extra_bump;
	NORMAL = bump_normal(VERTEX, NORMAL, height * bump_depth * 1.5);
	AO = mix(1.0, 0.3, groove) * (0.9 + 0.1 * round_edge);
}

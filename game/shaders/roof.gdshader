// Slate roof tiles for tower roofs, laid in rows of overlapping scallops.
// Uses the mesh's own UV (around, up), so it fits cones and boxes alike.
shader_type spatial;
render_mode blend_mix, cull_back, diffuse_burley;

#include "res://shaders/noise.gdshaderinc"

uniform vec3 base_color : source_color = vec3(0.24, 0.25, 0.29);
uniform vec2 tiles = vec2(20.0, 9.0);   // tiles around, rows up
uniform float moss = 0.15;

void fragment() {
	vec2 q = vec2(UV.x * tiles.x, (1.0 - UV.y) * tiles.y);
	float row = floor(q.y);
	q.x += mod(row, 2.0) * 0.5;
	vec2 cell = floor(q);
	vec2 f = fract(q);
	float id = hash12(cell + 3.0);
	// Rounded lower edge of each tile.
	float scallop = length(vec2(f.x - 0.5, f.y * 0.9 - 0.1));
	float edge = smoothstep(0.55, 0.62, scallop);
	vec3 col = base_color * (0.8 + 0.4 * id);
	col = mix(col, col * vec3(0.9, 1.05, 0.9), moss * step(0.8, id));
	col *= 1.0 - 0.45 * edge;
	col *= 0.85 + 0.3 * fbm(UV * 40.0);
	ALBEDO = col;
	ROUGHNESS = 0.55 + 0.3 * id;
	NORMAL = bump_normal(VERTEX, NORMAL, (1.0 - edge) * (0.5 + f.y * 0.5) * 0.03);
}

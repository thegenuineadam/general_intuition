// A warm evening sky: a gradient from horizon to zenith, a thin bright haze
// band just above the horizon, a soft glow around the sun and a sun disc.
// Below the horizon it fades to the ground colour. The horizon colour is also
// the fog colour, so far geometry melts into the sky.
//
// The zenith is kept grey-lavender on purpose: GI is told to find a BLUE
// ring in the sky, so the sky itself must not be blue.
shader_type sky;

uniform vec3 zenith : source_color = vec3(0.42, 0.44, 0.55);
uniform vec3 horizon : source_color = vec3(0.93, 0.78, 0.66);
uniform vec3 ground : source_color = vec3(0.30, 0.28, 0.27);
uniform float haze_band = 0.14;
uniform float sun_glow = 1.0;
uniform float sun_size = 0.012;

void sky() {
	vec3 d = EYEDIR;
	float up = max(d.y, 0.0);
	vec3 col = mix(horizon, zenith, pow(up, 0.5));
	// Haze: a brighter band hugging the horizon.
	col += (horizon - zenith * 0.5) * haze_band * exp(-up * 16.0);

	float toward_sun = max(dot(d, LIGHT0_DIRECTION), 0.0);
	vec3 sun = LIGHT0_COLOR * LIGHT0_ENERGY;
	// Glow around the sun: a wide soft halo plus a tighter bright one.
	col += sun * sun_glow * (0.01 * pow(toward_sun, 3.0) + 0.06 * pow(toward_sun, 24.0) + 0.3 * pow(toward_sun, 220.0));
	// Warm the horizon on the sun's side.
	col += vec3(1.0, 0.45, 0.18) * 0.08 * pow(toward_sun, 4.0) * exp(-up * 6.0);
	// The sun disc, a little darker at its edge.
	float angle = acos(clamp(dot(d, LIGHT0_DIRECTION), -1.0, 1.0));
	float disc = 1.0 - smoothstep(sun_size * 0.8, sun_size, angle);
	col += sun * 6.0 * disc * (1.0 - 0.4 * angle / sun_size);

	if (d.y < 0.0) {
		col = mix(horizon, ground, pow(-d.y, 0.35));
	}
	COLOR = col;
}

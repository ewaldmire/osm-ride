shader_type spatial;
render_mode cull_disabled;

#include "res://shaders/common.gdshaderinc"

uniform vec3 base_color : source_color = vec3(0.18, 0.34, 0.10);
uniform float sway = 1.0;
uniform float crown_height = 6.0;
uniform float lump = 0.0;
uniform bool cheap = false;

varying vec3 wpos;
varying float local_h;
varying vec4 tint;

void vertex() {
	tint = INSTANCE_CUSTOM;
	local_h = VERTEX.y;
	if (lump > 0.0) {
		vec3 q = VERTEX * 0.9 + vec3(tint.r * 37.0, tint.g * 11.0, 0.0);
		float l = (vnoise3(q) - 0.5) * lump + (vnoise3(q * 2.6) - 0.5) * lump * 0.45;
		VERTEX += NORMAL * l;
	}
	vec3 w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float k = max(VERTEX.y - 1.0, 0.0) * 0.012 * sway;
	float s = sin(TIME * 1.1 + w.x * 0.13 + w.z * 0.09) + 0.4 * sin(TIME * 2.7 + w.x * 0.7);
	VERTEX.x += s * k;
	VERTEX.z += s * k * 0.6;
	wpos = w;
}

void fragment() {
	float n = cheap ? vnoise3(wpos * 1.4) : vnoise3(wpos * 1.4) * 0.55 + vnoise3(wpos * 4.5) * 0.45;
	vec3 c = base_color * (0.75 + 0.5 * tint.r);
	c = mix(c, c * vec3(1.25, 1.1, 0.7), tint.g * 0.6);
	c *= 0.6 + 0.65 * n;
	c *= mix(0.55, 1.05, clamp(local_h / crown_height, 0.0, 1.0));
	ALBEDO = c;
	ROUGHNESS = 0.85;
	SPECULAR = 0.25;
	BACKLIGHT = c * 0.5;
}

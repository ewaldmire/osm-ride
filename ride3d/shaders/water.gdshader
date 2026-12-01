shader_type spatial;
render_mode blend_mix, depth_draw_always, cull_disabled, specular_schlick_ggx;

#include "res://shaders/common.gdshaderinc"

uniform sampler2D depth_tex : hint_depth_texture, filter_linear_mipmap;
uniform vec3 shallow_color : source_color = vec3(0.22, 0.68, 0.66);
uniform vec3 deep_color : source_color = vec3(0.02, 0.15, 0.27);

varying vec3 wpos;

vec2 wgrad(vec2 p, vec2 d, float k, float a, float s, float t) {
	d = normalize(d);
	return d * k * a * cos(dot(d, p) * k + t * s);
}

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float t = TIME;
	vec2 p = wpos.xz;
	vec2 g = vec2(0.0);
	g += wgrad(p, vec2(1.0, 0.35), 0.18, 0.10, 0.9, t);
	g += wgrad(p, vec2(-0.6, 1.0), 0.31, 0.05, 1.3, t);
	g += wgrad(p, vec2(0.2, -1.0), 0.55, 0.025, 1.9, t);
	g += wgrad(p, vec2(-1.0, -0.4), 1.10, 0.010, 2.6, t);
	g += wgrad(p, vec2(0.7, 0.7), 2.30, 0.005, 3.7, t);
	float ripple = vnoise(p * 1.8 + vec2(t * 0.35, t * 0.2)) - 0.5;
	g += vec2(ripple, -ripple) * 0.06;
	vec3 n = normalize(vec3(-g.x, 1.0, -g.y));
	NORMAL = normalize((VIEW_MATRIX * vec4(n, 0.0)).xyz);

	float depth = texture(depth_tex, SCREEN_UV).r;
	vec4 v = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, depth, 1.0);
	v.xyz /= v.w;
	float water_depth = max(VERTEX.z - v.z, 0.0);

	float k = 1.0 - exp(-water_depth * 0.22);
	vec3 col = mix(shallow_color, deep_color, k);

	float foam_band = 1.0 - smoothstep(0.0, 0.9, water_depth);
	float foam_noise = vnoise(p * 3.0 + vec2(t * 0.6, -t * 0.4));
	float foam = foam_band * smoothstep(0.35, 0.75, foam_noise + foam_band * 0.4);

	ALBEDO = mix(col, vec3(0.92, 0.95, 0.95), foam);
	ALPHA = clamp(0.45 + k * 0.6 + foam, 0.0, 1.0);
	ROUGHNESS = mix(0.03, 0.6, foam);
	METALLIC = 0.0;
	SPECULAR = 0.55;
}

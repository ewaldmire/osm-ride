shader_type spatial;
// Phone version of water.gdshader: opaque, no depth/screen texture reads (on mobile GPUs
// those force an extra full-screen copy every frame). Same moving waves and sky reflection.
render_mode cull_disabled, specular_schlick_ggx;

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
	vec2 g = wgrad(wpos.xz, vec2(1.0, 0.35), 0.18, 0.10, 0.9, t)
		+ wgrad(wpos.xz, vec2(-0.6, 1.0), 0.31, 0.05, 1.3, t)
		+ wgrad(wpos.xz, vec2(0.2, -1.0), 0.55, 0.025, 1.9, t);
	vec3 n = normalize(vec3(-g.x, 1.0, -g.y));
	NORMAL = normalize((VIEW_MATRIX * vec4(n, 0.0)).xyz);
	ALBEDO = mix(deep_color, shallow_color, 0.3);
	ROUGHNESS = 0.06;
	METALLIC = 0.0;
	SPECULAR = 0.55;
}

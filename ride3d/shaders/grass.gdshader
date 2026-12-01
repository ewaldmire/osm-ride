shader_type spatial;
render_mode cull_disabled;

varying vec4 tint;

void vertex() {
	tint = INSTANCE_CUSTOM;
	vec3 w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float k = UV.y * UV.y;
	float s = sin(TIME * 1.7 + w.x * 0.35 + w.z * 0.25) * 0.07 + sin(TIME * 3.3 + w.x * 1.4 + w.z) * 0.02;
	VERTEX.x += s * k;
	VERTEX.z += s * k * 0.5;
}

void fragment() {
	vec3 base = vec3(0.07, 0.15, 0.03);
	vec3 tip = vec3(0.36, 0.46, 0.15);
	vec3 c = mix(base, tip, UV.y) * (0.8 + 0.4 * tint.r);
	c = mix(c, vec3(0.58, 0.52, 0.30), tint.g * 0.55 * UV.y);
	ALBEDO = c;
	ROUGHNESS = 0.9;
	SPECULAR = 0.2;
	BACKLIGHT = c * 0.6;
	NORMAL = normalize(mix(NORMAL, (VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz, 0.65));
}

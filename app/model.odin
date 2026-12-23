package main

// GLB objects: conventional meshes drawn into the same scene target as the
// splats, so they share the camera, the depth buffer and the pixel-art post pass.
//
// pixlsplat bakes its models (toad.glb & co.) into surfels offline. sandtable
// keeps them as meshes instead, because objects are the editable part of a level
// and the terrain is not. What carries over from pixlsplat:
//   - the pivot sits at the bottom centre of the bounds, so a model stands on
//     the ground at its position (stand_on_ground there)
//   - one fixed sun with a high ambient, so the form survives palette
//     quantisation without real lighting
//   - the model's colours go into the extracted palette (model_scene_palette
//     there), otherwise a red car snaps to the nearest brick or roof colour
//   - opaque output (alpha 1) into the premultiplied target, so the post pass
//     counts the model as solid coverage and draws its ink outline
//
// owgpu's glb/ reads the files, its draw/solid.odin draws.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"

import "../../owgpu/draw"
import "../../owgpu/glb"

Model_Asset :: struct {
	path:      string,
	parts:     []Model_Part,
	materials: []Model_Material,
	pivot:     [3]f32,  // bottom centre of the bounds, model space
	size:      [3]f32,  // bounds size, model space
	colors:    [][4]u8, // albedo samples, for palette extraction
	missing:   bool,    // a level's model that did not load: path only, no mesh
}

Model_Part :: struct {
	mesh:     draw.Solid_Mesh,
	material: int,
}

Model_Material :: struct {
	tint:    [4]f32,
	texture: draw.Solid_Texture, // empty: none
}

// Sun from the upper left of the default 45 degree game view, as in the
// Commandos art: lit roofs, darker south-east faces.
SUN :: draw.Light{dir = {-0.45, -0.8, -0.4}, ambient = 0.55}

load_model_asset :: proc(d: ^Draw, path: string) -> (a: Model_Asset, ok: bool) {
	m, err := glb.load(path)
	if err != "" {
		fmt.eprintf("model %s: %s\n", path, err)
		return {}, false
	}
	defer glb.destroy(&m)

	a.path = strings.clone(path)
	a.size = m.hi - m.lo
	a.pivot = {(m.lo.x + m.hi.x) * 0.5, m.lo.y, (m.lo.z + m.hi.z) * 0.5}
	a.colors = model_colors(m)
	a.materials = make([]Model_Material, len(m.materials))
	for mat, i in m.materials {
		a.materials[i].tint = mat.colour
		if mat.image < 0 do continue
		im := m.images[mat.image]
		a.materials[i].texture = draw.solid_texture(d.g, &d.solid, u32(im.w), u32(im.h), im.texels)
	}
	a.parts = make([]Model_Part, len(m.parts))
	for p, i in m.parts {
		vertices := make([]draw.Solid_Vertex, len(p.vertices))
		defer delete(vertices)
		for v, k in p.vertices do vertices[k] = {pos = v.pos, normal = v.normal, uv = v.uv, colour = v.colour}
		a.parts[i] = {draw.solid_mesh(d.g, vertices, p.indices), p.material}
	}
	return a, true
}

release_model_asset :: proc(a: ^Model_Asset) {
	if a == nil do return
	for &p in a.parts do draw.solid_mesh_free(&p.mesh)
	for &m in a.materials do draw.solid_texture_free(&m.texture)
	delete(a.parts)
	delete(a.materials)
	delete(a.colors)
	delete(a.path)
	a^ = {}
}

// Model space (metres) -> world: scale by object scale x world units per metre,
// rotate about the pivot, tilt +Y onto `t.up` (terrain alignment), then move
// the pivot to `t.position`. Euler XYZ in radians; only yaw is driven for now.
model_matrix :: proc(a: Model_Asset, t: Transform, world_scale: f32) -> Mat4 {
	return linalg.matrix4_translate(t.position) *
		tilt_matrix(t.up) *
		linalg.matrix4_from_euler_angles_xyz(t.rotation.x, t.rotation.y, t.rotation.z) *
		linalg.matrix4_scale(t.scale * world_scale) *
		linalg.matrix4_translate(-a.pivot)
}

// Shortest rotation taking +Y to `up`. Zero or straight up: identity.
tilt_matrix :: proc(up: [3]f32) -> Mat4 {
	l := linalg.length(up)
	if l < 1e-9 do return 1
	u := up / l
	axis := [3]f32{u.z, 0, -u.x} // +Y x up
	s := math.sqrt(axis.x * axis.x + axis.z * axis.z)
	if s < 1e-7 do return 1 if u.y > 0 else linalg.matrix4_rotate(math.PI, [3]f32{1, 0, 0})
	return linalg.matrix4_rotate(math.atan2(s, u.y), axis / s)
}

// Into the scene, before the splats: the model writes depth, the splats test
// against it.
model_draw :: proc(d: ^Draw, a: ^Model_Asset, t: Transform, world_scale: f32, view_proj: Mat4) {
	world := model_matrix(a^, t, world_scale)
	for p in a.parts {
		m := &a.materials[p.material]
		draw.solid_add(&d.solid, p.mesh, view_proj, world, light = SUN, tint = m.tint, texture = &m.texture)
	}
}

// A few thousand albedo samples: each material's base colour times its texture,
// or its corners' colours.
MODEL_COLOUR_SAMPLES :: 4096

model_colors :: proc(m: glb.Model) -> [][4]u8 {
	out := make([dynamic][4]u8, 0, MODEL_COLOUR_SAMPLES)
	per := MODEL_COLOUR_SAMPLES / len(m.materials)
	for mat, i in m.materials {
		tint := linalg.clamp(mat.colour, 0, 1)
		if mat.image < 0 {
			if painted(&out, m, i, tint, per) do continue
			for _ in 0 ..< per / 16 do append(&out, [4]u8{u8(tint.r * 255), u8(tint.g * 255), u8(tint.b * 255), 255})
			continue
		}
		texels := m.images[mat.image].texels
		step := max(1, len(texels) / per)
		for k := 0; k < len(texels); k += step {
			c := texels[k]
			if c.a < 128 do continue
			append(&out, [4]u8{u8(f32(c.r) * tint.r), u8(f32(c.g) * tint.g), u8(f32(c.b) * tint.b), 255})
		}
	}
	return out[:]
}

// The same of a material whose colours are its corners' (the trains'); false
// if they are all white, which is a material of one colour.
painted :: proc(out: ^[dynamic][4]u8, m: glb.Model, material: int, tint: [4]f32, per: int) -> bool {
	corners, coloured := 0, false
	for p in m.parts do if p.material == material {
		corners += len(p.vertices)
		for v in p.vertices do if v.colour.rgb != 255 {
			coloured = true
			break
		}
	}
	if !coloured do return false
	step, next := max(1, corners / per), 0
	for p in m.parts do if p.material == material {
		for ; next < len(p.vertices); next += step {
			c := p.vertices[next].colour
			append(out, [4]u8{u8(f32(c.r) * tint.r), u8(f32(c.g) * tint.g), u8(f32(c.b) * tint.b), 255})
		}
		next -= len(p.vertices)
	}
	return true
}

// Cloud colours plus the model's, the model taking about `share` of the samples
// extract_palette sees. The model samples are spread with a stride that is
// coprime to typical lengths so extract_palette's own stride does not alias.
mix_palette_colors :: proc(cloud, model: [][4]u8, share: f32) -> [][4]u8 {
	if len(model) == 0 || len(cloud) == 0 do return nil
	extra := int(f32(len(cloud)) * share / (1 - share))
	out := make([][4]u8, len(cloud) + extra)
	copy(out, cloud)
	for j in 0 ..< extra {
		out[len(cloud) + j] = model[(j * 7919) % len(model)]
	}
	return out
}

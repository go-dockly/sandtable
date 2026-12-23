package main

// The capture: loading it, and its splats on the GPU.
//
// osplat does both (spz/ and cpu/ply.odin load, render/ projects, sorts and
// draws), so a capture looks here as it does in osplat, and a splat is 32
// bytes. What is sandtable's own:
//   - the positions, colours and opacities are kept on the CPU too, for the
//     terrain (terrain/) and the palette (pixelart/palette.odin)
//   - when to sort (splats_encode): the game camera's splats keep their order
//     until it has turned, zoomed or panned far enough; in between they are
//     only moved, and a still camera costs nothing
//   - crisp: an opaque ellipse out to 1.5 sigma (pixlsplat's SPLAT_STD_DEV),
//     depth tested. Splats below `crisp_alpha` opacity are dropped. 0.35 is a
//     guess to tune per cloud. Soft splats are tested but write no depth.

import "core:fmt"
import "core:math/linalg"
import "core:strings"

import "vendor:wgpu"

import "../../osplat/cpu"
import "../../owgpu/gpu"
import "../../osplat/render"
import "../../osplat/spz"

Splat_View :: struct {
	count:   int,
	center:  [3]f32,
	extent:  f32,
	name:    string,
	pos:     [][3]f32,
	colors:  [][4]u8, // base colour per splat, for palette extraction
	opacity: []f32,   // per splat, for the terrain (terrain/terrain.odin)

	frame:   wgpu.Buffer, // osplat's splats want the grid's matrix; not used here
	splats:  render.Splats,
	project: render.Project,
	sort:    render.Sort,
	draw:    render.Draw,
	last:    Splat_Camera, // what the splats are projected for
	sorted:  Splat_Camera, // and what they were sorted for
}

Splat_Camera :: struct {
	using cam: cpu.Project_Camera,
	valid:     bool,
	fwd:       [3]f32,
	target:    [3]f32,
	half:      [2]f32, // the orthographic view's half width and height
}

// Loads a splat cloud from either an .spz or a 3DGS .ply file, told apart by
// their contents, in SPZ's frame (RUB, y up). err: "" if it loaded, else what
// went wrong, temp allocated.
load_view :: proc(g: ^gpu.Device, path: string) -> (view: Splat_View, err: string) {
	cloud: []cpu.Packed_Splat
	info: cpu.Load_Info
	if spz.file_is_ply(path) {
		perr: cpu.Ply_Error
		detail: string
		cloud, info, perr, detail = cpu.load_ply(path)
		if perr != .None do return {}, fmt.tprintf("%v %s", perr, detail)
	} else {
		sinfo: spz.Spz_Info
		cloud, sinfo, err = spz.load_spz(path)
		if err != "" do return {}, err
		info = sinfo.load
	}
	defer delete(cloud)
	if len(cloud) == 0 do return {}, "no splats in it"

	view, err = view_of(g, cloud, info.center, info.extent)
	view.name = strings.clone(path)
	return
}

// A capture of these splats, which are copied.
view_of :: proc(g: ^gpu.Device, cloud: []cpu.Packed_Splat, center: [3]f32, extent: f32) -> (view: Splat_View, err: string) {
	view.count = len(cloud)
	view.center = center
	view.extent = extent if extent >= 1e-4 else 1
	view.pos = make([][3]f32, len(cloud))
	view.colors = make([][4]u8, len(cloud))
	view.opacity = make([]f32, len(cloud))
	for s, i in cloud {
		c := transmute([4]u8)s.rgba
		view.pos[i] = s.pos
		view.colors[i] = {c.r, c.g, c.b, 255}
		view.opacity[i] = f32(c.a) / 255
	}
	view.frame = wgpu.DeviceCreateBuffer(g.device, &{label = "frame", usage = {.Uniform}, size = size_of(Mat4)})
	ok: bool
	view.splats, ok = render.splats_init(g, cloud, view.frame)
	if ok do view.project, ok = render.project_init(g, &view.splats)
	if ok do view.sort, ok = render.sort_init(g, "depth sort", view.project.count, view.project.keys, view.project.values, view.project.args, cpu.DEPTH_KEY_BITS)
	if ok do view.draw, ok = render.draw_init(g, &view.project)
	if !ok {
		release_view(&view)
		return {}, "the GPU cannot hold it (the error is printed above)"
	}
	return
}

release_view :: proc(v: ^Splat_View) {
	if v == nil do return
	render.draw_destroy(&v.draw)
	render.sort_destroy(&v.sort)
	render.project_destroy(&v.project)
	render.splats_destroy(&v.splats)
	gpu.release_buffer(v.frame)
	delete(v.pos)
	delete(v.colors)
	delete(v.opacity)
	delete(v.name)
	v^ = {}
}

Splat_Work :: enum {
	None,  // as they are
	Move,  // the same splats in the same order, where they are now
	Sort,
}

// What the splats need for a camera, having been projected for `last` and
// sorted for `sorted`.
//
// A move only changes the order through perspective: in the orthographic game
// camera every splat's depth shifts by the same amount. But only the splats
// that reach its view and a margin around it (cpu.CULL_MARGIN) are sorted, so
// it sorts when it has panned through half that margin, zoomed, or turned.
// Its position is not a trigger: turning swings the position round the
// target, and the direction already covers that. The free camera sorts
// whenever it moves.
splat_work :: proc(last, sorted, now: Splat_Camera) -> Splat_Work {
	if !sorted.valid || sorted.ortho != now.ortho || sorted.screen != now.screen do return .Sort
	if last.view == now.view && last.proj == now.proj do return .None
	if !now.ortho do return .Sort
	if linalg.dot(now.fwd, sorted.fwd) < cpu.RESORT_COS do return .Sort
	if abs(now.half.y - sorted.half.y) > cpu.RESORT_ZOOM * now.half.y do return .Sort
	if linalg.length(now.target - sorted.target) > 0.5 * cpu.CULL_MARGIN * min(now.half.x, now.half.y) do return .Sort
	return .Move
}

// The camera's splats, projected and in order, before the scene pass.
splats_encode :: proc(d: ^Draw, v: ^Splat_View, enc: wgpu.CommandEncoder, now: Splat_Camera) -> Splat_Work {
	work := splat_work(v.last, v.sorted, now)
	switch work {
	case .None:
		return .None
	case .Move:
		render.project_set_camera(d.g, &v.project, now.cam, write_src = true, reset = false)
		render.reproject_encode(&v.project, enc, &d.timer)
	case .Sort:
		render.project_set_camera(d.g, &v.project, now.cam, write_src = now.ortho)
		render.project_encode(&v.project, enc, &d.timer)
		render.sort_encode(&v.sort, enc, &d.timer)
		v.sorted = now
	}
	v.last = now
	return work
}

// Into the scene pass, after the solid things: they are tested against those.
// first: only that many, the farthest; 0: all.
splats_draw :: proc(d: ^Draw, v: ^Splat_View, pass: wgpu.RenderPassEncoder, crisp: bool, crisp_alpha: f32, first: u32 = 0) {
	render.draw_set_frame(d.g, &v.draw, v.last.screen, crisp_alpha)
	render.draw_encode(&v.draw, pass, crisp, first)
}

package main

// --check: what the GPU draws beside what it should, as osplat's --check does
// (its check/). Prints one line a check, every detail when one fails or with
// --verbose, and exits 1 if any failed. osplat checks its own passes, the
// projection and the sort among them; these are sandtable's:
//
//   post      the pixel-art pass against pixelart/reference.odin, on noise that
//             reaches every branch, in every combination of its settings
//   upscale   the art over a window, at whole and broken scales
//   depth     splats and solid things in one scene: what is in front shows,
//             soft and crisp, in both cameras
//   sorting   a splat kept between two sorts lands where a fresh sort puts it

import "core:fmt"
import "core:math/linalg"

import "vendor:wgpu"

import "../../osplat/check"
import "../../osplat/cpu"
import "../../owgpu/gpu"
import "../../owgpu/draw"

import "../pixelart"

run_checks :: proc(d: ^Draw) -> bool {
	check.begin()
	check.done("post", check_post(d))
	check.done("upscale", check_upscale(d))
	check.done("depth", check_depth(d))
	check.done("sorting", check_sorting(d))
	if gpu.errors > 0 {
		fmt.eprintfln("%d wgpu errors (the first are printed above)", gpu.errors)
		check.done("no wgpu errors", false)
	}
	return check.summary("post, upscale, depth, sorting")
}

// The same numbers every run.
@(private = "file")
rnd :: proc(seed: ^u32) -> u32 {
	seed^ ~= seed^ << 13
	seed^ ~= seed^ >> 17
	seed^ ~= seed^ << 5
	return seed^
}

// A texture of the surface's format holding these RGBA texels.
@(private = "file")
Picture :: struct {
	texture: wgpu.Texture,
	view:    wgpu.TextureView,
}

@(private = "file")
picture :: proc(g: ^gpu.Device, w, h: int, texels: [][4]u8 = nil) -> (p: Picture) {
	p.texture = wgpu.DeviceCreateTexture(g.device, &{
		label = "check", usage = {.TextureBinding, .RenderAttachment, .CopyDst, .CopySrc}, dimension = ._2D,
		size = {u32(w), u32(h), 1}, format = g.config.format, mipLevelCount = 1, sampleCount = 1,
	})
	p.view = wgpu.TextureCreateView(p.texture, nil)
	if texels == nil do return
	stored := make([][4]u8, len(texels), context.temp_allocator)
	bgra := g.config.format == .BGRA8Unorm || g.config.format == .BGRA8UnormSrgb
	for t, i in texels do stored[i] = t.bgra if bgra else t
	wgpu.QueueWriteTexture(g.queue, &{texture = p.texture}, raw_data(stored), uint(len(stored) * 4), &{bytesPerRow = u32(w * 4), rowsPerImage = u32(h)}, &{u32(w), u32(h), 1})
	return
}

@(private = "file")
picture_free :: proc(p: ^Picture) {
	wgpu.TextureViewRelease(p.view)
	wgpu.TextureDestroy(p.texture)
	wgpu.TextureRelease(p.texture)
	p^ = {}
}

// How many pixels are over `most` steps of 255 from what is wanted, and the
// farthest.
@(private = "file")
compare :: proc(got: [][4]u8, want: [][3]f32, most: f32) -> (off: int, worst: f32) {
	for w, i in want {
		e: f32
		for c in 0 ..< 3 do e = max(e, abs(f32(got[i][c]) - clamp(w[c], 0, 1) * 255))
		worst = max(worst, e)
		if e > most do off += 1
	}
	return
}

@(private = "file")
check_post :: proc(d: ^Draw) -> bool {
	W, H :: 64, 48
	seed := u32(1)
	// blobs of one colour with see-through rims and holes, so solid cells,
	// edges, dots, ties and haze all occur
	noise :: proc(seed: ^u32, w, h: int) -> [][4]u8 {
		px := make([][4]u8, w * h, context.temp_allocator)
		for _ in 0 ..< 220 {
			r := rnd(seed)
			x, y, size := int(r % u32(w)), int(r >> 8 % u32(h)), 1 + int(r >> 16 % 9)
			c := rnd(seed)
			a := u32(255) if r >> 28 < 9 else c >> 24
			for j in y ..< min(y + size, h) do for i in x ..< min(x + size, w) {
				jitter := rnd(seed) & 15
				col: [4]u8
				for k in 0 ..< 3 do col[k] = u8(min((c >> u32(8 * k) & 255) + jitter, 255) * a / 255)
				col.a = u8(a)
				px[j * w + i] = col
			}
		}
		return px
	}
	colours := make([][4]u8, 40, context.temp_allocator)
	for &c in colours do c = transmute([4]u8)(rnd(&seed) | 0xff000000)
	kept := d.post.palette
	defer d.post.palette = kept
	d.post.palette = pixelart.palette_of(colours[:31], colours[31:], BACKGROUND)
	d.post.palette.colours[0] = d.post.palette.background // as build_palette has it

	ok := true
	pixels, off_all := 0, 0
	for ss in i32(1) ..= 2 {
		src_px := noise(&seed, W * int(ss), H * int(ss))
		src := picture(d.g, W * int(ss), H * int(ss), src_px)
		defer picture_free(&src)
		dst := picture(d.g, W, H)
		defer picture_free(&dst)
		for bits in 0 ..< 32 {
			s := pixelart.Settings{ss = ss, quant = bits & 1 != 0, crisp = bits & 2 != 0, outline = bits & 4 != 0, dither = 1 if bits & 8 != 0 else 0, grade = 0.5 if bits & 16 != 0 else 0}
			enc := wgpu.DeviceCreateCommandEncoder(d.g.device, nil)
			pixelart.post_encode(d.g, &d.post, enc, src.view, dst.view, W, H, s)
			gpu.submit_wait(d.g, enc)
			got, read := gpu.read_texture(d.g, dst.texture, W, H, context.temp_allocator)
			if !read do return false
			want := pixelart.resolve(src_px, W, H, s, d.post.palette, context.temp_allocator)
			off, worst := compare(got, want, 1)
			// two palette colours as near as f32 can tell may go either way
			fine := off <= W * H / 1000
			ok &&= fine
			off_all += off
			pixels += W * H
			check.line("check post ss %d palette %v crisp %v outline %v dither %v grade %v: %d of %d pixels off, worst %.1f of 255  |  %s",
				ss, s.quant, s.crisp, s.outline, s.dither, s.grade, off, W * H, worst, "ok" if fine else "MISMATCH")
		}
	}
	check.headline("check post       %d pixels in 64 settings, %d off  |  %s", pixels, off_all, "ok" if ok else "MISMATCH")
	return ok
}

@(private = "file")
check_upscale :: proc(d: ^Draw) -> bool {
	W, H, OUT_W, OUT_H :: 24, 16, 160, 112
	seed := u32(7)
	art := make([][4]u8, W * H, context.temp_allocator)
	for &p in art do p = transmute([4]u8)(rnd(&seed) | 0xff000000)
	src := picture(d.g, W, H, art)
	defer picture_free(&src)
	dst := picture(d.g, OUT_W, OUT_H)
	defer picture_free(&dst)
	ok := true
	Case :: struct {
		origin: [2]f32,
		scale:  f32,
	}
	for c in ([]Case{{{0, 0}, 4}, {{-6.46, -23.77}, 8.679}, {{3.5, 2.25}, 5.37}, {{10, 10}, 1}}) {
		enc := wgpu.DeviceCreateCommandEncoder(d.g.device, nil)
		pixelart.upscale_encode(d.g, &d.upscale, enc, src.view, dst.view, c.origin, c.scale)
		gpu.submit_wait(d.g, enc)
		got, read := gpu.read_texture(d.g, dst.texture, OUT_W, OUT_H, context.temp_allocator)
		if !read do return false
		want := make([][3]f32, OUT_W * OUT_H, context.temp_allocator)
		for y in 0 ..< OUT_H do for x in 0 ..< OUT_W do want[y * OUT_W + x] = pixelart.upscaled(art, W, H, c.origin, c.scale, x, y)
		// a sampler's weights have 8 bits
		off, worst := compare(got, want, 2)
		fine := off <= OUT_W * OUT_H / 1000
		ok &&= fine
		check.line("check upscale at %v, scale %.3f: %d of %d pixels off, worst %.1f of 255  |  %s", c.origin, c.scale, off, OUT_W * OUT_H, worst, "ok" if fine else "MISMATCH")
	}
	return ok
}

// Two splats side by side, left one before and right one behind a solid
// board: the left shows its colour, the right the board's.
@(private = "file")
check_depth :: proc(d: ^Draw) -> bool {
	splat :: proc(pos: [3]f32, rgb: [3]u8) -> cpu.Packed_Splat {
		return {pos = pos, rgba = transmute(u32)[4]u8{rgb.r, rgb.g, rgb.b, 255}, rot = {0, 0, 0, 1}, scale = {0.4, 0.4, 0.4, 0}}
	}
	view, err := view_of(d.g, {splat({-1.5, 0, 1}, {255, 0, 0}), splat({1.5, 0, -1}, {0, 0, 255})}, 0, 4)
	if err != "" do return false
	defer release_view(&view)

	ok := true
	for ortho in ([]bool{true, false}) do for crisp in ([]bool{true, false}) {
		SIZE :: 64
		c := Camera{position = {0, 0, 10}, target = 0, fovy = 6 if ortho else 40, ortho = ortho}
		now := Splat_Camera{valid = true, fwd = {0, 0, -1}, half = 3}
		now.cam = {view = camera_view(c), proj = camera_projection(c, 1, 1, 20), screen = SIZE, near = 1, far = 20, ortho = ortho}
		vp := now.proj * now.view
		enc := wgpu.DeviceCreateCommandEncoder(d.g.device, nil)
		splats_encode(d, &view, enc, now)
		pass := scene_begin(d, enc, SIZE, SIZE, 1)
		draw.shape_box(&d.solid, 0, {8, 0.6, 0.1}, {0, 255, 0, 255})
		draw.solid_draw(d.g, &d.solid, pass, vp)
		splats_draw(d, &view, pass, crisp, 0.35)
		scene_end(pass)
		gpu.submit_wait(d.g, enc)
		px, read := gpu.read_texture(d.g, d.scene.color, SIZE, SIZE, context.temp_allocator)
		if !read do return false
		at :: proc(px: [][4]u8, vp: Mat4, p: [3]f32) -> [4]u8 {
			q := vp * [4]f32{p.x, p.y, p.z, 1}
			ndc := q.xy / q.w
			return px[int((0.5 - ndc.y * 0.5) * SIZE) * SIZE + int((ndc.x * 0.5 + 0.5) * SIZE)]
		}
		before, behind, over := at(px, vp, {-1.5, 0, 1}), at(px, vp, {1.5, 0, -1}), at(px, vp, {1.5, 0.5, -1})
		// a soft splat is not quite opaque even in its middle; over the board's
		// edge the one behind shows
		fine := before.r > 220 && before.g < 40 && before.a >= 254 && behind == {0, 255, 0, 255} && over.b > 20 && over.g == 0
		ok &&= fine
		check.line("check depth %s %s: before the board %v, behind it %v, past its edge %v  |  %s", "game" if ortho else "free", "crisp" if crisp else "soft", before, behind, over, "ok" if fine else "MISMATCH")
	}
	return ok
}

// The game camera pans a little: the splats are moved, not sorted again, and
// the picture is the one a new sort gives. A still camera does nothing, a
// quarter turn sorts.
@(private = "file")
check_sorting :: proc(d: ^Draw) -> bool {
	seed := u32(3)
	cloud := make([]cpu.Packed_Splat, 4000, context.temp_allocator)
	for &s in cloud {
		u :: proc(seed: ^u32) -> f32 {return f32(rnd(seed) & 0xffff) / 65535}
		s.pos = {u(&seed) * 8 - 4, u(&seed) * 3, u(&seed) * 8 - 4}
		s.rgba = rnd(&seed) | 0x80000000
		s.rot = {0, 0, 0, 1}
		s.scale = {f16(0.02 + 0.1 * u(&seed)), f16(0.02 + 0.1 * u(&seed)), f16(0.02 + 0.1 * u(&seed)), 0}
	}
	view, err := view_of(d.g, cloud, {0, 1.5, 0}, 8)
	if err != "" do return false
	defer release_view(&view)

	SIZE :: 128
	at :: proc(target: [3]f32, azimuth: f32) -> Splat_Camera {
		iso: Iso
		iso_frame(&iso, target, 8)
		iso.azimuth = azimuth
		c := iso_camera(iso)
		near, far := cpu.clip_planes(8, true, iso.distance)
		return {
			cam = {view = camera_view(c), proj = camera_projection(c, 1, near, far), screen = SIZE, near = near, far = far, ortho = true, margin = cpu.CULL_MARGIN},
			valid = true, fwd = linalg.normalize(c.target - c.position), target = c.target, half = c.fovy * 0.5,
		}
	}
	shoot :: proc(d: ^Draw, view: ^Splat_View, now: Splat_Camera) -> (px: [][4]u8, work: Splat_Work) {
		enc := wgpu.DeviceCreateCommandEncoder(d.g.device, nil)
		work = splats_encode(d, view, enc, now)
		pass := scene_begin(d, enc, SIZE, SIZE, 1)
		splats_draw(d, view, pass, false, 0.35)
		scene_end(pass)
		gpu.submit_wait(d.g, enc)
		px, _ = gpu.read_texture(d.g, d.scene.color, SIZE, SIZE, context.temp_allocator)
		return
	}
	here, there := at({0, 1.5, 0}, 45), at({0.4, 1.5, -0.3}, 45)
	_, first := shoot(d, &view, here)
	_, still := shoot(d, &view, here)
	moved, pan := shoot(d, &view, there)
	view.sorted.valid = false
	fresh, _ := shoot(d, &view, there)
	_, turn := shoot(d, &view, at({0.4, 1.5, -0.3}, 135))
	works := first == .Sort && still == .None && pan == .Move && turn == .Sort

	off, covered := 0, 0
	for p, i in fresh {
		if p.a > 0 do covered += 1
		e := 0
		for c in 0 ..< 4 do e = max(e, abs(int(p[c]) - int(moved[i][c])))
		if e > 2 do off += 1
	}
	ok := works && off <= SIZE * SIZE / 200 && covered > SIZE * SIZE / 4
	check.line("check sorting: first %v, still %v, pan %v, turn %v; moved against sorted anew: %d of %d pixels off (%d covered)  |  %s",
		first, still, pan, turn, off, SIZE * SIZE, covered, "ok" if ok else "MISMATCH")
	return ok
}

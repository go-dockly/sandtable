package pixelart

// odin test pixelart
//
// The look's rules on small scenes, through the CPU reference the shader is
// held against (sandtable --check).

import "core:testing"

BLACK :: [4]u8{0, 0, 0, 255}

@(private = "file")
Px :: [4]u8

@(private = "file")
plain := Settings{quant = true, crisp = true, ss = 2}

// w x h art pixels at ss 2, every texel `fill`
@(private = "file")
scene :: proc(w, h: int, fill: Px) -> [][4]u8 {
	px := make([][4]u8, 4 * w * h, context.temp_allocator)
	for &p in px do p = fill
	return px
}

@(private = "file")
to_px :: proc(c: [3]f32) -> Px {
	return {u8(c.r * 255 + 0.5), u8(c.g * 255 + 0.5), u8(c.b * 255 + 0.5), 255}
}

@(test)
most_samples_decide_a_pixel :: proc(t: ^testing.T) {
	red, blue := Px{200, 0, 0, 255}, Px{0, 0, 200, 255}
	pal := palette_of({BLACK, red, blue}, nil, BLACK)
	src := scene(1, 1, blue)
	src[0] = {210, 10, 10, 255}
	out := resolve(src, 1, 1, plain, pal, context.temp_allocator)
	testing.expect_value(t, to_px(out[0]), blue)
	src[1], src[2] = src[0], src[0]
	out = resolve(src, 1, 1, plain, pal, context.temp_allocator)
	testing.expect_value(t, to_px(out[0]), red)
}

@(test)
half_covered_is_solid_less_is_background :: proc(t: ^testing.T) {
	red := Px{200, 0, 0, 255}
	pal := palette_of({BLACK, red}, nil, BLACK)
	src := scene(1, 1, {})
	src[0] = red
	out := resolve(src, 1, 1, plain, pal, context.temp_allocator)
	testing.expect_value(t, to_px(out[0]), BLACK)
	src[3] = red
	out = resolve(src, 1, 1, plain, pal, context.temp_allocator)
	testing.expect_value(t, to_px(out[0]), red)
}

@(test)
solid_never_takes_the_background :: proc(t: ^testing.T) {
	grey := Px{90, 90, 90, 255}
	pal := palette_of({BLACK, grey}, nil, BLACK)
	out := resolve(scene(1, 1, {5, 5, 5, 255}), 1, 1, plain, pal, context.temp_allocator)
	testing.expect_value(t, to_px(out[0]), grey)
}

// A 3 x 3 block in a 5 x 5 picture: its rim is inked, its middle is not, and
// where a block meets the picture's edge there is no line.
@(test)
outline_on_the_rim_only :: proc(t: ^testing.T) {
	body, dark := Px{200, 100, 100, 255}, Px{145, 72, 72, 255} // ink is mix(body, 0.64 body, 0.65)
	pal := palette_of({BLACK, body, dark}, nil, BLACK)
	s := plain
	s.outline = true
	src := scene(5, 5, {})
	for y in 2 ..< 8 do for x in 2 ..< 8 do src[y * 10 + x] = body
	out := resolve(src, 5, 5, s, pal, context.temp_allocator)
	for y in 0 ..< 5 do for x in 0 ..< 5 {
		want := BLACK
		if x >= 1 && x <= 3 && y >= 1 && y <= 3 do want = body if x == 2 && y == 2 else dark
		testing.expect_value(t, to_px(out[y * 5 + x]), want)
	}
	for c in resolve(scene(3, 3, body), 3, 3, s, pal, context.temp_allocator) do testing.expect_value(t, to_px(c), body)
}

@(test)
faint_haze_is_dropped :: proc(t: ^testing.T) {
	teal := Px{0, 160, 160, 255}
	pal := palette_of({BLACK}, {teal}, BLACK)
	testing.expect_value(t, pal.surface, 1)
	out := resolve(scene(1, 1, {0, 32, 32, 51}), 1, 1, plain, pal, context.temp_allocator) // a fifth
	testing.expect_value(t, to_px(out[0]), BLACK)
	out = resolve(scene(1, 1, {0, 128, 128, 204}), 1, 1, plain, pal, context.temp_allocator)
	testing.expect_value(t, to_px(out[0]), teal)
}

@(test)
palettes_have_no_colour_twice_and_an_end :: proc(t: ^testing.T) {
	p := palette_of({BLACK, {1, 2, 3, 255}, {1, 2, 3, 255}}, {{1, 2, 3, 255}, {9, 9, 9, 255}}, BLACK)
	testing.expect_value(t, p.surface, 2)
	testing.expect_value(t, p.count, 3)
	many: [100][4]u8
	for &c, i in many do c = {u8(i), 0, 0, 255}
	p = palette_of(many[:], nil, BLACK)
	testing.expect_value(t, p.count, MAX_COLOURS)
	built := build_palette(.Commandos, nil, BLACK)
	defer delete(built)
	testing.expect_value(t, built[0], BLACK)
}

// Whole art pixels keep their colour; only the one screen pixel over a seam
// is mixed, by how much of it lies on either side.
@(test)
upscaled_pixels_are_even :: proc(t: ^testing.T) {
	art := [][4]u8{{255, 0, 0, 255}, {0, 0, 255, 255}}
	for x in 0 ..< 4 do testing.expect_value(t, upscaled(art, 2, 1, 0, 4, x, 0), [3]f32{1, 0, 0})
	for x in 4 ..< 8 do testing.expect_value(t, upscaled(art, 2, 1, 0, 4, x, 0), [3]f32{0, 0, 1})
	testing.expect_value(t, upscaled(art, 2, 1, 0, 4, 8, 0), [3]f32{0, 0, 0})
	mixed := upscaled(art, 2, 1, 0, 4.25, 4, 1) // the seam lies a quarter into it
	testing.expect(t, abs(mixed.r - 0.25) < 1e-5 && abs(mixed.b - 0.75) < 1e-5)
}

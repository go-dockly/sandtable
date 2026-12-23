package pixelart

// The post pass and the upscale on the CPU: what the two shaders are held
// against (app/checks.odin), and what odin test pixelart tests. Written for
// reading, not for speed.

import "core:math"
import "core:math/linalg"

SOLID_ALPHA :: f32(0.95)

@(rodata, private = "file")
BAYER := [16]f32{0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5}

@(private = "file")
LUMA :: [3]f32{0.30, 0.59, 0.11}

// A scene of s.ss * w by s.ss * h texels, rows from the top, premultiplied.
@(private = "file")
Scene :: struct {
	px:   [][4]u8,
	w, h: int, // art pixels
	s:    Settings,
	pal:  ^Palette,
}

// What post_encode makes of `src`: w x h art pixels, rows from the top.
resolve :: proc(src: [][4]u8, w, h: int, s: Settings, pal: Palette, allocator := context.allocator) -> [][3]f32 {
	pal := pal
	sc := Scene{src, w, h, s, &pal}
	out := make([][3]f32, w * h, allocator)
	for y in 0 ..< h do for x in 0 ..< w do out[y * w + x] = resolve_pixel(&sc, {x, h - 1 - y})
	return out
}

@(private = "file")
resolve_pixel :: proc(sc: ^Scene, cell: [2]int) -> [3]f32 {
	s, pal := sc.s, sc.pal
	bg := pal.background
	n := 1 if s.ss < 2 else 4
	smp: [4][4]f32
	sum: [4]f32
	solid_sum: [3]f32
	solids := 0
	for i in 0 ..< n {
		smp[i] = texel(sc, cell if n == 1 else cell * 2 + {i & 1, i >> 1})
		sum += smp[i]
		if smp[i].a > SOLID_ALPHA {
			solid_sum += smp[i].rgb / smp[i].a
			solids += 1
		}
	}
	sum /= f32(n)
	a := clamp(sum.a, 0, 1)
	blended := sum.rgb + bg * (1 - a)
	dithered := s.dither > 0

	if !s.crisp { // soft Gaussians over the background
		if !s.quant do return blended
		return snap_dither(pal, blended, cell, s.dither, false) if dithered else pal.colours[nearest(pal, blended, false)]
	}
	if 2 * solids < n { // the background, and what translucent light lies over it
		if !s.quant do return blended
		return snap_dither(pal, blended, cell, s.dither, false) if dithered else haze(pal, sum.rgb / max(a, 1e-4), a)
	}

	edge := false
	if s.outline {
		around := 0
		for d in ([4][2]int{{1, 0}, {-1, 0}, {0, 1}, {0, -1}}) do if covered(sc, cell + d) do around += 1
		edge = around > 0 && around < 4
	}
	mean := solid_sum / f32(solids)
	if !s.quant do return ink(mean) if edge else mean
	if dithered do return pal.colours[nearest(pal, ink(mean), true)] if edge else snap_dither(pal, mean, cell, s.dither, true)
	// the vote: the first of the colours most samples take
	votes: [MAX_COLOURS]int
	takes: [4]int
	for i in 0 ..< n {
		takes[i] = -1
		if smp[i].a <= SOLID_ALPHA do continue
		takes[i] = nearest(pal, smp[i].rgb / smp[i].a, true)
		votes[takes[i]] += 1
	}
	best := -1
	for t in takes[:n] do if t >= 0 && (best < 0 || votes[t] > votes[best]) do best = t
	col := pal.colours[best]
	return pal.colours[nearest(pal, ink(col), true)] if edge else col
}

@(private = "file")
texel :: proc(sc: ^Scene, t: [2]int) -> [4]f32 {
	ss := int(sc.s.ss)
	p := sc.px[(sc.h * ss - 1 - t.y) * sc.w * ss + t.x]
	c := [4]f32{f32(p.r), f32(p.g), f32(p.b), f32(p.a)} / 255
	if sc.s.grade > 0 && c.a > 1e-4 do c.rgb = graded(c.rgb / c.a, sc.s.grade) * c.a
	return c
}

@(private = "file")
covered :: proc(sc: ^Scene, cell: [2]int) -> bool {
	if cell.x < 0 || cell.y < 0 || cell.x >= sc.w || cell.y >= sc.h do return true // the screen edge is not an outline
	if sc.s.ss < 2 do return texel(sc, cell).a >= SOLID_ALPHA
	n := 0
	for i in 0 ..< 4 do if texel(sc, cell * 2 + {i & 1, i >> 1}).a >= SOLID_ALPHA do n += 1
	return n >= 2
}

@(private = "file")
graded :: proc(c: [3]f32, strength: f32) -> [3]f32 {
	l := linalg.dot(c, LUMA)
	x := l + (c - l) * 0.55
	k := clamp((l - 0.15) / 0.6, 0, 1)
	k = k * k * (3 - 2 * k)
	x *= linalg.lerp([3]f32{0.90, 0.97, 1.08}, [3]f32{1.08, 1.00, 0.84}, k)
	m := clamp(1 - abs(l - 0.45) * 2.5, 0, 1)
	x = linalg.lerp(x, x * {1.0, 1.05, 0.78}, m * 0.35)
	x = (x - 0.5) * 1.1 + 0.5
	return linalg.lerp(c, linalg.clamp(x, 0, 1), strength)
}

@(private = "file")
is_background :: proc(pal: ^Palette, i: int) -> bool {
	return linalg.distance(pal.colours[i], pal.background) < 0.004
}

@(private = "file")
apart :: proc(e: [3]f32) -> f32 {
	w := e * LUMA
	return linalg.dot(w, w) + 0.25 * linalg.dot(e, e)
}

@(private = "file")
nearest :: proc(pal: ^Palette, c: [3]f32, solid: bool) -> (best: int) {
	bd := f32(1e9)
	for i in 0 ..< pal.surface {
		if solid && pal.count > 1 && is_background(pal, i) do continue
		if d := apart(c - pal.colours[i]); d < bd do bd, best = d, i
	}
	return
}

@(private = "file")
snap_dither :: proc(pal: ^Palette, col: [3]f32, cell: [2]int, dither: f32, solid: bool) -> [3]f32 {
	c1, c2 := col, col
	d1, d2 := f32(1e9), f32(1e9)
	for i in 0 ..< pal.surface {
		if solid && pal.count > 1 && is_background(pal, i) do continue
		d := apart(col - pal.colours[i])
		if d < d1 {
			d2, c2 = d1, c1
			d1, c1 = d, pal.colours[i]
		} else if d < d2 {
			d2, c2 = d, pal.colours[i]
		}
	}
	axis := c2 - c1
	t := clamp(linalg.dot(col - c1, axis) / max(linalg.dot(axis, axis), 1e-5), 0, 0.5)
	threshold := (BAYER[(cell.x & 3) + (cell.y & 3) * 4] + 0.5) / 16
	return c2 if threshold < t * dither else c1
}

@(private = "file")
ink :: proc(body: [3]f32) -> [3]f32 {
	tone := body * 0.64
	tone = linalg.min(tone * max(1, 0.12 / max(linalg.dot(tone, [3]f32{0.30, 0.55, 0.15}), 0.001)), 1)
	return linalg.lerp(body, tone, 0.65)
}

@(private = "file")
oklab :: proc(rgb: [3]f32) -> [3]f32 {
	c: [3]f32
	for v, i in rgb do c[i] = math.pow(max(v, 0), 2.2)
	lms := [3]f32{
		math.pow(0.4122214708 * c.r + 0.5363325363 * c.g + 0.0514459929 * c.b + 1e-9, 1.0 / 3),
		math.pow(0.2119034982 * c.r + 0.6806995451 * c.g + 0.1073969566 * c.b + 1e-9, 1.0 / 3),
		math.pow(0.0883024619 * c.r + 0.2817188376 * c.g + 0.6299787005 * c.b + 1e-9, 1.0 / 3),
	}
	return {
		0.2104542553 * lms.x + 0.793617785 * lms.y - 0.0040720468 * lms.z,
		1.9779984951 * lms.x - 2.428592205 * lms.y + 0.4505937099 * lms.z,
		0.0259040371 * lms.x + 0.7827717662 * lms.y - 0.808675766 * lms.z,
	}
}

@(private = "file")
hue :: proc(lab: [3]f32) -> [2]f32 {
	return lab.yz / (linalg.length(lab.yz) + 0.035)
}

@(private = "file")
haze :: proc(pal: ^Palette, light: [3]f32, a: f32) -> [3]f32 {
	if a < 0.3 do return pal.background
	want := oklab(linalg.lerp(pal.background, light, min(1, a * 1.6)))
	h := hue(oklab(light))
	best := pal.background
	bd := f32(1e9)
	for i in 0 ..< pal.count {
		lab := oklab(pal.colours[i])
		e, dh := want - lab, hue(lab) - h
		d := 1.4 * e.x * e.x + linalg.dot(e.yz, e.yz)
		if !is_background(pal, i) do d += 0.12 * linalg.dot(dh, dh)
		if d < bd do bd, best = d, pal.colours[i]
	}
	return best
}

// What upscale_encode makes of the art (w x h, rows from the top) at a target
// pixel.
upscaled :: proc(art: [][4]u8, w, h: int, origin: [2]f32, scale: f32, x, y: int) -> [3]f32 {
	at := ([2]f32{f32(x) + 0.5, f32(y) + 0.5} - origin) / scale
	if at.x < 0 || at.y < 0 || at.x >= f32(w) || at.y >= f32(h) do return 0
	// along each axis: the two art pixels nearest, and the share of the second
	lo, hi: [2]int
	share: [2]f32
	for limit, k in ([2]int{w, h}) {
		seam := math.floor(at[k] + 0.5)
		q := seam + clamp((at[k] - seam) * scale, -0.5, 0.5) - 0.5
		f := math.floor(q)
		share[k] = q - f
		lo[k], hi[k] = clamp(int(f), 0, limit - 1), clamp(int(f) + 1, 0, limit - 1)
	}
	get :: proc(art: [][4]u8, w, x, y: int) -> [3]f32 {
		c := art[y * w + x]
		return {f32(c.r), f32(c.g), f32(c.b)} / 255
	}
	top := linalg.lerp(get(art, w, lo.x, lo.y), get(art, w, hi.x, lo.y), share.x)
	bottom := linalg.lerp(get(art, w, lo.x, hi.y), get(art, w, hi.x, hi.y), share.x)
	return linalg.lerp(top, bottom, share.y)
}

package tracks

// What stands in a track's way, on the level's gameplay map: the buildings,
// walls and trees found in the capture, the level's edits, the placed
// objects. A warning, nothing more: the game lets a train run through a house.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"

import "cmd:gamemap"
import "cmd:mission"
import "cmd:rail"

// The room a train takes, metres: either side of the track's middle, and over
// its ballast, the locomotive's chimney being 5.3 above the rails.
CLEAR_SIDE :: f32(1.8)
CLEAR_LOW  :: f32(0.3) // what is lower it runs over
CLEAR_HIGH :: f32(5.6)
// Beside a track this much is a platform and may be there.
PLATFORM :: f32(1.2)

Obstacle :: struct {
	track:    int,
	from, to: f32, // metres along; on a ring `to` may be the smaller, past its start
	through:  bool, // the middle of the track goes through it; else it is too near
	kind:     gamemap.Feature_Kind,
	id:       string, // the feature's: "b:31,27", an object's "prop:3"
}

obstacles_destroy :: proc(list: ^[dynamic]Obstacle) {
	for o in list do delete(o.id)
	delete(list^)
	list^ = {}
}

// Every obstacle along every track, each once for a stretch without a gap.
// After a rebuild: it goes by the curves. The part of a track off the map is
// not looked at.
obstacles :: proc(e: ^Editor, m: ^gamemap.Map, world_scale: f32) -> (list: [dynamic]Obstacle) {
	for &line, i in e.lines {
		if len(line.points) < 2 do continue
		// on the map, once: metres, height last
		points := make([][3]f32, len(line.points), context.temp_allocator)
		lo, hi := [2]f32{max(f32), max(f32)}, [2]f32{min(f32), min(f32)}
		for p, k in line.points {
			points[k] = gamemap.world_to_map(m.frame, p.xzy * world_scale)
			lo, hi = linalg.min(lo, points[k].xy), linalg.max(hi, points[k].xy)
		}
		for f in m.features {
			if !may_touch(f, lo - CLEAR_SIDE, hi + CLEAR_SIDE) do continue
			first := len(list)
			open := false
			for p, k in points {
				inside, off := feature_off(f, p.xy)
				base := p.z - mission.RAIL_TOP
				bottom, top := f.base + f.bottom - base, f.base + f.height - base
				hit := off < CLEAR_SIDE && top > (CLEAR_LOW if inside else PLATFORM) && bottom < CLEAR_HIGH
				if hit && !open do append(&list, Obstacle{track = i, from = line.along[k], kind = f.kind, id = strings.clone(f.id)})
				open = hit
				if !hit do continue
				o := &list[len(list) - 1]
				o.to = line.along[k]
				o.through ||= inside
			}
			// over a ring's closing it is one
			last := len(list) - 1
			if line.closed && last > first && list[first].from == 0 && list[last].to == line.length {
				list[first].from = list[last].from
				list[first].through ||= list[last].through
				delete(list[last].id)
				pop(&list)
			}
		}
	}
	return
}

@(private)
may_touch :: proc(f: gamemap.Feature, lo, hi: [2]f32) -> bool {
	if f.kind == .Tree && f.trunk > 0 && in_box(f.at, lo, hi) do return true
	a, b := [2]f32{max(f32), max(f32)}, [2]f32{min(f32), min(f32)}
	for ring in f.footprint do for q in ring do a, b = linalg.min(a, q), linalg.max(b, q)
	return a.x <= hi.x && a.y <= hi.y && b.x >= lo.x && b.y >= lo.y
}

@(private)
in_box :: proc(p, lo, hi: [2]f32) -> bool {
	return p.x >= lo.x && p.y >= lo.y && p.x <= hi.x && p.y <= hi.y
}

// Whether a point is in a feature's footprint (even-odd, as the map fills it),
// and how far from its edge if not.
@(private)
feature_off :: proc(f: gamemap.Feature, p: [2]f32) -> (inside: bool, off: f32) {
	off = max(f32)
	for ring in f.footprint do for q, i in ring {
		a, b := q, ring[(i + 1) % len(ring)]
		if (a.y > p.y) != (b.y > p.y) && p.x < a.x + (b.x - a.x) * (p.y - a.y) / (b.y - a.y) do inside = !inside
		along := b - a
		u := clamp(linalg.dot(p - a, along) / max(linalg.dot(along, along), 1e-12), 0, 1)
		off = min(off, linalg.length(a + along * u - p))
	}
	if inside do off = 0
	return
}

// The middle of an obstacle's stretch, metres along.
obstacle_middle :: proc(line: ^rail.Track, o: Obstacle) -> f32 {
	length := o.to - o.from
	if length < 0 do length += line.length
	return rail.track_wrap(line, o.from + length / 2)
}

// "building b:31,27", "object #3": the id is what a map edit names, if the map
// is wrong about it. Temp allocated.
obstacle_name :: proc(o: Obstacle) -> (what: string) {
	switch o.kind {
	case .Building: what = fmt.tprintf("building %s", o.id)
	case .Tree:     what = fmt.tprintf("tree %s", o.id)
	case .Wall:     what = fmt.tprintf("wall %s", o.id)
	case .Volume:   what = fmt.tprintf("solid %s", o.id)
	case .Prop:     what = fmt.tprintf("object #%s", strings.trim_prefix(o.id, "prop:"))
	}
	return
}

// "through building b:31,27, 43 to 61 m". Temp allocated.
obstacle_text :: proc(o: Obstacle) -> string {
	return fmt.tprintf("%s %s, %.0f to %.0f m", "through" if o.through else "too close to", obstacle_name(o), math.floor(o.from), math.ceil(o.to))
}

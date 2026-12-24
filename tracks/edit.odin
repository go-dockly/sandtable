package tracks

// Editing: a state machine like the objects' (editor/editor.odin), with its
// own undo.
//
//   Select   click a point, a track, a train or a stop to select it
//   Draw     each click adds a point at the end of the track being drawn; a
//            click on its first point closes the ring. Esc or Enter: done.
//            Begun with an open track's end selected, it goes on from there
//   Move     the selected point, train or stop follows the cursor; a click
//            puts it down, Esc puts it back
//   Train    a new train follows the cursor along the nearest track; a click
//            puts it there
//   Stop     the same for a stop of the selected train, along its track
//
// The curves are commandos' (rail.track_make), in metres: world units over the
// world scale, heights too. rebuild makes them after a change; whatever asks
// where something is on a track asks them.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"

import "../terrain"
import "cmd:mission"
import "cmd:rail"

Mode :: enum {
	Select,
	Draw,
	Move,
	Train,
	Stop,
}

Kind :: enum {
	None,
	Point, // tracks[i].points[n]
	Track, // tracks[i]
	Train, // trains[i]
	Stop,  // trains[i].stops[n]
}

Pick :: struct {
	kind: Kind,
	i, n: int,
}

Editor :: struct {
	way:      Railway,
	vehicles: map[string]^rail.Vehicle, // the loaded models by Vehicle id; the caller's, keys too. Missing: it did not load
	mode:     Mode,
	picked:   Pick,
	hover:    Pick,
	prepend:  bool,   // Draw: points go before the first
	before:   Railway, // Move: as it was
	ghost:    Ghost,  // Train, Stop: where a click would put it
	lines:    [dynamic]rail.Track, // a curve each track, as of the last rebuild
	runs:     [dynamic]rail.Run,   // a train each; without a track if it cannot run (problem)
	stops:    [dynamic][]rail.Stop,
	running:  bool,
	version:  int, // counts up with every change of way: rebuild then
	undo:     [dynamic]Railway,
	redo:     [dynamic]Railway,
	held:     bool, // a slider is being dragged: its step is taken
}

Ghost :: struct {
	ok:    bool,
	track: int,
	at:    f32, // metres along
}

// What the tracks lie on.
Ground :: struct {
	ter:         terrain.Terrain,
	has_terrain: bool,
	plane_y:     f32, // without one
	world_scale: f32,
}

HISTORY_MAX :: 200

DEFAULT_SPEED :: f32(8)
DEFAULT_WAIT  :: f32(20)

destroy_editor :: proc(e: ^Editor) {
	clear_curves(e)
	delete(e.lines)
	delete(e.runs)
	delete(e.stops)
	history_clear(&e.undo)
	history_clear(&e.redo)
	delete(e.undo)
	delete(e.redo)
	delete(e.vehicles)
	destroy(&e.before)
	destroy(&e.way)
	e^ = {}
}

// Another level's railway (taken over), with a fresh history.
reset :: proc(e: ^Editor, way: Railway = {}) {
	history_clear(&e.undo)
	history_clear(&e.redo)
	destroy(&e.before)
	destroy(&e.way)
	e.way = way
	clear(&e.vehicles)
	e.mode, e.picked, e.hover, e.ghost = .Select, {}, {}, {}
	e.running, e.held = false, false
	e.version += 1
}

// ---------------------------------------------------------------------------
// The curves
// ---------------------------------------------------------------------------

@(private)
clear_curves :: proc(e: ^Editor) {
	for &l in e.lines do rail.track_destroy(&l)
	for &r in e.runs do rail.run_destroy(&r)
	for s in e.stops do delete(s)
	clear(&e.lines)
	clear(&e.runs)
	clear(&e.stops)
}

// Every curve and every train on it again, the trains at their start. After a
// change (version), of the ground or of the loaded vehicles.
rebuild :: proc(e: ^Editor, g: Ground) {
	clear_curves(e)
	ws := g.world_scale
	for t in e.way.tracks {
		points := make([][3]f32, len(t.points), context.temp_allocator)
		// as the game does: the ground under the point, off the capture the
		// last one's before it, and before the first on it that one's
		h := g.plane_y / ws + mission.RAIL_TOP
		if g.has_terrain do for p in t.points do if y, on := terrain.sample_height(g.ter, p.x, p.y); on {
			h = y / ws + mission.RAIL_TOP
			break
		}
		for p, k in t.points {
			if g.has_terrain do if y, on := terrain.sample_height(g.ter, p.x, p.y); on do h = y / ws + mission.RAIL_TOP
			points[k] = {p.x / ws, p.y / ws, h}
		}
		append(&e.lines, rail.track_make(points, t.closed && len(points) >= 3))
	}
	reserve(&e.runs, len(e.way.trains)) // pointers into lines and runs hold from here
	for t, i in e.way.trains {
		if problem(e, i, ws) != "" {
			append(&e.runs, rail.Run{})
			append(&e.stops, nil)
			continue
		}
		line := &e.lines[track_index(e.way, t.track)]
		cars := make([]rail.Car, len(t.cars), context.temp_allocator)
		for c, k in t.cars do cars[k] = {vehicle = e.vehicles[c.vehicle], turned = c.turned}
		stops := make([]rail.Stop, len(t.stops))
		for s, k in t.stops {
			at, _ := rail.track_nearest(line, s.at / ws)
			stops[k] = {at, s.wait}
		}
		front, _ := rail.track_nearest(line, t.at / ws)
		append(&e.stops, stops)
		append(&e.runs, rail.run_make(rail.train_make(line, front, cars), t.speed, stops))
	}
}

// The trains run: what the game would do. Any change stands them back at
// their start.
run :: proc(e: ^Editor, dt: f32) {
	if !e.running do return
	for &r in e.runs do if r.train.track != nil do rail.run_update(&r, dt)
}

// Metres of a train, as far as its models are loaded.
train_length :: proc(e: ^Editor, t: Train) -> (l: f32) {
	for c in t.cars do if v, ok := e.vehicles[c.vehicle]; ok do l += v.length
	return
}

// Why the game would refuse a train, "" if it would not (commandos'
// mission.railway_load has the same rules). Temp allocated.
problem :: proc(e: ^Editor, i: int, world_scale: f32) -> string {
	t := e.way.trains[i]
	k := track_index(e.way, t.track)
	if k < 0 do return fmt.tprintf("no track %s", t.track)
	if k >= len(e.lines) || e.lines[k].length <= 0 do return fmt.tprintf("%s has too few points", t.track)
	if e.way.tracks[k].closed && len(e.way.tracks[k].points) < 3 do return fmt.tprintf("%s: a ring takes 3 points", t.track)
	if len(t.cars) == 0 do return "no cars"
	if t.speed < 0 do return "a speed below 0"
	for c, n in t.cars {
		v, ok := e.vehicles[c.vehicle]
		if !ok do return fmt.tprintf("car %d: %s is not loaded", n + 1, c.vehicle)
		if n == 0 do continue
		b := t.cars[n - 1]
		if !rail.can_couple({vehicle = e.vehicles[b.vehicle], turned = b.turned}, {vehicle = v, turned = c.turned}) {
			return fmt.tprintf("car %d cannot be coupled to the one ahead", n + 1)
		}
	}
	line := &e.lines[k]
	length := train_length(e, t)
	front, off := rail.track_nearest(line, t.at / world_scale)
	switch {
	case length > line.length: return fmt.tprintf("%.0f m long, its track %.0f m", length, line.length)
	case !line.closed && front < length - 0.01: return fmt.tprintf("%.0f m long, only %.0f m of track behind its front", length, front)
	case off > mission.TRACK_REACH: return fmt.tprintf("%.0f m off its track", off)
	}
	for s, n in t.stops {
		if _, d := rail.track_nearest(line, s.at / world_scale); d > mission.TRACK_REACH do return fmt.tprintf("stop %d is %.0f m off its track", n + 1, d)
	}
	return ""
}

// The track nearest a place on the ground, how far along, and how far off;
// only: that one. -1: no track.
nearest :: proc(e: ^Editor, p: [2]f32, world_scale: f32, only := -1) -> (track: int, at, off: f32) {
	track, off = -1, max(f32)
	for &l, i in e.lines {
		if len(l.points) < 2 || only >= 0 && i != only do continue
		if a, d := rail.track_nearest(&l, p / world_scale); d < off do track, at, off = i, a, d
	}
	return
}

// The place on the ground (world x, z) so many metres along a track.
place :: proc(e: ^Editor, track: int, at: f32, world_scale: f32) -> [2]f32 {
	return rail.track_at(&e.lines[track], at).xy * world_scale
}

// ---------------------------------------------------------------------------
// Modes
// ---------------------------------------------------------------------------

// The track of what is selected; -1 none.
picked_track :: proc(e: ^Editor) -> int {
	#partial switch e.picked.kind {
	case .Point, .Track: return e.picked.i
	case .Train, .Stop:  return track_index(e.way, e.way.trains[e.picked.i].track)
	}
	return -1
}

// The train of what is selected; -1 none.
picked_train :: proc(e: ^Editor) -> int {
	return e.picked.i if e.picked.kind == .Train || e.picked.kind == .Stop else -1
}

// A new track, or on from the selected end of an open one.
begin_draw :: proc(e: ^Editor) {
	cancel_move(e)
	e.running = false
	e.prepend = false
	if e.mode != .Draw && e.picked.kind == .Point && !e.way.tracks[e.picked.i].closed {
		last := len(e.way.tracks[e.picked.i].points) - 1
		if e.picked.n == 0 || e.picked.n == last {
			e.prepend = e.picked.n == 0 && last > 0
			e.mode = .Draw
			return
		}
	}
	e.mode, e.picked = .Draw, {}
}

begin_move :: proc(e: ^Editor) -> bool {
	if e.mode == .Move do return true
	if e.mode != .Select || e.picked.kind == .None || e.picked.kind == .Track do return false
	destroy(&e.before)
	e.before = clone(e.way)
	e.mode, e.running = .Move, false
	return true
}

// false: there is no track, or no model to make it of.
begin_train :: proc(e: ^Editor) -> bool {
	cancel(e)
	if len(e.way.tracks) == 0 || len(e.way.vehicles) == 0 do return false
	e.mode, e.running = .Train, false
	return true
}

// false: no train is selected.
begin_stop :: proc(e: ^Editor) -> bool {
	if e.mode != .Select do cancel(e)
	if picked_train(e) < 0 || picked_track(e) < 0 do return false
	e.mode, e.running = .Stop, false
	return true
}

// The cursor is on the ground at p: what follows it, follows.
follow :: proc(e: ^Editor, p: [2]f32, world_scale: f32) {
	switch e.mode {
	case .Select, .Draw:
	case .Move:
		#partial switch e.picked.kind {
		case .Point:
			e.way.tracks[e.picked.i].points[e.picked.n] = p
		case .Train, .Stop:
			t := &e.way.trains[e.picked.i]
			own := track_index(e.way, t.track)
			if own < 0 do return
			k, at, _ := nearest(e, p, world_scale, own)
			if k < 0 do return
			if e.picked.kind == .Train do t.at = place(e, k, clear_front(e, t^, k, at), world_scale)
			else do t.stops[e.picked.n].at = place(e, k, at, world_scale)
		}
		e.version += 1
	case .Train:
		k, at, _ := nearest(e, p, world_scale)
		e.ghost = {k >= 0, k, at}
	case .Stop:
		k, at, _ := nearest(e, p, world_scale, picked_track(e))
		e.ghost = {k >= 0, k, at}
	}
}

// A click on the ground at p, or on what is under the cursor.
click :: proc(e: ^Editor, p: [2]f32, hit: Pick, world_scale: f32) {
	switch e.mode {
	case .Select:
		e.picked = hit
	case .Draw:
		draw_point(e, p, hit)
	case .Move:
		e.mode = .Select
		push_undo(e, e.before)
		e.before = {}
		if e.picked.kind == .Point do settle(e, e.picked.i, world_scale)
		else do sort_stops(e, e.picked.i, world_scale)
	case .Train:
		if !e.ghost.ok do return
		checkpoint(e)
		t := Train{id = strings.clone(fresh_train_id(e.way)), track = strings.clone(e.way.tracks[e.ghost.track].id), speed = DEFAULT_SPEED}
		// like the last one, or its first vehicle that can pull
		if n := len(e.way.trains); n > 0 {
			t.speed = e.way.trains[n - 1].speed
			for c in e.way.trains[n - 1].cars do append(&t.cars, Car{strings.clone(c.vehicle), c.turned})
		} else {
			engine := 0
			#reverse for v, i in e.way.vehicles do if m, ok := e.vehicles[v.id]; ok && m.driver > 0 do engine = i
			append(&t.cars, Car{vehicle = strings.clone(e.way.vehicles[engine].id)})
		}
		t.at = place(e, e.ghost.track, clear_front(e, t, e.ghost.track, e.ghost.at), world_scale)
		append(&e.way.trains, t)
		e.mode, e.picked, e.ghost = .Select, {.Train, len(e.way.trains) - 1, 0}, {}
	case .Stop:
		if !e.ghost.ok do return
		checkpoint(e)
		i := picked_train(e)
		append(&e.way.trains[i].stops, Stop{place(e, e.ghost.track, e.ghost.at, world_scale), DEFAULT_WAIT})
		e.picked = {.Stop, i, len(e.way.trains[i].stops) - 1}
		sort_stops(e, i, world_scale)
		e.mode, e.ghost = .Select, {}
	}
}

@(private)
draw_point :: proc(e: ^Editor, p: [2]f32, hit: Pick) {
	if e.picked.kind != .Point { // the first
		checkpoint(e)
		t := Track{id = strings.clone(fresh_track_id(e.way))}
		append(&t.points, p)
		append(&e.way.tracks, t)
		e.picked = {.Point, len(e.way.tracks) - 1, 0}
		return
	}
	t := &e.way.tracks[e.picked.i]
	last := len(t.points) - 1
	if hit.kind == .Point && hit.i == e.picked.i {
		if last >= 2 && hit.n == (last if e.prepend else 0) { // its other end: a ring
			checkpoint(e)
			t.closed = true
			e.mode, e.picked = .Select, {.Track, hit.i, 0}
		}
		return // on another of its points: a slip, two in one place make no curve
	}
	checkpoint(e)
	if e.prepend {
		inject_at(&t.points, 0, p)
		e.picked.n = 0
	} else {
		append(&t.points, p)
		e.picked.n = last + 1
	}
}

@(private)
cancel_move :: proc(e: ^Editor) {
	if e.mode != .Move do return
	destroy(&e.way)
	e.way, e.before = e.before, {}
	e.mode = .Select
	e.version += 1
}

// Esc: out of a mode, then out of the selection.
cancel :: proc(e: ^Editor) {
	switch e.mode {
	case .Select:
		e.picked = {}
	case .Move:
		cancel_move(e)
	case .Draw:
		e.mode = .Select
		if e.picked.kind != .Point do return
		// one point is no track
		if len(e.way.tracks[e.picked.i].points) < 2 {
			remove_track(e, e.picked.i)
			e.picked = {}
			e.version += 1
		} else {
			e.picked = {.Track, e.picked.i, 0}
		}
	case .Train, .Stop:
		e.mode, e.ghost = .Select, {}
	}
}

// ---------------------------------------------------------------------------
// Changes
// ---------------------------------------------------------------------------

// A point between two others of the selected track (or the nearest), where it
// passes the cursor. The curve stays nearly as it was: then move it.
insert :: proc(e: ^Editor, p: [2]f32, world_scale: f32) -> bool {
	if e.mode != .Select do return false
	k, at, off := nearest(e, p, world_scale, picked_track(e))
	if k < 0 || picked_track(e) < 0 && off > mission.TRACK_REACH do return false
	n := 1
	for m in point_metres(e, k, world_scale)[1:] {
		if m >= at do break
		n += 1
	}
	if !e.way.tracks[k].closed do n = min(n, len(e.way.tracks[k].points) - 1)
	checkpoint(e)
	inject_at(&e.way.tracks[k].points, n, place(e, k, at, world_scale))
	settle(e, k, world_scale)
	e.picked = {.Point, k, n}
	return true
}

// How far along its curve each of a track's points is. Temp allocated.
point_metres :: proc(e: ^Editor, track: int, world_scale: f32) -> []f32 {
	points, l := e.way.tracks[track].points[:], e.lines[track]
	out := make([]f32, len(points), context.temp_allocator)
	v := 0 // the curve goes through them in order
	for p, i in points {
		if i == 0 do continue
		best := max(f32)
		for k in v + 1 ..< len(l.points) {
			d := linalg.length(l.points[k].xy - p / world_scale)
			if d < best do best, v = d, k
			if d < 0.01 do break
		}
		out[i] = l.along[v]
	}
	return out
}

// Deletes what is selected; a track with its trains.
erase :: proc(e: ^Editor, world_scale: f32) -> bool {
	cancel_move(e)
	if e.mode != .Select do cancel(e)
	if e.picked.kind == .None do return false
	checkpoint(e)
	p := e.picked
	e.picked = {}
	switch p.kind {
	case .None:
	case .Point:
		t := &e.way.tracks[p.i]
		ordered_remove(&t.points, p.n)
		if len(t.points) < 3 do t.closed = false
		if len(t.points) < 2 do remove_track(e, p.i)
		else do settle(e, p.i, world_scale)
	case .Track:
		remove_track(e, p.i)
	case .Train:
		destroy_train(&e.way.trains[p.i])
		ordered_remove(&e.way.trains, p.i)
	case .Stop:
		ordered_remove(&e.way.trains[p.i].stops, p.n)
	}
	return true
}

@(private)
remove_track :: proc(e: ^Editor, i: int) {
	#reverse for &t, k in e.way.trains do if t.track == e.way.tracks[i].id {
		destroy_train(&t)
		ordered_remove(&e.way.trains, k)
	}
	destroy_track(&e.way.tracks[i])
	ordered_remove(&e.way.tracks, i)
}

// Opens a ring between its last and first point, or closes a track to one.
set_closed :: proc(e: ^Editor, track: int, closed: bool, world_scale: f32) -> bool {
	t := &e.way.tracks[track]
	if closed == t.closed || closed && len(t.points) < 3 do return false
	checkpoint(e)
	t.closed = closed
	settle(e, track, world_scale)
	return true
}

// The trains on it run the other way.
turn_track :: proc(e: ^Editor, track: int, world_scale: f32) {
	checkpoint(e)
	slice.reverse(e.way.tracks[track].points[:])
	if e.picked.kind == .Point do e.picked.n = len(e.way.tracks[track].points) - 1 - e.picked.n
	settle(e, track, world_scale)
}

// Adds a model to the railway, or finds it there. Its id.
add_vehicle :: proc(e: ^Editor, id, path: string) -> string {
	for v in e.way.vehicles do if v.path == path do return v.id
	checkpoint(e)
	append(&e.way.vehicles, Vehicle{id = strings.clone(id), path = strings.clone(path)})
	return e.way.vehicles[len(e.way.vehicles) - 1].id
}

// At the end of the train, which makes room for it if it can.
add_car :: proc(e: ^Editor, train: int, vehicle: string, world_scale: f32) {
	checkpoint(e)
	t := &e.way.trains[train]
	append(&t.cars, Car{vehicle = strings.clone(vehicle)})
	make_room(e, train, world_scale)
}

remove_car :: proc(e: ^Editor, train, car: int) {
	checkpoint(e)
	t := &e.way.trains[train]
	delete(t.cars[car].vehicle)
	ordered_remove(&t.cars, car)
}

turn_car :: proc(e: ^Editor, train, car: int) {
	checkpoint(e)
	c := &e.way.trains[train].cars[car]
	c.turned = !c.turned
}

// From a slider: all of one drag is one step to undo (release).
set_speed :: proc(e: ^Editor, train: int, speed: f32) {
	if e.way.trains[train].speed == speed do return
	hold(e)
	e.way.trains[train].speed = speed
}

set_wait :: proc(e: ^Editor, train, stop: int, wait: f32) {
	if e.way.trains[train].stops[stop].wait == wait do return
	hold(e)
	e.way.trains[train].stops[stop].wait = wait
}

@(private)
hold :: proc(e: ^Editor) {
	if !e.held do checkpoint(e)
	else do e.version += 1
	e.held = true
}

// The mouse button is up.
release :: proc(e: ^Editor) {
	e.held = false
}

// A front no farther back than leaves the train its length on an open track.
@(private)
clear_front :: proc(e: ^Editor, t: Train, track: int, at: f32) -> f32 {
	l := e.lines[track]
	if l.closed do return at
	// a hair more, for the way through world units and back
	return clamp(at, min(train_length(e, t) + 0.01, l.length), l.length)
}

@(private)
make_room :: proc(e: ^Editor, train: int, world_scale: f32) {
	t := &e.way.trains[train]
	k := track_index(e.way, t.track)
	if k < 0 || k >= len(e.lines) || e.lines[k].length <= 0 do return
	at, _ := rail.track_nearest(&e.lines[k], t.at / world_scale)
	if to := clear_front(e, t^, k, at); to != at do t.at = place(e, k, to, world_scale)
	sort_stops(e, train, world_scale)
}

// A track's points changed: its trains and stops back onto it. Needs the new
// curve, so it makes this one again, at the heights it had.
@(private)
settle :: proc(e: ^Editor, track: int, world_scale: f32) {
	t := e.way.tracks[track]
	points := make([][3]f32, len(t.points), context.temp_allocator)
	for p, i in t.points do points[i] = {p.x / world_scale, p.y / world_scale, 0}
	rail.track_destroy(&e.lines[track])
	e.lines[track] = rail.track_make(points, t.closed)
	line := &e.lines[track]
	for &r, i in e.way.trains do if r.track == t.id {
		at, _ := rail.track_nearest(line, r.at / world_scale)
		r.at = place(e, track, clear_front(e, r, track, at), world_scale)
		for &s in r.stops {
			d, _ := rail.track_nearest(line, s.at / world_scale)
			s.at = place(e, track, d, world_scale)
		}
		sort_stops(e, i, world_scale)
	}
}

// Stops in the order the train comes to them: the game makes them one after
// the other. What is selected stays selected.
@(private)
sort_stops :: proc(e: ^Editor, train: int, world_scale: f32) {
	t := &e.way.trains[train]
	k := track_index(e.way, t.track)
	if k < 0 || k >= len(e.lines) || e.lines[k].length <= 0 do return
	line := &e.lines[k]
	front, _ := rail.track_nearest(line, t.at / world_scale)
	ahead :: proc(line: ^rail.Track, front: f32, s: Stop, world_scale: f32) -> f32 {
		at, _ := rail.track_nearest(line, s.at / world_scale)
		if !line.closed do return at
		d := rail.track_wrap(line, at - front)
		return 0 if line.length - d < 0.05 else d // it stands on it
	}
	for i in 1 ..< len(t.stops) do for j := i; j > 0; j -= 1 {
		if ahead(line, front, t.stops[j - 1], world_scale) <= ahead(line, front, t.stops[j], world_scale) do break
		t.stops[j - 1], t.stops[j] = t.stops[j], t.stops[j - 1]
		if e.picked.kind == .Stop && e.picked.i == train {
			if e.picked.n == j do e.picked.n = j - 1
			else if e.picked.n == j - 1 do e.picked.n = j
		}
	}
}

// ---------------------------------------------------------------------------
// Undo
// ---------------------------------------------------------------------------

@(private)
history_clear :: proc(list: ^[dynamic]Railway) {
	for &r in list do destroy(&r)
	clear(list)
}

// Takes `was` over.
@(private)
push_undo :: proc(e: ^Editor, was: Railway) {
	if len(e.undo) >= HISTORY_MAX {
		destroy(&e.undo[0])
		ordered_remove(&e.undo, 0)
	}
	append(&e.undo, was)
	history_clear(&e.redo)
	e.running = false
	e.version += 1
}

@(private)
checkpoint :: proc(e: ^Editor) {
	push_undo(e, clone(e.way))
}

// Back a step; while moving, the move. Drawing goes on without the last point.
undo :: proc(e: ^Editor) -> bool {
	if e.mode == .Move {
		cancel(e)
		return true
	}
	return step(e, &e.undo, &e.redo)
}

redo :: proc(e: ^Editor) -> bool {
	cancel_move(e)
	return step(e, &e.redo, &e.undo)
}

@(private)
step :: proc(e: ^Editor, from, to: ^[dynamic]Railway) -> bool {
	if len(from) == 0 do return false
	append(to, e.way)
	e.way = pop(from)
	e.running, e.held, e.ghost, e.hover = false, false, {}, {}
	e.version += 1

	// a track of one point is one being drawn
	for t, i in e.way.tracks do if len(t.points) < 2 {
		e.mode, e.picked, e.prepend = .Draw, {.Point, i, 0}, false
		return true
	}
	p := e.picked
	if e.mode == .Draw && p.kind == .Point && p.i < len(e.way.tracks) && !e.way.tracks[p.i].closed {
		e.picked.n = 0 if e.prepend else len(e.way.tracks[p.i].points) - 1
		return true
	}
	valid := false
	switch p.kind {
	case .None:
	case .Point: valid = p.i < len(e.way.tracks) && p.n < len(e.way.tracks[p.i].points)
	case .Track: valid = p.i < len(e.way.tracks)
	case .Train: valid = p.i < len(e.way.trains)
	case .Stop:  valid = p.i < len(e.way.trains) && p.n < len(e.way.trains[p.i].stops)
	}
	if e.mode == .Draw {
		e.picked = {} // the track is gone: the next click begins one
	} else {
		e.mode = .Select
		if !valid do e.picked = {}
	}
	return true
}

// In words, for the panel. Temp allocated.
name :: proc(e: ^Editor, p: Pick) -> string {
	switch p.kind {
	case .None:
	case .Point: return fmt.tprintf("%s, point %d", e.way.tracks[p.i].id, p.n + 1)
	case .Track: return e.way.tracks[p.i].id
	case .Train: return e.way.trains[p.i].id
	case .Stop:  return fmt.tprintf("%s, stop %d", e.way.trains[p.i].id, p.n + 1)
	}
	return "nothing"
}

// Metres a second as km/h, for the panel.
kmh :: proc(speed: f32) -> f32 {
	return math.round(speed * 3.6)
}

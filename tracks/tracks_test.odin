package tracks

// odin test tracks -collection:cmd=../commandos
//
// On flat ground at Krakow's scale, in metres until they become world units.
// The vehicle is commandos' test vehicle: 8 m long, 2.8 m wide, it can pull.

import "core:math/linalg"
import "core:testing"

import "../terrain"
import "cmd:mission"
import "cmd:rail"

S :: f32(0.005)
VEHICLE :: #directory + "../../commandos/testmap/vehicle.gltf"
FLAT :: Ground{world_scale = S, plane_y = 2 * S}

// Clicks, in metres, each at the cursor's place with nothing under it.
@(private = "file")
clicks :: proc(e: ^Editor, points: ..[2]f32) {
	for p in points {
		follow(e, p * S, S)
		click(e, p * S, {}, S)
		rebuild(e, FLAT)
	}
}

@(private = "file")
drawn :: proc(points: ..[2]f32) -> (e: Editor) {
	begin_draw(&e)
	clicks(&e, ..points)
	cancel(&e)
	rebuild(&e, FLAT)
	return
}

// With the test vehicle as "v".
@(private = "file")
with_vehicle :: proc(t: ^testing.T, e: ^Editor, v: ^rail.Vehicle) {
	err: string
	v^, err = rail.vehicle_load(VEHICLE)
	testing.expect(t, err == "", err)
	id := add_vehicle(e, "v", "v.glb")
	e.vehicles[id] = v
	rebuild(e, FLAT)
}

@(private = "file")
metres :: proc(p: [2]f32) -> [2]f32 {return p / S}

@(private = "file")
near :: proc(a, b: [2]f32, within: f32 = 0.05) -> bool {return linalg.length(a - b) < within}

@(test)
drawing_a_track :: proc(t: ^testing.T) {
	e := drawn({0, 0}, {50, 0}, {100, 30})
	defer destroy_editor(&e)
	testing.expect(t, len(e.way.tracks) == 1 && len(e.way.tracks[0].points) == 3 && e.mode == .Select)
	testing.expect(t, e.picked == Pick{.Track, 0, 0} && e.way.tracks[0].id == "track_1")
	l := &e.lines[0]
	testing.expectf(t, l.length > 108 && l.length < 112, "%v m", l.length)
	testing.expect(t, abs(rail.track_at(l, 20).z - 2 - mission.RAIL_TOP) < 1e-3, "on the ground")

	// on from its end, and before its start
	e.picked = {.Point, 0, 2}
	begin_draw(&e)
	clicks(&e, {150, 30})
	cancel(&e)
	e.picked = {.Point, 0, 0}
	begin_draw(&e)
	clicks(&e, {-50, 0}, {-90, 0})
	cancel(&e)
	p := e.way.tracks[0].points
	testing.expect(t, len(e.way.tracks) == 1 && len(p) == 6)
	testing.expect(t, near(metres(p[0]), {-90, 0}) && near(metres(p[5]), {150, 30}))

	// one click and Esc is no track, and leaves the others alone
	e.picked = {}
	begin_draw(&e)
	clicks(&e, {0, 90})
	testing.expect(t, len(e.way.tracks) == 2)
	cancel(&e)
	testing.expect(t, len(e.way.tracks) == 1 && e.picked.kind == .None)
}

@(test)
a_ring_closes_on_its_first_point :: proc(t: ^testing.T) {
	e: Editor
	defer destroy_editor(&e)
	begin_draw(&e)
	clicks(&e, {0, 0}, {100, 0})
	click(&e, {0, 0}, {.Point, 0, 0}, S) // two are no ring
	testing.expect(t, !e.way.tracks[0].closed && len(e.way.tracks[0].points) == 2 && e.mode == .Draw)
	clicks(&e, {100, 100}, {0, 100})
	click(&e, {100, 0}, {.Point, 0, 1}, S) // a slip onto another
	testing.expect(t, len(e.way.tracks[0].points) == 4 && e.mode == .Draw)
	click(&e, {0, 0}, {.Point, 0, 0}, S)
	rebuild(&e, FLAT)
	testing.expect(t, e.way.tracks[0].closed && len(e.way.tracks[0].points) == 4 && e.mode == .Select)
	testing.expectf(t, e.lines[0].closed && e.lines[0].length > 400, "%v m", e.lines[0].length)
	testing.expect(t, set_closed(&e, 0, false, S) && !e.lines[0].closed)
	testing.expect(t, set_closed(&e, 0, true, S) && !set_closed(&e, 0, true, S))
	// down to two points it opens
	for _ in 0 ..< 2 {
		e.picked = {.Point, 0, 0}
		erase(&e, S)
	}
	testing.expect(t, !e.way.tracks[0].closed && len(e.way.tracks[0].points) == 2)
	testing.expect(t, !set_closed(&e, 0, true, S))
	e.picked = {.Point, 0, 0}
	erase(&e, S)
	testing.expect(t, len(e.way.tracks) == 0, "one point is no track")
}

@(test)
points_move_and_go_between :: proc(t: ^testing.T) {
	e := drawn({0, 0}, {50, 0}, {100, 0}, {150, 0})
	defer destroy_editor(&e)
	testing.expect(t, insert(&e, [2]f32{70, 2} * S, S))
	p := &e.way.tracks[0].points
	testing.expect(t, e.picked == Pick{.Point, 0, 2} && len(p) == 5 && near(metres(p[2]), {70, 0}))
	rebuild(&e, FLAT)
	testing.expect(t, insert(&e, [2]f32{149, 2} * S, S) && e.picked.n == 4 && near(metres(p[5]), {150, 0}), "before the end")

	testing.expect(t, begin_move(&e))
	follow(&e, [2]f32{120, 40} * S, S)
	testing.expect(t, near(metres(e.way.tracks[0].points[4]), {120, 40}))
	cancel(&e)
	testing.expect(t, near(metres(e.way.tracks[0].points[4]), {149, 0}) && e.mode == .Select, "Esc puts it back")
	begin_move(&e)
	clicks(&e, {120, 40})
	testing.expect(t, near(metres(e.way.tracks[0].points[4]), {120, 40}) && e.mode == .Select)
	undo(&e)
	testing.expect(t, near(metres(e.way.tracks[0].points[4]), {149, 0}), "undone to before the move")

	// a ring's last piece, back to its first point
	r := drawn({0, 0}, {100, 0}, {100, 100}, {0, 100})
	defer destroy_editor(&r)
	set_closed(&r, 0, true, S)
	testing.expect(t, insert(&r, [2]f32{-15, 50} * S, S) && r.picked.n == 4 && len(r.way.tracks[0].points) == 5)
	// with nothing selected, only on a track
	r.picked = {}
	testing.expect(t, !insert(&r, [2]f32{50, 50} * S, S) && len(r.way.tracks[0].points) == 5)
}

@(test)
placing_a_train_and_its_stops :: proc(t: ^testing.T) {
	v: rail.Vehicle
	defer rail.vehicle_destroy(&v)
	e := drawn({0, 0}, {200, 0})
	defer destroy_editor(&e)
	testing.expect(t, !begin_train(&e), "nothing to make it of")
	with_vehicle(t, &e, &v)
	testing.expect(t, begin_train(&e))
	clicks(&e, {50, 7})
	tr := &e.way.trains[0]
	testing.expect(t, e.picked == Pick{.Train, 0, 0} && near(metres(tr.at), {50, 0}) && len(tr.cars) == 1 && tr.track == "track_1")
	add_car(&e, 0, "v", S)
	add_car(&e, 0, "v", S)
	rebuild(&e, FLAT)
	testing.expect(t, problem(&e, 0, S) == "" && abs(train_length(&e, tr^) - 24) < 1e-3)

	// the later one put first: they are made in the train's order, and the
	// selection stays on the one it was on
	testing.expect(t, begin_stop(&e))
	clicks(&e, {150, 3})
	begin_stop(&e)
	clicks(&e, {100, -3})
	testing.expect(t, near(metres(tr.stops[0].at), {100, 0}) && near(metres(tr.stops[1].at), {150, 0}))
	testing.expect(t, e.picked == Pick{.Stop, 0, 0} && tr.stops[0].wait == DEFAULT_WAIT)
	// moved past the other
	begin_move(&e)
	clicks(&e, {180, 0})
	testing.expect(t, near(metres(tr.stops[1].at), {180, 0}) && e.picked.n == 1)

	// a second train is made like the last, and on an open track has room for
	// its length behind its front
	set_speed(&e, 0, 11)
	begin_train(&e)
	clicks(&e, {3, 0})
	testing.expect(t, len(e.way.trains) == 2 && len(e.way.trains[1].cars) == 3 && e.way.trains[1].speed == 11)
	testing.expectf(t, near(metres(e.way.trains[1].at), {24, 0}), "%v", metres(e.way.trains[1].at))
	testing.expect(t, problem(&e, 1, S) == "")
	add_car(&e, 1, "v", S)
	rebuild(&e, FLAT)
	testing.expect(t, near(metres(e.way.trains[1].at), {32, 0}) && problem(&e, 1, S) == "", "a car more: farther on")
}

@(test)
trains_stay_on_a_track_that_changes :: proc(t: ^testing.T) {
	v: rail.Vehicle
	defer rail.vehicle_destroy(&v)
	e := drawn({0, 0}, {100, 0}, {200, 0})
	defer destroy_editor(&e)
	with_vehicle(t, &e, &v)
	begin_train(&e)
	clicks(&e, {60, 0})
	begin_stop(&e)
	clicks(&e, {140, 0})
	e.picked = {.Point, 0, 1}
	begin_move(&e)
	clicks(&e, {100, 60})
	tr := e.way.trains[0]
	on :: proc(e: ^Editor, p: [2]f32) -> f32 {
		_, off := rail.track_nearest(&e.lines[0], p / S)
		return off
	}
	testing.expectf(t, on(&e, tr.at) < 0.02 && on(&e, tr.stops[0].at) < 0.02, "%v and %v m off", on(&e, tr.at), on(&e, tr.stops[0].at))
	testing.expect(t, problem(&e, 0, S) == "" && metres(tr.at).y > 20)

	// turned round it runs the other way: from the same place, its stop now
	// behind it and never made
	turn_track(&e, 0, S)
	rebuild(&e, FLAT)
	testing.expect(t, near(metres(e.way.tracks[0].points[0]), {200, 0}))
	testing.expect(t, near(metres(e.way.trains[0].at), metres(tr.at), 0.1))

	// a track goes with its trains, and comes back with them
	e.picked = {.Track, 0, 0}
	erase(&e, S)
	testing.expect(t, len(e.way.tracks) == 0 && len(e.way.trains) == 0)
	undo(&e)
	testing.expect(t, len(e.way.tracks) == 1 && len(e.way.trains) == 1 && len(e.way.trains[0].stops) == 1)
}

@(test)
undo_and_redo :: proc(t: ^testing.T) {
	e: Editor
	defer destroy_editor(&e)
	begin_draw(&e)
	clicks(&e, {0, 0}, {50, 0}, {100, 0})
	undo(&e) // drawing goes on without the last
	testing.expect(t, e.mode == .Draw && e.picked == Pick{.Point, 0, 1})
	clicks(&e, {60, 50})
	testing.expect(t, len(e.way.tracks[0].points) == 3 && near(metres(e.way.tracks[0].points[2]), {60, 50}))
	testing.expect(t, !redo(&e), "a new point: the old one is gone")
	cancel(&e)
	for _ in 0 ..< 2 do undo(&e)
	testing.expect(t, e.mode == .Draw && len(e.way.tracks[0].points) == 1, "one point left: it is being drawn")
	undo(&e)
	testing.expect(t, len(e.way.tracks) == 0 && !undo(&e))
	redo(&e)
	testing.expect(t, e.mode == .Draw && e.picked == Pick{.Point, 0, 0})
	for redo(&e) {}
	cancel(&e)
	testing.expect(t, len(e.way.tracks) == 1 && len(e.way.tracks[0].points) == 3)

	// one drag of a slider is one step
	append(&e.way.trains, Train{speed = 5})
	n := len(e.undo)
	for s in 6 ..= 9 do set_speed(&e, 0, f32(s))
	release(&e)
	testing.expect(t, len(e.undo) == n + 1)
	set_speed(&e, 0, 12)
	release(&e)
	undo(&e)
	testing.expect(t, e.way.trains[0].speed == 9)
	undo(&e)
	testing.expect(t, e.way.trains[0].speed == 5)
}

// The trains run as in the game, and stand at their start again after a change.
@(test)
running_for_a_look :: proc(t: ^testing.T) {
	v: rail.Vehicle
	defer rail.vehicle_destroy(&v)
	e := drawn({0, 0}, {200, 0})
	defer destroy_editor(&e)
	with_vehicle(t, &e, &v)
	begin_train(&e)
	clicks(&e, {20, 0})
	begin_stop(&e)
	clicks(&e, {120, 0})
	run(&e, 1)
	testing.expect(t, abs(e.runs[0].train.front - 20) < 0.01, "not asked to")
	e.running = true
	for _ in 0 ..< 60 * 25 do run(&e, 1.0 / 60)
	testing.expectf(t, e.runs[0].waiting && abs(e.runs[0].train.front - 120) < 0.05, "at %v m", e.runs[0].train.front)
	set_speed(&e, 0, 3)
	testing.expect(t, !e.running)
	rebuild(&e, FLAT)
	testing.expect(t, abs(e.runs[0].train.front - 20) < 0.01)
}

@(test)
what_the_game_would_refuse_is_said :: proc(t: ^testing.T) {
	v, blunt: rail.Vehicle
	defer rail.vehicle_destroy(&v)
	defer rail.vehicle_destroy(&blunt)
	e := drawn({0, 0}, {30, 0})
	defer destroy_editor(&e)
	with_vehicle(t, &e, &v)
	begin_train(&e)
	clicks(&e, {28, 0})
	said :: proc(t: ^testing.T, e: ^Editor, what: string, loc := #caller_location) {
		rebuild(e, FLAT)
		testing.expect_value(t, problem(e, 0, S), what, loc = loc)
		testing.expect(t, (e.runs[0].train.track == nil) == (what != ""), "it stands there only if it can run", loc = loc)
	}
	said(t, &e, "")
	for _ in 0 ..< 3 do add_car(&e, 0, "v", S)
	said(t, &e, "32 m long, its track 30 m")
	remove_car(&e, 0, 3)
	said(t, &e, "")
	e.way.trains[0].at = {20 * S, 0}
	said(t, &e, "24 m long, only 20 m of track behind its front")
	e.way.trains[0].at = {28 * S, 9 * S}
	said(t, &e, "9 m off its track")
	e.way.trains[0].at = {28 * S, 0}
	append(&e.way.trains[0].stops, Stop{at = {20 * S, 8 * S}})
	said(t, &e, "stop 1 is 8 m off its track")
	clear(&e.way.trains[0].stops)

	blunt, _ = rail.vehicle_load(VEHICLE)
	blunt.coupling[.Rear] = {shackle = -1, link = -1}
	e.vehicles[add_vehicle(&e, "blunt", "blunt.glb")] = &blunt
	add_car(&e, 0, "blunt", S)
	remove_car(&e, 0, 0)
	said(t, &e, "")
	turn_car(&e, 0, 2)
	said(t, &e, "car 3 cannot be coupled to the one ahead")
	turn_car(&e, 0, 2)
	add_vehicle(&e, "lost", "lost.glb")
	add_car(&e, 0, "lost", S)
	said(t, &e, "car 4: lost is not loaded")
	for _ in 0 ..< 4 do remove_car(&e, 0, 0)
	said(t, &e, "no cars")
}

// The rails lie on the terrain, evenly from point to point, and off it as high
// as the last point on it.
@(test)
rails_follow_the_ground :: proc(t: ^testing.T) {
	pos: [dynamic][3]f32
	op: [dynamic]f32
	defer delete(pos)
	defer delete(op)
	for z := f32(-20); z <= 20; z += 0.25 do for x := f32(0); x <= 100; x += 0.25 {
		append(&pos, [3]f32{x, 0.05 * x, z} * S)
		append(&op, 1)
	}
	ter, ok := terrain.build(pos[:], op[:], terrain.default_params(S))
	defer terrain.destroy(&ter)
	testing.expect(t, ok)
	e := drawn({-50, 0}, {20, 0}, {80, 0}, {150, 0})
	defer destroy_editor(&e)
	rebuild(&e, Ground{ter, true, 0, S})
	l := &e.lines[0]
	h :: proc(l: ^rail.Track, x: f32) -> f32 {
		at, _ := rail.track_nearest(l, {x, 0})
		return rail.track_at(l, at).z - mission.RAIL_TOP
	}
	testing.expectf(t, abs(h(l, -50) - 1) < 0.15 && abs(h(l, 20) - 1) < 0.15, "%v, %v", h(l, -50), h(l, 20))
	testing.expectf(t, abs(h(l, 50) - 2.5) < 0.2 && abs(h(l, 80) - 4) < 0.15, "%v, %v", h(l, 50), h(l, 80))
	testing.expectf(t, abs(h(l, 150) - h(l, 80)) < 1e-3, "%v", h(l, 150))
}

// On a ring a train may stand anywhere, and comes to its stops from there on.
@(test)
a_train_on_a_ring :: proc(t: ^testing.T) {
	v, dead: rail.Vehicle
	defer rail.vehicle_destroy(&v)
	defer rail.vehicle_destroy(&dead)
	e: Editor
	defer destroy_editor(&e)
	// drawn on from its start, it closes on its other end
	begin_draw(&e)
	clicks(&e, {0, 0}, {100, 0}, {100, 100})
	cancel(&e)
	e.picked = {.Point, 0, 0}
	begin_draw(&e)
	clicks(&e, {0, 100})
	click(&e, {}, {.Point, 0, 0}, S)
	testing.expect(t, !e.way.tracks[0].closed, "the end it goes on from")
	click(&e, {}, {.Point, 0, 3}, S)
	testing.expect(t, e.way.tracks[0].closed && len(e.way.tracks[0].points) == 4)

	// the first train is of what can pull, not of the first model
	dead, _ = rail.vehicle_load(VEHICLE)
	dead.driver = 0
	e.vehicles[add_vehicle(&e, "wagon", "wagon.glb")] = &dead
	with_vehicle(t, &e, &v)
	l := &e.lines[0]
	begin_train(&e)
	clicks(&e, rail.track_at(l, 5).xy)
	tr := &e.way.trains[0]
	testing.expect(t, tr.cars[0].vehicle == "v")
	add_car(&e, 0, "wagon", S)
	rebuild(&e, FLAT)
	testing.expect_value(t, problem(&e, 0, S), "") // its tail over the ring's closing
	l = &e.lines[0]
	metres_of :: proc(l: ^rail.Track, p: [2]f32) -> f32 {
		at, _ := rail.track_nearest(l, p / S)
		return at
	}
	testing.expectf(t, abs(metres_of(l, tr.at) - 5) < 0.05, "%v", metres_of(l, tr.at))

	for at in ([]f32{2, 300, 100, 5}) {
		e.picked = {.Train, 0, 0}
		begin_stop(&e)
		clicks(&e, rail.track_at(&e.lines[0], at).xy)
	}
	for want, i in ([]f32{5, 100, 300, 2}) {
		got := metres_of(&e.lines[0], tr.stops[i].at)
		testing.expectf(t, abs(got - want) < 0.05, "stop %d at %v m, not %v", i + 1, got, want)
	}
	// a hair behind its front it still stands on it, and is not a lap away
	tr.stops[0].at = place(&e, 0, 4.98, S)
	sort_stops(&e, 0, S)
	testing.expect(t, abs(metres_of(&e.lines[0], tr.stops[0].at) - 4.98) < 0.01)
}

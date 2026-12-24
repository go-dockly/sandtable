package gameplay

// odin test gameplay -collection:cmd=../commandos
//
// A flat map of 60 x 40 m at Krakow's scale, turned 30 degrees against the
// capture. Places in the tests are map metres until they become world units.

import "core:math/linalg"
import "core:strings"
import "core:testing"

import "cmd:gamemap"

S :: f32(0.005)

@(private = "file")
Fixture :: struct {
	e: Editor,
	m: gamemap.Map,
	c: Check,
}

// Buildings: x, y, width, depth; 6 m high. roofs: one can walk on them.
@(private = "file")
fixture :: proc(t: ^testing.T, roofs: bool, buildings: ..[4]f32) -> (f: Fixture) {
	f.m = gamemap.make_map({origin = {0.3, -0.2}, size = {60, 40}, yaw = 30, world_scale = S}, 1, 60, 40)
	for y in 0 ..< 40 do for x in 0 ..< 60 do gamemap.set_cell(&f.m, 0, x, y, 0, .Ground)
	edits := make([dynamic]gamemap.Edit, context.temp_allocator)
	for b, i in buildings {
		ring := make([][2]f32, 4, context.temp_allocator)
		ring[0], ring[1], ring[2], ring[3] = {b.x, b.y}, {b.x + b[2], b.y}, {b.x + b[2], b.y + b[3]}, {b.x, b.y + b[3]}
		append(&edits, gamemap.Edit{id = strings.repeat("b", i + 1, context.temp_allocator), kind = .Building, footprint = ring, height = 6, walkable_roof = roofs})
	}
	for p in gamemap.apply_edits(&f.m, edits[:], context.temp_allocator) do testing.expect(t, false, p.message)
	return
}

@(private = "file")
done :: proc(f: ^Fixture) {
	check_destroy(&f.c)
	destroy_editor(&f.e)
	gamemap.destroy(&f.m)
}

@(private = "file")
at :: proc(f: ^Fixture, x, y: f32, floor: f32 = 0) -> Place {
	return {gamemap.map_to_world(f.m.frame, {x, y, 0}).xz, floor}
}

@(private = "file")
clicks :: proc(f: ^Fixture, points: ..[2]f32) {
	for p in points {
		follow(&f.e, at(f, p.x, p.y))
		click(&f.e, at(f, p.x, p.y), {})
	}
}

@(private = "file")
put :: proc(f: ^Fixture, what: Kind, x, y: f32) {
	begin_put(&f.e, what)
	clicks(f, {x, y})
}

@(private = "file")
guard :: proc(f: ^Fixture, points: ..[2]f32) {
	cancel(&f.e)
	cancel(&f.e)
	begin_draw(&f.e)
	clicks(f, ..points)
	cancel(&f.e)
}

@(private = "file")
near :: proc(f: ^Fixture, p: [2]f32, x, y: f32) -> bool {return linalg.length(on_map(&f.m, p) - {x, y}) < 0.02}

// The notes, once each a line.
@(private = "file")
said :: proc(f: ^Fixture) -> string {
	check_destroy(&f.c)
	f.c = check(f.e.g, &f.m)
	b := strings.builder_make(context.temp_allocator)
	for n in f.c.notes {
		strings.write_string(&b, "! " if n.bad else "- ")
		strings.write_string(&b, n.text)
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

@(test)
drawing_a_round :: proc(t: ^testing.T) {
	f := fixture(t, false)
	defer done(&f)
	e := &f.e
	begin_draw(e)
	clicks(&f, {10, 10})
	testing.expect(t, len(e.g.guards) == 1 && e.g.guards[0].id == "guard_1" && e.picked == Pick{.Point, 0, 0})
	clicks(&f, {10, 30}, {30, 30})
	g := &e.g.guards[0]
	testing.expect(t, len(g.patrol) == 3 && near(&f, g.patrol[2], 30, 30))
	// he looks where he goes first: the map's +y, 30 degrees on from the world's
	testing.expectf(t, abs(g.facing - 120) < 0.2, "%v", g.facing)
	click(e, at(&f, 10, 30), {.Point, 0, 1})
	testing.expect(t, len(g.patrol) == 3 && e.mode == .Draw, "a slip on his own point")
	click(e, at(&f, 10, 10), {.Point, 0, 0})
	testing.expect(t, e.mode == .Select && e.picked == Pick{.Guard, 0, 0} && len(g.patrol) == 3, "on his first: done")

	// on from a point in the middle; then another man
	e.picked = {.Point, 0, 1}
	begin_draw(e)
	clicks(&f, {20, 35})
	testing.expect(t, len(g.patrol) == 4 && near(&f, g.patrol[2], 20, 35) && near(&f, g.patrol[3], 30, 30))
	cancel(e)
	testing.expect(t, e.picked.kind == .Guard)
	begin_draw(e)
	clicks(&f, {50, 10})
	testing.expect(t, len(e.g.guards) == 2 && e.g.guards[1].id == "guard_2" && len(e.g.guards[1].patrol) == 1, "with a guard selected, a new one")
}

@(test)
moving_turning_deleting :: proc(t: ^testing.T) {
	f := fixture(t, false)
	defer done(&f)
	e := &f.e
	guard(&f, {10, 10}, {10, 30}, {30, 30})
	g := &e.g.guards[0]
	e.picked = {.Guard, 0, 0}
	testing.expect(t, begin_move(e))
	follow(e, at(&f, 12, 11, 6))
	testing.expect(t, near(&f, g.patrol[0], 12, 11) && near(&f, g.patrol[2], 32, 31) && g.height == 6, "his round with him, and up")
	cancel(e)
	g = &e.g.guards[0]
	testing.expect(t, near(&f, g.patrol[2], 30, 30) && g.height == 0 && e.mode == .Select)
	e.picked = {.Point, 0, 2}
	begin_move(e)
	click(e, at(&f, 1, 1), {}) // put down where it was last seen
	testing.expect(t, near(&f, e.g.guards[0].patrol[2], 30, 30))
	begin_move(e)
	clicks(&f, {40, 30})
	g = &e.g.guards[0]
	testing.expect(t, near(&f, g.patrol[2], 40, 30) && near(&f, g.patrol[0], 10, 10))
	undo(e)
	testing.expect(t, near(&f, e.g.guards[0].patrol[2], 30, 30))

	e.picked = {.Point, 0, 0}
	begin_move(e)
	follow(e, at(&f, 9, 9, 6))
	testing.expect(t, e.g.guards[0].height == 6, "onto a roof with his first point")
	cancel(e)

	// a point more on the leg nearest: also the one back to the first
	g = &e.g.guards[0]
	testing.expect(t, insert(e, at(&f, 20, 31)) && e.picked == Pick{.Point, 0, 2} && near(&f, g.patrol[2], 20, 31))
	testing.expect(t, insert(e, at(&f, 21, 19)) && e.picked == Pick{.Point, 0, 4} && len(g.patrol) == 5)

	was := g.facing
	turn(e, -15)
	testing.expect(t, abs(g.facing - (was - 15)) < 0.01)
	for _ in 0 ..< 10 do turn(e, -15)
	testing.expectf(t, g.facing >= 0 && g.facing < 360, "%v", g.facing)

	e.picked = {.Point, 0, 4}
	erase(e)
	testing.expect(t, len(e.g.guards[0].patrol) == 4 && e.picked == Pick{.Guard, 0, 0})
	erase(e)
	testing.expect(t, len(e.g.guards) == 0 && e.picked.kind == .None && !erase(e))
	guard(&f, {5, 5})
	e.picked = {.Point, 0, 0}
	erase(e)
	testing.expect(t, len(e.g.guards) == 0, "his last point: he goes")
	guard(&f, {5, 5})
	testing.expect(t, e.picked.kind == .Guard)
	undo(e)
	testing.expect(t, len(e.g.guards) == 0 && e.picked.kind == .None, "nobody left to be selected")
}

@(test)
one_start_one_way_out :: proc(t: ^testing.T) {
	f := fixture(t, false)
	defer done(&f)
	e := &f.e
	put(&f, .Start, 5, 5)
	put(&f, .Start, 6, 5)
	p, _ := e.g.spawn.?
	testing.expect(t, near(&f, p, 6, 5) && e.picked.kind == .Start && e.mode == .Select)
	put(&f, .Objective, 20, 20)
	o, _ := e.g.objective.?
	testing.expect(t, o.id == "documents" && o.kind == "retrieve" && near(&f, o.at, 20, 20))
	put(&f, .Exit, 50, 30)
	for r in 5 ..= 9 do set_radius(e, f32(r))
	release(e)
	begin_move(e)
	clicks(&f, {51, 30})
	x, _ := e.g.extraction.?
	testing.expect(t, x.radius == 9 && near(&f, x.at, 51, 30))
	undo(e)
	undo(e)
	x, _ = e.g.extraction.?
	testing.expect(t, x.radius == DEFAULT_RADIUS, "one drag, one step")
	undo(e)
	testing.expect(t, e.g.extraction == nil && e.picked.kind == .None)
	redo(e)
	testing.expect(t, e.g.extraction != nil)
	for kind in ([]Kind{.Start, .Objective, .Exit}) {
		e.picked = {kind, 0, 0}
		erase(e)
	}
	testing.expect(t, is_empty(e.g))
	undo(e)
	undo(e)
	o, _ = e.g.objective.?
	testing.expect(t, o.id == "documents" && e.g.spawn == nil)
}

@(test)
what_cannot_work_is_said :: proc(t: ^testing.T) {
	// a house, and a wall of houses from edge to edge at x 40..44
	f := fixture(t, false, {20, 10, 10, 10}, {40, 0, 4, 40})
	defer done(&f)
	testing.expect_value(t, said(&f), "")
	put(&f, .Start, 5, 15)
	testing.expect_value(t, said(&f), "- no way out yet: the mission cannot be won\n")
	put(&f, .Exit, 10, 30)
	put(&f, .Objective, 25, 15) // inside, but the wall is 5 m off
	testing.expect_value(t, said(&f), "! no way from the start to the objective\n")
	put(&f, .Objective, 22, 15) // from outside the wall
	testing.expect_value(t, said(&f), "")
	put(&f, .Exit, 55, 30)
	testing.expect_value(t, said(&f), "! no way from the start to the way out\n")
	put(&f, .Exit, 10, 30)
	put(&f, .Start, 25, 15)
	testing.expect_value(t, said(&f), "! the start has no room to stand\n")
	put(&f, .Start, 5, 15)

	guard(&f, {35, 5}, {35, 35}, {25, 15}, {55, 20}, {70, 20})
	testing.expect_value(t, said(&f), "! guard_1, point 3 has no room to stand\n! guard_1, point 5 is off the map\n")
	testing.expect(t, f.c.notes[0].who == {.Point, 0, 2} && len(f.c.ways) == 1)
	f.e.picked = {.Guard, 0, 0}
	erase(&f.e)
	guard(&f, {35, 5}, {55, 20})
	testing.expect_value(t, said(&f), "! guard_1 finds no way from point 1 to 2\n! guard_1 finds no way from point 2 to 1\n")
}

// The way he walks is the game's, round the house; and a man on a roof stands
// on it and sees over what is in front.
@(test)
ways_and_roofs :: proc(t: ^testing.T) {
	f := fixture(t, true, {20, 10, 10, 10})
	defer done(&f)
	guard(&f, {15.5, 15.5}, {35.5, 15.5})
	testing.expect_value(t, said(&f), "- no start yet: the export takes open ground in the middle\n- no way out yet: the mission cannot be won\n")
	testing.expect(t, len(f.c.ways) == 2 && f.c.ways[0].guard == 0)
	length: f32
	way := f.c.ways[0].points
	for p, i in way[1:] do length += linalg.length(p - way[i])
	testing.expectf(t, length > 22 && length < 40, "%v m round the house", length)

	floor, ok := roof_at(&f.m, at(&f, 25.5, 15.5).at, 6.2)
	testing.expect(t, ok && floor == 6)
	_, ok = roof_at(&f.m, at(&f, 25.5, 15.5).at, 0)
	testing.expect(t, !ok, "the ground under it")
	_, ok = roof_at(&f.m, at(&f, 5.5, 15.5).at, 0)
	testing.expect(t, !ok)

	f.e.picked = {.Guard, 0, 0}
	erase(&f.e)
	put(&f, .Exit, 5, 35)
	put(&f, .Start, 5.5, 15.5)
	cancel(&f.e)
	begin_draw(&f.e)
	click(&f.e, at(&f, 22.5, 15.5, 6), {})
	cancel(&f.e)
	f.e.g.guards[0].facing = 180 + 30 // the map's -x
	testing.expect_value(t, said(&f), "- guard_1 sees the start\n")
	testing.expect(t, len(f.c.ways) == 0, "a post is no round")
	f.e.g.guards[0].facing = 180 + 30 + 40 // just in the corner of his eye
	testing.expect_value(t, said(&f), "- guard_1 sees the start\n")
	f.e.g.guards[0].facing = 30
	testing.expect_value(t, said(&f), "")
}

@(test)
what_a_guard_sees :: proc(t: ^testing.T) {
	f := fixture(t, false, {20, 10, 10, 10})
	defer done(&f)
	// how far the outline goes along a row of the map, and where it begins
	row :: proc(lines: [][2][3]f32, y: f32) -> (first, last: f32) {
		first = max(f32)
		for l in lines do if l[0].x == l[1].x && min(l[0].y, l[1].y) == y {
			first, last = min(first, l[0].x), max(last, l[0].x)
		}
		return
	}
	first, last := row(sight(&f.m, {10.5, 15.5}, 0, 0), 15) // towards the house
	testing.expectf(t, first <= 12 && last >= 19 && last <= 20, "up to the wall: %v to %v", first, last)
	first, last = row(sight(&f.m, {30.5, 30.5}, 0, 0), 30)
	testing.expectf(t, last == 54 || last == 55, "24 m far: %v", last)
	first, last = row(sight(&f.m, {30.5, 30.5}, 0, 180), 30)
	testing.expectf(t, first == 6 || first == 7, "and turned round: %v", first)

	// from a roof: not the street under it, but the far side of it
	roof := fixture(t, true, {20, 10, 10, 10})
	defer done(&roof)
	first, last = row(sight(&roof.m, {28.5, 15.5}, 6, 0), 15)
	gap := false
	for l in sight(&roof.m, {28.5, 15.5}, 6, 0) do if l[0].x == l[1].x && min(l[0].y, l[1].y) == 15 && l[0].x > 30 && l[0].x < 40 do gap = true
	testing.expectf(t, gap && last > 50, "%v, to %v", gap, last)
}

// The game itself runs: a man on his round, and what comes of standing in it.
@(test)
a_look_at_them_walking :: proc(t: ^testing.T) {
	f := fixture(t, false)
	defer done(&f)
	guard(&f, {10.5, 30.5}, {40.5, 30.5})
	r: Run
	run_start(&r, f.e.g, &f.m)
	for _ in 0 ..< 60 * 5 do run_update(&r, false, 1.0 / 60)
	testing.expectf(t, abs(r.world.guards[0].position.x - 25.5) < 0.6, "5 s at 3 m a second: %v", r.world.guards[0].position)
	testing.expect_value(t, run_text(r, f.e.g), "5 s")

	put(&f, .Start, 30.5, 5.5)
	run_start(&r, f.e.g, &f.m)
	for _ in 0 ..< 60 * 5 do run_update(&r, true, 1.0 / 60)
	testing.expect_value(t, run_text(r, f.e.g), "5 s, nobody sees the start")
	put(&f, .Start, 30.5, 30.5)
	run_start(&r, f.e.g, &f.m)
	defer run_stop(&r)
	for _ in 0 ..< 60 * 20 do run_update(&r, true, 1.0 / 60)
	testing.expectf(t, r.spotted > 1 && r.spotted < 4 && r.world.outcome == .FAILED, "%v s, %v", r.spotted, r.world.outcome)
	testing.expect(t, strings.has_suffix(run_text(r, f.e.g), ", and gets him"))
}

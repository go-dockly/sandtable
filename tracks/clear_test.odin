package tracks

// What stands in a track's way, on a flat map of 100 x 60 m turned by 30
// degrees against the capture, at Krakow's scale.

import "core:testing"

import "cmd:gamemap"

@(private = "file")
Fixture :: struct {
	e: Editor,
	m: gamemap.Map,
}

// A track through these places of the map.
@(private = "file")
laid :: proc(f: ^Fixture, closed: bool, points: ..[2]f32) {
	f.m = gamemap.make_map({origin = {0.3, -0.2}, size = {100, 60}, yaw = 30, world_scale = S, ground = 2 * S}, 1, 100, 60)
	t := Track{closed = closed}
	for p in points do append(&t.points, gamemap.map_to_world(f.m.frame, {p.x, p.y, 0}).xz)
	append(&f.e.way.tracks, t)
	rebuild(&f.e, {world_scale = S, plane_y = 2 * S})
}

@(private = "file")
lift :: proc(f: ^Fixture) {
	destroy_editor(&f.e)
	gamemap.destroy(&f.m)
}

// A solid box on the map: x, y, width, depth, and what of it is solid.
@(private = "file")
stand :: proc(f: ^Fixture, kind: gamemap.Feature_Kind, id: string, x, y, w, d, height: f32, bottom: f32 = 0) {
	ring := make([][2]f32, 4, f.m.allocator)
	ring[0], ring[1], ring[2], ring[3] = {x, y}, {x + w, y}, {x + w, y + d}, {x, y + d}
	rings := make([][][2]f32, 1, f.m.allocator)
	rings[0] = ring
	append(&f.m.features, gamemap.Feature{id = id, kind = kind, footprint = rings, height = height, bottom = bottom})
}

@(test)
a_house_on_the_track :: proc(t: ^testing.T) {
	f: Fixture
	defer lift(&f)
	laid(&f, false, {0, 30}, {50, 30}, {99, 30})
	stand(&f, .Building, "b:40,30", 35, 25, 10, 20, 8)
	stand(&f, .Building, "b:70,40", 60, 33, 20, 10, 8) // 3 m off: room enough
	list := obstacles(&f.e, &f.m, S)
	defer obstacles_destroy(&list)
	testing.expect_value(t, len(list), 1)
	if len(list) != 1 do return
	o := list[0]
	testing.expect(t, o.through && o.kind == .Building && o.id == "b:40,30" && o.track == 0)
	testing.expectf(t, abs(o.from - (35 - CLEAR_SIDE)) < 0.6 && abs(o.to - (45 + CLEAR_SIDE)) < 0.6, "%v to %v", o.from, o.to)
	testing.expect_value(t, obstacle_text({from = 33.4, to = 46.2, through = true, id = "b:40,30"}), "through building b:40,30, 33 to 47 m")
}

@(test)
what_may_stand_by_a_track :: proc(t: ^testing.T) {
	f: Fixture
	defer lift(&f)
	laid(&f, false, {0, 30}, {50, 30}, {99, 30})
	stand(&f, .Volume, "platform", 5, 31.5, 10, 5, 1.1)
	stand(&f, .Wall, "wall", 20, 31.5, 10, 0.5, 2.5) // a platform's distance, but taller
	stand(&f, .Tree, "canopy", 35, 28, 5, 5, 9, bottom = 6) // over the train
	stand(&f, .Tree, "low", 45, 28, 5, 5, 9, bottom = 5) // over a wagon, not over a chimney
	stand(&f, .Volume, "kerb", 55, 28, 5, 5, 0.2)
	stand(&f, .Prop, "prop:3", 65, 28, 4, 5, 1.5)
	list := obstacles(&f.e, &f.m, S)
	defer obstacles_destroy(&list)
	testing.expect_value(t, len(list), 3)
	if len(list) != 3 do return
	testing.expect(t, list[0].id == "wall" && !list[0].through)
	testing.expect(t, list[1].id == "low" && list[1].through)
	testing.expect(t, list[2].id == "prop:3" && list[2].through)
	testing.expect_value(t, obstacle_text({from = 0, to = 1, kind = .Prop, id = "prop:3"}), "too close to object #3, 0 to 1 m")
}

// A house at a ring's closing is met once, one the ring goes through twice
// twice; a courtyard is free.
@(test)
rings_and_courtyards :: proc(t: ^testing.T) {
	f: Fixture
	defer lift(&f)
	laid(&f, true, {50, 10}, {80, 30}, {50, 50}, {20, 30})
	stand(&f, .Building, "at the start", 45, 5, 10, 10, 8)
	stand(&f, .Building, "bar", 60, 0, 4, 60, 8)
	yard := make([][2]f32, 4, f.m.allocator)
	yard[0], yard[1], yard[2], yard[3] = {5, 15}, {32, 15}, {32, 45}, {5, 45}
	stand(&f, .Building, "with a yard", 1, 10, 36, 40, 8)
	with := make([][][2]f32, 2, f.m.allocator)
	with[0], with[1] = f.m.features[2].footprint[0], yard
	f.m.features[2].footprint = with

	list := obstacles(&f.e, &f.m, S)
	defer obstacles_destroy(&list)
	count :: proc(list: []Obstacle, id: string) -> (n: int) {
		for o in list do if o.id == id do n += 1
		return
	}
	testing.expect(t, count(list[:], "at the start") == 1 && count(list[:], "bar") == 2 && count(list[:], "with a yard") == 2)
	l := &f.e.lines[0]
	testing.expectf(t, list[0].from > list[0].to && list[0].through, "%v to %v", list[0].from, list[0].to)
	middle := obstacle_middle(l, list[0])
	testing.expectf(t, min(middle, l.length - middle) < 1.5, "its middle is the start: %v of %v", middle, l.length)
}

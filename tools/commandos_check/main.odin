package commandos_check

// The Commandos export (scene/game.odin) against the game's own code: a
// synthetic town, its gameplay map built and the mission exported as the
// editor's ctrl+E does, then loaded with commandos' mission.load and walked
// with its collision and A*. Needs a commandos checkout next to sandtable:
//
//   dev/
//     commandos/
//     sandtable/    <- here
//
//   odin run tools/commandos_check -collection:cmd=../commandos -collection:st=.

import "core:fmt"
import "core:math"
import "core:os"

import "st:gameplay"
import "st:mapgen"
import "st:scene"
import "st:terrain"
import "st:tracks"
import "cmd:actors"
import "cmd:game"
import "cmd:gamemap"
import "cmd:geom"
import "cmd:mission"
import "cmd:nav"
import "cmd:rail"

S :: f32(0.005) // Krakow's world scale
CORNER :: [2]f32{5, -3}

fails := 0
check :: proc(ok: bool, what: string, args: ..any) {
	fmt.printf("%s  ", "ok  " if ok else "FAIL")
	fmt.printfln(what, ..args)
	if !ok do fails += 1
}

main :: proc() {
	// the scene test's town: 60 x 60 m, a 20 x 20 m building 10 m tall at 30..50
	pos: [dynamic][3]f32
	op: [dynamic]f32
	for z := f32(0); z <= 60; z += 0.25 {
		for x := f32(0); x <= 60; x += 0.25 {
			y := f32(0)
			if x >= 30 && x <= 50 && z >= 30 && z <= 50 do y = 10
			if x >= 20 && x <= 21 && z >= 42 && z <= 58 do y = 1.2 // a low wall: not a building, cover
			append(&pos, [3]f32{CORNER.x + x, y, CORNER.y + z} * S)
			append(&op, 1)
		}
	}
	ter, ok := terrain.build(pos[:], op[:], terrain.default_params(S))
	check(ok, "terrain built")
	origin, size := scene.default_region(ter, S)
	g := scene.Game{origin = origin, size = size}
	at := CORNER - origin / S // the town's corner in game units
	fmt.printfln("region %v m, town corner at game %v", size, at)

	// ---- the map, as the export builds it: the car goes in as a prop ---------------
	// a car west of the building, turned 30 degrees
	car_local := [2]f32{20, 40}
	car_yaw := f32(30) * math.RAD_PER_DEG
	car_size := [3]f32{4.1, 1.5, 1.7}
	cw := (CORNER + car_local) * S
	props := []mapgen.Prop{mapgen.prop_from_box("1", cw, car_size.xz * S * 0.5, car_yaw, 0, car_size.y * S)}
	tm := ter
	gm, mstats := mapgen.build({terrain = &tm, world_scale = S, origin = g.origin, size = g.size, props = props, params = mapgen.default_params()})
	defer gamemap.destroy(&gm)
	fmt.printfln("mapgen: %v", mstats)
	// the level's edits (none here) stamp the features, as the editor's export does
	for pr in gamemap.apply_edits(&gm, nil, context.temp_allocator) do check(false, "stamp: %s", pr.message)
	town_map := "commandos_check.town.map.json"
	check(gamemap.save(gm, town_map) == .None, "written %s", town_map)
	defer os.remove(town_map)
	defer os.remove(gamemap.bin_path(town_map, context.temp_allocator))

	objects := []scene.Export_Object{{
		id = 1, asset = "../models/car/volkswagen_82.glb",
		position = {cw.x, 0, cw.y}, rotation = {0, car_yaw, 0}, scale = {1, 1, 1}, up = {0, 1, 0},
		size_m = car_size,
	}}
	// positions are map metres
	spawn := mp(&gm, {8, 40})
	exit := mp(&gm, {57, 40})
	car := mp(&gm, car_local)
	post_a, post_b := mp(&gm, {10, 10}), mp(&gm, {55, 10})
	base_text := fmt.tprintf(`{{"id": "town", "playerSpawn": {{"x": %v, "y": %v}}, "extraction": {{"x": %v, "y": %v, "radius": 2}},
	  "guards": [{{"id": "g", "speed": 3, "pauseDuration": 1, "patrol": [{{"x": %v, "y": %v}}, {{"x": %v, "y": %v}}]}}]}}`,
		spawn.x, spawn.y, exit.x, exit.y, post_a.x, post_a.y, post_b.x, post_b.y)
	base, bok := scene.parse_mission(transmute([]byte)base_text)
	check(bok, "base parsed")

	text, stats := scene.export_mission(scene.Export_Input{
		game = g, world_scale = S, ground = ter.lo, objects = objects, base = base,
		id = "town", title = "Town", source_level = "town.json", terrain_path = "town.spz",
		map_path = town_map, map_frame = gm.frame, game_map = &gm,
	})
	fmt.printfln("export: %v", stats)
	check(stats.props == 1 && len(stats.dropped) == 0, "one prop, nothing dropped")
	path := "commandos_check.mission.json"
	defer os.remove(path)
	check(os.write_entire_file(path, transmute([]byte)text) == nil, "written %s", path)

	// ---- the game's side ---------------------------------------------------------
	m, lok := mission.load(path)
	check(lok, "commandos mission.load, with its map")
	if !lok {
		fmt.printfln("\n%d failed", fails)
		os.exit(1)
	}
	defer mission.destroy(&m)
	b := mission.bounds(&m)
	check(b.width == f32(gm.w) * gm.cell && b.depth == f32(gm.h) * gm.cell, "bounds from the map %v", b)
	check(len(m.guards) == 1 && m.extraction.radius == 2, "gameplay from the base")

	blocked :: proc(m: ^mission.Mission, p: [2]f32) -> bool {
		hit, _ := mission.step_collides(m, {p.x, p.y}, mission.MAP_BODY_RADIUS, 0)
		return hit
	}
	inside := mp(&gm, {40, 40})
	check(blocked(&m, inside), "the captured building blocks at %v", inside)
	check(blocked(&m, car), "the car blocks at its centre %v", car)
	nose := mp(&gm, car_local + [2]f32{math.cos(car_yaw), -math.sin(car_yaw)} * 1.8)
	check(blocked(&m, nose), "and at its turned nose %v", nose)
	// north of it: south, the 1.2 m low wall (x 20..21, z 42..58) blocks, as it should
	beside := mp(&gm, car_local + {0, -3})
	check(!blocked(&m, beside), "the street beside it is open %v", beside)
	low := mp(&gm, {20.5, 45})
	check(blocked(&m, low), "the low wall blocks walking %v", low)
	check(!blocked(&m, spawn), "the spawn is open")

	// A*: spawn -> extraction must go round the building, not through it
	p := nav.find_path(&m, {spawn.x, spawn.y}, {exit.x, exit.y})
	defer nav.path_destroy(&p)
	check(p.found, "A* finds a way from the spawn to the extraction (%d points)", len(p.points))
	lo, hi := mp(&gm, {30.5, 30.5}), mp(&gm, {49.5, 49.5})
	through := false
	length: f32
	for q, i in p.points {
		if q.x > lo.x && q.x < hi.x && q.y > lo.y && q.y < hi.y do through = true
		if i > 0 do length += math.hypot(q.x - p.points[i - 1].x, q.y - p.points[i - 1].y)
	}
	check(!through, "the path does not cross the building")
	check(length > (exit.x - spawn.x) + 1, "it detours: %.1f m against %.1f m straight", length, exit.x - spawn.x)
	_ = geom.Point{}

	gameplay_map(ter, g, at)
	railway(ter, g)
	guards(ter, g)

	fmt.printfln("\n%d failed", fails)
	if fails > 0 do os.exit(1)
}

// The gameplay map (docs/map_spec.md) through the game: sandtable builds the
// map from the same capture, applies a walkable roof and a ladder, writes the
// map and a mission in map metres; commandos loads both and plays the slice:
// a guard sees over the low wall but not someone crouching behind it, and
// the player climbs the ladder onto the roof.
gameplay_map :: proc(ter: terrain.Terrain, g: scene.Game, at: [2]f32) {
	fmt.println("\n-- gameplay map")
	ter := ter
	params := mapgen.default_params()
	m, stats := mapgen.build({terrain = &ter, world_scale = S, origin = g.origin, size = g.size, params = params})
	defer gamemap.destroy(&m)
	fmt.printfln("mapgen: %v", stats)
	check(abs(stats.yaw) < 1, "an axis-aligned town gives yaw 0: %.1f", stats.yaw)
	check(stats.buildings == 1, "the building")
	check(stats.low == 1, "the low wall, from object cells")

	// the ladder against the building's west wall as the map has it (its
	// footprint, not the capture's exact edge): foot a cell outside, top a
	// cell inside
	building := ""
	west := max(f32)
	for f in m.features {
		if f.kind != .Building do continue
		building = f.id
		for ring in f.footprint do for q in ring do west = min(west, q.x)
	}
	mid := mp(&m, {29.5, 40.5}).y
	foot, top := [2]f32{west - m.cell * 0.5, mid}, [2]f32{west + m.cell * 0.5, mid}
	problems := gamemap.apply_edits(&m, []gamemap.Edit{
		{id = "e1", kind = .Building, target = building, walkable_roof = true},
		{id = "e2", kind = .Link, link = .Ladder, a = {foot.x, foot.y, 0}, b = {top.x, top.y, 10}},
	}, context.temp_allocator)
	for p in problems do check(false, "edit %s: %s", p.edit, p.message)

	map_path := "commandos_check.map.json"
	check(gamemap.save(m, map_path) == .None, "written %s", map_path)
	defer os.remove(map_path)
	defer os.remove(gamemap.bin_path(map_path, context.temp_allocator))

	spawn := [2]f32{west - 5, mid}
	post := mp(&m, {6.5, 50.5})
	base_text := fmt.tprintf(`{{"id": "slice", "playerSpawn": {{"x": %v, "y": %v}},
	  "guards": [{{"id": "g", "speed": 0, "patrol": [{{"x": %v, "y": %v}}]}}]}}`, spawn.x, spawn.y, post.x, post.y)
	base, _ := scene.parse_mission(transmute([]byte)base_text)
	text, _ := scene.export_mission(scene.Export_Input{
		game = g, world_scale = S, ground = ter.lo, base = base,
		id = "slice", source_level = "town.json", terrain_path = "town.spz",
		map_path = map_path, map_frame = m.frame, game_map = &m,
	})
	path := "commandos_check.slice.mission.json"
	defer os.remove(path)
	check(os.write_entire_file(path, transmute([]byte)text) == nil, "written %s", path)

	lvl, ok := mission.load(path)
	check(ok, "commandos mission.load with its map")
	if !ok do return
	b := mission.bounds(&lvl)
	check(b.width == f32(m.w) * m.cell, "bounds from the map: %v", b)

	DT :: f32(1.0 / 60)
	run :: proc(w: ^game.World, input: game.Input, seconds: f32) {
		for _ in 0 ..< int(seconds / DT) do game.update(w, input, DT)
	}

	// the guard looks east at the low wall; the player stands, then crouches, behind it
	look :: proc(lvl: mission.Mission, player: [2]f32, crouch: bool) -> bool {
		l := lvl
		l.player_spawn = {player.x, player.y}
		w := game.world_init(l)
		defer actorless_destroy(&w)
		w.guards[0].facing = {1, 0}
		run(&w, {sneak = crouch}, 0.1)
		return w.guards[0].player_visible
	}
	behind := mp(&m, {22.5, 50.5})
	check(look(lvl, behind, false), "the guard sees a man standing behind the 1.2 m wall")
	check(!look(lvl, behind, true), "not one crouching behind it")

	w := game.world_init(lvl)
	defer game.world_destroy(&w)
	run(&w, {move = {1, 0}}, 1)
	update_interact(&w)
	check(w.player.climb.active, "at the wall, E takes the ladder")
	run(&w, {}, 5)
	check(abs(w.player.h - 10) < 0.2, "the player is on the roof: %.2f m", w.player.h)
	before := w.player.position
	run(&w, {move = {1, 0}}, 1)
	check(w.player.position.x > before.x + 3 && abs(w.player.h - 10) < 0.2, "and walks across it")
}

// A railway drawn in the editor, through the export into the game: on a map
// that is turned, a train runs round a ring, halts at its stop and goes on.
railway :: proc(ter: terrain.Terrain, g: scene.Game) {
	fmt.println("\n-- railway")
	ter := ter
	params := mapgen.default_params()
	params.yaw = 25
	m, _ := mapgen.build({terrain = &ter, world_scale = S, origin = g.origin, size = g.size, params = params})
	defer gamemap.destroy(&m)
	for p in gamemap.apply_edits(&m, nil, context.temp_allocator) do check(false, "stamp: %s", p.message)
	map_path := "commandos_check.rail.map.json"
	check(gamemap.save(m, map_path) == .None, "written %s", map_path)
	defer os.remove(map_path)
	defer os.remove(gamemap.bin_path(map_path, context.temp_allocator))

	world :: proc(x, z: f32) -> [2]f32 {return (CORNER + [2]f32{x, z}) * S}
	e: tracks.Editor
	defer tracks.destroy_editor(&e)
	ground := tracks.Ground{ter, true, 0, S}
	v, err := rail.vehicle_load("../commandos/testmap/vehicle.gltf")
	defer rail.vehicle_destroy(&v)
	check(err == "", "commandos' test vehicle %s", err)
	e.vehicles[tracks.add_vehicle(&e, "wagon", "../commandos/testmap/vehicle.gltf")] = &v
	// round the building, off the capture on two sides
	tracks.begin_draw(&e)
	for p in ([][2]f32{{10, 10}, {70, 10}, {70, 70}, {10, 70}}) do tracks.click(&e, world(p.x, p.y), {}, S)
	tracks.click(&e, world(10, 10), {.Point, 0, 0}, S)
	tracks.rebuild(&e, ground)
	put :: proc(e: ^tracks.Editor, p: [2]f32, ground: tracks.Ground) {
		tracks.follow(e, p, S)
		tracks.click(e, p, {}, S)
		tracks.rebuild(e, ground)
	}
	check(tracks.begin_train(&e), "a train")
	put(&e, world(40, 10), ground)
	tracks.add_car(&e, 0, "wagon", S)
	check(tracks.begin_stop(&e), "and a stop")
	put(&e, world(10, 40), ground)
	check(tracks.problem(&e, 0, S) == "", "the editor finds nothing wrong %s", tracks.problem(&e, 0, S))

	text, _ := scene.export_mission(scene.Export_Input{
		game = g, world_scale = S, ground = ter.lo,
		id = "rail", source_level = "town.json", terrain_path = "town.spz",
		map_path = map_path, map_frame = m.frame, game_map = &m, railway = e.way,
	})
	path := "commandos_check.rail.mission.json"
	defer os.remove(path)
	check(os.write_entire_file(path, transmute([]byte)text) == nil, "written %s", path)
	lvl, ok := mission.load(path)
	check(ok, "commandos mission.load, with a railway")
	if !ok do return
	check(len(lvl.railway.tracks) == 1 && abs(lvl.railway.tracks[0].length - e.lines[0].length) < 0.1,
		"the same curve: %.2f m, in the editor %.2f m", lvl.railway.tracks[0].length, e.lines[0].length)

	w := game.world_init(lvl)
	defer game.world_destroy(&w)
	w.player.position = {1, 1}
	front :: proc(w: ^game.World) -> [2]f32 {
		t := &w.trains[0].train
		return rail.track_at(t.track, t.front).xy
	}
	near :: proc(a, b: [2]f32) -> bool {return math.hypot(a.x - b.x, a.y - b.y) < 0.3}
	start := mp(&m, e.way.trains[0].at / S - CORNER)
	halt := mp(&m, e.way.trains[0].stops[0].at / S - CORNER)
	check(near(front(&w), start), "the train stands at %v, put at %v", front(&w), start)
	check(math.hypot(start.x - halt.x, start.y - halt.y) > 30, "its stop is elsewhere")
	// here and in the editor's own run
	e.running = true
	for _ in 0 ..< 60 * 40 {
		game.update(&w, {}, 1.0 / 60)
		tracks.run(&e, 1.0 / 60)
		if w.trains[0].waiting do break
	}
	check(w.trains[0].waiting && near(front(&w), halt), "it halts at %v, asked at %v", front(&w), halt)
	check(e.runs[0].waiting, "in the editor at the same moment")
	for _ in 0 ..< 60 * 25 do game.update(&w, {}, 1.0 / 60)
	check(!near(front(&w), halt), "and goes on")
	check(w.outcome == .PLAYING, "nobody was run over")
}

// A mission put together in the editor, through the export into the game, on a
// map that is turned: everybody stands where he was put and looks where he was
// turned to, and the guard walks the way the editor drew.
guards :: proc(ter: terrain.Terrain, g: scene.Game) {
	fmt.println("\n-- gameplay")
	ter := ter
	params := mapgen.default_params()
	params.yaw = 25
	m, _ := mapgen.build({terrain = &ter, world_scale = S, origin = g.origin, size = g.size, params = params})
	defer gamemap.destroy(&m)
	for p in gamemap.apply_edits(&m, nil, context.temp_allocator) do check(false, "stamp: %s", p.message)
	map_path := "commandos_check.play.map.json"
	check(gamemap.save(m, map_path) == .None, "written %s", map_path)
	defer os.remove(map_path)
	defer os.remove(gamemap.bin_path(map_path, context.temp_allocator))

	e: gameplay.Editor
	defer gameplay.destroy_editor(&e)
	click :: proc(e: ^gameplay.Editor, x, z: f32) {gameplay.click(e, {at = (CORNER + [2]f32{x, z}) * S}, {})}
	gameplay.begin_put(&e, .Start)
	click(&e, 10, 15)
	gameplay.begin_put(&e, .Objective)
	click(&e, 28, 40)
	gameplay.begin_put(&e, .Exit)
	click(&e, 40, 55)
	gameplay.begin_draw(&e) // round the house
	click(&e, 25, 25)
	click(&e, 55, 25)
	gameplay.cancel(&e)
	gameplay.cancel(&e)
	gameplay.begin_draw(&e) // a post, looking along world +z
	click(&e, 15, 30)
	gameplay.cancel(&e)
	gameplay.turn(&e, 90)
	c := gameplay.check(e.g, &m)
	defer gameplay.check_destroy(&c)
	for n in c.notes do check(!n.bad, "the editor: %s", n.text)
	check(len(c.ways) == 2, "it finds the guard's way there and back")

	text, _ := scene.export_mission(scene.Export_Input{
		game = g, world_scale = S, ground = ter.lo,
		id = "play", source_level = "town.json", terrain_path = "town.spz",
		map_path = map_path, map_frame = m.frame, game_map = &m, gameplay = e.g,
	})
	path := "commandos_check.play.mission.json"
	defer os.remove(path)
	check(os.write_entire_file(path, transmute([]byte)text) == nil, "written %s", path)
	lvl, ok := mission.load(path)
	check(ok, "commandos mission.load, with it")
	if !ok do return
	w := game.world_init(lvl)
	defer game.world_destroy(&w)
	near :: proc(a: geom.Point, b: [2]f32, within: f32) -> bool {return math.hypot(a.x - b.x, a.y - b.y) < within}
	check(near(w.player.position, mp(&m, {10, 15}), 0.01), "the player starts where he was put %v", w.player.position)
	check(near({lvl.extraction.x, lvl.extraction.y}, mp(&m, {40, 55}), 0.01) && lvl.extraction.radius == gameplay.DEFAULT_RADIUS, "the way out")
	check(len(w.guards) == 2 && near(w.guards[0].position, mp(&m, {25, 25}), 0.01), "the guard %v", w.guards[0].position)
	south := mp(&m, {55, 60}) - mp(&m, {55, 55})
	f := w.guards[1].facing
	check(near(f, south / 5, 0.01), "the post looks along world +z: %v", f)
	arrived, strayed := false, f32(0)
	for _ in 0 ..< 60 * 15 {
		game.update(&w, {}, 1.0 / 60)
		p := w.guards[0].position
		arrived |= near(p, mp(&m, {55, 25}), 1)
		off := max(f32)
		for way in c.ways do for q in way.points do off = min(off, math.hypot(q.x - p.x, q.y - p.y))
		strayed = max(strayed, off)
	}
	check(arrived && strayed < 1, "he walks the way the editor drew: %.2f m off at most", strayed)
	check(w.outcome == .PLAYING, "and nobody is caught at the start")
}

// Local town metres -> map metres.
mp :: proc(m: ^gamemap.Map, local: [2]f32) -> [2]f32 {
	w := (CORNER + local) * S
	return gamemap.world_to_map(m.frame, {w.x, 0, w.y}).xy
}

// A world sharing the mission's map: free its guards only.
actorless_destroy :: proc(w: ^game.World) {
	actors.guards_destroy(w.guards)
	w.guards = nil
}

update_interact :: proc(w: ^game.World) {
	game.update(w, {interact = true}, 1.0 / 60)
}

package scene

// odin test scene: the Commandos export

import "core:encoding/json"
import "core:math"
import "core:strings"
import "core:testing"

import "../mapgen"
import "../terrain"
import "cmd:gamemap"

// A 60 x 60 m square with a 20 x 20 m, 10 m tall building at x, z 30..50,
// s world units per metre, the capture's corner at world (5, -3) m.
CORNER :: [2]f32{5, -3}

town :: proc(t: ^testing.T, s: f32) -> terrain.Terrain {
	pos: [dynamic][3]f32
	op: [dynamic]f32
	defer delete(pos)
	defer delete(op)
	for z := f32(0); z <= 60; z += 0.25 {
		for x := f32(0); x <= 60; x += 0.25 {
			y := f32(0)
			if x >= 30 && x <= 50 && z >= 30 && z <= 50 do y = 10
			append(&pos, [3]f32{CORNER.x + x, y, CORNER.y + z} * s)
			append(&op, 1)
		}
	}
	ter, ok := terrain.build(pos[:], op[:], terrain.default_params(s))
	testing.expect(t, ok, "terrain build failed")
	return ter
}

// The test town as the gameplay map the export writes beside the mission.
town_map :: proc(ter: ^terrain.Terrain, g: Game, s: f32) -> gamemap.Map {
	m, _ := mapgen.build(mapgen.Input{terrain = ter, world_scale = s, origin = g.origin, size = g.size, params = mapgen.default_params()})
	return m
}

// The parts of commandos' mission.Mission (mission/mission.odin) the export
// writes, with the same JSON names.
Game_Point :: struct { x, y: f32 }
Game_Guard :: struct { id: string, speed: f32, pause_duration: f32 `json:"pauseDuration"`, patrol: []Game_Point }
Game_Mission :: struct {
	id:           string,
	map_file:     string `json:"map"`,
	player_spawn: Game_Point `json:"playerSpawn"`,
	extraction:   struct { x, y, radius: f32 },
	objective:    struct { id: string, kind: string `json:"type"`, x, y: f32 },
	guards:       []Game_Guard,
	props:        []struct { id: u64, asset: string, x, y, elevation, yaw: f32 },
}

BASE :: `{
  "id": "krakow_01", "title": "Market square", "version": 3,
  "coordinateSpace": {"width": 10, "height": 10},
  "playerSpawn": {"x": 4, "y": 55},
  "extraction": {"x": 55, "y": 5, "radius": 4},
  "objective": {"id": "documents", "type": "retrieve", "x": 40, "y": 28},
  "buildings": [{"id": "kiosk", "x": 2, "y": 2, "w": 3, "h": 3}],
  "walls": [{"id": "fence", "x": 0, "y": 20, "w": 20, "h": 1, "openings": [{"id": "gate", "y": 8, "h": 3}]}],
  "cover": [{"type": "barrel", "x": 10, "y": 10, "r": 1}],
  "guards": [{"id": "g1", "speed": 3, "pauseDuration": 1, "patrol": [{"x": 10, "y": 50}, {"x": 20, "y": 50}]}],
  "routes": [{"id": "r", "points": [{"x": 1, "y": 1}]}],
  "notes": "designer's own"
}`

@(test)
mission_from_a_level :: proc(t: ^testing.T) {
	s := f32(0.005)
	ter := town(t, s)
	defer terrain.destroy(&ter)
	origin, size := default_region(ter, s)
	g := Game{origin = origin, size = size}

	// a car at game (12, 15), turned 90 degrees, and one outside the region
	car_world := to_world(g, s, {12, 15})
	objects := []Export_Object{
		{id = 1, asset = "../models/car/vw.glb", position = {car_world.x, 0.5 * s, car_world.y}, rotation = {0, math.PI / 2, 0},
		 scale = {1, 1, 1}, up = {0, 1, 0}, size_m = {4, 1.5, 2}},
		{id = 2, asset = "../models/car/vw.glb", position = {origin.x - 50 * s, 0, origin.y}, scale = {1, 1, 1}, size_m = {4, 1.5, 2}},
	}
	base, pok := parse_mission(transmute([]byte)string(BASE), context.temp_allocator)
	testing.expect(t, pok)
	_, bad := parse_mission(transmute([]byte)string(`[1, 2]`), context.temp_allocator)
	testing.expect(t, !bad, "a mission is an object")

	out, stats := export_mission(Export_Input{
		game = g, world_scale = s, ground = 0, objects = objects, base = base,
		id = "krakow", title = "krakow", source_level = "../levels/krakow.json", terrain_path = "../models/krakow.spz",
		map_path = "krakow.map.json",
	}, context.temp_allocator)
	testing.expectf(t, stats.props == 1 && stats.outside == 1, "stats %v", stats)
	testing.expectf(t, len(stats.dropped) == 4, "the base's 2D keys are reported: %v", stats.dropped)

	m: Game_Mission
	uerr := json.unmarshal(transmute([]byte)out, &m, allocator = context.temp_allocator)
	testing.expectf(t, uerr == nil, "the game cannot read it: %v\n%s", uerr, out)

	testing.expect(t, m.id == "krakow_01", "the base's id")
	testing.expect(t, m.map_file == "krakow.map.json", "it names its map")
	testing.expect(t, m.player_spawn == {4, 55} && m.extraction.radius == 4 && m.objective.id == "documents", "gameplay from the base")
	testing.expect(t, len(m.guards) == 1 && len(m.guards[0].patrol) == 2 && m.guards[0].pause_duration == 1)
	for k in DROPPED_KEYS do testing.expectf(t, !strings.contains(out, k), "%s is not written: solids are in the map", k)
	testing.expect(t, len(m.props) == 1 && m.props[0].asset == "../models/car/vw.glb")
	p := m.props[0]
	testing.expectf(t, abs(p.x - 12) < 1e-3 && abs(p.y - 15) < 1e-3 && abs(p.elevation - 0.5) < 1e-3, "prop %v", p)

	// the designer's other keys survive
	v, _ := json.parse(transmute([]byte)out, allocator = context.temp_allocator)
	obj := v.(json.Object)
	testing.expect(t, "routes" in obj && "notes" in obj && "sandtable" in obj)
	testing.expect(t, strings.contains(out, "\"version\": 3,\n"), "the version stays an integer")
	testing.expectf(t, strings.contains(out, `{"id":"g1","patrol":[{"x":10,"y":50},{"x":20,"y":50}],"pauseDuration":1,"speed":3}`), "a guard, one line, as it was\n%s", out)

	// the same input writes the same file
	again, _ := export_mission(Export_Input{
		game = g, world_scale = s, objects = objects, base = base,
		id = "krakow", title = "krakow", source_level = "../levels/krakow.json", terrain_path = "../models/krakow.spz",
		map_path = "krakow.map.json",
	}, context.temp_allocator)
	testing.expect(t, again == out)
}

@(test)
mission_without_a_base :: proc(t: ^testing.T) {
	s := f32(1)
	ter := town(t, s)
	defer terrain.destroy(&ter)
	origin, size := default_region(ter, s)
	g := Game{origin = origin, size = size}
	gm := town_map(&ter, g, s)
	defer gamemap.destroy(&gm)
	out, _ := export_mission(Export_Input{
		game = g, world_scale = s, id = "town", title = "Town",
		map_path = "town.map.json", map_frame = gm.frame, game_map = &gm,
	}, context.temp_allocator)
	m: Game_Mission
	testing.expect(t, json.unmarshal(transmute([]byte)out, &m, allocator = context.temp_allocator) == nil, out)
	testing.expect(t, m.id == "town" && len(m.guards) == 0 && m.extraction.radius == 0)
	// a spawn on open ground of the map, not in the building
	sp := m.player_spawn
	n, ok := gamemap.node_at(&gm, {sp.x, sp.y, 0})
	testing.expectf(t, ok && gamemap.standable(&gm, n, {radius = 0.4}), "spawn %v is not on open ground", sp)
}

@(test)
game_section_round_trips :: proc(t: ^testing.T) {
	l := Level{format = FORMAT, version = VERSION, world_scale = 0.005, max_tilt = 20, next_id = 1}
	l.game = Game{mission = "krakow.mission.json", base = "krakow.mission.base.json", origin = {-0.25, 0.125}, size = {120, 90}}
	text := encode(l)
	defer delete(text)
	back, _, err := decode(transmute([]byte)text)
	defer destroy(&back)
	testing.expect(t, err == .None)
	g, ok := back.game.?
	testing.expectf(t, ok && g.mission == "krakow.mission.json" && g.base == "krakow.mission.base.json" && g.origin == {-0.25, 0.125} && g.size == {120, 90}, "%v", back.game)
	testing.expect(t, !strings.contains(text, "buildingsFromTerrain"), "the 2D flag is gone")

	// a level written before still loads: the old flag is ignored
	old, _ := strings.replace(text, `"size": [120, 90] }`, `"size": [120, 90], "buildingsFromTerrain": true }`, 1, context.temp_allocator)
	testing.expect(t, strings.contains(old, "buildingsFromTerrain"), "the old level has the flag")
	again, _, oerr := decode(transmute([]byte)old)
	defer destroy(&again)
	ag, aok := again.game.?
	testing.expectf(t, oerr == .None && aok && ag.size == {120, 90}, "an old level: %v %v", oerr, again.game)
}

@(test)
mission_points_at_the_map :: proc(t: ^testing.T) {
	g := Game{origin = {0, 0}, size = {50, 50}}
	base, _ := parse_mission(transmute([]byte)string(`{"map": "old.map.json", "guards": []}`), context.temp_allocator)
	out, _ := export_mission(Export_Input{game = g, world_scale = 1, base = base, terrain_path = "t.spz", map_path = "krakow.map.json"}, context.temp_allocator)
	testing.expect(t, strings.contains(out, "\"terrain\": \"t.spz\",\n  \"map\": \"krakow.map.json\""), out)
	testing.expect_value(t, strings.count(out, "\"map\""), 1) // the base's is replaced, not repeated
}

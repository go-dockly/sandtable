package scene

// The level's "gameplay" section: the start, the objective, the way out and
// the guards, put there in the editor (gameplay/):
//
//   "gameplay": {
//     "spawn": [0.1, 0.2],
//     "objective": { "id": "documents", "type": "retrieve", "at": [0.3, 0.2] },
//     "extraction": { "at": [0.4, 0.4], "radius": 4 },
//     "guards": [
//       { "id": "guard_1", "speed": 3, "pause": 1, "facing": 90, "patrol": [[0.2, 0.1], [0.2, 0.3]] },
//       { "id": "guard_2", "speed": 3, "pause": 1, "height": 6, "facing": 0, "patrol": [[0.3, 0.3]] }
//     ]
//   }
//
// Places: world x, z, as the objects' positions. facing: degrees from world
// +x towards +z. height: of the floor, map metres, left out on the ground.
// What a level has of these replaces that of mission.base.json in the export;
// what it does not have, the base's stays.

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:strings"

import "../gameplay"
import "cmd:gamemap"
import "cmd:mission"

encode_gameplay :: proc(b: ^strings.Builder, g: gameplay.Gameplay) {
	lines := make([dynamic]string, context.temp_allocator)
	if p, has := g.spawn.?; has do append(&lines, fmt.tprintf("    \"spawn\": %s", pair(p)))
	if o, has := g.objective.?; has {
		append(&lines, fmt.tprintf("    \"objective\": {{ \"id\": %s, \"type\": %s, \"at\": %s }}", quote(o.id), quote(o.kind), pair(o.at)))
	}
	if x, has := g.extraction.?; has {
		append(&lines, fmt.tprintf("    \"extraction\": {{ \"at\": %s, \"radius\": %s }}", pair(x.at), num(x.radius)))
	}
	if len(g.guards) > 0 {
		guards := make([]string, len(g.guards), context.temp_allocator)
		for it, i in g.guards {
			height := fmt.tprintf(" \"height\": %s,", num(it.height)) if it.height != 0 else ""
			guards[i] = fmt.tprintf("      {{ \"id\": %s, \"speed\": %s, \"pause\": %s,%s \"facing\": %s, \"patrol\": %s }}",
				quote(it.id), num(it.speed), num(it.pause), height, num(it.facing), pairs(it.patrol[:]))
		}
		append(&lines, fmt.tprintf("    \"guards\": [\n%s\n    ]", strings.join(guards, ",\n", context.temp_allocator)))
	}
	fmt.sbprintf(b, "  \"gameplay\": {{\n%s\n  }},\n", strings.join(lines[:], ",\n", context.temp_allocator))
}

// Repairs after reading: a guard whose id is missing or taken gets a fresh
// one, one that stands nowhere goes, and what has to be above 0 is.
check_gameplay :: proc(g: ^gameplay.Gameplay, warn: ^[dynamic]string, allocator := context.allocator) {
	#reverse for &it, i in g.guards do if len(it.patrol) == 0 {
		append(warn, fmt.tprintf("guard %q stands nowhere: left out", it.id))
		delete(it.id, allocator)
		delete(it.patrol)
		ordered_remove(&g.guards, i)
	}
	for &it, i in g.guards {
		taken := it.id == ""
		for other in g.guards[:i] do taken ||= other.id == it.id
		if taken {
			fresh := gameplay.fresh_guard_id(g^)
			append(warn, fmt.tprintf("guard %q: id taken or missing, now %s", it.id, fresh))
			delete(it.id, allocator)
			it.id = strings.clone(fresh, allocator)
		}
		if it.speed <= 0 do it.speed = gameplay.DEFAULT_SPEED
		it.pause = max(it.pause, 0)
	}
	if x, has := &g.extraction.?; has && x.radius <= 0 do x.radius = gameplay.DEFAULT_RADIUS
}

// The mission's keys of what the level has, each with its JSON, in map metres.
@(private)
mission_gameplay :: proc(p: gameplay.Gameplay, g: Game, ws: f32, frame: Maybe(gamemap.Frame)) -> (out: map[string]Json_Text) {
	out.allocator = context.temp_allocator
	xy :: proc(g: Game, ws: f32, frame: Maybe(gamemap.Frame), p: [2]f32) -> string {
		q := export_to_game(g, ws, frame, p)
		return fmt.tprintf("\"x\": %s, \"y\": %s", num(mm(q.x)), num(mm(q.y)))
	}
	if s, has := p.spawn.?; has do out["playerSpawn"] = Json_Text{one = fmt.tprintf("{{%s}}", xy(g, ws, frame, s))}
	if o, has := p.objective.?; has {
		out["objective"] = Json_Text{one = fmt.tprintf("{{\"id\": %s, \"type\": %s, %s}}", quote(o.id), quote(o.kind), xy(g, ws, frame, o.at))}
	}
	if x, has := p.extraction.?; has {
		out["extraction"] = Json_Text{one = fmt.tprintf("{{%s, \"radius\": %s}}", xy(g, ws, frame, x.at), num(x.radius))}
	}
	if len(p.guards) == 0 do return
	yaw := f32(0)
	if f, has := frame.?; has do yaw = f.yaw
	guards := make([]string, len(p.guards), context.temp_allocator)
	for it, i in p.guards {
		points := make([]string, len(it.patrol), context.temp_allocator)
		for q, k in it.patrol do points[k] = fmt.tprintf("{{%s}}", xy(g, ws, frame, q))
		height := fmt.tprintf(" \"height\": %s,", num(cm(it.height))) if it.height != 0 else ""
		guards[i] = fmt.tprintf("{{\"id\": %s, \"speed\": %s, \"pauseDuration\": %s,%s \"facing\": %s, \"patrol\": [%s]}}",
			quote(it.id), num(it.speed), num(it.pause), height, num(degrees(it.facing - yaw)), strings.join(points, ", ", context.temp_allocator))
	}
	out["guards"] = Json_Text{list = guards}
	return
}

// One value, or a list with a line each.
@(private)
Json_Text :: struct {
	one:  string,
	list: []string,
}

// 0 up to 360, whole tenths.
@(private)
degrees :: proc(d: f32) -> f32 {
	r := math.mod(math.round(d * 10) / 10, 360)
	return r + 360 if r < 0 else r
}

// What a mission written by hand (mission.base.json) has of it, to go on with
// in the editor: read as the game reads it, its map metres back on the
// capture. Allocated.
import_gameplay :: proc(data: []byte, g: Game, ws: f32, frame: Maybe(gamemap.Frame), allocator := context.allocator) -> (out: gameplay.Gameplay, ok: bool) {
	m: mission.Mission
	if json.unmarshal(data, &m, allocator = context.temp_allocator) != nil do return {}, false
	context.allocator = allocator
	if m.player_spawn != {} do out.spawn = export_to_world(g, ws, frame, {m.player_spawn.x, m.player_spawn.y})
	if o := m.objective; o.id != "" {
		out.objective = gameplay.Objective{strings.clone(o.id), strings.clone(o.kind), export_to_world(g, ws, frame, {o.x, o.y})}
	}
	if x := m.extraction; x.radius > 0 do out.extraction = gameplay.Extraction{export_to_world(g, ws, frame, {x.x, x.y}), x.radius}
	yaw := f32(0)
	if f, has := frame.?; has do yaw = f.yaw
	for it in m.guards {
		if len(it.patrol) == 0 do continue
		n := gameplay.Guard{id = strings.clone(it.id), speed = it.speed, pause = it.pause_duration, height = it.height, facing = degrees(it.facing + yaw)}
		for p in it.patrol do append(&n.patrol, export_to_world(g, ws, frame, {p.x, p.y}))
		append(&out.guards, n)
	}
	warn := make([dynamic]string, context.temp_allocator)
	check_gameplay(&out, &warn, allocator)
	return out, true
}

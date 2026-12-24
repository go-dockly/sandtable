package scene

// The level's "railway" section: tracks and the trains on them, drawn in the
// editor (tracks/):
//
//   "railway": {
//     "vehicles": [
//       { "id": "locomotive", "path": "../../../models/train/locomotive.glb", "mass": 90 }
//     ],
//     "tracks": [
//       { "id": "track_1", "closed": false, "points": [[0.1, 0.2], [0.4, 0.25]] }
//     ],
//     "trains": [
//       { "id": "train_1", "track": "track_1", "at": [0.2, 0.21], "speed": 8,
//         "cars": [{ "vehicle": "locomotive" }, { "vehicle": "wagon", "turned": true }],
//         "stops": [{ "at": [0.3, 0.23], "wait": 20 }] }
//     ]
//   }
//
// Points, "at": world x, z, as the objects' positions. path: relative to the
// level. mass: tonnes, the game's default if left out. A vehicle, a track, a
// train is a line each.

import "core:fmt"
import "core:strings"

import "../tracks"
import "cmd:gamemap"

RAILWAY_KEYS :: [3]string{"vehicles", "tracks", "trains"}

encode_railway :: proc(b: ^strings.Builder, r: tracks.Railway) {
	strings.write_string(b, "  \"railway\": {\n")
	lines := make([dynamic]string, context.temp_allocator)
	list :: proc(b: ^strings.Builder, name: string, lines: []string, last := false) {
		fmt.sbprintf(b, "    %s: [", quote(name))
		for l, i in lines do fmt.sbprintf(b, "%s\n      %s", "," if i > 0 else "", l)
		fmt.sbprintf(b, "%s]%s\n", "\n    " if len(lines) > 0 else "", "" if last else ",")
	}
	for v in r.vehicles {
		mass := fmt.tprintf(", \"mass\": %s", num(v.mass)) if v.mass > 0 else ""
		append(&lines, fmt.tprintf("{{ \"id\": %s, \"path\": %s%s }}", quote(v.id), quote(v.path), mass))
	}
	list(b, "vehicles", lines[:])
	clear(&lines)
	for t in r.tracks {
		if len(t.points) < 2 do continue // still being drawn
		append(&lines, fmt.tprintf("{{ \"id\": %s, \"closed\": %v, \"points\": %s }}", quote(t.id), t.closed, pairs(t.points[:])))
	}
	list(b, "tracks", lines[:])
	clear(&lines)
	for t in r.trains {
		stops := make([dynamic]string, context.temp_allocator)
		for s in t.stops do append(&stops, fmt.tprintf("{{ \"at\": %s, \"wait\": %s }}", pair(s.at), num(s.wait)))
		append(&lines, fmt.tprintf("{{ \"id\": %s, \"track\": %s, \"at\": %s, \"speed\": %s, \"cars\": %s, \"stops\": [%s] }}",
			quote(t.id), quote(t.track), pair(t.at), num(t.speed), cars_text(t), strings.join(stops[:], ", ", context.temp_allocator)))
	}
	list(b, "trains", lines[:], last = true)
	strings.write_string(b, "  },\n")
}

// The same for the level and the mission.
@(private)
cars_text :: proc(t: tracks.Train) -> string {
	cars := make([dynamic]string, context.temp_allocator)
	for c in t.cars do append(&cars, fmt.tprintf("{{ \"vehicle\": %s%s }}", quote(c.vehicle), ", \"turned\": true" if c.turned else ""))
	return fmt.tprintf("[%s]", strings.join(cars[:], ", ", context.temp_allocator))
}

@(private)
pair :: proc(p: [2]f32) -> string {
	return fmt.tprintf("[%s, %s]", num(p.x), num(p.y))
}

@(private)
pairs :: proc(points: [][2]f32) -> string {
	out := make([]string, len(points), context.temp_allocator)
	for p, i in points do out[i] = pair(p)
	return fmt.tprintf("[%s]", strings.join(out, ", ", context.temp_allocator))
}

// Repairs after reading: an id that is missing or taken gets a fresh one, a
// ring of fewer than 3 points is opened. What refers to nothing is kept and
// reported: the editor says why such a train does not run.
check_railway :: proc(r: ^tracks.Railway, warn: ^[dynamic]string, allocator := context.allocator) {
	taken :: proc(list: []$T, i: int) -> bool {
		for e in list[:i] do if e.id == list[i].id do return true
		return list[i].id == ""
	}
	rename :: proc(id: ^string, fresh, what: string, warn: ^[dynamic]string, allocator := context.allocator) {
		append(warn, fmt.tprintf("%s %q: id taken or missing, now %s", what, id^, fresh))
		delete(id^, allocator)
		id^ = strings.clone(fresh, allocator)
	}
	for &v, i in r.vehicles do if taken(r.vehicles[:], i) {
		n := 2
		for tracks.vehicle_index(r^, fmt.tprintf("vehicle_%d", n)) >= 0 do n += 1
		rename(&v.id, fmt.tprintf("vehicle_%d", n), "vehicle", warn, allocator)
	}
	for &t, i in r.tracks {
		if taken(r.tracks[:], i) do rename(&t.id, tracks.fresh_track_id(r^), "track", warn, allocator)
		if t.closed && len(t.points) < 3 {
			t.closed = false
			append(warn, fmt.tprintf("track %q: a ring takes 3 points, opened", t.id))
		}
	}
	for &t, i in r.trains {
		if taken(r.trains[:], i) do rename(&t.id, tracks.fresh_train_id(r^), "train", warn, allocator)
		if tracks.track_index(r^, t.track) < 0 do append(warn, fmt.tprintf("train %q: no track %q", t.id, t.track))
		for c in t.cars do if tracks.vehicle_index(r^, c.vehicle) < 0 do append(warn, fmt.tprintf("train %q: no vehicle %q", t.id, c.vehicle))
	}
}

// The mission's vehicles, tracks and trains (commandos' mission/trains.odin),
// a line each, in map metres. No heights: the game lays the rails on its map.
@(private)
mission_railway :: proc(r: tracks.Railway, g: Game, ws: f32, frame: Maybe(gamemap.Frame)) -> (lists: [3][]string) {
	xy :: proc(g: Game, ws: f32, frame: Maybe(gamemap.Frame), p: [2]f32) -> string {
		q := export_to_game(g, ws, frame, p)
		return fmt.tprintf("\"x\": %s, \"y\": %s", num(mm(q.x)), num(mm(q.y)))
	}
	vehicles, lines, trains := make([dynamic]string), make([dynamic]string), make([dynamic]string)
	for v in r.vehicles {
		mass := fmt.tprintf(", \"mass\": %s", num(v.mass)) if v.mass > 0 else ""
		append(&vehicles, fmt.tprintf("{{\"id\": %s, \"model\": %s%s}}", quote(v.id), quote(v.path), mass))
	}
	for t in r.tracks {
		if len(t.points) < 2 do continue
		points := make([]string, len(t.points))
		for p, i in t.points do points[i] = fmt.tprintf("{{%s}}", xy(g, ws, frame, p))
		append(&lines, fmt.tprintf("{{\"id\": %s, \"closed\": %v, \"points\": [%s]}}", quote(t.id), t.closed, strings.join(points, ", ")))
	}
	for t in r.trains {
		stops := make([]string, len(t.stops))
		for s, i in t.stops do stops[i] = fmt.tprintf("{{%s, \"wait\": %s}}", xy(g, ws, frame, s.at), num(s.wait))
		append(&trains, fmt.tprintf("{{\"id\": %s, \"track\": %s, %s, \"speed\": %s, \"cars\": %s, \"stops\": [%s]}}",
			quote(t.id), quote(t.track), xy(g, ws, frame, t.at), num(t.speed), cars_text(t), strings.join(stops, ", ")))
	}
	return {vehicles[:], lines[:], trains[:]}
}

package main

// Block 3 glue: the level file (scene/scene.odin) on the window's side.
//
//   sandtable levels/krakow/level.json      reopen a level: capture, models,
//                                           objects, world scale and view
//   sandtable krakow.spz --level my.json    start from a capture, save to my.json
//                                           (loaded instead if it exists)
//   sandtable krakow.spz                    saves to levels/krakow/level.json
//
// A level's folder: see scene.default_level_path.
//
//   ctrl+S (cmd+S)   save
//   ctrl+R (cmd+R)   reload from disk, dropping unsaved changes
//   ctrl+E (cmd+E)   export the Commandos mission (scene/game.odin), the map
//                    and the terrain into the level's build/. The same mission
//                    is played here with 3 (playing.odin)
//   drop a .json     open that level
//
// Never loses work by accident: a level that exists but was not opened is
// only overwritten on a second ctrl+S, unsaved changes are only dropped on a
// second ctrl+R, and closing the window with unsaved changes writes them to
// <level>.autosave.json, next to the level.

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:time"

import "../gameplay"
import "../mapgen"
import "../terrain"
import "../scene"
import "../tracks"

Level_State :: struct {
	path:      string, // where ctrl+S writes; owned
	saved:     string, // the level as last loaded / saved, without the view; owned. "" none
	ours:      bool,   // path was opened or written here (or does not exist): ctrl+S may write it
	id, title: string, // owned
	game:      Maybe(scene.Game), // the Commandos export; its strings owned
	map_section: Maybe(scene.Map_Section), // the gameplay map: cell, yaw, edits; owned
	pixel:     Maybe(scene.Pixel), // the game camera's art size and zoom band; nil: from framing
	confirm:   enum { None, Overwrite, Discard }, // waiting for the second press (CONFIRM_S)
	confirm_at: time.Time,
	opened:    int,    // counts up with every level opened or begun
	baseline:  bool, // just loaded: take `saved` after the objects have settled
	message:   [256]u8,
	msg_len:   int,
	msg_at:    time.Time,
	msg_bad:   bool,
}

level_destroy :: proc(lv: ^Level_State) {
	delete(lv.path)
	delete(lv.saved)
	delete(lv.id)
	delete(lv.title)
	level_set_game(lv, nil)
	level_set_map(lv, nil)
	lv^ = {}
}

// Replaces the game section (a copy is kept). Copied before the old one is
// freed: g may be the old one, as on an export.
level_set_game :: proc(lv: ^Level_State, g: Maybe(scene.Game)) {
	old := lv.game
	lv.game = nil
	if n, ok := g.?; ok {
		n.mission = strings.clone(n.mission)
		n.base = strings.clone(n.base)
		lv.game = n
	}
	if o, ok := old.?; ok {
		delete(o.mission)
		delete(o.base)
	}
}

level_say :: proc(lv: ^Level_State, bad: bool, format: string, args: ..any) {
	s := fmt.bprintf(lv.message[:], format, ..args)
	lv.msg_len = len(s)
	lv.msg_at = time.now()
	lv.msg_bad = bad
	if bad {
		fmt.eprintln(s)
	} else {
		fmt.println(s)
	}
}

// Sets where the level is saved; ours: whether it may be written without
// asking. A level that is there but was not opened is pointed out.
level_set_path :: proc(lv: ^Level_State, path: string) {
	delete(lv.path)
	lv.path = strings.clone(path)
	lv.ours = !os.exists(path)
	lv.confirm = .None
	if !lv.ours {
		level_say(lv, true, "%s exists but is not open: drop it on the window to open it (ctrl+S asks before overwriting)", path)
	}
	if len(lv.id) == 0 {
		lv.id = strings.clone(scene.level_id(path))
		lv.title = strings.clone(lv.id)
	}
}

// Reads and checks a level file; prints what it fixed. false: not usable (the
// reason is printed), and nothing should be written over it.
level_read :: proc(path: string) -> (l: scene.Level, ok: bool) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintf("level %s: cannot read it (%v)\n", path, err)
		return {}, false
	}
	defer delete(data)
	lvl, warnings, derr := scene.decode(data)
	switch derr {
	case .None:
	case .Bad_Json:
		fmt.eprintf("level %s: not valid JSON\n", path)
		return {}, false
	case .Not_A_Level:
		fmt.eprintf("level %s: not a sandtable level (no \"format\": %q)\n", path, scene.FORMAT)
		return {}, false
	case .Newer_Version:
		fmt.eprintf("level %s: written by a newer sandtable (version > %d)\n", path, scene.VERSION)
		return {}, false
	}
	for w in warnings do fmt.eprintf("level %s: %s\n", path, w)
	return lvl, true
}

// The level as it would be written now. view nil: for comparing (a camera
// move is not an unsaved change). Temp allocator.
level_text :: proc(lv: ^Level_State, p: ^Placement, cloud_path: string, cell_m: f32, view: Maybe(scene.View)) -> string {
	context.allocator = context.temp_allocator
	paths := make([]string, len(p.assets))
	for a, i in p.assets do paths[i] = scene.relative(lv.path, a.path)
	h := scene.Header{
		id           = lv.id,
		title        = lv.title,
		terrain      = scene.relative(lv.path, cloud_path),
		world_scale  = p.world_scale,
		terrain_cell = cell_m,
		max_tilt     = p.max_tilt,
		view         = view,
		game         = lv.game,
		map_section  = lv.map_section,
		pixel        = lv.pixel,
		railway      = rails_relative(p.rails.ed.way, lv.path),
		gameplay     = p.play.ed.g,
	}
	l := scene.build(&p.ed, paths, h)
	return scene.encode(l)
}

CONFIRM_S :: 4 // a second press counts within this many seconds

// true if this is the second press; otherwise arms it.
level_confirmed :: proc(lv: ^Level_State, what: type_of(Level_State{}.confirm)) -> bool {
	if lv.confirm == what && time.duration_seconds(time.since(lv.confirm_at)) < CONFIRM_S {
		lv.confirm = .None
		return true
	}
	lv.confirm = what
	lv.confirm_at = time.now()
	return false
}

level_dirty :: proc(lv: ^Level_State, p: ^Placement, cloud_path: string, cell_m: f32) -> bool {
	now := level_text(lv, p, cloud_path, cell_m, nil)
	if len(lv.saved) == 0 do return len(p.ed.instances) > 0 || !tracks.is_empty(p.rails.ed.way) || !gameplay.is_empty(p.play.ed.g) // nothing on disk yet
	return now != lv.saved
}

iso_view :: proc(iso: Iso) -> scene.View {
	return scene.View{target = iso.target, azimuth = iso.azimuth, view_height = iso.view_height}
}

// Writes the level, via a temporary file and a rename, so a crash mid-write
// leaves the old file whole.
write_level :: proc(path, text: string) -> os.Error {
	dir := scene.level_dir(path)
	if dir != "." && !os.exists(dir) do os.make_directory_all(dir) or_return
	tmp := strings.concatenate({path, ".tmp"}, context.temp_allocator)
	os.write_entire_file(tmp, transmute([]byte)text) or_return
	return os.rename(tmp, path)
}

// ctrl+S.
level_save :: proc(lv: ^Level_State, p: ^Placement, cloud_path: string, cell_m: f32, iso: Iso) {
	if !lv.ours && !level_confirmed(lv, .Overwrite) {
		level_say(lv, true, "%s exists and was not opened here: ctrl+S again to overwrite it", lv.path)
		return
	}
	text := level_text(lv, p, cloud_path, cell_m, iso_view(iso))
	if err := write_level(lv.path, text); err != nil {
		level_say(lv, true, "save %s failed: %v", lv.path, err)
		return
	}
	delete(lv.saved)
	lv.saved = strings.clone(level_text(lv, p, cloud_path, cell_m, nil))
	lv.ours = true
	lv.confirm = .None
	n := len(p.ed.instances)
	level_say(lv, false, "saved %s: %d object%s%s", lv.path, n, "" if n == 1 else "s", level_rest(p))
}

// ", 1 track, 2 trains, start, 3 guards": what a level has beside objects, or
// nothing. Temp allocated.
level_rest :: proc(p: ^Placement) -> string {
	n, m := len(p.rails.ed.way.tracks), len(p.rails.ed.way.trains)
	text := ""
	if n > 0 do text = fmt.tprintf(", %d track%s, %d train%s", n, "" if n == 1 else "s", m, "" if m == 1 else "s")
	if gameplay.is_empty(p.play.ed.g) do return text
	return fmt.tprintf("%s, %s", text, play_text(p.play.ed.g))
}

// Closing with unsaved changes: they go next to the level, not over it.
level_autosave :: proc(lv: ^Level_State, p: ^Placement, cloud_path: string, cell_m: f32, iso: Iso) {
	if len(lv.path) == 0 || !level_dirty(lv, p, cloud_path, cell_m) do return
	path := scene.autosave_path(lv.path, context.temp_allocator)
	// paths inside are relative to the level's folder, which is the same
	text := level_text(lv, p, cloud_path, cell_m, iso_view(iso))
	if err := write_level(path, text); err != nil {
		fmt.eprintf("unsaved changes: writing %s failed: %v\n", path, err)
		return
	}
	fmt.printf("unsaved changes written to %s (open it, or rename it over %s)\n", path, lv.path)
}

// Puts a level into the placement: its models (a model that does not load
// becomes a placeholder that keeps its path, so the objects keep their
// reference and a save loses nothing), objects, ids, world scale and tilt.
// Returns how many models are missing.
placement_apply_level :: proc(d: ^Draw, p: ^Placement, l: scene.Level, level_path: string) -> (missing: int) {
	index := make([]int, len(l.assets), context.temp_allocator)
	for a, i in l.assets {
		path := scene.resolve(level_path, a.path, context.temp_allocator)
		if idx, ok := placement_load_asset(d, p, path); ok {
			index[i] = idx
		} else {
			index[i] = placement_add_placeholder(p, path)
			missing += 1
		}
	}
	scene.apply(l, &p.ed, index)
	way := tracks.clone(l.railway)
	for &v in way.vehicles {
		path := scene.resolve(level_path, v.path)
		delete(v.path)
		v.path = path
	}
	tracks.reset(&p.rails.ed, way)
	missing += rails_load(d, &p.rails)
	gameplay.reset(&p.play.ed, gameplay.clone(l.gameplay))
	p.world_scale = l.world_scale
	p.max_tilt = l.max_tilt * math.RAD_PER_DEG
	p.hover = 0
	p.ed.selected = 0
	// A places more of the first object's model, as it was set up
	if len(p.ed.instances) > 0 {
		p.template = p.ed.instances[0]
		p.template.id = 0
	}
	return
}

// A model that could not be loaded: no mesh, just its path. Drawn and picked as
// nothing, saved as it was.
placement_add_placeholder :: proc(p: ^Placement, path: string) -> int {
	for a, i in p.assets {
		if a.path == path do return i
	}
	append(&p.assets, Model_Asset{path = strings.clone(path), missing = true})
	return len(p.assets) - 1
}


// Opens a level: its capture (if not the one loaded), its terrain (if the
// world scale or cell differ), models, objects and view. Nothing changes if it
// cannot be read or its capture cannot be loaded.
open_level :: proc(
	d: ^Draw, path: string,
	view: ^Splat_View, cloud_path: ^string, free_cam: ^Camera, iso: ^Iso,
	p: ^Placement, wt: ^World_Terrain, lv: ^Level_State,
	keep_cloud := false, // the capture was given on the command line: it wins
) -> (missing: int, ok: bool) {
	l := level_read(path) or_return
	defer scene.destroy(&l)

	cloud := scene.resolve(path, l.terrain, context.temp_allocator)
	new_cloud := !keep_cloud && len(cloud) > 0 && !scene.same_path(cloud, cloud_path^)
	if new_cloud {
		next, e := load_view(d.g, cloud)
		if e != "" {
			level_say(lv, true, "level %s: capture %s: %s", path, cloud, e)
			return 0, false
		}
		release_view(view)
		view^ = next
		delete(cloud_path^)
		cloud_path^ = strings.clone(cloud)
		frame_views(free_cam, iso, view^)
	}
	if new_cloud || wt.cell_m != l.terrain_cell || abs(wt.built_scale / l.world_scale - 1) > 1e-6 || !wt.ok {
		wt.cell_m = l.terrain_cell
		world_terrain_build(d, wt, view^, l.world_scale)
	}

	missing = placement_apply_level(d, p, l, path)
	if v, has := l.view.?; has && v.view_height > 0 {
		iso.target, iso.azimuth = v.target, v.azimuth
		iso.view_height = clamp(v.view_height, iso.min_height, iso.max_height)
	}

	delete(lv.path)
	lv.path = strings.clone(path)
	lv.ours = true
	lv.confirm = .None
	delete(lv.id)
	delete(lv.title)
	lv.id = strings.clone(l.id if len(l.id) > 0 else scene.level_id(path))
	lv.title = strings.clone(l.title if len(l.title) > 0 else lv.id)
	level_set_game(lv, l.game)
	level_set_map(lv, l.map_section)
	lv.pixel = l.pixel
	lv.opened += 1
	lv.baseline = true
	n := len(p.ed.instances)
	level_say(lv, missing > 0, "opened %s: %d object%s%s%s", path, n, "" if n == 1 else "s", level_rest(p),
		fmt.tprintf(", %d model%s missing", missing, "" if missing == 1 else "s") if missing > 0 else "")
	return missing, true
}

// A new capture dropped on the window is a new level: it saves to the
// capture's default level, not over the level that was open.
level_new :: proc(lv: ^Level_State, cloud_path: string) {
	delete(lv.saved)
	delete(lv.id)
	delete(lv.title)
	lv.saved, lv.id, lv.title = {}, {}, {}
	level_set_game(lv, nil)
	level_set_map(lv, nil)
	lv.pixel = nil
	lv.opened += 1
	level_set_path(lv, scene.default_level_path(cloud_path, context.temp_allocator))
}

// ---------------------------------------------------------------------------
// Commandos export
// ---------------------------------------------------------------------------

// The level's game section, or the one the first export will create: the
// mission in the level's build/ (merged into mission.base.json next to the
// level if that exists) and the whole terrain as the region.
level_game :: proc(lv: ^Level_State, p: ^Placement, wt: World_Terrain) -> (g: scene.Game, ok: bool) {
	if have, has := lv.game.?; has do return have, true
	g.mission = scene.build_file("mission.json")
	g.base = "mission.base.json"
	if wt.ok {
		g.origin, g.size = scene.default_region(wt.t, p.world_scale)
		return g, true
	}
	// no terrain: around the objects, 20 m to spare
	if len(p.ed.instances) == 0 do return {}, false
	lo, hi := [2]f32{max(f32), max(f32)}, [2]f32{-max(f32), -max(f32)}
	for inst in p.ed.instances {
		q := inst.transform.position.xz
		lo = {min(lo.x, q.x), min(lo.y, q.y)}
		hi = {max(hi.x, q.x), max(hi.y, q.y)}
	}
	margin := 20 * p.world_scale
	g.origin = lo - margin
	g.size = {math.ceil((hi.x - lo.x + 2 * margin) / p.world_scale), math.ceil((hi.y - lo.y + 2 * margin) / p.world_scale)}
	return g, true
}

// Where the cursor is in game units, for typing spawns and patrols into the
// base mission.
level_cursor_game :: proc(lv: ^Level_State, p: ^Placement, wt: World_Terrain) -> Maybe([2]f32) {
	if !p.cursor_ok do return nil
	g, ok := level_game(lv, p, wt)
	if !ok do return nil
	// with a map (its yaw kept in the level), map metres: what the mission
	// is written in
	if sec, has := lv.map_section.?; has {
		if yaw, has_yaw := sec.yaw.?; has_yaw {
			f := mapgen.frame_for(g.origin, g.size, yaw, p.world_scale, wt.t.lo if wt.ok else 0)
			return scene.export_to_game(g, p.world_scale, f, p.cursor.xz)
		}
	}
	return scene.to_game(g, p.world_scale, p.cursor.xz)
}

// The game routes with gamemap's A* over the map's cells: past this many
// square metres a guard's replanning gets slow. A hint, not a limit.
NAV_CELLS_HINT :: 200 * 200

// A mission put together from the level as it stands.
Level_Mission :: struct {
	path:     string, // where the export writes it; its models' paths count from there
	text:     string,
	map_rel:  string,
	game:     scene.Game,
	stats:    scene.Export_Stats,
	has_base: bool,
	trains:   int,
	left_out: []string, // trains the game would refuse, and why
}

// The mission ctrl+E writes and 3 plays, and with `write` the gameplay map's
// files. The level itself keeps what it has. Temp allocated; problem: why
// there is none.
level_mission :: proc(d: ^Draw, lv: ^Level_State, p: ^Placement, cloud_path: string, wt: ^World_Terrain, wm: ^World_Map, write: bool) -> (out: Level_Mission, problem: string) {
	g, ok := level_game(lv, p, wt^)
	if !ok do return out, "no terrain and no objects, nothing to map"
	out.game = g
	out.path = scene.resolve(lv.path, g.mission, context.temp_allocator)
	base_path := scene.resolve(lv.path, g.base, context.temp_allocator) if len(g.base) > 0 else ""

	base: json.Value
	out.has_base = len(base_path) > 0 && os.exists(base_path)
	if out.has_base {
		data, err := os.read_entire_file(base_path, context.temp_allocator)
		if err != nil do return out, fmt.tprintf("cannot read %s (%v)", base_path, err)
		v, vok := scene.parse_mission(data, context.temp_allocator)
		if !vok do return out, fmt.tprintf("%s is not a JSON object", base_path)
		base = v
	}

	objects := make([dynamic]scene.Export_Object, 0, len(p.ed.instances), context.temp_allocator)
	for inst in p.ed.instances {
		e := scene.Export_Object{
			id       = inst.id,
			position = inst.transform.position,
			rotation = inst.transform.rotation,
			scale    = inst.transform.scale,
			up       = inst.transform.up,
		}
		if a := asset_of(p, inst); a != nil {
			e.asset = scene.relative(out.path, a.path, context.temp_allocator)
			e.size_m = a.size // 0 for a missing model: a prop without a footprint
		}
		append(&objects, e)
	}

	// the gameplay map first, so the mission can point at it: the game plays
	// every mission on one, so without a map there is no mission
	NO_MAP :: "no gameplay map (it is built from the capture's terrain)"
	if write {
		if !world_map_build(d, wm, lv, p, wt^) do return out, NO_MAP
		rel, err := world_map_export(wm, lv, out.path)
		if err != .None do return out, fmt.tprintf("map not written (%v)", err)
		out.map_rel = rel
	} else {
		if !world_map_fresh(d, wm, lv, p, wt^) do return out, NO_MAP
		out.map_rel = scene.relative(out.path, scene.resolve(lv.path, level_map_section(lv).file, context.temp_allocator), context.temp_allocator)
	}

	rails_update(d, p, wt)
	way: tracks.Railway
	way, out.left_out = rails_export(p, out.path)
	out.trains = len(way.trains)
	out.text, out.stats = scene.export_mission(scene.Export_Input{
		game         = g,
		world_scale  = p.world_scale,
		ground       = wt.t.lo if wt.ok else 0,
		objects      = objects[:],
		base         = base,
		id           = lv.id,
		title        = lv.title,
		source_level = scene.relative(out.path, lv.path, context.temp_allocator),
		terrain_path = scene.relative(out.path, cloud_path, context.temp_allocator),
		map_path     = out.map_rel,
		map_frame    = wm.m.frame,
		game_map     = &wm.m,
		pixel        = lv.pixel,
		railway      = way,
		gameplay     = p.play.ed.g,
	}, context.temp_allocator)
	return
}

// ctrl+E: writes the mission, and the gameplay map next to it. The level
// keeps the game section (region and paths) and the map's yaw, so the next
// export maps to the same coordinates; save the level to keep them.
level_export :: proc(d: ^Draw, lv: ^Level_State, p: ^Placement, cloud_path: string, wt: ^World_Terrain, wm: ^World_Map) {
	made, problem := level_mission(d, lv, p, cloud_path, wt, wm, write = true)
	if problem != "" {
		level_say(lv, true, "export: %s: nothing written", problem)
		return
	}
	mission_path, stats, g := made.path, made.stats, made.game
	map_note := fmt.tprintf("map %s: %d buildings, %d trees%s", made.map_rel, wm.stats.buildings, wm.stats.trees,
		fmt.tprintf(", %d edit problems", wm.problems) if wm.problems > 0 else "")
	if err := write_level(mission_path, made.text); err != nil {
		level_say(lv, true, "export %s failed: %v", mission_path, err)
		return
	}
	new_section := lv.game == nil
	level_set_game(lv, g)
	g = lv.game.? // the strings g had are freed

	notes := make([dynamic]string, context.temp_allocator)
	append(&notes, ..made.left_out)
	rails_check(d, p, wt^, wm, lv)
	play_update(d, p, wt^, wm, lv)
	broken := 0
	for n in p.play.check.notes do if n.bad do broken += 1
	if broken > 0 do append(&notes, fmt.tprintf("%d thing%s in the gameplay cannot work, see with 2", broken, "" if broken == 1 else "s"))
	in_the_way := 0
	for ob in p.rails.obstacles do if ob.through do in_the_way += 1
	if in_the_way > 0 do append(&notes, fmt.tprintf("tracks run through %d thing%s, see them with 1", in_the_way, "" if in_the_way == 1 else "s"))
	if !made.has_base && gameplay.is_empty(p.play.ed.g) do append(&notes, "no guards or objective yet: 2")
	if stats.outside > 0 do append(&notes, fmt.tprintf("%d object%s outside the region", stats.outside, "" if stats.outside == 1 else "s"))
	if stats.grid_w * stats.grid_h > NAV_CELLS_HINT do append(&notes, fmt.tprintf("%dx%d m: large for the game's navigation, shrink \"size\" in the level", stats.grid_w, stats.grid_h))
	if len(stats.replaced) > 0 {
		append(&notes, fmt.tprintf("%s: %s ignored, the level has its own", g.base, strings.join(stats.replaced, ", ", context.temp_allocator)))
	}
	if new_section do append(&notes, "region set: ctrl+S keeps it")
	append(&notes, map_note)
	if len(stats.dropped) > 0 {
		append(&notes, fmt.tprintf("%s: %s ignored, the game plays on the map: make them map edits",
			g.base, strings.join(stats.dropped, ", ", context.temp_allocator)))
	}
	// the terrain beside them, for tools/mapgen_check (not in git)
	if wt.ok {
		prefix := scene.resolve(lv.path, scene.build_file("terrain"), context.temp_allocator)
		names, terr := terrain.export(wt.t, prefix, p.world_scale)
		if terr != nil {
			append(&notes, fmt.tprintf("terrain not written: %v", terr))
		} else {
			for n in names do delete(n)
		}
	}
	level_say(lv, false, "exported %s: %d props%s, %dx%d m%s%s",
		mission_path, stats.props, fmt.tprintf(", %d train%s", made.trains, "" if made.trains == 1 else "s") if made.trains > 0 else "", stats.grid_w, stats.grid_h,
		" | " if len(notes) > 0 else "", strings.join(notes[:], " | ", context.temp_allocator))
}

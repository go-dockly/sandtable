package tracks

// Railways: tracks drawn over the capture, the trains on them and where they
// stop. Without a window, so it can be tested
// (`odin test tracks -collection:cmd=../commandos`), like editor/ for the
// objects.
//
//   tracks.odin   what a level holds: vehicles, tracks, trains
//   edit.odin     drawing, moving and deleting them, undo, and the trains
//                 running for a look
//
// How a track curves through its points, how a train stands on it and runs is
// commandos' own code (rail/), so what the editor shows is what the game does.
//
// Places are world x, z (the capture's units), like the objects': they stay
// where they are on the capture when the game region or the map's yaw change.
// The export turns them into map metres (scene/game.odin).

import "core:fmt"
import "core:strings"

// A model that runs on rails. What it has to be: commandos' rail/vehicle.odin.
Vehicle :: struct {
	id:   string,
	path: string,
	mass: f32, // tonnes; 0: the game's default
}

Track :: struct {
	id:     string,
	closed: bool, // a ring: the last point joins the first
	points: [dynamic][2]f32,
}

Car :: struct {
	vehicle: string, // a Vehicle's id
	turned:  bool,
}

Stop :: struct {
	at:   [2]f32, // where the train's front halts
	wait: f32,    // seconds; below 0 it stays
}

Train :: struct {
	id:    string,
	track: string,
	at:    [2]f32, // where its front is at the start
	speed: f32,    // metres a second
	cars:  [dynamic]Car,
	stops: [dynamic]Stop,
}

Railway :: struct {
	vehicles: [dynamic]Vehicle,
	tracks:   [dynamic]Track,
	trains:   [dynamic]Train,
}

is_empty :: proc(r: Railway) -> bool {
	return len(r.vehicles) == 0 && len(r.tracks) == 0 && len(r.trains) == 0
}

clone :: proc(r: Railway, allocator := context.allocator) -> (out: Railway) {
	context.allocator = allocator
	out.vehicles = make([dynamic]Vehicle, 0, len(r.vehicles))
	for v in r.vehicles do append(&out.vehicles, Vehicle{strings.clone(v.id), strings.clone(v.path), v.mass})
	out.tracks = make([dynamic]Track, 0, len(r.tracks))
	for t in r.tracks {
		c := Track{id = strings.clone(t.id), closed = t.closed, points = make([dynamic][2]f32, 0, len(t.points))}
		append(&c.points, ..t.points[:])
		append(&out.tracks, c)
	}
	out.trains = make([dynamic]Train, 0, len(r.trains))
	for t in r.trains {
		c := Train{id = strings.clone(t.id), track = strings.clone(t.track), at = t.at, speed = t.speed}
		c.cars = make([dynamic]Car, 0, len(t.cars))
		for car in t.cars do append(&c.cars, Car{strings.clone(car.vehicle), car.turned})
		c.stops = make([dynamic]Stop, 0, len(t.stops))
		append(&c.stops, ..t.stops[:])
		append(&out.trains, c)
	}
	return
}

destroy :: proc(r: ^Railway, allocator := context.allocator) {
	context.allocator = allocator
	for v in r.vehicles {
		delete(v.id)
		delete(v.path)
	}
	for &t in r.tracks do destroy_track(&t)
	for &t in r.trains do destroy_train(&t)
	delete(r.vehicles)
	delete(r.tracks)
	delete(r.trains)
	r^ = {}
}

@(private)
destroy_track :: proc(t: ^Track) {
	delete(t.id)
	delete(t.points)
}

@(private)
destroy_train :: proc(t: ^Train) {
	delete(t.id)
	delete(t.track)
	for c in t.cars do delete(c.vehicle)
	delete(t.cars)
	delete(t.stops)
}

track_index :: proc(r: Railway, id: string) -> int {
	for t, i in r.tracks do if t.id == id do return i
	return -1
}

train_index :: proc(r: Railway, id: string) -> int {
	for t, i in r.trains do if t.id == id do return i
	return -1
}

vehicle_index :: proc(r: Railway, id: string) -> int {
	for v, i in r.vehicles do if v.id == id do return i
	return -1
}

// "track_1", "track_2" ..: the first that no track has. Temp allocated.
fresh_track_id :: proc(r: Railway) -> string {
	for n := 1; ; n += 1 {
		id := fmt.tprintf("track_%d", n)
		if track_index(r, id) < 0 do return id
	}
}

fresh_train_id :: proc(r: Railway) -> string {
	for n := 1; ; n += 1 {
		id := fmt.tprintf("train_%d", n)
		if train_index(r, id) < 0 do return id
	}
}

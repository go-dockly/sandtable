# From a scan to a mission

The short version:

1. `./sandtable home_baked.ply`, look at the ground (`Tab`), `ctrl+S`.
2. Place objects: drop a `.glb`, click along the street.
3. Look at the gameplay map (`Tab` until *Map*). Put right what it got wrong.
4. Lay tracks: `1`, then `A` and a click a point. Keep them out of the red.
5. `ctrl+E`, `ctrl+S`. Only now read coordinates off the panel and write `mission.base.json`.
6. `ctrl+E` again, then `./commandos ../sandtable/levels/NAME/build/mission.json`.

Steps 2 to 6 go round as often as you like: an export never changes what you made, only `build/`.

Everything below is run from the `sandtable` folder, with the checkouts side by side as in [setup.md](setup.md). On a Mac `cmd` does what `ctrl` does here, except for the world scale: `ctrl+M` and `ctrl+N` there too.

## 1. The capture

A `.ply` or `.spz` of the place. How to film and train one is [osplat's guide](https://github.com/go-dockly/osplat/blob/main/docs/workflow.md); take the file it calls `_baked.ply`, which has the base colours only.

```
./sandtable ../osplat/home_baked.ply
```

The level is named after the file: `ctrl+S` writes `levels/home_baked/level.json`. For another name add `--level levels/home/level.json`.

**Check two things before anything else**, because everything you place later hangs on them:

| | How | If not |
|---|---|---|
| **Metres** | drop a car on the window and put it beside a captured one or a door. A car is about 4 m long, a door 2 m high | osplat's captures are in metres. For others hold `ctrl+M` or `ctrl+N` until the car fits, then `shift+Z`. If you know the scale: `--world-scale 0.005` |
| **Ground** | `Tab` once: the grey-box. The streets should be smooth, houses blocks on them | holes or steps where splats are thin: `--cell 1` for coarser cells. A cloud that is not upright has to be turned in osplat |

`Tab` goes on to splats and grey-box together, the gameplay map, and back.

`ctrl+S`. From now on open the level, not the capture: `./sandtable levels/home/level.json`.

## 2. Objects

Drop a `.glb` and click: each click puts one down, on the ground and tilted to it if you press `U`. `Esc` stops. Click one to select it, then `W` moves, `,` `.` turn, `Delete` deletes. `ctrl+Z` undoes. [All keys](../README.md#keys), [how it works](placement.md).

Models are in metres with y up. A placed object is solid in the game: it blocks the way and the view.

## 3. The gameplay map

The game does not see the splats. It plays on a map that sandtable makes from the capture: where one can walk, what is solid and how high. `Tab` until *Map* shows it, with a guard at the cursor and what he would see.

Compare it with the splats. What to look for:

- **A house that is a tree.** The panel counts both. Guards see and walk under a tree's crown, so this matters.
- **Something solid in the street** that is only a haze of splats.
- **The size.** Much over 200 × 200 m the guards think slowly. Cut out what you need: `"size"` and `"origin"` in the level's `game` section, which the first export writes.

What is wrong is put right by an edit in the level file. Every building, tree and wall has an id made of its kind and place, `b:31,27`; `ctrl+E` writes them all into `build/map.json`, and a track that hits one names it. An example, a house taken for a tree:

```json
  "map": {
    "file": "build/map.json",
    "cell": 1,
    "yaw": 0,
    "edits": [
      { "id": "e1", "kind": "Remove", "target": "t:22,22" },
      { "id": "house", "kind": "Building", "footprint": [[17.5, 18.5], [25.5, 18.5], [25.5, 24.5], [17.5, 24.5]], "height": 6 }
    ]
  },
```

Save the level in sandtable first (`ctrl+S`), edit the file, then `ctrl+R` in sandtable reads it again. [Every edit](../README.md#gameplay-map): walkable roofs, ladders, flat ground and more.

## 4. Tracks and trains

For a train that comes through. `1` switches the mouse from the objects to the tracks.

1. `A`, then click along the line. `Enter` ends it, a click on the first point closes a ring. For a train that comes and goes start and end well outside the capture.
2. **Red** is where the track runs through something, orange where a train has too little room. Click the point, `W`, and move it. `I` adds a point where the cursor is.
3. Drop `../models/train/locomotive.glb` on the window, `T`, and click where its front stands.
4. Drop `freight_wagon_open.glb`: a wagon more behind it. The panel's `+` buttons add further ones.
5. `H` and click where it should halt. Speed and how long it waits are in the panel.
6. `Space`: it runs as it will in the game. `Space` again puts it back.

![A track with a train and a stop](tracks.png)

[More about tracks](tracks.md): every key, what the warnings mean, making a model run on rails.

What a train does to a mission, worth knowing while you lay it: it kills whoever it hits, guards too; it blocks sight; and while it passes nobody hears footsteps beside it. A stop in front of a guard post is a hiding place that goes away again.

## 5. The gameplay

Who stands where is not made in sandtable but written by hand, in `mission.base.json` beside the level. sandtable reads it and never writes it.

**Export once before you write coordinates**: `ctrl+E`, then `ctrl+S`. The first export fixes how the map is turned and where its corner is, and the level keeps that. From then on the panel's *cursor* row reads in the coordinates the game uses, metres from the map's corner, and they do not shift any more. Point at a spot, read it, write it down.

```json
{
  "id": "home",
  "title": "The Village",
  "playerSpawn": { "x": 4, "y": 21 },
  "objective": { "id": "documents", "type": "retrieve", "x": 33, "y": 24 },
  "extraction": { "x": 22, "y": 40, "radius": 3 },
  "guards": [
    { "id": "gate", "speed": 3, "pauseDuration": 2, "patrol": [ { "x": 34, "y": 14 }, { "x": 34, "y": 32 } ] },
    { "id": "post", "speed": 3, "pauseDuration": 1, "patrol": [ { "x": 22, "y": 8 } ] }
  ]
}
```

| | |
|---|---|
| `objective` | `E` within 4 m of it takes it. Leave it out and the way out is open from the start |
| `extraction` | where the mission is won. Without one it cannot be |
| `patrol` | the round, again and again; the guard waits `pauseDuration` seconds at each point. One point is a post: he goes back to it |
| `height` of a guard | the floor his round is on, metres: a walkable roof |
| anything else | is passed on as it is |

## 6. Export and play

`ctrl+E`. The line at the bottom says what was written and what to mind. Then

```
cd ../commandos
odin build . -out:commandos -o:speed
./commandos ../sandtable/levels/home/build/mission.json
```

`WASD` and `shift` to run, `ctrl` to sneak, `E`, `R` to start again. The game draws its own plain map for now, not the splats.

To change something: change it in sandtable or in `mission.base.json`, `ctrl+E`, start the game again.

## What goes into git

`level.json`, `mission.base.json` and `build/` with the mission and the map, so that commandos can play the level from the checkout. Not the capture: it is large, and the level only names it. `.gitignore` sorts out the rest.

## When something is wrong

| What you see | Why, and what to do |
|---|---|
| `no usable splats` | the capture is empty or all haze |
| objects float or sink | the terrain was made at another scale: `shift+Z`. A single one: `Y` and `H` |
| `N model missing` when opening | the `.glb` is not where the level says. The objects are kept: put it back, or change its path under `assets` (or `railway`) |
| `x.glb does not run on rails` | the model has no named wheels and buffers: [tracks.md](tracks.md#models) |
| `train_1 left out: ...` on export | the game would refuse that train, and with it the whole mission. The panel gives the reason as well |
| `tracks run through 2 things` | press `1`: they are red |
| `track_1 through tree t:22,22`, but that is a house | the map took it for one: step 3 |
| `N edits not applied` | the console says which and why, mostly an id that is no longer there |
| guards walk through a wall, or stop at nothing | look at the *Map* view: that is what they go by |
| `mission: ... names no map` in commandos | that is `mission.base.json`; play `build/mission.json` |
| spawns are off after moving the region | coordinates count from the map's corner: `origin` or `yaw` in the level was changed |

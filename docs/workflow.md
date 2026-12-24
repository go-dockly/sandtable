# From a scan to a mission

The short version:

1. `./sandtable home_baked.ply`, look at the ground (`Tab`), `ctrl+S`.
2. Place objects: drop a `.glb`, click along the street.
3. Look at the gameplay map (`Tab` until *Map*). Put right what it got wrong.
4. Lay tracks: `1`, then `A` and a click a point. Keep them out of the red.
5. Put the start, the way out and the guards there: `2`, then `T`, `H`, `A`. `Space`: they walk.
6. Set how far one can zoom: `8`, `9`, `0`.
7. `ctrl+S`, `ctrl+E`, then `./commandos ../sandtable/levels/NAME/build/mission.json`.

Steps 2 to 7 go round as often as you like: an export never changes what you made, only `build/`.

Never built it? [setup.md](setup.md) first: the toolchain, the checkouts side by side, and the build. Everything below is run from the `sandtable` folder. On a Mac `cmd` does what `ctrl` does here, except for the world scale: `ctrl+M` and `ctrl+N` there too.

## 1. The capture

A `.ply` or `.spz` of the place. How to film and train one is [osplat's guide](https://github.com/go-dockly/osplat/blob/main/docs/workflow.md); take the file it calls `_baked.ply`, which has the base colours only.

```
./sandtable ../osplat/home_baked.ply
```

The level is named after the file: `ctrl+S` writes `levels/home_baked/level.json`. For another name add `--level levels/home/level.json`.

**Check two things before anything else**, because everything you place later hangs on them:

| | How | If not |
|---|---|---|
| **Metres** | drop a car on the window and put it beside a captured one or a door. A car is about 4 m long, a door 2 m high | osplat's captures are in metres. For others hold `ctrl+M` (the car grows) or `ctrl+N` (it shrinks) until it fits, then `shift+Z`. If you know the scale: `--world-scale 0.005` |
| **Ground** | `Tab` once: the grey-box. The streets should be smooth, houses blocks on them | holes or steps where splats are thin: `--cell 1` for coarser cells. A cloud that is not upright has to be turned in osplat |

`Tab` goes on to splats and grey-box together, the gameplay map, and back.

**Getting around:** drag turns the view, `←` `→` by 90°, `shift` and drag moves it, scroll zooms, `R` brings it back. `C` switches to a free camera, for a look from close by. `F1` hides the panels; every key is listed in the *View* panel under *Keys*.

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

What is wrong is put right by an edit in the level file. Coordinates are metres from the map's corner, which the panel's *cursor* row shows once the level was exported and saved. Every building, tree and wall has an id made of its kind and place, `b:31,27`; `ctrl+E` writes them all into `build/map.json`, and a track that hits one names it. An example, a house taken for a tree:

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
4. Drop `freight_wagon_open.glb` or `freight_wagon_covered.glb`: a wagon more behind it. The panel's `+` buttons add further ones.
5. `H` and click where it should halt. Speed and how long it waits are in the panel.
6. `Space`: it runs as it will in the game. `Space` again puts it back.

![A track with a train and a stop](tracks.png)

[More about tracks](tracks.md): every key, what the warnings mean, making a model run on rails.

What a train does to a mission, worth knowing while you lay it: it kills whoever it hits, guards too; it blocks sight; and while it passes nobody hears footsteps beside it. A stop in front of a guard post is a hiding place that goes away again.

## 5. The gameplay

Who stands where. `2` switches the mouse to it.

1. `T` and click: the player starts here. `H` and click: he gets out here. `O` and click: what he is after; `E` within 4 m of it takes it, and only then is the way out open. Without an objective it is open from the start.
2. `A` and click: a guard. Each further click is a point of his round, `Enter` ends it. With one click he has a post, and `,` `.` turn him.
3. `Space`: the guards walk as in the game, each with what he sees, and the panel says whether one of them finds the player at the start. `Space` again stops them.

![The start, the way out and two guards](gameplay.png)

The lines are the ways the guards will really walk. What cannot work is said in the panel and drawn red: a guard inside a wall, a point he does not get to, no way to the objective. [More about it](gameplay.md): every key, guards on roofs, taking over a mission written by hand.

`3` plays it: you are the one at the start. `Esc` brings you back, you move a guard, `3` again. `shift+3` begins where the mouse is, so a hard spot at the far end needs no walk. [More about it](playing.md).

What sandtable has no tool for, a title or something new the game reads, goes into `mission.base.json` beside the level, by hand. sandtable reads it on every export and passes it on:

```json
{
  "id": "home",
  "title": "The Village"
}
```

## 6. The look

How far one can zoom and how big the art pixels are belongs to the level too. Do it once the place is right. The export passes it on, but commandos does not read it yet: for now it is how sandtable shows the level.

1. `8`: now the zoom goes as far as you like. Zoom out to where the game should stop, `-` `=` until the pixels look right, `9`.
2. Zoom in to where it should stop, `-` `=` again, `0`.
3. `8` once more: scroll, and see whether it feels right. `ctrl+S`.

The *View* panel has the rest: palette, outline, dither. Those are for looking only and are not kept in the level.

## 7. Export and play

`ctrl+E`. The line at the bottom says what was written and what to mind. Then

```
cd ../commandos
odin build . -out:commandos -o:speed
./commandos ../sandtable/levels/home/build/mission.json
```

`WASD` and `shift` to run, `ctrl` to sneak, `E`, `R` to start again. The game draws its own plain map for now, not the splats.

To try changes you need none of this: `3` in sandtable plays the same mission on the capture ([playing.md](playing.md)). Export when it is right.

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
| `cannot play: ...` on `3` | the mission does not start in commandos either: the line says why |
| `2 things in the gameplay cannot work` on export | press `2`: the panel names them |
| `mission.base.json: guards ignored, the level has its own` | both have guards, and the level's are taken. Delete them in one of the two |
| map edits are off after moving the region | their coordinates count from the map's corner: `origin` or `yaw` in the level was changed. Tracks and guards stay where they are |

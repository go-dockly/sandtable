# Tracks and trains

A track is a line of points on the ground, a train stands on it with its cars and makes its stops. The curve, the way a train stands in it and how it runs are commandos' own code (`rail/`, drawn by `raildraw/`), so what sandtable shows is what the game does. [In the workflow](workflow.md#4-tracks-and-trains) it is step 4.

![A track with a train and a stop](tracks.png)

## Keys

`1` switches the mouse and these keys from the objects to the tracks, and back.

| Input | Does |
|-------|------|
| `A` | draw a track, a click a point; with an open track's end selected, on from there |
| `Enter`, `Esc` | done drawing; `Esc` also puts back a move, or deselects |
| left-click | select a point, a stop, a train or a track. While drawing, on the first point: close the ring |
| `W` | move the selected point, train or stop with the mouse, a click puts it down |
| `I` | a point more, where the track passes the cursor |
| `T` | a train on the track under the cursor, with the cars of the last one |
| `H` | a stop for the selected train |
| `Delete` / `Backspace` | delete what is selected, a track with its trains |
| `Space` | the trains run / back to their start |
| `ctrl+Z`, `ctrl+shift+Z` | undo, redo: the tracks have their own steps, apart from the objects' |
| drop a `.glb` | a vehicle: a car more for the selected train |

In the panel: for a track, ring or open, and which way it is run (the arrows on it); for a train, its speed, its cars (add, turn, take off) and how long it waits at each stop, or that it stays there.

## Laying one

- The track curves smoothly through its points. Two points close together make a tight bend, few far apart a gentle one.
- Points may lie outside the capture. A train that should come and go starts far out on an open track; one that should come again and again runs on a ring that is mostly outside.
- An open track is run once, from its first point to its last. There the train stands, as against buffer stops.
- The whole train has to fit on an open track behind its front. Add a wagon and it moves up to make room.
- Trains and stops stay on their track when it changes. Stops are made in the order the train comes to them.
- The rails lie on the ground at each point and rise evenly in between, so a hill between two points wants a point on it. Outside the capture they stay as high as at the last point on it.

## What is in the way

While tracks are edited they are held against the gameplay map: the buildings, walls and trees found in the capture, the level's edits and the placed objects.

| | Means |
|---|---|
| **red**, *through building b:31,27, 43 to 61 m* | the middle of the track goes through it, so many metres from the track's start |
| **orange**, *too close to wall w:12,40* | closer than 1.8 m to the middle: a train would touch it |

![A track through a house, red where it hits](tracks_blocked.png)

It is a warning. The game does not mind, and the export only mentions it: a tunnel mouth in a hillside house may be just what you want.

Left out on purpose: anything up to 1.2 m high beside the track, which is a platform; what is under 30 cm, which a train runs over; and what begins 5.6 m up or higher, such as a high crown.

A footprint in the map may be up to a metre larger than the house, so orange close to a wall can be nothing. The part of a track outside the map is not looked at. If the map is wrong (a house taken for a tree, haze taken for a wall), an [edit](workflow.md#3-the-gameplay-map) with the id from the warning puts it right for the track and for the guards.

## When the game would refuse a train

The game does not load a mission with a train it cannot run, so sandtable leaves such a train out of the export, says so, and shows the reason in the panel. It stays in the level.

| Reason | |
|---|---|
| *no cars* | drop a model, or `+` in the panel |
| *32 m long, its track 30 m* | a longer track or a shorter train |
| *car 3 cannot be coupled to the one ahead* | one of the two ends has no hook or no chain: turn the car round |
| *car 2: wagon is not loaded* | its `.glb` is missing or is no vehicle: the console says which |

## Models

Any `.glb` whose parts are named so that the game finds what turns and where it couples: `wheel_1`, `wheel_2` (or `driver_1` for the wheels of a locomotive), `buffer_front`, `buffer_rear`, `hook_`, `shackle_`, `link_` and `chimney_1`. In metres, y up, facing +z, y = 0 on top of the rails. The list with every detail is at the top of commandos' [`rail/vehicle.odin`](https://github.com/go-dockly/commandos/blob/main/rail/vehicle.odin). Only a train with a `driver_1` pulls; wagons alone stand still.

Ready ones are in [models](https://github.com/go-dockly/models): `train/locomotive.glb`, `train/freight_wagon_open.glb`, `train/freight_wagon_open_torn.glb` and `train/freight_wagon_covered.glb`. They couple in any order, either way round.

The covered wagon has sliding doors: a clip called `doors` in the `.glb`, shut at its start and open at its end. They open when the train halts at a stop and are shut again before it leaves, here with `Space` as in the game. Give the stop 5 s or more, or they turn back halfway; one it stays at leaves them open.

In the game the player climbs in there with `E`, rides along unseen and gets out at the next stop. So a train he is to use needs two stops on the map, and room for a person beside the wagon at each: 1 m or more between its side and a wall. Its front halts at the stop, so the wagon stands a locomotive's 15 m behind it.

## In the files

The level keeps them in its `railway` section (`scene/railway.odin`), places as world x, z like the objects', so they stay where they are on the capture when the game region changes. The export writes them as the mission's `vehicles`, `tracks` and `trains`, in map metres (commandos' `mission/trains.odin`). If `mission.base.json` has these too, the level's win and the export says so; a level without a railway leaves them alone.

A vehicle may have a `"mass"` in tonnes, by hand in the level. It counts when two trains meet.

## Not there yet

Bridges and tunnels: rails always lie on the ground. Switches: a track cannot branch.

## The code

`tracks/` is all of it without a window: `tracks.odin` the data, `edit.odin` the editing and undo, `clear.odin` what is in the way. `app/rails.odin` is the mouse, the models and the drawing. `odin test tracks -collection:cmd=../commandos`; `tools/commandos_check` then runs a drawn railway in the game, and `testdata/run.sh` goes the whole way through the app.

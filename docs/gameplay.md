# The start, the way out and the guards

What a mission is about, put on the capture with the mouse. What is checked, the ways the guards walk, what they see and the look at them walking are commandos' own code, on the level's gameplay map: what you see is what the game does. [In the workflow](workflow.md#5-the-gameplay) it is step 5.

![The start, the way out and two guards](gameplay.png)

## Keys

`2` switches the mouse and these keys from the objects to the gameplay, and back.

| Input | Does |
|-------|------|
| `A` | a guard: the first click is where he stands, each further one a point of his round. With one of his points selected the round goes on from there |
| `Enter`, `Esc` | done; a click on his first point does the same. `Esc` also puts back a move, or deselects |
| `T` `O` `H` | the start, the objective, the way out: the next click puts it there. There is one of each |
| left-click | select a point, a guard, the start, the objective or the way out |
| `W` | move what is selected, a click puts it down. A guard moves with his whole round, a point alone |
| `I` | a point more in the selected guard's round, on the leg nearest the cursor |
| `,` `.` | turn the selected guard 15° (shift: 90°) |
| `Delete` / `Backspace` | delete what is selected |
| `Space` | the guards walk / stop |
| `ctrl+Z`, `ctrl+shift+Z` | undo, redo: these have their own steps |

In the panel: a guard's speed and how long he waits at each point, and how big the way out is.

## Guards

- **A round** goes from point to point and from the last back to the first. The line is the way he will take, round houses and cars.
- **A post** is a guard with one point. He goes back to it after a noise or an alert and looks the way you turned him.
- **On a roof** a guard stands if one can walk on it. That is a [map edit](workflow.md#3-the-gameplay-map): `"walkableRoof": true` on the building. Then click on the roof. His whole round is on that floor. The player can start on one too.
- **What he sees** is drawn for the selected guard, 24 m far and 90° wide: a man standing inside the line is seen, one who sneaks may be hidden behind something low. A gap in it is what a house, a tree or the edge of his own roof hides from him.

## What is said about it

| | |
|---|---|
| **red** | it cannot work: a place with no room to stand or off the map, a point a guard does not get to, no way from the start to the objective or to the way out |
| **orange** | worth knowing: no start yet (the export takes open ground in the middle), no way out yet (the mission cannot be won), a guard who sees the start |

The export says how many things cannot work, and writes the mission all the same.

`Space` lets the mission run with a player who only stands at the start, until somebody gets him. That shows what one look at the start does not: a guard whose round comes by. The trains stand still meanwhile. To be the player yourself, trains and all: `3` ([playing.md](playing.md)).

## A mission written by hand

If the level has none of this but `mission.base.json` does, the panel offers to take it over. The file stays as it is; from then on the level's own is exported and the file's is left out, which the export says. Whatever else is in the file is passed on as before.

## In the files

The level's `gameplay` section (`scene/gameplay.odin`): places as world x, z like the objects', directions in degrees from world +x towards +z, so nothing moves on the capture when the game region or the map's yaw changes. The export writes `playerSpawn`, `objective`, `extraction` and `guards` in map metres, each in place of the base's if the level has it.

## Not there yet

One objective, of one kind: something to take. Guards cannot be named in the editor: their `id` is in the level file.

## The code

`gameplay/` is all of it without a window: `gameplay.odin` the data, `edit.odin` the editing and undo, `check.odin` what the game says to it. `app/gameplay.odin` is the mouse and the drawing. `odin test gameplay -collection:cmd=../commandos`; `tools/commandos_check` plays a mission put together this way, and `testdata/run.sh` goes the whole way through the app.

# Wizard GI

A small Hogwarts-style game, made in Godot 4.7, that General Intuition (GI) plays live.
The hero changes body as the level goes on, and GI has to move a new way each time.

| Step | Form | Order GI gets |
| --- | --- | --- |
| 1 | Wizard | Run to the yellow door |
| 2 | Wizard | Shoot the green troll (3 hits, the iron gate opens) |
| 3 | Wizard | Walk to the red broom |
| 4-8 | Broom | Fly through the blue ring (five rings) |
| 9 | Broom | Fly down to the purple platform (the witch turns you into a cat) |
| 10 | Cat | Run under the brown tables to the green potion |
| 11 | Wizard | Walk into the yellow portal |

The screen shows the game, **GI's eyes** (the exact 512 x 288 picture it is sent), the keys it holds,
its mouse, and the order it was given. Only the game area goes to GI, never the panels.

## Run it

From the repository folder (one above this one):

```
./game/play.sh            # real GI: needs your key in .env (see the main README)
./game/play.sh --mock     # pretend GI, offline, no key
./game/play.sh --me       # you play: WASD, Space, Shift, click (click once to grab the mouse, Esc frees it)
```

`MINUTES=5 ./game/play.sh` sets how long the GI session lasts (default 10). F5 restarts the level.

You can also open `game/project.godot` in Godot and press Play: the game finds a running bridge by itself.

## Wizard Duel: several GI players at once

```
./game/play.sh --duel 2          # 2 to 4 wizards, one GI session each (ports 7777, 7778, ...)
./game/play.sh --duel 4 --mock   # pretend GIs, offline
```

Each wizard (red, blue, yellow, purple) has its own camera, its own GI session and its own orders.
A spell turns another wizard into a cat, frog or sheep for 12 seconds. A hit on an animal keeps it
an animal 3 seconds longer. An animal is told to "Run to the green potion": drinking one turns it
back. Each spell that lands scores a point; the duel lasts 3 minutes (`--seconds=` changes it).

Orders, per wizard: "Shoot the blue wizard" while there is another wizard, "Shoot the white sheep"
when every other wizard is an animal, "Run to the green potion" while cursed. Each target has a white
marker that only its own wizard's camera can see.

Not yet known: whether one GI key can run several sessions at once. If the second bridge fails,
its log (printed by `play.sh`) says why.

## The look

Ideas taken from Peccy in Seattle (`PdebiePeccyTheGame` on code.amazon.com, by pdebie), rewritten
for Godot, no code copied:

- `shaders/sky.gdshader`: an evening sky with a haze band at the horizon, a glow around the sun and a
  sun disc. The fog takes the horizon's colour, so far things melt into the sky.
- `scripts/look.gd`: soft-touch vinyl for the characters (satin clear coat and a rim of light),
  ambient occlusion, bloom, a warm low sun and a cool fill light.
- `shaders/contact_shadow.gdshader`: a soft shadow blob under each character.

The sky stays grey-lavender, not blue, because GI is told to find a blue ring.

## How it fits together

```
game (Godot)  --pictures, 20 a second-->  gi_harness.bridge  -->  GI
              <--keys and mouse---------
```

- `scripts/gi_link.gd` talks to the bridge on 127.0.0.1:7777.
- `scripts/director.gd` gives GI one short order per step, the moment the step changes,
  and says it again every 4 seconds in a second wording (the advice in `PROMPTS.md`).
- `scripts/world.gd` builds the level. Each target has its own colour and only the current one is lit,
  with a white marker over it.
- `scripts/player.gd` is the hero and its three forms.
- `actions.json` tells GI what each key does: Move Forward/Backward/Left/Right, Jump, Crouch, Shoot.

Two small helps, so the demo goes well: spells bend toward the troll when it is roughly ahead,
and on the broom, with no up/down key held, the height drifts toward the next ring.

## Test options

```
Godot --path game -- --stage=9 --shot=out.png --wait=3 --no-gi
```

`--stage=N` starts at step N (0 is the first), `--shot` saves a picture of the window and quits.

## Castle Co-op: GI players that must work together

```
./game/play.sh --coop 2          # 2 to 4 witches, one GI session each (ports 7777, 7778, ...)
./game/play.sh --coop 3 --mock   # pretend GIs, offline
Godot --path game -- --coop --agents=2 --no-gi --me   # no GI; you steer the red witch
```

A castle with two halls and a wall between them. The wall has one coloured gate per witch. A gate
is open only while a witch stands on the plate that holds it, so the witches take turns:

1. Red stands on the red plate (front hall). That holds the blue gate open.
2. Blue walks through the blue gate and stands on the blue plate (back hall). That holds the next
   gate open (the red gate, with two witches; yellow, then purple, then red with more).
3. Red walks through the red gate and stands on a second red plate in the back hall.
4. When every witch stands on her plate for 3 seconds, the exit blazes up and "Teamwork!" shows.

Gates are walls, never penalties, and never close on someone standing in the doorway. Each witch's
order comes from the shared puzzle state ("Stand on the red plate", "Walk to the blue gate", "Walk
through the blue gate", "Stand on the blue plate"), is sent the moment it changes and said again
every 4 seconds in a second wording. The TEAM panel shows each gate and who holds it, the exit
progress, a timer and a feed ("RED is holding the gate for BLUE"). Files: `scripts/coop.gd`
(screen, orders), `scripts/coop_room.gd` (castle and puzzle), `coop.tscn`.


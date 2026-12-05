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

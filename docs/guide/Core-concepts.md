# Core concepts

[Locomotion](README.md) / Getting started

An animated character combines reusable data and one actor's state. A useful test is to imagine two knights turning at different times. They can share a skeleton definition, clips and a compiled plan. They need different model trees, playback clocks and pose bindings.

```mermaid
flowchart LR
  A[Skeleton and clips] --> B[Compiled graph]
  B --> C[Actor instance]
  D[Parameters] --> C
  C -->|requested movement| E[Collision world]
  E -->|accepted movement| C
  C --> F[Pose corrections]
  F --> G[Binding]
  G --> H[Scene nodes]
```

## Know which kind of time you have

| Value | Meaning | Example |
| --- | --- | --- |
| Render delta | Seconds since the previous view callback | `player.update(seconds)` |
| Simulation step | A finite, strictly positive duration in seconds | `player.step(1 / 120)` |
| Clip time | Seconds inside the source take | Sample a recorded pose at 0.25 s |
| Cycle phase | Position within a repeating stride | The opposite contact is often near 0.5 |
| Travel | Accepted distance in metres | A blocked move can report zero despite forward input |

Use one stepping path. `update(seconds)` runs a fixed-step loop with a default 1/120 s interval, a budget of 32 steps and presentation enabled. Excess time stays in `player.backlog`. A zero delta performs no simulation. In a game that owns the fixed loop, use `step` for simulation and `apply` once before drawing. Use `propose` and `resolve` in place of `step` when collision must decide how far a motion can travel.

## Give the pose one writer

A `PoseBuffer` is mutable working memory. A binding applies or copies it synchronously. Read a joint for a socket or visual effect after the final pose is applied. Copy data needed by another thread or a future frame. Retaining a borrowed buffer may expose the next update's pose.

A player can advance while detached. `commit()` returns false without an attached binding. `reset()` keeps a valid binding and restores reference state. Call `apply()` to show that state. `dispose()` detaches the binding. Dispose actors before their shared library.

## Read the sample code

Subsequent snippets are integration fragments. They use the public package without an alias unless shown otherwise. In a Flutter widget import it as `lm` like the first character, or disambiguate Flutter's own `Clip` type. All controller examples use metres, seconds and radians. See the [API and lifecycle tables](../../doc/api.md).

---

← [Your first character](Your-first-character.md) · [Four-clip mixer](Four-clip-mixer.md) →

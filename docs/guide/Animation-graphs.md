# Animation graphs

[Locomotion](README.md) / Guides

A graph describes how pose sources fit together. An instance holds the changing inputs, timers and action state for one character. Compile when the assets or graph change. Write input values as the character moves.

## Blend two states

Suppose `idle` and `walk` are two converted `MotionClip` values for the same `rig`. In the first character, convert the `Idle` take the same way as `Walking_A`, using a distinct ID. This fragment uses an unprefixed Locomotion import.

```dart
final graph = AnimationGraph(
  id: 'travel',
  inputs: [Parameter('moving', ParameterKind.boolean, false)],
  nodes: [
    Clip('rest', idle.id),
    Clip('stride', walk.id),
    BlendByBool('body', 'moving', 'rest', 'stride', fade: .15),
  ],
  output: 'body',
);
final plan = graph.compile(skeleton: rig, clips: [idle, walk]);
final player = plan.createInstance(binding: binding);
```

Before stepping, call `player.set('moving', actualSpeed > .05)`. Try stopping against a wall while holding forward. Using the speed accepted by the collision world should let the character settle into idle. If speed jitters near zero, use distinct start and stop thresholds in the host or model them as transitions.

## Choose a node

| Intent | Node or facility | Detail that matters |
| --- | --- | --- |
| Repeat a walk | `Clip` | The default mode loops. `hold` clamps at the end and `once` returns to the reference pose after the endpoint. |
| Crossfade known cases | `BlendByBool`, `BlendByEnum` | The selector captures current weights when a new fade begins. |
| Mix nearby speeds | `BlendSpace1D` | Give each input its own position in the same units as the axis. |
| Travel in several directions | `BlendSpace2D` | Keep local lateral and forward axes consistent. Heading mode uses radians. |
| Enforce legal transitions | `StateMachine`, `Transition` | Use stable IDs and explicit priorities for competing transitions. |
| Add a gesture on a moving body | `AnimationSlot`, `Montage` | Limit the affected joints with a mask. |
| Find a move from a trajectory | `MotionMatch` | Provide an authored fallback for missing candidates. |

## Keep feet synchronized

A walk and a run should agree on which foot leads. Mark equivalent contacts on both takes. Use time-based sync for breathing and distance-based sync for travel. The leader of a synchronized group emits shared impacts. If anchors are missing, the runtime can fall back to normalized time. Check the markers when the leg changes abruptly during a fade.

For a graph that drives gameplay, separate the authored rules from the input code. The [gate recipe](../../example/lib/recipes.dart) serializes a condition by name and supplies the implementation in a `GraphRegistry`. A saved graph needs the same registry when compiling. See [graph format and transition rules](../../doc/formats/graph.md).

---

← [Rig mapping and retargeting](Rig-mapping-and-retargeting.md) · [Movement and collision](Movement-and-collision.md) →

# Pose graphs and checkpoints

Import `package:flutter_scene_locomotion/flutter_scene_locomotion.dart`. The [workshop graph](../../example/assets/graphs/workshop.json) is exported from [Dart](../../example/lib/scenarios/actions.dart) with `flutter test test/graph/export_workshop.dart`. Re-export after editing the Dart fixture. Production playback reads the JSON.

## Authoring

```dart
final graph = AnimationGraph(
  id: 'tool',
  inputs: [Parameter('amount', ParameterKind.scalar, 0, min: 0, max: 1)],
  nodes: [
    Clip('rest', 'closed'),
    Clip('extend', 'open', mode: 'hold'),
    BlendSpace1D('result', 'amount', {'rest': 0, 'extend': 1}),
  ],
  output: 'result',
);
final plan = graph.compile(skeleton: library.skeleton, library: library);
final amount = plan.handle<double>('amount');
final actor = plan.createInstance(binding: binding);
actor.write(amount, 0.6);
actor.update(frameSeconds);
```

The version 1 document has `id`, optional rig fingerprint `rig`, `output`, `parameters`, `nodes`, `groups`, `masks`, and `actions`. The optional `names` array retains clock-only declarations. IDs are local to the document. Node references are pose edges. Scalar sockets accept a number or a scalar/integer key. Each node ID owns one clock. Reference an ID twice for a cached pose or give two players separate IDs for separate cursors. The cache and subgraph nodes expose one named base edge. Composition uses a flat ID space. Graph compilation rejects unreachable nodes, cycles, unsupported types and unbound resources. Inspect buffer indices and last uses with `plan.describe()`.

Parameter kinds are scalar, integer, boolean, choice, vector (xyz), target (valid flag, position, unit xyzw rotation, optional support ID), and trigger. Supply numeric bounds, optional clamp, enum choices, and trigger lifetime in seconds. Writes are buffered until the next successful step. A held boolean trigger fires once until released. Call `trigger(key)` for a new pulse. Pause and a missing take retain pending writes. Trigger lifetime zero means the next eligible step. Only winning rules consume. Input snapshots stay frozen during delivery. Register Dart predicates, easing curves and versioned node factories in GraphRegistry. Only registered names travel in JSON. Factories receive immutable data and the rig. The evaluator writes only its output, gets read-only input arrays and owns its checkpoint state. The extension author must provide matching save/restore and an accurate byte budget.

Conditions use a single operator per object. Comparisons eq, ne, gt, ge, lt, le accept [key, value]. Use all, any, not, trigger, rise, fall, hysteresis [key, low, high], predicate, marker, time, phase and remaining. Rise and fall take either a boolean key or [key, threshold] for a numeric input. A value exactly at the threshold is on the low side. Transition gates minTime, exit and remaining split a step. Higher priority wins, then deeper scope, then ascending ID. An asterisk matches any state. Compound states declare parents and initial children. History is shallow or deep. Transitions restart the destination unless resumed or phase-preserving. Interruption policy can select source, destination, either or locked. A forced higher priority can override it. The destination owns new events. An interrupted or inertial transition captures the composed pose. Inertial offsets use local quaternion logarithms and cubic decay. Time-only inactive players skip sampling. Freeze is the default. Choose reset to restart after inactivity.

Clip mode loop repeats a range. Hold clamps. Once returns the reference after presenting the endpoint. Rate can be signed. Phase is normalized. Blends normalize per authored channel, align quaternion signs to the first contributor and return rest for unowned channels. Selectors capture current weights before a new fade. Spaces support time-constant smoothing. Space1 maps the axis before binary search. Space2 projects to the hull, with speed and periodic heading in radians when heading is enabled. Otherwise use actor-local lateral and forward metres per second. Sync groups align marker intervals. Missing anchors fall back to normalized time with a warning. A distance group consumes actual travel, and its leader emits shared impacts. Use time sync for independent breathing. Use `MovementInputs.submit` with resolved movement for the locomotion recipe. Replace the role map with your own independently captured assets. A new speed requires a position, stride, forward take and directional samples. Add other branches as ordinary data nodes and state edges.

## Frame ownership

```text
host writes → publish pending loads → snapshot → choose states and actions
 → advance clocks and markers → sample → layer → propose motion
 → host resolves once → optional pose correction → final events
 → presentation interpolation → binding commit
```

Use step for one positive simulation interval. Use propose and resolve when the host needs to split that call. A null proposal holds the last committed output. An asynchronous library needs the event loop between retries. Preload before a deterministic replay or use immediate in-memory clips. Deferred publication requires pumping publishPending while awaiting preload. On pressure the host must free pins or increase the budget. The instance never disposes a shared library. Update uses 120 Hz and 32 ticks per presentation by default, carries backlog and accepts zero delta for presentation only. Apply never advances. Call teleport on a discontinuity. Reset loses buffered triggers, histories, windows and actions. Detach leaves simulation live. The legacy mixer remains independent and retains its four-clip API. Do not bind both writers to one model.

## Layers, slots and events

Masks include weights by path, ID or unambiguous name, subtree depth, feather, gradient, chain lists, invert and recursive union/intersect/exclude. Layers apply in order, preserving unauthored channels. The base owns root displacement. A root-enabled slot can take over. Component rotation composition uses parent inverse after blending. Additive translation is a difference, scale a ratio, and rotation is source times inverse reference, applied on the left. Rest, precomputed delta, matched phase and a fixed reference frame are supported. Additive events default off.

Montages map named tracks to clip IDs and sections to ranges in seconds. Each section can have a positive rate, loops, offset, next, release, conditional alternative, suppression and events. Section jumps reset the cursor without extracting motion across the skipped interval. Each action owns a handle. Higher priority can replace an interruptible incumbent. Equal priority preserves the incumbent. Set queue to a positive expiry in seconds to wait. Independent groups coexist. Exclusive requests conflict with every group. Cancel closes windows, stop fades, release changes route at the boundary. Handle commands issued in listeners take effect on the next step.

An event has a stable id, time and optional end, normalized flag, priority, payload, bone, threshold and shared authority. Forward intervals exclude the start and include the end. Reverse intervals mirror that rule. A zero and end occurrence with one authority deduplicate at the same instant. Windows close on interruption. Subscribe with listen and invoke its returned cancellation function. For transformed points set the actor matrix in column-major order before resolution. Bone positions are computed after the optional correction callback. Missing actor placement means model space.

## Checkpoints

Encode a definition with encode and read it with AnimationGraph.fromJson. Register a pure migration for version zero before compilation. A checkpoint is a separate version 1 JSON object with graph, library and rig fingerprints, step, backlog, period, pause state, actor placement, motion, current and previous poses and runtime data. Runtime includes inputs, phases, history, active actions, queued commands, windows and event watermark. Restore requires compatible resident assets. Reacquire handles by saved numeric ID. No renderer object or listener is serialized. Use replaceGraph with a newly compiled plan for edits preserving IDs, layout and catalog. Use fullReset for incompatible state. Compile before replacing. Save application-owned input history, collision and prop state separately.

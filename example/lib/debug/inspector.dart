import 'dart:convert';
import 'dart:math';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide Animation, Clip;
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import '../scenarios/session.dart';

enum OverlayLayer { skeleton, axes, contacts, trajectory, heat }

class Inspector extends StatefulWidget {
  const Inspector(
    this.session,
    this.frame,
    this.index,
    this.scrub,
    this.layers,
    this.update, {
    super.key,
  });
  final Session session;
  final InspectionFrame? frame;
  final int? index;
  final ValueChanged<int?> scrub;
  final Set<OverlayLayer> layers;
  final VoidCallback update;
  @override
  State<Inspector> createState() => _InspectorState();
}

class _InspectorState extends State<Inspector> {
  String field = 'intervals';
  String message = '';
  @override
  Widget build(BuildContext context) {
    final debug = widget.session.player.debugger!, frame = widget.frame;
    final info = frame?.data;
    const sections = [
      'intervals',
      'weights',
      'inputs',
      'guards',
      'slots',
      'groups',
      'samplesByIndex',
      'anchors',
      'events',
      'roots',
      'host',
      'work',
      'quality',
      'pending',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Step ${frame?.step ?? '—'}  ·  ${debug.length}/${debug.capacity} retained',
        ),
        if (info != null) Text('${info['paths']}'),
        if (debug.length > 1)
          Row(
            children: [
              Expanded(
                child: Slider(
                  value: (widget.index ?? debug.length - 1).toDouble(),
                  min: 0,
                  max: debug.length - 1.0,
                  divisions: debug.length - 1,
                  onChanged: (v) => widget.scrub(v.round()),
                ),
              ),
              TextButton(
                onPressed: () => widget.scrub(null),
                child: const Text('Live'),
              ),
            ],
          ),
        Wrap(
          spacing: 4,
          children: [
            for (final layer in OverlayLayer.values)
              FilterChip(
                label: Text(layer.name),
                selected: widget.layers.contains(layer),
                onSelected: (v) {
                  if (v) {
                    widget.layers.add(layer);
                  } else {
                    widget.layers.remove(layer);
                  }
                  widget.update();
                },
              ),
            FilterChip(
              label: const Text('Before IK'),
              selected: widget.session.source,
              onSelected: (v) {
                widget.session.source = v;
                widget.update();
              },
            ),
          ],
        ),
        DropdownButton<String>(
          value: field,
          isExpanded: true,
          items: [
            for (final k in sections)
              DropdownMenuItem(value: k, child: Text(k)),
          ],
          onChanged: (v) => setState(() => field = v!),
        ),
        if (info != null)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 200),
            child: SingleChildScrollView(
              child: Text(
                const JsonEncoder.withIndent('  ').convert(info[field]),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          ),
        TextButton(
          onPressed: debug.length < 1
              ? null
              : () async {
                  try {
                    final text = jsonEncode(debug.exportJson());
                    await Clipboard.setData(ClipboardData(text: text));
                    if (mounted) {
                      setState(
                        () => message = 'Copied ${text.length} characters',
                      );
                    }
                  } catch (e) {
                    if (mounted) {
                      setState(
                        () => message =
                            'Copy failed. Allow clipboard access and retry.',
                      );
                    }
                  }
                },
          child: const Text('Copy replay JSON'),
        ),
        if (message.isNotEmpty) Text(message),
      ],
    );
  }
}

/// Project the captured pose in the same perspective basis as the 3D camera.
/// Lines, heat and contacts never alter the skin or request another graph tick.
class OverlayPainter extends CustomPainter {
  OverlayPainter(this.s, this.frame, this.actor, this.layers);
  final Session s;
  final InspectionFrame frame;
  final Placement actor;
  final Set<OverlayLayer> layers;
  @override
  void paint(Canvas canvas, Size size) {
    final cam = s.orbit.camera;
    final eye = V3(cam.position.x, cam.position.y, cam.position.z);
    final forward = (s.orbit.center - eye).unit(),
        right = forward.cross(V3.up).unit(),
        up = right.cross(forward);
    final scale = .5 * size.height / tan(cam.fovRadiansY * .5);
    Offset? project(V3 p) {
      final v = p - eye, z = v.dot(forward);
      return z < .1
          ? null
          : Offset(
              size.width * .5 + scale * v.dot(right) / z,
              size.height * .5 - scale * v.dot(up) / z,
            );
    }

    void line(V3 a, V3 b, Color color, {double width = 2}) {
      final start = project(a), end = project(b);
      if (start != null && end != null) {
        canvas.drawLine(
          start,
          end,
          Paint()
            ..color = color
            ..strokeWidth = width,
        );
      }
    }

    void dot(V3 a, Color color, double radius) {
      final p = project(a);
      if (p != null) canvas.drawCircle(p, radius, Paint()..color = color);
    }

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    if (layers.contains(OverlayLayer.axes)) {
      final p = actor.position;
      line(p, actor.world(V3.right * .45), Colors.red);
      line(p, actor.world(V3.up * .45), Colors.green);
      line(p, actor.world(V3.forward * .45), Colors.blue);
    }
    if (layers.contains(OverlayLayer.skeleton) ||
        layers.contains(OverlayLayer.heat)) {
      final p = s.inspectionPose;
      for (final j in p.skeleton.joints) {
        final pos = p.frame(j.index, actor).position;
        if (layers.contains(OverlayLayer.skeleton) && j.parent >= 0) {
          line(pos, p.frame(j.parent, actor).position, Colors.white);
        }
        if (layers.contains(OverlayLayer.heat)) {
          dot(
            pos,
            Color.lerp(
              Colors.blueGrey,
              Colors.deepOrange,
              frame.heat[j.index].clamp(0, 1),
            )!,
            4,
          );
        }
      }
    }
    final host = frame.data['host'];
    if (layers.contains(OverlayLayer.contacts)) {
      for (final hit in host['ik'] ?? const []) {
        final v = V3.read(List<num>.from(hit['point']));
        dot(v, hit['down'] == true ? Colors.amber : Colors.blueGrey, 6);
        if (hit['normal'] != null) {
          line(
            v,
            v + V3.read(List<num>.from(hit['normal'])) * .18,
            Colors.amber,
          );
        }
      }
    }
    if (layers.contains(OverlayLayer.trajectory)) {
      var last = actor.position;
      for (final point in host['trajectory'] ?? const []) {
        final v = actor.world(V3.read(List<num>.from(point)));
        line(last, v, Colors.cyanAccent, width: 3);
        dot(v, Colors.cyanAccent, 5);
        last = v;
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(OverlayPainter oldDelegate) => true;
}

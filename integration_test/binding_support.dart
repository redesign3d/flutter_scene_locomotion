import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_locomotion/flutter_scene_locomotion.dart';
import 'package:vector_math/vector_math.dart';

const int kFrameWidth = 1280;
const int kFrameHeight = 720;

/// Parsed primitive data from the fixture GLB (independent test reference).
final class FixturePrimitiveData {
  FixturePrimitiveData({
    required this.materialName,
    required this.positions,
    required this.joints,
    required this.weights,
  });

  final String materialName;

  /// Flat bind-pose positions, 3 floats per vertex.
  final List<double> positions;

  /// Flat joint indices (4 per vertex, matching `weights`).
  final List<int> joints;

  /// Flat normalized skin weights (4 per vertex).
  final List<double> weights;

  int get vertexCount => positions.length ~/ 3;
}

final class FixtureGlbData {
  FixtureGlbData({required this.primitives, required this.inverseBindMatrices});

  final List<FixturePrimitiveData> primitives;
  final List<List<double>> inverseBindMatrices;
}

FixtureGlbData parseFixtureGlb(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final magic = data.getUint32(0, Endian.little);
  if (magic != 0x46546C67) throw StateError('Not a GLB file');
  var offset = 12;
  String? jsonText;
  Uint8List? binary;
  while (offset < bytes.length) {
    final chunkLength = data.getUint32(offset, Endian.little);
    final chunkType = data.getUint32(offset + 4, Endian.little);
    final chunkStart = offset + 8;
    final chunk = Uint8List.sublistView(
      bytes,
      chunkStart,
      chunkStart + chunkLength,
    );
    if (chunkType == 0x4E4F534A) {
      jsonText = utf8.decode(chunk);
    } else if (chunkType == 0x004E4942) {
      binary = chunk;
    }
    offset = chunkStart + chunkLength;
  }
  if (jsonText == null || binary == null) {
    throw StateError('GLB missing JSON or BIN chunk');
  }
  final binData = ByteData.sublistView(binary);
  final json = jsonDecode(jsonText) as Map<String, Object?>;
  final accessors = (json['accessors']! as List).cast<Map<String, Object?>>();
  final views = (json['bufferViews']! as List).cast<Map<String, Object?>>();
  final materials =
      (json['materials'] as List?)?.cast<Map<String, Object?>>() ??
      const <Map<String, Object?>>[];

  List<double> readFloats(int accessorIndex, int components) {
    final accessor = accessors[accessorIndex];
    final count = (accessor['count']! as num).toInt();
    final view = views[(accessor['bufferView']! as num).toInt()];
    final viewOffset = ((view['byteOffset'] as num?) ?? 0).toInt();
    final accessorOffset = ((accessor['byteOffset'] as num?) ?? 0).toInt();
    final stride = ((view['byteStride'] as num?)?.toInt() ?? components * 4);
    final base = viewOffset + accessorOffset;
    final out = List<double>.filled(count * components, 0);
    for (var i = 0; i < count; i++) {
      for (var c = 0; c < components; c++) {
        out[i * components + c] = binData.getFloat32(
          base + i * stride + c * 4,
          Endian.little,
        );
      }
    }
    return out;
  }

  List<int> readUint8Vec4(int accessorIndex) {
    final accessor = accessors[accessorIndex];
    final count = (accessor['count']! as num).toInt();
    final view = views[(accessor['bufferView']! as num).toInt()];
    final viewOffset = ((view['byteOffset'] as num?) ?? 0).toInt();
    final accessorOffset = ((accessor['byteOffset'] as num?) ?? 0).toInt();
    final stride = ((view['byteStride'] as num?)?.toInt() ?? 4);
    final base = viewOffset + accessorOffset;
    final out = List<int>.filled(count * 4, 0);
    for (var i = 0; i < count; i++) {
      for (var c = 0; c < 4; c++) {
        out[i * 4 + c] = binData.getUint8(base + i * stride + c);
      }
    }
    return out;
  }

  final meshes = (json['meshes']! as List).cast<Map<String, Object?>>();
  final mesh = meshes.first;
  final primitivesJson = (mesh['primitives']! as List)
      .cast<Map<String, Object?>>();
  final primitives = <FixturePrimitiveData>[];
  for (final primitive in primitivesJson) {
    final attributes = (primitive['attributes']! as Map)
        .cast<String, Object?>();
    final materialIndex = (primitive['material'] as num?)?.toInt();
    final materialName = materialIndex == null
        ? ''
        : (materials[materialIndex]['name'] as String? ?? '');
    final positions = readFloats((attributes['POSITION']! as num).toInt(), 3);
    final joints = readUint8Vec4((attributes['JOINTS_0']! as num).toInt());
    final weights = readFloats((attributes['WEIGHTS_0']! as num).toInt(), 4);
    primitives.add(
      FixturePrimitiveData(
        materialName: materialName,
        positions: positions,
        joints: joints,
        weights: weights,
      ),
    );
  }
  final skins =
      (json['skins'] as List?)?.cast<Map<String, Object?>>() ??
      const <Map<String, Object?>>[];
  final ibms = <List<double>>[];
  if (skins.isNotEmpty) {
    final ibmAccessor = skins.first['inverseBindMatrices'];
    if (ibmAccessor != null) {
      final floats = readFloats((ibmAccessor as num).toInt(), 16);
      for (var i = 0; i + 16 <= floats.length; i += 16) {
        ibms.add(floats.sublist(i, i + 16));
      }
    }
  }
  return FixtureGlbData(primitives: primitives, inverseBindMatrices: ibms);
}

/// Projects a world point into 1280x720 logical pixels using the camera's
/// public view-projection transform.
Vector2? projectToPixels(Camera camera, Vector3 worldPoint) {
  final viewProjection = camera.getViewTransform(
    Size2D(kFrameWidth.toDouble(), kFrameHeight.toDouble()),
  );
  final clip = viewProjection.transform(
    Vector4(worldPoint.x, worldPoint.y, worldPoint.z, 1.0),
  );
  if (clip.w <= 0) return null;
  final u = (clip.x / clip.w + 1.0) * 0.5;
  final v = (1.0 - clip.y / clip.w) * 0.5;
  return Vector2(u * kFrameWidth, v * kFrameHeight);
}

/// One rendered accent-colored connected component.
final class AccentComponent {
  AccentComponent({
    required this.pixelCount,
    required this.centroidX,
    required this.centroidY,
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
  });

  final int pixelCount;
  final double centroidX;
  final double centroidY;

  /// Inclusive pixel indices.
  final int minX;
  final int minY;
  final int maxX;
  final int maxY;

  /// Pixel-center coordinates of the silhouette extremes.
  double get left => minX + 0.5;
  double get right => maxX + 0.5;
  double get top => minY + 0.5;
  double get bottom => maxY + 0.5;

  @override
  String toString() =>
      'AccentComponent(n=$pixelCount, c=(${centroidX.toStringAsFixed(2)},'
      '${centroidY.toStringAsFixed(2)}), bbox=[$left,$top .. $right,$bottom])';
}

bool isAccentPixel(int r, int g, int b) {
  // Accent material base color is blue (0.25, 0.45, 0.80); Body is tan
  // (0.72, 0.56, 0.44). Lighting preserves the blue-over-red ordering.
  return b > r && b > g * 0.9;
}

bool isBodyPixel(int r, int g, int b) {
  return r > b && r >= g * 0.9;
}

List<AccentComponent> findAccentComponents(
  Uint8List rgba, {
  int width = kFrameWidth,
  int height = kFrameHeight,
  int minPixels = 24,
}) {
  final mask = Uint8List(width * height);
  for (var i = 0; i < width * height; i++) {
    final a = rgba[i * 4 + 3];
    // Include partial coverage pixels so the rendered silhouette reaches the
    // geometric edge rasterized at sub-pixel precision.
    if (a < 16) continue;
    if (isAccentPixel(rgba[i * 4], rgba[i * 4 + 1], rgba[i * 4 + 2])) {
      mask[i] = 1;
    }
  }
  final visited = Uint8List(width * height);
  final components = <AccentComponent>[];
  final stack = <int>[];
  for (var start = 0; start < mask.length; start++) {
    if (mask[start] == 0 || visited[start] != 0) continue;
    visited[start] = 1;
    stack
      ..clear()
      ..add(start);
    var count = 0;
    var sumX = 0.0;
    var sumY = 0.0;
    var minX = width, minY = height, maxX = -1, maxY = -1;
    while (stack.isNotEmpty) {
      final index = stack.removeLast();
      final x = index % width;
      final y = index ~/ width;
      count += 1;
      sumX += x + 0.5;
      sumY += y + 0.5;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
      void push(int nx, int ny) {
        if (nx < 0 || ny < 0 || nx >= width || ny >= height) return;
        final neighbour = ny * width + nx;
        if (mask[neighbour] != 0 && visited[neighbour] == 0) {
          visited[neighbour] = 1;
          stack.add(neighbour);
        }
      }

      push(x - 1, y);
      push(x + 1, y);
      push(x, y - 1);
      push(x, y + 1);
    }
    if (count >= minPixels) {
      components.add(
        AccentComponent(
          pixelCount: count,
          centroidX: sumX / count,
          centroidY: sumY / count,
          minX: minX,
          minY: minY,
          maxX: maxX,
          maxY: maxY,
        ),
      );
    }
  }
  return components;
}

/// Multiplies two column-major 4x4 matrices: returns `a * b`.
List<double> multiplyMatrix4(List<double> a, List<double> b) {
  final out = List<double>.filled(16, 0);
  for (var col = 0; col < 4; col++) {
    for (var row = 0; row < 4; row++) {
      var sum = 0.0;
      for (var k = 0; k < 4; k++) {
        sum += a[k * 4 + row] * b[col * 4 + k];
      }
      out[col * 4 + row] = sum;
    }
  }
  return out;
}

List<double> transformPoint4(List<double> m, double x, double y, double z) {
  return <double>[
    m[0] * x + m[4] * y + m[8] * z + m[12],
    m[1] * x + m[5] * y + m[9] * z + m[13],
    m[2] * x + m[6] * y + m[10] * z + m[14],
    1.0,
  ];
}

/// CPU reference for one rigid accent box (all its vertices fully weighted to
/// one skin joint). [runtimeJointIndex] is the skeleton runtime index.
final class AccentBoxReference {
  AccentBoxReference({
    required this.runtimeJointIndex,
    required this.worldVertices,
  });
  final int runtimeJointIndex;
  final List<Vector3> worldVertices;
}

/// Independent CPU linear-blend-skinning reference for the fixture's accent
/// primitive, grouped by the single skin joint that drives each rigid box.
///
/// Uses the parsed GLB vertex positions, joint indices, weights and inverse
/// bind matrices together with each joint node's public `globalTransform`.
List<AccentBoxReference> computeAccentBoxes({
  required Node modelRoot,
  required SkeletonDefinition skeleton,
  required FixtureGlbData glb,
}) {
  Node? meshNode;
  void findMesh(Node node) {
    if (meshNode != null) return;
    if (node.skin != null) {
      meshNode = node;
      return;
    }
    for (final child in node.children) {
      findMesh(child);
    }
  }

  findMesh(modelRoot);
  final skin = meshNode?.skin;
  if (skin == null) {
    throw StateError('Model has no skinned mesh node');
  }
  final skinToRuntime = <int>[];
  final ibms = <List<double>>[];
  for (var i = 0; i < skin.joints.length; i++) {
    final joint = skin.joints[i];
    if (joint == null) throw StateError('Null skin joint at $i');
    final path = Node.getNamePath(modelRoot, joint)!.join('/');
    final runtime = skeleton.indexOfPath(path);
    if (runtime == null) {
      throw StateError('Skin joint path "$path" missing from skeleton');
    }
    skinToRuntime.add(runtime);
    ibms.add(glb.inverseBindMatrices[i]);
  }
  final accent = glb.primitives.firstWhere(
    (primitive) => primitive.materialName == 'Accent',
  );
  final groups = <int, List<int>>{};
  for (var v = 0; v < accent.vertexCount; v++) {
    var bestInfluence = 0;
    var bestWeight = -1.0;
    for (var k = 0; k < 4; k++) {
      final weight = accent.weights[v * 4 + k];
      if (weight > bestWeight) {
        bestWeight = weight;
        bestInfluence = k;
      }
    }
    if ((bestWeight - 1.0).abs() > 1e-6) {
      throw StateError('Accent vertex $v is not rigidly weighted');
    }
    final skinIndex = accent.joints[v * 4 + bestInfluence];
    final runtime = skinToRuntime[skinIndex];
    (groups[runtime] ??= <int>[]).add(v);
  }
  final boxes = <AccentBoxReference>[];
  final jointsByRuntime = <int, Node>{
    for (var runtime = 0; runtime < skeleton.jointCount; runtime++)
      runtime: findNodeByPathLoose(modelRoot, skeleton[runtime].path)!,
  };
  final sortedRuntimes = groups.keys.toList()..sort();
  for (final runtime in sortedRuntimes) {
    final jointNode = jointsByRuntime[runtime]!;
    final skinIndex = skinToRuntime.indexOf(runtime);
    final skinMatrix = multiplyMatrix4(
      List<double>.of(jointNode.globalTransform.storage),
      ibms[skinIndex],
    );
    final world = <Vector3>[];
    for (final v in groups[runtime]!) {
      final p = transformPoint4(
        skinMatrix,
        accent.positions[v * 3],
        accent.positions[v * 3 + 1],
        accent.positions[v * 3 + 2],
      );
      world.add(Vector3(p[0], p[1], p[2]));
    }
    boxes.add(
      AccentBoxReference(runtimeJointIndex: runtime, worldVertices: world),
    );
  }
  return boxes;
}

Node? findNodeByPathLoose(Node root, String path) {
  var current = root;
  for (final segment in path.split('/')) {
    Node? next;
    for (final child in current.children) {
      if (child.name == segment) {
        next = child;
        break;
      }
    }
    if (next == null) return null;
    current = next;
  }
  return current;
}

/// Screen-space bounds of a CPU-projected landmark group.
final class ProjectedBox {
  ProjectedBox({
    required this.runtimeJointIndex,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.centroidX,
    required this.centroidY,
  });

  final int runtimeJointIndex;
  final double left;
  final double top;
  final double right;
  final double bottom;
  final double centroidX;
  final double centroidY;

  double get centerX => (left + right) * 0.5;
  double get centerY => (top + bottom) * 0.5;

  Map<String, Object?> toJson() => <String, Object?>{
    'joint': runtimeJointIndex,
    'left': left,
    'top': top,
    'right': right,
    'bottom': bottom,
    'centroidX': centroidX,
    'centroidY': centroidY,
  };
}

ProjectedBox projectBox(
  AccentBoxReference box,
  Camera camera,
  SkeletonDefinition skeleton,
) {
  var minX = double.infinity;
  var minY = double.infinity;
  var maxX = double.negativeInfinity;
  var maxY = double.negativeInfinity;
  var sumX = 0.0;
  var sumY = 0.0;
  for (final world in box.worldVertices) {
    final screen = projectToPixels(camera, world);
    if (screen == null) {
      throw StateError('Landmark vertex is behind the camera');
    }
    if (screen.x < minX) minX = screen.x;
    if (screen.x > maxX) maxX = screen.x;
    if (screen.y < minY) minY = screen.y;
    if (screen.y > maxY) maxY = screen.y;
    sumX += screen.x;
    sumY += screen.y;
  }
  return ProjectedBox(
    runtimeJointIndex: box.runtimeJointIndex,
    left: minX,
    top: minY,
    right: maxX,
    bottom: maxY,
    centroidX: sumX / box.worldVertices.length,
    centroidY: sumY / box.worldVertices.length,
  );
}

/// A rendered-landmark comparison input: one instance's CPU-projected boxes.
final class InstanceBoxes {
  InstanceBoxes({required this.label, required this.boxes});
  final String label;
  final List<ProjectedBox> boxes;
}

/// Groups CPU-projected boxes whose screen bounds touch or overlap (within
/// [margin] pixels). Accent boxes that merge into one rendered silhouette
/// belong to the same cluster; the cluster's expected silhouette bounds are
/// the union of its members' bounds.
List<List<ProjectedBox>> clusterProjectedBoxes(
  List<ProjectedBox> boxes, {
  double margin = 1.0,
}) {
  final parent = List<int>.generate(boxes.length, (i) => i);
  int find(int i) {
    while (parent[i] != i) {
      parent[i] = parent[parent[i]];
      i = parent[i];
    }
    return i;
  }

  void union(int a, int b) {
    final ra = find(a);
    final rb = find(b);
    if (ra != rb) parent[rb] = ra;
  }

  for (var i = 0; i < boxes.length; i++) {
    for (var j = i + 1; j < boxes.length; j++) {
      final a = boxes[i];
      final b = boxes[j];
      final overlapX = a.left - margin <= b.right && b.left - margin <= a.right;
      final overlapY = a.top - margin <= b.bottom && b.top - margin <= a.bottom;
      if (overlapX && overlapY) union(i, j);
    }
  }
  final groups = <int, List<ProjectedBox>>{};
  for (var i = 0; i < boxes.length; i++) {
    (groups[find(i)] ??= <ProjectedBox>[]).add(boxes[i]);
  }
  final clusters = groups.values.toList()
    ..sort((a, b) {
      final ax = a.map((box) => box.left).reduce(mathMin);
      final bx = b.map((box) => box.left).reduce(mathMin);
      return ax.compareTo(bx);
    });
  return clusters;
}

double mathMin(double a, double b) => a < b ? a : b;
double mathMax(double a, double b) => a > b ? a : b;

/// One cluster's landmark measurement against a rendered accent component.
final class ClusterLandmark {
  ClusterLandmark({
    required this.instanceLabel,
    required this.jointIds,
    required this.expectedLeft,
    required this.expectedTop,
    required this.expectedRight,
    required this.expectedBottom,
    required this.rendered,
    required this.deltaLeft,
    required this.deltaTop,
    required this.deltaRight,
    required this.deltaBottom,
  });

  final String instanceLabel;
  final List<String> jointIds;
  final double expectedLeft;
  final double expectedTop;
  final double expectedRight;
  final double expectedBottom;
  final AccentComponent rendered;
  final double deltaLeft;
  final double deltaTop;
  final double deltaRight;
  final double deltaBottom;

  double get maxDelta =>
      <double>[deltaLeft, deltaTop, deltaRight, deltaBottom].reduce(mathMax);

  bool get pass => maxDelta <= 2.0;

  Map<String, Object?> toJson() => <String, Object?>{
    'instance': instanceLabel,
    'joints': jointIds,
    'expected': <String, double>{
      'left': expectedLeft,
      'top': expectedTop,
      'right': expectedRight,
      'bottom': expectedBottom,
    },
    'rendered': <String, Object?>{
      'pixelCount': rendered.pixelCount,
      'left': rendered.left,
      'top': rendered.top,
      'right': rendered.right,
      'bottom': rendered.bottom,
      'centroidX': rendered.centroidX,
      'centroidY': rendered.centroidY,
    },
    'deltasPixels': <String, double>{
      'left': deltaLeft,
      'top': deltaTop,
      'right': deltaRight,
      'bottom': deltaBottom,
      'max': maxDelta,
    },
    'pass': pass,
  };
}

/// Compares CPU-projected accent boxes of every instance to the rendered
/// accent silhouettes and returns one measurement per rendered component.
List<ClusterLandmark> measureLandmarks({
  required List<InstanceBoxes> instances,
  required List<AccentComponent> renderedComponents,
  required SkeletonDefinition skeleton,
  required double tolerancePixels,
}) {
  final allBoxes = <ProjectedBox>[];
  final boxInstance = <ProjectedBox, String>{};
  for (final instance in instances) {
    for (final box in instance.boxes) {
      allBoxes.add(box);
      boxInstance[box] = instance.label;
    }
  }
  final clusters = clusterProjectedBoxes(allBoxes);
  if (clusters.length != renderedComponents.length) {
    throw StateError(
      'Expected ${clusters.length} rendered accent component(s) matching CPU '
      'clusters, found ${renderedComponents.length}: $renderedComponents',
    );
  }
  final remaining = List<AccentComponent>.of(renderedComponents);
  final results = <ClusterLandmark>[];
  for (final cluster in clusters) {
    final left = cluster.map((box) => box.left).reduce(mathMin);
    final top = cluster.map((box) => box.top).reduce(mathMin);
    final right = cluster.map((box) => box.right).reduce(mathMax);
    final bottom = cluster.map((box) => box.bottom).reduce(mathMax);
    final centerX = (left + right) * 0.5;
    final centerY = (top + bottom) * 0.5;
    var bestIndex = 0;
    var bestDistance = double.infinity;
    for (var i = 0; i < remaining.length; i++) {
      final c = remaining[i];
      final dx = c.centroidX - centerX;
      final dy = c.centroidY - centerY;
      final distance = dx * dx + dy * dy;
      if (distance < bestDistance) {
        bestDistance = distance;
        bestIndex = i;
      }
    }
    final rendered = remaining.removeAt(bestIndex);
    final label = boxInstance[cluster.first]!;
    final joints = <String>[
      for (final box in cluster) skeleton[box.runtimeJointIndex].id,
    ];
    results.add(
      ClusterLandmark(
        instanceLabel: label,
        jointIds: joints,
        expectedLeft: left,
        expectedTop: top,
        expectedRight: right,
        expectedBottom: bottom,
        rendered: rendered,
        deltaLeft: (rendered.left - left).abs(),
        deltaTop: (rendered.top - top).abs(),
        deltaRight: (rendered.right - right).abs(),
        deltaBottom: (rendered.bottom - bottom).abs(),
      ),
    );
  }
  return results;
}

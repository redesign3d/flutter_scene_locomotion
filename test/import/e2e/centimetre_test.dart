import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

import 'support/e2e_support.dart';

void main() {
  test(
    'FBX object unit conversion preserves a metre of travel and vertical bounce',
    () async {
      final blender = resolveBlenderExecutable()!;
      final tmp = Directory.systemTemp.createTempSync('unit-bridge-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final fbx = '${tmp.path}/centimetres.fbx';
      final generated = await Process.run(blender, [
        '--background',
        '--factory-startup',
        '--python-exit-code',
        '1',
        '--python-expr',
        '''
import bpy, sys, math
from mathutils import Matrix, Vector
sys.dont_write_bytecode = True
sys.path.insert(0, ${jsonEncode('${repoRoot()}/test/import/e2e/support')})
from generate_fbx_e2e_fixtures import (clear_scene, configure_scene, create_armature,
 create_skinned_mesh, begin_action, key_location, clear_active_action, export_fbx)
clear_scene()
configure_scene(30, 1.0)
prefix = 'mixamorig:'
arm = create_armature('Rig')
mesh = create_skinned_mesh(arm)
bpy.context.view_layer.update()
mw = mesh.matrix_world.copy()
basis = Matrix.Rotation(math.pi/2, 4, 'X') @ Matrix.Scale(.01, 4)
arm.data.transform(basis.inverted())
arm.matrix_world = basis
bpy.context.view_layer.update()
mesh.matrix_world = mw
local = (basis @ arm.data.bones[prefix+'Hips'].matrix_local).to_3x3().inverted()
begin_action(arm, 'Advance')
for frame, distance, height in [(1, 0, 0), (16, .5, .15), (31, 1, 0)]:
    key_location(arm, 'Hips', frame, local @ Vector((0, -distance, height)))
clear_active_action(arm)
export_fbx(${jsonEncode(fbx)}, [arm], [mesh])
''',
      ]);
      expect(
        generated.exitCode,
        0,
        reason: '$generated ${generated.stdout} ${generated.stderr}',
      );
      final config = File('${tmp.path}/import.json')
        ..writeAsStringSync(
          jsonEncode({
            'schemaVersion': 1,
            'profile': 'mixamo',
            'skeleton': fbx,
            'animations': [fbx],
            'output': 'out',
            'clips': [
              {
                'source': fbx,
                'clipId': 'advance',
                'loop': false,
                'rootPolicy': {
                  'policy': 'inPlace',
                  'keepLateralWeightShift': false,
                },
              },
            ],
          }),
        );
      final run = await runImportCliProcess([
        '--config',
        config.path,
        '--blender',
        blender,
      ], workingDirectory: tmp.path);
      expect(run.exitCode, 0, reason: run.toString());
      dynamic read(String path) =>
          jsonDecode(File('${tmp.path}/out/$path').readAsStringSync());
      final meta = read('library.json')['clips'].single['metadata'];
      final root = meta['rootMotion'];
      expect(root['cycleDisplacement'][2], closeTo(1, .0001));
      expect(root['startTranslation'][1], closeTo(1, .0001));
      final opened = await openMotionLibrary('${tmp.path}/out');
      final lease = await opened.library.acquire('advance');
      final peak = sampleClip(
        lease.clip,
        opened.skeleton,
        lease.clip.duration * .5,
      );
      expect(peak.translations[1], closeTo(1.15, .001));
      expect(peak.translations[2], closeTo(0, .001));
      lease.release();
      opened.library.dispose();
      final hips = read('skeleton.json')['joints'][0];
      expect(hips['restScale'], everyElement(closeTo(1, .0001)));
      expect(hips['restTranslation'][1], closeTo(1, .0001));
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

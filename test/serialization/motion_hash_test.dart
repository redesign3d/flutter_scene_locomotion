import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene_locomotion/src/serialization/motion_hash.dart';

void main() {
  group('motion_hash', () {
    test('matches NIST SHA-256 vectors', () {
      expect(
        motionSha256Hex(utf8.encode('')),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        motionSha256Hex(utf8.encode('abc')),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        motionSha256Hex(
          utf8.encode(
            'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq',
          ),
        ),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );
      expect(
        motionSha256Hex(List<int>.filled(1000000, 0x61)),
        'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0',
      );
    });

    test('zeroed-range digest equals hashing the manually zeroed copy', () {
      final source = Uint8List.fromList(
        List<int>.generate(200, (index) => (index * 17 + 3) & 0xff),
      );
      final manual = Uint8List.fromList(source);
      manual.fillRange(40, 72, 0);
      expect(
        motionSha256HexWithZeroedRange(source, 40, 32),
        motionSha256Hex(manual),
      );
      expect(
        motionSha256HexWithZeroedRange(source, 40, 32),
        isNot(motionSha256Hex(source)),
      );
      expect(
        motionSha256BytesWithZeroedRange(source, 40, 32),
        Uint8List.fromList(motionSha256Bytes(manual)),
      );
    });

    test('streaming chunks produce the same digest as one buffer', () {
      final payload = utf8.encode('SLMOTION deterministic content');
      final streaming = MotionSha256();
      streaming.add(payload.sublist(0, 3));
      streaming.add(payload.sublist(3, 17));
      streaming.add(payload.sublist(17));
      expect(streaming.closeHex(), motionSha256Hex(payload));
    });
  });
}

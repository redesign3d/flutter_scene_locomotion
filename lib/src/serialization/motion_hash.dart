import 'dart:convert';
import 'dart:typed_data';

const int _mask32 = 0xffffffff;
const int _wordBase = 0x100000000;

const List<int> _roundConstants = <int>[
  0x428a2f98,
  0x71374491,
  0xb5c0fbcf,
  0xe9b5dba5,
  0x3956c25b,
  0x59f111f1,
  0x923f82a4,
  0xab1c5ed5,
  0xd807aa98,
  0x12835b01,
  0x243185be,
  0x550c7dc3,
  0x72be5d74,
  0x80deb1fe,
  0x9bdc06a7,
  0xc19bf174,
  0xe49b69c1,
  0xefbe4786,
  0x0fc19dc6,
  0x240ca1cc,
  0x2de92c6f,
  0x4a7484aa,
  0x5cb0a9dc,
  0x76f988da,
  0x983e5152,
  0xa831c66d,
  0xb00327c8,
  0xbf597fc7,
  0xc6e00bf3,
  0xd5a79147,
  0x06ca6351,
  0x14292967,
  0x27b70a85,
  0x2e1b2138,
  0x4d2c6dfc,
  0x53380d13,
  0x650a7354,
  0x766a0abb,
  0x81c2c92e,
  0x92722c85,
  0xa2bfe8a1,
  0xa81a664b,
  0xc24b8b70,
  0xc76c51a3,
  0xd192e819,
  0xd6990624,
  0xf40e3585,
  0x106aa070,
  0x19a4c116,
  0x1e376c08,
  0x2748774c,
  0x34b0bcb5,
  0x391c0cb3,
  0x4ed8aa4a,
  0x5b9cca4f,
  0x682e6ff3,
  0x748f82ee,
  0x78a5636f,
  0x84c87814,
  0x8cc70208,
  0x90befffa,
  0xa4506ceb,
  0xbef9a3f7,
  0xc67178f2,
];

int _rotr(int value, int bits) {
  final v = value & _mask32;
  return ((v >>> bits) | (v << (32 - bits))) & _mask32;
}

/// Minimal SHA-256 implementation so deterministic content identifiers do not
/// depend on a direct package dependency.
final class MotionSha256 {
  final List<int> _state = <int>[
    0x6a09e667,
    0xbb67ae85,
    0x3c6ef372,
    0xa54ff53a,
    0x510e527f,
    0x9b05688c,
    0x1f83d9ab,
    0x5be0cd19,
  ];
  final Uint8List _block = Uint8List(64);
  final Uint32List _words = Uint32List(64);
  int _blockLength = 0;
  int _totalBytes = 0;
  bool _closed = false;

  void add(List<int> data) {
    if (_closed) {
      throw StateError('SHA-256 digest already closed');
    }
    _totalBytes += data.length;
    _addRaw(data);
  }

  void _addRaw(List<int> data) {
    var offset = 0;
    if (_blockLength > 0) {
      final take = data.length < 64 - _blockLength
          ? data.length
          : 64 - _blockLength;
      _block.setRange(_blockLength, _blockLength + take, data);
      _blockLength += take;
      offset = take;
      if (_blockLength == 64) {
        _compress(_block);
        _blockLength = 0;
      }
    }
    while (data.length - offset >= 64) {
      _compressRange(data, offset);
      offset += 64;
    }
    if (offset < data.length) {
      final remaining = data.length - offset;
      _block.setRange(0, remaining, data, offset);
      _blockLength = remaining;
    }
  }

  Uint8List close() {
    if (_closed) {
      throw StateError('SHA-256 digest already closed');
    }
    _closed = true;
    // Write the 64-bit bit length as two big-endian 32-bit words so the hash
    // is web-safe: dart2js rejects ByteData.setUint64 and literals > 2^53.
    final bitLength = _totalBytes * 8;
    final bitLengthHigh = bitLength ~/ _wordBase;
    final bitLengthLow = bitLength - bitLengthHigh * _wordBase;
    final tail = BytesBuilder(copy: false)
      ..add(<int>[0x80])
      ..add(Uint8List((56 - (_totalBytes + 1) % 64) % 64));
    final lengthBytes = ByteData(8)
      ..setUint32(0, bitLengthHigh, Endian.big)
      ..setUint32(4, bitLengthLow, Endian.big);
    tail.add(lengthBytes.buffer.asUint8List());
    _addRaw(tail.takeBytes());
    final out = Uint8List(32);
    final view = ByteData.sublistView(out);
    for (var i = 0; i < 8; i++) {
      view.setUint32(i * 4, _state[i] & _mask32, Endian.big);
    }
    return out;
  }

  String closeHex() {
    final bytes = close();
    final out = StringBuffer();
    for (final byte in bytes) {
      out.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return out.toString();
  }

  void _compressRange(List<int> data, int offset) {
    _block.setRange(0, 64, data, offset);
    _compress(_block);
  }

  void _compress(Uint8List block) {
    for (var i = 0; i < 16; i++) {
      final o = i * 4;
      _words[i] =
          (block[o] << 24) |
          (block[o + 1] << 16) |
          (block[o + 2] << 8) |
          block[o + 3];
    }
    for (var i = 16; i < 64; i++) {
      final w15 = _words[i - 15];
      final w2 = _words[i - 2];
      final s0 = (_rotr(w15, 7) ^ _rotr(w15, 18) ^ (w15 >>> 3)) & _mask32;
      final s1 = (_rotr(w2, 17) ^ _rotr(w2, 19) ^ (w2 >>> 10)) & _mask32;
      _words[i] = (_words[i - 16] + s0 + _words[i - 7] + s1) & _mask32;
    }
    var a = _state[0];
    var b = _state[1];
    var c = _state[2];
    var d = _state[3];
    var e = _state[4];
    var f = _state[5];
    var g = _state[6];
    var h = _state[7];
    for (var i = 0; i < 64; i++) {
      final s1 = (_rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25)) & _mask32;
      final ch = ((e & f) ^ ((e ^ _mask32) & g)) & _mask32;
      final temp1 = (h + s1 + ch + _roundConstants[i] + _words[i]) & _mask32;
      final s0 = (_rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22)) & _mask32;
      final maj = ((a & b) ^ (a & c) ^ (b & c)) & _mask32;
      final temp2 = (s0 + maj) & _mask32;
      h = g;
      g = f;
      f = e;
      e = (d + temp1) & _mask32;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & _mask32;
    }
    _state[0] = (_state[0] + a) & _mask32;
    _state[1] = (_state[1] + b) & _mask32;
    _state[2] = (_state[2] + c) & _mask32;
    _state[3] = (_state[3] + d) & _mask32;
    _state[4] = (_state[4] + e) & _mask32;
    _state[5] = (_state[5] + f) & _mask32;
    _state[6] = (_state[6] + g) & _mask32;
    _state[7] = (_state[7] + h) & _mask32;
  }
}

String motionSha256Hex(List<int> bytes) =>
    (MotionSha256()..add(bytes)).closeHex();

Uint8List motionSha256Bytes(List<int> bytes) =>
    (MotionSha256()..add(bytes)).close();

Uint8List motionSha256BytesWithZeroedRange(
  Uint8List bytes,
  int zeroOffset,
  int zeroLength,
) {
  final hasher = MotionSha256();
  if (zeroOffset > 0) {
    hasher.add(Uint8List.sublistView(bytes, 0, zeroOffset));
  }
  hasher.add(Uint8List(zeroLength));
  if (zeroOffset + zeroLength < bytes.length) {
    hasher.add(Uint8List.sublistView(bytes, zeroOffset + zeroLength));
  }
  return hasher.close();
}

String motionSha256HexWithZeroedRange(
  Uint8List bytes,
  int zeroOffset,
  int zeroLength,
) => motionHex(motionSha256BytesWithZeroedRange(bytes, zeroOffset, zeroLength));

String motionHex(List<int> bytes) {
  final out = StringBuffer();
  for (final byte in bytes) {
    out.write(byte.toRadixString(16).padLeft(2, '0'));
  }
  return out.toString();
}

List<int> motionUtf8(String value) => utf8.encode(value);

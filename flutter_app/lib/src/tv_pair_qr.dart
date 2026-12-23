import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';

/// QR Model 2, version 6-L, byte mode. This one symbol size covers the pairing
/// URLs we use without sending the code or the server address to a third party.
List<List<bool>>? tvPairQrModules(String url) {
  final bytes = utf8.encode(url);
  if (bytes.isEmpty || bytes.length > 134) return null;
  const width = 41;
  const dataBlockSize = 68;
  const correctionSize = 18;
  final modules = List.generate(width, (_) => List<bool?>.filled(width, null));
  void place(int x, int y, bool black) {
    if (x >= 0 && x < width && y >= 0 && y < width) modules[y][x] = black;
  }

  for (final (x, y) in [(3, 3), (width - 4, 3), (3, width - 4)]) {
    for (int dy = -4; dy <= 4; dy++) {
      for (int dx = -4; dx <= 4; dx++) {
        final distance = math.max(dx.abs(), dy.abs());
        place(x + dx, y + dy, distance != 2 && distance != 4);
      }
    }
  }
  for (int i = 8; i < width - 8; i++) {
    place(i, 6, i.isEven);
    place(6, i, i.isEven);
  }
  for (int dy = -2; dy <= 2; dy++) {
    for (int dx = -2; dx <= 2; dx++) {
      place(34 + dx, 34 + dy, math.max(dx.abs(), dy.abs()) != 1);
    }
  }

  // Error-correction level L, mask 0 (BCH-encoded and XOR-masked format bits).
  const format = 0x77c4;
  bool formatBit(int i) => (format >> i) & 1 == 1;
  for (int i = 0; i < 8; i++) {
    place(8, i < 6 ? i : i + 1, formatBit(i));
    place(width - 1 - i, 8, formatBit(i));
  }
  for (int i = 8; i < 15; i++) {
    place(i == 8 ? 7 : 14 - i, 8, formatBit(i));
    place(8, width - 15 + i, formatBit(i));
  }
  place(8, width - 8, true);

  final bits = <int>[];
  void append(int value, int count) {
    for (int i = count - 1; i >= 0; i--) {
      bits.add((value >> i) & 1);
    }
  }
  append(4, 4);
  append(bytes.length, 8);
  for (final byte in bytes) { append(byte, 8); }
  append(0, 4);
  final data = <int>[];
  for (int i = 0; i < bits.length; i += 8) {
    data.add(bits.skip(i).take(8).fold(0, (word, bit) => word << 1 | bit));
  }
  for (int i = 0; data.length < dataBlockSize * 2; i++) {
    data.add(i.isEven ? 0xec : 0x11);
  }
  final first = data.sublist(0, dataBlockSize);
  final second = data.sublist(dataBlockSize);
  final firstCorrection = _errorCorrection(first, correctionSize);
  final secondCorrection = _errorCorrection(second, correctionSize);
  final words = [
    for (int i = 0; i < dataBlockSize; i++) ...[first[i], second[i]],
    for (int i = 0; i < correctionSize; i++) ...[firstCorrection[i], secondCorrection[i]],
  ];

  int bit = 0;
  bool up = true;
  for (int right = width - 1; right > 0; right -= 2) {
    if (right == 6) right--;
    for (int row = 0; row < width; row++) {
      final y = up ? width - 1 - row : row;
      for (int x = right; x >= right - 1; x--) {
        if (modules[y][x] != null) continue;
        final on = bit < words.length * 8 && (words[bit ~/ 8] >> (7 - bit % 8)) & 1 == 1;
        modules[y][x] = on != (x + y).isEven;
        bit++;
      }
    }
    up = !up;
  }
  return [for (final row in modules) [for (final pixel in row) pixel ?? false]];
}

int _multiply(int x, int y) {
  int product = 0;
  while (y != 0) {
    if (y.isOdd) product ^= x;
    x <<= 1;
    if (x >= 256) x ^= 0x11d;
    y >>= 1;
  }
  return product;
}

List<int> _errorCorrection(List<int> input, int count) {
  var generator = [1];
  var root = 1;
  for (int i = 0; i < count; i++) {
    final next = List<int>.filled(generator.length + 1, 0);
    for (int j = 0; j < generator.length; j++) {
      next[j] ^= generator[j];
      next[j + 1] ^= _multiply(generator[j], root);
    }
    generator = next;
    root = _multiply(root, 2);
  }
  final remainder = [...input, ...List<int>.filled(count, 0)];
  for (int i = 0; i < input.length; i++) {
    final factor = remainder[i];
    for (int j = 0; j < generator.length; j++) {
      remainder[i + j] ^= _multiply(generator[j], factor);
    }
  }
  return remainder.sublist(input.length);
}

class TvPairQrPainter extends CustomPainter {
  const TvPairQrPainter(this.modules);
  final List<List<bool>> modules;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final scale = (size.shortestSide / (modules.length + 8)).floorToDouble();
    final origin = (size.shortestSide - scale * modules.length) / 2;
    final black = Paint()..color = Colors.black;
    for (int y = 0; y < modules.length; y++) {
      for (int x = 0; x < modules.length; x++) {
        if (modules[y][x]) {
          canvas.drawRect(Rect.fromLTWH(origin + x * scale, origin + y * scale, scale, scale), black);
        }
      }
    }
  }

  @override
  bool shouldRepaint(TvPairQrPainter oldDelegate) => oldDelegate.modules != modules;
}

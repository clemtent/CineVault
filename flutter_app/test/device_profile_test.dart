import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cinevault/src/responsive.dart';

void main() {
  testWidgets('TV lente : le lancement reste borné, le profil tardif corrige le format', (tester) async {
    final response = Completer<Map<String, Object>>();
    var calls = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('cinevault/device'), (call) { calls++; return response.future; });
    final first = DeviceProfile.load(), second = DeviceProfile.load();
    await tester.pump(const Duration(milliseconds: 801));
    await first; await second;
    expect(calls, 1);
    expect(DeviceProfile.loaded, isFalse);
    response.complete({'isTv': true, 'touchscreen': false, 'lowRam': true});
    await tester.pump();
    expect(DeviceProfile.isTvFor(960, 540), isTrue);
    expect(DeviceProfile.changes.value, 1);
    expect(DeviceProfile.lowRam, isTrue);
    await DeviceProfile.load();
    expect(calls, 1);
  });
}

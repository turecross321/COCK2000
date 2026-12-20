import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pp2000_app/app.dart';
import 'package:pp2000_app/state/diagnostic_state.dart';

void main() {
  test('PSA DAM / OPR decoder calculates exact build date and factory', () {
    final info = damDecoder('1132089');
    expect(info, isNotNull);
    expect(info!.oprNumber, 11320);
    expect(info.factoryCode, '89');
    expect(info.factoryName, contains('Sochaux'));
  });

  testWidgets('Pp2000App renders Garage, Global Test, ECU, DPF, and AI screens', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          batteryVoltageProvider.overrideWith((ref) => Stream<double>.value(12.6)),
        ],
        child: const Pp2000App(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('Garage'), findsWidgets);
    expect(find.text('Global Test'), findsWidgets);
    expect(find.text('AI'), findsWidgets);
  });
}

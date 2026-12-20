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

  testWidgets('COCK2000 boots cleanly in normal mode without fake data badge', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          fakeDataModeProvider.overrideWith((ref) => false),
          batteryVoltageProvider.overrideWith((ref) => Stream<double>.value(12.6)),
        ],
        child: const Pp2000App(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('COCK2000'), findsOneWidget);
    expect(find.text('FAKE DATA'), findsNothing);
    expect(find.text('Adapters'), findsWidgets);
  });

  testWidgets('COCK2000 boots populated in --fake-data mode and drills down Garage -> Computers', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          fakeDataModeProvider.overrideWith((ref) => true),
          batteryVoltageProvider.overrideWith((ref) => Stream<double>.value(12.6)),
        ],
        child: const Pp2000App(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('COCK2000'), findsOneWidget);
    expect(find.text('FAKE DATA'), findsOneWidget);
    expect(find.text('Garage'), findsWidgets);
    expect(find.text('Add Car'), findsOneWidget);

    // Tap first car in Garage -> opens Computers menu with Full Scan + big computer cards
    await tester.tap(find.textContaining('308').first);
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('Full Scan'), findsOneWidget);
    expect(find.textContaining('All Computers'), findsOneWidget);
  });
}

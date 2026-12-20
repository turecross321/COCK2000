import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'state/diagnostic_state.dart';

/// Compile-time flag for mobile builds:
/// `flutter run --dart-define=FAKE_DATA=true`
const bool _kCompileFakeData =
    bool.fromEnvironment('FAKE_DATA', defaultValue: false);

bool _resolveFakeDataFlag(List<String> args) {
  if (_kCompileFakeData) return true;

  for (final arg in args) {
    final normalized = arg.trim().toLowerCase();
    if (normalized == '--fake-data' ||
        normalized == '--demo' ||
        normalized == '--mock' ||
        normalized == '-f') {
      return true;
    }
  }

  if (!kIsWeb) {
    final envVal = Platform.environment['COCK2000_FAKE_DATA']?.toLowerCase();
    if (envVal == '1' || envVal == 'true' || envVal == 'yes') {
      return true;
    }
  }

  return false;
}

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  final fakeData = _resolveFakeDataFlag(args);

  runApp(
    ProviderScope(
      overrides: [
        fakeDataModeProvider.overrideWith((ref) => fakeData),
      ],
      child: const Pp2000App(),
    ),
  );
}

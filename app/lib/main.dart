import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'services/cli_control_server.dart';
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

/// Returns the local CLI-control HTTP port when started with `--cli-control`,
/// `--control-port <port>`, or `COCK2000_CLI_CONTROL=1`.
int? _resolveCliControlPort(List<String> args) {
  int? port;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i].trim().toLowerCase();
    if (arg == '--cli-control' || arg == '--remote-control') {
      port ??= 7338;
    } else if (arg == '--control-port' && i + 1 < args.length) {
      port = int.tryParse(args[i + 1]) ?? 7338;
    } else if (arg.startsWith('--control-port=')) {
      port = int.tryParse(arg.substring('--control-port='.length)) ?? 7338;
    }
  }
  if (port == null && !kIsWeb) {
    final envVal = Platform.environment['COCK2000_CLI_CONTROL']?.toLowerCase();
    if (envVal == '1' || envVal == 'true' || envVal == 'yes') {
      port = int.tryParse(Platform.environment['COCK2000_CONTROL_PORT'] ?? '') ??
          7338;
    }
  }
  return port;
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final fakeData = _resolveFakeDataFlag(args);
  final requestedPort = _resolveCliControlPort(args);

  final container = ProviderContainer(
    overrides: [
      fakeDataModeProvider.overrideWith((ref) => fakeData),
    ],
  );

  if (requestedPort != null) {
    try {
      final server = CliControlServer(
        container: container,
        port: requestedPort,
      );
      final boundPort = await server.start();
      container.read(cliControlPortProvider.notifier).state = boundPort;
    } catch (_) {
      // Port busy — still boot the UI cleanly
    }
  }

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const Pp2000App(),
    ),
  );
}

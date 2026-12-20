import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'shell/app_shell.dart';
import 'state/diagnostic_state.dart';
import 'theme/workshop_theme.dart';

class Pp2000App extends ConsumerWidget {
  const Pp2000App({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);

    return MaterialApp(
      title: 'COCK2000 · CAN & OBD Communication Kit',
      debugShowCheckedModeBanner: false,
      theme: WorkshopTheme.daylightHighContrast(),
      darkTheme: WorkshopTheme.garageDark(),
      themeMode: themeMode,
      home: const AppShell(),
    );
  }
}

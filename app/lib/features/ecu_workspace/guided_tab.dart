import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

@immutable
class _GuidedStep {
  final String title;
  final String instruction;
  final String udsCommandHex;
  final String udsNote;
  final bool showLivePidChecks;

  const _GuidedStep({
    required this.title,
    required this.instruction,
    required this.udsCommandHex,
    required this.udsNote,
    this.showLivePidChecks = false,
  });
}

@immutable
class _GuidedProcedure {
  final String id;
  final String title;
  final String targetEcu;
  final String legacyTreeRef;
  final String estimatedDuration;
  final IconData icon;
  final List<_GuidedStep> steps;

  const _GuidedProcedure({
    required this.id,
    required this.title,
    required this.targetEcu,
    required this.legacyTreeRef,
    required this.estimatedDuration,
    required this.icon,
    required this.steps,
  });
}

const List<_GuidedProcedure> _guidedProcedures = [
  _GuidedProcedure(
    id: 'service_reset',
    title: 'Service Interval Reset',
    targetEcu: 'BSI2004 / COMBINE',
    legacyTreeRef: 'IPSA: BSI_MAINT_RESET.s',
    estimatedDuration: '~1 min',
    icon: Icons.build_circle_outlined,
    steps: [
      _GuidedStep(
        title: 'Verify Ignition & Battery',
        instruction:
            'Ensure ignition (+APC) is ON, engine is stopped, and battery voltage is above 12.0 V before opening extended diagnostic session.',
        udsCommandHex: '10 C0',
        udsNote: 'StartDiagnosticSession (BSI2004 Maintenance)',
        showLivePidChecks: true,
      ),
      _GuidedStep(
        title: 'Read Current Maintenance Counter',
        instruction:
            'Query BSI2004 maintenance distance and time remaining counters (Zone 0x21 90) to confirm pre-reset values.',
        udsCommandHex: '21 90',
        udsNote: 'Read Maintenance Counter (20,000 km / 12 mo)',
      ),
      _GuidedStep(
        title: 'Reset Maintenance Distance & Date',
        instruction:
            'Write zeroed oil-change interval counter to BSI2004 and synchronize COMBINE instrument cluster service wrench.',
        udsCommandHex: '31 B1 01',
        udsNote: 'StartRoutine: Reset Service Interval Counter',
      ),
      _GuidedStep(
        title: 'Verify Cluster & Exit Session',
        instruction:
            'Confirm instrument cluster now displays full 20,000 km interval and close diagnostic session cleanly.',
        udsCommandHex: '10 81',
        udsNote: 'Return to Default Session — Complete',
      ),
    ],
  ),
  _GuidedProcedure(
    id: 'throttle_relearn',
    title: 'Throttle Body Re-learn',
    targetEcu: 'EDC16C34 / Engine',
    legacyTreeRef: 'IPSA: INJ_THROTTLE_APP.s',
    estimatedDuration: '~2 min',
    icon: Icons.speed_outlined,
    steps: [
      _GuidedStep(
        title: 'Check Thermal & Electrical Preconditions',
        instruction:
            'Engine OFF, ignition ON, accelerator pedal fully released. Verify battery voltage >= 12.2 V and coolant sensor plausible.',
        udsCommandHex: '10 03',
        udsNote: 'Extended Diagnostic Session (Engine ECU)',
        showLivePidChecks: true,
      ),
      _GuidedStep(
        title: 'Clear Previous Auto-Adaptives',
        instruction:
            'Erase stored motorized throttle / air doser end-stop offset values from engine ECU EEPROM.',
        udsCommandHex: '31 A4 00',
        udsNote: 'Erase Throttle End-Stop Adaptives',
      ),
      _GuidedStep(
        title: 'Sweep Min / Max End-Stops',
        instruction:
            'ECU commands motorized butterfly from closed stop (0%) to wide-open stop (100%). Do NOT touch accelerator pedal.',
        udsCommandHex: '31 A4 01',
        udsNote: 'Learn Low & High Mechanical Stops',
        showLivePidChecks: true,
      ),
      _GuidedStep(
        title: 'Ignition Cycle & Verify',
        instruction:
            'Switch ignition OFF for 15 seconds to commit EEPROM adaptives, then switch back ON to verify zero throttle DTCs.',
        udsCommandHex: '31 A4 02',
        udsNote: 'Commit Adaptives & Verify Status OK',
      ),
    ],
  ),
  _GuidedProcedure(
    id: 'battery_bms',
    title: 'Battery Replacement BMS Registration',
    targetEcu: 'BSI2004 / BECB',
    legacyTreeRef: 'IPSA: BSI_BECB_INIT.s',
    estimatedDuration: '~2 min',
    icon: Icons.battery_charging_full_rounded,
    steps: [
      _GuidedStep(
        title: 'Inspect New Battery Voltage & Type',
        instruction:
            'Confirm replacement battery (EFB / AGM 70Ah 720A) is installed cleanly and resting voltage is stable.',
        udsCommandHex: '22 F1 90',
        udsNote: 'Read Battery Charge Status Unit (BECB)',
        showLivePidChecks: true,
      ),
      _GuidedStep(
        title: 'Reset State-of-Charge (SoC) History',
        instruction:
            'Clear aged internal resistance and charge-cycle counters in BSI2004 / BECB so Stop&Start re-enables properly.',
        udsCommandHex: '31 C2 01',
        udsNote: 'Reset Battery Aging & SoC Counter',
      ),
      _GuidedStep(
        title: 'Configure Nominal Capacity',
        instruction:
            'Write nominal battery capacity (70 Ah) and technology profile to BSI energy management zone.',
        udsCommandHex: '2E 21 44 46',
        udsNote: 'Write Battery Capacity Profile (70Ah)',
      ),
      _GuidedStep(
        title: 'Finalize & Calibrate Sleep Wake',
        instruction:
            'Complete BECB registration. Lock vehicle for 4 hours overnight to allow full open-circuit voltage calibration.',
        udsCommandHex: '10 01',
        udsNote: 'Close Extended Session — Registration Saved',
      ),
    ],
  ),
  _GuidedProcedure(
    id: 'dpf_regen_checklist',
    title: 'DPF Forced Regeneration Checklist',
    targetEcu: 'EDC16C34 / ADDGO3',
    legacyTreeRef: 'IPSA: FAP_REGEN_STAT.s',
    estimatedDuration: '~15 min',
    icon: Icons.local_fire_department_outlined,
    steps: [
      _GuidedStep(
        title: 'Safety & Environment Checks',
        instruction:
            'Park outdoors away from dry grass or flammable surfaces. Handbrake engaged, gearbox in Neutral, bonnet closed, fuel > 1/4 tank.',
        udsCommandHex: '21 D2',
        udsNote: 'Read DPF Soot Mass & Differential Pressure',
        showLivePidChecks: true,
      ),
      _GuidedStep(
        title: 'Engine Warm-Up Verification',
        instruction:
            'Start engine and verify coolant temperature >= 65 °C and zero glow-plug or differential-pressure sensor hard faults.',
        udsCommandHex: '21 C2',
        udsNote: 'Verify Coolant Temp & Pre-Regen PIDs',
        showLivePidChecks: true,
      ),
      _GuidedStep(
        title: 'Active Stationary Regeneration',
        instruction:
            'ECU raises engine speed to ~3,000 rpm and post-injects fuel to raise exhaust temperature > 580 °C. Do NOT touch pedals.',
        udsCommandHex: '31 B4 01',
        udsNote: 'StartRoutine: Forced Stationary DPF Regen',
        showLivePidChecks: true,
      ),
      _GuidedStep(
        title: 'Cool-Down & Post-Regen Verification',
        instruction:
            'Allow engine to idle for 2 minutes while exhaust cools below 350 °C, then confirm soot mass < 3 g.',
        udsCommandHex: '31 B4 02',
        udsNote: 'StopRoutine: Verify Soot Cleared',
        showLivePidChecks: true,
      ),
    ],
  ),
];

final _selectedProcedureIdProvider =
    StateProvider<String>((ref) => _guidedProcedures.first.id);
final _guidedStepIndexProvider = StateProvider<int>((ref) => 0);
final _guidedCompletedProvider = StateProvider<bool>((ref) => false);

class GuidedTab extends ConsumerWidget {
  const GuidedTab({super.key});

  void _logStepCommand(WidgetRef ref, _GuidedProcedure proc, _GuidedStep step) {
    final ecu = ref.read(selectedEcuProvider);
    final channel = ecu != null
        ? '0x${ecu.txId.toRadixString(16).toUpperCase()}'
        : '0x752';
    ref.read(busActivityProvider.notifier).pulseTxRx();
    ref.read(busLogsProvider.notifier).addFrame(
          BusLogFrame(
            timestamp: DateTime.now(),
            direction: 'TX',
            layer: 'KWP',
            channel: channel,
            payloadHex: step.udsCommandHex,
            decodedNote: '${proc.title}: ${step.udsNote}',
          ),
        );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wc = context.workshopColors;
    final selectedId = ref.watch(_selectedProcedureIdProvider);
    final stepIndex = ref.watch(_guidedStepIndexProvider);
    final isCompleted = ref.watch(_guidedCompletedProvider);
    final voltage = ref.watch(batteryVoltageProvider).valueOrNull ?? 12.6;
    final pids = ref.watch(livePidsProvider);
    final dpf = ref.watch(dpfStatusProvider);

    final proc = _guidedProcedures.firstWhere(
      (p) => p.id == selectedId,
      orElse: () => _guidedProcedures.first,
    );
    final clampedStep = stepIndex.clamp(0, proc.steps.length - 1);

    LivePid? findPid(String id) {
      for (final p in pids) {
        if (p.id == id) return p;
      }
      return null;
    }

    final rpmPid = findPid('rpm');
    final coolantPid = findPid('coolant_temp');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Procedure Catalog Selector Strip
        SizedBox(
          height: 54,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: _guidedProcedures.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (context, index) {
              final item = _guidedProcedures[index];
              final selected = item.id == proc.id;
              return ChoiceChip(
                avatar: Icon(
                  item.icon,
                  size: 16,
                  color: selected ? wc.accentCobalt : wc.textSecondary,
                ),
                label: Text(item.title),
                selected: selected,
                onSelected: (_) {
                  ref.read(_selectedProcedureIdProvider.notifier).state =
                      item.id;
                  ref.read(_guidedStepIndexProvider.notifier).state = 0;
                  ref.read(_guidedCompletedProvider.notifier).state = false;
                },
              );
            },
          ),
        ),
        const SizedBox(height: 10),

        // Procedure Header + Safe Abort
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: wc.surfaceCard,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: wc.borderSubtle),
          ),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(proc.icon, size: 19, color: wc.accentCobalt),
                      const SizedBox(width: 8),
                      Text(
                        proc.title,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '${proc.targetEcu} · ${proc.legacyTreeRef} · Est. ${proc.estimatedDuration}',
                    style: monoStyle(fontSize: 11.5, color: wc.textSecondary),
                  ),
                ],
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: wc.statusFault,
                  side: BorderSide(
                    color: wc.statusFault.withValues(alpha: 0.6),
                  ),
                ),
                onPressed: () {
                  if (proc.id == 'dpf_regen_checklist' && dpf.regenActive) {
                    ref.read(dpfStatusProvider.notifier).stopRegen();
                  }
                  ref.read(_guidedStepIndexProvider.notifier).state = 0;
                  ref.read(_guidedCompletedProvider.notifier).state = false;
                  ref.read(busActivityProvider.notifier).pulseTxRx();
                  ref.read(busLogsProvider.notifier).addFrame(
                        BusLogFrame(
                          timestamp: DateTime.now(),
                          direction: 'TX',
                          layer: 'KWP',
                          channel: '0x752',
                          payloadHex: '10 81',
                          decodedNote:
                              'Safe Abort (${proc.title}) — Returned ECU to Default Session',
                        ),
                      );
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        'Safely aborted "${proc.title}" and restored default ECU session.',
                      ),
                    ),
                  );
                },
                icon: const Icon(Icons.cancel_outlined, size: 17),
                label: const Text('Abort Safely'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Completion Banner if finished
        if (isCompleted) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: wc.statusOkBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: wc.statusOk.withValues(alpha: 0.55)),
            ),
            child: Row(
              children: [
                Icon(Icons.check_circle_outline, size: 22, color: wc.statusOk),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Procedure "${proc.title}" completed successfully. All ECU sessions closed cleanly.',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: wc.textPrimary,
                    ),
                  ),
                ),
                OutlinedButton(
                  onPressed: () {
                    ref.read(_guidedStepIndexProvider.notifier).state = 0;
                    ref.read(_guidedCompletedProvider.notifier).state = false;
                  },
                  child: const Text('Run Again'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],

        // Linear Stepper Replacing Legacy IPSA / PP2000 Popups
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: wc.surfaceCard,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: wc.borderSubtle),
            ),
            child: Stepper(
              currentStep: clampedStep,
              onStepTapped: (idx) {
                ref.read(_guidedStepIndexProvider.notifier).state = idx;
              },
              controlsBuilder: (context, details) {
                final isLast = clampedStep == proc.steps.length - 1;
                return Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: () {
                          final step = proc.steps[clampedStep];
                          _logStepCommand(ref, proc, step);
                          if (proc.id == 'dpf_regen_checklist' &&
                              clampedStep == 2 &&
                              !dpf.regenActive) {
                            ref
                                .read(dpfStatusProvider.notifier)
                                .startForcedRegen();
                          }
                          if (isLast) {
                            if (proc.id == 'dpf_regen_checklist' &&
                                dpf.regenActive) {
                              ref.read(dpfStatusProvider.notifier).stopRegen();
                            }
                            ref.read(_guidedCompletedProvider.notifier).state =
                                true;
                          } else {
                            ref.read(_guidedStepIndexProvider.notifier).state =
                                clampedStep + 1;
                          }
                        },
                        icon: Icon(
                          isLast
                              ? Icons.check_rounded
                              : Icons.play_arrow_rounded,
                          size: 18,
                        ),
                        label: Text(
                          isLast ? 'Finish Procedure' : 'Execute & Continue',
                        ),
                      ),
                      if (clampedStep > 0)
                        OutlinedButton(
                          onPressed: () {
                            ref.read(_guidedStepIndexProvider.notifier).state =
                                clampedStep - 1;
                          },
                          child: const Text('Previous Step'),
                        ),
                    ],
                  ),
                );
              },
              steps: [
                for (int i = 0; i < proc.steps.length; i++)
                  Step(
                    isActive: i == clampedStep,
                    state: isCompleted || i < clampedStep
                        ? StepState.complete
                        : (i == clampedStep
                            ? StepState.editing
                            : StepState.indexed),
                    title: Text(
                      proc.steps[i].title,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      'UDS/KWP: ${proc.steps[i].udsCommandHex} · ${proc.steps[i].udsNote}',
                      style: monoStyle(fontSize: 11, color: wc.textSecondary),
                    ),
                    content: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          proc.steps[i].instruction,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                        if (proc.steps[i].showLivePidChecks) ...[
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: wc.surfaceInset,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: wc.borderSubtle),
                            ),
                            child: Wrap(
                              spacing: 16,
                              runSpacing: 8,
                              children: [
                                _LivePidMiniTile(
                                  label: 'Battery +BAT',
                                  value: '${voltage.toStringAsFixed(2)} V',
                                  ok: voltage >= 12.0,
                                ),
                                if (coolantPid != null)
                                  _LivePidMiniTile(
                                    label: 'Coolant Temp',
                                    value:
                                        '${coolantPid.value.toStringAsFixed(1)} ${coolantPid.unit}',
                                    ok: coolantPid.value >= 65.0,
                                  ),
                                if (rpmPid != null)
                                  _LivePidMiniTile(
                                    label: 'Engine Speed',
                                    value:
                                        '${rpmPid.value.toStringAsFixed(0)} ${rpmPid.unit}',
                                    ok: true,
                                  ),
                                if (proc.id == 'dpf_regen_checklist') ...[
                                  _LivePidMiniTile(
                                    label: 'DPF Soot',
                                    value:
                                        '${dpf.sootMassGrams.toStringAsFixed(1)} g',
                                    ok: dpf.sootMassGrams < 35.0,
                                  ),
                                  _LivePidMiniTile(
                                    label: 'Exhaust Temp',
                                    value:
                                        '${dpf.exhaustTempC.toStringAsFixed(0)} °C',
                                    ok: true,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _LivePidMiniTile extends StatelessWidget {
  final String label;
  final String value;
  final bool ok;

  const _LivePidMiniTile({
    required this.label,
    required this.value,
    required this.ok,
  });

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    final color = ok ? wc.statusOk : wc.statusWarn;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          ok ? Icons.check_circle_outline : Icons.warning_amber_rounded,
          size: 14,
          color: color,
        ),
        const SizedBox(width: 5),
        Text(
          '$label: ',
          style: TextStyle(fontSize: 12, color: wc.textSecondary),
        ),
        Text(
          value,
          style: monoStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: wc.textPrimary,
          ),
        ),
      ],
    );
  }
}

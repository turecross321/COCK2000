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
  final String estimatedDuration;
  final List<_GuidedStep> steps;

  const _GuidedProcedure({
    required this.id,
    required this.title,
    required this.targetEcu,
    required this.estimatedDuration,
    required this.steps,
  });
}

const List<_GuidedProcedure> _guidedProcedures = [
  _GuidedProcedure(
    id: 'service_reset',
    title: 'Service Interval Reset',
    targetEcu: 'BSI2004 / COMBINE',
    estimatedDuration: '~1 min',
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
        udsNote: 'Return to Default Session',
      ),
    ],
  ),
  _GuidedProcedure(
    id: 'throttle_relearn',
    title: 'Throttle Body Re-learn',
    targetEcu: 'EDC16C34 / Engine',
    estimatedDuration: '~2 min',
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
    estimatedDuration: '~2 min',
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
    estimatedDuration: '~15 min',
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

/// Null shows the clean procedure list; non-null opens the step-by-step view.
final _activeProcedureIdProvider = StateProvider<String?>((ref) => null);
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

  void _cancelProcedure(
    BuildContext context,
    WidgetRef ref,
    _GuidedProcedure proc,
  ) {
    final dpf = ref.read(dpfStatusProvider);
    if (proc.id == 'dpf_regen_checklist' && dpf.regenActive) {
      ref.read(dpfStatusProvider.notifier).stopRegen();
    }
    ref.read(_activeProcedureIdProvider.notifier).state = null;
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
                'Cancelled (${proc.title}) — Returned ECU to Default Session',
          ),
        );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wc = context.workshopColors;
    final activeId = ref.watch(_activeProcedureIdProvider);

    // Default state: Clean flat list of procedures
    if (activeId == null) {
      return Container(
        decoration: BoxDecoration(
          color: wc.surfaceCard,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: wc.borderSubtle),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: ListView.separated(
            itemCount: _guidedProcedures.length,
            separatorBuilder: (_, __) =>
                Divider(height: 1, color: wc.borderSubtle),
            itemBuilder: (context, index) {
              final proc = _guidedProcedures[index];
              return InkWell(
                onTap: () {
                  ref.read(_activeProcedureIdProvider.notifier).state = proc.id;
                  ref.read(_guidedStepIndexProvider.notifier).state = 0;
                  ref.read(_guidedCompletedProvider.notifier).state = false;
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 15,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              proc.title,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                                color: wc.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '${proc.targetEcu} · ${proc.steps.length} steps · ${proc.estimatedDuration}',
                              style: monoStyle(
                                fontSize: 12,
                                color: wc.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: wc.textSecondary,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );
    }

    // Active procedure: Calm step-by-step view
    final proc = _guidedProcedures.firstWhere(
      (p) => p.id == activeId,
      orElse: () => _guidedProcedures.first,
    );
    final stepIndex =
        ref.watch(_guidedStepIndexProvider).clamp(0, proc.steps.length - 1);
    final isCompleted = ref.watch(_guidedCompletedProvider);
    final voltage = ref.watch(batteryVoltageProvider).valueOrNull ?? 12.6;
    final pids = ref.watch(livePidsProvider);
    final dpf = ref.watch(dpfStatusProvider);

    LivePid? findPid(String id) {
      for (final p in pids) {
        if (p.id == id) return p;
      }
      return null;
    }

    final rpmPid = findPid('rpm');
    final coolantPid = findPid('coolant_temp');
    final step = proc.steps[stepIndex];
    final isLast = stepIndex == proc.steps.length - 1;

    return Container(
      decoration: BoxDecoration(
        color: wc.surfaceCard,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: wc.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        proc.title,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        isCompleted
                            ? 'Completed · ${proc.targetEcu}'
                            : 'Step ${stepIndex + 1} of ${proc.steps.length} · ${proc.targetEcu}',
                        style: monoStyle(
                          fontSize: 12,
                          color: wc.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: () => _cancelProcedure(context, ref, proc),
                  style: TextButton.styleFrom(
                    foregroundColor: wc.textSecondary,
                  ),
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ),

          // Thin step progress hairline
          LinearProgressIndicator(
            value: isCompleted ? 1.0 : (stepIndex + 1) / proc.steps.length,
            minHeight: 2,
            backgroundColor: wc.borderSubtle,
            valueColor: AlwaysStoppedAnimation<Color>(
              isCompleted ? wc.statusOk : wc.accentCobalt,
            ),
          ),

          // Body
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: isCompleted
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: wc.statusOk,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              'Procedure complete',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${proc.title} finished cleanly and returned the ECU to its default diagnostic session.',
                          style: TextStyle(
                            fontSize: 14,
                            color: wc.textSecondary,
                            height: 1.5,
                          ),
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          step.title,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 10),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 640),
                          child: Text(
                            step.instruction,
                            style: TextStyle(
                              fontSize: 14,
                              color: wc.textPrimary,
                              height: 1.55,
                            ),
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          '${step.udsCommandHex} · ${step.udsNote}',
                          style: monoStyle(
                            fontSize: 12,
                            color: wc.textSecondary,
                          ),
                        ),
                        if (step.showLivePidChecks) ...[
                          const SizedBox(height: 18),
                          Divider(height: 1, color: wc.borderSubtle),
                          const SizedBox(height: 14),
                          Wrap(
                            spacing: 24,
                            runSpacing: 8,
                            children: [
                              _QuietTelemetryItem(
                                label: 'Battery',
                                value: '${voltage.toStringAsFixed(1)} V',
                                ok: voltage >= 12.0,
                              ),
                              if (coolantPid != null)
                                _QuietTelemetryItem(
                                  label: 'Coolant',
                                  value:
                                      '${coolantPid.value.toStringAsFixed(0)} ${coolantPid.unit}',
                                  ok: coolantPid.value >= 65.0,
                                ),
                              if (rpmPid != null)
                                _QuietTelemetryItem(
                                  label: 'Engine',
                                  value:
                                      '${rpmPid.value.toStringAsFixed(0)} ${rpmPid.unit}',
                                  ok: true,
                                ),
                              if (proc.id == 'dpf_regen_checklist') ...[
                                _QuietTelemetryItem(
                                  label: 'Soot',
                                  value:
                                      '${dpf.sootMassGrams.toStringAsFixed(1)} g',
                                  ok: dpf.sootMassGrams < 35.0,
                                ),
                                _QuietTelemetryItem(
                                  label: 'Exhaust',
                                  value:
                                      '${dpf.exhaustTempC.toStringAsFixed(0)} °C',
                                  ok: true,
                                ),
                              ],
                            ],
                          ),
                        ],
                      ],
                    ),
            ),
          ),

          // Footer controls: Back / Next / Cancel
          Divider(height: 1, color: wc.borderSubtle),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: Row(
              children: [
                if (!isCompleted && stepIndex > 0)
                  OutlinedButton(
                    onPressed: () {
                      ref.read(_guidedStepIndexProvider.notifier).state =
                          stepIndex - 1;
                    },
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: wc.borderSubtle),
                    ),
                    child: const Text('Back'),
                  ),
                const Spacer(),
                if (isCompleted)
                  FilledButton(
                    onPressed: () {
                      ref.read(_activeProcedureIdProvider.notifier).state =
                          null;
                      ref.read(_guidedStepIndexProvider.notifier).state = 0;
                      ref.read(_guidedCompletedProvider.notifier).state = false;
                    },
                    child: const Text('Done'),
                  )
                else ...[
                  TextButton(
                    onPressed: () => _cancelProcedure(context, ref, proc),
                    style: TextButton.styleFrom(
                      foregroundColor: wc.textSecondary,
                    ),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    onPressed: () {
                      _logStepCommand(ref, proc, step);
                      if (proc.id == 'dpf_regen_checklist' &&
                          stepIndex == 2 &&
                          !dpf.regenActive) {
                        ref.read(dpfStatusProvider.notifier).startForcedRegen();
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
                            stepIndex + 1;
                      }
                    },
                    child: Text(isLast ? 'Finish' : 'Next'),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _QuietTelemetryItem extends StatelessWidget {
  final String label;
  final String value;
  final bool ok;

  const _QuietTelemetryItem({
    required this.label,
    required this.value,
    required this.ok,
  });

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            color: ok ? wc.statusOk : wc.statusWarn,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '$label ',
          style: TextStyle(fontSize: 12.5, color: wc.textSecondary),
        ),
        Text(
          value,
          style: monoStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: wc.textPrimary,
          ),
        ),
      ],
    );
  }
}

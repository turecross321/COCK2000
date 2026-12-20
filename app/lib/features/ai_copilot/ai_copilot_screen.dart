import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

// ---------------------------------------------------------------------------
// AI Co-Pilot & MCP Control Hub Models & Riverpod Providers
// ---------------------------------------------------------------------------

enum AiSafetyMode {
  readOnlyStrict,
  standardWithApproval,
  workshopExpert,
}

extension AiSafetyModeInfo on AiSafetyMode {
  String get label => switch (this) {
        AiSafetyMode.readOnlyStrict => 'Read-Only Strict',
        AiSafetyMode.standardWithApproval => 'Standard + Human Approval',
        AiSafetyMode.workshopExpert => 'Workshop Expert',
      };

  String get shortLabel => switch (this) {
        AiSafetyMode.readOnlyStrict => 'Read-Only',
        AiSafetyMode.standardWithApproval => 'Standard + Gate',
        AiSafetyMode.workshopExpert => 'Expert',
      };

  String get description => switch (this) {
        AiSafetyMode.readOnlyStrict =>
          'Tier 0 reads only. DTC clearing, actuator tests, and telecoding are blocked.',
        AiSafetyMode.standardWithApproval =>
          'Tier 0 reads auto-approved · Tier 1 requires confirm + snapshot · Tier 2 requires physical approval.',
        AiSafetyMode.workshopExpert =>
          'Tier 0 & Tier 1 auto-approved (with snapshots) · Tier 2 still requires physical human approval.',
      };
}

enum AiProposalKind { telecoding, actuatorTest }

enum AiProposalStatus { pending, approvedExecuted, rejected }

@immutable
class AiProposal {
  final String id;
  final AiProposalKind kind;
  final String ecuId;
  final String title;
  final String summary;
  final String parameterLabel;
  final String beforeValue;
  final String afterValue;
  final String rawHexDiff;
  final List<String> preconditions;
  final AiProposalStatus status;
  final DateTime createdAt;
  final String? decisionNote;

  const AiProposal({
    required this.id,
    required this.kind,
    required this.ecuId,
    required this.title,
    required this.summary,
    required this.parameterLabel,
    required this.beforeValue,
    required this.afterValue,
    required this.rawHexDiff,
    required this.preconditions,
    this.status = AiProposalStatus.pending,
    required this.createdAt,
    this.decisionNote,
  });

  AiProposal copyWith({
    AiProposalStatus? status,
    String? decisionNote,
  }) {
    return AiProposal(
      id: id,
      kind: kind,
      ecuId: ecuId,
      title: title,
      summary: summary,
      parameterLabel: parameterLabel,
      beforeValue: beforeValue,
      afterValue: afterValue,
      rawHexDiff: rawHexDiff,
      preconditions: preconditions,
      status: status ?? this.status,
      createdAt: createdAt,
      decisionNote: decisionNote ?? this.decisionNote,
    );
  }
}

@immutable
class AiToolCallCard {
  final String toolName;
  final String tierLabel;
  final String summary;
  final Map<String, String> details;

  const AiToolCallCard({
    required this.toolName,
    required this.tierLabel,
    required this.summary,
    required this.details,
  });
}

@immutable
class AiChatMessage {
  final String id;
  final bool isUser;
  final String text;
  final List<AiToolCallCard> toolCalls;
  final DateTime timestamp;

  const AiChatMessage({
    required this.id,
    required this.isUser,
    required this.text,
    this.toolCalls = const [],
    required this.timestamp,
  });
}

final mcpServerEnabledProvider = StateProvider<bool>((ref) => true);

final mcpPairingTokenProvider = StateProvider<String>((ref) => '482917');

final mcpSafetyModeProvider = StateProvider<AiSafetyMode>(
  (ref) => AiSafetyMode.standardWithApproval,
);

String generateSixDigitToken() {
  final rng = math.Random();
  return (100000 + rng.nextInt(900000)).toString();
}

String buildMcpConfigSnippet(String token) {
  final config = {
    'mcpServers': {
      'pp2000-diagbox': {
        'url': 'http://127.0.0.1:7337/mcp',
        'headers': {
          'Authorization': 'Bearer $token',
        },
      },
      'pp2000-stdio': {
        'command': 'pp2000-mcp',
        'args': ['--adapter', 'mock', '--safety-mode', 'standard'],
      },
    },
  };
  return const JsonEncoder.withIndent('  ').convert(config);
}

class PendingApprovalsNotifier extends StateNotifier<List<AiProposal>> {
  final Ref _ref;

  PendingApprovalsNotifier(this._ref)
      : super([
          AiProposal(
            id: 'prop-demo-1',
            kind: AiProposalKind.telecoding,
            ecuId: 'BSI2004',
            title: 'Enable Daytime Running Lights (DRL)',
            summary:
                'AI Co-Pilot staged a BSI2004 lighting configuration change. A pre-write Telecoding Time Machine snapshot will be saved automatically upon approval.',
            parameterLabel: 'Daytime Running Lights (DRL)',
            beforeValue: 'Disabled',
            afterValue: 'Dedicated DRL Bulbs',
            rawHexDiff: 'Zone 2104: 21 04 02  ->  21 04 01',
            preconditions: const [
              'Battery voltage >= 12.0 V (+BAT interlock active)',
              'Ignition ON, Engine OFF — do not unplug VCI during write',
              'Automatic pre-write BSI snapshot backup enabled',
            ],
            createdAt: DateTime.now().subtract(const Duration(minutes: 2)),
          ),
        ]);

  Future<bool> approveAndExecute(String proposalId, double voltageV) async {
    if (voltageV < 12.0) return false;
    final idx = state.indexWhere((p) => p.id == proposalId);
    if (idx < 0) return false;
    final proposal = state[idx];
    if (proposal.status != AiProposalStatus.pending) return false;

    _ref.read(busActivityProvider.notifier).pulseTxRx();

    if (proposal.kind == AiProposalKind.telecoding &&
        proposal.ecuId == 'BSI2004' &&
        proposal.parameterLabel.contains('DRL')) {
      final tele = _ref.read(telecodingParamsProvider.notifier);
      tele.stageValue('bsi_drl', proposal.afterValue);
      await tele.writeStagedChanges();
    } else {
      _ref.read(busLogsProvider.notifier).addFrame(
            BusLogFrame(
              timestamp: DateTime.now(),
              direction: 'TX',
              layer: 'UDS',
              channel: '0x6A8',
              payloadHex: '2F 01 03 32',
              decodedNote:
                  'Human-Approved Tier 2: ${proposal.title} (${proposal.ecuId})',
            ),
          );
      await Future<void>.delayed(const Duration(milliseconds: 140));
      _ref.read(busLogsProvider.notifier).addFrame(
            BusLogFrame(
              timestamp: DateTime.now(),
              direction: 'RX',
              layer: 'UDS',
              channel: '0x688',
              payloadHex: '6F 01 03 32',
              decodedNote: 'PositiveResponse · ${proposal.title} executed OK',
            ),
          );
    }

    if (!mounted) return false;
    state = [
      for (final p in state)
        if (p.id == proposalId)
          p.copyWith(
            status: AiProposalStatus.approvedExecuted,
            decisionNote:
                'Approved & executed at ${voltageV.toStringAsFixed(2)} V',
          )
        else
          p,
    ];
    return true;
  }

  void reject(String proposalId) {
    state = [
      for (final p in state)
        if (p.id == proposalId)
          p.copyWith(
            status: AiProposalStatus.rejected,
            decisionNote: 'Rejected by technician',
          )
        else
          p,
    ];
  }

  void addProposal(AiProposal proposal) {
    state = [proposal, ...state];
  }
}

final pendingApprovalsProvider =
    StateNotifierProvider<PendingApprovalsNotifier, List<AiProposal>>(
  (ref) => PendingApprovalsNotifier(ref),
);

final aiCopilotBusyProvider = StateProvider<bool>((ref) => false);

class AiCopilotNotifier extends StateNotifier<List<AiChatMessage>> {
  final Ref _ref;

  AiCopilotNotifier(this._ref)
      : super([
          AiChatMessage(
            id: 'welcome',
            isUser: false,
            text:
                'Ready to assist with your Peugeot/Citroën diagnostics. Pick a quick diagnostic prompt below or ask a question — I will query live ECU state, DTC correlation, DPF/FAP telemetry, and bus logs using Tier 0 read-only tools.',
            timestamp: DateTime.now(),
          ),
        ]);

  Future<void> runPrompt(String prompt) async {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty || _ref.read(aiCopilotBusyProvider)) return;

    _ref.read(aiCopilotBusyProvider.notifier).state = true;
    state = [
      ...state,
      AiChatMessage(
        id: 'u_${DateTime.now().millisecondsSinceEpoch}',
        isUser: true,
        text: trimmed,
        timestamp: DateTime.now(),
      ),
    ];

    _ref.read(busActivityProvider.notifier).pulseTxRx();
    await Future<void>.delayed(const Duration(milliseconds: 260));
    if (!mounted) return;

    final ecus = _ref.read(ecuNodesProvider);
    final dpf = _ref.read(dpfStatusProvider);
    final voltage = _ref.read(batteryVoltageProvider).valueOrNull ?? 12.60;
    final vehicle = _ref.read(activeGarageVehicleProvider);
    final logs = _ref.read(busLogsProvider);

    final lower = trimmed.toLowerCase();
    final List<AiToolCallCard> toolCalls;
    final String reply;

    if (lower.contains('dpf') || lower.contains('fap') || lower.contains('eolys')) {
      final eolysPct = dpf.eolysCapacityMl > 0
          ? (dpf.eolysRemainingMl / dpf.eolysCapacityMl * 100).round()
          : 0;
      toolCalls = [
        AiToolCallCard(
          toolName: 'pp2000_read_live_pids',
          tierLabel: 'Tier 0 ReadOnly',
          summary: 'EDC16C34 DPF / FAP & Eolys telemetry snapshot',
          details: {
            'Soot Load': '${dpf.sootLoadPercent.toStringAsFixed(0)}% (${dpf.sootMassGrams.toStringAsFixed(1)} g)',
            'Diff Pressure': '${dpf.diffPressureMbar.toStringAsFixed(1)} mbar',
            'Exhaust Temp': '${dpf.exhaustTempC.toStringAsFixed(0)} °C',
            'Eolys Additive': '${dpf.eolysRemainingMl.toStringAsFixed(0)} / ${dpf.eolysCapacityMl.toStringAsFixed(0)} mL ($eolysPct%)',
            'Since Last Regen': '${dpf.kmSinceLastRegen} km (avg ${dpf.avgRegenDistanceKm} km)',
          },
        ),
      ];

      final healthVerdict = dpf.sootLoadPercent >= 80
          ? 'Soot load is HIGH — a forced stationary regeneration is recommended once coolant >= 65 °C.'
          : dpf.sootLoadPercent >= 55
              ? 'Soot load is MODERATE (${dpf.sootLoadPercent.toStringAsFixed(0)}%) — passive highway regeneration is due soon (within ~${(dpf.avgRegenDistanceKm - dpf.kmSinceLastRegen).clamp(20, 200)} km).'
              : 'DPF/FAP filter is HEALTHY with low differential backpressure.';

      reply = '**DPF / FAP Health Verdict (${vehicle.model})**\n'
          '• $healthVerdict\n'
          '• **Differential Pressure**: ${dpf.diffPressureMbar.toStringAsFixed(1)} mbar at idle is within normal range (< 50 mbar idle / < 200 mbar load).\n'
          '• **Eolys Cerine Tank**: ${dpf.eolysRemainingMl.toStringAsFixed(0)} mL remaining ($eolysPct%) — no refill needed yet.\n'
          '• **Battery Voltage**: ${voltage.toStringAsFixed(2)} V (${voltage >= 12.0 ? "OK" : "LOW"}).';
    } else if (lower.contains('dtc') || lower.contains('root cause') || lower.contains('fault')) {
      final allDtcs = ecus.expand((e) => e.dtcs).toList();
      final rootCauses = allDtcs.where((d) => !d.isCascadedSymptom).toList();
      final cascaded = allDtcs.where((d) => d.isCascadedSymptom).toList();

      toolCalls = [
        AiToolCallCard(
          toolName: 'pp2000_read_dtcs',
          tierLabel: 'Tier 0 ReadOnly',
          summary: '${allDtcs.length} total DTC(s) across ${ecus.where((e) => e.dtcs.isNotEmpty).length} ECU(s)',
          details: {
            for (final e in ecus.where((e) => e.dtcs.isNotEmpty))
              e.id: e.dtcs.map((d) => d.code).join(', '),
          },
        ),
        AiToolCallCard(
          toolName: 'pp2000_correlate_dtcs',
          tierLabel: 'Tier 0 ReadOnly',
          summary: '${rootCauses.length} primary fault(s), ${cascaded.length} cascaded CAN symptom(s)',
          details: {
            'Primary Root Causes': rootCauses.isEmpty
                ? 'None'
                : rootCauses.map((d) => '${d.ecuId}:${d.code}').join(', '),
            'Cascaded Symptoms': cascaded.isEmpty
                ? 'None'
                : cascaded
                    .map((d) => '${d.ecuId}:${d.code} <- ${d.suspectedRootCauseEcu ?? "Primary"}')
                    .join(', '),
          },
        ),
      ];

      final buf = StringBuffer()
        ..writeln('**Root-Cause DTC Breakdown**');
      if (allDtcs.isEmpty) {
        buf.writeln('No active or stored DTCs detected across the vehicle.');
      } else {
        for (final d in rootCauses) {
          final tag = d.active ? 'ACTIVE' : (d.pending ? 'PENDING' : 'STORED');
          buf.writeln('• **${d.code}** (${d.ecuId} · $tag): ${d.description}');
        }
        if (cascaded.isNotEmpty) {
          buf.writeln('\n**Cascaded Network Symptoms (Do NOT replace these modules first):**');
          for (final c in cascaded) {
            buf.writeln(
                '• **${c.code}** (${c.ecuId}): Triggered downstream by **${c.suspectedRootCauseEcu ?? "Engine ECU"}**. Fix the primary fault first and re-scan.');
          }
        }
      }
      reply = buf.toString().trim();
    } else if (lower.contains('pre-purchase') || lower.contains('inspection') || lower.contains('buyer')) {
      final dam = vehicle.damCode != null ? damDecoder(vehicle.damCode!) : null;
      final presentCount = ecus.where((e) => e.status == EcuScanStatus.present).length;
      final allDtcs = ecus.expand((e) => e.dtcs).toList();
      final activeMil = allDtcs.where((d) => d.milOn).toList();

      toolCalls = [
        AiToolCallCard(
          toolName: 'pp2000_read_vin',
          tierLabel: 'Tier 0 ReadOnly',
          summary: 'VIN ${vehicle.vin} · ${vehicle.mileageKm} km',
          details: {
            'VIN': vehicle.vin,
            'Model': '${vehicle.make} ${vehicle.model}',
            'DAM / Build': dam != null
                ? 'OPR ${dam.oprNumber} (${dam.buildDate.toIso8601String().substring(0, 10)} · ${dam.factoryName})'
                : (vehicle.damCode ?? 'Unknown'),
          },
        ),
        AiToolCallCard(
          toolName: 'pp2000_global_test',
          tierLabel: 'Tier 0 ReadOnly',
          summary: '$presentCount/${ecus.length} ECUs responding · ${allDtcs.length} DTC(s) · ${logs.length} bus frames',
          details: {
            'MIL-On Faults': activeMil.isEmpty ? 'None' : activeMil.map((d) => d.code).join(', '),
            'DPF Soot Load': '${dpf.sootLoadPercent.toStringAsFixed(0)}% (${dpf.eolysRemainingMl.toStringAsFixed(0)} mL Eolys)',
            'Battery (+BAT)': '${voltage.toStringAsFixed(2)} V',
          },
        ),
      ];

      reply = '**Pre-Purchase Inspection Summary**\n'
          '• **Vehicle Identity**: ${vehicle.make} ${vehicle.model} (`${vehicle.vin}`), ${vehicle.mileageKm} km${dam != null ? ', built ${dam.buildDate.toIso8601String().substring(0, 10)} at ${dam.factoryName}' : ''}.\n'
          '• **Powertrain Attention Item**: ${activeMil.isNotEmpty ? "Active MIL fault ${activeMil.map((d) => d.code).join(", ")} — budget for boost leak / turbo VGT solenoid inspection before purchase." : "No MIL-on powertrain faults."}\n'
          '• **Emissions / DPF**: Soot at ${dpf.sootLoadPercent.toStringAsFixed(0)}%, Eolys at ${dpf.eolysRemainingMl.toStringAsFixed(0)} mL — filter is not blocked.\n'
          '• **Electrical & Body**: Battery healthy at ${voltage.toStringAsFixed(2)} V. Minor body faults (e.g. bulb/oil level sensor) are low-cost fixes.\n'
          '• **Overall Score**: **7.5 / 10 — Conditional Buy** (resolve P0299 underboost before finalizing price).';
    } else {
      // Default: "Diagnose my car" or general mechanic question
      final presentCount = ecus.where((e) => e.status == EcuScanStatus.present).length;
      final allDtcs = ecus.expand((e) => e.dtcs).toList();
      final primary = allDtcs.where((d) => !d.isCascadedSymptom).toList();
      final cascaded = allDtcs.where((d) => d.isCascadedSymptom).toList();

      toolCalls = [
        AiToolCallCard(
          toolName: 'pp2000_global_test',
          tierLabel: 'Tier 0 ReadOnly',
          summary: '$presentCount/${ecus.length} ECUs online · ${allDtcs.length} DTC(s) found',
          details: {
            'Vehicle': '${vehicle.make} ${vehicle.model}',
            'VIN': vehicle.vin,
            'Battery (+BAT)': '${voltage.toStringAsFixed(2)} V',
          },
        ),
        AiToolCallCard(
          toolName: 'pp2000_correlate_dtcs',
          tierLabel: 'Tier 0 ReadOnly',
          summary: 'Isolated ${primary.length} primary fault(s) from ${cascaded.length} cascaded symptom(s)',
          details: {
            'Top Priority': primary.isNotEmpty
                ? '${primary.first.code} (${primary.first.ecuId})'
                : 'No faults',
            'DPF Soot': '${dpf.sootLoadPercent.toStringAsFixed(0)}% · ${dpf.diffPressureMbar.toStringAsFixed(1)} mbar',
            'Bus Log Frames': '${logs.length} captured',
          },
        ),
      ];

      reply = '**Full Vehicle Diagnosis — ${vehicle.make} ${vehicle.model}**\n'
          '1. **Top Priority (Powertrain)**: **P0299** in `EDC16C34` (Turbocharger underboost: 1,380 mbar measured vs 2,120 mbar target at 2,640 rpm). Inspect intercooler hoses, vacuum lines, and the turbo VGT electrovalve.\n'
          '2. **Cascaded Symptom (Ignore for now)**: **U1208** in `ESP_MK60` is caused by invalid engine torque frames during the P0299 event — it will clear once the engine fault is fixed.\n'
          '3. **Secondary / Maintenance**: `P1351` (glow plug relay/plugs — typical on DV6 HDi), `F40A` (oil level gauge), `F99C` (left front sidelamp bulb).\n'
          '4. **DPF & Battery**: FAP soot at ${dpf.sootLoadPercent.toStringAsFixed(0)}% (healthy), battery at ${voltage.toStringAsFixed(2)} V.\n\n'
          'Need a physical **Turbo VGT Solenoid actuator test**? I can stage a Tier 2 proposal for your approval.';
    }

    _ref.read(busLogsProvider.notifier).addFrame(
          BusLogFrame(
            timestamp: DateTime.now(),
            direction: 'RX',
            layer: 'UDS',
            channel: 'MCP',
            payloadHex: '4D 43 50 20 54 49 45 52 30',
            decodedNote:
                'AI Co-Pilot ran ${toolCalls.map((t) => t.toolName).join(", ")}',
          ),
        );

    state = [
      ...state,
      AiChatMessage(
        id: 'a_${DateTime.now().millisecondsSinceEpoch}',
        isUser: false,
        text: reply,
        toolCalls: toolCalls,
        timestamp: DateTime.now(),
      ),
    ];
    _ref.read(aiCopilotBusyProvider.notifier).state = false;
  }
}

final aiCopilotMessagesProvider =
    StateNotifierProvider<AiCopilotNotifier, List<AiChatMessage>>(
  (ref) => AiCopilotNotifier(ref),
);

// ---------------------------------------------------------------------------
// Main Screen: AiCopilotScreen
// ---------------------------------------------------------------------------

/// AI Mechanic & MCP Control Hub with 3-Tier Safety Gate and Human-in-the-Loop Approval Queue.
class AiCopilotScreen extends ConsumerWidget {
  const AiCopilotScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.workshopColors;
    final mcpEnabled = ref.watch(mcpServerEnabledProvider);
    final pairingToken = ref.watch(mcpPairingTokenProvider);
    final safetyMode = ref.watch(mcpSafetyModeProvider);
    final proposals = ref.watch(pendingApprovalsProvider);
    final messages = ref.watch(aiCopilotMessagesProvider);
    final isBusy = ref.watch(aiCopilotBusyProvider);
    final voltage = ref.watch(batteryVoltageProvider).valueOrNull ?? 12.60;
    final vehicle = ref.watch(activeGarageVehicleProvider);
    final ecus = ref.watch(ecuNodesProvider);
    final totalDtcs = ecus.fold<int>(0, (sum, e) => sum + e.dtcCount);
    final pendingCount =
        proposals.where((p) => p.status == AiProposalStatus.pending).length;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header Banner
          _AiHeaderBanner(
            vehicle: vehicle,
            voltage: voltage,
            mcpEnabled: mcpEnabled,
            pendingCount: pendingCount,
            totalDtcs: totalDtcs,
          ),

          const SizedBox(height: 16),

          // Responsive 2-column layout on wide screens, stacked on mobile/tablet
          LayoutBuilder(
            builder: (context, constraints) {
              final isWide = constraints.maxWidth >= 980;
              final leftColumn = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _McpServerStatusCard(
                    mcpEnabled: mcpEnabled,
                    pairingToken: pairingToken,
                    safetyMode: safetyMode,
                  ),
                  const SizedBox(height: 16),
                  _PendingApprovalsCard(
                    proposals: proposals,
                    voltage: voltage,
                    safetyMode: safetyMode,
                  ),
                ],
              );

              final rightColumn = _InteractiveCopilotPanel(
                messages: messages,
                isBusy: isBusy,
                colors: colors,
              );

              if (isWide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 5, child: leftColumn),
                    const SizedBox(width: 16),
                    Expanded(flex: 6, child: rightColumn),
                  ],
                );
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  leftColumn,
                  const SizedBox(height: 16),
                  rightColumn,
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Header Banner
// ---------------------------------------------------------------------------

class _AiHeaderBanner extends StatelessWidget {
  final GarageVehicle vehicle;
  final double voltage;
  final bool mcpEnabled;
  final int pendingCount;
  final int totalDtcs;

  const _AiHeaderBanner({
    required this.vehicle,
    required this.voltage,
    required this.mcpEnabled,
    required this.pendingCount,
    required this.totalDtcs,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.workshopColors;
    final voltageOk = voltage >= 12.0;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 12,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: colors.accentCobalt.withAlpha(32),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.accentCobalt.withAlpha(90)),
                ),
                child: Icon(
                  Icons.auto_awesome_rounded,
                  color: colors.accentCobalt,
                  size: 24,
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'AI Mechanic & MCP Control Hub',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${vehicle.make} ${vehicle.model} · ${vehicle.vin} · $totalDtcs DTC(s)',
                    style: monoStyle(fontSize: 12, color: colors.textSecondary),
                  ),
                ],
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _StatusPill(
                icon: Icons.hub_rounded,
                label: mcpEnabled ? 'MCP :7337 ONLINE' : 'MCP OFFLINE',
                color: mcpEnabled ? colors.statusOk : colors.statusMuted,
                bgColor: mcpEnabled ? colors.statusOkBg : colors.statusMutedBg,
              ),
              _StatusPill(
                icon: Icons.bolt_rounded,
                label: '+BAT ${voltage.toStringAsFixed(2)} V',
                color: voltageOk ? colors.statusOk : colors.statusFault,
                bgColor: voltageOk ? colors.statusOkBg : colors.statusFaultBg,
              ),
              if (pendingCount > 0)
                _StatusPill(
                  icon: Icons.verified_user_rounded,
                  label: '$pendingCount PENDING APPROVAL',
                  color: colors.statusCaution,
                  bgColor: colors.statusCautionBg,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 1. MCP Server Status Card
// ---------------------------------------------------------------------------

class _McpServerStatusCard extends ConsumerWidget {
  final bool mcpEnabled;
  final String pairingToken;
  final AiSafetyMode safetyMode;

  const _McpServerStatusCard({
    required this.mcpEnabled,
    required this.pairingToken,
    required this.safetyMode,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.workshopColors;
    final snippet = buildMcpConfigSnippet(pairingToken);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.dns_rounded, color: colors.statusBus, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Local MCP Server',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(
                      'http://127.0.0.1:7337/mcp · Claude Desktop / Cursor / Antigravity',
                      style: monoStyle(fontSize: 11.5, color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
              Switch.adaptive(
                value: mcpEnabled,
                activeTrackColor: colors.statusOk,
                onChanged: (val) =>
                    ref.read(mcpServerEnabledProvider.notifier).state = val,
              ),
            ],
          ),

          const SizedBox(height: 14),
          const Divider(),
          const SizedBox(height: 14),

          // 6-digit Pairing Token Row
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: colors.surfaceInset,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.borderSubtle),
            ),
            child: Row(
              children: [
                Icon(Icons.key_rounded, color: colors.statusWarn, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'PAIRING TOKEN (BEARER AUTH)',
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${pairingToken.substring(0, 3)} ${pairingToken.substring(3)}',
                        style: monoStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: colors.textPrimary,
                          letterSpacing: 2.5,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Copy Pairing Token',
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: pairingToken));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Pairing token copied to clipboard')),
                    );
                  },
                  icon: const Icon(Icons.copy_rounded, size: 18),
                ),
                IconButton(
                  tooltip: 'Regenerate 6-digit token',
                  onPressed: () {
                    final next = generateSixDigitToken();
                    ref.read(mcpPairingTokenProvider.notifier).state = next;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('New MCP pairing token generated: $next')),
                    );
                  },
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // One-tap Copy MCP JSON Config
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: snippet));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'MCP JSON config copied (Claude Desktop / Cursor / Antigravity)',
                        ),
                      ),
                    );
                  },
                  icon: const Icon(Icons.content_copy_rounded, size: 17),
                  label: const Text('Copy MCP JSON Config'),
                ),
              ),
            ],
          ),

          const SizedBox(height: 10),

          // Compact JSON preview box
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.surfaceInset,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.borderSubtle),
            ),
            child: SelectableText(
              snippet,
              style: monoStyle(fontSize: 11, color: colors.textSecondary, height: 1.35),
            ),
          ),

          const SizedBox(height: 14),
          const Divider(),
          const SizedBox(height: 12),

          // Safety Mode Selector
          Text(
            'AUTOMOTIVE SAFETY MODE',
            style: Theme.of(context).textTheme.labelSmall,
          ),
          const SizedBox(height: 8),
          SegmentedButton<AiSafetyMode>(
            showSelectedIcon: false,
            segments: [
              for (final mode in AiSafetyMode.values)
                ButtonSegment<AiSafetyMode>(
                  value: mode,
                  label: Text(
                    mode.shortLabel,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
            ],
            selected: {safetyMode},
            onSelectionChanged: (selection) {
              if (selection.isNotEmpty) {
                ref.read(mcpSafetyModeProvider.notifier).state = selection.first;
              }
            },
          ),
          const SizedBox(height: 8),
          Text(
            safetyMode.description,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 2. Pending AI Approvals Queue (Tier 2 Human-in-the-Loop Gate)
// ---------------------------------------------------------------------------

class _PendingApprovalsCard extends ConsumerWidget {
  final List<AiProposal> proposals;
  final double voltage;
  final AiSafetyMode safetyMode;

  const _PendingApprovalsCard({
    required this.proposals,
    required this.voltage,
    required this.safetyMode,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.workshopColors;
    final voltageOk = voltage >= 12.0;
    final readOnlyBlocked = safetyMode == AiSafetyMode.readOnlyStrict;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: proposals.any((p) => p.status == AiProposalStatus.pending)
              ? colors.statusCaution.withAlpha(140)
              : colors.borderSubtle,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.shield_rounded, color: colors.statusCaution, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Pending AI Approvals (Tier 2 Gate)',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(
                      'Actuator tests & telecoding writes never auto-execute',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              _StatusPill(
                icon: voltageOk ? Icons.check_circle_rounded : Icons.warning_amber_rounded,
                label: voltageOk
                    ? '${voltage.toStringAsFixed(2)}V >= 12.0V'
                    : '${voltage.toStringAsFixed(2)}V LOW',
                color: voltageOk ? colors.statusOk : colors.statusFault,
                bgColor: voltageOk ? colors.statusOkBg : colors.statusFaultBg,
              ),
            ],
          ),

          if (readOnlyBlocked) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: colors.statusWarnBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: colors.statusWarn.withAlpha(120)),
              ),
              child: Text(
                'Read-Only Strict mode is active — switch to Standard + Human Approval to execute Tier 2 proposals.',
                style: TextStyle(fontSize: 12, color: colors.statusWarn),
              ),
            ),
          ],

          const SizedBox(height: 12),

          if (proposals.isEmpty)
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: colors.surfaceInset,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                'No Tier 2 proposals in queue. When an AI client proposes an actuator test or telecoding change, it will appear here for physical approval.',
                style: Theme.of(context).textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            )
          else
            for (final proposal in proposals) ...[
              _ProposalTile(
                proposal: proposal,
                voltage: voltage,
                canApprove: voltageOk && !readOnlyBlocked,
              ),
              const SizedBox(height: 10),
            ],

          // Helpful demo button to stage an actuator test proposal too
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () {
                ref.read(pendingApprovalsProvider.notifier).addProposal(
                      AiProposal(
                        id: 'prop-act-${DateTime.now().millisecondsSinceEpoch % 10000}',
                        kind: AiProposalKind.actuatorTest,
                        ecuId: 'EDC16C34',
                        title: 'Turbo VGT Solenoid Valve Test',
                        summary:
                            'Command turbocharger vacuum electrovalve to 50% duty cycle for 5 seconds to verify actuator movement for P0299 diagnosis.',
                        parameterLabel: 'Turbo VGT Electrovalve (0x2F)',
                        beforeValue: '0% (Idle / Closed)',
                        afterValue: '50% Duty Cycle (5s pulse)',
                        rawHexDiff: 'UDS 2F 01 03 32 (EDC16C34 0x6A8)',
                        preconditions: const [
                          'Ignition ON, Engine OFF',
                          'Battery voltage >= 12.0 V',
                          'Listen for solenoid click & observe actuator rod',
                        ],
                        createdAt: DateTime.now(),
                      ),
                    );
              },
              icon: const Icon(Icons.add_task_rounded, size: 16),
              label: const Text('Simulate AI Actuator Proposal'),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProposalTile extends ConsumerWidget {
  final AiProposal proposal;
  final double voltage;
  final bool canApprove;

  const _ProposalTile({
    required this.proposal,
    required this.voltage,
    required this.canApprove,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.workshopColors;
    final isPending = proposal.status == AiProposalStatus.pending;
    final isApproved = proposal.status == AiProposalStatus.approvedExecuted;

    final kindLabel = proposal.kind == AiProposalKind.telecoding
        ? 'TELECODING WRITE'
        : 'ACTUATOR TEST';
    final kindColor = proposal.kind == AiProposalKind.telecoding
        ? colors.statusCaution
        : colors.statusBus;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isApproved
              ? colors.statusOk.withAlpha(140)
              : (isPending ? colors.borderActive : colors.borderSubtle),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: kindColor.withAlpha(32),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  kindLabel,
                  style: monoStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: kindColor,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                proposal.ecuId,
                style: monoStyle(fontSize: 12, fontWeight: FontWeight.w700, color: colors.textPrimary),
              ),
              const Spacer(),
              Text(
                proposal.id,
                style: monoStyle(fontSize: 11, color: colors.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            proposal.title,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            proposal.summary,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 10),

          // Exact Before / After Diff Box
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.surfaceInset,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  proposal.parameterLabel,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: colors.textSecondary,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: colors.statusFaultBg,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '- ${proposal.beforeValue}',
                        style: monoStyle(fontSize: 12, color: colors.statusFault),
                      ),
                    ),
                    Icon(Icons.arrow_forward_rounded, size: 15, color: colors.textSecondary),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: colors.statusOkBg,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '+ ${proposal.afterValue}',
                        style: monoStyle(fontSize: 12, color: colors.statusOk),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  proposal.rawHexDiff,
                  style: monoStyle(fontSize: 11, color: colors.statusBus),
                ),
              ],
            ),
          ),

          const SizedBox(height: 10),

          // Preconditions
          for (final pre in proposal.preconditions)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.check_circle_outline_rounded,
                    size: 14,
                    color: colors.statusOk,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      pre,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),

          const SizedBox(height: 12),

          // Approve / Reject Buttons or Final Decision Badge
          if (isPending)
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: canApprove ? colors.statusOk : colors.statusMuted,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: canApprove
                        ? () async {
                            final ok = await ref
                                .read(pendingApprovalsProvider.notifier)
                                .approveAndExecute(proposal.id, voltage);
                            if (context.mounted && ok) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Approved & executed: ${proposal.title} (${proposal.ecuId})',
                                  ),
                                ),
                              );
                            }
                          }
                        : null,
                    icon: const Icon(Icons.verified_rounded, size: 18),
                    label: const Text('Approve & Execute'),
                  ),
                ),
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  onPressed: () {
                    ref.read(pendingApprovalsProvider.notifier).reject(proposal.id);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Rejected proposal: ${proposal.title}')),
                    );
                  },
                  icon: Icon(Icons.close_rounded, size: 18, color: colors.statusFault),
                  label: Text(
                    'Reject',
                    style: TextStyle(color: colors.statusFault),
                  ),
                ),
              ],
            )
          else
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: isApproved ? colors.statusOkBg : colors.statusFaultBg,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    isApproved ? Icons.check_circle_rounded : Icons.cancel_rounded,
                    size: 16,
                    color: isApproved ? colors.statusOk : colors.statusFault,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      proposal.decisionNote ??
                          (isApproved ? 'Approved & executed' : 'Rejected'),
                      style: monoStyle(
                        fontSize: 12,
                        color: isApproved ? colors.statusOk : colors.statusFault,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 3. Interactive AI Diagnostic Co-Pilot Panel
// ---------------------------------------------------------------------------

class _InteractiveCopilotPanel extends ConsumerStatefulWidget {
  final List<AiChatMessage> messages;
  final bool isBusy;
  final WorkshopColors colors;

  const _InteractiveCopilotPanel({
    required this.messages,
    required this.isBusy,
    required this.colors,
  });

  @override
  ConsumerState<_InteractiveCopilotPanel> createState() =>
      _InteractiveCopilotPanelState();
}

class _InteractiveCopilotPanelState
    extends ConsumerState<_InteractiveCopilotPanel> {
  final TextEditingController _controller = TextEditingController();

  static const List<String> _quickPrompts = [
    'Diagnose my car',
    'Explain active DTCs & root cause',
    'Check DPF/FAP health',
    'Pre-purchase inspection summary',
  ];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _send(String prompt) {
    if (prompt.trim().isEmpty) return;
    _controller.clear();
    ref.read(aiCopilotMessagesProvider.notifier).runPrompt(prompt);
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.psychology_rounded, color: colors.accentCobalt, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Interactive AI Diagnostic Co-Pilot',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(
                      'Queries live Riverpod ECU, DPF, voltage & bus telemetry with structured tool cards',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 12),

          // Quick Diagnostic Prompt Chips
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final chip in _quickPrompts)
                ActionChip(
                  avatar: Icon(
                    Icons.bolt_rounded,
                    size: 16,
                    color: colors.accentCobalt,
                  ),
                  label: Text(chip),
                  onPressed: widget.isBusy ? null : () => _send(chip),
                ),
            ],
          ),

          const SizedBox(height: 14),
          const Divider(),
          const SizedBox(height: 12),

          // Message Stream
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 320, maxHeight: 540),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: widget.messages.length + (widget.isBusy ? 1 : 0),
              separatorBuilder: (_, __) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                if (widget.isBusy && index == widget.messages.length) {
                  return Row(
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colors.accentCobalt,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        'Running Tier 0 diagnostic tools...',
                        style: monoStyle(fontSize: 12, color: colors.textSecondary),
                      ),
                    ],
                  );
                }

                final msg = widget.messages[index];
                return _ChatMessageBubble(message: msg);
              },
            ),
          ),

          const SizedBox(height: 14),

          // Prompt Input Bar
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  enabled: !widget.isBusy,
                  decoration: const InputDecoration(
                    hintText: 'Ask about DTCs, DPF soot, boost leak, or inspection...',
                  ),
                  onSubmitted: _send,
                ),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                onPressed: widget.isBusy ? null : () => _send(_controller.text),
                icon: const Icon(Icons.send_rounded, size: 17),
                label: const Text('Ask'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ChatMessageBubble extends StatelessWidget {
  final AiChatMessage message;

  const _ChatMessageBubble({required this.message});

  @override
  Widget build(BuildContext context) {
    final colors = context.workshopColors;

    if (message.isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 460),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: colors.accentCobalt.withAlpha(40),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.accentCobalt.withAlpha(110)),
          ),
          child: Text(
            message.text,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Structured Tool Call Cards
        for (final tc in message.toolCalls) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.surfaceInset,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.terminal_rounded, size: 15, color: colors.statusBus),
                    const SizedBox(width: 6),
                    Text(
                      tc.toolName,
                      style: monoStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: colors.statusBus,
                      ),
                    ),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: colors.statusOkBg,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        tc.tierLabel,
                        style: monoStyle(fontSize: 10, color: colors.statusOk),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  tc.summary,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (tc.details.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    children: [
                      for (final entry in tc.details.entries)
                        Text(
                          '${entry.key}: ${entry.value}',
                          style: monoStyle(fontSize: 11, color: colors.textSecondary),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],

        // Plain-English Mechanic Explanation
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: colors.surfaceElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.borderSubtle),
          ),
          child: SelectableText(
            message.text,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Shared Small Status Pill
// ---------------------------------------------------------------------------

class _StatusPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final Color bgColor;

  const _StatusPill({
    required this.icon,
    required this.label,
    required this.color,
    required this.bgColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withAlpha(90)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(
            label,
            style: monoStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

// ---------------------------------------------------------------------------
// AI Co-Pilot & MCP Models & Riverpod Providers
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
        AiSafetyMode.standardWithApproval => 'Standard',
        AiSafetyMode.workshopExpert => 'Expert',
      };

  String get description => switch (this) {
        AiSafetyMode.readOnlyStrict =>
          'Tier 0 reads only. DTC clearing, actuator tests, and telecoding are blocked.',
        AiSafetyMode.standardWithApproval =>
          'Tier 0 reads auto-approved · Tier 1 requires confirm + snapshot · Tier 2 requires physical approval.',
        AiSafetyMode.workshopExpert =>
          'Tier 0 & Tier 1 auto-approved (with snapshots) · Tier 2 still requires physical approval.',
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
                'Staged BSI2004 lighting configuration change. A pre-write backup snapshot is saved automatically.',
            parameterLabel: 'Daytime Running Lights (DRL)',
            beforeValue: 'Disabled',
            afterValue: 'Dedicated DRL Bulbs',
            rawHexDiff: 'Zone 2104: 21 04 02 -> 21 04 01',
            preconditions: const [
              'Battery voltage >= 12.0 V',
              'Ignition ON, Engine OFF',
              'Pre-write BSI snapshot enabled',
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
                'Ask a question about this vehicle or choose a diagnostic check below. Read-only ECU, DTC, DPF, and bus telemetry tools run automatically.',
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

    if (lower.contains('dpf') ||
        lower.contains('fap') ||
        lower.contains('eolys')) {
      final eolysPct = dpf.eolysCapacityMl > 0
          ? (dpf.eolysRemainingMl / dpf.eolysCapacityMl * 100).round()
          : 0;
      toolCalls = [
        AiToolCallCard(
          toolName: 'pp2000_read_live_pids',
          tierLabel: 'Tier 0',
          summary:
              'Soot ${dpf.sootLoadPercent.toStringAsFixed(0)}% · ${dpf.diffPressureMbar.toStringAsFixed(1)} mbar · Eolys $eolysPct%',
          details: {
            'Soot Load':
                '${dpf.sootLoadPercent.toStringAsFixed(0)}% (${dpf.sootMassGrams.toStringAsFixed(1)} g)',
            'Diff Pressure': '${dpf.diffPressureMbar.toStringAsFixed(1)} mbar',
            'Exhaust Temp': '${dpf.exhaustTempC.toStringAsFixed(0)} °C',
            'Eolys':
                '${dpf.eolysRemainingMl.toStringAsFixed(0)} / ${dpf.eolysCapacityMl.toStringAsFixed(0)} mL ($eolysPct%)',
          },
        ),
      ];

      final healthVerdict = dpf.sootLoadPercent >= 80
          ? 'Soot load is high — forced stationary regeneration is recommended once coolant >= 65 °C.'
          : dpf.sootLoadPercent >= 55
              ? 'Soot load is moderate (${dpf.sootLoadPercent.toStringAsFixed(0)}%) — passive highway regeneration is due soon.'
              : 'DPF filter is healthy with low differential pressure.';

      reply = 'DPF Health (${vehicle.model})\n'
          '• $healthVerdict\n'
          '• Differential pressure: ${dpf.diffPressureMbar.toStringAsFixed(1)} mbar (normal < 50 mbar idle).\n'
          '• Eolys tank: ${dpf.eolysRemainingMl.toStringAsFixed(0)} mL ($eolysPct%) remaining.\n'
          '• Battery: ${voltage.toStringAsFixed(2)} V (${voltage >= 12.0 ? "OK" : "LOW"}).';
    } else if (lower.contains('dtc') ||
        lower.contains('root cause') ||
        lower.contains('fault')) {
      final allDtcs = ecus.expand((e) => e.dtcs).toList();
      final rootCauses = allDtcs.where((d) => !d.isCascadedSymptom).toList();
      final cascaded = allDtcs.where((d) => d.isCascadedSymptom).toList();

      toolCalls = [
        AiToolCallCard(
          toolName: 'pp2000_read_dtcs',
          tierLabel: 'Tier 0',
          summary:
              '${allDtcs.length} DTC(s) across ${ecus.where((e) => e.dtcs.isNotEmpty).length} ECU(s)',
          details: {
            for (final e in ecus.where((e) => e.dtcs.isNotEmpty))
              e.id: e.dtcs.map((d) => d.code).join(', '),
          },
        ),
        AiToolCallCard(
          toolName: 'pp2000_correlate_dtcs',
          tierLabel: 'Tier 0',
          summary:
              '${rootCauses.length} primary · ${cascaded.length} cascaded',
          details: const {},
        ),
      ];

      final buf = StringBuffer()..writeln('Root-Cause Fault Breakdown');
      if (allDtcs.isEmpty) {
        buf.writeln('No active or stored DTCs detected across the vehicle.');
      } else {
        for (final d in rootCauses) {
          final tag = d.active ? 'ACTIVE' : (d.pending ? 'PENDING' : 'STORED');
          buf.writeln('• ${d.code} (${d.ecuId} · $tag): ${d.description}');
        }
        if (cascaded.isNotEmpty) {
          buf.writeln('\nCascaded Network Symptoms (fix primary fault first):');
          for (final item in cascaded) {
            buf.writeln(
              '• ${item.code} (${item.ecuId}): Downstream of ${item.suspectedRootCauseEcu ?? "Engine ECU"}.',
            );
          }
        }
      }
      reply = buf.toString().trim();
    } else if (lower.contains('pre-purchase') ||
        lower.contains('inspection') ||
        lower.contains('buyer')) {
      final dam = vehicle.damCode != null ? damDecoder(vehicle.damCode!) : null;
      final presentCount =
          ecus.where((e) => e.status == EcuScanStatus.present).length;
      final allDtcs = ecus.expand((e) => e.dtcs).toList();
      final activeMil = allDtcs.where((d) => d.milOn).toList();

      toolCalls = [
        AiToolCallCard(
          toolName: 'pp2000_read_vin',
          tierLabel: 'Tier 0',
          summary: '${vehicle.vin} · ${vehicle.mileageKm} km',
          details: const {},
        ),
        AiToolCallCard(
          toolName: 'pp2000_global_test',
          tierLabel: 'Tier 0',
          summary:
              '$presentCount/${ecus.length} ECUs · ${allDtcs.length} DTC(s)',
          details: const {},
        ),
      ];

      reply = 'Pre-Purchase Inspection Summary\n'
          '• Vehicle: ${vehicle.make} ${vehicle.model} (${vehicle.vin}), ${vehicle.mileageKm} km${dam != null ? ', built ${dam.buildDate.toIso8601String().substring(0, 10)} at ${dam.factoryName}' : ''}.\n'
          '• Powertrain: ${activeMil.isNotEmpty ? "Active MIL fault ${activeMil.map((d) => d.code).join(", ")} — inspect boost hoses / turbo VGT solenoid." : "No MIL-on powertrain faults."}\n'
          '• DPF: Soot at ${dpf.sootLoadPercent.toStringAsFixed(0)}%, Eolys at ${dpf.eolysRemainingMl.toStringAsFixed(0)} mL.\n'
          '• Battery: ${voltage.toStringAsFixed(2)} V.\n'
          '• Verdict: 7.5 / 10 — Conditional Buy (resolve P0299 underboost first).';
    } else {
      final presentCount =
          ecus.where((e) => e.status == EcuScanStatus.present).length;
      final allDtcs = ecus.expand((e) => e.dtcs).toList();
      final primary = allDtcs.where((d) => !d.isCascadedSymptom).toList();
      final cascaded = allDtcs.where((d) => d.isCascadedSymptom).toList();

      toolCalls = [
        AiToolCallCard(
          toolName: 'pp2000_global_test',
          tierLabel: 'Tier 0',
          summary:
              '$presentCount/${ecus.length} ECUs · ${allDtcs.length} DTC(s) · ${logs.length} frames',
          details: const {},
        ),
        AiToolCallCard(
          toolName: 'pp2000_correlate_dtcs',
          tierLabel: 'Tier 0',
          summary: '${primary.length} primary · ${cascaded.length} cascaded',
          details: const {},
        ),
      ];

      reply = 'Vehicle Diagnosis — ${vehicle.make} ${vehicle.model}\n'
          '1. Top Priority: P0299 in EDC16C34 (Turbocharger underboost). Inspect intercooler hoses, vacuum lines, and turbo VGT electrovalve.\n'
          '2. Cascaded Symptom: U1208 in ESP_MK60 is triggered downstream by P0299 and should clear once resolved.\n'
          '3. Secondary: P1351 (glow plug relay/plugs), F40A (oil level gauge), F99C (left front sidelamp).\n'
          '4. DPF & Battery: Soot ${dpf.sootLoadPercent.toStringAsFixed(0)}% (healthy), battery ${voltage.toStringAsFixed(2)} V.';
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

class AiCopilotScreen extends ConsumerStatefulWidget {
  const AiCopilotScreen({super.key});

  @override
  ConsumerState<AiCopilotScreen> createState() => _AiCopilotScreenState();
}

class _AiCopilotScreenState extends ConsumerState<AiCopilotScreen> {
  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  static const List<({String label, String prompt})> _starterPrompts = [
    (label: 'Diagnose faults', prompt: 'Explain active DTCs & root cause'),
    (label: 'DPF health', prompt: 'Check DPF/FAP health'),
    (label: 'Pre-purchase check', prompt: 'Pre-purchase inspection summary'),
  ];

  @override
  void dispose() {
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _send(String prompt) {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return;
    _inputController.clear();
    ref.read(aiCopilotMessagesProvider.notifier).runPrompt(trimmed);
  }

  void _openMcpSetupModal(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (_) => const _McpSetupDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final mcpEnabled = ref.watch(mcpServerEnabledProvider);
    final safetyMode = ref.watch(mcpSafetyModeProvider);
    final proposals = ref.watch(pendingApprovalsProvider);
    final pendingProposals = proposals
        .where((p) => p.status == AiProposalStatus.pending)
        .toList(growable: false);
    final messages = ref.watch(aiCopilotMessagesProvider);
    final isBusy = ref.watch(aiCopilotBusyProvider);
    final voltage = ref.watch(batteryVoltageProvider).valueOrNull ?? 12.60;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Compact top bar
        Container(
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          decoration: BoxDecoration(
            color: c.surfaceBase,
            border: Border(bottom: BorderSide(color: c.borderSubtle)),
          ),
          child: Row(
            children: [
              Text(
                'AI Co-Pilot',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Spacer(),
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: mcpEnabled ? c.statusOk : c.statusMuted,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 7),
              Text(
                'MCP Server',
                style: TextStyle(fontSize: 12.5, color: c.textSecondary),
              ),
              const SizedBox(width: 6),
              Transform.scale(
                scale: 0.78,
                child: Switch.adaptive(
                  value: mcpEnabled,
                  onChanged: (val) =>
                      ref.read(mcpServerEnabledProvider.notifier).state = val,
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  side: BorderSide(color: c.borderSubtle),
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                onPressed: () => _openMcpSetupModal(context),
                child: const Text('MCP Setup'),
              ),
            ],
          ),
        ),

        // 2. Main area (optional Approval Card + Chat Stream + Input Bar)
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Focused Tier-2 Approval Card (only when pending)
                  if (pendingProposals.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
                      child: _ApprovalCard(
                        proposal: pendingProposals.first,
                        extraPendingCount: pendingProposals.length - 1,
                        voltage: voltage,
                        safetyMode: safetyMode,
                      ),
                    ),

                  // Clean chat / diagnostic stream
                  Expanded(
                    child: ListView.separated(
                      controller: _scrollController,
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                      itemCount: messages.length + (isBusy ? 1 : 0),
                      separatorBuilder: (_, __) => const SizedBox(height: 16),
                      itemBuilder: (context, index) {
                        if (isBusy && index == messages.length) {
                          return Row(
                            children: [
                              SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                  color: c.textSecondary,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                'Querying vehicle telemetry...',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: c.textSecondary,
                                ),
                              ),
                            ],
                          );
                        }
                        return _MessageItem(message: messages[index]);
                      },
                    ),
                  ),

                  // Starter prompts + clean bottom input bar
                  Container(
                    padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: c.borderSubtle)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            for (final item in _starterPrompts)
                              OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(0, 30),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  side: BorderSide(color: c.borderSubtle),
                                  foregroundColor: c.textSecondary,
                                  textStyle: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                onPressed:
                                    isBusy ? null : () => _send(item.prompt),
                                child: Text(item.label),
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _inputController,
                                enabled: !isBusy,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  color: c.textPrimary,
                                ),
                                decoration: const InputDecoration(
                                  hintText:
                                      'Ask about faults, DPF health, or live data...',
                                  contentPadding: EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 10,
                                  ),
                                ),
                                onSubmitted: _send,
                              ),
                            ),
                            const SizedBox(width: 10),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(72, 42),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                ),
                              ),
                              onPressed: isBusy
                                  ? null
                                  : () => _send(_inputController.text),
                              child: const Text('Send'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Focused Tier-2 Approval Card
// ---------------------------------------------------------------------------

class _ApprovalCard extends ConsumerWidget {
  final AiProposal proposal;
  final int extraPendingCount;
  final double voltage;
  final AiSafetyMode safetyMode;

  const _ApprovalCard({
    required this.proposal,
    required this.extraPendingCount,
    required this.voltage,
    required this.safetyMode,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.workshopColors;
    final voltageOk = voltage >= 12.0;
    final readOnlyBlocked = safetyMode == AiSafetyMode.readOnlyStrict;
    final canApprove = voltageOk && !readOnlyBlocked;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.surfaceCard,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: c.statusCaution,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  proposal.title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: c.textPrimary,
                  ),
                ),
              ),
              Text(
                extraPendingCount > 0
                    ? '${proposal.ecuId} · +$extraPendingCount more'
                    : proposal.ecuId,
                style: monoStyle(fontSize: 11.5, color: c.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Concise before / after diff
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: c.surfaceInset,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: c.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    style: monoStyle(fontSize: 12, color: c.textPrimary),
                    children: [
                      TextSpan(
                        text: proposal.beforeValue,
                        style: TextStyle(color: c.textSecondary),
                      ),
                      TextSpan(
                        text: '  →  ',
                        style: TextStyle(color: c.textSecondary),
                      ),
                      TextSpan(
                        text: proposal.afterValue,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: c.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  proposal.rawHexDiff,
                  style: monoStyle(fontSize: 11, color: c.textSecondary),
                ),
              ],
            ),
          ),

          if (readOnlyBlocked) ...[
            const SizedBox(height: 8),
            Text(
              'Read-Only mode is active. Change safety mode in MCP Setup to approve.',
              style: TextStyle(fontSize: 12, color: c.statusWarn),
            ),
          ],

          const SizedBox(height: 12),

          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: voltageOk ? c.statusOk : c.statusFault,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '${voltage.toStringAsFixed(1)} V ${voltageOk ? "OK" : "LOW"}',
                style: monoStyle(
                  fontSize: 12,
                  color: voltageOk ? c.textSecondary : c.statusFault,
                ),
              ),
              const Spacer(),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  side: BorderSide(color: c.borderSubtle),
                  foregroundColor: c.textSecondary,
                ),
                onPressed: () {
                  ref.read(pendingApprovalsProvider.notifier).reject(proposal.id);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Rejected: ${proposal.title}')),
                  );
                },
                child: const Text('Reject'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                ),
                onPressed: canApprove
                    ? () async {
                        final ok = await ref
                            .read(pendingApprovalsProvider.notifier)
                            .approveAndExecute(proposal.id, voltage);
                        if (context.mounted && ok) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('Approved: ${proposal.title}'),
                            ),
                          );
                        }
                      }
                    : null,
                child: const Text('Approve'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Minimal Chat Message Item
// ---------------------------------------------------------------------------

class _MessageItem extends StatelessWidget {
  final AiChatMessage message;

  const _MessageItem({required this.message});

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;

    if (message.isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 480),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: c.surfaceCard,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: c.borderSubtle),
          ),
          child: Text(
            message.text,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (message.toolCalls.isNotEmpty) ...[
          for (final tc in message.toolCalls)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '↳ ${tc.toolName} · ${tc.summary}',
                style: monoStyle(fontSize: 11.5, color: c.textSecondary),
              ),
            ),
          const SizedBox(height: 6),
        ],
        SelectableText(
          message.text,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.5),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Clean MCP Setup Modal Dialog (hides config clutter until needed)
// ---------------------------------------------------------------------------

class _McpSetupDialog extends ConsumerWidget {
  const _McpSetupDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.workshopColors;
    final pairingToken = ref.watch(mcpPairingTokenProvider);
    final safetyMode = ref.watch(mcpSafetyModeProvider);
    final snippet = buildMcpConfigSnippet(pairingToken);

    return AlertDialog(
      title: const Text('MCP Server Setup'),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Pairing token
              Text(
                'PAIRING TOKEN',
                style: Theme.of(context).textTheme.labelSmall,
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: c.surfaceInset,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: c.borderSubtle),
                ),
                child: Row(
                  children: [
                    Text(
                      '${pairingToken.substring(0, 3)} ${pairingToken.substring(3)}',
                      style: monoStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: c.textPrimary,
                        letterSpacing: 2.0,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Copy token',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: pairingToken));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Token copied.')),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded, size: 17),
                    ),
                    IconButton(
                      tooltip: 'Regenerate token',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        ref.read(mcpPairingTokenProvider.notifier).state =
                            generateSixDigitToken();
                      },
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 16),

              // Safety mode
              Text(
                'SAFETY MODE',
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
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
                selected: {safetyMode},
                onSelectionChanged: (selection) {
                  if (selection.isNotEmpty) {
                    ref.read(mcpSafetyModeProvider.notifier).state =
                        selection.first;
                  }
                },
              ),
              const SizedBox(height: 6),
              Text(
                safetyMode.description,
                style: Theme.of(context).textTheme.bodySmall,
              ),

              const SizedBox(height: 16),

              // Claude / Cursor JSON snippet
              Row(
                children: [
                  Text(
                    'CLAUDE / CURSOR JSON',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                  const Spacer(),
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: snippet));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('MCP JSON config copied to clipboard.'),
                        ),
                      );
                    },
                    child: const Text('Copy JSON'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: c.surfaceInset,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: c.borderSubtle),
                ),
                child: SelectableText(
                  snippet,
                  style: monoStyle(
                    fontSize: 11,
                    color: c.textSecondary,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

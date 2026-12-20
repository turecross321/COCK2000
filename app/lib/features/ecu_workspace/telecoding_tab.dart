import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

final _telecodingWritingProvider = StateProvider<bool>((ref) => false);

class TelecodingTab extends ConsumerWidget {
  const TelecodingTab({super.key});

  bool _isBinaryToggle(List<String> allowed) {
    if (allowed.length != 2) return false;
    final pair = allowed.map((e) => e.toLowerCase()).toSet();
    return pair.containsAll({'enabled', 'disabled'}) ||
        pair.containsAll({'present', 'absent'});
  }

  bool _binaryToBool(String val) {
    final lower = val.toLowerCase();
    return lower == 'enabled' || lower == 'present';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wc = context.workshopColors;
    final params = ref.watch(telecodingParamsProvider);
    final snapshots = ref.watch(telecodingSnapshotsProvider);
    final voltage = ref.watch(batteryVoltageProvider).valueOrNull ?? 12.6;
    final isWriting = ref.watch(_telecodingWritingProvider);
    final ecu = ref.watch(selectedEcuProvider);

    final dirtyParams = params.where((p) => p.isDirty).toList();
    final voltageBlocked = voltage < 11.8;
    final voltageCaution = voltage >= 11.8 && voltage < 12.2;

    // Group parameters by group name
    final grouped = <String, List<TelecodingParam>>{};
    for (final p in params) {
      grouped.putIfAbsent(p.group, () => []).add(p);
    }

    final timeFmt = DateFormat('yyyy-MM-dd HH:mm:ss');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Mandatory Auto-Backup & Voltage Gate Header
        Container(
          padding: const EdgeInsets.all(12),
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
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: wc.statusOkBg,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(
                        color: wc.statusOk.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.backup_outlined,
                            size: 15, color: wc.statusOk),
                        const SizedBox(width: 6),
                        Text(
                          'Auto-Backup Snapshot Before Write: MANDATORY',
                          style: monoStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: wc.statusOk,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: voltageBlocked
                          ? wc.statusFaultBg
                          : (voltageCaution ? wc.statusWarnBg : wc.statusOkBg),
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(
                        color: (voltageBlocked
                                ? wc.statusFault
                                : (voltageCaution ? wc.statusWarn : wc.statusOk))
                            .withValues(alpha: 0.5),
                      ),
                    ),
                    child: Text(
                      voltageBlocked
                          ? 'LOW BATTERY ${voltage.toStringAsFixed(2)}V (<11.8V WRITE BLOCKED)'
                          : 'WRITE GATE: ${voltage.toStringAsFixed(2)}V ${voltageCaution ? '(CONNECT CHARGER)' : 'OK'}',
                      style: monoStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: voltageBlocked
                            ? wc.statusFault
                            : (voltageCaution ? wc.statusWarn : wc.statusOk),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Main Scrollable Editor + Staged Diff + Backup History
        Expanded(
          child: ListView(
            children: [
              // Before vs After Staged Diff Review Table
              if (dirtyParams.isNotEmpty) ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: wc.statusCautionBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: wc.statusCaution.withValues(alpha: 0.65),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.difference_outlined,
                              size: 18, color: wc.statusCaution),
                          const SizedBox(width: 8),
                          Text(
                            'STAGED DIFF REVIEW (${dirtyParams.length} PARAMETER${dirtyParams.length == 1 ? '' : 'S'} MODIFIED)',
                            style: monoStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: wc.statusCaution,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Container(
                        decoration: BoxDecoration(
                          color: wc.surfaceCard,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: wc.borderSubtle),
                        ),
                        child: Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    flex: 3,
                                    child: Text(
                                      'PARAMETER',
                                      style: monoStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                        color: wc.textSecondary,
                                      ),
                                    ),
                                  ),
                                  Expanded(
                                    flex: 2,
                                    child: Text(
                                      'BEFORE',
                                      style: monoStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                        color: wc.textSecondary,
                                      ),
                                    ),
                                  ),
                                  Expanded(
                                    flex: 2,
                                    child: Text(
                                      'AFTER (STAGED)',
                                      style: monoStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                        color: wc.statusCaution,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Divider(height: 1),
                            for (final p in dirtyParams)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      flex: 3,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            p.label,
                                            style: const TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          Text(
                                            'Zone ${p.rawZoneHex}',
                                            style: monoStyle(
                                              fontSize: 10.5,
                                              color: wc.textSecondary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Expanded(
                                      flex: 2,
                                      child: Text(
                                        p.currentValue,
                                        style: monoStyle(
                                          fontSize: 12,
                                          color: wc.textSecondary,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      flex: 2,
                                      child: Text(
                                        p.stagedValue ?? p.currentValue,
                                        style: monoStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: wc.statusCaution,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // Grouped Telecoding Parameter Cards
              for (final entry in grouped.entries) ...[
                Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: wc.surfaceCard,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: wc.borderSubtle),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        child: Text(
                          entry.key.toUpperCase(),
                          style: monoStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: wc.accentCobalt,
                          ),
                        ),
                      ),
                      const Divider(height: 1),
                      for (int i = 0; i < entry.value.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        _TelecodingRow(
                          param: entry.value[i],
                          isBinary: _isBinaryToggle(entry.value[i].allowedValues),
                          binaryValue: _binaryToBool(
                            entry.value[i].stagedValue ??
                                entry.value[i].currentValue,
                          ),
                          onChanged: (val) => ref
                              .read(telecodingParamsProvider.notifier)
                              .stageValue(entry.value[i].key, val),
                        ),
                      ],
                    ],
                  ),
                ),
              ],

              // Timestamped Backup History & One-Click Rollback
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: wc.surfaceCard,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: wc.borderSubtle),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.history_rounded,
                            size: 18, color: wc.textSecondary),
                        const SizedBox(width: 8),
                        Text(
                          'TELECODING BACKUP HISTORY (${snapshots.length})',
                          style: monoStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: wc.textSecondary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    for (final snap in snapshots)
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: wc.surfaceInset,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: wc.borderSubtle),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    snap.note,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${snap.ecuId} · ${timeFmt.format(snap.createdAt)} · ${snap.values.length} params',
                                    style: monoStyle(
                                      fontSize: 11,
                                      color: wc.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: voltageBlocked || isWriting
                                  ? null
                                  : () async {
                                      final ok = await ref
                                          .read(
                                              telecodingParamsProvider.notifier)
                                          .rollbackToSnapshot(snap);
                                      if (ok && context.mounted) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              'Rolled back ${snap.ecuId} to "${snap.note}".',
                                            ),
                                          ),
                                        );
                                      }
                                    },
                              icon: const Icon(Icons.restore_rounded, size: 16),
                              label: const Text('Rollback'),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),

        // Bottom Staging Action Bar
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: wc.surfaceCard,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: dirtyParams.isNotEmpty
                  ? wc.statusCaution.withValues(alpha: 0.65)
                  : wc.borderSubtle,
            ),
          ),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                dirtyParams.isEmpty
                    ? '${ecu?.id ?? 'BSI2004'} · No staged changes'
                    : '${dirtyParams.length} change(s) staged · Pre-write snapshot will be saved automatically',
                style: monoStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: dirtyParams.isNotEmpty
                      ? wc.statusCaution
                      : wc.textSecondary,
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OutlinedButton(
                    onPressed: dirtyParams.isNotEmpty && !isWriting
                        ? () => ref
                            .read(telecodingParamsProvider.notifier)
                            .discardChanges()
                        : null,
                    child: const Text('Discard'),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: voltageBlocked
                          ? wc.statusMuted
                          : wc.statusCaution,
                      foregroundColor: Colors.white,
                    ),
                    onPressed:
                        dirtyParams.isNotEmpty && !voltageBlocked && !isWriting
                            ? () async {
                                ref
                                    .read(_telecodingWritingProvider.notifier)
                                    .state = true;
                                final ok = await ref
                                    .read(telecodingParamsProvider.notifier)
                                    .writeStagedChanges();
                                ref
                                    .read(_telecodingWritingProvider.notifier)
                                    .state = false;
                                if (ok && context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Auto-backup archived & telecoding written + verified (0x7B C0).',
                                      ),
                                    ),
                                  );
                                }
                              }
                            : null,
                    icon: isWriting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.save_outlined, size: 18),
                    label: Text(
                      voltageBlocked
                          ? 'Write Blocked (<11.8V)'
                          : 'Backup & Write to ECU',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TelecodingRow extends StatelessWidget {
  final TelecodingParam param;
  final bool isBinary;
  final bool binaryValue;
  final ValueChanged<String> onChanged;

  const _TelecodingRow({
    required this.param,
    required this.isBinary,
    required this.binaryValue,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    final effectiveValue = param.stagedValue ?? param.currentValue;

    return Container(
      decoration: BoxDecoration(
        color: param.isDirty
            ? wc.statusCaution.withValues(alpha: 0.08)
            : Colors.transparent,
        border: param.isDirty
            ? Border(left: BorderSide(color: wc.statusCaution, width: 3.5))
            : null,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        param.label,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    if (param.isDirty) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: wc.statusCautionBg,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          'MODIFIED',
                          style: monoStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: wc.statusCaution,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  'Zone ${param.rawZoneHex} · Current: ${param.currentValue}',
                  style: monoStyle(fontSize: 11, color: wc.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (isBinary)
            Switch(
              value: binaryValue,
              activeTrackColor: wc.statusCaution,
              onChanged: (checked) {
                final onVal = param.allowedValues.firstWhere(
                  (v) =>
                      v.toLowerCase() == 'enabled' ||
                      v.toLowerCase() == 'present',
                  orElse: () => param.allowedValues.last,
                );
                final offVal = param.allowedValues.firstWhere(
                  (v) =>
                      v.toLowerCase() == 'disabled' ||
                      v.toLowerCase() == 'absent',
                  orElse: () => param.allowedValues.first,
                );
                onChanged(checked ? onVal : offVal);
              },
            )
          else
            SizedBox(
              width: 220,
              child: DropdownButtonFormField<String>(
                initialValue: effectiveValue,
                isExpanded: true,
                decoration: const InputDecoration(
                  isDense: true,
                  contentPadding:
                      EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                ),
                items: [
                  for (final opt in param.allowedValues)
                    DropdownMenuItem<String>(
                      value: opt,
                      child: Text(
                        opt,
                        style: const TextStyle(fontSize: 12.5),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (v) {
                  if (v != null) onChanged(v);
                },
              ),
            ),
        ],
      ),
    );
  }
}

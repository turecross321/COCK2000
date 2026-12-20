import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

final _telecodingWritingProvider = StateProvider<bool>((ref) => false);

class TelecodingTab extends ConsumerWidget {
  const TelecodingTab({super.key});

  Future<void> _showBackupsModal(
    BuildContext context,
    WidgetRef ref,
    List<TelecodingSnapshot> snapshots,
    bool voltageBlocked,
  ) async {
    final wc = context.workshopColors;
    final timeFmt = DateFormat('yyyy-MM-dd HH:mm');

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: wc.surfaceCard,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: wc.borderSubtle),
          ),
          title: const Text('Telecoding Backups'),
          content: SizedBox(
            width: 480,
            child: snapshots.isEmpty
                ? Text(
                    'No backup snapshots recorded yet.',
                    style: TextStyle(fontSize: 13, color: wc.textSecondary),
                  )
                : SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (int i = 0; i < snapshots.length; i++) ...[
                          if (i > 0) Divider(height: 1, color: wc.borderSubtle),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        snapshots[i].note,
                                        style: const TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${snapshots[i].ecuId} · ${timeFmt.format(snapshots[i].createdAt)} · ${snapshots[i].values.length} params',
                                        style: monoStyle(
                                          fontSize: 11.5,
                                          color: wc.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 12),
                                OutlinedButton(
                                  onPressed: voltageBlocked
                                      ? null
                                      : () async {
                                          Navigator.of(ctx).pop();
                                          final ok = await ref
                                              .read(telecodingParamsProvider
                                                  .notifier)
                                              .rollbackToSnapshot(snapshots[i]);
                                          if (ok && context.mounted) {
                                            ScaffoldMessenger.of(context)
                                                .showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  'Rolled back ${snapshots[i].ecuId} to "${snapshots[i].note}".',
                                                ),
                                              ),
                                            );
                                          }
                                        },
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(0, 34),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    side: BorderSide(color: wc.borderSubtle),
                                  ),
                                  child: const Text(
                                    'Rollback',
                                    style: TextStyle(fontSize: 12.5),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showReviewAndWriteModal(
    BuildContext context,
    WidgetRef ref,
    List<TelecodingParam> dirtyParams,
  ) async {
    final wc = context.workshopColors;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          backgroundColor: wc.surfaceCard,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: wc.borderSubtle),
          ),
          title: Text(
            'Review ${dirtyParams.length} ${dirtyParams.length == 1 ? 'change' : 'changes'}',
          ),
          content: SizedBox(
            width: 500,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'An automatic backup snapshot will be saved before writing to the ECU.',
                    style: TextStyle(fontSize: 13, color: wc.textSecondary),
                  ),
                  const SizedBox(height: 16),
                  // Diff table header
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: Text(
                            'PARAMETER',
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(
                            'BEFORE',
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(
                            'AFTER',
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: wc.borderSubtle),
                  for (final p in dirtyParams) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  p.label,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                Text(
                                  'Zone ${p.rawZoneHex}',
                                  style: monoStyle(
                                    fontSize: 11,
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
                                fontWeight: FontWeight.w600,
                                color: wc.statusWarn,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: wc.borderSubtle),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Backup & Write'),
            ),
          ],
        );
      },
    );

    if (confirmed == true) {
      ref.read(_telecodingWritingProvider.notifier).state = true;
      final ok =
          await ref.read(telecodingParamsProvider.notifier).writeStagedChanges();
      ref.read(_telecodingWritingProvider.notifier).state = false;
      if (ok && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Backup archived and telecoding written to ECU.'),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wc = context.workshopColors;
    final params = ref.watch(telecodingParamsProvider);
    final snapshots = ref.watch(telecodingSnapshotsProvider);
    final voltage = ref.watch(batteryVoltageProvider).valueOrNull ?? 12.6;
    final isWriting = ref.watch(_telecodingWritingProvider);

    final dirtyParams = params.where((p) => p.isDirty).toList();
    final voltageBlocked = voltage < 11.8;
    final voltageCaution = voltage >= 11.8 && voltage < 12.2;

    // Group parameters by group name
    final grouped = <String, List<TelecodingParam>>{};
    for (final p in params) {
      grouped.putIfAbsent(p.group, () => []).add(p);
    }

    final voltageDotColor = voltageBlocked
        ? wc.statusFault
        : (voltageCaution ? wc.statusWarn : wc.statusOk);
    final voltageLabel = voltageBlocked
        ? '${voltage.toStringAsFixed(1)} V · Write blocked (<11.8 V)'
        : '${voltage.toStringAsFixed(1)} V · ${voltageCaution ? 'Connect charger' : 'Ready · Auto-backup enabled'}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Quiet top status line + Backups modal button
        Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: voltageDotColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                voltageLabel,
                style: monoStyle(
                  fontSize: 12.5,
                  color: voltageBlocked ? wc.statusFault : wc.textSecondary,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            OutlinedButton(
              onPressed: () =>
                  _showBackupsModal(context, ref, snapshots, voltageBlocked),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 34),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                side: BorderSide(color: wc.borderSubtle),
              ),
              child: Text(
                'Backups (${snapshots.length})',
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Clean 2-column settings table
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: wc.surfaceCard,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: wc.borderSubtle),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: ListView(
                children: [
                  // Table column header
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'PARAMETER',
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        ),
                        SizedBox(
                          width: 240,
                          child: Text(
                            'VALUE',
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: wc.borderSubtle),
                  for (final entry in grouped.entries) ...[
                    Container(
                      color: wc.surfaceInset,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Text(
                        entry.key,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: wc.textSecondary,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ),
                    Divider(height: 1, color: wc.borderSubtle),
                    for (int i = 0; i < entry.value.length; i++) ...[
                      if (i > 0) Divider(height: 1, color: wc.borderSubtle),
                      _TelecodingSettingRow(
                        param: entry.value[i],
                        onChanged: (val) => ref
                            .read(telecodingParamsProvider.notifier)
                            .stageValue(entry.value[i].key, val),
                      ),
                    ],
                    Divider(height: 1, color: wc.borderSubtle),
                  ],
                ],
              ),
            ),
          ),
        ),

        // Sticky bottom action bar ONLY when changes are staged
        if (dirtyParams.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: wc.surfaceCard,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: wc.borderSubtle),
            ),
            child: Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: wc.statusWarn,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '${dirtyParams.length} ${dirtyParams.length == 1 ? 'change' : 'changes'} staged',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: wc.textPrimary,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: isWriting
                      ? null
                      : () => ref
                          .read(telecodingParamsProvider.notifier)
                          .discardChanges(),
                  style: TextButton.styleFrom(
                    foregroundColor: wc.textSecondary,
                  ),
                  child: const Text('Discard'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: voltageBlocked || isWriting
                      ? null
                      : () =>
                          _showReviewAndWriteModal(context, ref, dirtyParams),
                  child: isWriting
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          voltageBlocked
                              ? 'Blocked (<11.8 V)'
                              : 'Review & Write',
                        ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _TelecodingSettingRow extends StatelessWidget {
  final TelecodingParam param;
  final ValueChanged<String> onChanged;

  const _TelecodingSettingRow({
    required this.param,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final wc = context.workshopColors;
    final effectiveValue = param.stagedValue ?? param.currentValue;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                if (param.isDirty) ...[
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: wc.statusWarn,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        param.label,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: wc.textPrimary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (param.description.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          param.description,
                          style: TextStyle(
                            fontSize: 12,
                            color: wc.textSecondary,
                            height: 1.35,
                          ),
                        ),
                      ],
                      const SizedBox(height: 4),
                      Text(
                        param.isDirty
                            ? 'Zone ${param.rawZoneHex} · was ${param.currentValue}'
                            : 'Zone ${param.rawZoneHex}',
                        style: monoStyle(
                          fontSize: 11,
                          color: wc.statusMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          SizedBox(
            width: 240,
            child: DropdownButtonFormField<String>(
              initialValue: effectiveValue,
              isExpanded: true,
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: wc.surfaceInset,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: wc.borderSubtle),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: wc.borderSubtle),
                ),
              ),
              items: [
                for (final opt in param.allowedValues)
                  DropdownMenuItem<String>(
                    value: opt,
                    child: Text(
                      opt,
                      style: const TextStyle(fontSize: 13),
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

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

final _garageSearchQueryProvider = StateProvider<String>((ref) => '');
final _garageBrandFilterProvider = StateProvider<String>((ref) => 'ALL');

class GarageScreen extends ConsumerWidget {
  const GarageScreen({super.key});

  static const List<({String id, String label})> _brandFilters = [
    (id: 'ALL', label: 'All'),
    (id: 'PEUGEOT', label: 'Peugeot'),
    (id: 'CITROEN', label: 'Citroën'),
    (id: 'DS', label: 'DS'),
    (id: 'OPEL', label: 'Opel'),
  ];

  void _openDamDecoderDialog(BuildContext context, String initialDam) {
    showDialog<void>(
      context: context,
      builder: (_) => _DamDecoderDialog(initialDam: initialDam),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.workshopColors;
    final activeVehicle = ref.watch(activeGarageVehicleProvider);
    final selectedAsset = ref.watch(selectedVehicleAssetProvider);
    final assetsAsync = ref.watch(vehicleAssetsProvider);
    final searchQuery = ref.watch(_garageSearchQueryProvider);
    final brandFilter = ref.watch(_garageBrandFilterProvider);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 720;
        final horizontalPad = isWide ? 28.0 : 16.0;

        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                horizontalPad,
                isWide ? 24 : 16,
                horizontalPad,
                16,
              ),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Compact single-row active vehicle header
                    _ActiveVehicleHeader(
                      vehicle: activeVehicle,
                      compact: !isWide,
                      onRunScan: () {
                        ref.read(activeDestinationProvider.notifier).state =
                            AppDestination.globalTest;
                        ref.read(ecuNodesProvider.notifier).startGlobalTest();
                      },
                      onOpenDamDecoder: () => _openDamDecoderDialog(
                        context,
                        activeVehicle.damCode ?? '1184289',
                      ),
                    ),
                    const SizedBox(height: 20),

                    // Brand filter tabs + compact search field on one row
                    if (isWide)
                      Row(
                        children: [
                          _BrandFilterTabs(
                            filters: _brandFilters,
                            selectedId: brandFilter,
                            onSelect: (id) {
                              ref
                                  .read(_garageBrandFilterProvider.notifier)
                                  .state = id;
                            },
                          ),
                          const Spacer(),
                          SizedBox(
                            width: 240,
                            height: 36,
                            child: _SearchInput(
                              onChanged: (v) => ref
                                  .read(_garageSearchQueryProvider.notifier)
                                  .state = v,
                            ),
                          ),
                        ],
                      )
                    else
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: _BrandFilterTabs(
                              filters: _brandFilters,
                              selectedId: brandFilter,
                              onSelect: (id) {
                                ref
                                    .read(_garageBrandFilterProvider.notifier)
                                    .state = id;
                              },
                            ),
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            height: 38,
                            child: _SearchInput(
                              onChanged: (v) => ref
                                  .read(_garageSearchQueryProvider.notifier)
                                  .state = v,
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),

            // Responsive OG DiagBox Vehicle Grid
            assetsAsync.when(
              loading: () => const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              ),
              error: (err, _) => SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: horizontalPad),
                  child: Text(
                    'Could not load vehicle catalog: $err',
                    style: TextStyle(color: c.textSecondary, fontSize: 13),
                  ),
                ),
              ),
              data: (assets) {
                final q = searchQuery.trim().toLowerCase();
                final filtered = assets.where((a) {
                  if (brandFilter != 'ALL' &&
                      a.brand.toUpperCase() != brandFilter) {
                    return false;
                  }
                  if (q.isEmpty) return true;
                  return a.modelName.toLowerCase().contains(q) ||
                      a.brand.toLowerCase().contains(q) ||
                      a.projectCode.toLowerCase().contains(q) ||
                      a.architecture.toLowerCase().contains(q);
                }).toList();

                if (filtered.isEmpty) {
                  return SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(40),
                      child: Center(
                        child: Text(
                          'No vehicles match "$searchQuery".',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ),
                  );
                }

                final crossAxisCount = constraints.maxWidth >= 960
                    ? 4
                    : constraints.maxWidth >= 640
                        ? 3
                        : 2;

                return SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPad,
                    4,
                    horizontalPad,
                    32,
                  ),
                  sliver: SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: crossAxisCount,
                      mainAxisSpacing: 16,
                      crossAxisSpacing: 16,
                      childAspectRatio: 1.15,
                    ),
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final asset = filtered[index];
                        final isSelected = selectedAsset?.id == asset.id ||
                            activeVehicle.imageAssetPath == asset.assetPath;
                        return _VehicleCard(
                          asset: asset,
                          selected: isSelected,
                          onTap: () {
                            ref
                                .read(selectedVehicleAssetProvider.notifier)
                                .state = asset;
                            final garageEntry = ref
                                .read(garageVehiclesProvider.notifier)
                                .selectOrCreateFromAsset(asset);
                            ref
                                .read(activeGarageVehicleProvider.notifier)
                                .state = garageEntry;
                          },
                        );
                      },
                      childCount: filtered.length,
                    ),
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Active Vehicle Compact Header
// ---------------------------------------------------------------------------

class _ActiveVehicleHeader extends StatelessWidget {
  final GarageVehicle vehicle;
  final bool compact;
  final VoidCallback onRunScan;
  final VoidCallback onOpenDamDecoder;

  const _ActiveVehicleHeader({
    required this.vehicle,
    required this.compact,
    required this.onRunScan,
    required this.onOpenDamDecoder,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;

    final thumbnail = Container(
      width: 120,
      height: 72,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: c.surfaceInset,
        borderRadius: BorderRadius.circular(8),
      ),
      child: _VehicleAssetImage(assetPath: vehicle.imageAssetPath),
    );

    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '${vehicle.make} ${vehicle.model}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 4),
        Text(
          vehicle.vin,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: monoStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w400,
            color: c.statusMuted,
          ),
        ),
      ],
    );

    final actions = Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TextButton(
          onPressed: onOpenDamDecoder,
          child: const Text('DAM Decoder'),
        ),
        FilledButton(
          onPressed: onRunScan,
          child: const Text('Run Scan'),
        ),
      ],
    );

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.surfaceCard,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.borderSubtle),
      ),
      child: compact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    thumbnail,
                    const SizedBox(width: 14),
                    Expanded(child: titleBlock),
                  ],
                ),
                const SizedBox(height: 12),
                actions,
              ],
            )
          : Row(
              children: [
                thumbnail,
                const SizedBox(width: 16),
                Expanded(child: titleBlock),
                const SizedBox(width: 16),
                actions,
              ],
            ),
    );
  }
}

// ---------------------------------------------------------------------------
// Brand Filter Tabs & Search Field
// ---------------------------------------------------------------------------

class _BrandFilterTabs extends StatelessWidget {
  final List<({String id, String label})> filters;
  final String selectedId;
  final ValueChanged<String> onSelect;

  const _BrandFilterTabs({
    required this.filters,
    required this.selectedId,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final filter in filters) ...[
          Material(
            color: filter.id == selectedId ? c.surfaceInset : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
            child: InkWell(
              borderRadius: BorderRadius.circular(7),
              onTap: () => onSelect(filter.id),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                child: Text(
                  filter.label,
                  style: TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 13,
                    fontWeight: filter.id == selectedId
                        ? FontWeight.w600
                        : FontWeight.w400,
                    color: filter.id == selectedId
                        ? c.textPrimary
                        : c.textSecondary,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 2),
        ],
      ],
    );
  }
}

class _SearchInput extends StatelessWidget {
  final ValueChanged<String> onChanged;

  const _SearchInput({required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    return TextField(
      onChanged: onChanged,
      style: TextStyle(fontSize: 13, color: c.textPrimary),
      decoration: InputDecoration(
        hintText: 'Search models...',
        prefixIcon: Icon(
          Icons.search_rounded,
          size: 17,
          color: c.statusMuted,
        ),
        prefixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 36),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
        isDense: true,
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Minimal Vehicle Card
// ---------------------------------------------------------------------------

class _VehicleCard extends StatelessWidget {
  final VehicleAsset asset;
  final bool selected;
  final VoidCallback onTap;

  const _VehicleCard({
    required this.asset,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final subtitle = asset.projectCode.isNotEmpty
        ? '${asset.projectCode} · ${asset.architecture}'
        : asset.architecture;

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: c.surfaceCard,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? c.accentCobalt : c.borderSubtle,
            width: 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: c.surfaceInset,
                  borderRadius: BorderRadius.circular(7),
                ),
                child: _VehicleAssetImage(assetPath: asset.assetPath),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              asset.modelName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                    fontSize: 13.5,
                  ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: monoStyle(
                fontSize: 11,
                fontWeight: FontWeight.w400,
                color: c.statusMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VehicleAssetImage extends StatelessWidget {
  final String? assetPath;

  const _VehicleAssetImage({required this.assetPath});

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    if (assetPath == null || assetPath!.isEmpty) {
      return Center(
        child: Icon(Icons.directions_car_outlined, size: 36, color: c.statusMuted),
      );
    }
    return Image.asset(
      assetPath!,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, __, ___) => Center(
        child: Icon(Icons.directions_car_outlined, size: 32, color: c.statusMuted),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// DAM / OPR Decoder Modal Dialog
// ---------------------------------------------------------------------------

class _DamDecoderDialog extends StatefulWidget {
  final String initialDam;

  const _DamDecoderDialog({required this.initialDam});

  @override
  State<_DamDecoderDialog> createState() => _DamDecoderDialogState();
}

class _DamDecoderDialogState extends State<_DamDecoderDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialDam);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final decoded = damDecoder(_controller.text);
    final dateFmt = DateFormat('d MMM yyyy');

    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'DAM / OPR Decoder',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              Text(
                'Enter the 5-digit OPR number and optional 2-character plant code from the B-pillar sticker.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _controller,
                autofocus: true,
                style: monoStyle(fontSize: 14, color: c.textPrimary),
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  hintText: 'e.g. 11842 89',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              if (decoded != null)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: c.surfaceInset,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: c.borderSubtle),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            'OPR ${decoded.oprNumber}',
                            style: monoStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: c.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Text(
                            dateFmt.format(decoded.buildDate),
                            style: monoStyle(
                              fontSize: 12,
                              color: c.textSecondary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        decoded.factoryName,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                )
              else
                Text(
                  'Expected 4–5 digits + optional 2-char factory code.',
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: c.statusWarn),
                ),
              const SizedBox(height: 10),
              Row(
                children: [
                  for (final sample in const ['11842 89', '09612 88', '14510 CJ'])
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: () {
                          _controller.text = sample;
                          setState(() {});
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 4,
                          ),
                          child: Text(
                            sample,
                            style: monoStyle(
                              fontSize: 11,
                              color: c.statusMuted,
                            ),
                          ),
                        ),
                      ),
                    ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Close'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

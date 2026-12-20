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

  static const List<String> _brandFilters = [
    'ALL',
    'PEUGEOT',
    'CITROEN',
    'DS',
    'OPEL',
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.workshopColors;
    final activeVehicle = ref.watch(activeGarageVehicleProvider);
    final savedVehicles = ref.watch(garageVehiclesProvider);
    final selectedAsset = ref.watch(selectedVehicleAssetProvider);
    final assetsAsync = ref.watch(vehicleAssetsProvider);
    final searchQuery = ref.watch(_garageSearchQueryProvider);
    final brandFilter = ref.watch(_garageBrandFilterProvider);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 900;

        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'My Garage & Vehicle Identification',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'OG DiagBox vehicle profiles, instant PSA DAM / OPR / RPO build decoder & saved VIN roster',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 16),

                    // Top Hero + Inline DAM Decoder
                    if (isWide)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 3,
                            child: _ActiveVehicleHeroCard(
                              vehicle: activeVehicle,
                              onRunGlobalTest: () {
                                ref
                                    .read(activeDestinationProvider.notifier)
                                    .state = AppDestination.globalTest;
                                ref
                                    .read(ecuNodesProvider.notifier)
                                    .startGlobalTest();
                              },
                              onOpenDpf: () {
                                ref
                                    .read(activeDestinationProvider.notifier)
                                    .state = AppDestination.dpfCenter;
                              },
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            flex: 2,
                            child: _DamDecoderCard(
                              initialDam: activeVehicle.damCode ?? '1184289',
                            ),
                          ),
                        ],
                      )
                    else ...[
                      _ActiveVehicleHeroCard(
                        vehicle: activeVehicle,
                        onRunGlobalTest: () {
                          ref.read(activeDestinationProvider.notifier).state =
                              AppDestination.globalTest;
                          ref.read(ecuNodesProvider.notifier).startGlobalTest();
                        },
                        onOpenDpf: () {
                          ref.read(activeDestinationProvider.notifier).state =
                              AppDestination.dpfCenter;
                        },
                      ),
                      const SizedBox(height: 14),
                      _DamDecoderCard(
                        initialDam: activeVehicle.damCode ?? '1184289',
                      ),
                    ],

                    const SizedBox(height: 20),

                    // Saved Garage Vehicles Strip
                    Text(
                      'SAVED VEHICLES IN GARAGE (${savedVehicles.length})',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            letterSpacing: 0.8,
                          ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 86,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: savedVehicles.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 12),
                        itemBuilder: (context, index) {
                          final v = savedVehicles[index];
                          final isSelected = v.vin == activeVehicle.vin;
                          return _SavedVehiclePill(
                            vehicle: v,
                            selected: isSelected,
                            onTap: () {
                              ref
                                  .read(activeGarageVehicleProvider.notifier)
                                  .state = v;
                            },
                          );
                        },
                      ),
                    ),

                    const SizedBox(height: 24),

                    // OG DiagBox Gallery Header + Search + Brand Filter Chips
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'OG DiagBox Vehicle Gallery',
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Select any Peugeot, Citroën, DS, or Opel model to switch active diagnostic profile',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SizedBox(
                          width: isWide ? 320 : double.infinity,
                          child: TextField(
                            onChanged: (v) => ref
                                .read(_garageSearchQueryProvider.notifier)
                                .state = v,
                            decoration: InputDecoration(
                              hintText: 'Search model, project code (T7, T9, A9)...',
                              prefixIcon: Icon(
                                Icons.search_rounded,
                                size: 20,
                                color: c.textSecondary,
                              ),
                              isDense: true,
                            ),
                          ),
                        ),
                        for (final brand in _brandFilters)
                          FilterChip(
                            label: Text(brand == 'ALL' ? 'All' : brand),
                            selected: brandFilter == brand,
                            onSelected: (_) {
                              ref
                                  .read(_garageBrandFilterProvider.notifier)
                                  .state = brand;
                            },
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),

            // Vehicle Gallery Grid
            assetsAsync.when(
              loading: () => const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (err, _) => SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text('Could not load vehicle gallery: $err'),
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
                      padding: const EdgeInsets.all(32),
                      child: Center(
                        child: Text(
                          'No DiagBox vehicles match "$searchQuery".',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ),
                  );
                }

                final crossAxisCount = constraints.maxWidth >= 1300
                    ? 5
                    : constraints.maxWidth >= 960
                        ? 4
                        : constraints.maxWidth >= 640
                            ? 3
                            : 2;

                return SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 6, 20, 28),
                  sliver: SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: crossAxisCount,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                      childAspectRatio: 1.12,
                    ),
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final asset = filtered[index];
                        final isSelected = selectedAsset?.id == asset.id ||
                            activeVehicle.imageAssetPath == asset.assetPath;
                        return _VehicleAssetCard(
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
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(
                                  'Active vehicle switched to ${asset.brand} ${asset.modelName}',
                                ),
                                duration: const Duration(seconds: 2),
                              ),
                            );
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

class _ActiveVehicleHeroCard extends StatelessWidget {
  final GarageVehicle vehicle;
  final VoidCallback onRunGlobalTest;
  final VoidCallback onOpenDpf;

  const _ActiveVehicleHeroCard({
    required this.vehicle,
    required this.onRunGlobalTest,
    required this.onOpenDpf,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final hasFaults = vehicle.lastDtcCount > 0;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: c.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.borderActive),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final stackVertical = box.maxWidth < 460;
          final imageBox = Container(
            width: stackVertical ? double.infinity : 196,
            height: 124,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: c.surfaceInset,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.borderSubtle),
            ),
            child: _VehicleAssetImage(assetPath: vehicle.imageAssetPath),
          );

          final details = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _MiniTag(
                    label: vehicle.make,
                    color: c.accentCobalt,
                    bg: c.accentCobalt.withAlpha(32),
                  ),
                  _MiniTag(
                    label: 'PROJ ${vehicle.projectCode}',
                    color: c.statusBus,
                    bg: c.statusBusBg,
                  ),
                  _MiniTag(
                    label: vehicle.architecture,
                    color: c.textSecondary,
                    bg: c.surfaceElevated,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                vehicle.model,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontSize: 19,
                    ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 14,
                runSpacing: 4,
                children: [
                  Text(
                    'VIN: ${vehicle.vin}',
                    style: monoStyle(fontSize: 12.5, color: c.textPrimary),
                  ),
                  Text(
                    '${NumberFormat('#,###').format(vehicle.mileageKm)} km',
                    style: monoStyle(fontSize: 12.5, color: c.textSecondary),
                  ),
                  Text(
                    hasFaults
                        ? '${vehicle.lastDtcCount} DTCs logged'
                        : '0 Active Faults',
                    style: monoStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: hasFaults ? c.statusFault : c.statusOk,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  FilledButton.icon(
                    onPressed: onRunGlobalTest,
                    icon: const Icon(Icons.radar_rounded, size: 18),
                    label: const Text('Run Global Test'),
                  ),
                  OutlinedButton.icon(
                    onPressed: onOpenDpf,
                    icon: const Icon(Icons.local_fire_department_rounded, size: 18),
                    label: const Text('DPF Center'),
                  ),
                ],
              ),
            ],
          );

          if (stackVertical) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                imageBox,
                const SizedBox(height: 14),
                details,
              ],
            );
          }

          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              imageBox,
              const SizedBox(width: 18),
              Expanded(child: details),
            ],
          );
        },
      ),
    );
  }
}

class _DamDecoderCard extends StatefulWidget {
  final String initialDam;

  const _DamDecoderCard({required this.initialDam});

  @override
  State<_DamDecoderCard> createState() => _DamDecoderCardState();
}

class _DamDecoderCardState extends State<_DamDecoderCard> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialDam);
  }

  @override
  void didUpdateWidget(covariant _DamDecoderCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialDam != widget.initialDam &&
        _controller.text.isEmpty) {
      _controller.text = widget.initialDam;
    }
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

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.calendar_month_rounded, color: c.statusBus, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'PSA DAM / OPR / RPO Decoder',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Enter 5-digit OPR + optional 2-char plant code from the driver B-pillar sticker.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _controller,
            style: monoStyle(fontSize: 14, color: c.textPrimary),
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              hintText: 'e.g. 11842 89 or 09612 CJ',
              isDense: true,
              prefixIcon: Icon(Icons.tag_rounded, size: 18),
            ),
          ),
          const SizedBox(height: 10),
          if (decoded != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: c.surfaceInset,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.statusOk.withAlpha(110)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'OPR ${decoded.oprNumber}',
                        style: monoStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: c.statusOk,
                        ),
                      ),
                      Text(
                        'Build Date: ${dateFmt.format(decoded.buildDate)}',
                        style: monoStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: c.textPrimary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Factory: ${decoded.factoryName}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: c.textSecondary,
                        ),
                  ),
                ],
              ),
            )
          else
            Text(
              'Invalid DAM format. Expected 4–5 digits + optional 2-char factory code.',
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: c.statusWarn),
            ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final sample in const ['11842 89', '09612 88', '14510 CJ'])
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    sample,
                    style: monoStyle(fontSize: 11, color: c.textSecondary),
                  ),
                  onPressed: () {
                    _controller.text = sample;
                    setState(() {});
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SavedVehiclePill extends StatelessWidget {
  final GarageVehicle vehicle;
  final bool selected;
  final VoidCallback onTap;

  const _SavedVehiclePill({
    required this.vehicle,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        width: 270,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: selected ? c.surfaceElevated : c.surfaceCard,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? c.accentCobalt : c.borderSubtle,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 72,
              height: 58,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: c.surfaceInset,
                borderRadius: BorderRadius.circular(8),
              ),
              child: _VehicleAssetImage(assetPath: vehicle.imageAssetPath),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '${vehicle.make} ${vehicle.model}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    vehicle.vin,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: monoStyle(fontSize: 11, color: c.textSecondary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    vehicle.lastDtcCount > 0
                        ? '${vehicle.lastDtcCount} DTCs · ${vehicle.projectCode}'
                        : 'Healthy · ${vehicle.projectCode}',
                    style: monoStyle(
                      fontSize: 11,
                      color:
                          vehicle.lastDtcCount > 0 ? c.statusFault : c.statusOk,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VehicleAssetCard extends StatelessWidget {
  final VehicleAsset asset;
  final bool selected;
  final VoidCallback onTap;

  const _VehicleAssetCard({
    required this.asset,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: selected ? c.surfaceElevated : c.surfaceCard,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? c.accentCobalt : c.borderSubtle,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _MiniTag(
                  label: asset.brand,
                  color: selected ? c.accentCobalt : c.textSecondary,
                  bg: selected
                      ? c.accentCobalt.withAlpha(32)
                      : c.surfaceInset,
                ),
                const Spacer(),
                if (asset.projectCode.isNotEmpty)
                  Text(
                    asset.projectCode,
                    style: monoStyle(fontSize: 10.5, color: c.textSecondary),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Expanded(
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: c.surfaceInset,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: _VehicleAssetImage(assetPath: asset.assetPath),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              asset.modelName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    fontSize: 13.5,
                  ),
            ),
            Text(
              asset.architecture,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontSize: 11,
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
        child: Icon(Icons.directions_car_rounded, size: 42, color: c.statusMuted),
      );
    }
    return Image.asset(
      assetPath!,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.medium,
      errorBuilder: (context, _, __) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.directions_car_rounded, size: 36, color: c.statusMuted),
            const SizedBox(height: 4),
            Text(
              assetPath!.split('/').last,
              style: monoStyle(fontSize: 10, color: c.textSecondary),
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniTag extends StatelessWidget {
  final String label;
  final Color color;
  final Color bg;

  const _MiniTag({
    required this.label,
    required this.color,
    required this.bg,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        label,
        style: monoStyle(fontSize: 10, fontWeight: FontWeight.w700, color: color),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../models/diagnostic_models.dart';
import '../../state/diagnostic_state.dart';
import '../../theme/workshop_theme.dart';

class GarageScreen extends ConsumerWidget {
  const GarageScreen({super.key});

  Future<void> _openAddCarPicker(BuildContext context, WidgetRef ref) async {
    final picked = await showDialog<({VehicleAsset asset, String? vin})>(
      context: context,
      builder: (_) => const _AddCarPickerDialog(),
    );
    if (picked == null) return;

    final created = ref
        .read(garageVehiclesProvider.notifier)
        .selectOrCreateFromAsset(picked.asset, realVin: picked.vin);
    ref.read(activeGarageVehicleProvider.notifier).state = created;
    ref.read(selectedVehicleAssetProvider.notifier).state = picked.asset;
    ref.read(activeDestinationProvider.notifier).state =
        AppDestination.globalTest;
  }

  void _openDamDecoderDialog(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (_) => const _DamDecoderDialog(),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.workshopColors;
    final garageVehicles = ref.watch(garageVehiclesProvider);
    final activeVehicle = ref.watch(activeGarageVehicleProvider);
    final detectingCar = ref.watch(vehicleDetectingProvider);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 680;
        final horizontalPadding = isCompact ? 16.0 : 28.0;
        final gridCols = constraints.maxWidth >= 960
            ? 3
            : constraints.maxWidth >= 600
                ? 2
                : 1;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Clean top header
            Padding(
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                22,
                horizontalPadding,
                16,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Garage',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          garageVehicles.isEmpty
                              ? 'Your connected vehicles appear here'
                              : '${garageVehicles.length} ${garageVehicles.length == 1 ? 'vehicle' : 'vehicles'}',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: c.textSecondary,
                              ),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () => _openDamDecoderDialog(context),
                    child: const Text('DAM Decoder'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () => ref
                        .read(activeDestinationProvider.notifier)
                        .state = AppDestination.adapterHub,
                    icon: const Icon(Icons.cable_rounded, size: 16),
                    label: const Text('OBD Adapters'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: () => _openAddCarPicker(context, ref),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Add Car'),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: c.borderSubtle),

            // Body: Empty state OR full-bleed cards of connected cars
            Expanded(
              child: garageVehicles.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.directions_car_outlined,
                              size: 44,
                              color: c.statusMuted,
                            ),
                            const SizedBox(height: 14),
                            Text(
                              'No cars in your garage yet',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              detectingCar
                                  ? 'Checking OBD port for a connected car...'
                                  : 'Connect an OBD adapter to detect your car automatically, or add one manually.',
                              textAlign: TextAlign.center,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(color: c.textSecondary),
                            ),
                            const SizedBox(height: 20),
                            FilledButton.icon(
                              onPressed: () => _openAddCarPicker(context, ref),
                              icon: const Icon(Icons.add_rounded, size: 18),
                              label: const Text('Add New Car'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : GridView.builder(
                      padding: EdgeInsets.fromLTRB(
                        horizontalPadding,
                        20,
                        horizontalPadding,
                        28,
                      ),
                      itemCount: garageVehicles.length,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: gridCols,
                        mainAxisSpacing: 14,
                        crossAxisSpacing: 14,
                        childAspectRatio: 1.5, // Matches 400x267 OG photos
                      ),
                      itemBuilder: (context, index) {
                        final v = garageVehicles[index];
                        final isSelected = v.vin == activeVehicle.vin;
                        return _GarageCarCard(
                          vehicle: v,
                          selected: isSelected,
                          onSelect: () {
                            ref.read(activeGarageVehicleProvider.notifier).state =
                                v;
                            ref.read(activeDestinationProvider.notifier).state =
                                AppDestination.globalTest;
                          },
                          onRemove: () {
                            ref
                                .read(garageVehiclesProvider.notifier)
                                .removeVehicle(v.vin);
                          },
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _GarageCarCard extends StatefulWidget {
  final GarageVehicle vehicle;
  final bool selected;
  final VoidCallback onSelect;
  final VoidCallback onRemove;

  const _GarageCarCard({
    required this.vehicle,
    required this.selected,
    required this.onSelect,
    required this.onRemove,
  });

  @override
  State<_GarageCarCard> createState() => _GarageCarCardState();
}

class _GarageCarCardState extends State<_GarageCarCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final v = widget.vehicle;
    final hasFaults = v.lastDtcCount > 0;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onSelect,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: widget.selected
                  ? c.accentCobalt
                  : (_hovered ? c.textSecondary.withAlpha(110) : c.borderSubtle),
              width: widget.selected ? 2 : 1,
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(widget.selected ? 10 : 11),
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Full-bleed background car photo
                ColoredBox(
                  color: c.surfaceInset,
                  child: AnimatedScale(
                    scale: _hovered ? 1.035 : 1.0,
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOut,
                    child: v.imageAssetPath != null
                        ? Image.asset(
                            v.imageAssetPath!,
                            fit: BoxFit.cover,
                            filterQuality: FilterQuality.medium,
                            errorBuilder: (_, __, ___) => Center(
                              child: Icon(
                                Icons.directions_car_outlined,
                                color: c.statusMuted,
                                size: 40,
                              ),
                            ),
                          )
                        : Center(
                            child: Icon(
                              Icons.directions_car_outlined,
                              color: c.statusMuted,
                              size: 40,
                            ),
                          ),
                  ),
                ),

                // Smooth bottom gradient scrim
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [0.32, 0.72, 1.0],
                      colors: [
                        Color(0x22000000),
                        Color(0xA6000000),
                        Color(0xE6000000),
                      ],
                    ),
                  ),
                ),

                // Top-right remove button on hover
                if (_hovered)
                  Positioned(
                    top: 8,
                    right: 8,
                    child: _OverlayIconButton(
                      tooltip: 'Remove from garage',
                      icon: Icons.close_rounded,
                      onPressed: widget.onRemove,
                    ),
                  ),

                // Bottom info overlay
                Positioned(
                  left: 14,
                  right: 14,
                  bottom: 12,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${v.make} ${v.model}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: hasFaults ? c.statusFault : c.statusOk,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            hasFaults ? '${v.lastDtcCount} faults' : 'OK',
                            style: monoStyle(
                              fontSize: 11,
                              color: Colors.white.withAlpha(220),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${v.vin} · ${v.architecture}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: monoStyle(
                          fontSize: 11,
                          color: Colors.white.withAlpha(180),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OverlayIconButton extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  const _OverlayIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: const Color(0x99000000),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Icon(icon, size: 15, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Add New Car Catalog Picker Modal (Full-Bleed Categorized OG DiagBox Grid)
// ---------------------------------------------------------------------------

class _AddCarPickerDialog extends ConsumerStatefulWidget {
  const _AddCarPickerDialog();

  @override
  ConsumerState<_AddCarPickerDialog> createState() =>
      _AddCarPickerDialogState();
}

class _AddCarPickerDialogState extends ConsumerState<_AddCarPickerDialog> {
  String _selectedBrand = 'PEUGEOT';
  String _selectedCategory = 'ALL';
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();

  static const _brands = <(String key, String label)>[
    ('PEUGEOT', 'Peugeot'),
    ('CITROEN', 'Citroën'),
    ('DS', 'DS'),
    ('OPEL', 'Opel'),
    ('ALL', 'All'),
  ];

  static const _categories = <(String key, String label)>[
    ('ALL', 'All'),
    ('Passenger', 'Passenger'),
    ('SUV & MPV', 'SUV & MPV'),
    ('Vans & Commercial', 'Vans'),
    ('Electric & Hybrid', 'EV & Hybrid'),
    ('Regional & Project', 'Regional'),
  ];

  static const _categoryOrder = <String>[
    'Passenger',
    'SUV & MPV',
    'Vans & Commercial',
    'Electric & Hybrid',
    'Regional & Project',
  ];

  bool _checkingCar = false;
  String? _detectNote;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _tryAutoDetectCar());
  }

  Future<void> _tryAutoDetectCar() async {
    final activeAdapter = ref.read(activeAdapterProvider);
    if (activeAdapter == null) return;
    if (!mounted) return;

    setState(() {
      _checkingCar = true;
      _detectNote = null;
    });

    final detected = await ref
        .read(discoveredAdaptersProvider.notifier)
        .detectConnectedVehicle(autoSelect: false);
    if (!mounted) return;

    if (detected != null) {
      // Automatically choose the detected car and close the picker!
      Navigator.of(context).pop((asset: detected.asset, vin: detected.vin));
      return;
    }

    setState(() {
      _checkingCar = false;
      _detectNote =
          'No car detected on OBD port (is ignition on?) — choose your model below.';
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final assetsAsync = ref.watch(vehicleAssetsProvider);
    final screen = MediaQuery.sizeOf(context);
    final dialogWidth = (screen.width - 48).clamp(320.0, 960.0);
    final dialogHeight = (screen.height - 64).clamp(420.0, 740.0);
    final cols = dialogWidth >= 820
        ? 4
        : dialogWidth >= 560
            ? 3
            : 2;

    return Dialog(
      backgroundColor: c.surfaceCard,
      insetPadding: const EdgeInsets.all(24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: c.borderSubtle),
      ),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Modal header
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
              child: Row(
                children: [
                  Text(
                    'Select Vehicle',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),

            if (_checkingCar || _detectNote != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: c.surfaceInset,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: c.borderSubtle),
                  ),
                  child: Row(
                    children: [
                      if (_checkingCar) ...[
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: c.accentCobalt,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Checking OBD port to auto-detect your car...',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                      ] else ...[
                        Icon(
                          Icons.info_outline_rounded,
                          size: 16,
                          color: c.textSecondary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _detectNote!,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: c.textSecondary,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: _tryAutoDetectCar,
                          child: const Text('Retry Detect'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

            // Brand tabs + Search
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final b in _brands) ...[
                            InkWell(
                              borderRadius: BorderRadius.circular(7),
                              onTap: () =>
                                  setState(() => _selectedBrand = b.$1),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: _selectedBrand == b.$1
                                      ? c.surfaceInset
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(7),
                                ),
                                child: Text(
                                  b.$2,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: _selectedBrand == b.$1
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    color: _selectedBrand == b.$1
                                        ? c.textPrimary
                                        : c.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: dialogWidth < 520 ? 140 : 210,
                    child: TextField(
                      controller: _searchController,
                      onChanged: (v) => setState(() => _searchQuery = v),
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        hintText: 'Search...',
                        prefixIcon: const Icon(Icons.search_rounded, size: 16),
                        suffixIcon: _searchQuery.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.close_rounded, size: 15),
                                onPressed: () {
                                  _searchController.clear();
                                  setState(() => _searchQuery = '');
                                },
                              )
                            : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),

            // Category underline tabs
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final cat in _categories) ...[
                      InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: () =>
                            setState(() => _selectedCategory = cat.$1),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                color: _selectedCategory == cat.$1
                                    ? c.accentCobalt
                                    : Colors.transparent,
                                width: 2,
                              ),
                            ),
                          ),
                          child: Text(
                            cat.$2,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: _selectedCategory == cat.$1
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: _selectedCategory == cat.$1
                                  ? c.textPrimary
                                  : c.statusMuted,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                  ],
                ),
              ),
            ),
            Divider(height: 1, color: c.borderSubtle),

            // Categorized full-bleed photo grid
            Expanded(
              child: assetsAsync.when(
                loading: () =>
                    const Center(child: CircularProgressIndicator()),
                error: (_, __) =>
                    const Center(child: Text('Failed to load vehicle catalog')),
                data: (assets) {
                  final q = _searchQuery.trim().toLowerCase();
                  final filtered = assets.where((v) {
                    if (_selectedBrand != 'ALL' && v.brand != _selectedBrand) {
                      return false;
                    }
                    if (_selectedCategory != 'ALL' &&
                        v.category != _selectedCategory) {
                      return false;
                    }
                    if (q.isEmpty) return true;
                    return v.modelName.toLowerCase().contains(q) ||
                        v.projectCode.toLowerCase().contains(q) ||
                        v.brand.toLowerCase().contains(q) ||
                        v.category.toLowerCase().contains(q);
                  }).toList();

                  if (filtered.isEmpty) {
                    return Center(
                      child: Text(
                        'No vehicles match "$_searchQuery"',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: c.textSecondary,
                            ),
                      ),
                    );
                  }

                  final sections = <(String title, List<VehicleAsset> items)>[];
                  if (_selectedCategory == 'ALL' && q.isEmpty) {
                    for (final cat in _categoryOrder) {
                      final group =
                          filtered.where((v) => v.category == cat).toList();
                      if (group.isNotEmpty) {
                        sections.add((cat, group));
                      }
                    }
                  } else {
                    sections.add(('', filtered));
                  }

                  return ListView.builder(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                    itemCount: sections.length,
                    itemBuilder: (context, sectionIdx) {
                      final section = sections[sectionIdx];
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (section.$1.isNotEmpty) ...[
                            if (sectionIdx > 0) const SizedBox(height: 20),
                            Row(
                              children: [
                                Text(
                                  section.$1,
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleSmall
                                      ?.copyWith(fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '${section.$2.length}',
                                  style: monoStyle(
                                    fontSize: 11.5,
                                    color: c.statusMuted,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                          ],
                          GridView.builder(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            itemCount: section.$2.length,
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: cols,
                              mainAxisSpacing: 10,
                              crossAxisSpacing: 10,
                              childAspectRatio: 1.5,
                            ),
                            itemBuilder: (context, idx) {
                              final item = section.$2[idx];
                              return _FullBleedCatalogCard(
                                asset: item,
                                showBrand: _selectedBrand == 'ALL',
                                onTap: () => Navigator.of(context)
                                    .pop((asset: item, vin: null)),
                              );
                            },
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FullBleedCatalogCard extends StatefulWidget {
  final VehicleAsset asset;
  final bool showBrand;
  final VoidCallback onTap;

  const _FullBleedCatalogCard({
    required this.asset,
    required this.showBrand,
    required this.onTap,
  });

  @override
  State<_FullBleedCatalogCard> createState() => _FullBleedCatalogCardState();
}

class _FullBleedCatalogCardState extends State<_FullBleedCatalogCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = context.workshopColors;
    final subtitleParts = <String>[
      if (widget.showBrand) widget.asset.brand,
      if (widget.asset.projectCode.isNotEmpty) widget.asset.projectCode,
      if (widget.asset.architecture.isNotEmpty) widget.asset.architecture,
    ];

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: _hovered ? c.accentCobalt : c.borderSubtle,
              width: _hovered ? 1.5 : 1,
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(9),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(
                  color: c.surfaceInset,
                  child: AnimatedScale(
                    scale: _hovered ? 1.04 : 1.0,
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOut,
                    child: Image.asset(
                      widget.asset.assetPath,
                      fit: BoxFit.cover,
                      filterQuality: FilterQuality.medium,
                      errorBuilder: (_, __, ___) => Center(
                        child: Icon(
                          Icons.directions_car_outlined,
                          color: c.statusMuted,
                          size: 32,
                        ),
                      ),
                    ),
                  ),
                ),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [0.38, 0.78, 1.0],
                      colors: [
                        Colors.transparent,
                        Color(0xA6000000),
                        Color(0xE0000000),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  left: 10,
                  right: 10,
                  bottom: 8,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.asset.modelName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                          height: 1.15,
                        ),
                      ),
                      if (subtitleParts.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitleParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: monoStyle(
                            fontSize: 10,
                            color: Colors.white.withAlpha(185),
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
      ),
    );
  }
}

class _DamDecoderDialog extends StatefulWidget {
  const _DamDecoderDialog();

  @override
  State<_DamDecoderDialog> createState() => _DamDecoderDialogState();
}

class _DamDecoderDialogState extends State<_DamDecoderDialog> {
  final TextEditingController _controller =
      TextEditingController(text: '1184289');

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

    return AlertDialog(
      title: const Text('PSA DAM / OPR Decoder'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '5-digit OPR + optional 2-character plant code from the B-pillar sticker.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              autofocus: true,
              style: monoStyle(fontSize: 14, color: c.textPrimary),
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'e.g. 11842 89',
              ),
            ),
            const SizedBox(height: 14),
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
                    Text(
                      dateFmt.format(decoded.buildDate),
                      style: monoStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'OPR ${decoded.oprNumber} · ${decoded.factoryName}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: c.textSecondary,
                          ),
                    ),
                  ],
                ),
              )
            else
              Text(
                'Enter 5 digits (e.g. 1132089)',
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

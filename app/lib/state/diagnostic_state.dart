import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/diagnostic_models.dart';
import '../services/rust_ffi_bridge.dart';

// ---------------------------------------------------------------------------
// Navigation & UI Shell State
// ---------------------------------------------------------------------------

enum AppDestination {
  adapterHub,
  garage,
  globalTest,
  ecuWorkspace,
  dpfCenter,
}

/// When `true` (via `--fake-data`, `--demo`, `--mock`, `COCK2000_FAKE_DATA=1`,
/// or `--dart-define=FAKE_DATA=true`), the app boots pre-connected to a
/// simulated Peugeot 308 T7 with populated ECUs, DTCs, live PIDs, DPF telemetry,
/// telecoding history, and an AI Tier-2 approval proposal.
final fakeDataModeProvider = StateProvider<bool>((ref) => false);

/// Non-null when the app is launched with `--cli-control` (loopback HTTP port).
final cliControlPortProvider = StateProvider<int?>((ref) => null);

final activeDestinationProvider = StateProvider<AppDestination>((ref) {
  final fakeData = ref.read(fakeDataModeProvider);
  return fakeData ? AppDestination.garage : AppDestination.adapterHub;
});

final themeModeProvider = StateProvider<ThemeMode>((ref) => ThemeMode.dark);

final busMonitorOpenProvider = StateProvider<bool>((ref) => false);

// ---------------------------------------------------------------------------
// PSA DAM / OPR / RPO Decoder
// ---------------------------------------------------------------------------

/// PSA factory code lookup table (2-char plant suffix on B-pillar sticker).
const Map<String, String> _psaFactoryNames = {
  '89': 'Sochaux, France',
  '88': 'Mulhouse, France',
  '81': 'Poissy, France',
  '82': 'Villaverde (Madrid), Spain',
  '83': 'Ryton, United Kingdom',
  '84': 'Kolín (TPCA), Czech Republic',
  '85': 'Vesoul, France',
  '76': 'Trnava, Slovakia',
  '77': 'El Palomar, Argentina',
  '78': 'Porto Real, Brazil',
  'CA': 'Aulnay-sous-Bois, France',
  'CJ': 'Rennes-la-Janais, France',
  'FL': 'Mangualde, Portugal',
  'FV': 'Vigo, Spain',
  'U5': 'Sevel Nord (Valenciennes), France',
  'U7': 'Heuliez (Cerizay), France',
  'U8': 'Sevel Sud (Atessa), Italy',
  'U9': 'Aulnay-sous-Bois, France',
  'UW': 'Wuhan, China',
};

/// Decodes a PSA DAM / OPR / RPO string such as `11842`, `1184289`, `11842 89`,
/// or `09612CJ` into an exact build date and assembly plant.
///
/// PSA OPR epoch: Day 0 = 8 November 1976 (Day 1 = 9 November 1976).
DamInfo? damDecoder(String input) {
  final cleaned = input.trim().toUpperCase().replaceAll(RegExp(r'[\s\-_/]+'), '');
  if (cleaned.isEmpty) return null;

  final match = RegExp(r'^(\d{4,5})([A-Z0-9]{2})?$').firstMatch(cleaned);
  if (match == null) return null;

  final opr = int.tryParse(match.group(1)!);
  if (opr == null || opr < 1 || opr > 35000) return null;

  final factoryCode = match.group(2) ?? '';
  final buildDate = DateTime.utc(1976, 11, 8).add(Duration(days: opr));
  final factoryName = factoryCode.isEmpty
      ? 'Not specified (enter 2-char plant suffix)'
      : (_psaFactoryNames[factoryCode] ?? 'Unknown PSA Plant ($factoryCode)');

  return DamInfo(
    oprNumber: opr,
    buildDate: buildDate,
    factoryCode: factoryCode,
    factoryName: factoryName,
  );
}

// ---------------------------------------------------------------------------
// OG DiagBox Vehicle Assets & Garage State
// ---------------------------------------------------------------------------

const List<VehicleAsset> _fallbackVehicleAssets = [
  VehicleAsset(
    id: 'peugeot_308_t7',
    brand: 'PEUGEOT',
    modelName: '308 (T7)',
    projectCode: 'T7',
    architecture: 'AEE2004 Full CAN',
    assetPath: 'assets/vehicles/308.png',
    filename: '308.png',
  ),
  VehicleAsset(
    id: 'peugeot_308_t9',
    brand: 'PEUGEOT',
    modelName: '308 (T9)',
    projectCode: 'T9',
    architecture: 'EMP2 UDS',
    assetPath: 'assets/vehicles/308T9.png',
    filename: '308T9.png',
  ),
  VehicleAsset(
    id: 'peugeot_206',
    brand: 'PEUGEOT',
    modelName: '206',
    projectCode: 'T1',
    architecture: 'MUX VAN + K-Line',
    assetPath: 'assets/vehicles/206.png',
    filename: '206.png',
  ),
  VehicleAsset(
    id: 'peugeot_207',
    brand: 'PEUGEOT',
    modelName: '207',
    projectCode: 'A7',
    architecture: 'AEE2004 Full CAN',
    assetPath: 'assets/vehicles/207.png',
    filename: '207.png',
  ),
  VehicleAsset(
    id: 'peugeot_208',
    brand: 'PEUGEOT',
    modelName: '208',
    projectCode: 'A9',
    architecture: 'AEE2010 CAN',
    assetPath: 'assets/vehicles/208.png',
    filename: '208.png',
  ),
  VehicleAsset(
    id: 'peugeot_307',
    brand: 'PEUGEOT',
    modelName: '307',
    projectCode: 'T5/T6',
    architecture: 'VAN / AEE2004 CAN',
    assetPath: 'assets/vehicles/307.png',
    filename: '307.png',
  ),
  VehicleAsset(
    id: 'peugeot_407',
    brand: 'PEUGEOT',
    modelName: '407',
    projectCode: 'D2',
    architecture: 'AEE2004 Full CAN',
    assetPath: 'assets/vehicles/407.png',
    filename: '407.png',
  ),
  VehicleAsset(
    id: 'peugeot_508',
    brand: 'PEUGEOT',
    modelName: '508',
    projectCode: 'W2',
    architecture: 'AEE2010 CAN',
    assetPath: 'assets/vehicles/508.png',
    filename: '508.png',
  ),
  VehicleAsset(
    id: 'peugeot_3008',
    brand: 'PEUGEOT',
    modelName: '3008',
    projectCode: 'T84',
    architecture: 'AEE2004 / EMP2',
    assetPath: 'assets/vehicles/3008.png',
    filename: '3008.png',
  ),
  VehicleAsset(
    id: 'citroen_c3',
    brand: 'CITROEN',
    modelName: 'C3',
    projectCode: 'A51',
    architecture: 'AEE2004 Full CAN',
    assetPath: 'assets/vehicles/C3.png',
    filename: 'C3.png',
  ),
  VehicleAsset(
    id: 'citroen_c4',
    brand: 'CITROEN',
    modelName: 'C4',
    projectCode: 'B7',
    architecture: 'AEE2010 CAN',
    assetPath: 'assets/vehicles/C4.png',
    filename: 'C4.png',
  ),
  VehicleAsset(
    id: 'citroen_c5',
    brand: 'CITROEN',
    modelName: 'C5 (X7)',
    projectCode: 'X7',
    architecture: 'AEE2004 Full CAN',
    assetPath: 'assets/vehicles/C5X7.png',
    filename: 'C5X7.png',
  ),
  VehicleAsset(
    id: 'ds_ds3',
    brand: 'DS',
    modelName: 'DS 3',
    projectCode: 'A55',
    architecture: 'AEE2004 / AEE2010',
    assetPath: 'assets/vehicles/DS3.png',
    filename: 'DS3.png',
  ),
  VehicleAsset(
    id: 'ds_ds5',
    brand: 'DS',
    modelName: 'DS 5',
    projectCode: 'B81',
    architecture: 'AEE2010 CAN',
    assetPath: 'assets/vehicles/DS5.png',
    filename: 'DS5.png',
  ),
  VehicleAsset(
    id: 'opel_corsa_f',
    brand: 'OPEL',
    modelName: 'Corsa F',
    projectCode: 'P2JO',
    architecture: 'CMP / UDS',
    assetPath: 'assets/vehicles/Corsa.png',
    filename: 'Corsa.png',
  ),
];

/// Loads original DiagBox vehicle artwork metadata from `assets/vehicles/manifest.json`,
/// falling back gracefully to [_fallbackVehicleAssets] if the manifest is not yet built.
final vehicleAssetsProvider = FutureProvider<List<VehicleAsset>>((ref) async {
  try {
    final raw = await rootBundle.loadString('assets/vehicles/manifest.json');
    final decoded = jsonDecode(raw);
    final List<dynamic> items;
    if (decoded is List) {
      items = decoded;
    } else if (decoded is Map<String, dynamic> && decoded['vehicles'] is List) {
      items = decoded['vehicles'] as List<dynamic>;
    } else {
      return _fallbackVehicleAssets;
    }

    final parsed = items
        .whereType<Map<String, dynamic>>()
        .map(VehicleAsset.fromJson)
        .toList();
    return parsed.isNotEmpty ? parsed : _fallbackVehicleAssets;
  } catch (_) {
    return _fallbackVehicleAssets;
  }
});

final selectedVehicleAssetProvider = StateProvider<VehicleAsset?>(
  (ref) => _fallbackVehicleAssets.first,
);

final List<GarageVehicle> _initialGarageVehicles = [
  GarageVehicle(
    vin: 'VF34C9HZH9S123456',
    make: 'PEUGEOT',
    model: '308 (T7) 1.6 HDi DV6TED4',
    projectCode: 'T7',
    architecture: 'AEE2004 Full CAN',
    damCode: '1184289',
    imageAssetPath: 'assets/vehicles/308.png',
    lastScannedAt: DateTime(2026, 12, 20, 11, 30),
    lastDtcCount: 5,
    mileageKm: 142810,
  ),
  GarageVehicle(
    vin: 'VF32CRFN123456789',
    make: 'PEUGEOT',
    model: '206 2.0 GTi (EW10J4)',
    projectCode: 'T1',
    architecture: 'MUX VAN + K-Line',
    damCode: '0961288',
    imageAssetPath: 'assets/vehicles/206.png',
    lastScannedAt: DateTime(2026, 12, 14, 16, 45),
    lastDtcCount: 0,
    mileageKm: 188420,
  ),
];

class GarageVehiclesNotifier extends StateNotifier<List<GarageVehicle>> {
  GarageVehiclesNotifier({required bool fakeData})
      : super(fakeData ? _initialGarageVehicles : const []);

  void addVehicle(GarageVehicle vehicle) {
    final existingIdx = state.indexWhere((v) => v.vin == vehicle.vin);
    if (existingIdx >= 0) {
      final updated = [...state];
      updated[existingIdx] = vehicle;
      state = updated;
    } else {
      state = [vehicle, ...state];
    }
  }

  GarageVehicle selectOrCreateFromAsset(VehicleAsset asset, {String? realVin}) {
    final cleanedVin = realVin?.trim().toUpperCase();
    if (cleanedVin != null && cleanedVin.length >= 11) {
      final byVin = state.where((v) => v.vin.toUpperCase() == cleanedVin);
      if (byVin.isNotEmpty) {
        return byVin.first;
      }
    } else {
      final existing = state.where(
        (v) =>
            v.imageAssetPath == asset.assetPath ||
            (v.make.toUpperCase() == asset.brand.toUpperCase() &&
                v.model.toLowerCase().contains(asset.modelName.toLowerCase())),
      );
      if (existing.isNotEmpty) {
        return existing.first;
      }
    }

    final prefix = switch (asset.brand.toUpperCase()) {
      'PEUGEOT' => 'VF3',
      'CITROEN' => 'VF7',
      'DS' => 'VR1',
      'OPEL' => 'VXK',
      _ => 'VF3',
    };
    final suffix = asset.id
        .replaceAll(RegExp(r'[^A-Za-z0-9]'), '')
        .toUpperCase()
        .padRight(8, '0')
        .substring(0, 8);
    final resolvedVin = (cleanedVin != null && cleanedVin.length >= 11)
        ? cleanedVin
        : '${prefix}000$suffix'.padRight(17, '9').substring(0, 17);

    final created = GarageVehicle(
      vin: resolvedVin,
      make: asset.brand,
      model: asset.modelName,
      projectCode: asset.projectCode.isEmpty ? 'PSA' : asset.projectCode,
      architecture: asset.architecture,
      damCode: '',
      imageAssetPath: asset.assetPath,
      lastScannedAt: DateTime.now(),
      lastDtcCount: 0,
      mileageKm: 0,
    );
    state = [created, ...state];
    return created;
  }

  void removeVehicle(String vin) {
    state = state.where((v) => v.vin != vin).toList();
  }

  void updateDtcCount(String vin, int count) {
    state = [
      for (final v in state)
        if (v.vin == vin)
          GarageVehicle(
            vin: v.vin,
            make: v.make,
            model: v.model,
            projectCode: v.projectCode,
            architecture: v.architecture,
            damCode: v.damCode,
            imageAssetPath: v.imageAssetPath,
            lastScannedAt: DateTime.now(),
            lastDtcCount: count,
            mileageKm: v.mileageKm,
          )
        else
          v,
    ];
  }
}

final garageVehiclesProvider =
    StateNotifierProvider<GarageVehiclesNotifier, List<GarageVehicle>>(
  (ref) => GarageVehiclesNotifier(fakeData: ref.watch(fakeDataModeProvider)),
);

final activeGarageVehicleProvider = StateProvider<GarageVehicle>(
  (ref) => _initialGarageVehicles.first,
);

// ---------------------------------------------------------------------------
// Adapter Discovery & Connection State
// ---------------------------------------------------------------------------

const List<AdapterInfo> _defaultAdapters = [
  AdapterInfo(
    id: 'mock_psa_308',
    name: 'Mock PSA Vehicle (Peugeot 308 T7 Demo)',
    uri: 'mock://psa-308-t7-aee2004',
    firmwareVersion: 'pp2000-hal::mock v0.1',
    transport: AdapterTransport.mock,
    isConnected: true,
    capabilities: AdapterCapabilities(
      supportsHsCan: true,
      supportsLsCanPins3And8: true,
      supportsKlinePin7: true,
      supportsKlineMux: true,
      supportsPsa2: true,
      supportsDoip: false,
      supportsStnExtensions: true,
      maxIsotpPayload: 8192,
    ),
  ),
  AdapterInfo(
    id: 'actia_xs_usb',
    name: 'Actia Evolution XS (Rev C)',
    uri: 'usb://103A:F008',
    firmwareVersion: 'APPLI_XS_Fuji 4.3.7',
    transport: AdapterTransport.actiaUsb,
    capabilities: AdapterCapabilities(
      supportsHsCan: true,
      supportsLsCanPins3And8: true,
      supportsKlinePin7: true,
      supportsKlineMux: true,
      supportsPsa2: true,
      supportsDoip: false,
      supportsStnExtensions: false,
      maxIsotpPayload: 8192,
    ),
  ),
  AdapterInfo(
    id: 'vlinker_mc_ble',
    name: 'Vgate vLinker MC+ (BLE)',
    uri: 'ble://AA:BB:CC:11:22:33',
    firmwareVersion: 'STN2255 v2.2.88',
    transport: AdapterTransport.ble,
    rssiDbm: -58,
    capabilities: AdapterCapabilities(
      supportsHsCan: true,
      supportsLsCanPins3And8: false,
      supportsKlinePin7: true,
      supportsKlineMux: false,
      supportsPsa2: false,
      supportsDoip: false,
      supportsStnExtensions: true,
      maxIsotpPayload: 4095,
    ),
  ),
  AdapterInfo(
    id: 'obdlink_mx_wifi',
    name: 'OBDLink MX+ (Wi-Fi TCP)',
    uri: 'tcp://192.168.0.10:35000',
    firmwareVersion: 'STN2255 v5.6.19',
    transport: AdapterTransport.wifiTcp,
    rssiDbm: -62,
    capabilities: AdapterCapabilities(
      supportsHsCan: true,
      supportsLsCanPins3And8: false,
      supportsKlinePin7: true,
      supportsKlineMux: false,
      supportsPsa2: false,
      supportsDoip: false,
      supportsStnExtensions: true,
      maxIsotpPayload: 4095,
    ),
  ),
  AdapterInfo(
    id: 'linux_socketcan_can0',
    name: 'Linux SocketCAN (can0)',
    uri: 'socketcan://can0?bitrate=500000',
    firmwareVersion: 'Kernel ISO-TP (500 kbps · UP)',
    transport: AdapterTransport.socketCan,
    capabilities: AdapterCapabilities(
      supportsHsCan: true,
      supportsLsCanPins3And8: false,
      supportsKlinePin7: false,
      supportsKlineMux: false,
      supportsPsa2: false,
      supportsDoip: false,
      supportsStnExtensions: false,
      maxIsotpPayload: 4095,
    ),
  ),
  AdapterInfo(
    id: 'elm327_v21_clone',
    name: 'OBDII Mini ELM327 v2.1 (Clone)',
    uri: 'ble://00:1D:A5:68:98:8A',
    firmwareVersion: 'ELM327 v2.1 (No ATFCSM 1)',
    transport: AdapterTransport.ble,
    isCheapElmClone: true,
    rssiDbm: -74,
    capabilities: AdapterCapabilities(
      supportsHsCan: true,
      supportsLsCanPins3And8: false,
      supportsKlinePin7: true,
      supportsKlineMux: false,
      supportsPsa2: false,
      supportsDoip: false,
      supportsStnExtensions: false,
      maxIsotpPayload: 7,
    ),
  ),
];

final adapterConnectionErrorProvider = StateProvider<String?>((ref) => null);

/// Result of probing the OBD port for a connected vehicle's VIN.
@immutable
class DetectedVehicleResult {
  final String vin;
  final VehicleAsset asset;
  final String summary;

  const DetectedVehicleResult({
    required this.vin,
    required this.asset,
    required this.summary,
  });
}

final vehicleDetectingProvider = StateProvider<bool>((ref) => false);
final lastDetectedVehicleProvider =
    StateProvider<DetectedVehicleResult?>((ref) => null);

/// Matches a 17-character PSA / Stellantis VIN (WMI + VDS) to the closest
/// original DiagBox vehicle asset from [catalog].
VehicleAsset matchVehicleAssetFromVin(
  String rawVin,
  List<VehicleAsset> catalog,
) {
  final vin = rawVin.trim().toUpperCase();
  final pool = catalog.isNotEmpty ? catalog : _fallbackVehicleAssets;

  // K-Line fallback identifier from Engine ECU 21 80 hardware reference (e.g. PSA_KLINE_HW:9644955480)
  if (vin.startsWith('PSA_KLINE_HW:')) {
    final hw = vin.substring('PSA_KLINE_HW:'.length);
    const hwModelMap = <String, String>{
      '9644955480': '206', // Peugeot 206 MUX (ME7.4.4 / S2000)
      '9644625680': '206',
      '9648624280': '206',
      '9652552380': '206',
      '9640938680': '307',
      '9644606180': '406',
    };
    final targetModel = hwModelMap[hw] ?? '206';
    for (final a in pool) {
      if (a.brand.toUpperCase() == 'PEUGEOT' &&
          a.modelName.toLowerCase().startsWith(targetModel.toLowerCase())) {
        return a;
      }
    }
    return _fallbackVehicleAssets.firstWhere(
      (a) => a.modelName == '206',
      orElse: () => pool.first,
    );
  }

  final wmi = vin.length >= 3 ? vin.substring(0, 3) : '';
  final vds2 = vin.length >= 5 ? vin.substring(3, 5) : '';

  final brand = switch (wmi) {
    'VF3' || 'VR3' => 'PEUGEOT',
    'VF7' || 'VR7' => 'CITROEN',
    'VR1' => 'DS',
    'VXK' || 'W0V' || 'W0L' => 'OPEL',
    _ => 'PEUGEOT',
  };

  // Common PSA/Stellantis VDS model prefixes (positions 4-5 of VIN).
  const peugeotVds = <String, String>{
    '1A': '106', '1C': '106',
    'PM': '107', 'PN': '107',
    'PS': '108',
    '2A': '206', '2C': '206', '2E': '206', '2H': '206', '2J': '206', '2K': '206', '2S': '206',
    'WA': '207', 'WC': '207', 'WD': '207', 'WK': '207', 'WM': '207',
    'CA': '208', 'CC': '208', 'CR': '208', 'UB': '208', 'UH': '208',
    '7A': '306', '7B': '306', '7C': '306', '7D': '306', '7E': '306',
    '3A': '307', '3B': '307', '3C': '307', '3E': '307', '3H': '307',
    '4A': '308', '4C': '308', '4E': '308', '4H': '308',
    'LB': '308 T9', 'LC': '308 T9', 'LH': '308 T9', 'LR': '308 T9',
    '8B': '406', '8C': '406', '8F': '406',
    '6C': '407', '6D': '407', '6E': '407',
    '8D': '508', '8E': '508', 'FB': '508', 'FC': '508',
    'CU': '2008', 'UD': '2008',
    '0U': '3008', 'MC': '3008', 'MJ': '3008', 'MR': '3008',
    '0A': '5008', '0E': '5008',
    '9D': '607', '9U': '607',
    '5F': 'Partner', '7J': 'Partner', 'GB': 'Partner', 'GC': 'Partner',
  };

  const citroenVds = <String, String>{
    'PM': 'C1', 'PN': 'C1', 'PS': 'C1',
    'JM': 'C2',
    'FC': 'C3', 'SC': 'C3', 'SX': 'C3', 'SH': 'C3',
    'LA': 'C4', 'LC': 'C4', 'NC': 'C4', 'UD': 'C4', 'UA': 'C4', '3D': 'C4',
    'DC': 'C5', 'DE': 'C5', 'RC': 'C5', 'RE': 'C5', 'RD': 'C5', 'RW': 'C5',
    'TD': 'C6',
    'EB': 'C8',
    'N1': 'Xsara', 'N2': 'Xsara', 'CH': 'Xsara',
    'MF': 'Berlingo', 'GJ': 'Berlingo', '7J': 'Berlingo',
  };

  const dsVds = <String, String>{
    'SA': 'DS 3', 'SB': 'DS 3',
    'NX': 'DS 4',
    'KF': 'DS 5',
    'J4': 'DS 7',
  };

  const opelVds = <String, String>{
    'UP': 'Corsa',
    'US': 'Mokka',
  };

  final modelHint = switch (brand) {
    'PEUGEOT' => peugeotVds[vds2],
    'CITROEN' => citroenVds[vds2],
    'DS' => dsVds[vds2],
    'OPEL' => opelVds[vds2],
    _ => null,
  };

  final brandPool = pool.where((a) => a.brand.toUpperCase() == brand).toList();
  final searchPool = brandPool.isNotEmpty ? brandPool : pool;

  if (modelHint != null) {
    final hintLower = modelHint.toLowerCase();
    // Exact or starts-with match first
    for (final a in searchPool) {
      final m = a.modelName.toLowerCase();
      if (m == hintLower || m.startsWith('$hintLower ') || m.startsWith('$hintLower(')) {
        return a;
      }
    }
    for (final a in searchPool) {
      if (a.modelName.toLowerCase().contains(hintLower)) {
        return a;
      }
    }
  }

  return searchPool.first;
}

class DiscoveredAdaptersNotifier extends StateNotifier<List<AdapterInfo>> {
  final Ref _ref;

  DiscoveredAdaptersNotifier(this._ref)
      : super(_initialAdapters(_ref.read(fakeDataModeProvider))) {
    if (!_ref.read(fakeDataModeProvider) && state.isNotEmpty) {
      Future.microtask(_autoConnectBestAdapter);
    }
  }

  Future<void> _autoConnectBestAdapter() async {
    if (!mounted) return;
    if (state.any((a) => a.isConnected)) return;
    if (state.isEmpty) return;

    // Prefer dedicated ACTIA PSA USB adapter, then SocketCAN, then first found.
    final best = state.firstWhere(
      (a) => a.transport == AdapterTransport.actiaUsb,
      orElse: () => state.firstWhere(
        (a) => a.transport == AdapterTransport.socketCan,
        orElse: () => state.first,
      ),
    );

    final ok = await connect(best.id);
    if (!ok || !mounted) return;

    // Move straight to Garage if still on the initial Adapter Hub screen.
    if (_ref.read(activeDestinationProvider) == AppDestination.adapterHub) {
      _ref.read(activeDestinationProvider.notifier).state = AppDestination.garage;
    }

    // Automatically check if a car is plugged into the OBD port and add/select it.
    await detectConnectedVehicle(autoSelect: true);
  }

  /// Probes the connected adapter for a vehicle VIN via UDS/KWP and matches it
  /// against the OG DiagBox vehicle catalog. Returns `null` if no car responds.
  Future<DetectedVehicleResult?> detectConnectedVehicle({
    bool autoSelect = false,
  }) async {
    final active = state.cast<AdapterInfo?>().firstWhere(
          (a) => a?.isConnected == true,
          orElse: () => null,
        );
    if (active == null) return null;

    _ref.read(vehicleDetectingProvider.notifier).state = true;
    try {
      String? vin;
      if (active.transport == AdapterTransport.mock) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        vin = 'VF34C9HZH9S123456';
      } else {
        final res = await RustFfiBridge.callAsync('read_vin');
        if (res != null && res['ok'] == true && res['data'] is String) {
          final candidate = (res['data'] as String).trim().toUpperCase();
          if (candidate.length >= 11) {
            vin = candidate;
          }
        }
      }

      if (vin == null || !mounted) return null;

      final catalog = await _ref.read(vehicleAssetsProvider.future);
      if (!mounted) return null;

      final matched = matchVehicleAssetFromVin(vin, catalog);
      final result = DetectedVehicleResult(
        vin: vin,
        asset: matched,
        summary: '${matched.brand} ${matched.modelName} ($vin)',
      );
      _ref.read(lastDetectedVehicleProvider.notifier).state = result;

      if (autoSelect) {
        final created = _ref
            .read(garageVehiclesProvider.notifier)
            .selectOrCreateFromAsset(matched, realVin: vin);
        _ref.read(activeGarageVehicleProvider.notifier).state = created;
        _ref.read(selectedVehicleAssetProvider.notifier).state = matched;
      }

      return result;
    } catch (_) {
      return null;
    } finally {
      if (mounted) {
        _ref.read(vehicleDetectingProvider.notifier).state = false;
      }
    }
  }

  static List<AdapterInfo> _initialAdapters(bool fakeData) {
    if (fakeData) {
      return [
        for (final a in _defaultAdapters)
          AdapterInfo(
            id: a.id,
            name: a.name,
            uri: a.uri,
            firmwareVersion: a.firmwareVersion,
            transport: a.transport,
            capabilities: a.capabilities,
            isConnected: a.id == 'mock_psa_308',
            isCheapElmClone: a.isCheapElmClone,
            rssiDbm: a.rssiDbm,
          ),
      ];
    }

    return _discoverRealHardware();
  }

  static List<AdapterInfo> _discoverRealHardware() {
    final ffi = RustFfiBridge.tryLoad();
    final found = <AdapterInfo>[];
    if (ffi != null) {
      final res = ffi.call('discover_adapters');
      if (res['ok'] == true && res['data'] is List) {
        final list = res['data'] as List;
        var idx = 0;
        for (final raw in list) {
          if (raw is! Map<String, dynamic>) continue;
          final transportStr = (raw['transport'] as String? ?? '').toLowerCase();
          final uri = raw['uri'] as String? ?? '';
          final name = raw['name'] as String? ?? uri;
          final desc = raw['description'] as String? ?? '';

          // Skip built-in simulator in real hardware mode (available via "Use Demo").
          if (transportStr == 'mock' || uri == 'mock') continue;

          idx++;
          if (transportStr == 'actia-usb' || uri.startsWith('actia-usb')) {
            found.add(
              AdapterInfo(
                id: 'actia_usb_$idx',
                name: name,
                uri: uri.isNotEmpty ? uri : 'actia-usb',
                firmwareVersion: desc.isNotEmpty ? desc : 'ACTIA USB VCI',
                transport: AdapterTransport.actiaUsb,
                capabilities: const AdapterCapabilities(
                  supportsHsCan: true,
                  supportsLsCanPins3And8: true,
                  supportsKlinePin7: true,
                  supportsKlineMux: true,
                  supportsPsa2: true,
                  supportsDoip: false,
                  supportsStnExtensions: false,
                  maxIsotpPayload: 8012,
                ),
              ),
            );
          } else if (transportStr == 'socketcan' || uri.startsWith('socketcan://')) {
            found.add(
              AdapterInfo(
                id: 'socketcan_$idx',
                name: name,
                uri: uri,
                firmwareVersion: desc.isNotEmpty ? desc : 'Kernel AF_CAN',
                transport: AdapterTransport.socketCan,
                capabilities: const AdapterCapabilities(
                  supportsHsCan: true,
                  supportsLsCanPins3And8: false,
                  supportsKlinePin7: false,
                  supportsKlineMux: false,
                  supportsPsa2: false,
                  supportsDoip: false,
                  supportsStnExtensions: false,
                  maxIsotpPayload: 4095,
                ),
              ),
            );
          } else {
            found.add(
              AdapterInfo(
                id: 'adapter_$idx',
                name: name,
                uri: uri,
                firmwareVersion: desc,
                transport: AdapterTransport.usbSerial,
                capabilities: const AdapterCapabilities(
                  supportsHsCan: true,
                  supportsLsCanPins3And8: false,
                  supportsKlinePin7: true,
                  supportsKlineMux: false,
                  supportsPsa2: false,
                  supportsDoip: false,
                  supportsStnExtensions: true,
                  maxIsotpPayload: 4095,
                ),
              ),
            );
          }
        }
      }
    }
    return found;
  }

  Future<bool> connect(String adapterId) async {
    final target = state.cast<AdapterInfo?>().firstWhere(
          (a) => a?.id == adapterId,
          orElse: () => null,
        );
    if (target == null) return false;

    _ref.read(adapterConnectionErrorProvider.notifier).state = null;

    String? liveName;
    String? liveFirmware;
    AdapterCapabilities? liveCaps;
    String? errorMsg;

    if (target.transport != AdapterTransport.mock) {
      var res = await RustFfiBridge.callAsync('connect_adapter', {'uri': target.uri});
      if (res == null) {
        errorMsg = 'Native Rust VCI library (libpp2000_ffi) could not be loaded.';
      } else {
        final initialErr = res['error']?.toString() ?? '';
        final isPermDenied = res['ok'] != true &&
            target.transport == AdapterTransport.actiaUsb &&
            (initialErr.toLowerCase().contains('permission denied') ||
                initialErr.contains('os error 13'));

        // Zero-udev fallback on Linux: ask PolicyKit once for temporary device access.
        if (isPermDenied) {
          final granted = await RustFfiBridge.grantLinuxActiaUsbAccess();
          if (granted) {
            res = await RustFfiBridge.callAsync('connect_adapter', {'uri': target.uri});
          }
        }

        if (res != null && res['ok'] == true && res['data'] is Map<String, dynamic>) {
          final data = res['data'] as Map<String, dynamic>;
          final n = data['name'] as String?;
          if (n != null && n.isNotEmpty) liveName = n;
          final fw = data['firmware_version'] as String?;
          if (fw != null && fw.isNotEmpty) liveFirmware = fw;
          liveCaps = AdapterCapabilities(
            supportsHsCan: data['supports_hs_can'] == true,
            supportsLsCanPins3And8: data['supports_ls_can_pins_3_8'] == true,
            supportsKlinePin7: data['supports_kline_pin7'] == true,
            supportsKlineMux: data['supports_kline_mux'] == true,
            supportsPsa2: data['supports_psa2'] == true,
            supportsDoip: data['supports_doip'] == true,
            supportsStnExtensions: data['supports_stn_extensions'] == true,
            maxIsotpPayload: (data['max_isotp_payload'] as num?)?.toInt() ??
                target.capabilities.maxIsotpPayload,
          );
        } else {
          errorMsg = res?['error']?.toString() ?? 'Failed to open adapter';
        }
      }
    }

    if (!mounted) return false;

    if (errorMsg != null) {
      _ref.read(adapterConnectionErrorProvider.notifier).state = errorMsg;
      _ref.read(busLogsProvider.notifier).addFrame(
            BusLogFrame(
              timestamp: DateTime.now(),
              direction: 'RX',
              layer: target.transport == AdapterTransport.actiaUsb
                  ? 'ACTIA'
                  : 'AT',
              channel: target.name,
              payloadHex: 'ERR',
              decodedNote: errorMsg,
            ),
          );
      return false;
    }

    state = [
      for (final a in state)
        AdapterInfo(
          id: a.id,
          name: a.id == adapterId ? (liveName ?? a.name) : a.name,
          uri: a.uri,
          firmwareVersion: a.id == adapterId
              ? (liveFirmware ?? a.firmwareVersion)
              : a.firmwareVersion,
          transport: a.transport,
          capabilities: a.id == adapterId ? (liveCaps ?? a.capabilities) : a.capabilities,
          isConnected: a.id == adapterId,
          isCheapElmClone: a.isCheapElmClone,
          rssiDbm: a.rssiDbm,
        ),
    ];

    final connected = state.firstWhere(
      (a) => a.id == adapterId,
      orElse: () => state.first,
    );
    _ref.read(busActivityProvider.notifier).pulseTxRx();
    _ref.read(busLogsProvider.notifier).addFrame(
          BusLogFrame(
            timestamp: DateTime.now(),
            direction: 'RX',
            layer: connected.transport == AdapterTransport.actiaUsb ? 'ACTIA' : 'AT',
            channel: connected.name,
            payloadHex: connected.isCheapElmClone
                ? '45 4C 4D 33 32 37 20 76 32 2E 31 20 3F'
                : '4F 4B 20 43 4F 4E 4E 45 43 54 45 44',
            decodedNote: connected.isCheapElmClone
                ? 'WARNING: ATFCSM 1 rejected (?) — PSA multi-frame flow control unsupported'
                : 'Connected (${connected.firmwareVersion})',
          ),
        );
    return true;
  }

  void disconnect() {
    RustFfiBridge.tryLoad()?.call('disconnect_adapter');
    state = [
      for (final a in state)
        AdapterInfo(
          id: a.id,
          name: a.name,
          uri: a.uri,
          firmwareVersion: a.firmwareVersion,
          transport: a.transport,
          capabilities: a.capabilities,
          isConnected: false,
          isCheapElmClone: a.isCheapElmClone,
          rssiDbm: a.rssiDbm,
        ),
    ];
  }

  void connectDemoMode() {
    _ref.read(fakeDataModeProvider.notifier).state = true;
    state = _initialAdapters(true);
    connect('mock_psa_308');
    final demoVehicle = _initialGarageVehicles.first;
    _ref.read(activeGarageVehicleProvider.notifier).state = demoVehicle;
    _ref.read(selectedVehicleAssetProvider.notifier).state =
        _fallbackVehicleAssets.first;
  }

  Future<void> rescan() async {
    _ref.read(busActivityProvider.notifier).pulseTx();
    if (!_ref.read(fakeDataModeProvider)) {
      final activeUri = state
          .cast<AdapterInfo?>()
          .firstWhere((a) => a?.isConnected == true, orElse: () => null)
          ?.uri;
      final real = _discoverRealHardware();
      state = [
        for (final a in real)
          AdapterInfo(
            id: a.id,
            name: a.name,
            uri: a.uri,
            firmwareVersion: a.firmwareVersion,
            transport: a.transport,
            capabilities: a.capabilities,
            isConnected: activeUri != null && a.uri == activeUri,
            isCheapElmClone: a.isCheapElmClone,
            rssiDbm: a.rssiDbm,
          ),
      ];
      if (activeUri == null && state.isNotEmpty) {
        await _autoConnectBestAdapter();
      }
    } else {
      await Future<void>.delayed(const Duration(milliseconds: 350));
    }
    _ref.read(busActivityProvider.notifier).pulseRx();
  }
}

final discoveredAdaptersProvider =
    StateNotifierProvider<DiscoveredAdaptersNotifier, List<AdapterInfo>>(
  (ref) => DiscoveredAdaptersNotifier(ref),
);

final activeAdapterProvider = Provider<AdapterInfo?>((ref) {
  final adapters = ref.watch(discoveredAdaptersProvider);
  for (final a in adapters) {
    if (a.isConnected) return a;
  }
  return null;
});

// ---------------------------------------------------------------------------
// Battery Voltage & Bus TX/RX Activity LEDs
// ---------------------------------------------------------------------------

final batteryVoltageProvider = StreamProvider<double>((ref) async* {
  final fakeData = ref.read(fakeDataModeProvider);
  if (!fakeData) {
    final active = ref.read(activeAdapterProvider);
    if (active != null && active.transport != AdapterTransport.mock) {
      final res = await RustFfiBridge.callAsync('connection_status');
      final v = (res?['data']?['battery_voltage'] as num?)?.toDouble();
      if (v != null && v > 0) {
        yield double.parse(v.toStringAsFixed(2));
      }
    }
    await for (final _ in Stream<void>.periodic(const Duration(seconds: 3))) {
      final a = ref.read(activeAdapterProvider);
      if (a != null && a.transport != AdapterTransport.mock) {
        // Don't contend with an active scan on the single-owner VCI bus.
        if (ref.read(globalTestRunningProvider)) continue;
        final res = await RustFfiBridge.callAsync('connection_status');
        final v = (res?['data']?['battery_voltage'] as num?)?.toDouble();
        if (v != null && v > 0) {
          yield double.parse(v.toStringAsFixed(2));
        }
      }
    }
    return;
  }

  yield 12.6;
  var tick = 0;
  await for (final _ in Stream<void>.periodic(const Duration(milliseconds: 1200))) {
    tick++;
    final dpf = ref.read(dpfStatusProvider);
    final base = dpf.regenActive ? 14.15 : 12.60;
    final ripple = math.sin(tick * 0.7) * 0.04 + math.cos(tick * 0.3) * 0.02;
    yield double.parse((base + ripple).toStringAsFixed(2));
  }
});

@immutable
class BusActivityState {
  final bool txActive;
  final bool rxActive;
  final DateTime? lastActivity;

  const BusActivityState({
    this.txActive = false,
    this.rxActive = false,
    this.lastActivity,
  });
}

class BusActivityNotifier extends StateNotifier<BusActivityState> {
  Timer? _txTimer;
  Timer? _rxTimer;

  BusActivityNotifier() : super(const BusActivityState());

  void pulseTx() {
    _txTimer?.cancel();
    state = BusActivityState(
      txActive: true,
      rxActive: state.rxActive,
      lastActivity: DateTime.now(),
    );
    _txTimer = Timer(const Duration(milliseconds: 180), () {
      if (mounted) {
        state = BusActivityState(
          txActive: false,
          rxActive: state.rxActive,
          lastActivity: state.lastActivity,
        );
      }
    });
  }

  void pulseRx() {
    _rxTimer?.cancel();
    state = BusActivityState(
      txActive: state.txActive,
      rxActive: true,
      lastActivity: DateTime.now(),
    );
    _rxTimer = Timer(const Duration(milliseconds: 180), () {
      if (mounted) {
        state = BusActivityState(
          txActive: state.txActive,
          rxActive: false,
          lastActivity: state.lastActivity,
        );
      }
    });
  }

  void pulseTxRx() {
    pulseTx();
    Future<void>.delayed(const Duration(milliseconds: 60), () {
      if (mounted) pulseRx();
    });
  }

  @override
  void dispose() {
    _txTimer?.cancel();
    _rxTimer?.cancel();
    super.dispose();
  }
}

final busActivityProvider =
    StateNotifierProvider<BusActivityNotifier, BusActivityState>(
  (ref) => BusActivityNotifier(),
);

// ---------------------------------------------------------------------------
// 13 PSA ECUs & Progressive Global Test
// ---------------------------------------------------------------------------

final List<DtcItem> _edc16Dtcs = [
  const DtcItem(
    code: 'P0299',
    description:
        'Turbocharger pressure regulation: Measured pressure too low compared to reference',
    ecuId: 'EDC16C34',
    statusMask: 0xAF,
    confirmed: true,
    active: true,
    milOn: true,
    mileageKm: 142794,
    voltageV: 14.2,
    freezeFrame: {
      'Engine Speed': '2,640 rpm',
      'Vehicle Speed': '94 km/h',
      'Measured Boost': '1,380 mbar',
      'Boost Target': '2,120 mbar',
      'Turbo Solenoid RCO': '78.4 %',
      'Coolant Temp': '88 °C',
      'Atmospheric Press': '1,008 mbar',
    },
  ),
  const DtcItem(
    code: 'P1351',
    description: 'Pre-heating relay circuit: Relay controlled and glow plugs not fed',
    ecuId: 'EDC16C34',
    statusMask: 0x24,
    pending: true,
    mileageKm: 142510,
    voltageV: 12.1,
    freezeFrame: {
      'Engine Speed': '0 rpm',
      'Coolant Temp': '9 °C',
      'Battery Voltage': '12.1 V',
    },
  ),
];

final List<DtcItem> _bsiDtcs = [
  const DtcItem(
    code: 'F40A',
    description: 'Oil level gauge sensor fault: Invalid value received on engine bus',
    ecuId: 'BSI2004',
    statusMask: 0x89,
    confirmed: true,
    active: true,
    mileageKm: 142620,
    voltageV: 12.5,
    freezeFrame: {
      'Ignition State': 'APC ON',
      'BSI Wake State': 'Main Wake',
      'Battery Voltage': '12.5 V',
    },
  ),
  const DtcItem(
    code: 'F99C',
    description: 'Left front sidelamp output: Open circuit or bulb blown',
    ecuId: 'BSI2004',
    statusMask: 0x20,
    pending: true,
    mileageKm: 142700,
    voltageV: 14.1,
  ),
];

final List<DtcItem> _espDtcs = [
  const DtcItem(
    code: 'U1208',
    description:
        'Communication with Engine Management ECU (EDC16C34): Invalid torque data received',
    ecuId: 'ESP_MK60',
    statusMask: 0x28,
    pending: true,
    mileageKm: 142794,
    voltageV: 14.2,
    isCascadedSymptom: true,
    suspectedRootCauseEcu: 'EDC16C34',
    freezeFrame: {
      'Vehicle Speed': '94 km/h',
      'Engine Torque Frame': 'INVALID (0xFF)',
      'Correlated Root ECU': 'EDC16C34 (P0299)',
    },
  ),
];

List<EcuNode> _buildInitialEcus({bool scanned = true}) => [
      EcuNode(
        id: 'BSI2004',
        name: scanned ? 'BSI2004 (Body Systems Interface)' : 'BSI (Body Control)',
        family: 'Gateway / Body',
        bus: EcuBus.hsCan,
        protocol: scanned ? 'KWP2000-CAN' : 'PSA Diag',
        txId: 0x752,
        rxId: 0x652,
        status: scanned ? EcuScanStatus.present : EcuScanStatus.pending,
        identification: scanned ? 'JC BSI2004_P08 · SW 9664059080' : null,
        dtcs: scanned ? _bsiDtcs : const [],
      ),
      EcuNode(
        id: 'EDC16C34',
        name: scanned ? 'EDC16C34 (1.6 HDi Engine)' : 'Engine ECU',
        family: 'Powertrain',
        bus: EcuBus.hsCan,
        protocol: scanned ? 'KWP2000-CAN' : 'PSA Diag',
        txId: 0x6A8,
        rxId: 0x688,
        status: scanned ? EcuScanStatus.present : EcuScanStatus.pending,
        identification: scanned ? 'BOSCH EDC16C34 · DV6TED4 · 9664843780' : null,
        dtcs: scanned ? _edc16Dtcs : const [],
      ),
      EcuNode(
        id: 'ESP_MK60',
        name: scanned ? 'ESP81 / MK60 (ABS / Stability)' : 'ABS / ESP',
        family: 'Chassis / Brakes',
        bus: EcuBus.hsCan,
        protocol: scanned ? 'KWP2000-CAN' : 'PSA Diag',
        txId: 0x6AD,
        rxId: 0x68D,
        status: scanned ? EcuScanStatus.present : EcuScanStatus.pending,
        identification: scanned ? 'BOSCH ESP8.1 · SW 9665344180' : null,
        dtcs: scanned ? _espDtcs : const [],
      ),
      EcuNode(
        id: 'AIRBAG_RBG',
        name: scanned ? 'RBG (Airbag & Pretensioners)' : 'Airbag & Pretensioners',
        family: 'Safety',
        bus: EcuBus.hsCan,
        protocol: scanned ? 'KWP2000-CAN' : 'PSA Diag',
        txId: 0x6AF,
        rxId: 0x68F,
        status: scanned ? EcuScanStatus.present : EcuScanStatus.pending,
        identification: scanned ? 'AUTOLIV SAC_AUTOLIV · 9665100280' : null,
      ),
      EcuNode(
        id: 'DAE_STEER',
        name: scanned ? 'DAE (Electro-Hydraulic Steering)' : 'Power Steering',
        family: 'Chassis / Steering',
        bus: EcuBus.hsCan,
        protocol: scanned ? 'KWP2000-CAN' : 'PSA Diag',
        txId: 0x6B5,
        rxId: 0x695,
        status: scanned ? EcuScanStatus.present : EcuScanStatus.pending,
        identification: scanned ? 'KOYO GEP2 · SW 9664981280' : null,
      ),
      EcuNode(
        id: 'BSM_FUSE',
        name: scanned ? 'BSM (Engine Relay Fusebox)' : 'Engine Fusebox (BSM)',
        family: 'Power Distribution',
        bus: EcuBus.hsCan,
        protocol: scanned ? 'KWP2000-CAN' : 'PSA Diag',
        txId: 0x752,
        rxId: 0x652,
        status: scanned ? EcuScanStatus.present : EcuScanStatus.pending,
        identification: scanned ? 'DELPHI BSM-R02 · 9664706180' : null,
      ),
      EcuNode(
        id: 'ADDGO_FAP',
        name: scanned ? 'ADDGO3 (Eolys FAP Additive Pump)' : 'FAP Additive Pump',
        family: 'Emissions / DPF',
        bus: EcuBus.hsCan,
        protocol: scanned ? 'KWP2000-CAN' : 'PSA Diag',
        txId: 0x6B0,
        rxId: 0x690,
        status: scanned ? EcuScanStatus.present : EcuScanStatus.pending,
        identification: scanned ? 'MARWAL ADDGO3 · SW 9663912080' : null,
      ),
      EcuNode(
        id: 'CLIM_AUTO',
        name: scanned ? 'CLIM (Dual-Zone Automatic A/C)' : 'Climate Control',
        family: 'Comfort / HVAC',
        bus: EcuBus.lsCan,
        protocol: scanned ? 'KWP2000-LS' : 'PSA Diag',
        txId: 0x764,
        rxId: 0x664,
        status: scanned ? EcuScanStatus.present : EcuScanStatus.pending,
        identification: scanned ? 'VALEO CLIM_T7 · SW 9664231080' : null,
      ),
      EcuNode(
        id: 'RD4_AUDIO',
        name: scanned ? 'RD4 (Audio Head Unit)' : 'Audio / Radio',
        family: 'Infotainment',
        bus: EcuBus.lsCan,
        protocol: scanned ? 'KWP2000-LS' : 'PSA Diag',
        txId: 0x760,
        rxId: 0x660,
        status: scanned ? EcuScanStatus.present : EcuScanStatus.pending,
        identification: scanned ? 'BLAUPUNKT RD4 N1M-02 · 9664769877' : null,
      ),
      EcuNode(
        id: 'EMF_DISP',
        name: scanned ? 'EMF-C (Multifunction Display)' : 'Multifunction Display',
        family: 'Infotainment',
        bus: EcuBus.lsCan,
        protocol: scanned ? 'KWP2000-LS' : 'PSA Diag',
        txId: 0x765,
        rxId: 0x665,
        status: scanned ? EcuScanStatus.present : EcuScanStatus.pending,
        identification: scanned ? 'JOHNSON CONTROLS EMF-C · 9664644280' : null,
      ),
      EcuNode(
        id: 'AAS_PARK',
        name: scanned ? 'AAS (Rear Parking Aid)' : 'Parking Aid',
        family: 'Driver Assist',
        bus: EcuBus.lsCan,
        protocol: scanned ? 'KWP2000-LS' : 'PSA Diag',
        txId: 0x75E,
        rxId: 0x65E,
        status: scanned ? EcuScanStatus.present : EcuScanStatus.pending,
        identification: scanned ? 'VALEO AAS_4C · SW 9663821780' : null,
      ),
      EcuNode(
        id: 'COMBINE',
        name: scanned ? 'COMBINE (Instrument Cluster)' : 'Instrument Cluster',
        family: 'Cockpit',
        bus: EcuBus.lsCan,
        protocol: scanned ? 'KWP2000-LS' : 'PSA Diag',
        txId: 0x75F,
        rxId: 0x65F,
        status: scanned ? EcuScanStatus.present : EcuScanStatus.pending,
        identification: scanned ? 'MARELLI COMB_T7 · SW 9665094480' : null,
      ),
      EcuNode(
        id: 'COM2000',
        name: scanned ? 'COM2005 (Steering Column Switch)' : 'Steering Column Switch',
        family: 'Cockpit',
        bus: EcuBus.lsCan,
        protocol: scanned ? 'KWP2000-LS' : 'PSA Diag',
        txId: 0x768,
        rxId: 0x668,
        status: scanned ? EcuScanStatus.present : EcuScanStatus.pending,
        identification: scanned ? 'DELPHI COM2005 · SW 96643928XT' : null,
      ),
    ];

@immutable
class GlobalScanStage {
  final bool isRunning;
  final bool completed;
  final bool cancelled;
  final int currentIndex;
  final int total;
  final String currentEcuName;
  final String currentBusHint;
  final String? lastResultNote;
  final int foundCount;
  final int faultCount;
  final int absentCount;

  const GlobalScanStage({
    this.isRunning = false,
    this.completed = false,
    this.cancelled = false,
    this.currentIndex = 0,
    this.total = 0,
    this.currentEcuName = '',
    this.currentBusHint = '',
    this.lastResultNote,
    this.foundCount = 0,
    this.faultCount = 0,
    this.absentCount = 0,
  });

  double get progress {
    if (total <= 0) return 0.0;
    if (completed) return 1.0;
    return (currentIndex / total).clamp(0.0, 1.0);
  }
}

final globalTestRunningProvider = StateProvider<bool>((ref) => false);

final globalScanStageProvider = StateProvider<GlobalScanStage>(
  (ref) => const GlobalScanStage(),
);

class EcuNodesNotifier extends StateNotifier<List<EcuNode>> {
  final Ref _ref;
  bool _cancelRequested = false;

  /// Always starts unscanned (`EcuScanStatus.pending`) so faults are never shown
  /// before the user actually runs a Global Test or opens a specific computer.
  EcuNodesNotifier(this._ref) : super(_buildInitialEcus(scanned: false));

  /// Scans a single computer on demand. If [force] is true, re-scans even if already scanned.
  Future<void> scanSingleEcu(String ecuId, {bool force = false}) async {
    final current = state.cast<EcuNode?>().firstWhere(
          (e) => e?.id == ecuId,
          orElse: () => null,
        );
    if (current == null) return;
    if (!force && current.status != EcuScanStatus.pending) return;

    _ref.read(busActivityProvider.notifier).pulseTx();
    state = [
      for (final e in state)
        if (e.id == ecuId) e.copyWith(status: EcuScanStatus.scanning) else e,
    ];

    final adapter = _ref.read(activeAdapterProvider);
    if (adapter != null && adapter.transport != AdapterTransport.mock) {
      final activeVehicle = _ref.read(activeGarageVehicleProvider);
      final isKlineCar = _isKlineVehicle(activeVehicle);
      final rustIds = _rustCatalogIdsForUiEcu(ecuId, preferKline: isKlineCar);
      Map<String, dynamic>? matched;
      String? lastErr;
      for (final rid in rustIds) {
        final res = await RustFfiBridge.callAsync(
          'probe_single_ecu_json',
          {'ecu_id': rid},
        );
        if (!mounted) return;
        if (res != null && res['ok'] == true && res['data'] is Map<String, dynamic>) {
          final data = res['data'] as Map<String, dynamic>;
          if (data['responded'] == true || data['present'] == true) {
            matched = data;
            break;
          }
          lastErr = data['error']?.toString();
        } else {
          lastErr = res?['error']?.toString();
        }
      }
      _ref.read(busActivityProvider.notifier).pulseRx();
      if (matched != null) {
        final ident = _formatPsaIdentification(matched['identification']);
        final proto = matched['detected_protocol']?.toString();
        final dtcs = _parseDtcList((matched['dtcs'] as List?) ?? const [], ecuId);
        state = [
          for (final e in state)
            if (e.id == ecuId)
              e.copyWith(
                name: _resolvedEcuName(e, ident),
                protocol: proto ?? e.protocol,
                status: EcuScanStatus.present,
                identification: ident,
                dtcs: dtcs,
              )
            else
              e,
        ];
      } else {
        _ref.read(busLogsProvider.notifier).addFrame(
              BusLogFrame(
                timestamp: DateTime.now(),
                direction: 'RX',
                layer: 'ACTIA',
                channel: ecuId,
                payloadHex: 'ERR',
                decodedNote: lastErr ?? 'No response',
              ),
            );
        state = [
          for (final e in state)
            if (e.id == ecuId)
              e.copyWith(status: EcuScanStatus.absent, dtcs: const [])
            else
              e,
        ];
      }
      return;
    }

    await Future<void>.delayed(const Duration(milliseconds: 240));
    if (!mounted) return;

    final template = _buildInitialEcus(scanned: true);
    final match = template.firstWhere(
      (t) => t.id == ecuId,
      orElse: () => current.copyWith(status: EcuScanStatus.present),
    );
    _ref.read(busActivityProvider.notifier).pulseRx();
    state = [
      for (final e in state)
        if (e.id == ecuId) match else e,
    ];
  }

  static bool _isKlineVehicle(GarageVehicle v) {
    final arch = v.architecture.toLowerCase();
    final model = v.model.toLowerCase();
    return arch.contains('k-line') ||
        arch.contains('van') ||
        model.contains('206') ||
        model.contains('106') ||
        model.contains('306') ||
        model.contains('406');
  }

  static List<String> _rustCatalogIdsForUiEcu(
    String uiId, {
    bool preferKline = false,
  }) =>
      switch (uiId) {
        'EDC16C34' => preferKline
            ? const ['ECM_KLINE']
            : const ['ECM_UDS', 'ECM_KWP', 'ECM_KLINE'],
        'BSI2004' => preferKline
            ? const ['BSI_KLINE']
            : const ['BSI', 'BSI_KLINE'],
        'ESP_MK60' || 'ESP81' => preferKline
            ? const ['ABS_KLINE']
            : const ['ABS_CAN2004', 'ABS_CAN2010', 'ABS_KLINE'],
        'AIRBAG_RBG' || 'RBG_AUTOLIV' => preferKline
            ? const ['AIRBAG_VAN']
            : const ['AIRBAG', 'AIRBAG_VAN'],
        'BVA_AM6' => preferKline
            ? const ['BVA_KLINE']
            : const ['TCM', 'BVA_KLINE'],
        'DAE_STEER' || 'DAE_GEP' => preferKline
            ? const ['DAE_KLINE']
            : const ['DAE', 'DAE_KLINE'],
        'CLIM_AUTO' || 'CLIM_REG' => preferKline
            ? const ['CLIM_VAN']
            : const ['CLIM', 'CLIM_VAN'],
        'COMBINE' => preferKline
            ? const ['COMBINE_VAN']
            : const ['COMBINE', 'COMBINE_VAN'],
        'COM2000' => preferKline
            ? const ['COM2000_VAN']
            : const ['COM2000_VAN'],
        'RD4_AUDIO' || 'RD4_RADIO' => preferKline
            ? const ['RADIO_VAN']
            : const ['RADIO', 'RADIO_VAN'],
        'EMF_DISP' || 'EMF_C' => preferKline
            ? const ['EMF_VAN']
            : const ['EMF', 'EMF_VAN'],
        'AAS_PARK' => const ['AAS'],
        'BSR_TRAILER' => const ['BSR'],
        _ => [uiId],
      };

  static const Map<String, String> _knownPsaHwLabels = <String, String>{
    '9644955480': 'Magneti Marelli IAW 48P2.3T (2.0 16V)',
    '9649140480': 'Magneti Marelli IAW 48P2.3T (2.0 16V)',
  };

  static String? _formatPsaIdentification(dynamic rawIdent) {
    if (rawIdent == null) return null;
    if (rawIdent is String && rawIdent.isNotEmpty) return rawIdent;
    if (rawIdent is List && rawIdent.isNotEmpty) {
      final bytes = rawIdent.whereType<num>().map((n) => n.toInt() & 0xFF).toList();
      if (bytes.isEmpty) return null;
      final hex = bytes
          .map((b) => b.toRadixString(16).toUpperCase().padLeft(2, '0'))
          .join();
      // PSA KWP2000 21 80 identification: [HW 5 bytes][00 02][SW 5 bytes]...
      if (bytes.length >= 12 && bytes[0] == 0x96) {
        final hw = hex.substring(0, 10);
        final sw = hex.substring(14, 24);
        final known = _knownPsaHwLabels[hw] ?? _knownPsaHwLabels[sw];
        if (known != null) {
          return '$known · HW $hw · SW $sw';
        }
        return 'PSA HW $hw · SW $sw';
      }
      return 'ID $hex';
    }
    return null;
  }

  static String _resolvedEcuName(EcuNode ecu, String? ident) {
    if (ident != null) {
      for (final entry in _knownPsaHwLabels.entries) {
        if (ident.contains(entry.key) || ident.contains(entry.value)) {
          return 'Engine ECU · ${entry.value}';
        }
      }
    }
    return ecu.name;
  }

  static List<DtcItem> _parseDtcList(List<dynamic> rawList, String ecuId) {
    final items = <DtcItem>[];
    for (final raw in rawList) {
      if (raw is! Map<String, dynamic>) continue;
      final code = raw['code']?.toString() ?? 'UNKNOWN';
      final desc = raw['description']?.toString() ?? 'Fault $code';
      final mask = (raw['status_mask'] as num?)?.toInt() ?? 0;
      items.add(
        DtcItem(
          code: code,
          description: desc,
          ecuId: ecuId,
          statusMask: mask,
          confirmed: (mask & 0x08) != 0,
          active: (mask & 0x01) != 0,
          pending: (mask & 0x04) != 0,
          milOn: (mask & 0x80) != 0,
        ),
      );
    }
    return items;
  }

  static String _busHintForRustId(String rustId) => switch (rustId) {
        'ECM_KLINE' => 'K-Line Pin 7 (K10) · 5-Baud KWP2000 (0x10)',
        'BSI_KLINE' => 'K-Line Pin 11 (K16) · Fast Init 25ms (0xD0)',
        'ABS_KLINE' => 'K-Line Pin 12 (K11) · Fast Init 25ms (0x20)',
        'DAE_KLINE' => 'K-Line Pin 12 (K11) · Fast Init 25ms (0xE9)',
        'BVA_KLINE' => 'K-Line Pin 7 (K10) · Fast Init 25ms (0x24)',
        'AIRBAG_VAN' => 'Pin 11 (K16) · BSI VAN Gateway (0xB3)',
        'COM2000_VAN' => 'Pin 11 (K16) · BSI VAN Gateway (0x34)',
        'COMBINE_VAN' => 'Pin 11 (K16) · BSI VAN Gateway (0x5B)',
        'EMF_VAN' => 'Pin 11 (K16) · BSI VAN Gateway (0xB5)',
        'RADIO_VAN' => 'Pin 11 (K16) · BSI VAN Gateway (0x54)',
        'CLIM_VAN' => 'Pin 11 (K16) · BSI VAN Gateway (0x31)',
        'CPL_VAN' => 'Pin 11 (K16) · BSI VAN Gateway (0x45)',
        'ALARM_VAN' => 'Pin 11 (K16) · BSI VAN Gateway (0x38)',
        'CD_VAN' => 'Pin 11 (K16) · BSI VAN Gateway (0xD9)',
        'TOUV_KLINE' => 'K-Line Pin 11 (K16) · Fast Init 25ms (0x5E)',
        'BSI' => 'HS-CAN 500k · Pins 6/14',
        'ECM_UDS' => 'HS-CAN 500k · UDS',
        'ECM_KWP' => 'HS-CAN 500k · KWP2000',
        _ => 'PSA Diagnostic Bus',
      };

  Future<void> startGlobalTest() async {
    if (_ref.read(globalTestRunningProvider)) return;
    _cancelRequested = false;
    _ref.read(globalTestRunningProvider.notifier).state = true;

    final adapter = _ref.read(activeAdapterProvider);

    // Real hardware path via Rust FFI — step-by-step per ECU for live progress
    if (adapter != null && adapter.transport != AdapterTransport.mock) {
      final activeVehicle = _ref.read(activeGarageVehicleProvider);
      final isKlineCar = _isKlineVehicle(activeVehicle);

      // Reset all computers to pending first so only the active card spins.
      state = [
        for (final e in state)
          e.copyWith(status: EcuScanStatus.pending, dtcs: const []),
      ];

      // Determine the ordered scan queue relevant to this vehicle's bus.
      // For K-Line / VAN (e.g. Peugeot 206 MUX), follow official PP2000 order:
      // BSI first, then all VAN-gatewayed ECUs on Pin 11 (K16), then direct K-Line ECUs.
      const klineOrder = <String>[
        'BSI2004',
        'EMF_DISP',
        'COMBINE',
        'AIRBAG_RBG',
        'CLIM_AUTO',
        'COM2000',
        'RD4_AUDIO',
        'EDC16C34',
        'ESP_MK60',
        'DAE_STEER',
      ];
      final byId = <String, EcuNode>{for (final e in state) e.id: e};
      final queue = isKlineCar
          ? <EcuNode>[
              for (final id in klineOrder)
                if (byId.containsKey(id)) byId[id]!,
            ]
          : List<EcuNode>.from(state);

      int foundCount = 0;
      int faultCount = 0;
      int absentCount = 0;
      String? lastNote;

      for (var i = 0; i < queue.length; i++) {
        if (_cancelRequested || !mounted) break;

        final ecu = queue[i];
        final rustIds =
            _rustCatalogIdsForUiEcu(ecu.id, preferKline: isKlineCar);
        final primaryRustId = rustIds.isNotEmpty ? rustIds.first : ecu.id;

        _ref.read(globalScanStageProvider.notifier).state = GlobalScanStage(
          isRunning: true,
          currentIndex: i,
          total: queue.length,
          currentEcuName: ecu.name,
          currentBusHint: _busHintForRustId(primaryRustId),
          lastResultNote: lastNote,
          foundCount: foundCount,
          faultCount: faultCount,
          absentCount: absentCount,
        );

        state = [
          for (final e in state)
            if (e.id == ecu.id)
              e.copyWith(status: EcuScanStatus.scanning)
            else
              e,
        ];
        _ref.read(busActivityProvider.notifier).pulseTx();

        Map<String, dynamic>? matched;
        for (final rid in rustIds) {
          if (_cancelRequested || !mounted) break;
          final res = await RustFfiBridge.callAsync(
            'probe_single_ecu_json',
            {'ecu_id': rid},
          );
          if (!mounted) return;
          if (res != null &&
              res['ok'] == true &&
              res['data'] is Map<String, dynamic>) {
            final data = res['data'] as Map<String, dynamic>;
            if (data['responded'] == true || data['present'] == true) {
              matched = data;
              break;
            }
          }
        }
        if (!mounted) return;
        _ref.read(busActivityProvider.notifier).pulseRx();

        if (matched != null) {
          final ident = _formatPsaIdentification(matched['identification']);
          final proto = matched['detected_protocol']?.toString();
          final dtcs = _parseDtcList(
            (matched['dtcs'] as List?) ?? const [],
            ecu.id,
          );
          final resolvedName = _resolvedEcuName(ecu, ident);
          foundCount++;
          faultCount += dtcs.length;
          lastNote = dtcs.isEmpty
              ? '$resolvedName — OK (0 faults)'
              : '$resolvedName — ${dtcs.length} ${dtcs.length == 1 ? 'fault' : 'faults'}';
          state = [
            for (final e in state)
              if (e.id == ecu.id)
                e.copyWith(
                  name: resolvedName,
                  protocol: proto ?? e.protocol,
                  status: EcuScanStatus.present,
                  identification: ident,
                  dtcs: dtcs,
                )
              else
                e,
          ];
        } else {
          absentCount++;
          lastNote = '${ecu.name} — No dialogue';
          state = [
            for (final e in state)
              if (e.id == ecu.id)
                e.copyWith(status: EcuScanStatus.absent, dtcs: const [])
              else
                e,
          ];
        }
      }

      if (!mounted) return;
      // Mark non-queued CAN-only modules as absent on K-Line vehicles after scan finishes.
      if (!_cancelRequested && isKlineCar) {
        final queuedIds = queue.map((e) => e.id).toSet();
        state = [
          for (final e in state)
            if (!queuedIds.contains(e.id) && e.status == EcuScanStatus.pending)
              e.copyWith(status: EcuScanStatus.absent, dtcs: const [])
            else
              e,
        ];
      }

      _ref.read(globalScanStageProvider.notifier).state = GlobalScanStage(
        isRunning: false,
        completed: !_cancelRequested,
        cancelled: _cancelRequested,
        currentIndex: queue.length,
        total: queue.length,
        currentEcuName: '',
        currentBusHint: '',
        lastResultNote: lastNote,
        foundCount: foundCount,
        faultCount: faultCount,
        absentCount: absentCount,
      );
      _ref.read(globalTestRunningProvider.notifier).state = false;
      final totalDtcs = state.fold<int>(0, (sum, e) => sum + e.dtcCount);
      _ref
          .read(garageVehiclesProvider.notifier)
          .updateDtcCount(activeVehicle.vin, totalDtcs);
      return;
    }

    final supportsLsCan = adapter?.capabilities.supportsLsCanPins3And8 ?? true;
    final template = _buildInitialEcus(scanned: true);

    state = _buildInitialEcus(scanned: false);

    for (var i = 0; i < state.length; i++) {
      if (_cancelRequested || !mounted) break;

      final ecu = state[i];
      state = [
        for (var j = 0; j < state.length; j++)
          if (j == i) ecu.copyWith(status: EcuScanStatus.scanning) else state[j],
      ];

      final txHex = '0x${ecu.txId.toRadixString(16).toUpperCase()}';
      final rxHex = '0x${ecu.rxId.toRadixString(16).toUpperCase()}';

      _ref.read(busActivityProvider.notifier).pulseTx();
      _ref.read(busLogsProvider.notifier).addFrame(
            BusLogFrame(
              timestamp: DateTime.now(),
              direction: 'TX',
              layer: 'KWP',
              channel: txHex,
              payloadHex: '21 80',
              decodedNote: 'ReadEcuIdentification (${ecu.id})',
            ),
          );

      await Future<void>.delayed(const Duration(milliseconds: 220));
      if (_cancelRequested || !mounted) break;

      final reachable = ecu.bus != EcuBus.lsCan || supportsLsCan;
      final result = template[i];

      if (reachable) {
        _ref.read(busActivityProvider.notifier).pulseRx();
        _ref.read(busLogsProvider.notifier).addFrame(
              BusLogFrame(
                timestamp: DateTime.now(),
                direction: 'RX',
                layer: 'KWP',
                channel: rxHex,
                payloadHex: '61 80 96 64 05 90 80',
                decodedNote:
                    '${ecu.id} OK · ${result.dtcs.length} DTC(s) · ${result.identification ?? ''}',
              ),
            );
      } else {
        _ref.read(busLogsProvider.notifier).addFrame(
              BusLogFrame(
                timestamp: DateTime.now(),
                direction: 'RX',
                layer: 'CAN',
                channel: rxHex,
                payloadHex: 'NO DATA',
                decodedNote:
                    '${ecu.id} unreachable — LS-CAN Pins 3&8 adapter/cable required',
              ),
            );
      }

      state = [
        for (var j = 0; j < state.length; j++)
          if (j == i)
            ecu.copyWith(
              status: reachable ? EcuScanStatus.present : EcuScanStatus.absent,
              identification: reachable ? result.identification : null,
              dtcs: reachable ? result.dtcs : const [],
            )
          else
            state[j],
      ];
    }

    if (mounted) {
      _ref.read(globalTestRunningProvider.notifier).state = false;
      final totalDtcs = state.fold<int>(0, (sum, e) => sum + e.dtcCount);
      final activeVehicle = _ref.read(activeGarageVehicleProvider);
      _ref
          .read(garageVehiclesProvider.notifier)
          .updateDtcCount(activeVehicle.vin, totalDtcs);
    }
  }

  void stopGlobalTest() {
    _cancelRequested = true;
    _ref.read(globalTestRunningProvider.notifier).state = false;
  }

  Future<void> clearAllDtcs() async {
    for (final ecu in state) {
      if (ecu.dtcs.isNotEmpty) {
        await clearEcuDtcs(ecu.id);
      }
    }
  }

  Future<void> clearEcuDtcs(String ecuId) async {
    final idx = state.indexWhere((e) => e.id == ecuId);
    if (idx < 0) return;

    final ecu = state[idx];
    final txHex = '0x${ecu.txId.toRadixString(16).toUpperCase()}';
    final rxHex = '0x${ecu.rxId.toRadixString(16).toUpperCase()}';

    _ref.read(busActivityProvider.notifier).pulseTx();
    _ref.read(busLogsProvider.notifier).addFrame(
          BusLogFrame(
            timestamp: DateTime.now(),
            direction: 'TX',
            layer: 'UDS',
            channel: txHex,
            payloadHex: '14 FF FF',
            decodedNote: 'ClearDiagnosticInformation (${ecu.id})',
          ),
        );

    await Future<void>.delayed(const Duration(milliseconds: 160));
    if (!mounted) return;

    _ref.read(busActivityProvider.notifier).pulseRx();
    _ref.read(busLogsProvider.notifier).addFrame(
          BusLogFrame(
            timestamp: DateTime.now(),
            direction: 'RX',
            layer: 'UDS',
            channel: rxHex,
            payloadHex: '54',
            decodedNote: 'PositiveResponse ClearDTC (${ecu.id})',
          ),
        );

    state = [
      for (final e in state)
        if (e.id == ecuId) e.copyWith(dtcs: const []) else e,
    ];

    final totalDtcs = state.fold<int>(0, (sum, e) => sum + e.dtcCount);
    final activeVehicle = _ref.read(activeGarageVehicleProvider);
    _ref
        .read(garageVehiclesProvider.notifier)
        .updateDtcCount(activeVehicle.vin, totalDtcs);
  }
}

final ecuNodesProvider =
    StateNotifierProvider<EcuNodesNotifier, List<EcuNode>>(
  (ref) => EcuNodesNotifier(ref),
);

final globalTestProgressProvider = Provider<double>((ref) {
  final ecus = ref.watch(ecuNodesProvider);
  if (ecus.isEmpty) return 0;
  final completed = ecus
      .where((e) =>
          e.status == EcuScanStatus.present ||
          e.status == EcuScanStatus.absent ||
          e.status == EcuScanStatus.error)
      .length;
  return completed / ecus.length;
});

final selectedEcuIdProvider = StateProvider<String>((ref) => 'EDC16C34');

final selectedEcuProvider = Provider<EcuNode?>((ref) {
  final id = ref.watch(selectedEcuIdProvider);
  final ecus = ref.watch(ecuNodesProvider);
  for (final e in ecus) {
    if (e.id == id) return e;
  }
  return ecus.isNotEmpty ? ecus.first : null;
});

// ---------------------------------------------------------------------------
// Live Data PIDs & 10 Hz Simulated Telemetry Stream
// ---------------------------------------------------------------------------

const List<LivePid> _initialLivePids = [
  LivePid(
    id: 'rpm',
    ecuId: 'EDC16C34',
    name: 'Engine Speed',
    didHex: '0x21 C1',
    unit: 'rpm',
    value: 842,
    minValue: 0,
    maxValue: 5500,
    warnHigh: 4500,
    rawHex: '03 4A',
    pinned: true,
  ),
  LivePid(
    id: 'coolant_temp',
    ecuId: 'EDC16C34',
    name: 'Coolant Temperature',
    didHex: '0x21 C2',
    unit: '°C',
    value: 88.4,
    minValue: -20,
    maxValue: 130,
    warnHigh: 105,
    rawHex: '80',
    pinned: true,
  ),
  LivePid(
    id: 'boost_pressure',
    ecuId: 'EDC16C34',
    name: 'Turbo Boost Pressure',
    didHex: '0x21 C4',
    unit: 'mbar',
    value: 1042,
    minValue: 800,
    maxValue: 2600,
    warnHigh: 2350,
    rawHex: '04 12',
    pinned: true,
  ),
  LivePid(
    id: 'battery_voltage',
    ecuId: 'BSI2004',
    name: 'Battery Voltage (+BAT)',
    didHex: '0x21 04',
    unit: 'V',
    value: 12.6,
    minValue: 9.0,
    maxValue: 16.0,
    warnLow: 11.8,
    warnHigh: 14.9,
    rawHex: '7E',
    pinned: true,
  ),
  LivePid(
    id: 'dpf_soot_mass',
    ecuId: 'EDC16C34',
    name: 'DPF Soot Mass',
    didHex: '0x21 D2',
    unit: 'g',
    value: 24.8,
    minValue: 0,
    maxValue: 50,
    warnHigh: 35,
    rawHex: '00 F8',
    pinned: false,
  ),
  LivePid(
    id: 'dpf_diff_pressure',
    ecuId: 'EDC16C34',
    name: 'DPF Diff Pressure',
    didHex: '0x21 D3',
    unit: 'mbar',
    value: 38.5,
    minValue: 0,
    maxValue: 350,
    warnHigh: 200,
    rawHex: '01 81',
    pinned: false,
  ),
  LivePid(
    id: 'inj_trim_1',
    ecuId: 'EDC16C34',
    name: 'Injector 1 Correction',
    didHex: '0x21 E1',
    unit: 'mg/str',
    value: 0.14,
    minValue: -5.0,
    maxValue: 5.0,
    warnHigh: 2.5,
    warnLow: -2.5,
    rawHex: '00 0E',
    pinned: false,
  ),
  LivePid(
    id: 'inj_trim_2',
    ecuId: 'EDC16C34',
    name: 'Injector 2 Correction',
    didHex: '0x21 E2',
    unit: 'mg/str',
    value: -0.22,
    minValue: -5.0,
    maxValue: 5.0,
    warnHigh: 2.5,
    warnLow: -2.5,
    rawHex: 'FF EA',
    pinned: false,
  ),
  LivePid(
    id: 'inj_trim_3',
    ecuId: 'EDC16C34',
    name: 'Injector 3 Correction',
    didHex: '0x21 E3',
    unit: 'mg/str',
    value: 0.31,
    minValue: -5.0,
    maxValue: 5.0,
    warnHigh: 2.5,
    warnLow: -2.5,
    rawHex: '00 1F',
    pinned: false,
  ),
  LivePid(
    id: 'inj_trim_4',
    ecuId: 'EDC16C34',
    name: 'Injector 4 Correction',
    didHex: '0x21 E4',
    unit: 'mg/str',
    value: -0.23,
    minValue: -5.0,
    maxValue: 5.0,
    warnHigh: 2.5,
    warnLow: -2.5,
    rawHex: 'FF E9',
    pinned: false,
  ),
  LivePid(
    id: 'vehicle_speed',
    ecuId: 'ESP_MK60',
    name: 'Vehicle Speed',
    didHex: '0x21 A0',
    unit: 'km/h',
    value: 0,
    minValue: 0,
    maxValue: 240,
    rawHex: '00 00',
    pinned: false,
  ),
];

class LivePidsNotifier extends StateNotifier<List<LivePid>> {
  LivePidsNotifier({required bool fakeData})
      : super(fakeData ? _initialLivePids : const []);

  void togglePin(String pidId) {
    state = [
      for (final p in state)
        if (p.id == pidId) p.copyWith(pinned: !p.pinned) else p,
    ];
  }

  void replaceFromLiveReadings(List<LivePid> readings) {
    final prevPinned = <String, bool>{
      for (final p in state) p.id: p.pinned,
    };
    final hadAny = state.isNotEmpty;
    state = [
      for (int i = 0; i < readings.length; i++)
        readings[i].copyWith(
          pinned: hadAny ? (prevPinned[readings[i].id] ?? false) : i < 4,
        ),
    ];
  }

  void updateFromSample(LiveSample sample) {
    state = [
      for (final p in state)
        if (sample.values.containsKey(p.id))
          p.copyWith(
            value: sample.values[p.id]!,
            rawHex: _encodeRawHex(sample.values[p.id]!),
          )
        else
          p,
    ];
  }

  static String _encodeRawHex(double v) {
    final scaled = (v.abs() * 10).round().clamp(0, 65535);
    final hi = ((scaled >> 8) & 0xFF).toRadixString(16).padLeft(2, '0');
    final lo = (scaled & 0xFF).toRadixString(16).padLeft(2, '0');
    return '${hi.toUpperCase()} ${lo.toUpperCase()}';
  }
}

final livePidsProvider =
    StateNotifierProvider<LivePidsNotifier, List<LivePid>>(
  (ref) => LivePidsNotifier(fakeData: ref.watch(fakeDataModeProvider)),
);

/// True only while the Live Data tab is mounted on screen, so real hardware
/// polling never competes with Global Scan or Garage auto-detection.
final liveDataViewActiveProvider = StateProvider<bool>((ref) => false);

/// Live telemetry stream powering oscilloscope & PID cards.
/// - In `--fake-data` mode: 10 Hz simulated demo waveform.
/// - In real hardware mode: polls actual OBD-II / KWP2000 live PIDs via Rust FFI
///   ONLY while the Live Data tab is active (never emits invented numbers).
final liveSampleStreamProvider = StreamProvider<LiveSample>((ref) async* {
  final fakeData = ref.watch(fakeDataModeProvider);
  if (fakeData) {
    var t = 0.0;
    await for (final _
        in Stream<void>.periodic(const Duration(milliseconds: 100))) {
      t += 0.1;
      final dpf = ref.read(dpfStatusProvider);
      final regenBoost = dpf.regenActive ? 1400.0 : 0.0;

      final rpm = (840 +
              regenBoost +
              math.sin(t * 0.9) * 320 +
              math.sin(t * 2.3) * 45)
          .clamp(780.0, 4200.0);
      final coolant = (88.0 + math.sin(t * 0.15) * 2.4).clamp(70.0, 102.0);
      final boost = (1015 + (rpm - 780) * 0.42 + math.sin(t * 1.1) * 35)
          .clamp(980.0, 2250.0);
      final batt = dpf.regenActive
          ? 14.15 + math.sin(t * 0.8) * 0.05
          : 12.60 + math.sin(t * 0.8) * 0.04;
      final soot = dpf.sootMassGrams;
      final diffP = (dpf.diffPressureMbar +
              (rpm - 800) * 0.025 +
              math.sin(t * 1.5) * 3.0)
          .clamp(5.0, 260.0);
      final speed = dpf.regenActive
          ? 0.0
          : (math.max(0.0, math.sin(t * 0.35) * 68)).roundToDouble();

      final sample = LiveSample(
        timestamp: DateTime.now(),
        values: {
          'rpm': double.parse(rpm.toStringAsFixed(0)),
          'coolant_temp': double.parse(coolant.toStringAsFixed(1)),
          'boost_pressure': double.parse(boost.toStringAsFixed(0)),
          'battery_voltage': double.parse(batt.toStringAsFixed(2)),
          'dpf_soot_mass': double.parse(soot.toStringAsFixed(1)),
          'dpf_diff_pressure': double.parse(diffP.toStringAsFixed(1)),
          'inj_trim_1': double.parse(
            (0.14 + math.sin(t * 1.2) * 0.08).toStringAsFixed(2),
          ),
          'inj_trim_2': double.parse(
            (-0.22 + math.cos(t * 1.1) * 0.09).toStringAsFixed(2),
          ),
          'inj_trim_3': double.parse(
            (0.31 + math.sin(t * 0.9) * 0.07).toStringAsFixed(2),
          ),
          'inj_trim_4': double.parse(
            (-0.23 + math.cos(t * 1.3) * 0.08).toStringAsFixed(2),
          ),
          'vehicle_speed': speed,
        },
      );

      ref.read(livePidsProvider.notifier).updateFromSample(sample);
      yield sample;
    }
    return;
  }

  // Real hardware polling loop (active only while LiveDataTab is open).
  while (true) {
    final isViewActive = ref.read(liveDataViewActiveProvider);
    final adapter = ref.read(activeAdapterProvider);
    final isScanning = ref.read(globalTestRunningProvider);

    if (isViewActive &&
        !isScanning &&
        adapter != null &&
        adapter.transport != AdapterTransport.mock) {
      final vehicle = ref.read(activeGarageVehicleProvider);
      final busMode = EcuNodesNotifier._isKlineVehicle(vehicle) ? 'kline' : 'auto';
      final selectedEcu = ref.read(selectedEcuIdProvider);
      final res = await RustFfiBridge.callAsync(
        'read_live_pids_json',
        {
          if (selectedEcu != null) 'ecu_id': selectedEcu,
          'bus_mode': busMode,
        },
      );
      if (res != null && res['ok'] == true && res['data'] is List) {
        final rawList = res['data'] as List;
        final readings = <LivePid>[];
        final values = <String, double>{};
        for (final item in rawList) {
          if (item is! Map<String, dynamic>) continue;
          final id = item['id']?.toString();
          final val = (item['value'] as num?)?.toDouble();
          if (id == null || val == null) continue;
          values[id] = val;
          readings.add(
            LivePid(
              id: id,
              ecuId: item['ecu_id']?.toString() ?? 'ECM',
              name: item['name']?.toString() ?? id,
              didHex: item['did_hex']?.toString() ?? '',
              unit: item['unit']?.toString() ?? '',
              value: val,
              minValue: (item['min_nominal'] as num?)?.toDouble() ?? 0.0,
              maxValue: (item['max_nominal'] as num?)?.toDouble() ?? 100.0,
              rawHex: item['raw_hex']?.toString() ?? '',
              pinned: false,
            ),
          );
        }
        if (readings.isNotEmpty) {
          ref.read(livePidsProvider.notifier).replaceFromLiveReadings(readings);
          yield LiveSample(timestamp: DateTime.now(), values: values);
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 1200));
    } else {
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
  }
});

// ---------------------------------------------------------------------------
// Power-User Bus Monitor Logs & Raw UDS Console
// ---------------------------------------------------------------------------

final List<BusLogFrame> _initialBusLogs = [
  BusLogFrame(
    timestamp: DateTime.now().subtract(const Duration(seconds: 6)),
    direction: 'TX',
    layer: 'AT',
    channel: 'HAL',
    payloadHex: '41 54 49',
    decodedNote: 'ATI — Adapter identification probe',
  ),
  BusLogFrame(
    timestamp: DateTime.now().subtract(const Duration(seconds: 5)),
    direction: 'RX',
    layer: 'AT',
    channel: 'HAL',
    payloadHex: '70 70 32 30 30 30 2D 6D 6F 63 6B',
    decodedNote: 'pp2000-hal::mock ready · +BAT 12.6V',
  ),
  BusLogFrame(
    timestamp: DateTime.now().subtract(const Duration(seconds: 4)),
    direction: 'TX',
    layer: 'KWP',
    channel: '0x752',
    payloadHex: '21 81',
    decodedNote: 'ReadVIN (BSI2004)',
  ),
  BusLogFrame(
    timestamp: DateTime.now().subtract(const Duration(seconds: 3)),
    direction: 'RX',
    layer: 'KWP',
    channel: '0x652',
    payloadHex: '61 81 56 46 33 34 43 39 48 5A 48 39 53 31 32 33 34 35 36',
    decodedNote: 'VIN = VF34C9HZH9S123456 (ISO-TP 3 frames)',
  ),
];

class BusLogsNotifier extends StateNotifier<List<BusLogFrame>> {
  final Ref _ref;

  BusLogsNotifier(this._ref) : super(_initialBusLogs);

  void addFrame(BusLogFrame frame) {
    final next = [...state, frame];
    state = next.length > 500 ? next.sublist(next.length - 500) : next;
  }

  void clear() {
    state = const [];
  }

  Future<void> sendRawUds(String ecuId, String hex) async {
    final normalized = hex
        .trim()
        .toUpperCase()
        .replaceAll(RegExp(r'[^0-9A-F]'), ' ')
        .split(RegExp(r'\s+'))
        .where((s) => s.isNotEmpty)
        .join(' ');
    if (normalized.isEmpty) return;

    final ecus = _ref.read(ecuNodesProvider);
    final ecu = ecus.firstWhere(
      (e) => e.id == ecuId,
      orElse: () => ecus.first,
    );
    final txHex = '0x${ecu.txId.toRadixString(16).toUpperCase()}';
    final rxHex = '0x${ecu.rxId.toRadixString(16).toUpperCase()}';

    _ref.read(busActivityProvider.notifier).pulseTx();
    addFrame(
      BusLogFrame(
        timestamp: DateTime.now(),
        direction: 'TX',
        layer: 'UDS',
        channel: txHex,
        payloadHex: normalized,
        decodedNote: 'Raw request -> ${ecu.id}',
      ),
    );

    await Future<void>.delayed(const Duration(milliseconds: 90));
    if (!mounted) return;

    final firstByte = int.tryParse(normalized.split(' ').first, radix: 16);
    final String rxPayload;
    final String rxNote;
    if (firstByte == 0x3E) {
      rxPayload = '7E 00';
      rxNote = 'TesterPresent PositiveResponse';
    } else if (firstByte == 0x10) {
      rxPayload = '50 03 00 32 01 F4';
      rxNote = 'DiagnosticSessionControl Extended (P2=50ms)';
    } else if (firstByte == 0x22) {
      rxPayload = '62 ${normalized.substring(2).trim()} 56 46 33 34 43 39';
      rxNote = 'ReadDataByIdentifier PositiveResponse';
    } else if (firstByte != null && firstByte < 0x80) {
      final posSid = (firstByte + 0x40).toRadixString(16).toUpperCase().padLeft(2, '0');
      rxPayload = '$posSid 00';
      rxNote = 'PositiveResponse from ${ecu.id}';
    } else {
      rxPayload = '7F ${normalized.split(' ').first} 11';
      rxNote = 'NegativeResponse (serviceNotSupported)';
    }

    _ref.read(busActivityProvider.notifier).pulseRx();
    addFrame(
      BusLogFrame(
        timestamp: DateTime.now(),
        direction: 'RX',
        layer: 'UDS',
        channel: rxHex,
        payloadHex: rxPayload,
        decodedNote: rxNote,
      ),
    );
  }
}

final busLogsProvider =
    StateNotifierProvider<BusLogsNotifier, List<BusLogFrame>>(
  (ref) => BusLogsNotifier(ref),
);

// ---------------------------------------------------------------------------
// BSI Telecoding (Staged Diff, Auto-Snapshot Backup & One-Click Rollback)
// ---------------------------------------------------------------------------

@immutable
class TelecodingSnapshot {
  final String id;
  final DateTime createdAt;
  final String ecuId;
  final String note;
  final Map<String, String> values;

  const TelecodingSnapshot({
    required this.id,
    required this.createdAt,
    required this.ecuId,
    required this.note,
    required this.values,
  });
}

const List<TelecodingParam> _initialTelecodingParams = [
  TelecodingParam(
    key: 'bsi_cruise_control',
    label: 'Cruise Control & Speed Limiter',
    description:
        'Enables the steering-column cruise control (RVV) and speed limiter (LVV) stalk. Requires the stalk, 4-wire brake switch, and clutch switch to be fitted, plus matching Engine ECU coding.',
    group: 'Driving Assistance',
    currentValue: 'Absent',
    allowedValues: ['Absent', 'Cruise Control Only', 'Cruise + Speed Limiter'],
    rawZoneHex: '21 01 00',
  ),
  TelecodingParam(
    key: 'bsi_drl',
    label: 'Daytime Running Lights (DRL)',
    description:
        'Automatically switches on daytime lights whenever the engine is running (Scandinavian mode uses dipped beams + tail lights; dedicated mode uses separate DRL bulbs if fitted).',
    group: 'Lighting & Visibility',
    currentValue: 'Disabled',
    allowedValues: ['Disabled', 'Dedicated DRL Bulbs', 'Dipped Beam DRL'],
    rawZoneHex: '21 04 02',
  ),
  TelecodingParam(
    key: 'bsi_auto_lock',
    label: 'Automatic Door Locking (>10 km/h)',
    description:
        'Automatically locks all doors and the boot once the car exceeds 10 km/h. Doors still unlock immediately from the inside handle or in a collision.',
    group: 'Access & Security',
    currentValue: 'Enabled',
    allowedValues: ['Disabled', 'Enabled'],
    rawZoneHex: '21 08 01',
  ),
  TelecodingParam(
    key: 'bsi_rear_wiper_rev',
    label: 'Rear Wiper Auto-Wipe on Reverse',
    description:
        'Automatically sweeps the rear wiper when reverse gear is engaged while the front wipers are active.',
    group: 'Lighting & Visibility',
    currentValue: 'Enabled',
    allowedValues: ['Disabled', 'Enabled'],
    rawZoneHex: '21 09 01',
  ),
  TelecodingParam(
    key: 'bsi_follow_me_home',
    label: 'Follow-Me-Home Headlights',
    description:
        'Keeps dipped-beam headlights illuminated for the chosen duration after switching off the ignition and flashing the main beam stalk.',
    group: 'Lighting & Visibility',
    currentValue: '30 seconds',
    allowedValues: ['Disabled', '15 seconds', '30 seconds', '60 seconds'],
    rawZoneHex: '21 0C 1E',
  ),
  TelecodingParam(
    key: 'bsi_rd4_aux1',
    label: 'RD4 AUX1 Audio Input',
    description:
        'Activates the rear 12-pin Quadlock AUX1 input on the factory head unit so an aftermarket 3.5 mm cable or Bluetooth receiver appears when pressing SOURCE.',
    group: 'Infotainment',
    currentValue: 'Deactivated',
    allowedValues: ['Deactivated', 'Classic AUX', 'External Mute'],
    rawZoneHex: '21 15 00',
  ),
  TelecodingParam(
    key: 'bsi_bsr_trailer',
    label: 'Trailer Fusebox (BSR) Present',
    description:
        'Tells the BSI a multiplexed towbar relay box is installed: enables trailer indicator bulb-out monitoring and automatically disables rear parking sensors when a trailer is plugged in.',
    group: 'Accessories',
    currentValue: 'Absent',
    allowedValues: ['Absent', 'Present'],
    rawZoneHex: '21 19 00',
  ),
];

final telecodingSnapshotsProvider = StateProvider<List<TelecodingSnapshot>>(
  (ref) => [
    TelecodingSnapshot(
      id: 'snap_initial',
      createdAt: DateTime(2026, 12, 14, 15, 20),
      ecuId: 'BSI2004',
      note: 'Factory Baseline Backup (Zone 2100)',
      values: {
        for (final p in _initialTelecodingParams) p.key: p.currentValue,
      },
    ),
  ],
);

class TelecodingNotifier extends StateNotifier<List<TelecodingParam>> {
  final Ref _ref;

  TelecodingNotifier(this._ref) : super(_initialTelecodingParams);

  void stageValue(String key, String value) {
    state = [
      for (final p in state)
        if (p.key == key)
          p.copyWith(
            stagedValue: value == p.currentValue ? null : value,
            clearStaged: value == p.currentValue,
          )
        else
          p,
    ];
  }

  void discardChanges() {
    state = [for (final p in state) p.copyWith(clearStaged: true)];
  }

  Future<bool> writeStagedChanges() async {
    final dirty = state.where((p) => p.isDirty).toList();
    if (dirty.isEmpty) return false;

    // Mandatory pre-write snapshot backup
    final backup = TelecodingSnapshot(
      id: 'snap_${DateTime.now().millisecondsSinceEpoch}',
      createdAt: DateTime.now(),
      ecuId: 'BSI2004',
      note: 'Auto-backup before writing ${dirty.length} parameter(s)',
      values: {for (final p in state) p.key: p.currentValue},
    );
    final prevSnapshots = _ref.read(telecodingSnapshotsProvider);
    _ref.read(telecodingSnapshotsProvider.notifier).state = [
      backup,
      ...prevSnapshots,
    ];

    _ref.read(busActivityProvider.notifier).pulseTx();
    _ref.read(busLogsProvider.notifier).addFrame(
          BusLogFrame(
            timestamp: DateTime.now(),
            direction: 'TX',
            layer: 'KWP',
            channel: '0x752',
            payloadHex: '3B C0 ${dirty.first.rawZoneHex}',
            decodedNote:
                'WriteDataByLocalId (BSI2004 Telecoding · ${dirty.length} param)',
          ),
        );

    await Future<void>.delayed(const Duration(milliseconds: 240));
    if (!mounted) return false;

    _ref.read(busActivityProvider.notifier).pulseRx();
    _ref.read(busLogsProvider.notifier).addFrame(
          BusLogFrame(
            timestamp: DateTime.now(),
            direction: 'RX',
            layer: 'KWP',
            channel: '0x652',
            payloadHex: '7B C0',
            decodedNote: 'Telecoding Write OK · Backup ${backup.id} saved',
          ),
        );

    state = [
      for (final p in state)
        if (p.isDirty)
          p.copyWith(currentValue: p.stagedValue, clearStaged: true)
        else
          p,
    ];
    return true;
  }

  Future<bool> rollbackToSnapshot(TelecodingSnapshot snapshot) async {
    _ref.read(busActivityProvider.notifier).pulseTxRx();
    _ref.read(busLogsProvider.notifier).addFrame(
          BusLogFrame(
            timestamp: DateTime.now(),
            direction: 'TX',
            layer: 'KWP',
            channel: '0x752',
            payloadHex: '3B C0 52 4F 4C 4C',
            decodedNote: 'Rollback BSI2004 to ${snapshot.note}',
          ),
        );

    await Future<void>.delayed(const Duration(milliseconds: 180));
    if (!mounted) return false;

    state = [
      for (final p in state)
        p.copyWith(
          currentValue: snapshot.values[p.key] ?? p.currentValue,
          clearStaged: true,
        ),
    ];
    return true;
  }

  Future<bool> rollbackLastSnapshot() async {
    final snaps = _ref.read(telecodingSnapshotsProvider);
    if (snaps.isEmpty) return false;
    return rollbackToSnapshot(snaps.first);
  }
}

final telecodingParamsProvider =
    StateNotifierProvider<TelecodingNotifier, List<TelecodingParam>>(
  (ref) => TelecodingNotifier(ref),
);

// ---------------------------------------------------------------------------
// DPF / FAP & Eolys Command Center State
// ---------------------------------------------------------------------------

class DpfStatusNotifier extends StateNotifier<DpfStatus> {
  final Ref _ref;
  Timer? _regenTimer;

  DpfStatusNotifier(this._ref)
      : super(
          const DpfStatus(
            sootMassGrams: 24.8,
            sootLoadPercent: 62.0,
            diffPressureMbar: 38.5,
            exhaustTempC: 312.0,
            eolysRemainingMl: 640.0,
            eolysCapacityMl: 1100.0,
            avgRegenDistanceKm: 485,
            kmSinceLastRegen: 412,
            regenActive: false,
          ),
        );

  void startForcedRegen() {
    if (state.regenActive) return;
    _ref.read(busActivityProvider.notifier).pulseTxRx();
    _ref.read(busLogsProvider.notifier).addFrame(
          BusLogFrame(
            timestamp: DateTime.now(),
            direction: 'TX',
            layer: 'KWP',
            channel: '0x6A8',
            payloadHex: '31 B4 01',
            decodedNote: 'StartRoutine: Forced Stationary DPF Regeneration',
          ),
        );

    state = DpfStatus(
      sootMassGrams: state.sootMassGrams,
      sootLoadPercent: state.sootLoadPercent,
      diffPressureMbar: state.diffPressureMbar,
      exhaustTempC: 585.0,
      eolysRemainingMl: state.eolysRemainingMl,
      eolysCapacityMl: state.eolysCapacityMl,
      avgRegenDistanceKm: state.avgRegenDistanceKm,
      kmSinceLastRegen: state.kmSinceLastRegen,
      regenActive: true,
    );

    _regenTimer?.cancel();
    _regenTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final nextSoot = math.max(1.2, state.sootMassGrams - 1.4);
      final nextLoad = ((nextSoot / 40.0) * 100).clamp(3.0, 100.0);
      final nextDiff = math.max(8.0, state.diffPressureMbar - 1.8);
      final finished = nextSoot <= 1.5;

      state = DpfStatus(
        sootMassGrams: double.parse(nextSoot.toStringAsFixed(1)),
        sootLoadPercent: double.parse(nextLoad.toStringAsFixed(1)),
        diffPressureMbar: double.parse(nextDiff.toStringAsFixed(1)),
        exhaustTempC: finished ? 320.0 : 618.0,
        eolysRemainingMl: state.eolysRemainingMl,
        eolysCapacityMl: state.eolysCapacityMl,
        avgRegenDistanceKm: state.avgRegenDistanceKm,
        kmSinceLastRegen: finished ? 0 : state.kmSinceLastRegen,
        regenActive: !finished,
      );

      if (finished) {
        _regenTimer?.cancel();
      }
    });
  }

  void stopRegen() {
    _regenTimer?.cancel();
    if (!state.regenActive) return;
    _ref.read(busActivityProvider.notifier).pulseTxRx();
    _ref.read(busLogsProvider.notifier).addFrame(
          BusLogFrame(
            timestamp: DateTime.now(),
            direction: 'TX',
            layer: 'KWP',
            channel: '0x6A8',
            payloadHex: '31 B4 02',
            decodedNote: 'StopRoutine: Safe Abort DPF Regeneration',
          ),
        );

    state = DpfStatus(
      sootMassGrams: state.sootMassGrams,
      sootLoadPercent: state.sootLoadPercent,
      diffPressureMbar: state.diffPressureMbar,
      exhaustTempC: 315.0,
      eolysRemainingMl: state.eolysRemainingMl,
      eolysCapacityMl: state.eolysCapacityMl,
      avgRegenDistanceKm: state.avgRegenDistanceKm,
      kmSinceLastRegen: state.kmSinceLastRegen,
      regenActive: false,
    );
  }

  void resetEolysCounter() {
    _ref.read(busActivityProvider.notifier).pulseTxRx();
    _ref.read(busLogsProvider.notifier).addFrame(
          BusLogFrame(
            timestamp: DateTime.now(),
            direction: 'TX',
            layer: 'KWP',
            channel: '0x6B0',
            payloadHex: '31 A2 01',
            decodedNote: 'Reset Eolys Additive Reservoir Counter (ADDGO3)',
          ),
        );
    state = DpfStatus(
      sootMassGrams: state.sootMassGrams,
      sootLoadPercent: state.sootLoadPercent,
      diffPressureMbar: state.diffPressureMbar,
      exhaustTempC: state.exhaustTempC,
      eolysRemainingMl: state.eolysCapacityMl,
      eolysCapacityMl: state.eolysCapacityMl,
      avgRegenDistanceKm: state.avgRegenDistanceKm,
      kmSinceLastRegen: state.kmSinceLastRegen,
      regenActive: state.regenActive,
    );
  }

  void resetDpfReplaced() {
    _ref.read(busActivityProvider.notifier).pulseTxRx();
    _ref.read(busLogsProvider.notifier).addFrame(
          BusLogFrame(
            timestamp: DateTime.now(),
            direction: 'TX',
            layer: 'KWP',
            channel: '0x6A8',
            payloadHex: '31 B8 01',
            decodedNote: 'Reset Particle Filter Replacement Counter (EDC16C34)',
          ),
        );
    state = DpfStatus(
      sootMassGrams: 0.0,
      sootLoadPercent: 0.0,
      diffPressureMbar: 7.5,
      exhaustTempC: state.exhaustTempC,
      eolysRemainingMl: state.eolysRemainingMl,
      eolysCapacityMl: state.eolysCapacityMl,
      avgRegenDistanceKm: state.avgRegenDistanceKm,
      kmSinceLastRegen: 0,
      regenActive: false,
    );
  }

  @override
  void dispose() {
    _regenTimer?.cancel();
    super.dispose();
  }
}

final dpfStatusProvider =
    StateNotifierProvider<DpfStatusNotifier, DpfStatus>(
  (ref) => DpfStatusNotifier(ref),
);

import 'package:flutter/foundation.dart';

/// Original DiagBox car image entry loaded from `assets/vehicles/manifest.json`.
@immutable
class VehicleAsset {
  final String id;
  final String brand; // PEUGEOT, CITROEN, DS, OPEL, VAUXHALL, OTHER
  final String category; // Passenger, SUV & MPV, Vans & Commercial, Electric & Hybrid, Regional & Project
  final String modelName;
  final String projectCode;
  final String architecture;
  final String assetPath; // e.g. 'assets/vehicles/308T9.png'
  final String filename;

  const VehicleAsset({
    required this.id,
    required this.brand,
    this.category = 'Passenger',
    required this.modelName,
    required this.projectCode,
    required this.architecture,
    required this.assetPath,
    required this.filename,
  });

  factory VehicleAsset.fromJson(Map<String, dynamic> json) {
    final filename = json['filename'] as String? ?? '';
    return VehicleAsset(
      id: json['id'] as String? ?? filename,
      brand: (json['brand'] as String? ?? 'PEUGEOT').toUpperCase(),
      category: json['category'] as String? ?? 'Passenger',
      modelName: json['model_name'] as String? ?? filename,
      projectCode: json['project_code'] as String? ?? '',
      architecture: json['architecture'] as String? ?? 'CAN',
      assetPath: json['asset_path'] as String? ?? 'assets/vehicles/$filename',
      filename: filename,
    );
  }
}

/// Capabilities reported by `pp2000_hal::AdapterCapabilities`.
@immutable
class AdapterCapabilities {
  final bool supportsHsCan;
  final bool supportsLsCanPins3And8;
  final bool supportsKlinePin7;
  final bool supportsKlineMux;
  final bool supportsPsa2;
  final bool supportsDoip;
  final bool supportsStnExtensions;
  final int maxIsotpPayload;

  const AdapterCapabilities({
    this.supportsHsCan = true,
    this.supportsLsCanPins3And8 = false,
    this.supportsKlinePin7 = true,
    this.supportsKlineMux = false,
    this.supportsPsa2 = false,
    this.supportsDoip = false,
    this.supportsStnExtensions = false,
    this.maxIsotpPayload = 4095,
  });
}

enum AdapterTransport { ble, wifiTcp, usbSerial, actiaUsb, socketCan, j2534, doip, mock }

@immutable
class AdapterInfo {
  final String id;
  final String name;
  final String uri;
  final String firmwareVersion;
  final AdapterTransport transport;
  final AdapterCapabilities capabilities;
  final bool isConnected;
  final bool isCheapElmClone;
  final int? rssiDbm;

  const AdapterInfo({
    required this.id,
    required this.name,
    required this.uri,
    required this.firmwareVersion,
    required this.transport,
    required this.capabilities,
    this.isConnected = false,
    this.isCheapElmClone = false,
    this.rssiDbm,
  });
}

/// PSA DAM / OPR / RPO production date & factory decode result.
@immutable
class DamInfo {
  final int oprNumber;
  final DateTime buildDate;
  final String factoryCode;
  final String factoryName;

  const DamInfo({
    required this.oprNumber,
    required this.buildDate,
    required this.factoryCode,
    required this.factoryName,
  });
}

/// Saved vehicle in "My Garage".
@immutable
class GarageVehicle {
  final String vin;
  final String make;
  final String model;
  final String projectCode;
  final String architecture;
  final String? damCode;
  final String? imageAssetPath;
  final DateTime lastScannedAt;
  final int lastDtcCount;
  final int mileageKm;

  const GarageVehicle({
    required this.vin,
    required this.make,
    required this.model,
    required this.projectCode,
    required this.architecture,
    this.damCode,
    this.imageAssetPath,
    required this.lastScannedAt,
    this.lastDtcCount = 0,
    this.mileageKm = 0,
  });
}

enum EcuBus { hsCan, lsCan, kLine, vanViaBsi, doip }

enum EcuScanStatus { pending, scanning, present, absent, error }

@immutable
class EcuNode {
  final String id;
  final String name;
  final String family;
  final EcuBus bus;
  final String protocol;
  final int txId;
  final int rxId;
  final EcuScanStatus status;
  final String? identification;
  final List<DtcItem> dtcs;

  const EcuNode({
    required this.id,
    required this.name,
    required this.family,
    required this.bus,
    required this.protocol,
    required this.txId,
    required this.rxId,
    this.status = EcuScanStatus.pending,
    this.identification,
    this.dtcs = const [],
  });

  int get dtcCount => dtcs.length;

  EcuNode copyWith({
    String? name,
    String? protocol,
    EcuScanStatus? status,
    String? identification,
    List<DtcItem>? dtcs,
  }) {
    return EcuNode(
      id: id,
      name: name ?? this.name,
      family: family,
      bus: bus,
      protocol: protocol ?? this.protocol,
      txId: txId,
      rxId: rxId,
      status: status ?? this.status,
      identification: identification ?? this.identification,
      dtcs: dtcs ?? this.dtcs,
    );
  }
}

@immutable
class DtcItem {
  final String code;
  final String description;
  final String ecuId;
  final int statusMask;
  final bool confirmed;
  final bool pending;
  final bool active;
  final bool milOn;
  final int? mileageKm;
  final double? voltageV;
  final Map<String, String> freezeFrame;
  final bool isCascadedSymptom;
  final String? suspectedRootCauseEcu;

  const DtcItem({
    required this.code,
    required this.description,
    required this.ecuId,
    required this.statusMask,
    this.confirmed = false,
    this.pending = false,
    this.active = false,
    this.milOn = false,
    this.mileageKm,
    this.voltageV,
    this.freezeFrame = const {},
    this.isCascadedSymptom = false,
    this.suspectedRootCauseEcu,
  });
}

@immutable
class LivePid {
  final String id;
  final String ecuId;
  final String name;
  final String didHex;
  final String unit;
  final double value;
  final double minValue;
  final double maxValue;
  final double? warnHigh;
  final double? warnLow;
  final String rawHex;
  final bool pinned;

  const LivePid({
    required this.id,
    required this.ecuId,
    required this.name,
    required this.didHex,
    required this.unit,
    required this.value,
    required this.minValue,
    required this.maxValue,
    this.warnHigh,
    this.warnLow,
    required this.rawHex,
    this.pinned = false,
  });

  LivePid copyWith({double? value, String? rawHex, bool? pinned}) {
    return LivePid(
      id: id,
      ecuId: ecuId,
      name: name,
      didHex: didHex,
      unit: unit,
      value: value ?? this.value,
      minValue: minValue,
      maxValue: maxValue,
      warnHigh: warnHigh,
      warnLow: warnLow,
      rawHex: rawHex ?? this.rawHex,
      pinned: pinned ?? this.pinned,
    );
  }
}

@immutable
class LiveSample {
  final DateTime timestamp;
  final Map<String, double> values; // pidId -> physical value

  const LiveSample({required this.timestamp, required this.values});
}

@immutable
class BusLogFrame {
  final DateTime timestamp;
  final String direction; // "TX" or "RX"
  final String layer; // "CAN", "KLINE", "UDS", "KWP", "AT", "ACTIA"
  final String channel; // e.g. "0x7E0" or "STN2120"
  final String payloadHex;
  final String? decodedNote;

  const BusLogFrame({
    required this.timestamp,
    required this.direction,
    required this.layer,
    required this.channel,
    required this.payloadHex,
    this.decodedNote,
  });
}

@immutable
class TelecodingParam {
  final String key;
  final String label;
  final String description;
  final String group;
  final String currentValue;
  final String? stagedValue;
  final List<String> allowedValues;
  final String rawZoneHex;

  const TelecodingParam({
    required this.key,
    required this.label,
    this.description = '',
    required this.group,
    required this.currentValue,
    this.stagedValue,
    required this.allowedValues,
    required this.rawZoneHex,
  });

  bool get isDirty => stagedValue != null && stagedValue != currentValue;

  TelecodingParam copyWith({String? currentValue, String? stagedValue, bool clearStaged = false}) {
    return TelecodingParam(
      key: key,
      label: label,
      description: description,
      group: group,
      currentValue: currentValue ?? this.currentValue,
      stagedValue: clearStaged ? null : (stagedValue ?? this.stagedValue),
      allowedValues: allowedValues,
      rawZoneHex: rawZoneHex,
    );
  }
}

@immutable
class DpfStatus {
  final double sootMassGrams;
  final double sootLoadPercent;
  final double diffPressureMbar;
  final double exhaustTempC;
  final double eolysRemainingMl;
  final double eolysCapacityMl;
  final int avgRegenDistanceKm;
  final int kmSinceLastRegen;
  final bool regenActive;

  const DpfStatus({
    required this.sootMassGrams,
    required this.sootLoadPercent,
    required this.diffPressureMbar,
    required this.exhaustTempC,
    required this.eolysRemainingMl,
    required this.eolysCapacityMl,
    required this.avgRegenDistanceKm,
    required this.kmSinceLastRegen,
    required this.regenActive,
  });
}

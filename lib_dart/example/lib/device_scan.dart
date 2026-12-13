import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// 扫描列表中的设备。
typedef ScanDevice = ({String id, String name, int rssi});

/// 平台扫描操作。start 接收服务 UUID、广告名称与扫描时限。
typedef ScanAdapter = ({
  Stream<BluetoothAdapterState> Function() states,
  Stream<List<ScanResult>> Function() results,
  Stream<bool> Function() scanning,
  Future<void> Function(Guid, String, Duration) start,
  Future<void> Function() stop,
});

/// RELA 设备的扫描接口。
abstract interface class DeviceScan {
  /// 扫描设备，onResults 接收当前结果列表。扫描结束时返回。
  Future<void> scan(void Function(List<ScanDevice>) onResults);

  /// 请求停止当前扫描，返回停止操作结果。
  Future<void> stop();
}

/// 通过平台蓝牙适配器扫描 RELA 广播。
final class BluetoothDeviceScan implements DeviceScan {
  /// 使用 adapter 创建扫描服务，省略时使用 FlutterBluePlus。timeout 是平台扫描时限。
  BluetoothDeviceScan({
    this.timeout = const Duration(seconds: 10),
    ScanAdapter? adapter,
  }) : _adapter = adapter ?? _platformAdapter;

  static final _serviceId = Guid('6e400001-b5a3-f393-e0a9-e50e24dcca9e');
  static const _name = 'RELA';
  static final ScanAdapter _platformAdapter = (
    states: () => FlutterBluePlus.adapterState,
    results: () => FlutterBluePlus.onScanResults,
    scanning: () => FlutterBluePlus.isScanning,
    start: (service, name, timeout) => FlutterBluePlus.startScan(
      withServices: [service],
      withNames: [name],
      timeout: timeout,
      continuousUpdates: true,
    ),
    stop: FlutterBluePlus.stopScan,
  );

  /// 平台扫描时限。
  final Duration timeout;
  final ScanAdapter _adapter;
  bool _started = false;
  bool _stopRequested = false;
  bool _ended = false;

  /// 检查适配器并扫描 RELA，onResults 接收当前设备列表。扫描结束时返回。
  @override
  Future<void> scan(void Function(List<ScanDevice>) onResults) async {
    _stopRequested = false;
    _ended = false;
    StreamSubscription<List<ScanResult>>? results;
    StreamSubscription<bool>? scanning;
    try {
      final state = await _adapter
          .states()
          .timeout(const Duration(seconds: 3))
          .firstWhere((state) => state != BluetoothAdapterState.unknown);
      if (_stopRequested) return;
      switch (state) {
        case BluetoothAdapterState.on:
          break;
        case BluetoothAdapterState.unauthorized:
          throw StateError('蓝牙权限未授权，请在系统设置中允许蓝牙访问。');
        case BluetoothAdapterState.unavailable:
          throw StateError('此设备没有可用的蓝牙适配器。');
        default:
          throw StateError('蓝牙未开启，请开启蓝牙后再扫描。');
      }

      final finished = Completer<({Object error, StackTrace stack})?>();
      void completeError(Object error, StackTrace stack) {
        if (!finished.isCompleted)
          finished.complete((error: error, stack: stack));
      }

      results = _adapter.results().listen((items) {
        if (!_stopRequested) onResults(_filter(items));
      }, onError: completeError);
      await _adapter.start(_serviceId, _name, timeout);
      _started = true;
      if (_stopRequested) return;
      scanning = _adapter.scanning().listen((active) {
        if (active) return;
        _ended = true;
        if (!finished.isCompleted) finished.complete(null);
      }, onError: completeError);
      final failure = await finished.future;
      if (failure != null)
        Error.throwWithStackTrace(failure.error, failure.stack);
    } on PlatformException catch (error) {
      if (error.message?.startsWith('Permission ') ?? false) {
        throw StateError('扫描未获授权，请检查系统权限：${error.message}');
      }
      rethrow;
    } finally {
      try {
        await results?.cancel();
        await scanning?.cancel();
        if (_started && !_ended) await _adapter.stop();
      } finally {
        _started = false;
      }
    }
  }

  /// 请求停止当前扫描，在平台停止后返回。
  @override
  Future<void> stop() async {
    _stopRequested = true;
    if (_started && !_ended) await _adapter.stop();
  }

  /// 从广播 items 中返回名称或服务 UUID 匹配的设备。
  static List<ScanDevice> _filter(List<ScanResult> items) => [
    for (final item in items)
      if (item.advertisementData.advName == _name ||
          item.advertisementData.serviceUuids.contains(_serviceId))
        (
          id: item.device.remoteId.str,
          name: item.advertisementData.advName,
          rssi: item.rssi,
        ),
  ];
}

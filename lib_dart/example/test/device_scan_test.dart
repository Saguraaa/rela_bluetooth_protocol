import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rela_device_test/device_scan.dart';

final _relaService = Guid('6e400001-b5a3-f393-e0a9-e50e24dcca9e');

/// 验证扫描过滤、停止行为和平台错误。
void main() {
  test('按 UUID 或精确广播名过滤，保留标识和 RSSI，默认限时 10 秒', () async {
    final fixture = _ScanFixture();
    addTearDown(fixture.close);
    final scan = BluetoothDeviceScan(adapter: fixture.adapter);
    final devices = Completer<List<ScanDevice>>();
    final done = scan.scan(devices.complete);
    await fixture.listening.future;
    fixture.results.add([
      _advertise('A0:00:00:00:00:01', 'RELA', []),
      _advertise('A0:00:00:00:00:02', '', [_relaService]),
      _advertise('A0:00:00:00:00:03', 'RELA demo', []),
    ]);
    expect(await devices.future, [
      (id: 'A0:00:00:00:00:01', name: 'RELA', rssi: -40),
      (id: 'A0:00:00:00:00:02', name: '', rssi: -40),
    ]);
    expect(fixture.filters, [
      _relaService,
      'RELA',
      const Duration(seconds: 10),
    ]);
    fixture.active.add(false);
    await done;
    expect(fixture.stopCount, 0);
  });

  test('扫描可手动停止，停止后不会继续发布结果', () async {
    final fixture = _ScanFixture();
    addTearDown(fixture.close);
    final scan = BluetoothDeviceScan(adapter: fixture.adapter);
    final done = scan.scan((_) => fail('未预期的广播'));
    await fixture.listening.future;
    await scan.stop();
    fixture.results.add([_advertise('A0:00:00:00:00:01', 'RELA', [])]);
    await done;
    expect(fixture.stopCount, 1);
    expect(fixture.results.hasListener, isFalse);
  });

  test('还在等待适配器状态时可以取消扫描', () async {
    final state = StreamController<BluetoothAdapterState>();
    addTearDown(state.close);
    final fixture = _ScanFixture(states: state.stream);
    addTearDown(fixture.close);
    final scan = BluetoothDeviceScan(adapter: fixture.adapter);
    final done = scan.scan((_) => fail('未预期的广播'));
    await scan.stop();
    state.add(BluetoothAdapterState.unknown);
    state.add(BluetoothAdapterState.on);
    await done;
    expect(fixture.filters, isEmpty);
  });

  for (final (state, message) in [
    (BluetoothAdapterState.off, '蓝牙未开启'),
    (BluetoothAdapterState.unavailable, '没有可用的蓝牙适配器'),
    (BluetoothAdapterState.unauthorized, '蓝牙权限未授权'),
  ]) {
    test('${state.name} 显示明确提示，不启动扫描', () async {
      final fixture = _ScanFixture(states: Stream.value(state));
      addTearDown(fixture.close);
      final scan = BluetoothDeviceScan(adapter: fixture.adapter);
      await expectLater(scan.scan((_) {}), _throwsStateErrorText(message));
      expect(fixture.filters, isEmpty);
    });
  }

  test('权限拒绝保留平台原文并补充提示，其他平台异常原样抛出', () async {
    final fixture = _ScanFixture();
    addTearDown(fixture.close);
    final scan = BluetoothDeviceScan(adapter: fixture.adapter);
    fixture.startError = PlatformException(
      code: 'startScan',
      message: 'Permission BLUETOOTH_SCAN required',
    );
    await expectLater(scan.scan((_) {}), _throwsStateErrorText('扫描未获授权'));
    fixture.startError = PlatformException(code: 'startScan');
    await expectLater(scan.scan((_) {}), throwsA(same(fixture.startError)));
  });

  test('扫描异步失败保留原异常并结束平台扫描', () async {
    final fixture = _ScanFixture();
    addTearDown(fixture.close);
    final scan = BluetoothDeviceScan(adapter: fixture.adapter);
    final error = StateError('扫描失败');
    final done = expectLater(scan.scan((_) {}), throwsA(same(error)));
    await fixture.listening.future;
    fixture.results.addError(error);
    await done;
    expect(fixture.stopCount, 1);
  });
}

/// 返回检查 StateError 消息包含 text 的异常匹配器。
Matcher _throwsStateErrorText(String text) => throwsA(
  isA<StateError>().having((e) => e.message, 'message', contains(text)),
);

/// 生成 id、name 与 services 对应的模拟广播。
ScanResult _advertise(String id, String name, List<Guid> services) =>
    ScanResult(
      device: BluetoothDevice.fromId(id),
      advertisementData: AdvertisementData(
        advName: name,
        txPowerLevel: null,
        appearance: null,
        connectable: true,
        manufacturerData: {},
        serviceData: {},
        serviceUuids: services,
      ),
      rssi: -40,
      timeStamp: DateTime(2026, 12, 11),
    );

/// 控制平台扫描的流和返回值。
final class _ScanFixture {
  /// 使用 states 提供平台状态，省略时模拟蓝牙已打开。
  _ScanFixture({Stream<BluetoothAdapterState>? states}) : _states = states;

  final Stream<BluetoothAdapterState>? _states;
  final results = StreamController<List<ScanResult>>.broadcast();
  final active = StreamController<bool>();
  final listening = Completer<void>();
  final filters = <Object>[];
  Object? startError;
  int stopCount = 0;

  /// 返回扫描服务需要的平台操作。
  ScanAdapter get adapter => (
    states: () => _states ?? Stream.value(BluetoothAdapterState.on),
    results: () => results.stream,
    scanning: () {
      listening.complete();
      return active.stream;
    },
    start: (service, name, timeout) async {
      if (startError case final error?) throw error;
      filters.addAll([service, name, timeout]);
    },
    stop: () async {
      stopCount++;
      if (active.hasListener) active.add(false);
    },
  );

  /// 释放模拟平台的流。
  Future<void> close() async {
    await results.close();
    unawaited(active.close());
  }
}

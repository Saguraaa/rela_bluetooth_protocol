import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show AsyncSnapshot, ConnectionState;
import 'package:flutter_test/flutter_test.dart';
import 'package:rela_bluetooth_protocol/flutter_ble_transport.dart';
import 'package:rela_bluetooth_protocol/rela_bluetooth_protocol.dart';

/// 使用 GATT 替身验证 Flutter 适配，不调用系统蓝牙。
void main() {
  test('适配器选择 RELA 特征，订阅前登记回调，写入等待响应', () async {
    final rx = _Characteristic(
      '6e400002-b5a3-f393-e0a9-e50e24dcca9e',
      const CharacteristicProperties(write: true),
    );
    final tx = _Characteristic(
      '6e400003-b5a3-f393-e0a9-e50e24dcca9e',
      const CharacteristicProperties(notify: true),
    );
    final device = _Device([
      _Service('180f', []),
      _Service('6e400001-b5a3-f393-e0a9-e50e24dcca9e', [tx, rx]),
    ]);
    addTearDown(rx.values.close);
    addTearDown(tx.values.close);
    addTearDown(device.states.close);
    final transport = FlutterBleTransport(device, license: License.nonprofit);
    final received = <Uint8List>[];
    expect(transport.isConnected, isFalse);
    await expectLater(
      transport.write(Uint8List(1)),
      throwsA(isA<BleException>()),
    );
    var disconnects = 0;
    await transport.connect(
      onNotify: received.add,
      onDisconnect: () => disconnects++,
    );
    await pumpEventQueue();
    expect(disconnects, 0);
    expect(transport.mtuSize, 247);
    expect(device.selectedLicense, License.nonprofit);
    expect(received, [
      [0x22],
    ]);
    final frame = Uint8List.fromList([1, 2, 3]);
    await transport.write(frame);
    expect(rx.lastWrite?.$1, [1, 2, 3]);
    expect(
      (rx.lastWrite?.$2, rx.lastWrite?.$3, rx.lastWrite?.$4),
      (false, false, 8),
    );
    rx.writeError = FlutterBluePlusException(
      ErrorPlatform.fbp,
      'writeCharacteristic',
      FbpErrorCode.timeout.index,
      'timeout',
    );
    await expectLater(transport.write(frame), throwsA(isA<TimeoutException>()));
    rx.writeError = FlutterBluePlusException(
      ErrorPlatform.fbp,
      'writeCharacteristic',
      FbpErrorCode.characteristicNotFound.index,
      'not found',
    );
    await expectLater(transport.write(frame), throwsA(same(rx.writeError)));
    await transport.disconnect();
    expect(transport.isConnected, isFalse);
    expect(tx.values.hasListener, isFalse);
    expect(device.states.hasListener, isFalse);
    expect(disconnects, 0);

    await transport.connect(
      onNotify: received.add,
      onDisconnect: () => disconnects++,
    );
    await pumpEventQueue();
    device.loseLink();
    device.loseLink();
    await pumpEventQueue();
    expect(disconnects, 1);
    expect(tx.values.hasListener, isFalse);
    expect(device.states.hasListener, isFalse);
    await expectLater(transport.write(frame), throwsA(isA<BleException>()));

    // 写入可能先报告掉线，系统连接状态事件随后才到达。
    await transport.connect(
      onNotify: received.add,
      onDisconnect: () => disconnects++,
    );
    rx.writeError = FlutterBluePlusException(
      ErrorPlatform.fbp,
      'writeCharacteristic',
      FbpErrorCode.deviceIsDisconnected.index,
      'disconnected',
    );
    await expectLater(
      transport.write(frame),
      throwsA(isA<BleDisconnectedException>()),
    );
    expect(disconnects, 2);
    device.loseLink();
    await pumpEventQueue();
    expect(disconnects, 2);
  });

  test('缺少可通知 TX 或订阅失败时拒绝连接', () async {
    final rx = _Characteristic(
      '6e400002-b5a3-f393-e0a9-e50e24dcca9e',
      const CharacteristicProperties(write: true),
    );
    final tx = _Characteristic(
      '6e400003-b5a3-f393-e0a9-e50e24dcca9e',
      const CharacteristicProperties(notify: true),
    )..subscribed = false;
    addTearDown(rx.values.close);
    addTearDown(tx.values.close);
    for (final items in [
      [rx],
      [rx, tx],
    ]) {
      final device = _Device([
        _Service('6e400001-b5a3-f393-e0a9-e50e24dcca9e', items),
      ])..isConnected = true;
      addTearDown(device.states.close);
      final transport = FlutterBleTransport(device, license: License.nonprofit);
      final service = BleService(transport);
      await expectLater(service.connect(), throwsA(isA<BleException>()));
      final snapshot = AsyncSnapshot.withData(
        ConnectionState.done,
        await service.connectionState.first,
      );
      expect(snapshot.data, BleConnectionState.failed);
      expect(device.selectedLicense, isNull);
      expect(device.isConnected, isFalse);
      expect(tx.values.hasListener, isFalse);
    }
  });
}

/// 模拟已选中蓝牙设备。
final class _Device implements BluetoothDevice {
  /// 使用 services 初始化 GATT 服务列表。
  _Device(this._services);

  /// 模拟发现的服务。
  final List<BluetoothService> _services;

  /// 调用方传给 connect 的许可证类型。
  License? selectedLicense;

  /// 模拟设备连接状态。
  @override
  bool isConnected = false;

  /// 模拟设备连接状态事件。
  final states = StreamController<BluetoothConnectionState>.broadcast(
    sync: true,
  );

  /// 返回初始连接状态和后续状态事件。
  @override
  Stream<BluetoothConnectionState> get connectionState =>
      Stream.multi((listener) {
        listener.add(
          isConnected
              ? BluetoothConnectionState.connected
              : BluetoothConnectionState.disconnected,
        );
        final subscription = states.stream.listen(listener.add);
        listener.onCancel = subscription.cancel;
      });

  /// 模拟设备意外断开并推送断开状态。
  void loseLink() {
    isConnected = false;
    states.add(BluetoothConnectionState.disconnected);
  }

  /// 模拟协商后的 ATT MTU。
  @override
  int get mtuNow => 247;

  /// 保存 license 并模拟连接。timeout、mtu、autoConnect 为平台连接参数。
  @override
  Future<void> connect({
    required License license,
    Duration timeout = const Duration(seconds: 35),
    int? mtu = 512,
    bool autoConnect = false,
  }) async {
    selectedLicense = license;
    isConnected = true;
    states.add(BluetoothConnectionState.connected);
  }

  /// 返回模拟服务。subscribeToServicesChanged 和 timeout 为平台发现参数。
  @override
  Future<List<BluetoothService>> discoverServices({
    bool subscribeToServicesChanged = true,
    int timeout = 15,
  }) async => _services;

  /// 模拟断开。timeout、queue 和 androidDelay 为平台断开参数。
  @override
  Future<void> disconnect({
    int timeout = 35,
    bool queue = true,
    int androidDelay = 2000,
  }) async {
    loseLink();
  }

  /// 报告未模拟的 invocation 调用。
  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// 模拟 GATT 服务。
final class _Service implements BluetoothService {
  /// 用 id 构造服务标识，并保存 characteristics 特征。
  _Service(String id, this.characteristics) : uuid = Guid(id);

  /// 模拟服务标识。
  @override
  final Guid uuid;

  /// 模拟服务下的特征。
  @override
  final List<BluetoothCharacteristic> characteristics;

  /// 报告未模拟的 invocation 调用。
  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// 模拟可通知或可写的 GATT 特征。
final class _Characteristic implements BluetoothCharacteristic {
  /// 用 id 构造特征标识，并保存 properties 特征属性。
  _Characteristic(String id, this.properties) : uuid = Guid(id);

  /// 模拟特征标识。
  @override
  final Guid uuid;

  /// 模拟可写或可通知属性。
  @override
  final CharacteristicProperties properties;

  /// 模拟 TX 通知来源。
  final values = StreamController<List<int>>.broadcast(sync: true);

  /// 是否允许订阅。
  bool subscribed = true;

  /// 最近写入的字节、响应设置、长写设置和超时。
  (List<int>, bool, bool, int)? lastWrite;

  /// 模拟写入时抛出的异常。
  FlutterBluePlusException? writeError;

  /// 返回模拟 TX 通知流。
  @override
  Stream<List<int>> get onValueReceived => values.stream;

  /// 根据 notify 开关通知并返回订阅结果。timeout 和 forceIndications 为平台订阅参数。
  @override
  Future<bool> setNotifyValue(
    bool notify, {
    int timeout = 15,
    bool forceIndications = false,
  }) async {
    if (notify && subscribed) values.add([0x22]);
    return subscribed;
  }

  /// 记录 value、withoutResponse、allowLongWrite 和 timeout。返回写入结果。
  @override
  Future<void> write(
    List<int> value, {
    bool withoutResponse = false,
    bool allowLongWrite = false,
    int timeout = 15,
  }) async {
    final error = writeError;
    if (error != null) throw error;
    lastWrite = (value.toList(), withoutResponse, allowLongWrite, timeout);
  }

  /// 报告未模拟的 invocation 调用。
  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

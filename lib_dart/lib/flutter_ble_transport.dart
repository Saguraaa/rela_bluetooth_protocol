import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart' as blue;

import 'ble_transport.dart';
import 'models/ble_models.dart';

export 'package:flutter_blue_plus/flutter_blue_plus.dart'
    show
        BluetoothCharacteristic,
        BluetoothConnectionState,
        BluetoothDevice,
        BluetoothService,
        CharacteristicProperties,
        ErrorPlatform,
        FbpErrorCode,
        FlutterBluePlusException,
        Guid,
        License;

/// 使用 FlutterBluePlus 连接已选中的 RELA 设备。
final class FlutterBleTransport implements BleTransport {
  /// 为已选中的 device 创建设备传输。license 为调用方实际持有的许可类型。
  FlutterBleTransport(this._device, {required blue.License license})
    : _license = license;

  static const _serviceUuid = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
  static const _rxUuid = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
  static const _txUuid = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';
  static const _gattWriteTimeoutMs = 8000;

  final blue.BluetoothDevice _device;
  final blue.License _license;
  _Link? _link;

  /// 返回设备当前协商的 ATT MTU。
  @override
  int get mtuSize => _device.mtuNow;

  /// 返回设备底层链路是否已连接。
  @override
  bool get isConnected => _device.isConnected;

  /// 连接后发现 RELA 服务并订阅 TX，返回初始化结果。
  /// onNotify 接收通知字节，onDisconnect 在意外掉线时调用。
  @override
  Future<void> connect({
    required void Function(Uint8List data) onNotify,
    required void Function() onDisconnect,
  }) async {
    if (_link != null) throw const BleException('已有 BLE 链路');
    if (!isConnected) await _device.connect(license: _license);
    final link = _Link(onDisconnect);
    _link = link;
    link.states = _device.connectionState.listen((state) {
      if (state == blue.BluetoothConnectionState.disconnected) _linkLost(link);
    });
    _checkLink(link);
    final services = await _device.discoverServices();
    _checkLink(link);
    for (final service in services) {
      if (service.uuid != blue.Guid(_serviceUuid)) continue;
      final rx = service.characteristics
          .where((item) => item.uuid == blue.Guid(_rxUuid))
          .firstOrNull;
      final tx = service.characteristics
          .where((item) => item.uuid == blue.Guid(_txUuid))
          .firstOrNull;
      if (rx == null ||
          !rx.properties.write ||
          tx == null ||
          !tx.properties.notify) {
        break;
      }
      link.notifications = tx.onValueReceived.listen((bytes) {
        if (identical(link, _link)) onNotify(Uint8List.fromList(bytes));
      });
      final subscribed = await tx.setNotifyValue(true);
      _checkLink(link);
      if (!subscribed) break;
      link.rx = rx;
      return;
    }
    throw const BleException('RELA 服务缺少可写 RX 或可订阅 TX 特征');
  }

  /// 主动停止监听并断开设备，返回断开结果。
  @override
  Future<void> disconnect() async {
    final link = _link;
    _link = null;
    try {
      await link?.close();
    } finally {
      await _device.disconnect();
    }
  }

  /// 检查 link 在初始化期间是否仍有效。掉线时抛 BleDisconnectedException。
  void _checkLink(_Link link) {
    if (!isConnected) _linkLost(link);
    if (!identical(link, _link)) throw const BleDisconnectedException();
  }

  /// 清理意外断开的 link，通知调用方一次。
  void _linkLost(_Link link) {
    if (!identical(link, _link)) return;
    _link = null;
    link.close().ignore();
    link.onDisconnect();
  }

  /// 将完整 frame 写入 RX，等待 GATT 响应。超过 8 秒时抛 TimeoutException。
  @override
  Future<void> write(Uint8List frame) async {
    final link = _link;
    final rx = link?.rx;
    if (link == null || rx == null) {
      throw const BleException('RELA RX 未就绪');
    }
    _checkLink(link);
    try {
      await rx.write(frame, timeout: _gattWriteTimeoutMs ~/ 1000);
      _checkLink(link);
    } on blue.FlutterBluePlusException catch (error) {
      if (error.platform == blue.ErrorPlatform.fbp &&
          error.code == blue.FbpErrorCode.deviceIsDisconnected.index) {
        _linkLost(link);
        throw const BleDisconnectedException();
      }
      _checkLink(link);
      if (error.platform == blue.ErrorPlatform.fbp &&
          error.code == blue.FbpErrorCode.timeout.index) {
        throw TimeoutException(
          'GATT 写入超时',
          const Duration(milliseconds: _gattWriteTimeoutMs),
        );
      }
      rethrow;
    }
  }
}

/// 单次 BLE 链路的特征和监听状态。
final class _Link {
  /// 保存 onDisconnect 意外掉线回调。
  _Link(this.onDisconnect);

  /// 意外掉线时通知调用方。
  final void Function() onDisconnect;

  /// 当前链路的写入特征。
  blue.BluetoothCharacteristic? rx;

  /// 当前链路的连接状态监听。
  StreamSubscription<blue.BluetoothConnectionState>? states;

  /// 当前链路的 TX 通知监听。
  StreamSubscription<List<int>>? notifications;

  /// 清除写入特征并取消监听，返回清理结果。
  Future<void> close() async {
    rx = null;
    await Future.wait([?states?.cancel(), ?notifications?.cancel()]);
  }
}

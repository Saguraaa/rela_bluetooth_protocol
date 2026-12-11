import 'dart:typed_data';

/// BLE 连接、订阅和写入的传输接口。
abstract interface class BleTransport {
  /// 当前协商的 ATT MTU。
  int get mtuSize;

  /// 当前底层链路是否已连接。
  bool get isConnected;

  /// 连接设备并订阅通知，返回初始化结果。
  /// onNotify 接收 TX 通知字节，onDisconnect 接收意外掉线通知。
  /// 调用 disconnect 主动断开时不触发 onDisconnect。
  Future<void> connect({
    required void Function(Uint8List data) onNotify,
    required void Function() onDisconnect,
  });

  /// 断开链路并停止接收通知，返回操作结果。
  Future<void> disconnect();

  /// 以有响应方式写入一条完整 frame，返回写入结果，超时抛 TimeoutException。
  Future<void> write(Uint8List frame);
}

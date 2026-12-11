# RELA 蓝牙协议 Dart 包

Phase 1 为已选中的 RELA 设备提供连接握手、状态查询、轴使能、停机请求、单文件上传、任务控制与回执分流。使用 `BleTransport` 可在测试中注入模拟设备。真实设备适配由 `FlutterBleTransport` 提供，固定使用 `flutter_blue_plus` 2.3.16。调用方选择与实际授权相符的 `License`。

## 公共 API

| 接口 | 用途 |
| --- | --- |
| `BleService.connect()` / `disconnect()` | 连接后等待 `OK BLE ACTIVE`，主动断开或意外掉线时清除接收缓冲。 |
| `connectionState` / `events` | 订阅 `BleConnectionState` 和原始回执。`ReplyEvent` 带请求序号，`NotificationEvent` 表示设备主动通知。 |
| `queryStatus()` | 按到达顺序返回同序号的状态原文，收到 `V=` 帧后结束。 |
| `enableAxes()` / `stop()` | 使能 XYZ 轴或请求全部停机；停机回执仅表示请求已受理。 |
| `uploadFile(data, onProgress, isCancelled)` | 上传 1 至 262144 字节。进度取设备已确认的字节数，收到 `READY` 后返回 `true`。 |
| `startTask()` / `cancelTask()` | 分别请求启动已保存的任务与中止上传或运行。`cancelTask()` 收到 `OK` 表示设备已接收中止请求。 |
| `BleProtocol` / `NotificationBuffer` | 编码请求及计算 CRC-32，将分段通知解码为 TX 帧。纯 Dart 调用方可直接导入对应文件。 |

取消上传分两步：先让 `isCancelled` 在帧间返回 `true`，等 `uploadFile()` 返回 `false`。若已经开始向设备上传，再调用 `cancelTask()` 结束设备端会话，以免下次上传收到 `BUSY`。上传尚未返回时，`cancelTask()` 会拒绝请求。

超时通过 `TimeoutException` 报告，请求不会自动重发。设备 `ERROR` 帧或接收解析错误通过 `BleException` 报告。意外掉线会使在途请求立即抛出 `BleDisconnectedException`，连接状态变为 `BleConnectionState.disconnected`，调用方可以重新连接。蓝牙掉线不代表机械已停止。

## 最小用法

将已选中的 `device` 与实际持有的 `license` 传入以下函数。示例读取完整状态回复后释放连接。

```dart
import 'package:rela_bluetooth_protocol/flutter_ble_transport.dart'
    show BluetoothDevice, License;
import 'package:rela_bluetooth_protocol/rela_bluetooth_protocol.dart';

/// 查询 device 的完整状态。license 为调用方实际持有的许可类型。
Future<List<String>> readStatus(BluetoothDevice device, License license) async {
  final service = BleService(FlutterBleTransport(device, license: license));
  await service.connect();
  try {
    return await service.queryStatus();
  } finally {
    await service.disconnect();
  }
}
```

如需同时接收主动通知，可提前监听 `service.events`。该流也会转发查询及其他回执的原始文本。

## 本地验证

在 `lib_dart/` 中运行。两组测试均使用模拟设备。

```powershell
flutter pub get
dart test
dart analyze lib test
dart format --output=none --set-exit-if-changed lib test
flutter test --no-pub --branch-coverage test/ble_protocol_test.dart test/ble_service_test.dart test/flutter_ble_transport_checks.dart
```

`dart test` 自动发现纯 Dart 的协议和 Service 测试。`test/flutter_ble_transport_checks.dart` 须用 `flutter test` 运行：该文件依赖 `flutter_test` 和 Flutter 引擎提供的 `dart:ui`，普通 Dart VM 无法加载，因此文件名保留 `_checks.dart`。上面的 Flutter 命令显式运行全部测试，并写入 `coverage/lcov.info`。验收结果见 [Phase 1 验收记录](acceptance.md)。

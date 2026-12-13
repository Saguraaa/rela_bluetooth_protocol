import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter_blue_plus/flutter_blue_plus.dart' show License;
import 'package:rela_bluetooth_protocol/rela_bluetooth_protocol.dart';
import 'package:rela_device_test/device_scan.dart';
import 'package:rela_device_test/device_test_view_model.dart';

/// 用于测试界面及状态的模拟会话。
final class TestSession {
  /// 使用 logLimit 和 now 配置测试日志，创建可控制的模拟会话。
  TestSession({int logLimit = 2000, DateTime Function()? now}) {
    viewModel = DeviceTestViewModel(
      scan: scan,
      createConnection: (_, _) {
        connectionCount++;
        return (
          service: BleService(transport),
          readMtu: () => transport.mtuSize,
          mtuChanges: mtuChanges.stream,
        );
      },
      pickFile: () async => file,
      logLimit: logLimit,
      now: now,
    );
  }

  /// 模拟扫描到的设备。
  static const device = (id: 'rela-1', name: 'RELA', rssi: -42);

  /// 可控制的扫描服务。
  final scan = TestScan();

  /// 可控制的 BLE 传输。
  final transport = TestTransport();

  /// 模拟 MTU 变化的控制器。
  final mtuChanges = StreamController<int>.broadcast();

  /// 当前测试操作的 ViewModel。
  late final DeviceTestViewModel viewModel;

  /// 建立会话的尝试次数。
  int connectionCount = 0;

  /// 文件选择器的模拟返回值。
  XFile? file;

  /// 选择测试设备和许可，返回连接完成结果。
  Future<void> connect() {
    viewModel.selectDevice(device);
    viewModel.selectLicense(License.nonprofit);
    return viewModel.connect();
  }

  /// 选择由 length 指定字节数的测试文件，返回文件读取结果。
  Future<void> chooseFile(int length) {
    file = XFile.fromData(Uint8List(length), path: 'sample.gcode');
    return viewModel.chooseFile();
  }

  /// 释放测试状态和控制器。
  Future<void> close() async {
    viewModel.dispose();
    await mtuChanges.close();
  }
}

/// 可手动完成的扫描服务。
final class TestScan implements DeviceScan {
  /// 扫描期间抛出的可选异常。
  Object? error;
  Completer<void>? _scan;

  /// 使用 onResults 立即回传模拟设备，等待停止或抛出模拟异常。
  @override
  Future<void> scan(void Function(List<ScanDevice>) onResults) async {
    if (error case final error?) throw error;
    final scan = Completer<void>();
    _scan = scan;
    onResults([TestSession.device]);
    await scan.future;
    _scan = null;
  }

  /// 结束当前模拟扫描，返回停止结果。
  @override
  Future<void> stop() async => _scan?.complete();
}

/// 模拟 BLE 设备端的写入与通知。
final class TestTransport implements BleTransport {
  static const _protocol = BleProtocol();

  /// 是否已经连接模拟链路。
  @override
  bool isConnected = false;

  /// 模拟当前 ATT MTU。
  @override
  int mtuSize = 64;

  /// 建立连接时抛出的可选异常。
  Object? connectError;

  /// 覆盖默认设备应答的函数，返回是否已处理 frame。
  bool Function(({FrameType type, int sequence, Uint8List payload}))? onWrite;

  /// 记录已发出的帧类型。
  final writes = <FrameType>[];

  /// 记录 LINE 请求原文。
  final lines = <String>[];
  void Function(Uint8List)? _notify;
  void Function()? _disconnected;

  /// 登记 onNotify 和 onDisconnect，连接后发出就绪通知。
  @override
  Future<void> connect({
    required void Function(Uint8List) onNotify,
    required void Function() onDisconnect,
  }) async {
    if (connectError case final error?) throw error;
    _notify = onNotify;
    _disconnected = onDisconnect;
    isConnected = true;
    send(FrameType.event, 0, 'OK BLE ACTIVE\r\n');
  }

  /// 主动关闭模拟连接。
  @override
  Future<void> disconnect() async {
    isConnected = false;
    _notify = null;
    _disconnected = null;
  }

  /// 意外关闭模拟连接并通知服务。
  void drop() {
    final onDisconnect = _disconnected;
    unawaited(disconnect());
    onDisconnect?.call();
  }

  /// 向上位机发出 type、sequence 和 text 指定的响应帧。
  void send(FrameType type, int sequence, String text) {
    final payload = ascii.encode(text);
    final bodySize = 7 + payload.length;
    final frame = Uint8List(bodySize + 4)..setAll(7, payload);
    ByteData.sublistView(frame)
      ..setUint8(0, type.value)
      ..setUint32(1, sequence, Endian.little)
      ..setUint16(5, payload.length, Endian.little)
      ..setUint32(
        bodySize,
        _protocol.calculateCrc32(Uint8List.sublistView(frame, 0, bodySize)),
        Endian.little,
      );
    _notify?.call(frame);
  }

  /// 解析 frame 并回传模拟应答，返回写入结果。
  @override
  Future<void> write(Uint8List frame) async {
    final fields = ByteData.sublistView(frame);
    final type = FrameType.fromValue(fields.getUint8(0))!;
    final sequence = fields.getUint32(1, Endian.little);
    final payload = Uint8List.sublistView(
      frame,
      7,
      7 + fields.getUint16(5, Endian.little),
    );
    writes.add(type);
    if (type == FrameType.line) lines.add(ascii.decode(payload));
    if (onWrite?.call((type: type, sequence: sequence, payload: payload)) ??
        false)
      return;
    switch (type) {
      case FrameType.line:
        final command = lines.last.trim();
        if (command == 'EN1') {
          send(FrameType.event, sequence, 'OK EN1');
        } else if (command == 'STOP') {
          send(FrameType.event, sequence, 'STOP ALL requested');
        } else {
          send(FrameType.event, sequence, 'GCODE=IDLE\r\n');
          send(FrameType.event, sequence, 'V=0\r');
        }
      case FrameType.begin || FrameType.cancel:
        send(FrameType.ack, sequence, 'OK');
      case FrameType.data:
        final offset = ByteData.sublistView(payload)
            .getUint32(0, Endian.little);
        send(FrameType.ack, sequence, 'OFFSET=${offset + payload.length - 4}');
      case FrameType.end:
        send(FrameType.ack, sequence, 'READY');
      case FrameType.start:
        send(FrameType.ack, sequence, 'STARTED');
      default:
        throw StateError('无模拟应答：$type');
    }
  }
}

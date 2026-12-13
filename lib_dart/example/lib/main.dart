import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart' show BluetoothDevice;
import 'package:rela_bluetooth_protocol/rela_bluetooth_protocol.dart';

import 'device_scan.dart';
import 'device_test_view_model.dart';
import 'ui/device_test_page.dart';

/// 启动联调示例并注入平台扫描、连接与选文件操作。
void main() {
  final viewModel = DeviceTestViewModel(
    scan: BluetoothDeviceScan(),
    createConnection: (found, license) {
      final device = BluetoothDevice.fromId(found.id);
      final transport = FlutterBleTransport(device, license: license);
      return (
        service: BleService(transport),
        readMtu: () => transport.mtuSize,
        mtuChanges: device.mtu,
      );
    },
    pickFile: openFile,
  );
  runApp(_DeviceTestApp(viewModel));
}

/// 联调示例的应用容器。
final class _DeviceTestApp extends StatefulWidget {
  const _DeviceTestApp(this.viewModel);

  final DeviceTestViewModel viewModel;

  @override
  State<_DeviceTestApp> createState() => _DeviceTestAppState();
}

/// 持有并释放示例的 ViewModel。
final class _DeviceTestAppState extends State<_DeviceTestApp> {
  @override
  void dispose() {
    widget.viewModel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'RELA 蓝牙联调',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(colorSchemeSeed: Colors.teal),
    home: DeviceTestPage(viewModel: widget.viewModel),
  );
}

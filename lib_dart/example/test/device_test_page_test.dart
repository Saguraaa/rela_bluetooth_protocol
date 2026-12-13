import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rela_bluetooth_protocol/rela_bluetooth_protocol.dart';
import 'package:rela_device_test/main.dart' as app;
import 'package:rela_device_test/ui/device_test_page.dart';

import 'support/test_session.dart';

/// 验证窄屏确认流程及宽屏日志的剪贴板操作。
void main() {
  testWidgets('示例启动时不默认选择许可或连接设备', (tester) async {
    app.main();
    await tester.pumpAndSettle();
    expect(find.text('RELA 蓝牙联调'), findsOneWidget);
    expect(find.text('选择实际持有的蓝牙插件许可'), findsOneWidget);
    expect(find.text('状态：disconnected'), findsOneWidget);
    final connect = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, '连接'),
    );
    expect(connect.onPressed, isNull);
  });
  testWidgets('E3 窄屏中上电和启动须确认，返回不发帧', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final session = TestSession();
    addTearDown(session.close);
    await tester.runAsync(session.connect);
    await tester.pumpWidget(
      MaterialApp(home: DeviceTestPage(viewModel: session.viewModel)),
    );

    await _checkConfirmation(tester, '使能轴', '电机将上电，请确认工作区已清空。', session);
    expect(session.transport.lines, ['EN1']);
    await _checkConfirmation(tester, '启动任务', '机器将开始运动，请确认工作区已清空。', session);
    expect(session.transport.writes, [FrameType.line, FrameType.start]);
    expect(find.text('立即停机').hitTestable(), findsOneWidget);
    await tester.tap(find.text('立即停机'));
    await tester.pumpAndSettle();
    expect(session.transport.lines, ['EN1', 'STOP']);

    final start = find.widgetWithText(OutlinedButton, '启动任务');
    await tester.ensureVisible(start);
    await tester.tap(start);
    await tester.pumpAndSettle();
    final dialogStop = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('立即停机'),
    );
    await tester.tap(dialogStop);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(session.transport.writes, [
      FrameType.line,
      FrameType.start,
      FrameType.line,
      FrameType.line,
    ]);
    expect(session.transport.lines, ['EN1', 'STOP', 'STOP']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('E8 宽屏复制全部日志到剪贴板并可清空', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 650);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final session = TestSession();
    addTearDown(session.close);
    await tester.runAsync(session.connect);
    await tester.runAsync(session.viewModel.cancelTask);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    MethodCall? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      MaterialApp(home: DeviceTestPage(viewModel: session.viewModel)),
    );
    await tester.tap(find.text('复制日志'));
    await tester.pumpAndSettle();
    expect(copied?.arguments, {'text': session.viewModel.copyLogText()});
    expect(find.text('已复制日志'), findsOneWidget);
    await tester.tap(find.text('清空日志'));
    await tester.pumpAndSettle();
    expect(session.viewModel.logs, isEmpty);
    expect(find.text('尚无日志。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// 使用 tester 验证 label 打开的 warning 弹窗对 session 的发帧约束。
Future<void> _checkConfirmation(
  WidgetTester tester,
  String label,
  String warning,
  TestSession session,
) async {
  final button = find.widgetWithText(OutlinedButton, label);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  final before = session.transport.writes.length;
  await tester.tap(button);
  await tester.pumpAndSettle();
  expect(find.text(warning), findsOneWidget);
  expect(session.transport.writes, hasLength(before));
  await tester.tap(find.text('返回'));
  await tester.pumpAndSettle();
  expect(session.transport.writes, hasLength(before));
  await tester.tap(button);
  await tester.pumpAndSettle();
  await tester.tap(find.text('确认'));
  await tester.pumpAndSettle();
  expect(session.transport.writes, hasLength(before + 1));
}

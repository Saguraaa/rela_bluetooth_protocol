import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rela_bluetooth_protocol/rela_bluetooth_protocol.dart';
import 'package:rela_device_test/log_entry.dart';

import 'support/test_session.dart';

/// 验证模拟设备下的联调状态、命令、上传及日志。
void main() {
  late TestSession session;
  setUp(() => session = TestSession());
  tearDown(() => session.close());

  test('E1 连接成功、MTU 更新与主动断开', () async {
    final vm = session.viewModel;
    await session.connect();
    expect(vm.state, BleConnectionState.connected);
    expect(vm.connectDuration, isNotNull);
    expect(vm.mtu, 64);
    session.transport.mtuSize = 247;
    session.mtuChanges.add(247);
    expect(vm.mtu, 247);
    await vm.disconnect();
    expect(vm.state, BleConnectionState.disconnected);
    expect(vm.mtu, isNull);
    expect(vm.copyLogText(), isNot(contains('意外掉线')));
  });

  test('E1 连接失败和超时显示异常类型', () async {
    final vm = session.viewModel;
    session.transport.connectError = const BleException('初始化失败');
    await session.connect();
    expect(vm.state, BleConnectionState.failed);
    expect(vm.error, 'BleException: 初始化失败');
    session.transport.connectError = TimeoutException('握手未完成');
    await vm.connect();
    expect(vm.error, 'TimeoutException: 握手未完成');
    expect(vm.canConnect, isTrue);
  });

  test('扫描结果可选、可停止，权限失败可见', () async {
    final vm = session.viewModel;
    final scanning = vm.scan();
    expect(vm.devices, [TestSession.device]);
    vm.selectDevice(TestSession.device);
    expect(vm.canStopScan, isTrue);
    expect(vm.canConnect, isFalse);
    await vm.stopScan();
    await scanning;
    expect(vm.device, TestSession.device);
    expect(vm.canScan, isTrue);
    session.scan.error = StateError('蓝牙权限未授权');
    await vm.scan();
    expect(vm.error, contains('权限未授权'));
    expect(vm.devices, isEmpty);
  });

  test('E2 查询原文和回执保持顺序及序号', () async {
    await session.connect();
    final vm = session.viewModel;
    await vm.queryStatus();
    expect(vm.statusLines, ['GCODE=IDLE\r\n', 'V=0\r']);
    await Future<void>.delayed(Duration.zero);
    final replies = vm.logs.where((entry) => entry.kind == LogKind.reply);
    expect(replies.map((entry) => entry.text), vm.statusLines);
    expect(replies.map((entry) => entry.sequence), [1, 1]);
  });

  test('在途命令禁用一般按钮，停机照常可请求并显示冲突', () async {
    await session.connect();
    final vm = session.viewModel;
    final pending = Completer<int>();
    session.transport.onWrite = (frame) {
      pending.complete(frame.sequence);
      return true;
    };
    final request = vm.queryStatus();
    final sequence = await pending.future;
    expect(vm.canCommand, isFalse);
    expect(vm.canStop, isTrue);
    await vm.stop();
    expect(vm.error, contains('已有请求'));
    expect(session.transport.writes, [FrameType.line]);
    session.transport.send(FrameType.event, sequence, 'V=0');
    await request;
    session.transport.onWrite = null;
    await vm.stop();
    expect(vm.error, isNull);
    expect(vm.copyLogText(), contains('STOP ALL requested'));
  });

  test('E4 只按 DATA 确认更新进度，并记录耗时、速率和帧数', () async {
    await session.connect();
    final vm = session.viewModel;
    await session.chooseFile(75);
    expect(vm.fileName, 'sample.gcode');
    expect(vm.fileLength, 75);
    final firstData = Completer<int>();
    var intercept = true;
    session.transport.onWrite = (frame) {
      if (frame.type != FrameType.data || !intercept) return false;
      intercept = false;
      firstData.complete(frame.sequence);
      return true;
    };
    final uploading = vm.upload();
    final sequence = await firstData.future;
    expect(vm.uploaded, 0);
    expect(vm.uploadTotal, 75);
    session.transport.send(FrameType.ack, sequence, 'OFFSET=46');
    await uploading;
    expect(vm.uploaded, 75);
    expect(vm.copyLogText(), matches(RegExp(r'\d+ ms，\d+\.\d 字节/秒，DATA 2 帧')));
  });

  test('E4 空文件及超限文件均拦截，不发 BEGIN', () async {
    await session.connect();
    final vm = session.viewModel;
    for (final length in [0, 262145]) {
      await session.chooseFile(length);
      expect(vm.fileLength, length);
      expect(vm.error, contains('文件须为 1 至 262144 字节'));
      expect(vm.canUpload, isFalse);
      await vm.upload();
    }
    expect(session.transport.writes, isEmpty);
  });

  test('E5 在途 DATA 完成后分两步取消，且可以再次上传', () async {
    await session.connect();
    final vm = session.viewModel;
    await session.chooseFile(75);
    final firstData = Completer<int>();
    session.transport.onWrite = (frame) {
      if (frame.type != FrameType.data) return false;
      firstData.complete(frame.sequence);
      return true;
    };
    final uploading = vm.upload();
    final sequence = await firstData.future;
    vm.requestUploadCancel();
    expect(vm.canCancelUpload, isFalse);
    expect(session.transport.writes, [FrameType.begin, FrameType.data]);
    session.transport.send(FrameType.ack, sequence, 'OFFSET=46');
    await uploading;
    expect(session.transport.writes, [
      FrameType.begin,
      FrameType.data,
      FrameType.cancel,
    ]);
    expect(vm.uploaded, 46);
    final log = vm.copyLogText();
    expect(log, contains('取消第 1 步：uploadFile() 返回 false'));
    expect(log, contains('取消第 2 步完成：设备已确认'));
    expect(log.indexOf('取消第 1 步'), lessThan(log.indexOf('取消第 2 步')));
    session.transport.onWrite = null;
    await vm.upload();
    expect(vm.uploaded, 75);
    expect(vm.error, isNull);
  });

  test('E5 BEGIN 之前取消时不发设备取消帧', () async {
    await session.connect();
    final vm = session.viewModel;
    await session.chooseFile(75);
    void cancel() {
      if (vm.canCancelUpload) vm.requestUploadCancel();
    }

    vm.addListener(cancel);
    await vm.upload();
    vm.removeListener(cancel);
    expect(session.transport.writes, isEmpty);
    expect(vm.copyLogText(), contains('取消第 1 步'));
    expect(vm.copyLogText(), isNot(contains('取消第 2 步')));
  });

  test('E6 意外掉线终止在途上传，且不自动重连', () async {
    await session.connect();
    final vm = session.viewModel;
    await session.chooseFile(75);
    final writing = Completer<void>();
    session.transport.onWrite = (frame) {
      if (frame.type != FrameType.data) return false;
      writing.complete();
      return true;
    };
    final uploading = vm.upload();
    await writing.future;
    session.transport.drop();
    await uploading;
    expect(vm.state, BleConnectionState.disconnected);
    expect(vm.error, 'BleDisconnectedException: 连接已断开');
    expect(vm.copyLogText(), contains('意外掉线（未自动重连）'));
    expect(session.connectionCount, 1);
    expect(vm.canStop, isFalse);
    expect(vm.canConnect, isTrue);
    expect(session.transport.writes, [FrameType.begin, FrameType.data]);
  });

  test('E6 空闲掉线更新状态，可手动重新连接', () async {
    await session.connect();
    final vm = session.viewModel;
    session.transport.drop();
    await Future<void>.delayed(Duration.zero);
    expect(vm.state, BleConnectionState.disconnected);
    expect(vm.mtu, isNull);
    expect(vm.copyLogText(), contains('意外掉线（未自动重连）'));
    expect(session.connectionCount, 1);
    await vm.connect();
    expect(vm.state, BleConnectionState.connected);
    expect(session.connectionCount, 2);
  });

  test('E7 主动通知与回执分类，换行和反斜线原样保留', () async {
    await session.connect();
    final vm = session.viewModel;
    session.transport.send(FrameType.event, 0, 'JOB DONE\r\n');
    session.transport.send(FrameType.event, 0, r'XYZ DONE\n');
    await vm.cancelTask();
    await Future<void>.delayed(Duration.zero);
    final replies = vm.logs.where((entry) => entry.kind == LogKind.reply);
    final notifications = vm.logs.where(
      (entry) => entry.kind == LogKind.notification,
    );
    expect(replies.single.type, FrameType.ack);
    expect(notifications.map((entry) => entry.text), [
      'OK BLE ACTIVE\r\n',
      'JOB DONE\r\n',
      r'XYZ DONE\n',
    ]);
    expect(vm.copyLogText(), contains(r'[主动通知] EVENT JOB DONE\r\n'));
    expect(vm.copyLogText(), contains(r'[主动通知] EVENT XYZ DONE\\n'));
    expect(vm.copyLogText(), contains('[回执] seq=1 ACK OK'));
  });

  test('E8 丢弃最旧日志，复制全部保留项并清空', () async {
    final session = TestSession(
      logLimit: 2,
      now: () => DateTime(2026, 12, 11, 1, 2, 3, 4),
    );
    addTearDown(session.close);
    await session.connect();
    final vm = session.viewModel;
    await vm.cancelTask();
    await Future<void>.delayed(Duration.zero);
    expect(vm.logs, hasLength(2));
    expect(
      vm.copyLogText(),
      '2026-12-11T01:02:03.004 [本地操作] 取消设备任务\n'
      '2026-12-11T01:02:03.004 [回执] seq=1 ACK OK',
    );
    vm.clearLogs();
    expect(vm.copyLogText(), isEmpty);
  });
}

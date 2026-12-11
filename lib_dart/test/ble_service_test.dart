import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:rela_bluetooth_protocol/ble_service.dart';
import 'package:rela_bluetooth_protocol/ble_transport.dart';
import 'package:rela_bluetooth_protocol/models/ble_models.dart';
import 'package:test/test.dart';

import 'ble_protocol_test.dart' show bleError, replyFrame;

/// 使用模拟设备验证连接、命令、文件上传和异常。
void main() {
  test('05：等待 seq=0 的就绪通知后才允许写入，断开清空缓冲', () async {
    final transport = _FakeTransport()..autoActivate = false;
    final service = BleService(transport);
    final states = <BleConnectionState>[];
    final stateSub = service.connectionState.listen(states.add);
    addTearDown(stateSub.cancel);
    final connecting = service.connect();
    await expectLater(service.queryStatus(), throwsA(isA<BleException>()));
    transport.send(FrameType.event, 1, 'OK BLE ACTIVE');
    expect(
      await service.connectionState.first,
      BleConnectionState.disconnected,
    );
    expect(transport.writes, isEmpty);
    transport.activate();
    await connecting;
    expect(await service.connectionState.first, BleConnectionState.connected);
    transport.notify(replyFrame(FrameType.event, 0, 'old').sublist(0, 8));
    await service.disconnect();
    expect(
      await service.connectionState.first,
      BleConnectionState.disconnected,
    );
    await service.disconnect();
    transport.autoActivate = true;
    await service.connect();
    await pumpEventQueue();
    expect(states, [
      BleConnectionState.disconnected,
      BleConnectionState.connected,
      BleConnectionState.disconnected,
      BleConnectionState.connected,
    ]);
    await service.disconnect();
  });

  test('06：STATUS 收齐同序号的状态帧，保留原文并分流其他通知', () async {
    final transport = _FakeTransport();
    final service = BleService(transport);
    final events = <BleEvent>[];
    final sub = service.events.listen(events.add);
    addTearDown(sub.cancel);
    await service.connect();
    transport.onWrite = (type, sequence, payload) {
      expect(type, FrameType.line);
      expect(sequence, 1);
      expect(String.fromCharCodes(payload), 'STATUS');
      transport.send(FrameType.ack, sequence, 'OK');
      transport.send(FrameType.event, 80, 'V=OLD');
      transport.send(FrameType.event, 0, 'V=NOTICE');
      transport.send(FrameType.event, sequence, 'GCODE=IDLE\r\n');
      transport.send(FrameType.event, sequence, 'XYZ=IDLE');
      transport.send(FrameType.event, sequence, 'A=READY');
      transport.send(FrameType.event, sequence, 'V_G0_BLOCK=0');
    };
    final query = service.queryStatus();
    var completed = false;
    unawaited(query.then((_) => completed = true));
    await pumpEventQueue();
    expect(completed, isFalse);
    transport.send(FrameType.event, 1, 'V=READY\r\n');
    transport.send(FrameType.event, 1, 'LATE');
    expect(await query, [
      'GCODE=IDLE\r\n',
      'XYZ=IDLE',
      'A=READY',
      'V_G0_BLOCK=0',
      'V=READY\r\n',
    ]);
    await pumpEventQueue();
    expect(events.whereType<NotificationEvent>().map((e) => e.text), [
      'OK BLE ACTIVE\r\n',
      'V=NOTICE',
    ]);
    expect(
      events.whereType<ReplyEvent>().map((e) => (e.sequence, e.text)),
      containsAllInOrder([
        (80, 'V=OLD'),
        (1, 'GCODE=IDLE\r\n'),
        (1, 'V=READY\r\n'),
        (1, 'LATE'),
      ]),
    );
    await service.disconnect();

    fakeAsync((clock) {
      final transport = _FakeTransport();
      final service = BleService(transport);
      unawaited(service.connect());
      clock.flushMicrotasks();
      final write = Completer<void>();
      transport.writeGate = write.future;
      transport.onWrite = (type, sequence, payload) {};
      var timedOut = false;
      final result = expectLater(
        service.queryStatus(),
        throwsA(isA<TimeoutException>()),
      );
      unawaited(result.then((_) => timedOut = true));
      clock.elapse(const Duration(seconds: 2));
      write.complete();
      transport.send(FrameType.event, 1, 'GCODE=IDLE');
      clock.elapse(const Duration(milliseconds: 2999));
      expect(timedOut, isFalse);
      transport.send(FrameType.event, 1, 'A=READY');
      clock.elapse(const Duration(milliseconds: 1));
      expect(timedOut, isTrue);
      expect(transport.writes, hasLength(1));
      unawaited(service.disconnect());
      clock.flushMicrotasks();
    });
  });

  test('STATUS 已收齐或收到 ERROR 时不等待旧写入结果', () {
    for (final succeeds in [true, false]) {
      fakeAsync((clock) {
        final transport = _FakeTransport();
        final service = BleService(transport);
        unawaited(service.connect());
        clock.flushMicrotasks();
        final write = Completer<void>();
        transport.writeGate = write.future;
        transport.onWrite = (type, sequence, payload) {};
        var finished = false;
        final query = service.queryStatus();
        final checked = succeeds
            ? expectLater(query, completion(['V=READY']))
            : expectLater(query, throwsA(bleError('BUSY')));
        unawaited(checked.then((_) => finished = true));
        clock.elapse(const Duration(seconds: 4));
        transport.send(
          succeeds ? FrameType.event : FrameType.error,
          1,
          succeeds ? 'V=READY' : 'BUSY',
        );
        clock.flushMicrotasks();
        expect(finished, isTrue);
        clock.elapse(const Duration(seconds: 2));
        write.complete();
        unawaited(service.disconnect());
        clock.flushMicrotasks();
      });
    }
  });

  test('07：上传 1 KiB，校验 CRC、块偏移和进度', () async {
    final transport = _FakeTransport();
    final service = BleService(transport);
    await service.connect();
    final data = Uint8List.fromList(
      List.generate(1024, (index) => index % 256),
    );
    final progress = <(int, int)>[];
    expect(
      await service.uploadFile(
        data,
        (current, total) => progress.add((current, total)),
        () => false,
      ),
      isTrue,
    );
    expect(transport.writes.first.type, FrameType.begin);
    expect(transport.writes.first.payload, [
      0,
      4,
      0,
      0,
      0x26,
      0x4c,
      0x0b,
      0xb7,
    ]);
    expect(transport.writes.last.type, FrameType.end);
    expect(transport.writes.last.payload, isEmpty);
    final actual = <int>[];
    final offsets = [0];
    for (final write in transport.writes.where(
      (write) => write.type == FrameType.data,
    )) {
      expect(
        ByteData.sublistView(write.payload).getUint32(0, Endian.little),
        actual.length,
      );
      expect(write.payload.length, lessThanOrEqualTo(128));
      actual.addAll(write.payload.skip(4));
      offsets.add(actual.length);
    }
    expect(actual, data);
    expect(progress, offsets.map((offset) => (offset, 1024)));
    expect(
      transport.writes.map((write) => write.sequence),
      List.generate(transport.writes.length, (index) => index + 1),
    );
    await expectLater(
      service.uploadFile(Uint8List(0), (_, _) {}, () => false),
      throwsArgumentError,
    );
    await expectLater(
      service.uploadFile(Uint8List(262145), (_, _) {}, () => false),
      throwsArgumentError,
    );
    await service.disconnect();
  });

  test('08：DATA 在 10 秒超时，BEGIN/END 在 5 秒超时，均不重发', () {
    for (final stalled in [FrameType.begin, FrameType.data, FrameType.end]) {
      fakeAsync((clock) {
        final transport = _FakeTransport();
        transport.onWrite = (type, sequence, payload) {
          if (type != stalled) transport.ack(type, sequence, payload);
        };
        final service = BleService(transport);
        unawaited(service.connect());
        clock.flushMicrotasks();
        final upload = service.uploadFile(
          Uint8List(100),
          (_, _) {},
          () => false,
        );
        final result = expectLater(upload, throwsA(isA<TimeoutException>()));
        var finished = false;
        unawaited(result.then((_) => finished = true));
        final seconds = stalled == FrameType.data ? 10 : 5;
        clock.elapse(Duration(seconds: seconds, milliseconds: -1));
        expect(finished, isFalse);
        clock.elapse(const Duration(milliseconds: 1));
        expect(finished, isTrue);
        expect(
          transport.writes.map((write) => write.type),
          [
            FrameType.begin,
            FrameType.data,
            FrameType.end,
          ].take(stalled.index - FrameType.begin.index + 1),
        );
        unawaited(service.disconnect());
        clock.flushMicrotasks();
      });
    }
  });

  test('09：在 BEGIN 前或块之间取消时返回 false，停止写入', () async {
    final transport = _FakeTransport();
    final service = BleService(transport);
    await service.connect();
    expect(
      await service.uploadFile(Uint8List(100), (_, _) {}, () => true),
      isFalse,
    );
    expect(transport.writes, isEmpty);
    var cancelled = false;
    expect(
      await service.uploadFile(
        Uint8List(1024),
        (current, _) => cancelled = current > 0,
        () => cancelled,
      ),
      isFalse,
    );
    expect(transport.writes.map((write) => write.type), [
      FrameType.begin,
      FrameType.data,
    ]);
    await service.disconnect();
  });

  test('10：START 和 CANCEL 只接受相符的 ACK', () async {
    final transport = _FakeTransport();
    final service = BleService(transport);
    await service.connect();
    transport.onWrite = (type, sequence, payload) {
      transport.send(FrameType.event, 0, 'STOP ALL requested');
      transport.send(FrameType.event, sequence, 'STARTED');
      transport.ack(type, sequence, payload);
    };
    await service.startTask();
    await service.cancelTask();
    expect(
      transport.writes.map(
        (write) => (write.type, write.sequence, write.payload.length),
      ),
      [(FrameType.start, 1, 0), (FrameType.cancel, 2, 0)],
    );
    transport.onWrite = (type, sequence, payload) =>
        transport.send(FrameType.ack, sequence, 'OK');
    await expectLater(service.startTask(), throwsA(bleError('STARTED')));
    await service.disconnect();
  });

  test('11：ERROR 帧抛 BleException，状态原文保留', () async {
    final transport = _FakeTransport();
    final service = BleService(transport);
    await service.connect();
    transport.onWrite = (type, sequence, payload) =>
        transport.send(FrameType.error, sequence, 'BUSY\n');
    await expectLater(
      service.uploadFile(Uint8List(10), (_, _) {}, () => false),
      throwsA(bleError('BUSY')),
    );
    expect(transport.writes.single.type, FrameType.begin);
    transport.onWrite = (type, sequence, payload) =>
        transport.send(FrameType.event, sequence, 'ERR COMMAND; HELP');
    await expectLater(
      service.enableAxes(),
      throwsA(bleError('ERR COMMAND; HELP')),
    );
    transport.onWrite = (type, sequence, payload) =>
        transport.send(FrameType.error, sequence, 'UNKNOWN');
    await expectLater(service.queryStatus(), throwsA(bleError('合法值')));
    await service.disconnect();
  });

  test('12：DATA 写入或回执在途时，掉线立即使上传失败', () {
    for (final waitingForWrite in [false, true]) {
      fakeAsync((clock) {
        final transport = _FakeTransport();
        final service = BleService(transport);
        final states = <BleConnectionState>[];
        final subscription = service.connectionState.listen(states.add);
        final write = Completer<void>();
        unawaited(service.connect());
        clock.flushMicrotasks();
        transport.onWrite = (type, sequence, payload) {
          if (type == FrameType.data) {
            if (waitingForWrite) transport.writeGate = write.future;
          } else {
            transport.ack(type, sequence, payload);
          }
        };
        var failed = false;
        final result = expectLater(
          service.uploadFile(Uint8List(100), (_, _) {}, () => false),
          throwsA(isA<BleDisconnectedException>()),
        );
        unawaited(result.then((_) => failed = true));
        clock.flushMicrotasks();
        expect(transport.writes.map((frame) => frame.type), [
          FrameType.begin,
          FrameType.data,
        ]);
        expect(failed, isFalse);
        transport.simulateLinkLoss();
        clock.flushMicrotasks();
        expect(failed, isTrue);
        expect(states.last, BleConnectionState.disconnected);
        if (waitingForWrite) write.completeError(StateError('旧链路写入失败'));
        clock.elapse(const Duration(seconds: 10));
        expect(transport.writes, hasLength(2));
        unawaited(subscription.cancel());
        clock.flushMicrotasks();
      });
    }
  });

  test('13：空闲掉线推送 disconnected，重连后命令恢复', () async {
    final transport = _FakeTransport();
    final service = BleService(transport);
    final states = <BleConnectionState>[];
    final subscription = service.connectionState.listen(states.add);
    addTearDown(subscription.cancel);
    await service.connect();
    final oldNotify = transport._onNotify;
    final oldDisconnect = transport._onDisconnect;
    transport.notify(replyFrame(FrameType.event, 0, 'old').sublist(0, 8));
    transport.simulateLinkLoss();
    await pumpEventQueue();
    expect(states, [
      BleConnectionState.disconnected,
      BleConnectionState.connected,
      BleConnectionState.disconnected,
    ]);
    await service.connect();
    oldNotify?.call(Uint8List(8));
    oldDisconnect?.call();
    transport.onWrite = (type, sequence, payload) {
      expect(
        (type, sequence, String.fromCharCodes(payload)),
        (FrameType.line, 1, 'EN1'),
      );
      transport.send(FrameType.event, sequence, 'OK EN1');
    };
    await service.enableAxes();
    expect(await service.connectionState.first, BleConnectionState.connected);
    await service.disconnect();
  });

  test('初始化尚未完成时掉线也能立即重连', () {
    fakeAsync((clock) {
      final connecting = Completer<void>();
      final transport = _FakeTransport()..connectGate = connecting.future;
      final service = BleService(transport);
      var ended = false;
      final checked = expectLater(
        service.connect(),
        throwsA(isA<BleDisconnectedException>()),
      );
      unawaited(checked.then((_) => ended = true));
      clock.flushMicrotasks();
      transport.simulateLinkLoss();
      clock.flushMicrotasks();
      expect(ended, isTrue);
      transport.connectGate = null;
      var ready = false;
      unawaited(service.connect().then((_) => ready = true));
      clock.flushMicrotasks();
      expect(ready, isTrue);
      connecting.completeError(StateError('旧初始化已失败'));
      clock.flushMicrotasks();
      expect(transport.isConnected, isTrue);
      unawaited(service.disconnect());
      clock.flushMicrotasks();
    });
  });

  test('14：帧间取消后发送 CANCEL 结束设备会话，可重新上传', () async {
    final transport = _FakeTransport();
    final service = BleService(transport);
    await service.connect();
    var receiving = false;
    transport.onWrite = (type, sequence, payload) {
      if (type == FrameType.begin && receiving) {
        transport.send(FrameType.error, sequence, 'BUSY');
        return;
      }
      if (type == FrameType.begin) receiving = true;
      if (type == FrameType.cancel || type == FrameType.end) receiving = false;
      transport.ack(type, sequence, payload);
    };
    var cancelled = false;
    Future<void>? cancelResult;
    final stopped = await service.uploadFile(Uint8List(1024), (current, _) {
      if (current == 0) return;
      cancelResult = expectLater(
        service.cancelTask(),
        throwsA(bleError('上传正在进行')),
      );
      cancelled = true;
    }, () => cancelled);
    expect(stopped, isFalse);
    expect(cancelResult, isNotNull);
    await cancelResult;
    expect(transport.writes.map((frame) => frame.type), [
      FrameType.begin,
      FrameType.data,
    ]);
    await expectLater(
      service.uploadFile(Uint8List(16), (_, _) {}, () => false),
      throwsA(bleError('BUSY')),
    );
    await service.cancelTask();
    expect(receiving, isFalse);
    expect(transport.writes.last.type, FrameType.cancel);
    expect(
      await service.uploadFile(Uint8List(16), (_, _) {}, () => false),
      isTrue,
    );
    await service.disconnect();
  });

  test('15：EN1 与 STOP 校验同序号回复并在异常中保留原文', () async {
    final transport = _FakeTransport();
    final service = BleService(transport);
    await service.connect();
    for (final (command, run, accepted, rejected) in [
      ('EN1', service.enableAxes, 'OK EN1', 'ERR BUSY\r\n'),
      ('STOP', service.stop, 'STOP ALL requested', 'ERR STOP ALL request\r\n'),
    ]) {
      transport.onWrite = (type, sequence, payload) {
        expect(
          (type, String.fromCharCodes(payload)),
          (FrameType.line, command),
        );
        transport.send(FrameType.event, 0, accepted);
        transport.send(FrameType.event, sequence, rejected);
      };
      await expectLater(
        run(),
        throwsA(isA<BleException>().having((e) => e.message, '回复原文', rejected)),
      );
      transport.onWrite = (type, sequence, payload) =>
          transport.send(FrameType.event, sequence, '$accepted\r\n');
      await run();
    }
    await service.disconnect();
  });

  test('DATA 确认偏移不符时停止上传且不推进进度', () async {
    final transport = _FakeTransport();
    final service = BleService(transport);
    await service.connect();
    transport.onWrite = (type, sequence, payload) {
      if (type == FrameType.data) {
        transport.send(FrameType.ack, sequence, 'OFFSET=1');
      } else {
        transport.ack(type, sequence, payload);
      }
    };
    final progress = <int>[];
    await expectLater(
      service.uploadFile(
        Uint8List(10),
        (current, _) => progress.add(current),
        () => false,
      ),
      throwsA(bleError('OFFSET=10')),
    );
    expect(progress, [0]);
    expect(transport.writes.map((write) => write.type), [
      FrameType.begin,
      FrameType.data,
    ]);
    await service.disconnect();
  });

  test('就绪通知等待满 12 秒后释放连接，允许重新连接', () {
    fakeAsync((clock) {
      final transport = _FakeTransport()..autoActivate = false;
      final service = BleService(transport);
      final states = <BleConnectionState>[];
      final subscription = service.connectionState.listen(states.add);
      var timedOut = false;
      final result = expectLater(
        service.connect(),
        throwsA(isA<TimeoutException>()),
      );
      unawaited(result.then((_) => timedOut = true));
      clock.elapse(const Duration(milliseconds: 11999));
      expect(timedOut, isFalse);
      expect(transport.isConnected, isTrue);
      expect(transport.writes, isEmpty);
      clock.elapse(const Duration(milliseconds: 1));
      expect(timedOut, isTrue);
      expect(transport.isConnected, isFalse);
      expect(states, [
        BleConnectionState.disconnected,
        BleConnectionState.failed,
      ]);

      transport.autoActivate = true;
      unawaited(service.connect());
      clock.flushMicrotasks();
      expect(states.last, BleConnectionState.connected);
      unawaited(service.disconnect());
      unawaited(subscription.cancel());
      clock.flushMicrotasks();
    });
  });

  test('损坏的通知使在途请求立即失败，重新连接后恢复', () async {
    final transport = _FakeTransport();
    final service = BleService(transport);
    final errors = <Object>[];
    final subscription = service.events.listen((_) {}, onError: errors.add);
    addTearDown(subscription.cancel);
    await service.connect();
    transport.onWrite = (type, sequence, payload) {
      final frame = replyFrame(FrameType.event, sequence, 'GCODE=IDLE');
      frame[frame.length - 1] ^= 1;
      transport.notify(frame);
      transport.send(FrameType.event, sequence, 'GCODE=IDLE');
    };
    await expectLater(service.queryStatus(), throwsA(bleError('CRC')));
    expect(await service.connectionState.first, BleConnectionState.failed);
    expect(errors, [bleError('CRC')]);
    await expectLater(service.queryStatus(), throwsA(bleError('未就绪')));
    expect(transport.writes, hasLength(1));

    await service.disconnect();
    await service.connect();
    transport.onWrite = (type, sequence, payload) =>
        transport.send(FrameType.event, sequence, 'V=STARTING');
    expect(await service.queryStatus(), ['V=STARTING']);
    expect(transport.writes.last.sequence, 1);
    await service.disconnect();
  });
}

/// 模拟设备并记录写入的完整帧。
class _FakeTransport implements BleTransport {
  /// 模拟设备协商的 ATT MTU。
  @override
  int mtuSize = 247;

  /// 模拟链路是否接通。
  @override
  bool isConnected = false;

  /// 连接时是否立即推送就绪通知。
  bool autoActivate = true;

  /// 按写入顺序记录的请求。
  final writes = <({FrameType type, int sequence, Uint8List payload})>[];

  /// 自定义设备回执，参数为请求类型、序号和载荷。
  void Function(FrameType, int, Uint8List)? onWrite;

  /// 当前链路的通知回调。
  void Function(Uint8List)? _onNotify;

  /// 当前链路的意外断开回调。
  void Function()? _onDisconnect;

  /// 模拟写入尚未完成时等待的结果。
  Future<void>? writeGate;

  /// 模拟连接初始化尚未完成时等待的结果。
  Future<void>? connectGate;

  /// 模拟连接并登记 onNotify 通知和 onDisconnect 掉线回调，返回连接结果。
  @override
  Future<void> connect({
    required void Function(Uint8List data) onNotify,
    required void Function() onDisconnect,
  }) async {
    _onNotify = onNotify;
    _onDisconnect = onDisconnect;
    isConnected = true;
    if (autoActivate) activate();
    await connectGate;
  }

  /// 模拟断开，返回断开结果。
  @override
  Future<void> disconnect() async {
    isConnected = false;
    _onNotify = null;
    _onDisconnect = null;
  }

  /// 记录 frame 请求帧并推送回执，返回写入结果。
  @override
  Future<void> write(Uint8List frame) async {
    final fields = ByteData.sublistView(frame);
    final type = FrameType.values.singleWhere(
      (value) => value.value == fields.getUint8(0),
    );
    final sequence = fields.getUint32(1, Endian.little);
    final payload = Uint8List.sublistView(
      frame,
      7,
      7 + fields.getUint16(5, Endian.little),
    );
    writes.add((type: type, sequence: sequence, payload: payload));
    (onWrite ?? ack)(type, sequence, payload);
    await writeGate;
  }

  /// 模拟设备意外断开并通知调用方。
  void simulateLinkLoss() {
    final callback = _onDisconnect;
    unawaited(disconnect());
    callback?.call();
  }

  /// 推送带换行的就绪通知。
  void activate() => send(FrameType.event, 0, 'OK BLE ACTIVE\r\n');

  /// 推送 data 通知片段。
  void notify(Uint8List data) => _onNotify?.call(data);

  /// 推送回执。type 为类型，sequence 为序号，text 为载荷。
  void send(FrameType type, int sequence, String text) =>
      notify(replyFrame(type, sequence, text));

  /// 为 type 请求生成回执，回显 sequence 并读取 payload 计算偏移。
  void ack(FrameType type, int sequence, Uint8List payload) {
    final text = switch (type) {
      FrameType.begin || FrameType.cancel => 'OK',
      FrameType.data =>
        'OFFSET=${ByteData.sublistView(payload).getUint32(0, Endian.little) + payload.length - 4}',
      FrameType.end => 'READY',
      FrameType.start => 'STARTED',
      _ => throw StateError('无预设回执：$type'),
    };
    send(FrameType.ack, sequence, text);
  }
}

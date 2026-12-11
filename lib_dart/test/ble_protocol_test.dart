import 'dart:typed_data';

import 'package:rela_bluetooth_protocol/ble_protocol.dart';
import 'package:rela_bluetooth_protocol/models/ble_models.dart';
import 'package:test/test.dart';

/// 核对下位机帧格式、分段通知和 CRC。
void main() {
  const protocol = BleProtocol();
  final status = Uint8List.fromList([0x53, 0x54, 0x41, 0x54, 0x55, 0x53]);
  final statusFrame = Uint8List.fromList([
    0x01,
    0x01,
    0x00,
    0x00,
    0x00,
    0x06,
    0x00,
    0x53,
    0x54,
    0x41,
    0x54,
    0x55,
    0x53,
    0xd6,
    0xd9,
    0x12,
    0xb5,
  ]);

  test('01：CRC-32 对齐下位机测试向量', () {
    expect(
      protocol.calculateCrc32(Uint8List.sublistView(statusFrame, 0, 13)),
      0xb512d9d6,
    );
    expect(protocol.calculateCrc32(Uint8List(0)), 0);
    expect(
      protocol.calculateCrc32(Uint8List.fromList('123456789'.codeUnits)),
      0xcbf43926,
    );
  });

  test('02：编码 STATUS 帧，校验字段与小端顺序', () {
    expect(protocol.encodeFrame(0x01, 1, status), statusFrame);
    final frame = protocol.encodeFrame(0x11, 0x87654321, Uint8List(128));
    expect(frame.sublist(0, 7), [0x11, 0x21, 0x43, 0x65, 0x87, 128, 0]);
    for (final type in [0, 0x22]) {
      expect(() => protocol.encodeFrame(type, 1, status), throwsArgumentError);
    }
    for (final sequence in [-1, 0, 0x100000000]) {
      expect(
        () => protocol.encodeFrame(0x01, sequence, status),
        throwsArgumentError,
      );
    }
    expect(
      () => protocol.encodeFrame(0x11, 1, Uint8List(129)),
      throwsArgumentError,
    );
    expect(calculateBlockSize(23), 5);
    expect(calculateBlockSize(247), 124);
    expect(() => calculateBlockSize(22), throwsArgumentError);
  });

  test('03：通知跨段拼帧，并解析一批多个帧和空载荷', () {
    final buffer = NotificationBuffer();
    final first = replyFrame(FrameType.event, 0, 'OK BLE ACTIVE\r\n');
    final second = replyFrame(FrameType.ack, 0x87654321, 'OK');
    final third = replyFrame(FrameType.event, 2, '');
    expect(buffer.feed(first.sublist(0, 6)), isEmpty);
    expect(buffer.feed(first.sublist(6, 10)), isEmpty);
    final frames = buffer.feed(
      Uint8List.fromList([
        ...first.sublist(10),
        ...second,
        ...third.sublist(0, 3),
      ]),
    );
    expect(frames.map((f) => (f.type, f.sequence, f.text)), [
      (FrameType.event, 0, 'OK BLE ACTIVE\r\n'),
      (FrameType.ack, 0x87654321, 'OK'),
    ]);
    expect(buffer.feed(third.sublist(3)).single.text, isEmpty);
    final longest = 'x' * 767;
    expect(
      buffer.feed(replyFrame(FrameType.event, 2, longest)).single.text,
      longest,
    );
  });

  test('04：CRC 错误和无效帧头抛出异常，错误后不猜测帧边界', () {
    final frame = replyFrame(FrameType.event, 0, 'XYZ DONE');
    final corrupt = Uint8List.fromList(frame)..[frame.length - 1] ^= 1;
    final buffer = NotificationBuffer();
    expect(
      () => buffer.feed(Uint8List.fromList([...corrupt, ...frame])),
      throwsA(bleError('CRC')),
    );
    expect(() => buffer.feed(frame), throwsA(isA<BleException>()));
    expect(
      () => NotificationBuffer().feed(statusFrame),
      throwsA(bleError('type')),
    );
    expect(
      () =>
          NotificationBuffer().feed(replyFrame(FrameType.event, 1, 'x' * 768)),
      throwsA(bleError('length')),
    );
    expect(
      () => NotificationBuffer().feed(replyFrame(FrameType.ack, 0, 'OK')),
      throwsA(bleError('sequence')),
    );
    expect(
      () => NotificationBuffer().feed(replyFrame(FrameType.event, 0, '\u00ff')),
      throwsA(bleError('ASCII')),
    );
  });
}

/// 编造设备回执。type 为类型，sequence 为序号，text 为原始载荷文本。返回完整帧。
Uint8List replyFrame(FrameType type, int sequence, String text) {
  final bytes = Uint8List(11 + text.length)..setAll(7, text.codeUnits);
  final fields = ByteData.sublistView(bytes);
  fields
    ..setUint8(0, type.value)
    ..setUint32(1, sequence, Endian.little)
    ..setUint16(5, text.length, Endian.little)
    ..setUint32(
      bytes.length - 4,
      _referenceCrc(bytes.take(bytes.length - 4)),
      Endian.little,
    );
  return bytes;
}

/// 核对蓝牙异常的消息。text 为应包含的文字。返回匹配器。
Matcher bleError(String text) => isA<BleException>().having(
  (error) => error.message,
  'message',
  contains(text),
);

/// 逐位计算测试回执的 CRC。bytes 为帧体字节。返回校验值。
int _referenceCrc(Iterable<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc >> 1) ^ ((crc & 1) * 0xedb88320);
    }
  }
  return crc ^ 0xffffffff;
}

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'models/ble_models.dart';

const _headerSize = 7;
const _crcSize = 4;
const _rxLimit = 128;
const _txLimit = 767;
const _uint32Mask = 0xffffffff;
const _crcPolynomial = 0xedb88320;

/// 计算 mtuSize 对应的单次 RX 载荷上限。返回载荷字节数，MTU 小于 23 时抛异常。
int calculatePayloadLimit(int mtuSize) {
  if (mtuSize < 23) throw ArgumentError.value(mtuSize, 'mtuSize', '必须至少为 23');
  return math.min(_rxLimit, mtuSize - 14);
}

/// 计算 mtuSize 对应的单次 DATA 文件字节数。MTU 小于 23 时抛异常。
int calculateBlockSize(int mtuSize) => calculatePayloadLimit(mtuSize) - 4;

/// RELA 请求帧编码和 IEEE CRC-32 校验。
final class BleProtocol {
  /// 创建无状态的协议编码器。
  const BleProtocol();

  static final _crcTable = Uint32List.fromList(
    List.generate(256, (entry) {
      var crc = entry;
      for (var bit = 0; bit < 8; bit++) {
        crc = (crc >>> 1) ^ ((crc & 1) * _crcPolynomial);
      }
      return crc & _uint32Mask;
    }),
  );

  /// 编码请求：type 为帧类型字节，sequence 为非零请求序号，payload 为载荷。
  /// 返回含帧头、载荷和 CRC 的完整字节，字段越界时抛 ArgumentError。
  Uint8List encodeFrame(int type, int sequence, Uint8List payload) {
    final frameType = FrameType.fromValue(type);
    if (frameType == null || !frameType.isRequest) {
      throw ArgumentError.value(type, 'type', '合法字节为 0x01、0x10 至 0x14');
    }
    if (sequence <= 0 || sequence > _uint32Mask) {
      throw ArgumentError.value(sequence, 'sequence', '须为 1 至 0xffffffff');
    }
    if (payload.length > _rxLimit) {
      throw ArgumentError.value(
        payload.length,
        'payload.length',
        '最大为 $_rxLimit',
      );
    }
    final bodySize = _headerSize + payload.length;
    final frame = Uint8List(bodySize + _crcSize)..setAll(_headerSize, payload);
    ByteData.sublistView(frame)
      ..setUint8(0, frameType.value)
      ..setUint32(1, sequence, Endian.little)
      ..setUint16(5, payload.length, Endian.little)
      ..setUint32(
        bodySize,
        calculateCrc32(Uint8List.sublistView(frame, 0, bodySize)),
        Endian.little,
      );
    return frame;
  }

  /// 计算 data 的 IEEE CRC-32，返回与 zlib.crc32 一致的 32 位无符号校验值。
  int calculateCrc32(Uint8List data) {
    var crc = _uint32Mask;
    for (final byte in data) {
      crc = (crc >>> 8) ^ _crcTable[(crc ^ byte) & 0xff];
    }
    return (crc ^ _uint32Mask) & _uint32Mask;
  }
}

/// 单条 BLE 连接的 TX 通知缓冲。
final class NotificationBuffer {
  /// 创建没有未处理字节的通知缓冲。
  NotificationBuffer();

  Uint8List _pending = Uint8List(0);
  bool _failed = false;

  /// 追加 fragment 通知字节，返回本次解析出的完整 TX 帧。
  /// 遇到坏帧时抛 BleException，并停止解析此连接的后续通知。
  List<DecodedFrame> feed(Uint8List fragment) {
    if (_failed) throw const BleException('通知缓冲已失效，请重新连接');
    final bytes = Uint8List(_pending.length + fragment.length)
      ..setAll(0, _pending)
      ..setAll(_pending.length, fragment);
    final fields = ByteData.sublistView(bytes);
    final frames = <DecodedFrame>[];
    var offset = 0;
    try {
      while (bytes.length - offset >= _headerSize) {
        final type = FrameType.fromValue(fields.getUint8(offset));
        if (type == null || type.isRequest) {
          throw const BleException('帧头 type 无效，合法字节为 0x20、0x21、0x22');
        }
        final sequence = fields.getUint32(offset + 1, Endian.little);
        if (sequence == 0 && type != FrameType.event) {
          throw const BleException('帧头 sequence 为零时类型须为 EVENT');
        }
        final length = fields.getUint16(offset + 5, Endian.little);
        if (length > _txLimit) {
          throw const BleException('帧头 length 超过 $_txLimit');
        }
        final bodyEnd = offset + _headerSize + length;
        final frameEnd = bodyEnd + _crcSize;
        if (bytes.length < frameEnd) break;
        final crc = const BleProtocol().calculateCrc32(
          Uint8List.sublistView(bytes, offset, bodyEnd),
        );
        if (fields.getUint32(bodyEnd, Endian.little) != crc) {
          throw const BleException('CRC 校验不匹配');
        }
        final text = ascii.decode(
          Uint8List.sublistView(bytes, offset + _headerSize, bodyEnd),
        );
        frames.add(DecodedFrame(type, sequence, text));
        offset = frameEnd;
      }
    } on FormatException {
      _failed = true;
      throw const BleException('通知载荷不是 ASCII');
    } on BleException {
      _failed = true;
      rethrow;
    } finally {
      _pending = _failed ? Uint8List(0) : bytes.sublist(offset);
    }
    return frames;
  }
}

/// RELA 协议帧类型。
enum FrameType {
  /// 单行请求，0x01。
  line(0x01),

  /// 开始上传，0x10。
  begin(0x10),

  /// 上传数据块，0x11。
  data(0x11),

  /// 提交上传，0x12。
  end(0x12),

  /// 启动任务，0x13。
  start(0x13),

  /// 中止上传或任务，0x14。
  cancel(0x14),

  /// 文件协议成功回执，0x20。
  ack(0x20),

  /// 设备错误回执，0x21。
  error(0x21),

  /// 单行回复或主动通知，0x22。
  event(0x22);

  const FrameType(this.value);

  /// 帧头中的类型字节。
  final int value;

  /// 是否由客户端发送。
  bool get isRequest => value < ack.value;

  /// 将类型字节 value 转为枚举。未知字节返回 null。
  static FrameType? fromValue(int value) {
    for (final type in values) {
      if (type.value == value) return type;
    }
    return null;
  }
}

/// BLE Service 的连接状态。
enum BleConnectionState {
  /// 链路已连接且设备已就绪。
  connected,

  /// 当前没有已建立的会话。
  disconnected,

  /// 会话建立失败或收到了无法解析的帧。
  failed,
}

/// BLE 回执和主动通知的公共类型。
sealed class BleEvent {
  /// 保存设备传来的原始载荷 text。
  const BleEvent(this.text);

  /// 设备发送的原始文本，保留末尾换行。
  final String text;
}

/// 设备对非零序号请求的回执事件。
final class ReplyEvent extends BleEvent {
  /// 保存回执帧类型 type、请求序号 sequence 和原始载荷 text。
  const ReplyEvent({
    required this.type,
    required this.sequence,
    required String text,
  }) : super(text);

  /// 回执帧类型。
  final FrameType type;

  /// 设备回显的非零请求序号。
  final int sequence;
}

/// 设备发出的零序号通知事件。
final class NotificationEvent extends BleEvent {
  /// 保存设备主动通知的原始载荷 text。
  const NotificationEvent(super.text);
}

/// 解码后的完整 TX 帧。
final class DecodedFrame {
  /// 保存帧类型 type、序号 sequence 和 ASCII 载荷 text。
  const DecodedFrame(this.type, this.sequence, this.text);

  /// ACK、ERROR 或 EVENT 帧类型。
  final FrameType type;

  /// 原请求序号，零表示主动通知。
  final int sequence;

  /// 设备发送的 ASCII 原始载荷。
  final String text;
}

/// BLE 协议错误或会话失败。
base class BleException implements Exception {
  /// 保存协议错误说明或设备错误码 message。
  const BleException(this.message);

  /// 协议错误说明或设备错误码。
  final String message;

  /// 返回异常的可读说明。
  @override
  String toString() => 'BleException: $message';
}

/// BLE 链路意外断开。
final class BleDisconnectedException extends BleException {
  /// 创建在途操作的掉线异常。
  const BleDisconnectedException() : super('连接已断开');
}

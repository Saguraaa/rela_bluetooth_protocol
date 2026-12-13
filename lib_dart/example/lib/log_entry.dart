import 'package:rela_bluetooth_protocol/rela_bluetooth_protocol.dart';

/// 日志条目的来源。
enum LogKind {
  /// 非零序号的设备回执。
  reply('回执'),

  /// 零序号的设备通知。
  notification('主动通知'),

  /// 本地发起或完成的操作。
  operation('本地操作'),

  /// 联调期间的错误。
  error('异常');

  const LogKind(this.label);

  /// 日志中的类别名称。
  final String label;
}

/// 一条联调日志。
final class LogEntry {
  /// 保存 time、kind、text，以及回执的 sequence 和协议帧 type。
  const LogEntry(this.time, this.kind, this.text, {this.sequence, this.type});

  /// 本地记录时间。
  final DateTime time;

  /// 条目类别。
  final LogKind kind;

  /// 未转义原文。
  final String text;

  /// 请求序号，仅回执填写。
  final int? sequence;

  /// 回执或通知的帧类型。
  final FrameType? type;

  /// 返回带毫秒时间、类别、帧信息和转义原文的单行日志。
  String toPlainText() {
    final sequence = this.sequence;
    final type = this.type;
    return '${time.toIso8601String().substring(0, 23)} [${kind.label}]'
        '${sequence == null ? '' : ' seq=$sequence'}'
        '${type == null ? '' : ' ${type.name.toUpperCase()}'}'
        ' ${escapeLine(text)}';
  }
}

/// 将 text 中的反斜线和换行转义，返回可单行显示的文本。
String escapeLine(String text) => text
    .replaceAll(r'\', r'\\')
    .replaceAll('\r', r'\r')
    .replaceAll('\n', r'\n');

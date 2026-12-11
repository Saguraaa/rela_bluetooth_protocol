import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'ble_protocol.dart';
import 'ble_transport.dart';
import 'models/ble_models.dart';

/// RELA 的连接、命令、文件上传和回执分发服务。
final class BleService {
  /// 使用已选中设备对应的 transport 创建服务。
  BleService(this._transport);

  static const _prepareTimeoutMs = 12000;
  static const _commandTimeoutMs = 5000;
  static const _fileOpTimeoutMs = 5000;
  static const _dataTimeoutMs = 10000;
  static const _gattWriteTimeoutMs = 8000;
  static const _fileLimit = 262144;
  static const _maxSequence = 0xffffffff;
  static const _activeText = 'OK BLE ACTIVE';
  static const _protocol = BleProtocol();

  final BleTransport _transport;
  final _states = StreamController<BleConnectionState>.broadcast();
  final _events = StreamController<BleEvent>.broadcast();
  BleConnectionState _state = BleConnectionState.disconnected;
  _Session? _session;
  bool _changingConnection = false;

  /// 返回连接状态流。新订阅先收到当前状态。
  Stream<BleConnectionState> get connectionState => Stream.multi((listener) {
    listener.add(_state);
    final subscription = _states.stream.listen(listener.add);
    listener.onCancel = subscription.cancel;
  }, isBroadcast: true);

  /// 返回回执和主动通知流。回执文本保持原样，流不回放历史事件。
  Stream<BleEvent> get events => _events.stream;

  /// 连接设备并订阅 TX，等待零序号的就绪通知。等待超过 12 秒时抛 TimeoutException。
  Future<void> connect() async {
    if (_changingConnection || _session != null) {
      throw const BleException('已有连接或连接操作正在进行');
    }
    final session = _Session();
    _session = session;
    _changingConnection = true;
    try {
      await Future.any<void>([
        _transport.connect(
          onNotify: (fragment) => _receive(session, fragment),
          onDisconnect: () => _linkLost(session),
        ),
        session.linkLost.future,
      ]);
      await session.active.future.timeout(
        const Duration(milliseconds: _prepareTimeoutMs),
      );
      final failure = session.failure;
      if (failure != null) throw failure;
      if (!_transport.isConnected) {
        throw const BleException('链路在握手期间失效');
      }
      _setState(BleConnectionState.connected);
    } catch (error, stack) {
      _session = null;
      final failure = session.failure ?? error;
      if (failure is BleDisconnectedException) throw failure;
      _setState(BleConnectionState.failed);
      try {
        await _transport.disconnect();
      } catch (_) {
        // 保留导致初始化失败的原始异常。
      }
      Error.throwWithStackTrace(error, stack);
    } finally {
      _changingConnection = false;
    }
  }

  /// 断开设备并丢弃接收缓冲和待确认请求。返回断开操作结果。
  Future<void> disconnect() async {
    if (_changingConnection) throw const BleException('连接操作正在进行');
    if (_session == null && _state == BleConnectionState.disconnected) return;
    _changingConnection = true;
    final session = _session;
    _session = null;
    session?.fail(const BleException('已断开连接'));
    try {
      await _transport.disconnect();
      _setState(BleConnectionState.disconnected);
    } catch (_) {
      _setState(BleConnectionState.failed);
      rethrow;
    } finally {
      _changingConnection = false;
    }
  }

  /// 查询设备状态，按到达顺序返回同序号的回复原文，包含首条以 V= 开头的回复。
  /// 总超时 5 秒。收到 ERROR 帧时抛 BleException。
  Future<List<String>> queryStatus() async {
    final replies = await _line(_LineCommand.status);
    return [for (final reply in replies) reply.text];
  }

  /// 使能 XYZ 轴，收到 OK EN1 时返回。其他回复原文随 BleException 返回，超时 5 秒。
  Future<void> enableAxes() => _confirmLine(_LineCommand.enableAxes, 'OK EN1');

  /// 请求全部停机，收到 STOP ALL requested 时返回。回复仅确认设备已受理请求。
  /// 其他回复原文随 BleException 返回，超时 5 秒。
  Future<void> stop() => _confirmLine(_LineCommand.stop, 'STOP ALL requested');

  /// 发送 command 对应的 LINE 请求，返回同序号回复。
  Future<List<ReplyEvent>> _line(_LineCommand command) => _request(
    _readySession(),
    FrameType.line,
    Uint8List.fromList(command.text.codeUnits),
    _commandTimeoutMs,
    collectStatus: command == _LineCommand.status,
  );

  /// 发送 command，收到 expected 时完成，其他回复原文随 BleException 返回。
  Future<void> _confirmLine(_LineCommand command, String expected) async {
    final reply = (await _line(command)).single.text;
    if (reply.trimRight() != expected) throw BleException(reply);
  }

  /// 上传 data 的 1 至 262144 个字节。onProgress 接收设备已确认的字节数和总字节数。
  /// isCancelled 在帧间返回 true 时停止并返回 false，收到 END 的 READY 后返回 true。
  /// 若已开始上传，返回 false 后调用方还须调用 [cancelTask] 结束设备端会话。
  /// 设备端会话未结束时，再次上传可能收到 BUSY。
  /// BEGIN 和 END 的回执限时 5 秒，DATA 限时 10 秒。超时抛异常，不重发。
  Future<bool> uploadFile(
    Uint8List data,
    void Function(int current, int total) onProgress,
    bool Function() isCancelled,
  ) async {
    final total = data.length;
    if (total == 0 || total > _fileLimit) {
      throw ArgumentError.value(total, 'data.length', '须为 1 至 $_fileLimit 字节');
    }
    final session = _readySession();
    final blockSize = calculateBlockSize(_transport.mtuSize);
    session.uploading = true;
    try {
      if (isCancelled()) return false;
      final file = Uint8List.fromList(data);
      final begin = ByteData(8)
        ..setUint32(0, total, Endian.little)
        ..setUint32(4, _protocol.calculateCrc32(file), Endian.little);
      await _request(
        session,
        FrameType.begin,
        begin.buffer.asUint8List(),
        _fileOpTimeoutMs,
      );
      onProgress(0, total);
      for (var offset = 0; offset < total;) {
        if (isCancelled()) return false;
        final next = math.min(offset + blockSize, total);
        final payload = Uint8List(4 + next - offset)
          ..setRange(4, 4 + next - offset, file, offset);
        ByteData.sublistView(payload).setUint32(0, offset, Endian.little);
        await _request(
          session,
          FrameType.data,
          payload,
          _dataTimeoutMs,
          nextOffset: next,
        );
        onProgress(next, total);
        offset = next;
      }
      if (isCancelled()) return false;
      await _request(session, FrameType.end, Uint8List(0), _fileOpTimeoutMs);
      return true;
    } finally {
      session.uploading = false;
    }
  }

  /// 请求启动已保存的任务。收到 STARTED 回执时返回，超时 5 秒。
  Future<void> startTask() async {
    await _request(
      _readySession(),
      FrameType.start,
      Uint8List(0),
      _commandTimeoutMs,
    );
  }

  /// 请求中止上传或运行。收到 OK 回执时返回，超时 5 秒。回执表示设备已接收请求。
  /// [uploadFile] 仍在进行时会拒绝请求。先通过 isCancelled 停止本地上传，再调用本方法。
  Future<void> cancelTask() async {
    await _request(
      _readySession(),
      FrameType.cancel,
      Uint8List(0),
      _commandTimeoutMs,
    );
  }

  /// 返回可接受新操作的会话，请求占用或链路未就绪时抛异常。
  _Session _readySession() {
    final session = _session;
    if (session == null || !_canWrite(session)) {
      throw const BleException('BLE 连接未就绪');
    }
    if (session.uploading || session.pending != null) {
      throw const BleException('已有请求或上传正在进行');
    }
    return session;
  }

  /// 检查 session 是否仍可写入，返回链路可用性。
  bool _canWrite(_Session session) =>
      identical(session, _session) &&
      _state == BleConnectionState.connected &&
      _transport.isConnected;

  /// 发送 session 中的 type 请求和 payload。按 timeoutMs 等待并核对回执，返回完整回执。
  /// nextOffset 为 DATA 回执须确认的下一个文件偏移。
  /// collectStatus 为 true 时收集同序号回执直到状态末帧。
  Future<List<ReplyEvent>> _request(
    _Session session,
    FrameType type,
    Uint8List payload,
    int timeoutMs, {
    int? nextOffset,
    bool collectStatus = false,
  }) async {
    final failure = session.failure;
    if (failure != null) throw failure;
    if (!_canWrite(session)) throw const BleException('BLE 连接未就绪');
    final limit = calculatePayloadLimit(_transport.mtuSize);
    if (payload.length > limit) {
      throw ArgumentError.value(
        payload.length,
        'payload.length',
        '当前 MTU 最大为 $limit 字节',
      );
    }
    if (session.sequence == _maxSequence)
      throw const BleException('请求序号已用完，请重新连接');
    final sequence = ++session.sequence;
    final frame = _protocol.encodeFrame(type.value, sequence, payload);
    final pending = _Pending(
      sequence,
      type == FrameType.line ? FrameType.event : FrameType.ack,
      collectStatus: collectStatus,
    );
    session.pending = pending;
    try {
      final writing = _transport
          .write(frame)
          .timeout(const Duration(milliseconds: _gattWriteTimeoutMs));
      final timeout = Duration(milliseconds: timeoutMs);
      final response = Future.any<List<ReplyEvent>>([
        pending.aborted.future,
        if (type == FrameType.line) pending.reply.future,
        writing.then(
          (_) => type == FrameType.line
              ? pending.reply.future
              : pending.reply.future.timeout(timeout),
        ),
      ]);
      final replies = await (type == FrameType.line
          ? response.timeout(timeout)
          : response);
      final reply = replies.last;
      final wireText = reply.text.trimRight();
      if (reply.type == FrameType.error) {
        throw BleException(_DeviceErrorCode.parse(wireText).wireText);
      }
      final expected = switch (type) {
        FrameType.begin || FrameType.cancel => 'OK',
        FrameType.data => 'OFFSET=$nextOffset',
        FrameType.end => 'READY',
        FrameType.start => 'STARTED',
        _ => null,
      };
      if (expected != null && wireText != expected) {
        throw BleException('期望 $expected，收到 $wireText');
      }
      return replies;
    } finally {
      session.pending = null;
    }
  }

  /// 结束意外掉线的 session，丢弃旧缓冲、终止请求并通知状态订阅者。
  void _linkLost(_Session session) {
    if (!identical(session, _session)) return;
    _session = null;
    const error = BleDisconnectedException();
    session.linkLost.completeError(error);
    session.fail(error);
    _setState(BleConnectionState.disconnected);
  }

  /// 将 session 收到的 fragment 字节解析并分发给请求和事件流。
  void _receive(_Session session, Uint8List fragment) {
    if (!identical(session, _session)) return;
    final buffer = session.buffer;
    if (buffer == null) return;
    try {
      for (final frame in buffer.feed(fragment)) {
        if (frame.sequence == 0) {
          _events.add(NotificationEvent(frame.text));
          if (!session.active.isCompleted &&
              frame.text.trimRight() == _activeText) {
            session.active.complete();
          }
          continue;
        }
        final event = ReplyEvent(
          type: frame.type,
          sequence: frame.sequence,
          text: frame.text,
        );
        _events.add(event);
        session.pending?.add(event);
      }
    } on BleException catch (error) {
      session.fail(error);
      _setState(BleConnectionState.failed);
      _events.addError(error);
    }
  }

  /// 发布不同于当前值的新连接状态 state。
  void _setState(BleConnectionState state) {
    if (_state == state) return;
    _state = state;
    _states.add(state);
  }
}

/// 单次连接的协议状态。
final class _Session {
  /// 创建会话，预先接收握手期间的异常。
  _Session() {
    active.future.ignore();
    linkLost.future.ignore();
  }

  /// 当前连接的接收缓冲。
  NotificationBuffer? buffer = NotificationBuffer();

  /// 设备就绪通知的等待结果。
  final active = Completer<void>();

  /// 传输初始化期间也可到达的掉线异常。
  final linkLost = Completer<Never>();

  /// 当前连接已用的最后一个序号。
  int sequence = 0;

  /// 是否正在上传文件。
  bool uploading = false;

  /// 导致会话停止的异常。
  BleException? failure;

  /// 当前等待的回执。
  _Pending? pending;

  /// 将 error 送给仍在等待握手或回执的调用方。
  void fail(BleException error) {
    failure = error;
    buffer = null;
    if (!active.isCompleted) active.completeError(error);
    final request = pending;
    if (request != null && !request.aborted.isCompleted) {
      request.aborted.completeError(error);
      if (!request.reply.isCompleted) request.reply.completeError(error);
    }
  }
}

/// 一个已登记的在途请求。
final class _Pending {
  /// 保存请求 sequence、预期回执 type 和是否 collectStatus 收集多帧状态。
  _Pending(this.sequence, this.type, {required this.collectStatus}) {
    reply.future.ignore();
    aborted.future.ignore();
  }

  /// 请求序号。
  final int sequence;

  /// 预期成功的回执类型。
  final FrameType type;

  /// 是否等待状态末帧后结束。
  final bool collectStatus;

  /// 按顺序收集的成功回执。
  final _replies = <ReplyEvent>[];

  /// 匹配的完整回执，或设备的错误帧。
  final reply = Completer<List<ReplyEvent>>();

  /// 传输中断时完成的异常结果。
  final aborted = Completer<Never>();

  /// 接收与请求匹配的 event，收齐预期回复或收到错误帧时结束等待。
  void add(ReplyEvent event) {
    if (reply.isCompleted || event.sequence != sequence) return;
    if (event.type == FrameType.error) {
      reply.complete([event]);
    } else if (event.type == type) {
      _replies.add(event);
      if (!collectStatus || event.text.startsWith('V=')) {
        reply.complete(_replies);
      }
    }
  }
}

/// Phase 1 提供的产品命令。
enum _LineCommand {
  /// 查询状态。
  status('STATUS'),

  /// 使能 XYZ 轴。
  enableAxes('EN1'),

  /// 请求全部停机。
  stop('STOP');

  const _LineCommand(this.text);

  /// LINE 帧中的命令原文。
  final String text;
}

/// 设备 ERROR 帧中定义的错误码。
enum _DeviceErrorCode {
  type('TYPE'),
  lineFormat('LINE_FORMAT'),
  beginFormat('BEGIN_FORMAT'),
  dataFormat('DATA_FORMAT'),
  endFormat('END_FORMAT'),
  startFormat('START_FORMAT'),
  cancelFormat('CANCEL_FORMAT'),
  busy('BUSY'),
  disabled('DISABLED'),
  notReady('NOT_READY'),
  noUpload('NO_UPLOAD'),
  size('SIZE'),
  offset('OFFSET'),
  fileCrcOrSize('FILE_CRC_OR_SIZE'),
  invalidFile('INVALID_FILE'),
  space('SPACE'),
  storage('STORAGE');

  const _DeviceErrorCode(this.wireText);

  /// 错误码在载荷中的写法。
  final String wireText;

  /// 将 text 载荷转为协议错误码。未知载荷抛 BleException 并列出合法值。
  static _DeviceErrorCode parse(String text) {
    for (final code in values) {
      if (code.wireText == text) return code;
    }
    final legal = values.map((code) => code.wireText).join('、');
    throw BleException('ERROR code 未知：$text；合法值为 $legal');
  }
}

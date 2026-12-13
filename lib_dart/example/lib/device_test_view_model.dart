import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter_blue_plus/flutter_blue_plus.dart'
    show ErrorPlatform, FbpErrorCode, FlutterBluePlusException, License;
import 'package:rela_bluetooth_protocol/rela_bluetooth_protocol.dart';

import 'device_scan.dart';
import 'log_entry.dart';

/// 单次连接使用的协议服务及其 MTU 读数。
typedef DeviceConnection = ({
  BleService service,
  int Function() readMtu,
  Stream<int> mtuChanges,
});

/// 根据扫描结果与调用方选择的 license 创建连接。
typedef DeviceConnectionFactory = DeviceConnection Function(
  ScanDevice device,
  License license,
);

enum _Operation { connect, disconnect, command, chooseFile, upload }

/// 联调页面的扫描、连接、命令、文件与日志状态。
final class DeviceTestViewModel extends ChangeNotifier {
  /// 使用 scan 扫描、createConnection 建立连接、pickFile 选择文件。
  /// logLimit 是保留的最大日志条数，now 提供本地日志时间。
  DeviceTestViewModel({
    required DeviceScan scan,
    required DeviceConnectionFactory createConnection,
    required Future<XFile?> Function() pickFile,
    int logLimit = 2000,
    DateTime Function()? now,
  }) : _scan = scan,
       _createConnection = createConnection,
       _pickFile = pickFile,
       _logLimit = logLimit,
       _now = now ?? DateTime.now {
    if (logLimit < 1) throw ArgumentError.value(logLimit, 'logLimit');
  }

  static const _fileLimit = 262144;
  final DeviceScan _scan;
  final DeviceConnectionFactory _createConnection;
  final Future<XFile?> Function() _pickFile;
  final int _logLimit;
  final DateTime Function() _now;
  final _logs = ListQueue<LogEntry>();

  DeviceConnection? _connection;
  StreamSubscription<BleConnectionState>? _states;
  StreamSubscription<BleEvent>? _events;
  StreamSubscription<int>? _mtuChanges;
  _Operation? _operation;
  bool _disposed = false;
  bool _scanning = false;
  bool _stoppingScan = false;
  int _stopRequests = 0;
  bool _uploading = false;
  bool _cancelUpload = false;
  List<ScanDevice> _devices = const [];
  ScanDevice? _device;
  License? _license;
  BleConnectionState _state = BleConnectionState.disconnected;
  Duration? _connectDuration;
  List<String> _statusLines = const [];
  String? _error;
  String? _fileName;
  int? _fileLength;
  Uint8List? _file;
  int _uploaded = 0;
  int _uploadTotal = 0;

  /// 当前扫描结果。
  List<ScanDevice> get devices => _devices;

  /// 当前选择的设备。
  ScanDevice? get device => _device;

  /// 使用者选择的 FlutterBluePlus 许可。
  License? get license => _license;

  /// BLE Service 发布的连接状态。
  BleConnectionState get state => _state;

  /// 是否正在建立连接。
  bool get connecting => _operation == _Operation.connect;

  /// 最近一次尝试连接耗时。
  Duration? get connectDuration => _connectDuration;

  /// 连接后的当前 ATT MTU。
  int? get mtu => canStop ? _connection?.readMtu() : null;

  /// 最近一次成功查询返回的原文。
  List<String> get statusLines => _statusLines;

  /// 最近一次失败的类型及原文。
  String? get error => _error;

  /// 当前选择的文件名称。
  String? get fileName => _fileName;

  /// 当前选择的文件字节数。
  int? get fileLength => _fileLength;

  /// 本次上传已被设备确认的字节数。
  int get uploaded => _uploaded;

  /// 本次上传的总字节数。
  int get uploadTotal => _uploadTotal;

  /// 当前是否允许扫描。
  bool get canScan => _idle && !canStop && _connection == null;

  /// 当前是否有可停止的扫描。
  bool get canStopScan => _scanning && !_stoppingScan;

  /// 当前是否允许选择设备或许可。
  bool get canSelect => _operation == null && _connection == null;

  /// 当前是否可连接选中的设备。
  bool get canConnect => canScan && _device != null && _license != null;

  /// 当前是否允许主动断开会话。
  bool get canDisconnect => _idle && _connection != null;

  /// 当前是否允许发送一般命令。
  bool get canCommand => _idle && canStop;

  /// 是否已连接并可请求停机。
  bool get canStop => _state == BleConnectionState.connected;

  /// 当前是否允许选择文件。
  bool get canPickFile => _idle;

  /// 当前是否有可上传的文件与连接。
  bool get canUpload => canCommand && _file != null;

  /// 当前上传是否尚可请求取消。
  bool get canCancelUpload => _uploading && !_cancelUpload;

  /// 按时间顺序返回保留的日志条目。
  List<LogEntry> get logs => List.unmodifiable(_logs);

  /// 判断扫描与 BLE 操作是否均空闲。
  bool get _idle =>
      _operation == null && !_scanning && !_stoppingScan && _stopRequests == 0;

  /// 开始扫描，在结束或失败时返回。
  Future<void> scan() async {
    if (!canScan) return;
    _scanning = true;
    _device = null;
    _devices = const [];
    _error = null;
    _log(LogKind.operation, '开始扫描 RELA');
    try {
      await _scan.scan((items) {
        _devices = List.unmodifiable(items);
        final selectedId = _device?.id;
        _device = items.where((item) => item.id == selectedId).firstOrNull;
        _changed();
      });
      _log(LogKind.operation, '扫描结束：${_devices.length} 台设备');
    } catch (error) {
      _report(error);
    } finally {
      _scanning = false;
      _changed();
    }
  }

  /// 请求停止扫描，返回停止处理结果。
  Future<void> stopScan() async {
    if (!canStopScan) return;
    _stoppingScan = true;
    _log(LogKind.operation, '请求停止扫描');
    try {
      await _scan.stop();
    } catch (error) {
      _report(error);
    } finally {
      _stoppingScan = false;
      _changed();
    }
  }

  /// 记录选中的设备 device；null 表示取消选择。
  void selectDevice(ScanDevice? device) {
    if (!canSelect) return;
    _device = device;
    _changed();
  }

  /// 记录使用者选中的 license；null 表示尚未选择。
  void selectLicense(License? license) {
    if (!canSelect) return;
    _license = license;
    _changed();
  }

  /// 建立所选设备的连接，在握手结束或失败时返回。
  Future<void> connect() async {
    final device = _device;
    final license = _license;
    if (!canConnect || device == null || license == null) return;
    final watch = Stopwatch()..start();
    _connectDuration = null;
    _state = BleConnectionState.disconnected;
    _statusLines = const [];
    await _run(_Operation.connect, '连接 ${device.id}', () async {
      DeviceConnection? connection;
      try {
        await _forgetConnection();
        if (_disposed) return;
        connection = _createConnection(device, license);
        _connection = connection;
        _states = connection.service.connectionState.listen(_onState);
        _events = connection.service.events.listen(_onEvent, onError: _report);
        _mtuChanges = connection.mtuChanges.listen(
          (_) => _changed(),
          onError: _report,
        );
        await connection.service.connect();
        final state = await connection.service.connectionState.first;
        if (_connection != connection ||
            state != BleConnectionState.connected) {
          throw const BleDisconnectedException();
        }
        _state = state;
        _log(LogKind.operation, '连接完成，MTU ${connection.readMtu()}');
      } catch (error) {
        _state = error is BleDisconnectedException
            ? BleConnectionState.disconnected
            : BleConnectionState.failed;
        await _forgetConnection();
        rethrow;
      } finally {
        _connectDuration = watch.elapsed;
        if (_disposed) await _close(connection);
      }
    });
  }

  /// 断开当前会话，在底层断开操作结束后返回。
  Future<void> disconnect() async {
    final connection = _connection;
    if (!canDisconnect || connection == null) return;
    await _run(_Operation.disconnect, '主动断开', () async {
      await connection.service.disconnect();
      _state = BleConnectionState.disconnected;
      await _forgetConnection();
    });
  }

  /// 查询设备状态，保存按到达顺序返回的原文。
  Future<void> queryStatus() => _command('查询状态', (service) async {
    _statusLines = List.unmodifiable(await service.queryStatus());
  });

  /// 使能电机轴，返回操作处理结果。由调用方先确认工作区安全。
  Future<void> enableAxes() =>
      _command('使能轴', (service) => service.enableAxes());

  /// 启动设备上的任务，返回操作处理结果。由调用方先确认工作区安全。
  Future<void> startTask() =>
      _command('启动任务', (service) => service.startTask());

  /// 结束设备端任务或上传会话，返回操作处理结果。
  Future<void> cancelTask() =>
      _command('取消设备任务', (service) => service.cancelTask());

  /// 立即请求停机，记录设备受理回执或当前请求冲突。
  Future<void> stop() async {
    final connection = _connection;
    if (!canStop || connection == null) return;
    _stopRequests++;
    _error = null;
    _log(LogKind.operation, '请求停机');
    try {
      await connection.service.stop();
    } catch (error) {
      _report(error);
    } finally {
      _stopRequests--;
      _changed();
    }
  }

  /// 打开文件选择器，校验并读取可上传的 GCode 文件。
  Future<void> chooseFile() async {
    if (!canPickFile) return;
    await _run(_Operation.chooseFile, '选择 GCode 文件', () async {
      final file = await _pickFile();
      if (file == null) return;
      _file = null;
      _fileName = file.name;
      _fileLength = null;
      _uploaded = 0;
      _uploadTotal = 0;
      final length = await file.length();
      _fileLength = length;
      if (length < 1 || length > _fileLimit) {
        throw ArgumentError('文件须为 1 至 $_fileLimit 字节（当前 $length 字节）。');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final part in file.openRead(0, length)) {
        bytes.add(part);
      }
      if (bytes.length != length || await file.length() != length) {
        throw StateError('文件长度已改变，请重新选择。');
      }
      _file = bytes.takeBytes();
      _log(LogKind.operation, '${file.name}：$length 字节');
    });
  }

  /// 上传已校验的文件，显示确认进度并记录上传结果。
  Future<void> upload() async {
    final connection = _connection;
    final file = _file;
    if (!canUpload || file == null || connection == null) return;
    _uploaded = 0;
    _uploadTotal = file.length;
    _cancelUpload = false;
    _uploading = true;
    await _run(_Operation.upload, '开始上传', () async {
      final watch = Stopwatch()..start();
      var started = false;
      var frames = 0;
      var complete = false;
      try {
        complete = await connection.service.uploadFile(file, (current, total) {
          started = true;
          if (current > _uploaded) frames++;
          _uploaded = current;
          _uploadTotal = total;
          _changed();
        }, () => _cancelUpload);
      } finally {
        watch.stop();
        _uploading = false;
        final elapsed = watch.elapsed;
        final seconds = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
        final rate = seconds == 0 ? 0 : _uploaded / seconds;
        _log(
          LogKind.operation,
          '上传统计：${elapsed.inMilliseconds} ms，'
          '${rate.toStringAsFixed(1)} 字节/秒，DATA $frames 帧',
        );
      }
      if (!complete) {
        _log(LogKind.operation, '取消第 1 步：uploadFile() 返回 false，本地已停止');
        if (started) {
          _log(LogKind.operation, '取消第 2 步：调用 cancelTask() 结束设备会话');
          await connection.service.cancelTask();
          _log(LogKind.operation, '取消第 2 步完成：设备已确认');
        }
      }
    });
  }

  /// 设置取消标记，等待当前数据块结束后停止本地上传。
  void requestUploadCancel() {
    if (!canCancelUpload) return;
    _cancelUpload = true;
    _log(LogKind.operation, '已请求取消上传，等待在途帧结束');
  }

  /// 按时间顺序返回全部保留日志的纯文本。
  String copyLogText() => _logs.map((entry) => entry.toPlainText()).join('\n');

  /// 清空当前日志。
  void clearLogs() {
    _logs.clear();
    _changed();
  }

  /// 释放页面使用的扫描、连接与订阅。
  @override
  void dispose() {
    _disposed = true;
    _cancelUpload = true;
    final connection = _connection;
    if (!connecting && _operation != _Operation.disconnect)
      unawaited(_close(connection));
    if (_scanning) unawaited(_scan.stop().catchError((Object _) {}));
    unawaited(_forgetConnection());
    super.dispose();
  }

  /// 执行由 label 标记的 command，在命令处理结束后返回。
  Future<void> _command(
    String label,
    Future<void> Function(BleService) command,
  ) async {
    final connection = _connection;
    if (!canCommand || connection == null) return;
    await _run(_Operation.command, label, () => command(connection.service));
  }

  /// 执行 operation 对应的 action，记录 label 与异常，在完成后解锁。
  Future<void> _run(
    _Operation operation,
    String label,
    Future<void> Function() action,
  ) async {
    _operation = operation;
    _error = null;
    _log(LogKind.operation, label);
    try {
      await action();
    } catch (error) {
      _report(error);
    } finally {
      _operation = null;
      _changed();
    }
  }

  /// 发布新连接状态 state，并记录意外掉线。
  void _onState(BleConnectionState state) {
    final previous = _state;
    _state = state;
    if (state == BleConnectionState.disconnected &&
        _operation != _Operation.disconnect &&
        (previous == BleConnectionState.connected ||
            previous == BleConnectionState.failed)) {
      _log(LogKind.error, '意外掉线（未自动重连）');
      _connection = null;
    }
    _changed();
  }

  /// 按来源记录回执或主动通知 event。
  void _onEvent(BleEvent event) {
    switch (event) {
      case ReplyEvent(:final text, :final type, :final sequence):
        _log(LogKind.reply, text, type: type, sequence: sequence);
      case NotificationEvent(:final text):
        _log(LogKind.notification, text, type: FrameType.event);
    }
  }

  /// 按类型展示 error 并写入日志。
  void _report(Object error) {
    if (error is BleDisconnectedException && canStop) {
      _onState(BleConnectionState.disconnected);
    }
    final description = switch (error) {
      BleDisconnectedException(:final message) =>
        'BleDisconnectedException: $message',
      BleException(:final message) => 'BleException: $message',
      TimeoutException() =>
        'TimeoutException: ${error.message ?? '等待设备或系统响应超时'}',
      FlutterBluePlusException(platform: ErrorPlatform.fbp, :final code)
          when code == FbpErrorCode.timeout.index =>
        'TimeoutException: $error',
      _ => '${error.runtimeType}: $error',
    };
    _error = description;
    _log(LogKind.error, description);
  }

  /// 保留 kind、text 及可选的 type、sequence，满额时移除最旧条目。
  void _log(LogKind kind, String text, {FrameType? type, int? sequence}) {
    if (_logs.length == _logLimit) _logs.removeFirst();
    _logs.add(LogEntry(_now(), kind, text, type: type, sequence: sequence));
    _changed();
  }

  /// 移除会话引用并取消订阅，返回清理结果。
  Future<void> _forgetConnection() async {
    _connection = null;
    final states = _states;
    final events = _events;
    final mtu = _mtuChanges;
    _states = null;
    _events = null;
    _mtuChanges = null;
    await Future.wait([
      if (states != null) states.cancel(),
      if (events != null) events.cancel(),
      if (mtu != null) mtu.cancel(),
    ]);
  }

  /// 尝试关闭退出页面时的 connection。
  Future<void> _close(DeviceConnection? connection) async {
    try {
      await connection?.service.disconnect();
    } catch (_) {
      // 页面已退出。
    }
  }

  /// 在页面仍存活时发布状态变化。
  void _changed() {
    if (!_disposed) notifyListeners();
  }
}

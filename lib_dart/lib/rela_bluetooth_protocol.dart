/// RELA 蓝牙通信协议和 Service 公共接口。
library;

export 'ble_protocol.dart';
export 'ble_service.dart';
export 'ble_transport.dart';
export 'flutter_ble_transport.dart' show FlutterBleTransport;
export 'models/ble_models.dart'
    show
        BleConnectionState,
        BleDisconnectedException,
        BleEvent,
        BleException,
        DecodedFrame,
        FrameType,
        NotificationEvent,
        ReplyEvent;

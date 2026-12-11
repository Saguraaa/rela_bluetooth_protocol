# BLE Service Phase 1 v2.1 验收记录

验收日期为 2026 年 12 月 11 日。验收范围为 `lib_dart/` 中的协议、Service 和 GATT 适配器。测试使用模拟设备。

| 验收项 | 结果 |
| --- | --- |
| 连接握手 | 通过。零序号 `OK BLE ACTIVE` 到达后才允许写入；等待就绪满 12 秒会释放连接。 |
| 产品命令 | 通过。`queryStatus()` 在总计 5 秒内按序收齐同序号原文至 `V=`，不把 `V_G0_BLOCK=` 当作末帧。先收到末帧或 ERROR 时可立即返回结果。`enableAxes()` 与 `stop()` 校验同序号回复，失败时保留原文。包不提供任意 LINE 发送方法。 |
| 上传与超时 | 通过。模拟设备接收并重组 1 KiB 文件，核对 CRC、各块偏移、序号与进度。ACK 偏移错误时停止发送。BEGIN/END 回执超时为 5 秒，DATA 为 10 秒，超时无重发。 |
| 两步取消 | 通过。帧间取消使本地上传返回 `false`，在途时拒绝 `cancelTask()`。模拟设备在收到 CANCEL 并返回 `OK` 后允许再次上传。 |
| 意外掉线 | 通过。DATA 写入或回执在途时立即抛 `BleDisconnectedException`。空闲掉线推送 `BleConnectionState.disconnected`、清空接收缓冲，重连后从序号 1 恢复，旧连接回调不会影响新连接。初始化尚未完成时掉线也可以立即重连。 |
| START、CANCEL 和 ERROR | 通过。任务控制要求同序号且文本相符的 ACK，设备 ERROR 转为 `BleException`。停机请求回执仅表示已受理。 |
| 编解码与接收缓冲 | 通过。CRC-32 验证向量为 `0xb512d9d6`。覆盖跨通知拼帧、CRC 错误、显式断开和重连。 |
| GATT 适配 | 通过。验证 RELA 特征选择、先登记回调再启用通知、8 秒有响应写入，以及意外与主动断开时的监听清理。主动断开不会发出掉线回调。写入先报告链路断开时也只通知一次。 |
| 测试 | `dart test` 通过 20 项。Flutter 全套通过 22 项，含指南编号 01–15 的全部核心用例，无跳过。 |
| 静态分析与格式 | Dart and Flutter 插件返回 `No errors`，`dart analyze lib test` 返回 `No issues found!`。格式检查覆盖 9 个文件，0 个需改。 |

## 测试运行方式

`test/flutter_ble_transport_checks.dart` 须用 `flutter test` 运行。显式使用 `dart test` 运行该文件时，测试加载因 `dart:ui` 不可用而失败；`flutter_test` 需要 Flutter 引擎。保留 `_checks.dart` 文件名，避免普通 `dart test` 自动发现后加载失败。Flutter 全套命令显式包含该文件，比纯 Dart 多 2 项 GATT 适配器用例。

## 覆盖率

来自 Flutter 全套模拟测试生成的 `coverage/lcov.info`。有效行取 `LH` 和 `LF`，分支按 `BRDA` 统计。

| 源文件 | 行命中 | 分支命中 |
| --- | ---: | ---: |
| `lib/ble_protocol.dart` | 60 / 60 | 26 / 26 |
| `lib/models/ble_models.dart` | 11 / 13 | 10 / 11 |
| `lib/ble_service.dart` | 182 / 186 | 72 / 84 |
| `lib/flutter_ble_transport.dart` | 61 / 61 | 29 / 33 |
| **整包** | **314 / 320（98.12%）** | **137 / 154（88.96%）** |

`flutter_blue_plus` 固定为 2.3.16，只有 GATT 适配器引用该库。CRC-32 使用包内实现。

Phase 1 模拟验收通过。未发现可连接的 RELA 应用，热重载和应用级运行检查未执行。真机验证留待后续集成阶段。

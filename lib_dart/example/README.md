# RELA 蓝牙真机联调

**安全：执行记录表第 9、10 步前，清空工作区，让人员留在电源或物理急停旁，先确认第 8 步能生效。第 10 步只使用很小、执行时间很短的 GCode。** BLE 停机回执仅表示设备已受理请求，不代表机器已经停止。BLE 忙碌或断线时，立即使用物理急停或切断电源；不要等待软件回应。

## 启动

在 `lib_dart/example/` 中执行：

```sh
flutter pub get
flutter devices
flutter run -d <设备ID>
```

1. 打开蓝牙，允许应用所需权限，点击「扫描 RELA」。按 RELA 的服务 UUID 或广播名 `RELA` 查找设备；10 秒后自动结束，也可手动停止。
2. 核对设备标识，选择设备以及自己实际持有的 FlutterBluePlus 2.x 许可，再点击「连接」。示例不默认选许可；不确定时，请先核对 `flutter_blue_plus` 的 `LICENSE`。
3. 连接后可查询状态、上传 1–262144 字节的 GCode 或发出设备命令。命令不会自动重试，掉线不会自动重连。日志保留最新 2000 条，可复制纯文本。
4. 「取消上传」先等待 `uploadFile()` 返回 `false`。如果设备已确认开始上传，示例再调用 `cancelTask()` 结束设备端会话；两步分别记录。若第二步失败，查看错误，确认设备仍连接后可手动「取消设备任务」。
5. 「立即停机」连接后始终可点。若 Service 因在途请求拒绝，示例会显示异常，不绕过串行限制。切勿将此按钮作为唯一急停手段。

## 平台与权限

| 平台 | 说明 |
|---|---|
| Android（主要联调平台） | Android 12 及以上需授权「附近设备」（`BLUETOOTH_SCAN` / `BLUETOOTH_CONNECT`）。Android 11 及以下扫描需定位权限并开启系统定位；示例不使用扫描结果定位。 |
| iOS | 允许系统蓝牙权限；真机运行需要配置 Xcode 签名。 |
| macOS | 允许系统蓝牙权限；已配置蓝牙和用户选中文件的沙盒只读权限。 |
| Windows | 使用传递依赖 `flutter_blue_plus_winrt` 0.0.23；需蓝牙适配器，设备行为需另行记录。 |

本地检查（不连接设备）：

```sh
flutter test --coverage --branch-coverage
flutter analyze
dart format --output=none --set-exit-if-changed lib test
flutter build apk --debug
flutter build windows --debug
```

## 真机联调记录（由开发者填写）

| 步骤 | 操作 | 预期 | 实际 / 日志摘录 |
|---|---|---|---|
| 1 | 扫描并连接 | 收到 `OK BLE ACTIVE`，状态 connected，记录 MTU | |
| 2 | `queryStatus()` | 收到 GCODE= … V= 各行，与协议文档字段一致 | |
| 3 | 上传约 1 KB 文件 | `READY`，记录耗时与速率 | |
| 4 | 上传约 50–200 KB 文件 | `READY`，记录耗时与速率 | |
| 5 | 上传中取消，再 `cancelTask()`，再上传 | 第二次上传不出现 `BUSY` | |
| 6 | 空闲时关闭设备电源 | 状态 disconnected，重连后命令恢复 | |
| 7 | 上传中关闭设备电源或远离 | 抛 `BleDisconnectedException` | |
| 8 | `stop()` | `STOP ALL requested` | |
| 9 | `enableAxes()` | `OK EN1` | |
| 10 | 上传极小 GCode 后 `startTask()` | `STARTED`，之后收到 `JOB DONE`；记录执行中与完成后 `queryStatus()` 的 `GCODE=` 行 | |

第 10 步的 `GCODE=` 日志用于确认「任务运行中／已完成」的字段含义，供主仓库后续接入任务队列。

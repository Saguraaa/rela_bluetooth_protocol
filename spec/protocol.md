# RELA 蓝牙通信协议

本协议定义上位机与下位机之间通过 BLE 传输 G 代码文件和控制命令的方式。

## 物理层

- **BLE GATT 服务**：`6e400001-b5a3-f393-e0a9-e50e24dcca9e`
- **RX 特征**（上位机写）：`6e400002-b5a3-f393-e0a9-e50e24dcca9e`（可写）
- **TX 特征**（下位机回复）：`6e400003-b5a3-f393-e0a9-e50e24dcca9e`（可通知）

连接流程：
1. 订阅 TX 特征
2. 等待下位机发送 `OK BLE ACTIVE`（EVENT 类型，`0x22`）
3. 开始向 RX 写入命令

写入与通知规则：

- **RX 写入原子性**：一次写入必须恰好是一完整帧，不支持跨写入拼帧，也不支持一次写入多帧。
- **TX 分帧接收**：一帧可跨多条通知。按通知顺序追加到缓冲区，先读满 7 字节帧头，再取满 `11 + length` 字节校验、解码；一个连接只维护一份接收缓冲区，断开后清空。帧中没有同步标记，若收到无效帧头或 CRC 错误，不应猜测边界，建议重新连接。
- **GATT 写入成功语义**：只表示帧已入接收队列。未取得控制权、帧过长、长度或帧 CRC 错误、接收队列已满等在 GATT 层失败，不会另发协议 ERROR。
- **控制权**：订阅成功不等于已取得控制权。BLE 控制权不是身份认证，本协议只适用于受控联调环境。

## 帧格式

每帧结构（所有多字节整数使用小端序）：

```
┌─────────┬──────────┬─────────────┬───────────┬─────────┐
│ 类型    │ 序号     │ 载荷长度    │ 载荷      │ CRC32   │
│ 1 字节  │ 4 字节   │ 2 字节      │ 变长      │ 4 字节  │
└─────────┴──────────┴─────────────┴───────────┴─────────┘
```

**CRC32** 计算范围：从类型字节起到载荷结束，不包含 CRC32 字段本身。使用 IEEE CRC32 算法（与 Python `zlib.crc32` 一致）。

**序号**：请求序号，上位机使用非零序号，同一连接内递增；用于关联回执，不是文件偏移，也不提供去重。

## 传输限制

- **RX 有效载荷上限**：`min(128, ATT_MTU - 14)` 字节
  - 默认 MTU 23 时，有效载荷最大 9 字节
  - DATA 类型另减 4 字节（用于偏移量），实际最大 5 字节
  - 文件上传应使用更大的 MTU（协商至 512+ 推荐）
- **TX 有效载荷上限**：767 字节，可跨多个通知分割
- **文件大小上限**：256 KiB
- **单行最大长度**：127 字节

## 命令类型

| 类型值 | 命令名 | 载荷 | 下位机成功回执 | 说明 |
| --- | --- | --- | --- | --- |
| `0x01` | LINE | ASCII 文本（不带换行） | EVENT（回显请求序号），部分命令多条 | 单行命令或查询，例如 `STATUS` |
| `0x10` | BEGIN | 文件大小(u32 LE) + 文件CRC32(u32 LE) | ACK，文本 `OK` | 开始文件上传，删除旧任务 |
| `0x11` | DATA | 偏移量(u32 LE) + 文件字节 | ACK，文本 `OFFSET=<下一偏移>` | 文件数据块，从偏移 0 开始 |
| `0x12` | END | （空） | ACK，文本 `READY` | 文件上传完成，校验并保存，不自动启动 |
| `0x13` | START | （空） | ACK，文本 `STARTED` | 启动已保存的任务，需设备空闲且使能 |
| `0x14` | CANCEL | （空） | ACK，文本 `OK` | 中止上传或运行，请求停机 |
| `0x20` | ACK | ASCII 文本结果（`OK` / `OFFSET=<偏移>` / `READY` / `STARTED`） | （N/A） | 文件协议的成功结果；请求序号在帧头，不在载荷 |
| `0x21` | ERROR | ASCII 错误码 | （N/A） | 拒绝原因或 LINE 格式错误；请求序号在帧头 |
| `0x22` | EVENT | ASCII 文本 | （N/A） | 命令回复回显请求序号；主动通知序号为 0 |

上位机对 `BEGIN`/`DATA`/`END`/`START`/`CANCEL` 只等待单条 ACK（或 ERROR），文本即回执结果；`LINE` 等待 EVENT（或 ERROR）。所有回执的请求序号一律从帧头读取，不存在「ACK + 独立 EVENT」的双帧回执。

## 文件上传流程

1. **BEGIN**：发送文件大小和 CRC32，等待 `OK` 回复
2. **DATA**（重复）：每帧发送一块文件数据（最大 5 字节 @ MTU 23），收到 `OFFSET=<下一偏移>` 确认
3. **END**：发送上传完成信号，等待 `READY` 回复
4. **START**（可选）：若要立即启动，发送 START，等待 `STARTED`

上传中断处理：
- BLE 断开、CANCEL、超过 15 秒无有效数据或文件校验失败时，下位机删除临时文件
- 上位机需重新从 BEGIN 开始上传

## 回执帧语义

| 回执类型 | seq | 载荷及处理 |
| --- | --- | --- |
| `0x20` ACK | 回显请求序号 | 文件协议的成功结果。上位机应核对类型、序号和预期文本后再继续。 |
| `0x21` ERROR | 回显请求序号 | 文件协议的拒绝原因，或 LINE 的载荷格式错误；见下节。 |
| `0x22` EVENT | 文本命令回复回显请求序号；主动通知为 0 | STATUS、EN1 等文本回复，以及 `OK BLE ACTIVE`、`XYZ DONE`、`JOB DONE` 等主动通知。文本可能带尾部换行。 |

- `ERROR` 是帧类型，不等于文本以 `ERR` 开头。例如合法 LINE 中的未知命令返回带请求序号的 `EVENT: ERR COMMAND; HELP`；执行中的 `ERR JOB MOTION` 是序号为 0 的 `EVENT`。
- `XYZ DONE` 只表示一段完成，`JOB DONE` 才表示整份文件执行完成。
- CANCEL 可能先收到序号为 0 的停机状态文本；不要把它当成该请求的 ACK。
- LINE 中的 `BLESTOP` 是例外：它释放 BLE 控制权，确认只走 UART。
- 上位机应把序号为 0 的通知与请求回执分别处理。

## ERROR 错误码

| 载荷 | 含义 |
| --- | --- |
| `TYPE` | 不支持的请求类型 |
| `LINE_FORMAT`、`BEGIN_FORMAT`、`DATA_FORMAT`、`END_FORMAT`、`START_FORMAT`、`CANCEL_FORMAT` | 对应请求的载荷不符合格式 |
| `BUSY` | 下位机非空闲、文件任务正在运行，或已有上传会话 |
| `DISABLED` | START 时 XYZ 未使能 |
| `NOT_READY` | START 时已无法启动，例如没有可打开且校验通过的正式任务，或正在上传 |
| `NO_UPLOAD` | 发送 DATA 或 END 时没有打开的上传会话 |
| `SIZE` | 文件大小不在 1 至 262144 字节之间 |
| `OFFSET` | DATA 未使用期望偏移，或数据超出声明大小。该错误不返回当前偏移。 |
| `FILE_CRC_OR_SIZE` | END 时接收总长度或文件 CRC 不符 |
| `INVALID_FILE` | 临时文件无法通过读取校验或 G-code 预检 |
| `SPACE`、`STORAGE` | 可用空间不足或查询失败，或文件系统操作失败 |

## LINE 命令与同步回复

`<…>` 表示实际值，不是要发送或匹配的字面量。下列文本不显示固件附加的尾部换行。除 `BLESTOP` 的 UART 特例外，下列同步回复均为 EVENT，使用原请求序号。

| LINE 载荷 | 同步回复或处理 |
| --- | --- |
| `HELP` | 八条帮助文本，依次以 `All axes:`、`A:`、`V:`、`Manual motion:`、`G0`、`G1`、`G2/G3`、`XYZERO:` 开头，无统一结束帧 |
| `STATUS` | 依次返回下节列出的状态消息 |
| `STOP` | `STOP ALL requested` 或 `ERR STOP ALL request` |
| `BLESTOP` | 释放 BLE 控制权并请求停机；`OK BLESTOP; auto takeover paused` 仅走 UART |
| `EN1`、`XYZERO`、`F<步频>`、`X<步数>`、`Y<步数>`、`Z<步数>` | `OK <原命令>`，或下表中的运动拒绝文本 |
| `EN0` | `OK EN0` |
| `G0 …`、`G1 …`、`G2 …`、`G3 …` | `OK <G代码编号>` 表示入队成功，或下表中的运动拒绝文本 |
| `ASTOP`、`ACAL`、`ACLEAR`、`A<角度>` | `A queued; controller log reports result` 或 `ERR A request`；ASTOP 清除 G-code 队列时会先回 `GCODE ERROR CANCELLED BY ASTOP` |
| `VSTOP`、`VRUN`、`VF<频率>`、`VU<振幅>` | 提交成功无同步回复；提交失败回 `ERR V request <错误名>`。执行结果见异步通知，无请求序号 |
| 无法识别的非 G-code 命令 | `ERR COMMAND; HELP` |
| 上传或文件运行期间发来的其他普通命令 | `ERR JOB BUSY`；此时 `HELP`、`STATUS`、`STOP` 仍可用，`BLESTOP` 在此检查前处理 |

运动拒绝文本（仍是 EVENT）：

| 运动拒绝文本 |
| --- |
| `ERR BUSY` |
| `ERR DISABLED (EN1)` |
| `ERR MM CALIBRATION` |
| `ERR RANGE` |
| `ERR A NOT READY (CHECK ENCODER/ACAL)` |
| `ERR SYNTAX; HELP` |

`BLEON` 和 `BLEOFF` 是 UART 专用控制命令，不是 BLE 请求类型。

## STATUS 多帧回复

STATUS 命令返回多帧 EVENT，每帧以消息开头标识：

| 消息开头 | 字段或替代形式 |
| --- | --- |
| `GCODE=<状态>` | `Q CAP ACTIVE ACCEPTED DONE UI SUPPORTED F_UNIT MANUAL_F_UNIT RESULT` |
| `XYZ=<状态>` | `EN Q PLAN_HZ JOG_HZ X Y Z X_MM Y_MM Z_MM` |
| `A=<状态>` | `ENCODER DEG RPM UQ_V ENCODER_DEG A_COORD`；状态不可用时仅发 `A=STARTING` |
| `V_G0_BLOCK=<值>` | V 状态可用时发送 |
| `V=<状态>` | `READY FAULT E_HZ AMP_MV ERROR UPDATES MAX_GAP_US PERIOD_US GAP_WARN_US GAP_OVERRUNS MAX_COMPUTE_US CPU1_STARVED DONE RESULT`；V 状态不可用时跳过 `V_G0_BLOCK`，仅发 `V=STARTING` |

## 异步通知（seq=0）

下位机主动推送，序号为 0，与请求回执分开处理。

| 类别 | 所有消息或模板 |
| --- | --- |
| BLE 就绪 | `OK BLE ACTIVE` |
| 上传超时 | `ERR JOB UPLOAD TIMEOUT` |
| 文件任务 | `JOB DONE`、`ERR JOB MOTION`、`ERR JOB EXECUTION` |
| 停机请求 | `STOP ALL requested`、`ERR STOP ALL request`；例如 BLE CANCEL、UART STOP 或文件任务故障触发时 |
| G-code 队列提交失败 | `GCODE ERROR SUBMIT RESULT=<结果码>; QUEUE CLEARED` |
| XYZ 段完成或故障 | `XYZ DONE`、`ERR XYZ MOTION; XYZ OFF`、`ERR XYZ HOLD TIMEOUT; XYZ OFF`、`ERR A ALIGNMENT; XY NOT STARTED`、`ERR A TIMEOUT; XY NOT STARTED`、`ERR ARC A TRACKING; XY STOPPED` |
| A 轴故障 | `FAULT A OFF; FIX CAUSE THEN ACLEAR` |
| V 轴故障 | `FAULT V OFF; <错误名>; RESET REQUIRED` |
| V 命令结果 | `ERR V <错误名>; stop before changing V`、`OK V<频率> electrical Hz; output OFF`、`OK V RUNNING at <频率> electrical Hz`、`OK V OFF`、`OK V CONFIG; output OFF` |
| 诊断 | `WARN CPU1_IDLE_STARVED; watchdog active`、`INFO CPU1_IDLE_STARVED cleared`、`WARN V UPDATE_GAP; diagnostic only; ? for counters` |
| 输入行过长 | `ERR LINE TOO LONG; outputs stopped`，来自 UART 行事件；仅在 BLE 仍持有控制权时作为 EVENT 发送，不是 BLE LINE 格式拒绝 |

启动日志、BLE 控制权丢失日志、UART 输入队列溢出日志以及控制权切换的 UART 确认不属于 BLE 消息。

## 文件格式

上传的 G 代码文件格式：
- 支持 `G0 / G1 / G2 / G3` 运动指令（下位机现有语法）
- 忽略空行
- 忽略以 `;` 开头的整行注释
- 单行最多 127 字节
- 至少包含一条运动指令；语法通过不代表所有轨迹在当前机器状态下都能运行

示例程序参见 `rela_gcode_protocol` 仓库 `conformance/` 目录的 `.ngc` 文件。

## 超时与重试规则

- **连接初始化**（等 OK BLE ACTIVE）：12 秒
- **单行命令**（LINE）：5 秒
- **BEGIN/END**：5 秒
- **DATA**：10 秒
- **GATT 写入**：8 秒
- **超时处理**：超时直接抛异常，**不自动重发**（设备不保证序号去重）
- **重试策略**：由上位机决定是否重新连接并从 BEGIN 开始重新上传

## 重要限制

- **BLE 断开不等于停机**：设备一旦启动任务，断开蓝牙连接不会停止运行。需要独立的硬件停机手段（如固件支持的 UART `STOP` 命令）
- **无身份认证**：当前 BLE 控制权仅用于受控联调环境，不应视为生产授权机制
- **重启不自动运行**：设备重启后不会自动启动已保存的任务，需上位机明确发 START
- **序号不去重**：设备不保证重复序号只执行一次，重发相同序号的请求可能导致重复处理
- **版本**：本协议版本 0.0.1，参考下位机固件版本

## 对接样例

STATUS（seq=1）完整 RX 测试向量：

```text
01 01 00 00 00 06 00 53 54 41 54 55 53 d6 d9 12 b5
```

生成文件上传帧时，可在 `rela_gcode_protocol` 仓库根目录运行 `python XYZ_A_V/docs/ble_input_example.py <文件>`，按实际 MTU 追加 `--mtu 247`。脚本只打印，不发送。

首次启用文件功能时，构建配置须启用 `CONFIG_PARTITION_TABLE_CUSTOM=y` 并选用 `partitions.csv`，烧录时须包含新分区表。`jobs` 分区首次使用会格式化，仅保存可由上位机重传的任务文件。

## 参考实现

- 下位机 C 代码：`firmware/` 目录
- 上位机 Dart 包：`lib_dart/` 目录
- 测试工具：`rela_gcode_protocol/BLE_Test_UI/` 下的 Python 调试 GUI

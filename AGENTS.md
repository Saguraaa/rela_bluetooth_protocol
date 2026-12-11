# 蓝牙协议仓库开发约定

本仓库由上位机与下位机团队共同维护。

## 1. 协议变更

- 协议定义统一在 `spec/protocol.md`，变更需双方确认
- 相应实现代码同步更新，变更时 commit message 要说明影响范围
- 版本号在 protocol.md 顶部声明

## 2. 代码组织

- `lib_dart/`：Dart pub 包，自包含 pubspec.yaml
- `lib_dart/test/`：Dart 包内单元测试，随 `dart test` 在包内运行
- `firmware/`：下位机源码，独立构建
- `test/dart_tests/`：跨包的 Dart 集成测试；`test/firmware_tests/`：下位机固件测试

## 3. 接口稳定性

- 避免频繁改动命令类型值和帧格式
- 新增功能优先在 EVENT（`0x22`）文本中扩展，而非增加新帧类型
- 确实需要改动时，保留向后兼容性或在 protocol.md 明确升级路径

## 4. Git 规范

- 仅在协议有实质改动或修复时提交
- Commit message 一句话中文概括改动
- 文档修改、实现修改分开 commit

## 5. Dart 包规范（lib_dart/）

### 5.1 命名规范

- **文件与目录**：`lower_snake_case.dart` 和 `lower_snake_case/`
- **类与枚举**：`PascalCase`
- **函数与方法**：`lowerCamelCase`
- **常量**：`lowerCamelCase`（例 `_headerSize`），与主仓库一致
- **枚举值**：`lowerCamelCase`（例 `FrameType.line` 而非 `LINE`）
- **私有成员**：前缀 `_`

### 5.2 有限值类型

取值属于有限集合的字段（帧类型、事件类型、状态等）**必须使用 enum**，禁止用 String 存储后与字面量比较。

```dart
enum FrameType {
  line(0x01),
  begin(0x10),
  // ...
  event(0x22);
  
  final int value;
  const FrameType(this.value);
}

// 比较时用枚举
if (frame.type == FrameType.event) { ... }
```

### 5.3 注释规范

- 中文陈述句，简短直接，禁止多重否定
- 所有 public 类与方法需文档注释
- 类注释说明用途，成员分别说明含义

### 5.4 测试与验收

- 单元测试覆盖率 ≥ 80%（行与分支）
- 所有测试通过，无跳过用例
- 使用模拟设备验证，不涉及真机
- `dart analyze` 和 `dart format` 通过

## 6. 待定事项

- 下位机 C 代码的完整迁入（当前在 `rela_gcode_protocol/BLE_Test_UI/` 外）
- 大文件上传性能优化与 MTU 协商
- 错误恢复与异常断连的完整测试用例

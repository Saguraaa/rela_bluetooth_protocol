# 蓝牙协议仓库开发约定

本仓库由上位机与下位机团队共同维护。

## 1. 协议变更

- 协议定义统一在 `spec/protocol.md`，变更需双方确认
- 相应实现代码同步更新，变更时 commit message 要说明影响范围
- 版本号在 protocol.md 顶部声明

## 2. 代码组织

- `lib_dart/`：Dart pub 包，自包含 pubspec.yaml
- `firmware/`：下位机源码，独立构建
- `test/`：单元测试与集成测试分别放在 `dart_tests/` 和 `firmware_tests/`

## 3. 接口稳定性

- 避免频繁改动命令类型值和帧格式
- 新增功能优先在 EVENT（`0x22`）文本中扩展，而非增加新帧类型
- 确实需要改动时，保留向后兼容性或在 protocol.md 明确升级路径

## 4. Git 规范

- 仅在协议有实质改动或修复时提交
- Commit message 一句话中文概括改动
- 文档修改、实现修改分开 commit

## 5. 待定事项

- 下位机 C 代码的完整迁入（当前在 `rela_gcode_protocol/BLE_Test_UI/` 外）
- 大文件上传性能优化与 MTU 协商
- 错误恢复与异常断连的完整测试用例

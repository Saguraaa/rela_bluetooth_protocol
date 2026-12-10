# RELA 蓝牙协议仓库

定义上位机与下位机通过 BLE 通信的协议与实现。

## 目录

- `spec/protocol.md`：协议完整定义
- `lib_dart/`：Dart 语言实现，可作为 Flutter 应用的 pub 包引入
- `firmware/`：下位机 C 实现
- `test/`：双端测试代码
- `tools/`：检查和验证脚本

## 协作方式

上下位机共同维护本仓库。协议变更时双方同步更新文档和代码实现。

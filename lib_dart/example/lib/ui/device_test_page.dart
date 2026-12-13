import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_blue_plus/flutter_blue_plus.dart' show License;

import '../device_test_view_model.dart';
import '../log_entry.dart';

/// RELA 蓝牙联调页面。
final class DeviceTestPage extends StatelessWidget {
  /// 使用 viewModel 显示并操作当前联调会话。
  const DeviceTestPage({super.key, required this.viewModel});

  static const _expandedWidth = 840.0;

  /// 当前联调会话的状态与操作。
  final DeviceTestViewModel viewModel;

  /// 按 context 提供的约束构建操作区和日志区。
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('RELA 蓝牙联调')),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: viewModel,
        builder: (context, _) {
          final logs = viewModel.logs;
          final header = _logHeader(context, logs.isNotEmpty);
          final stop = FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: viewModel.canStop ? viewModel.stop : null,
            child: const Text('立即停机'),
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: stop,
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final controls = _controls(context);
                    final entries = SliverList.builder(
                      itemCount: logs.length,
                      itemBuilder: (context, index) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: SelectableText(logs[index].toPlainText()),
                      ),
                    );
                    if (constraints.maxWidth < _expandedWidth) {
                      return CustomScrollView(
                        key: const PageStorageKey('singlePane'),
                        slivers: [
                          SliverPadding(
                            padding: const EdgeInsets.all(16),
                            sliver: SliverToBoxAdapter(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [controls, const Divider(), header],
                              ),
                            ),
                          ),
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                            sliver: entries,
                          ),
                        ],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(
                          child: SingleChildScrollView(
                            primary: false,
                            padding: const EdgeInsets.all(16),
                            child: controls,
                          ),
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(
                          child: CustomScrollView(
                            primary: false,
                            slivers: [
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: header,
                                ),
                              ),
                              SliverPadding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  0,
                                  16,
                                  16,
                                ),
                                sliver: entries,
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    ),
  );

  /// 按 context 的主题构建设备、命令与上传操作区。
  Widget _controls(BuildContext context) {
    final vm = viewModel;
    final title = Theme.of(context).textTheme.titleMedium;
    final error = vm.error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('BLE 停机回执只表示设备已受理。请随时保持物理急停或电源可用。'),
        if (error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: SelectableText(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        const SizedBox(height: 12),
        Text('设备', style: title),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            OutlinedButton(
              onPressed: vm.canScan ? vm.scan : null,
              child: const Text('扫描 RELA'),
            ),
            OutlinedButton(
              onPressed: vm.canStopScan ? vm.stopScan : null,
              child: const Text('停止扫描'),
            ),
            OutlinedButton(
              onPressed: vm.canConnect ? vm.connect : null,
              child: const Text('连接'),
            ),
            OutlinedButton(
              onPressed: vm.canDisconnect ? vm.disconnect : null,
              child: const Text('断开'),
            ),
          ],
        ),
        if (vm.devices.isEmpty) const Text('暂无扫描结果。'),
        for (final device in vm.devices)
          ListTile(
            enabled: vm.canSelect,
            contentPadding: EdgeInsets.zero,
            selected: vm.device?.id == device.id,
            title: Text(device.name.isEmpty ? '未命名设备' : device.name),
            subtitle: Text('${device.id} · RSSI ${device.rssi} dBm'),
            trailing: vm.device?.id == device.id
                ? const Icon(Icons.check)
                : null,
            onTap: vm.canSelect ? () => vm.selectDevice(device) : null,
          ),
        DropdownButton<License>(
          isExpanded: true,
          value: vm.license,
          hint: const Text('选择实际持有的蓝牙插件许可'),
          onChanged: vm.canSelect ? vm.selectLicense : null,
          items: const [
            DropdownMenuItem(
              value: License.nonprofit,
              child: Text('Nonprofit'),
            ),
            DropdownMenuItem(
              value: License.commercial,
              child: Text('Commercial'),
            ),
          ],
        ),
        Text('状态：${vm.state.name}${vm.connecting ? '（正在连接）' : ''}'),
        if (vm.connectDuration case final duration?)
          Text('连接耗时：${duration.inMilliseconds} ms'),
        if (vm.mtu case final mtu?) Text('ATT MTU：$mtu 字节'),
        const Divider(),
        Text('命令', style: title),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            OutlinedButton(
              onPressed: vm.canCommand ? vm.queryStatus : null,
              child: const Text('查询状态'),
            ),
            OutlinedButton(
              onPressed: vm.canCommand
                  ? () => _confirm(
                      context,
                      title: '使能轴',
                      warning: '电机将上电，请确认工作区已清空。',
                      action: vm.enableAxes,
                    )
                  : null,
              child: const Text('使能轴'),
            ),
            OutlinedButton(
              onPressed: vm.canCommand
                  ? () => _confirm(
                      context,
                      title: '启动任务',
                      warning: '机器将开始运动，请确认工作区已清空。',
                      action: vm.startTask,
                    )
                  : null,
              child: const Text('启动任务'),
            ),
            OutlinedButton(
              onPressed: vm.canCommand ? vm.cancelTask : null,
              child: const Text('取消设备任务'),
            ),
          ],
        ),
        for (final line in vm.statusLines) SelectableText(escapeLine(line)),
        const Divider(),
        Text('上传 GCode', style: title),
        if (vm.fileName case final fileName?)
          Text(
            '$fileName${vm.fileLength == null ? '' : ' · ${vm.fileLength} 字节'}',
          ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            OutlinedButton(
              onPressed: vm.canPickFile ? vm.chooseFile : null,
              child: const Text('选择文件'),
            ),
            OutlinedButton(
              onPressed: vm.canUpload ? vm.upload : null,
              child: const Text('上传'),
            ),
            OutlinedButton(
              onPressed: vm.canCancelUpload ? vm.requestUploadCancel : null,
              child: const Text('取消上传'),
            ),
          ],
        ),
        if (vm.uploadTotal > 0) ...[
          Text('设备已确认：${vm.uploaded} / ${vm.uploadTotal} 字节'),
          LinearProgressIndicator(value: vm.uploaded / vm.uploadTotal),
        ],
      ],
    );
  }

  /// 按 context 的主题构建日志操作，hasLogs 表示有内容可复制或清空。
  Widget _logHeader(BuildContext context, bool hasLogs) => Wrap(
    spacing: 8,
    runSpacing: 4,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Text('联调日志', style: Theme.of(context).textTheme.titleMedium),
      OutlinedButton(
        onPressed: hasLogs ? () => _copyLogs(context) : null,
        child: const Text('复制日志'),
      ),
      OutlinedButton(
        onPressed: hasLogs ? viewModel.clearLogs : null,
        child: const Text('清空日志'),
      ),
      if (!hasLogs) const Text('尚无日志。'),
    ],
  );

  /// 在 context 内用 title 和 warning 确认动作。仅确认后执行 action。
  Future<void> _confirm(
    BuildContext context, {
    required String title,
    required String warning,
    required Future<void> Function() action,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(warning),
        actions: [
          ListenableBuilder(
            listenable: viewModel,
            builder: (context, _) => TextButton(
              onPressed: viewModel.canStop
                  ? () async {
                      Navigator.pop(context, false);
                      await viewModel.stop();
                    }
                  : null,
              child: const Text('立即停机'),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('返回'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) await action();
  }

  /// 将全部日志复制到剪贴板，并在 context 中反馈结果。
  Future<void> _copyLogs(BuildContext context) async {
    try {
      await Clipboard.setData(ClipboardData(text: viewModel.copyLogText()));
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('已复制日志')));
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('无法写入系统剪贴板')));
      }
    }
  }
}

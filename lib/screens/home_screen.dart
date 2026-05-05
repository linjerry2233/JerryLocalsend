import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../providers/app_provider.dart';
import '../models/transfer_session.dart';
import '../services/file_transfer_service.dart';
import 'receive_dialog.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  int _rightPanelTab = 0;
  final TextEditingController _chatInputController = TextEditingController();
  final ScrollController _chatScrollController = ScrollController();
  final ScrollController _logScrollController = ScrollController();
  bool _autoScrollLogs = true;
  int _prevDebugLogCount = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(() {
      context.read<AppProvider>().initialize();
    });
  }

  void _showReceiveDialog(TransferSession session) {
    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => ReceiveDialog(session: session),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {}
  }

  Future<void> _pickFiles() async {
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.any,
    );
    if (result != null && result.paths.isNotEmpty) {
      final files = result.paths.whereType<String>().toList();
      if (mounted) {
        context.read<AppProvider>().selectFiles(files);
      }
    }
  }

  void _copyToClipboard(String text, {String? label}) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${label ?? '内容'}已复制！')),
    );
  }

  void _showSettingsDialog(AppProvider app) {
    final passwordController = TextEditingController();

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('设置'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '下载目录',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      app.downloadDir ?? '未设置',
                      style: const TextStyle(fontSize: 12),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () async {
                        final result =
                            await FilePicker.platform.getDirectoryPath();
                        if (result != null && mounted) {
                          await app.setDownloadDir(result);
                          Navigator.pop(context);
                          _showSettingsDialog(app);
                        }
                      },
                      icon: const Icon(Icons.folder_open, size: 18),
                      label: const Text('选择目录'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        await app.resetDownloadDir();
                        Navigator.pop(context);
                        _showSettingsDialog(app);
                      },
                      icon: const Icon(Icons.restore, size: 18),
                      label: const Text('恢复默认'),
                    ),
                  ),
                ],
              ),
              const Divider(height: 32),
              Row(
                children: [
                  const Icon(Icons.lock, size: 18),
                  const SizedBox(width: 8),
                  const Text(
                    'IPv6 访问密码',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  if (app.hasPassword)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.green.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: const Text('已设置',
                          style: TextStyle(fontSize: 11, color: Colors.green)),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '公网 IPv6 访问时需要输入此密码',
                style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: passwordController,
                obscureText: true,
                decoration: InputDecoration(
                  hintText: '留空则不需要密码',
                  border: const OutlineInputBorder(),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.clear, size: 18),
                    onPressed: () => passwordController.clear(),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () async {
                        final password = passwordController.text.trim();
                        if (password.isEmpty) {
                          await app.clearPassword();
                        } else {
                          await app.setPassword(password);
                        }
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                                content:
                                    Text(password.isEmpty ? '已清除密码' : '密码已保存')),
                          );
                        }
                      },
                      icon: const Icon(Icons.save, size: 18),
                      label: const Text('保存密码'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: app.hasPassword
                          ? () async {
                              await app.clearPassword();
                              passwordController.clear();
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('密码已清除')),
                                );
                              }
                            }
                          : null,
                      icon: const Icon(Icons.delete, size: 18),
                      label: const Text('清除密码'),
                    ),
                  ),
                ],
              ),
              const Divider(height: 32),
              Row(
                children: [
                  const Icon(Icons.history, size: 18),
                  const SizedBox(width: 8),
                  const Text(
                    '访问日志',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.blue.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text('${app.accessLogs.length} 条',
                        style:
                            const TextStyle(fontSize: 11, color: Colors.blue)),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '记录 IPv6 访问尝试（成功/失败）',
                style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        _showAccessLogDialog(app);
                      },
                      icon: const Icon(Icons.list, size: 18),
                      label: const Text('查看日志'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: app.accessLogs.isNotEmpty
                          ? () {
                              showDialog(
                                context: context,
                                builder: (context) => AlertDialog(
                                  title: const Text('清空日志'),
                                  content: const Text('确定要清空所有访问日志吗？'),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(context),
                                      child: const Text('取消'),
                                    ),
                                    TextButton(
                                      onPressed: () {
                                        app.clearAccessLogs();
                                        Navigator.pop(context);
                                      },
                                      style: TextButton.styleFrom(
                                          foregroundColor: Colors.red),
                                      child: const Text('清空'),
                                    ),
                                  ],
                                ),
                              );
                            }
                          : null,
                      icon: const Icon(Icons.delete_sweep, size: 18),
                      label: const Text('清空日志'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  void _showAccessLogDialog(AppProvider app) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.history, size: 20),
            const SizedBox(width: 8),
            const Text('访问日志'),
            const Spacer(),
            Text('${app.accessLogs.length} 条记录',
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ],
        ),
        content: SizedBox(
          width: 500,
          height: 400,
          child: app.accessLogs.isEmpty
              ? const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.inbox_outlined, size: 48, color: Colors.grey),
                      SizedBox(height: 8),
                      Text('暂无访问记录', style: TextStyle(color: Colors.grey)),
                    ],
                  ),
                )
              : ListView.builder(
                  itemCount: app.accessLogs.length,
                  itemBuilder: (context, index) {
                    final log = app.accessLogs[index];
                    return Card(
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  log.success
                                      ? Icons.check_circle
                                      : Icons.cancel,
                                  size: 18,
                                  color:
                                      log.success ? Colors.green : Colors.red,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  _getLogTypeText(log),
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color:
                                        log.success ? Colors.green : Colors.red,
                                  ),
                                ),
                                const Spacer(),
                                Text(
                                  _formatLogTime(log.time),
                                  style: const TextStyle(
                                      fontSize: 11, color: Colors.grey),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            _buildLogRow('IP 地址', log.ip),
                            _buildLogRow('浏览器', log.browserInfo),
                            _buildLogRow('系统', log.osInfo),
                            if (log.errorMessage != null)
                              _buildLogRow('错误', log.errorMessage!,
                                  isError: true),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Widget _buildLogRow(String label, String value, {bool isError = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 60,
            child: Text(
              '$label:',
              style: TextStyle(
                fontSize: 11,
                color: Colors.grey[600],
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 12,
                color: isError ? Colors.red : null,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatLogTime(DateTime time) {
    final now = DateTime.now();
    final diff = now.difference(time);

    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
    if (diff.inHours < 24) return '${diff.inHours} 小时前';

    return '${time.month}/${time.day} ${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
  }

  void _confirmDeleteReceivedFile(AppProvider app, File file) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认删除'),
        content: Text('确定要删除文件 "${file.uri.pathSegments.last}" 吗？\n\n此操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(context);
              final result = await app.deleteReceivedFile(file);
              if (mounted) {
                String message;
                switch (result) {
                  case DeleteResult.deleted:
                    message = '文件已删除';
                    break;
                  case DeleteResult.notExist:
                    message = '文件已被删除，记录已移除';
                    break;
                  case DeleteResult.failed:
                    message = '删除失败';
                    break;
                }
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(message)),
                );
              }
            },
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('删除'),
          ),
        ],
      ),
    );
  }

  void _confirmDeleteSharedFile(AppProvider app, String displayName) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认移除'),
        content: Text('确定要移除共享文件 "$displayName" 吗？\n\n此操作不会删除原始文件，只是取消共享。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              app.removeSharedFile(displayName);
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('已取消共享')),
                );
              }
            },
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('移除'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('本地传输'),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: () {
              final app = context.read<AppProvider>();
              _showSettingsDialog(app);
            },
            tooltip: '设置',
          ),
        ],
      ),
      body: Consumer<AppProvider>(
        builder: (context, app, _) {
          if (!app.isInitialized) {
            return const Center(child: CircularProgressIndicator());
          }

          if (app.pendingSession != null) {
            Future.microtask(() {
              _showReceiveDialog(app.pendingSession!);
            });
          }

          if (app.pendingUploadRequest != null) {
            Future.microtask(() {
              _showWebUploadConfirmDialog(app, app.pendingUploadRequest!);
            });
          }

          final currentLogCount = app.debugLogs.length;
          if (_autoScrollLogs &&
              currentLogCount > _prevDebugLogCount &&
              _logScrollController.hasClients) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (_logScrollController.hasClients) {
                _logScrollController.jumpTo(0);
              }
            });
          }
          _prevDebugLogCount = currentLogCount;

          return Row(
            children: [
              SizedBox(
                width: 320,
                child: _buildLeftPanel(app),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                flex: 2,
                child: _buildRightPanel(app),
              ),
              const VerticalDivider(width: 1),
              SizedBox(
                width: 400,
                child: _buildLogPanel(app),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showWebUploadConfirmDialog(AppProvider app, WebUploadRequest request) {
    if (!mounted) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange),
            SizedBox(width: 8),
            Text('上传请求'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('来自 ${request.clientIp} 的设备请求上传以下文件：'),
            const SizedBox(height: 12),
            Container(
              constraints: const BoxConstraints(maxHeight: 200),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: request.files.length,
                itemBuilder: (context, index) {
                  final file = request.files[index];
                  final name = file['name'] ?? 'unknown';
                  final size = file['size'] ?? 0;
                  return ListTile(
                    dense: true,
                    leading: const Icon(Icons.insert_drive_file, size: 20),
                    title: Text(name, style: const TextStyle(fontSize: 13)),
                    subtitle: Text(_formatFileSize(size),
                        style: const TextStyle(fontSize: 11)),
                  );
                },
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              '是否允许接收这些文件？',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              app.rejectWebUpload();
            },
            child: const Text('拒绝'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              app.acceptWebUpload();
            },
            child: const Text('允许'),
          ),
        ],
      ),
    );
  }

  Widget _buildLeftPanel(AppProvider app) {
    final serverAddress = app.serverAddress;
    final serverAddressIPv6 = app.serverAddressIPv6;
    final localIp = app.discoveryService.localIp;
    final localIpIPv6 = app.localIpIPv6;

    return Container(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildConnectionCard(
                serverAddress, serverAddressIPv6, localIp, localIpIPv6),
            const SizedBox(height: 16),
            _buildActionButtons(app),
            if (app.selectedFiles.isNotEmpty) ...[
              const SizedBox(height: 16),
              _buildSelectedFiles(app),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildConnectionCard(String? serverAddress, String? serverAddressIPv6,
      String? localIp, String? localIpIPv6) {
    return Card(
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            const Icon(Icons.wifi, size: 36, color: Colors.blue),
            const SizedBox(height: 12),
            const Text(
              '扫描二维码连接',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            _buildQRCodeItem(
              title: 'IPv4',
              address: serverAddress,
              localIp: localIp,
              color: Colors.blue,
            ),
            if (serverAddressIPv6 != null && localIpIPv6 != null) ...[
              const SizedBox(height: 16),
              _buildQRCodeItem(
                title: 'IPv6',
                address: serverAddressIPv6,
                localIp: localIpIPv6,
                color: Colors.green,
                isIPv6: true,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildQRCodeItem({
    required String title,
    required String? address,
    required String? localIp,
    required Color color,
    bool isIPv6 = false,
  }) {
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            title,
            style: TextStyle(
              fontSize: 11,
              color: color,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        const SizedBox(height: 8),
        if (address != null) ...[
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
            ),
            child: QrImageView(
              data: address,
              version: QrVersions.auto,
              size: 120,
              backgroundColor: Colors.white,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            constraints: const BoxConstraints(maxWidth: 130),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    isIPv6 && localIp != null && localIp.length > 15
                        ? '${localIp.substring(0, 15)}...'
                        : localIp ?? '获取中...',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(width: 4),
                InkWell(
                  onTap: () => _copyToClipboard(address, label: '地址'),
                  child: Icon(Icons.copy, size: 14, color: color),
                ),
              ],
            ),
          ),
        ] else
          Container(
            width: 120,
            height: 120,
            decoration: BoxDecoration(
              color: Colors.grey.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Center(
              child: Text('获取中...',
                  style: TextStyle(fontSize: 11, color: Colors.grey)),
            ),
          ),
      ],
    );
  }

  Widget _buildActionButtons(AppProvider app) {
    return Card(
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ElevatedButton.icon(
              onPressed: _pickFiles,
              icon: const Icon(Icons.attach_file),
              label: const Text('选择文件'),
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
            const SizedBox(height: 8),
            ElevatedButton.icon(
              onPressed: app.selectedFiles.isNotEmpty
                  ? () => _sendFilesToPhone(app)
                  : null,
              icon: const Icon(Icons.send),
              label: const Text('发送到手机'),
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _sendFilesToPhone(AppProvider app) async {
    try {
      await app.sendFilesToDownloadDir();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('文件已准备好，手机可以从网页下载！')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('准备文件失败: $e')),
        );
      }
    }
  }

  Widget _buildSelectedFiles(AppProvider app) {
    return Card(
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '已选择 (${app.selectedFiles.length})',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => app.clearSelectedFiles(),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: app.selectedFiles.map((path) {
                final file = File(path);
                final name = file.uri.pathSegments.last;
                return Chip(
                  label: Text(name, style: const TextStyle(fontSize: 11)),
                  deleteIcon: const Icon(Icons.close, size: 14),
                  onDeleted: () => app.removeSelectedFile(path),
                  visualDensity: VisualDensity.compact,
                );
              }).toList(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRightPanel(AppProvider app) {
    return Column(
      children: [
        Container(
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
          ),
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: () {
                    setState(() {
                      _rightPanelTab = 0;
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: _rightPanelTab == 0
                              ? Theme.of(context).colorScheme.primary
                              : Colors.transparent,
                          width: 2,
                        ),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.folder,
                          size: 18,
                          color: _rightPanelTab == 0
                              ? Theme.of(context).colorScheme.primary
                              : null,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '文件',
                          style: TextStyle(
                            fontWeight:
                                _rightPanelTab == 0 ? FontWeight.bold : null,
                            color: _rightPanelTab == 0
                                ? Theme.of(context).colorScheme.primary
                                : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Expanded(
                child: InkWell(
                  onTap: () {
                    setState(() {
                      _rightPanelTab = 1;
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: _rightPanelTab == 1
                              ? Theme.of(context).colorScheme.primary
                              : Colors.transparent,
                          width: 2,
                        ),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.chat,
                          size: 18,
                          color: _rightPanelTab == 1
                              ? Theme.of(context).colorScheme.primary
                              : null,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '消息',
                          style: TextStyle(
                            fontWeight:
                                _rightPanelTab == 1 ? FontWeight.bold : null,
                            color: _rightPanelTab == 1
                                ? Theme.of(context).colorScheme.primary
                                : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _rightPanelTab == 0 ? _buildFilesTab(app) : _buildChatTab(app),
        ),
      ],
    );
  }

  Widget _buildFilesTab(AppProvider app) {
    return Column(
      children: [
        Expanded(
          child: _buildSharedFilesList(app),
        ),
        const Divider(height: 1),
        Expanded(
          child: _buildReceivedFilesList(app),
        ),
      ],
    );
  }

  void _confirmClearChatMessages(AppProvider app) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空聊天记录'),
        content: const Text('确定要清空所有聊天记录吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              app.clearChatMessages();
              Navigator.pop(context);
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('聊天记录已清空')),
                );
              }
            },
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('清空'),
          ),
        ],
      ),
    );
  }

  Widget _buildChatTab(AppProvider app) {
    final chatMessages = app.chatMessages;

    return Container(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
            ),
            child: Row(
              children: [
                const Icon(Icons.chat, size: 18),
                const SizedBox(width: 8),
                Text(
                  '消息 (${chatMessages.length})',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const Spacer(),
                if (chatMessages.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.delete_sweep, size: 18),
                    onPressed: () => _confirmClearChatMessages(app),
                    tooltip: '清空聊天记录',
                  ),
              ],
            ),
          ),
          Expanded(
            child: chatMessages.isEmpty
                ? const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.chat_outlined, size: 48, color: Colors.grey),
                        SizedBox(height: 8),
                        Text('暂无消息', style: TextStyle(color: Colors.grey)),
                      ],
                    ),
                  )
                : ListView.builder(
                    controller: _chatScrollController,
                    padding: const EdgeInsets.all(12),
                    itemCount: chatMessages.length,
                    itemBuilder: (context, index) {
                      final msg = chatMessages[index];
                      final isFromMe = !msg.isFromWeb;
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Align(
                          alignment: isFromMe
                              ? Alignment.centerRight
                              : Alignment.centerLeft,
                          child: InkWell(
                            onTap: () =>
                                _copyToClipboard(msg.content, label: '消息'),
                            borderRadius: BorderRadius.circular(16),
                            child: Container(
                              constraints: BoxConstraints(
                                maxWidth:
                                    MediaQuery.of(context).size.width * 0.6,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: isFromMe
                                    ? Theme.of(context)
                                        .colorScheme
                                        .primaryContainer
                                    : Theme.of(context)
                                        .colorScheme
                                        .surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    msg.content,
                                    style: TextStyle(
                                      fontSize: 15,
                                      color: isFromMe
                                          ? Theme.of(context)
                                              .colorScheme
                                              .onPrimaryContainer
                                          : null,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.copy,
                                          size: 10,
                                          color: isFromMe
                                              ? Theme.of(context)
                                                  .colorScheme
                                                  .onPrimaryContainer
                                                  .withValues(alpha: 0.5)
                                              : Colors.grey
                                                  .withValues(alpha: 0.5)),
                                      const SizedBox(width: 4),
                                      Text(
                                        '${msg.timestamp.hour.toString().padLeft(2, '0')}:${msg.timestamp.minute.toString().padLeft(2, '0')}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: isFromMe
                                              ? Theme.of(context)
                                                  .colorScheme
                                                  .onPrimaryContainer
                                                  .withValues(alpha: 0.7)
                                              : Colors.grey,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _chatInputController,
                    decoration: InputDecoration(
                      hintText: '输入消息...',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                    ),
                    onSubmitted: (text) {
                      if (text.trim().isNotEmpty) {
                        app.sendChatMessage(content: text.trim());
                        _chatInputController.clear();
                        Future.microtask(() {
                          if (_chatScrollController.hasClients) {
                            _chatScrollController.animateTo(
                              _chatScrollController.position.maxScrollExtent,
                              duration: const Duration(milliseconds: 300),
                              curve: Curves.easeOut,
                            );
                          }
                        });
                      }
                    },
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  onPressed: () {
                    final text = _chatInputController.text.trim();
                    if (text.isNotEmpty) {
                      app.sendChatMessage(content: text);
                      _chatInputController.clear();
                      Future.microtask(() {
                        if (_chatScrollController.hasClients) {
                          _chatScrollController.animateTo(
                            _chatScrollController.position.maxScrollExtent,
                            duration: const Duration(milliseconds: 300),
                            curve: Curves.easeOut,
                          );
                        }
                      });
                    }
                  },
                  icon: const Icon(Icons.send),
                  style: IconButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.primary,
                    foregroundColor: Theme.of(context).colorScheme.onPrimary,
                    padding: const EdgeInsets.all(12),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSharedFilesList(AppProvider app) {
    final sharedFiles = app.sharedFiles.entries.toList();

    return Container(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
            ),
            child: Row(
              children: [
                const Icon(Icons.upload_file, size: 20),
                const SizedBox(width: 8),
                Text(
                  '已发送文件 (${sharedFiles.length})',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const Spacer(),
                if (sharedFiles.isNotEmpty)
                  TextButton(
                    onPressed: () {
                      showDialog(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: const Text('清空共享'),
                          content: const Text('确定要清空所有共享文件吗？\n\n此操作不会删除原始文件。'),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context),
                              child: const Text('取消'),
                            ),
                            TextButton(
                              onPressed: () {
                                Navigator.pop(context);
                                app.clearAllSharedFiles();
                              },
                              style: TextButton.styleFrom(
                                  foregroundColor: Colors.red),
                              child: const Text('清空'),
                            ),
                          ],
                        ),
                      );
                    },
                    child: const Text('清空'),
                  ),
              ],
            ),
          ),
          Expanded(
            child: sharedFiles.isEmpty
                ? const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.inbox_outlined,
                            size: 48, color: Colors.grey),
                        SizedBox(height: 8),
                        Text('暂无共享文件', style: TextStyle(color: Colors.grey)),
                        SizedBox(height: 4),
                        Text('选择文件后点击"发送到手机"',
                            style: TextStyle(color: Colors.grey, fontSize: 12)),
                      ],
                    ),
                  )
                : ListView.builder(
                    itemCount: sharedFiles.length,
                    itemBuilder: (context, index) {
                      final entry = sharedFiles[index];
                      final displayName = entry.key;
                      final filePath = entry.value;
                      final file = File(filePath);
                      final stat = file.statSync();
                      final sizeStr = _formatFileSize(stat.size);

                      return ListTile(
                        leading: const Icon(Icons.insert_drive_file,
                            color: Colors.green),
                        title: Text(displayName,
                            style: const TextStyle(fontSize: 14)),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(sizeStr,
                                style: const TextStyle(
                                    fontSize: 11, color: Colors.grey)),
                            Text(
                              filePath,
                              style: const TextStyle(
                                  fontSize: 10, color: Colors.grey),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                        isThreeLine: true,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.open_in_new, size: 18),
                              onPressed: () async {
                                try {
                                  if (Platform.isWindows) {
                                    await Process.run(
                                        'explorer', ['/select,', filePath]);
                                  } else if (Platform.isMacOS) {
                                    await Process.run('open', ['-R', filePath]);
                                  } else if (Platform.isLinux) {
                                    await Process.run('xdg-open',
                                        [File(filePath).parent.path]);
                                  }
                                } catch (e) {
                                  if (mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text('无法打开文件: $e')),
                                    );
                                  }
                                }
                              },
                              tooltip: '打开所在文件夹',
                            ),
                            IconButton(
                              icon: const Icon(Icons.remove_circle_outline,
                                  size: 18, color: Colors.orange),
                              onPressed: () =>
                                  _confirmDeleteSharedFile(app, displayName),
                              tooltip: '取消共享',
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildReceivedFilesList(AppProvider app) {
    final receivedFiles = app.receivedFiles;

    return Container(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
            ),
            child: Row(
              children: [
                const Icon(Icons.download_done, size: 20),
                const SizedBox(width: 8),
                Text(
                  '已接收文件 (${receivedFiles.length})',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.refresh, size: 20),
                  onPressed: () => app.refreshReceivedFiles(),
                  tooltip: '刷新',
                ),
              ],
            ),
          ),
          if (app.downloadDir != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                '保存位置: ${app.downloadDir}',
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          Expanded(
            child: receivedFiles.isEmpty
                ? const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.download_outlined,
                            size: 48, color: Colors.grey),
                        SizedBox(height: 8),
                        Text('暂无接收文件', style: TextStyle(color: Colors.grey)),
                        SizedBox(height: 4),
                        Text('手机上传的文件将显示在这里',
                            style: TextStyle(color: Colors.grey, fontSize: 12)),
                      ],
                    ),
                  )
                : ListView.builder(
                    itemCount: receivedFiles.length,
                    itemBuilder: (context, index) {
                      final file = receivedFiles[index];
                      final name = file.uri.pathSegments.last;
                      final stat = file.statSync();
                      final sizeStr = _formatFileSize(stat.size);

                      return ListTile(
                        leading: const Icon(Icons.insert_drive_file,
                            color: Colors.blue),
                        title: Text(name, style: const TextStyle(fontSize: 14)),
                        subtitle: Text(
                          sizeStr,
                          style:
                              const TextStyle(fontSize: 11, color: Colors.grey),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.open_in_new, size: 18),
                              onPressed: () async {
                                try {
                                  if (Platform.isWindows) {
                                    await Process.run(
                                        'explorer', ['/select,', file.path]);
                                  } else if (Platform.isMacOS) {
                                    await Process.run(
                                        'open', ['-R', file.path]);
                                  } else if (Platform.isLinux) {
                                    await Process.run(
                                        'xdg-open', [file.parent.path]);
                                  }
                                } catch (e) {
                                  if (mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text('无法打开文件: $e')),
                                    );
                                  }
                                }
                              },
                              tooltip: '打开所在文件夹',
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete,
                                  size: 18, color: Colors.red),
                              onPressed: () =>
                                  _confirmDeleteReceivedFile(app, file),
                              tooltip: '删除',
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  String _formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(1)} GB';
  }

  String _getLogTypeText(dynamic log) {
    final type = log.type?.name ?? 'passwordConfirm';
    if (type == 'loginAttempt') {
      return '设备登录';
    } else {
      return log.success ? '验证成功' : '验证失败';
    }
  }

  Widget _buildLogPanel(AppProvider app) {
    final debugLogs = app.debugLogs;

    return Container(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              border: Border(
                bottom: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
            ),
            child: Row(
              children: [
                const Icon(Icons.terminal, size: 18),
                const SizedBox(width: 8),
                Text(
                  '调试日志 (${debugLogs.length})',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
                const Spacer(),
                Tooltip(
                  message: '记录日志',
                  child: Switch(
                    value: app.debugLogEnabled,
                    onChanged: (value) {
                      app.setDebugLogEnabled(value);
                    },
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                const SizedBox(width: 4),
                Tooltip(
                  message: '自动滚动',
                  child: Switch(
                    value: _autoScrollLogs,
                    onChanged: (value) {
                      setState(() {
                        _autoScrollLogs = value;
                      });
                    },
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  icon: const Icon(Icons.refresh, size: 18),
                  onPressed: () {
                    app.clearDebugLogs();
                  },
                  tooltip: '清空日志',
                ),
              ],
            ),
          ),
          Expanded(
            child: debugLogs.isEmpty
                ? const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.inbox_outlined,
                            size: 48, color: Colors.grey),
                        SizedBox(height: 8),
                        Text('暂无日志', style: TextStyle(color: Colors.grey)),
                        SizedBox(height: 4),
                        Text('进行操作后将显示详细日志',
                            style: TextStyle(color: Colors.grey, fontSize: 12)),
                      ],
                    ),
                  )
                : ListView.builder(
                    reverse: true,
                    controller: _logScrollController,
                    padding: const EdgeInsets.all(8),
                    itemCount: debugLogs.length,
                    itemBuilder: (context, index) {
                      final log = debugLogs[index];
                      return _buildLogItem(log);
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildLogItem(DebugLogEntry log) {
    Color levelColor;
    IconData levelIcon;

    switch (log.level) {
      case 'error':
        levelColor = Colors.red;
        levelIcon = Icons.error;
        break;
      case 'warning':
        levelColor = Colors.orange;
        levelIcon = Icons.warning;
        break;
      case 'debug':
        levelColor = Colors.blue;
        levelIcon = Icons.bug_report;
        break;
      default:
        levelColor = Colors.green;
        levelIcon = Icons.info;
    }

    String copyText = log.message;
    if (log.details != null) {
      copyText += '\n${_formatDetails(log.details!)}';
    }

    return InkWell(
      onTap: () => _copyToClipboard(copyText, label: '调试信息'),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: levelColor.withValues(alpha: 0.3),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(levelIcon, size: 14, color: levelColor),
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: levelColor.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      log.typeText,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: levelColor,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.grey.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      log.level.toUpperCase(),
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const Spacer(),
                  Icon(Icons.copy,
                      size: 12, color: Colors.grey.withValues(alpha: 0.5)),
                  const SizedBox(width: 4),
                  Text(
                    _formatLogTime(log.time),
                    style: const TextStyle(
                      fontSize: 10,
                      color: Colors.grey,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                log.message,
                style: const TextStyle(fontSize: 13),
              ),
              if (log.details != null) ...[
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color:
                        Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    _formatDetails(log.details!),
                    style: TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _formatDetails(Map<String, dynamic> details) {
    final buffer = StringBuffer();
    details.forEach((key, value) {
      buffer.writeln('$key: $value');
    });
    return buffer.toString().trim();
  }
}

import 'package:flutter/material.dart';
import '../models/transfer_file.dart';
import '../models/transfer_session.dart';

class TransferDialog extends StatelessWidget {
  final TransferSession session;

  const TransferDialog({super.key, required this.session});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        session.isIncoming
            ? '接收自 ${session.sender?.name ?? "未知"}'
            : '发送到 ${session.receiver?.name ?? "未知"}',
      ),
      content: SizedBox(
        width: double.maxFinite,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: session.files.length,
          itemBuilder: (context, index) {
            final file = session.files[index];
            return ListTile(
              leading: _getFileIcon(file),
              title: Text(file.name),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(file.sizeFormatted),
                  if (file.status == TransferStatus.transferring)
                    LinearProgressIndicator(value: file.progress),
                  if (file.speedFormatted != null)
                    Text('速度: ${file.speedFormatted!}'),
                ],
              ),
              trailing: _getStatusWidget(file),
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
    );
  }

  Widget _getFileIcon(TransferFile file) {
    final ext = file.name.split('.').last.toLowerCase();
    if (['jpg', 'jpeg', 'png', 'gif', 'webp'].contains(ext)) {
      return const Icon(Icons.image);
    } else if (['mp4', 'avi', 'mov', 'mkv'].contains(ext)) {
      return const Icon(Icons.video_library);
    } else if (['mp3', 'wav', 'flac', 'aac'].contains(ext)) {
      return const Icon(Icons.audio_file);
    } else if (['pdf', 'doc', 'docx', 'xls', 'xlsx'].contains(ext)) {
      return const Icon(Icons.description);
    } else if (['zip', 'rar', '7z', 'tar'].contains(ext)) {
      return const Icon(Icons.folder_zip);
    }
    return const Icon(Icons.insert_drive_file);
  }

  Widget _getStatusWidget(TransferFile file) {
    switch (file.status) {
      case TransferStatus.pending:
        return const Chip(label: Text('等待中'));
      case TransferStatus.transferring:
        return Chip(
          label: Text('${(file.progress * 100).toStringAsFixed(0)}%'),
        );
      case TransferStatus.completed:
        return const Chip(
          label: Text('完成'),
          backgroundColor: Colors.green,
          labelStyle: TextStyle(color: Colors.white),
        );
      case TransferStatus.failed:
        return const Chip(
          label: Text('失败'),
          backgroundColor: Colors.red,
          labelStyle: TextStyle(color: Colors.white),
        );
      case TransferStatus.cancelled:
        return const Chip(label: Text('已取消'));
    }
  }
}

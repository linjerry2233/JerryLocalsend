import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/app_provider.dart';
import '../models/transfer_session.dart';

class ReceiveDialog extends StatelessWidget {
  final TransferSession session;

  const ReceiveDialog({super.key, required this.session});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.file_download, color: Colors.blue),
          SizedBox(width: 8),
          Text('接收文件'),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '来自: ${session.sender?.name ?? "未知设备"}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 16),
          Text('${session.files.length} 个文件'),
          const SizedBox(height: 8),
          SizedBox(
            height: 150,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: session.files.length,
              itemBuilder: (context, index) {
                final file = session.files[index];
                return ListTile(
                  dense: true,
                  leading: const Icon(Icons.insert_drive_file),
                  title: Text(file.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(file.sizeFormatted),
                );
              },
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () async {
            Navigator.pop(context);
            await context.read<AppProvider>().rejectTransfer();
          },
          child: const Text('拒绝'),
        ),
        ElevatedButton(
          onPressed: () async {
            Navigator.pop(context);
            await context.read<AppProvider>().acceptTransfer();
          },
          child: const Text('接受'),
        ),
      ],
    );
  }
}

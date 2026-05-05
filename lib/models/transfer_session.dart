import 'device.dart';
import 'transfer_file.dart';

class TransferSession {
  final String id;
  final Device? sender;
  final Device? receiver;
  final List<TransferFile> files;
  final bool isIncoming;
  DateTime? startTime;
  DateTime? endTime;
  
  TransferSession({
    required this.id,
    this.sender,
    this.receiver,
    required this.files,
    required this.isIncoming,
    this.startTime,
    this.endTime,
  });
}

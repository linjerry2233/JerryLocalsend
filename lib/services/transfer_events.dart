import '../models/transfer_session.dart';

abstract class TransferEvent {}

class TransferRequestEvent extends TransferEvent {
  final TransferSession session;
  TransferRequestEvent({required this.session});
}

class TransferAcceptedEvent extends TransferEvent {
  final String sessionId;
  TransferAcceptedEvent({required this.sessionId});
}

class TransferRejectedEvent extends TransferEvent {
  final String sessionId;
  TransferRejectedEvent({required this.sessionId});
}

class TransferCancelledEvent extends TransferEvent {
  final String sessionId;
  TransferCancelledEvent({required this.sessionId});
}

class FileTransferStartedEvent extends TransferEvent {
  final String sessionId;
  final String fileId;
  FileTransferStartedEvent({required this.sessionId, required this.fileId});
}

class FileTransferProgressEvent extends TransferEvent {
  final String sessionId;
  final String fileId;
  final double progress;
  FileTransferProgressEvent({
    required this.sessionId,
    required this.fileId,
    required this.progress,
  });
}

class FileTransferCompletedEvent extends TransferEvent {
  final String sessionId;
  final String fileId;
  FileTransferCompletedEvent({required this.sessionId, required this.fileId});
}

class FileTransferFailedEvent extends TransferEvent {
  final String sessionId;
  final String fileId;
  final String error;
  FileTransferFailedEvent({
    required this.sessionId,
    required this.fileId,
    required this.error,
  });
}

class WebUploadEvent extends TransferEvent {
  final String filename;
  final String path;
  WebUploadEvent({required this.filename, required this.path});
}

class WebUploadRequestEvent extends TransferEvent {
  final String uploadId;
  final List<Map<String, dynamic>> files;
  final String clientIp;
  final Function(bool accept) onDecision;
  WebUploadRequestEvent({
    required this.uploadId,
    required this.files,
    required this.clientIp,
    required this.onDecision,
  });
}

class AccessLogEvent extends TransferEvent {
  final dynamic entry;
  AccessLogEvent({required this.entry});
}

class TransferFile {
  final String id;
  final String name;
  final int size;
  String path;
  final String? mimeType;
  TransferStatus status;
  double progress;
  String? errorMessage;
  DateTime? startTime;
  DateTime? endTime;

  TransferFile({
    required this.id,
    required this.name,
    required this.size,
    required this.path,
    this.mimeType,
    this.status = TransferStatus.pending,
    this.progress = 0.0,
    this.errorMessage,
    this.startTime,
    this.endTime,
  });

  String get sizeFormatted {
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(2)} KB';
    if (size < 1024 * 1024 * 1024) {
      return '${(size / (1024 * 1024)).toStringAsFixed(2)} MB';
    }
    return '${(size / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  Duration? get duration {
    if (startTime == null || endTime == null) return null;
    return endTime!.difference(startTime!);
  }

  double? get speed {
    if (duration == null || progress < 1.0) return null;
    final bytesPerSecond = size / duration!.inSeconds;
    return bytesPerSecond;
  }

  String? get speedFormatted {
    final s = speed;
    if (s == null) return null;
    if (s < 1024) return '${s.toStringAsFixed(2)} B/s';
    if (s < 1024 * 1024) return '${(s / 1024).toStringAsFixed(2)} KB/s';
    if (s < 1024 * 1024 * 1024) {
      return '${(s / (1024 * 1024)).toStringAsFixed(2)} MB/s';
    }
    return '${(s / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB/s';
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'size': size,
      'path': path,
      'mimeType': mimeType,
      'status': status.name,
      'progress': progress,
      'errorMessage': errorMessage,
      'startTime': startTime?.toIso8601String(),
      'endTime': endTime?.toIso8601String(),
    };
  }

  factory TransferFile.fromJson(Map<String, dynamic> json) {
    return TransferFile(
      id: json['id'] as String,
      name: json['name'] as String,
      size: json['size'] as int,
      path: json['path'] as String,
      mimeType: json['mimeType'] as String?,
      status: TransferStatus.values.firstWhere(
        (e) => e.name == json['status'],
        orElse: () => TransferStatus.pending,
      ),
      progress: json['progress'] as double,
      errorMessage: json['errorMessage'] as String?,
      startTime: json['startTime'] != null
          ? DateTime.parse(json['startTime'] as String)
          : null,
      endTime: json['endTime'] != null
          ? DateTime.parse(json['endTime'] as String)
          : null,
    );
  }
}

enum TransferStatus {
  pending,
  transferring,
  completed,
  failed,
  cancelled,
}

extension TransferStatusExtension on TransferStatus {
  String get displayName {
    switch (this) {
      case TransferStatus.pending:
        return '等待中';
      case TransferStatus.transferring:
        return '传输中';
      case TransferStatus.completed:
        return '已完成';
      case TransferStatus.failed:
        return '失败';
      case TransferStatus.cancelled:
        return '已取消';
    }
  }
}

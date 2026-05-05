import 'dart:io';
import 'package:flutter/foundation.dart';
import '../models/device.dart';
import '../models/transfer_session.dart';
import '../services/device_discovery_service.dart';
import '../services/file_transfer_service.dart';
import '../services/transfer_events.dart';

enum DeleteResult { deleted, notExist, failed }

class WebUploadRequest {
  final String uploadId;
  final List<Map<String, dynamic>> files;
  final String clientIp;
  final Function(bool accept) onDecision;

  WebUploadRequest({
    required this.uploadId,
    required this.files,
    required this.clientIp,
    required this.onDecision,
  });
}

class AppProvider extends ChangeNotifier {
  final DeviceDiscoveryService _discoveryService = DeviceDiscoveryService();
  final FileTransferService _transferService = FileTransferService();

  List<Device> _devices = [];
  final List<TransferSession> _sessions = [];
  TransferSession? _pendingSession;
  WebUploadRequest? _pendingUploadRequest;
  bool _isInitialized = false;
  List<String> _selectedFiles = [];
  final List<File> _receivedFiles = [];

  List<Device> get devices => _devices;
  List<TransferSession> get sessions => _sessions;
  TransferSession? get pendingSession => _pendingSession;
  WebUploadRequest? get pendingUploadRequest => _pendingUploadRequest;
  bool get isInitialized => _isInitialized;
  List<String> get selectedFiles => _selectedFiles;
  List<File> get receivedFiles => _receivedFiles;
  DeviceDiscoveryService get discoveryService => _discoveryService;
  FileTransferService get transferService => _transferService;
  String? get serverAddress => _transferService.serverAddress;
  String? get serverAddressIPv6 => _transferService.serverAddressIPv6;
  String? get downloadDir => _transferService.downloadDir;
  Map<String, String> get sharedFiles => _transferService.sharedFiles;
  String? get localIpIPv6 => _discoveryService.localIpIPv6;
  bool get hasPassword => _transferService.hasPassword;
  List<AccessLogEntry> get accessLogs => _transferService.accessLogs;
  List<DebugLogEntry> get debugLogs => _transferService.debugLogs;
  List<ChatMessage> get chatMessages => _transferService.chatMessages;
  bool get debugLogEnabled => _transferService.debugLogEnabled;

  void setDebugLogEnabled(bool value) {
    _transferService.debugLogEnabled = value;
    notifyListeners();
  }

  void sendChatMessage({
    required String content,
  }) {
    _transferService.sendChatMessage(
      senderId: 'desktop',
      senderName: '电脑端',
      content: content,
      isFromWeb: false,
    );
  }

  Future<void> initialize() async {
    if (_isInitialized) return;

    await _discoveryService.start();

    await _transferService.startServer();

    if (_discoveryService.localIp != null) {
      _transferService.setLocalIp(_discoveryService.localIp!);
    }
    if (_discoveryService.localIpIPv6 != null) {
      _transferService.setLocalIp(_discoveryService.localIpIPv6!, isIPv6: true);
    }

    await _loadReceivedFiles();

    _discoveryService.devicesStream.listen((deviceList) {
      _devices = deviceList;
      notifyListeners();
    });

    _transferService.eventStream.listen((event) {
      _handleTransferEvent(event);
    });

    _transferService.chatEventStream.listen((_) {
      notifyListeners();
    });

    _transferService.debugLogStream.listen((_) {
      notifyListeners();
    });

    _isInitialized = true;
    notifyListeners();
  }

  Future<void> _loadReceivedFiles() async {
    final downloadDir = await _transferService.getDownloadDir();
    if (downloadDir == null) return;

    final dir = Directory(downloadDir);
    if (!await dir.exists()) return;

    _receivedFiles.clear();
    await for (final entity in dir.list()) {
      if (entity is File) {
        _receivedFiles.add(entity);
      }
    }

    _receivedFiles.sort((a, b) {
      final statA = a.statSync();
      final statB = b.statSync();
      return statB.modified.compareTo(statA.modified);
    });
    notifyListeners();
  }

  void refreshReceivedFiles() {
    _loadReceivedFiles();
  }

  Future<DeleteResult> deleteReceivedFile(File file) async {
    try {
      final exists = await file.exists();
      if (exists) {
        await file.delete();
      }
      _receivedFiles.remove(file);
      notifyListeners();
      return exists ? DeleteResult.deleted : DeleteResult.notExist;
    } catch (e) {
      print('Delete file failed: $e');
      return DeleteResult.failed;
    }
  }

  Future<DeleteResult> deleteReceivedFileByPath(String path) async {
    try {
      final file = File(path);
      final exists = await file.exists();
      if (exists) {
        await file.delete();
      }
      _receivedFiles.removeWhere((f) => f.path == path);
      notifyListeners();
      return exists ? DeleteResult.deleted : DeleteResult.notExist;
    } catch (e) {
      print('Delete file failed: $e');
      return DeleteResult.failed;
    }
  }

  Future<void> setDownloadDir(String path) async {
    await _transferService.setDownloadDir(path);
    await _loadReceivedFiles();
    notifyListeners();
  }

  Future<void> resetDownloadDir() async {
    await _transferService.resetDownloadDir();
    await _loadReceivedFiles();
    notifyListeners();
  }

  Future<void> setPassword(String password) async {
    await _transferService.setPassword(password);
    notifyListeners();
  }

  Future<void> clearPassword() async {
    await _transferService.clearPassword();
    notifyListeners();
  }

  void clearAccessLogs() {
    _transferService.clearAccessLogs();
    notifyListeners();
  }

  void clearDebugLogs() {
    _transferService.clearDebugLogs();
    notifyListeners();
  }

  void clearChatMessages() {
    _transferService.clearChatMessages();
    notifyListeners();
  }

  void _handleTransferEvent(TransferEvent event) {
    if (event is TransferRequestEvent) {
      _pendingSession = event.session;
      notifyListeners();
    } else if (event is TransferAcceptedEvent) {
      final session = _transferService.getSession(event.sessionId);
      if (session != null) {
        _sessions.add(session);
      }
      notifyListeners();
    } else if (event is TransferRejectedEvent) {
      _pendingSession = null;
      notifyListeners();
    } else if (event is FileTransferProgressEvent) {
      notifyListeners();
    } else if (event is FileTransferCompletedEvent) {
      _loadReceivedFiles();
      notifyListeners();
    } else if (event is FileTransferFailedEvent) {
      notifyListeners();
    } else if (event is WebUploadEvent) {
      _loadReceivedFiles();
      notifyListeners();
    } else if (event is WebUploadRequestEvent) {
      _pendingUploadRequest = WebUploadRequest(
        uploadId: event.uploadId,
        files: event.files,
        clientIp: event.clientIp,
        onDecision: event.onDecision,
      );
      notifyListeners();
    } else if (event is AccessLogEvent) {
      notifyListeners();
    }
  }

  void acceptWebUpload() {
    if (_pendingUploadRequest == null) return;
    _pendingUploadRequest!.onDecision(true);
    _pendingUploadRequest = null;
    notifyListeners();
  }

  void rejectWebUpload() {
    if (_pendingUploadRequest == null) return;
    _pendingUploadRequest!.onDecision(false);
    _pendingUploadRequest = null;
    notifyListeners();
  }

  void selectFiles(List<String> files) {
    _selectedFiles = files;
    notifyListeners();
  }

  void clearSelectedFiles() {
    _selectedFiles = [];
    notifyListeners();
  }

  void removeSelectedFile(String path) {
    _selectedFiles.remove(path);
    notifyListeners();
  }

  Future<String?> sendFiles(Device targetDevice) async {
    if (_selectedFiles.isEmpty) return null;

    try {
      final senderDevice = Device(
        id: _discoveryService.deviceId,
        name: _discoveryService.deviceName,
        ip: _discoveryService.localIp ?? '127.0.0.1',
        port: DeviceDiscoveryService.httpPort,
        type: _discoveryService.deviceType,
      );

      final sessionId = await _transferService.sendFiles(
          targetDevice, _selectedFiles, senderDevice);
      final session = _transferService.getSession(sessionId);
      if (session != null) {
        _sessions.add(session);
      }
      clearSelectedFiles();
      notifyListeners();
      return sessionId;
    } catch (e) {
      print('Send failed: $e');
      rethrow;
    }
  }

  Future<void> sendFilesToDownloadDir() async {
    if (_selectedFiles.isEmpty) return;

    try {
      for (final path in _selectedFiles) {
        final sourceFile = File(path);
        if (!await sourceFile.exists()) continue;

        final fileName = sourceFile.uri.pathSegments.last;
        var displayName = fileName;
        var counter = 1;

        while (_transferService.sharedFiles.containsKey(displayName)) {
          final nameWithoutExt = fileName.split('.').first;
          final ext = fileName.split('.').length > 1
              ? '.${fileName.split('.').last}'
              : '';
          displayName = '${nameWithoutExt}_$counter$ext';
          counter++;
        }

        _transferService.registerSharedFile(displayName, path);
      }

      clearSelectedFiles();
      notifyListeners();
    } catch (e) {
      print('Register files failed: $e');
      rethrow;
    }
  }

  void removeSharedFile(String displayName) {
    _transferService.unregisterSharedFile(displayName);
    notifyListeners();
  }

  void clearAllSharedFiles() {
    _transferService.clearSharedFiles();
    notifyListeners();
  }

  Future<void> acceptTransfer() async {
    if (_pendingSession == null) return;

    _sessions.add(_pendingSession!);
    await _transferService.acceptTransfer(_pendingSession!.id);
    _pendingSession = null;
    notifyListeners();
  }

  Future<void> rejectTransfer() async {
    if (_pendingSession == null) return;

    await _transferService.rejectTransfer(_pendingSession!.id);
    _pendingSession = null;
    notifyListeners();
  }

  Future<void> cancelTransfer(String sessionId) async {
    await _transferService.cancelTransfer(sessionId);
    _sessions.removeWhere((s) => s.id == sessionId);
    notifyListeners();
  }

  @override
  void dispose() {
    _discoveryService.stop();
    _transferService.stopServer();
    super.dispose();
  }
}

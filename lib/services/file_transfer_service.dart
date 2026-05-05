import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:dio/dio.dart' as dio;
import 'package:path_provider/path_provider.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';
import '../models/device.dart';
import '../models/transfer_file.dart';
import '../models/transfer_session.dart';
import 'transfer_events.dart';
import 'encryption_service.dart';
import 'ssl_certificate_service.dart';

enum AccessLogType { loginAttempt, passwordConfirm }

enum DebugLogType { auth, transfer, system, web, chat }

class DebugLogEntry {
  final String id;
  final DateTime time;
  final DebugLogType type;
  final String level;
  final String message;
  final Map<String, dynamic>? details;

  DebugLogEntry({
    required this.id,
    required this.time,
    required this.type,
    required this.level,
    required this.message,
    this.details,
  });

  String get typeText {
    switch (type) {
      case DebugLogType.auth:
        return '认证';
      case DebugLogType.transfer:
        return '传输';
      case DebugLogType.system:
        return '系统';
      case DebugLogType.web:
        return '网页';
      case DebugLogType.chat:
        return '聊天';
    }
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'time': time.toIso8601String(),
        'type': type.name,
        'level': level,
        'message': message,
        'details': details,
      };

  static DebugLogEntry info({
    required DebugLogType type,
    required String message,
    Map<String, dynamic>? details,
  }) {
    return DebugLogEntry(
      id: const Uuid().v4(),
      time: DateTime.now(),
      type: type,
      level: 'info',
      message: message,
      details: details,
    );
  }

  static DebugLogEntry debug({
    required DebugLogType type,
    required String message,
    Map<String, dynamic>? details,
  }) {
    return DebugLogEntry(
      id: const Uuid().v4(),
      time: DateTime.now(),
      type: type,
      level: 'debug',
      message: message,
      details: details,
    );
  }

  static DebugLogEntry error({
    required DebugLogType type,
    required String message,
    Map<String, dynamic>? details,
  }) {
    return DebugLogEntry(
      id: const Uuid().v4(),
      time: DateTime.now(),
      type: type,
      level: 'error',
      message: message,
      details: details,
    );
  }

  static DebugLogEntry warning({
    required DebugLogType type,
    required String message,
    Map<String, dynamic>? details,
  }) {
    return DebugLogEntry(
      id: const Uuid().v4(),
      time: DateTime.now(),
      type: type,
      level: 'warning',
      message: message,
      details: details,
    );
  }
}

class ChatMessage {
  final String id;
  final String senderId;
  final String senderName;
  final String? senderIp;
  final String content;
  final DateTime timestamp;
  final bool isFromWeb;

  ChatMessage({
    required this.id,
    required this.senderId,
    required this.senderName,
    this.senderIp,
    required this.content,
    required this.timestamp,
    this.isFromWeb = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'senderId': senderId,
        'senderName': senderName,
        'senderIp': senderIp,
        'content': content,
        'timestamp': timestamp.toIso8601String(),
        'isFromWeb': isFromWeb,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    return ChatMessage(
      id: json['id'] as String,
      senderId: json['senderId'] as String,
      senderName: json['senderName'] as String,
      senderIp: json['senderIp'] as String?,
      content: json['content'] as String,
      timestamp: DateTime.parse(json['timestamp'] as String),
      isFromWeb: json['isFromWeb'] as bool? ?? false,
    );
  }
}

class AccessLogEntry {
  final String ip;
  final DateTime time;
  final bool success;
  final String browserInfo;
  final String osInfo;
  final String? errorMessage;
  final AccessLogType type;

  AccessLogEntry({
    required this.ip,
    required this.time,
    required this.success,
    required this.browserInfo,
    required this.osInfo,
    this.errorMessage,
    this.type = AccessLogType.passwordConfirm,
  });

  Map<String, dynamic> toJson() => {
        'ip': ip,
        'time': time.toIso8601String(),
        'success': success,
        'browserInfo': browserInfo,
        'osInfo': osInfo,
        'errorMessage': errorMessage,
        'type': type.name,
      };

  factory AccessLogEntry.fromJson(Map<String, dynamic> json) {
    final typeStr = json['type'] as String?;
    AccessLogType logType = AccessLogType.passwordConfirm;
    if (typeStr != null) {
      try {
        logType = AccessLogType.values.firstWhere(
          (e) => e.name == typeStr,
          orElse: () => AccessLogType.passwordConfirm,
        );
      } catch (_) {
        logType = AccessLogType.passwordConfirm;
      }
    }

    return AccessLogEntry(
      ip: json['ip'] as String? ?? 'unknown',
      time: json['time'] != null
          ? DateTime.parse(json['time'] as String)
          : DateTime.now(),
      success: json['success'] as bool? ?? false,
      browserInfo: json['browserInfo'] as String? ?? 'Unknown',
      osInfo: json['osInfo'] as String? ?? 'Unknown',
      errorMessage: json['errorMessage'] as String?,
      type: logType,
    );
  }
}

class ClientSession {
  final String sessionId;
  final String clientIp;
  DateTime lastHeartbeat;
  bool isAuthenticated;

  ClientSession({
    required this.sessionId,
    required this.clientIp,
    required this.lastHeartbeat,
    this.isAuthenticated = false,
  });
}

class FileTransferService {
  static const int port = 53318;
  static const String _downloadDirKey = 'download_directory';
  static const String _passwordHashKey = 'password_hash';
  static const String _passwordSaltKey = 'password_salt';
  static const String _plainPasswordKey = 'plain_password';
  static const String _accessLogsFileName = 'access_logs.txt';
  static const Duration sessionTimeout = Duration(minutes: 2);
  static const Duration heartbeatInterval = Duration(seconds: 30);

  HttpServer? _server;
  HttpServer? _serverIPv6;
  final dio.Dio _dio = dio.Dio();
  final Map<String, TransferSession> _outgoingSessions = {};
  final Map<String, TransferSession> _incomingSessions = {};
  final StreamController<TransferEvent> _eventController =
      StreamController.broadcast();
  String? _serverAddress;
  String? _serverAddressIPv6;
  bool _useHttps = false;
  bool _useHttpsIPv6 = false;
  String? _downloadDir;
  String? _localIp;
  String? _localIpIPv6;
  final Map<String, String> _sharedFiles = {};

  String? _passwordHash;
  String? _passwordSalt;
  String? _plainPassword;
  final Map<String, String> _clientChallenges = {};
  final Map<String, ClientSession> _clientSessions = {};
  final List<AccessLogEntry> _accessLogs = [];
  final List<DebugLogEntry> _debugLogs = [];
  final StreamController<DebugLogEntry> _debugLogController =
      StreamController.broadcast();
  Timer? _sessionCleanupTimer;
  bool _debugLogEnabled = true;

  late final EncryptionService _encryptionService;
  SSLCertificateService? _sslCertificateService;

  final List<ChatMessage> _chatMessages = [];
  final StreamController<ChatMessage> _chatEventController =
      StreamController.broadcast();
  final Map<String, String> _webSessionAESKeys = {};
  final Map<String, Map<String, String>> _encryptedMessageCache = {};
  final Map<String, String> _ipToUserId = {};
  int _userCounter = 0;

  Stream<TransferEvent> get eventStream => _eventController.stream;
  Stream<ChatMessage> get chatEventStream => _chatEventController.stream;
  Stream<DebugLogEntry> get debugLogStream => _debugLogController.stream;
  String? get serverAddress => _serverAddress;
  String? get serverAddressIPv6 => _serverAddressIPv6;
  String? get downloadDir => _downloadDir;
  bool get hasPassword => _passwordHash != null && _passwordHash!.isNotEmpty;
  List<AccessLogEntry> get accessLogs => List.unmodifiable(_accessLogs);
  List<DebugLogEntry> get debugLogs => List.unmodifiable(_debugLogs);
  List<ChatMessage> get chatMessages => List.unmodifiable(_chatMessages);
  bool get debugLogEnabled => _debugLogEnabled;
  set debugLogEnabled(bool value) => _debugLogEnabled = value;

  Future<String?> getDownloadDir() async {
    if (_downloadDir != null) return _downloadDir;
    await _initDownloadDir();
    return _downloadDir;
  }

  Future<void> _initDownloadDir() async {
    final prefs = await SharedPreferences.getInstance();
    final savedDir = prefs.getString(_downloadDirKey);

    if (savedDir != null && await Directory(savedDir).exists()) {
      _downloadDir = savedDir;
    } else {
      final dir = await getApplicationDocumentsDirectory();
      _downloadDir = '${dir.path}/LocalSend';
      await Directory(_downloadDir!).create(recursive: true);
    }
  }

  Future<void> setDownloadDir(String path) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_downloadDirKey, path);
    _downloadDir = path;
    await Directory(_downloadDir!).create(recursive: true);
    print('Download directory changed to: $path');
  }

  Future<void> resetDownloadDir() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_downloadDirKey);
    final dir = await getApplicationDocumentsDirectory();
    _downloadDir = '${dir.path}/LocalSend';
    await Directory(_downloadDir!).create(recursive: true);
    print('Download directory reset to default: $_downloadDir');
  }

  void registerSharedFile(String displayName, String filePath) {
    _sharedFiles[displayName] = filePath;
    print('Registered shared file: $displayName -> $filePath');
  }

  void unregisterSharedFile(String displayName) {
    _sharedFiles.remove(displayName);
    print('Unregistered shared file: $displayName');
  }

  void clearSharedFiles() {
    _sharedFiles.clear();
    print('Cleared all shared files');
  }

  Map<String, String> get sharedFiles => Map.unmodifiable(_sharedFiles);

  FileTransferService() {
    _dio.options.connectTimeout = const Duration(seconds: 30);
    _dio.options.receiveTimeout = const Duration(minutes: 60);
    _dio.options.sendTimeout = const Duration(minutes: 60);

    _encryptionService = EncryptionService(
      logCallback: (message, details) {
        _addDebugLog(DebugLogEntry.debug(
          type: DebugLogType.auth,
          message: message,
          details: details,
        ));
      },
    );
  }

  void setLocalIp(String ip, {bool isIPv6 = false}) {
    if (isIPv6) {
      _localIpIPv6 = ip;
      if (_localIpIPv6 != null) {
        final protocolIPv6 = _useHttpsIPv6 ? 'https' : 'http';
        _serverAddressIPv6 = '$protocolIPv6://[$_localIpIPv6]:$port';
      }
    } else {
      _localIp = ip;
      if (_localIp != null) {
        final protocol = _useHttps ? 'https' : 'http';
        _serverAddress = '$protocol://$_localIp:$port';
      }
    }
  }

  String _generateSalt() {
    final random =
        DateTime.now().microsecondsSinceEpoch.toString() + const Uuid().v4();
    return sha256.convert(utf8.encode(random)).toString().substring(0, 32);
  }

  String _hashPassword(String password, String salt) {
    final bytes = utf8.encode(password + salt);
    return sha256.convert(bytes).toString();
  }

  String _generateChallengeCode() {
    final random =
        DateTime.now().microsecondsSinceEpoch.toString() + const Uuid().v4();
    return sha256.convert(utf8.encode(random)).toString().substring(0, 16);
  }

  String _generateSessionId() {
    return const Uuid().v4();
  }

  Future<void> _initPassword() async {
    final prefs = await SharedPreferences.getInstance();
    _passwordHash = prefs.getString(_passwordHashKey);
    _passwordSalt = prefs.getString(_passwordSaltKey);
    _plainPassword = prefs.getString(_plainPasswordKey);

    if (_plainPassword == null || _plainPassword!.isEmpty) {
      if (_passwordHash != null && _passwordHash!.isNotEmpty) {
        print(
            'Plain password not found (old data format), clearing password. Please set a new password.');
        _passwordHash = null;
        _passwordSalt = null;
        _plainPassword = null;
        await prefs.remove(_passwordHashKey);
        await prefs.remove(_passwordSaltKey);
        await prefs.remove(_plainPasswordKey);
      }
    }
  }

  Future<void> setPassword(String password) async {
    final prefs = await SharedPreferences.getInstance();
    _passwordSalt = _generateSalt();
    _passwordHash = _hashPassword(password, _passwordSalt!);
    _plainPassword = password;
    await prefs.setString(_passwordHashKey, _passwordHash!);
    await prefs.setString(_passwordSaltKey, _passwordSalt!);
    await prefs.setString(_plainPasswordKey, _plainPassword!);
  }

  Future<void> clearPassword() async {
    final prefs = await SharedPreferences.getInstance();
    _passwordHash = null;
    _passwordSalt = null;
    _plainPassword = null;
    await prefs.remove(_passwordHashKey);
    await prefs.remove(_passwordSaltKey);
    await prefs.remove(_plainPasswordKey);
  }

  Future<void> _initAccessLogs() async {
    try {
      final appDocDir = await getApplicationDocumentsDirectory();
      final logFile = File('${appDocDir.path}/LocalSend/$_accessLogsFileName');

      if (await logFile.exists()) {
        final content = await logFile.readAsString();
        if (content.trim().isNotEmpty) {
          final List<String> lines = content.split('\n');
          _accessLogs.clear();
          for (final line in lines) {
            if (line.trim().isNotEmpty) {
              try {
                final logJson = jsonDecode(line);
                _accessLogs.add(
                    AccessLogEntry.fromJson(logJson as Map<String, dynamic>));
              } catch (e) {
                print('Failed to parse log line: $e');
              }
            }
          }
        }
      }
    } catch (e) {
      print('Failed to load access logs from file: $e');
    }
  }

  Future<void> _saveAccessLogs() async {
    try {
      final appDocDir = await getApplicationDocumentsDirectory();
      final logDir = Directory('${appDocDir.path}/LocalSend');
      if (!await logDir.exists()) {
        await logDir.create(recursive: true);
      }
      final logFile = File('${logDir.path}/$_accessLogsFileName');

      final lines = _accessLogs.map((e) => jsonEncode(e.toJson())).toList();
      await logFile.writeAsString(lines.join('\n'));
    } catch (e) {
      print('Failed to save access logs to file: $e');
    }
  }

  void _addAccessLog({
    required String ip,
    required bool success,
    required String userAgent,
    String? errorMessage,
    AccessLogType type = AccessLogType.passwordConfirm,
  }) {
    final browserInfo = _parseBrowser(userAgent);
    final osInfo = _parseOS(userAgent);

    final entry = AccessLogEntry(
      ip: ip,
      time: DateTime.now(),
      success: success,
      browserInfo: browserInfo,
      osInfo: osInfo,
      errorMessage: errorMessage,
      type: type,
    );

    _accessLogs.insert(0, entry);
    if (_accessLogs.length > 100) {
      _accessLogs.removeLast();
    }
    _saveAccessLogs();
    _eventController.add(AccessLogEvent(entry: entry));
  }

  void _addDebugLog(DebugLogEntry entry) {
    if (!_debugLogEnabled) return;

    _debugLogs.insert(0, entry);
    if (_debugLogs.length > 500) {
      _debugLogs.removeLast();
    }
    _debugLogController.add(entry);
    print(
        '[${entry.level.toUpperCase()}] [${entry.typeText}] ${entry.message}');
    if (entry.details != null) {
      print('  Details: ${jsonEncode(entry.details)}');
    }
  }

  void clearDebugLogs() {
    _debugLogs.clear();
  }

  String _parseBrowser(String userAgent) {
    if (userAgent.contains('Edg/')) return 'Edge';
    if (userAgent.contains('Chrome/')) return 'Chrome';
    if (userAgent.contains('Firefox/')) return 'Firefox';
    if (userAgent.contains('Safari/') && !userAgent.contains('Chrome')) {
      return 'Safari';
    }
    if (userAgent.contains('Opera/') || userAgent.contains('OPR/')) {
      return 'Opera';
    }
    return 'Unknown';
  }

  String _parseOS(String userAgent) {
    if (userAgent.contains('Windows NT 10')) return 'Windows 10/11';
    if (userAgent.contains('Windows NT 6.3')) return 'Windows 8.1';
    if (userAgent.contains('Windows NT 6.2')) return 'Windows 8';
    if (userAgent.contains('Windows NT 6.1')) return 'Windows 7';
    if (userAgent.contains('Windows')) return 'Windows';
    if (userAgent.contains('Android')) return 'Android';
    if (userAgent.contains('iPhone') || userAgent.contains('iPad')) {
      return 'iOS';
    }
    if (userAgent.contains('Mac OS X')) return 'macOS';
    if (userAgent.contains('Linux')) return 'Linux';
    return 'Unknown';
  }

  void clearAccessLogs() {
    _accessLogs.clear();
    _saveAccessLogs();
  }

  String _getOrCreateUserIdForIp(String ip) {
    if (_ipToUserId.containsKey(ip)) {
      return _ipToUserId[ip]!;
    }
    _userCounter++;
    final userId = '用户$_userCounter';
    _ipToUserId[ip] = userId;
    return userId;
  }

  void sendChatMessage({
    required String senderId,
    required String senderName,
    String? senderIp,
    required String content,
    bool isFromWeb = false,
  }) {
    final message = ChatMessage(
      id: const Uuid().v4(),
      senderId: senderId,
      senderName: senderName,
      senderIp: senderIp,
      content: content,
      timestamp: DateTime.now(),
      isFromWeb: isFromWeb,
    );
    _chatMessages.add(message);
    if (_chatMessages.length > 100) {
      final removedMsg = _chatMessages.removeAt(0);
      for (final sessionCache in _encryptedMessageCache.values) {
        sessionCache.remove(removedMsg.id);
      }
    }
    _chatEventController.add(message);
  }

  void clearChatMessages() {
    _chatMessages.clear();
    _encryptedMessageCache.clear();
  }

  void _startSessionCleanup() {
    _sessionCleanupTimer?.cancel();
    _sessionCleanupTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      final now = DateTime.now();
      final expiredSessions = _clientSessions.entries
          .where((e) => now.difference(e.value.lastHeartbeat) > sessionTimeout)
          .map((e) => e.key)
          .toList();

      for (final sessionId in expiredSessions) {
        _clientSessions.remove(sessionId);
        print('Session expired: $sessionId');
      }
    });
  }

  void _stopSessionCleanup() {
    _sessionCleanupTimer?.cancel();
    _sessionCleanupTimer = null;
  }

  bool _isSessionValid(String? sessionId) {
    if (sessionId == null) return false;
    final session = _clientSessions[sessionId];
    if (session == null) return false;
    if (!session.isAuthenticated) return false;
    if (DateTime.now().difference(session.lastHeartbeat) > sessionTimeout) {
      _clientSessions.remove(sessionId);
      return false;
    }
    return true;
  }

  void _updateHeartbeat(String sessionId) {
    final session = _clientSessions[sessionId];
    if (session != null) {
      session.lastHeartbeat = DateTime.now();
    }
  }

  Future<void> startServer() async {
    await _initDownloadDir();
    await _initPassword();
    await _initAccessLogs();

    _addDebugLog(DebugLogEntry.info(
      type: DebugLogType.system,
      message: '初始化服务...',
      details: {
        'port': port,
        'hasPassword': hasPassword,
      },
    ));

    final app = Router();

    app.get('/', _handleWebIndex);
    app.get('/api/auth/check', _handleAuthCheck);
    app.post('/api/auth/verify', _handleAuthVerify);
    app.post('/api/auth/heartbeat', _handleHeartbeat);
    app.get('/api/files', _handleListFiles);
    app.post('/api/upload', _handleWebUpload);
    app.get('/api/download/<filename>', _handleWebDownload);
    app.get('/api/info', _handleInfoRequest);
    app.post('/api/transfer/request', _handleTransferRequest);
    app.post('/api/transfer/accept', _handleTransferAccept);
    app.post('/api/transfer/reject', _handleTransferReject);
    app.post('/api/transfer/cancel', _handleTransferCancel);
    app.post('/api/transfer/file', _handleFileUpload);
    app.get('/api/chat/messages', _handleGetChatMessages);
    app.post('/api/chat/send', _handleSendChatMessage);
    app.post('/api/chat/clear', _handleClearChatMessages);
    app.get('/api/encryption/public-key', _handleGetPublicKey);
    app.post('/api/encryption/exchange-key', _handleExchangeKey);
    app.get('/api/encryption/web-public-key', _handleGetWebPublicKey);
    app.post('/api/encryption/web-exchange-key', _handleWebExchangeKey);

    final handler = const shelf.Pipeline()
        .addMiddleware(shelf.logRequests())
        .addHandler(app.call);

    bool httpsEnabled = false;
    try {
      _sslCertificateService = SSLCertificateService();
      await _sslCertificateService!.initialize();
      httpsEnabled = _sslCertificateService!.isInitialized;
    } catch (e) {
      print(
          'SSL certificate service initialization failed, falling back to HTTP: $e');
      httpsEnabled = false;
    }

    bool ipv4HttpsStarted = false;
    if (httpsEnabled) {
      try {
        _server = await HttpServer.bindSecure(
          InternetAddress.anyIPv4,
          port,
          _sslCertificateService!.securityContext,
        );
        shelf_io.serveRequests(_server!, handler);
        _useHttps = true;
        ipv4HttpsStarted = true;
        print('IPv4 HTTPS server started on port $port');

        _addDebugLog(DebugLogEntry.info(
          type: DebugLogType.system,
          message: 'IPv4 HTTPS 服务器启动',
          details: {
            'port': port,
            'address': '0.0.0.0',
            'protocol': 'https',
          },
        ));
      } catch (e) {
        print('Failed to start IPv4 HTTPS server, falling back to HTTP: $e');
        ipv4HttpsStarted = false;
      }
    }

    if (!ipv4HttpsStarted) {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
      shelf_io.serveRequests(_server!, handler);
      _useHttps = false;
      print('IPv4 HTTP server started on port $port');

      _addDebugLog(DebugLogEntry.info(
        type: DebugLogType.system,
        message: 'IPv4 HTTP 服务器启动',
        details: {
          'port': port,
          'address': '0.0.0.0',
          'protocol': 'http',
        },
      ));
    }

    bool ipv6HttpsStarted = false;
    if (httpsEnabled) {
      try {
        _serverIPv6 = await HttpServer.bindSecure(
          InternetAddress.anyIPv6,
          port,
          _sslCertificateService!.securityContext,
          v6Only: true,
        );
        shelf_io.serveRequests(_serverIPv6!, handler);
        _useHttpsIPv6 = true;
        ipv6HttpsStarted = true;
        print('IPv6 HTTPS server started on port $port');

        _addDebugLog(DebugLogEntry.info(
          type: DebugLogType.system,
          message: 'IPv6 HTTPS 服务器启动',
          details: {
            'port': port,
            'v6Only': true,
            'protocol': 'https',
          },
        ));
      } catch (e) {
        print(
            'Failed to start IPv6 HTTPS server (v6Only), falling back to HTTP: $e');
        ipv6HttpsStarted = false;
      }
    }

    if (!ipv6HttpsStarted) {
      try {
        _serverIPv6 = await HttpServer.bind(
          InternetAddress.anyIPv6,
          port,
          v6Only: true,
        );
        shelf_io.serveRequests(_serverIPv6!, handler);
        _useHttpsIPv6 = false;
        print('IPv6 HTTP server started on port $port');

        _addDebugLog(DebugLogEntry.info(
          type: DebugLogType.system,
          message: 'IPv6 HTTP 服务器启动',
          details: {
            'port': port,
            'v6Only': true,
            'protocol': 'http',
          },
        ));
      } catch (e) {
        print('Failed to start IPv6 server (v6Only): $e');

        _addDebugLog(DebugLogEntry.warning(
          type: DebugLogType.system,
          message: 'IPv6 服务器启动失败 (v6Only)',
          details: {
            'error': e.toString(),
          },
        ));

        try {
          _serverIPv6 = await HttpServer.bind(InternetAddress.anyIPv6, port);
          shelf_io.serveRequests(_serverIPv6!, handler);
          _useHttpsIPv6 = false;
          print('IPv6 server started (dual-stack) on port $port');

          _addDebugLog(DebugLogEntry.info(
            type: DebugLogType.system,
            message: 'IPv6 服务器启动 (双栈)',
            details: {
              'port': port,
              'protocol': 'http',
            },
          ));
        } catch (e2) {
          print('Failed to start IPv6 server in dual-stack mode: $e2');
          _serverIPv6 = null;

          _addDebugLog(DebugLogEntry.error(
            type: DebugLogType.system,
            message: 'IPv6 服务器启动失败',
            details: {
              'error': e2.toString(),
            },
          ));
        }
      }
    }

    final protocol = _useHttps ? 'https' : 'http';
    if (_localIp != null) {
      _serverAddress = '$protocol://$_localIp:$port';
    } else {
      _serverAddress = '$protocol://127.0.0.1:$port';
    }

    if (_serverIPv6 != null && _localIpIPv6 != null) {
      final protocolIPv6 = _useHttpsIPv6 ? 'https' : 'http';
      _serverAddressIPv6 = '$protocolIPv6://[$_localIpIPv6]:$port';
    }

    _startSessionCleanup();

    print('Web server running at $_serverAddress');
    if (_serverAddressIPv6 != null) {
      print('IPv6 Web server running at $_serverAddressIPv6');
    }

    _addDebugLog(DebugLogEntry.info(
      type: DebugLogType.system,
      message: 'Web 服务就绪',
      details: {
        'ipv4Address': _serverAddress,
        'ipv6Address': _serverAddressIPv6,
      },
    ));
  }

  Future<shelf.Response> _handleAuthCheck(shelf.Request request) async {
    final clientIp = request.headers['x-forwarded-for'] ??
        request.headers['x-real-ip'] ??
        (request.context['shelf.io.connection_info'] as HttpConnectionInfo?)
            ?.remoteAddress
            .address ??
        'unknown';
    final userAgent = request.headers['user-agent'] ?? 'Unknown';

    _addDebugLog(DebugLogEntry.info(
      type: DebugLogType.auth,
      message: '收到认证检查请求',
      details: {
        'clientIp': clientIp,
        'userAgent': userAgent,
        'requiresPassword': hasPassword,
      },
    ));

    final salt = hasPassword ? (_passwordSalt ?? '') : '';

    final challengeId = _generateSessionId();
    final challenge = _generateChallengeCode();
    _clientChallenges[challengeId] = challenge;

    _addDebugLog(DebugLogEntry.debug(
      type: DebugLogType.auth,
      message: '生成挑战码',
      details: {
        'challengeId': challengeId,
        'challenge': challenge,
      },
    ));

    return shelf.Response.ok(
      jsonEncode({
        'requiresPassword': hasPassword,
        'salt': salt,
        'challenge': challenge,
        'challengeId': challengeId,
      }),
      headers: {'Content-Type': 'application/json'},
    );
  }

  Future<shelf.Response> _handleAuthVerify(shelf.Request request) async {
    final clientIp = request.headers['x-forwarded-for'] ??
        request.headers['x-real-ip'] ??
        (request.context['shelf.io.connection_info'] as HttpConnectionInfo?)
            ?.remoteAddress
            .address ??
        'unknown';
    final userAgent = request.headers['user-agent'] ?? 'Unknown';

    if (!hasPassword) {
      _addDebugLog(DebugLogEntry.debug(
        type: DebugLogType.auth,
        message: '无需密码，直接通过',
        details: {
          'clientIp': clientIp,
        },
      ));

      final sessionId = _generateSessionId();
      _clientSessions[sessionId] = ClientSession(
        sessionId: sessionId,
        clientIp: clientIp,
        lastHeartbeat: DateTime.now(),
        isAuthenticated: true,
      );

      _addDebugLog(DebugLogEntry.info(
        type: DebugLogType.auth,
        message: '会话创建成功',
        details: {
          'sessionId': sessionId,
        },
      ));

      _addAccessLog(
        ip: clientIp,
        success: true,
        userAgent: userAgent,
      );

      return shelf.Response.ok(
        jsonEncode({
          'success': true,
          'sessionId': sessionId,
        }),
        headers: {'Content-Type': 'application/json'},
      );
    }

    if (_passwordSalt == null || _passwordSalt!.isEmpty) {
      _addDebugLog(DebugLogEntry.error(
        type: DebugLogType.auth,
        message: '密码盐值为空',
        details: null,
      ));

      print('Error: Password salt is null or empty during verification');
      _addAccessLog(
        ip: clientIp,
        success: false,
        userAgent: userAgent,
        errorMessage: '服务器密码配置错误',
      );
      return shelf.Response.ok(
        jsonEncode({'success': false, 'error': '服务器密码配置错误，请重新设置密码'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    try {
      final body = await request.readAsString();
      print('  raw request body: $body');
      final data = jsonDecode(body) as Map<String, dynamic>;
      final clientHash = data['hash'] as String?;
      final requestChallengeId = data['challengeId'] as String?;

      _addDebugLog(DebugLogEntry.debug(
        type: DebugLogType.auth,
        message: '解析验证请求',
        details: {
          'clientHash': clientHash,
          'requestChallengeId': requestChallengeId,
        },
      ));

      print('  parsed clientHash: $clientHash');
      print('  requestChallengeId: $requestChallengeId');

      if (clientHash == null || clientHash.isEmpty) {
        _addDebugLog(DebugLogEntry.warning(
          type: DebugLogType.auth,
          message: '客户端未提供密码哈希',
          details: null,
        ));

        _addAccessLog(
          ip: clientIp,
          success: false,
          userAgent: userAgent,
          errorMessage: '未提供密码',
        );
        return shelf.Response.ok(
          jsonEncode({'success': false, 'error': '未提供密码'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      final challenge = requestChallengeId != null
          ? _clientChallenges[requestChallengeId]
          : null;

      if (challenge == null || challenge.isEmpty) {
        _addDebugLog(DebugLogEntry.error(
          type: DebugLogType.auth,
          message: '挑战码不存在或已过期',
          details: {
            'requestChallengeId': requestChallengeId,
          },
        ));

        print('Error: No challenge code for challengeId: $requestChallengeId');
        _addAccessLog(
          ip: clientIp,
          success: false,
          userAgent: userAgent,
          errorMessage: '请先获取挑战码',
        );
        return shelf.Response.ok(
          jsonEncode({
            'success': false,
            'error': 'challenge_required',
            'errorMessage': '请刷新页面重试'
          }),
          headers: {'Content-Type': 'application/json'},
        );
      }

      String expectedHash;
      String hashInput;

      if (_plainPassword == null || _plainPassword!.isEmpty) {
        _addDebugLog(DebugLogEntry.error(
          type: DebugLogType.auth,
          message: '明文密码未找到，请重新设置密码',
          details: null,
        ));

        print('Error: Plain password is null or empty during verification');
        _addAccessLog(
          ip: clientIp,
          success: false,
          userAgent: userAgent,
          errorMessage: '服务器密码配置错误，请重新设置密码',
        );
        return shelf.Response.ok(
          jsonEncode({'success': false, 'error': '服务器密码配置错误，请重新设置密码'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      hashInput = _plainPassword! + challenge;
      final hashInputBytes = utf8.encode(hashInput);
      expectedHash = sha256.convert(hashInputBytes).toString();

      final serverPasswordBytes = utf8.encode(_plainPassword!);
      final challengeBytes = utf8.encode(challenge);

      final bytesHex = hashInputBytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join(' ');

      _addDebugLog(DebugLogEntry.debug(
        type: DebugLogType.auth,
        message: '服务器端计算哈希',
        details: {
          'plainPassword': _plainPassword,
          'plainPasswordLength': _plainPassword!.length,
          'plainPasswordBytesHex': serverPasswordBytes
              .map((b) => b.toRadixString(16).padLeft(2, '0'))
              .join(' '),
          'challenge': challenge,
          'challengeLength': challenge.length,
          'challengeBytesHex': challengeBytes
              .map((b) => b.toRadixString(16).padLeft(2, '0'))
              .join(' '),
          'hashInput': hashInput,
          'hashInputLength': hashInput.length,
          'hashInputBytesLength': hashInputBytes.length,
          'hashInputBytesHex': bytesHex,
          'expectedHash': expectedHash,
          'clientHash': clientHash,
        },
      ));

      print('Auth debug:');
      print('  clientIp: $clientIp');
      print('  _passwordHash: ${_passwordHash ?? "null"}');
      print('  _plainPassword: ${_plainPassword ?? "null"}');
      print('  challengeId: $requestChallengeId');
      print('  challenge: $challenge');
      print('  hashInput: $hashInput');
      print('  clientHash: $clientHash');
      print('  expectedHash: $expectedHash');
      print('  match: ${clientHash == expectedHash}');

      if (clientHash == expectedHash) {
        _addDebugLog(DebugLogEntry.info(
          type: DebugLogType.auth,
          message: '密码验证成功',
          details: {
            'clientIp': clientIp,
          },
        ));

        final sessionId = _generateSessionId();
        _clientSessions[sessionId] = ClientSession(
          sessionId: sessionId,
          clientIp: clientIp,
          lastHeartbeat: DateTime.now(),
          isAuthenticated: true,
        );

        _clientChallenges.remove(requestChallengeId);

        _addDebugLog(DebugLogEntry.info(
          type: DebugLogType.auth,
          message: '创建认证会话',
          details: {
            'sessionId': sessionId,
          },
        ));

        _addAccessLog(
          ip: clientIp,
          success: true,
          userAgent: userAgent,
        );

        return shelf.Response.ok(
          jsonEncode({
            'success': true,
            'sessionId': sessionId,
          }),
          headers: {'Content-Type': 'application/json'},
        );
      } else {
        _addDebugLog(DebugLogEntry.warning(
          type: DebugLogType.auth,
          message: '密码验证失败',
          details: {
            'clientHash': clientHash,
            'expectedHash': expectedHash,
          },
        ));

        _addAccessLog(
          ip: clientIp,
          success: false,
          userAgent: userAgent,
          errorMessage: '密码错误',
        );

        _clientChallenges.remove(requestChallengeId);

        return shelf.Response.ok(
          jsonEncode({'success': false, 'error': '密码错误'}),
          headers: {'Content-Type': 'application/json'},
        );
      }
    } catch (e) {
      _addDebugLog(DebugLogEntry.error(
        type: DebugLogType.auth,
        message: '验证异常',
        details: {
          'error': e.toString(),
        },
      ));

      _addAccessLog(
        ip: clientIp,
        success: false,
        userAgent: userAgent,
        errorMessage: '验证失败: $e',
      );
      return shelf.Response.ok(
        jsonEncode({'success': false, 'error': '验证失败'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  }

  Future<shelf.Response> _handleHeartbeat(shelf.Request request) async {
    final sessionId = request.headers['x-session-id'];
    if (!_isSessionValid(sessionId)) {
      return shelf.Response.forbidden(
        jsonEncode({'error': '会话无效或已过期'}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    _updateHeartbeat(sessionId!);

    return shelf.Response.ok(
      jsonEncode({'success': true}),
      headers: {'Content-Type': 'application/json'},
    );
  }

  shelf.Response _checkAuth(shelf.Request request) {
    if (!hasPassword) {
      return shelf.Response.ok('{"authenticated": true}',
          headers: {'Content-Type': 'application/json'});
    }

    final sessionId = request.headers['x-session-id'] ??
        request.url.queryParameters['sessionId'];

    if (!_isSessionValid(sessionId)) {
      return shelf.Response.forbidden(
        jsonEncode({'error': '需要先验证密码', 'requireAuth': true}),
        headers: {'Content-Type': 'application/json'},
      );
    }

    _updateHeartbeat(sessionId!);
    return shelf.Response.ok('{"authenticated": true}',
        headers: {'Content-Type': 'application/json'});
  }

  Future<shelf.Response> _handleGetChatMessages(shelf.Request request) async {
    if (hasPassword) {
      final authCheck = _checkAuth(request);
      if (authCheck.statusCode != 200) return authCheck;
    }

    final sessionId = request.headers['x-session-id'] ??
        request.url.queryParameters['sessionId'];

    _addDebugLog(DebugLogEntry.debug(
      type: DebugLogType.chat,
      message: '获取聊天消息',
      details: {
        'sessionId': sessionId,
        'hasWebSessionAESKey': sessionId != null
            ? _webSessionAESKeys.containsKey(sessionId)
            : false,
        'hasEncryptionServiceKey': sessionId != null
            ? _encryptionService.getAESKey(sessionId) != null
            : false,
        'messageCount': _chatMessages.length,
      },
    ));

    final messagesJson = _chatMessages.map((msg) {
      final msgJson = msg.toJson();
      if (sessionId != null && _webSessionAESKeys.containsKey(sessionId)) {
        try {
          if (!_encryptedMessageCache.containsKey(sessionId)) {
            _encryptedMessageCache[sessionId] = {};
          }

          final sessionCache = _encryptedMessageCache[sessionId]!;
          if (sessionCache.containsKey(msg.id)) {
            msgJson['content'] = sessionCache[msg.id];
            msgJson['encrypted'] = true;
          } else {
            final encryptedContent =
                _encryptionService.encryptWithAES(msg.content, sessionId);
            sessionCache[msg.id] = encryptedContent;
            msgJson['content'] = encryptedContent;
            msgJson['encrypted'] = true;
          }
        } catch (e) {
          _addDebugLog(DebugLogEntry.error(
            type: DebugLogType.chat,
            message: '加密聊天消息失败',
            details: {'error': e.toString()},
          ));
        }
      }
      return msgJson;
    }).toList();

    return shelf.Response.ok(
      jsonEncode({'messages': messagesJson}),
      headers: {'Content-Type': 'application/json'},
    );
  }

  bool _isValidBase64(String str) {
    try {
      base64Decode(str);
      return true;
    } catch (e) {
      return false;
    }
  }

  Future<shelf.Response> _handleSendChatMessage(shelf.Request request) async {
    if (hasPassword) {
      final authCheck = _checkAuth(request);
      if (authCheck.statusCode != 200) return authCheck;
    }
    try {
      final clientIp = request.headers['x-forwarded-for'] ??
          request.headers['x-real-ip'] ??
          (request.context['shelf.io.connection_info'] as HttpConnectionInfo?)
              ?.remoteAddress
              .address ??
          'unknown';

      final body = await request.readAsString();
      final data = jsonDecode(body) as Map<String, dynamic>;
      final content = data['content'] as String?;
      final sessionId =
          request.headers['x-session-id'] ?? data['sessionId'] as String?;

      if (content == null || content.trim().isEmpty) {
        return shelf.Response.ok(
          jsonEncode({'success': false, 'error': '消息内容不能为空'}),
          headers: {'Content-Type': 'application/json'},
        );
      }

      _addDebugLog(DebugLogEntry.debug(
        type: DebugLogType.chat,
        message: '收到来自网页端的消息',
        details: {
          'clientIp': clientIp,
          'sessionId': sessionId,
          'content': content,
          'contentLength': content.length,
          'hasWebSessionAESKey': sessionId != null
              ? _webSessionAESKeys.containsKey(sessionId)
              : false,
        },
      ));

      String decryptedContent = content;
      if (sessionId != null && _webSessionAESKeys.containsKey(sessionId)) {
        try {
          _addDebugLog(DebugLogEntry.debug(
            type: DebugLogType.chat,
            message: '尝试解密来自网页端的消息',
            details: {
              'content': content,
              'contentLength': content.length,
              'isBase64': _isValidBase64(content),
            },
          ));

          decryptedContent =
              _encryptionService.decryptWithAES(content, sessionId);
          _addDebugLog(DebugLogEntry.debug(
            type: DebugLogType.chat,
            message: '解密收到的聊天消息',
            details: {
              'sessionId': sessionId,
              'encryptedContent': content,
              'decryptedContent': decryptedContent,
              'decryptedContentLength': decryptedContent.length,
            },
          ));
        } catch (e) {
          _addDebugLog(DebugLogEntry.warning(
            type: DebugLogType.chat,
            message: '解密聊天消息失败，可能是明文消息，直接使用',
            details: {'error': e.toString()},
          ));
          decryptedContent = content;
        }
      }

      _addDebugLog(DebugLogEntry.debug(
        type: DebugLogType.chat,
        message: '最终要存储的消息内容',
        details: {
          'decryptedContent': decryptedContent,
          'clientIp': clientIp,
          'isFromWeb': true,
        },
      ));

      final userId = _getOrCreateUserIdForIp(clientIp);
      sendChatMessage(
        senderId: clientIp,
        senderName: userId,
        senderIp: clientIp,
        content: decryptedContent,
        isFromWeb: true,
      );
      return shelf.Response.ok(
        jsonEncode({'success': true}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (e) {
      _addDebugLog(DebugLogEntry.error(
        type: DebugLogType.chat,
        message: '发送消息失败',
        details: {'error': e.toString()},
      ));
      return shelf.Response.ok(
        jsonEncode({'success': false, 'error': '发送消息失败'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  }

  Future<shelf.Response> _handleClearChatMessages(shelf.Request request) async {
    if (hasPassword) {
      final authCheck = _checkAuth(request);
      if (authCheck.statusCode != 200) return authCheck;
    }

    try {
      clearChatMessages();
      _addDebugLog(DebugLogEntry.info(
        type: DebugLogType.chat,
        message: '聊天消息已清除',
      ));
      return shelf.Response.ok(
        jsonEncode({'success': true}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (e) {
      _addDebugLog(DebugLogEntry.error(
        type: DebugLogType.chat,
        message: '清除聊天消息失败',
        details: {'error': e.toString()},
      ));
      return shelf.Response.ok(
        jsonEncode({'success': false, 'error': '清除聊天消息失败'}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  }

  Future<shelf.Response> _handleWebIndex(shelf.Request request) async {
    final clientIp = request.headers['x-forwarded-for'] ??
        request.headers['x-real-ip'] ??
        (request.context['shelf.io.connection_info'] as HttpConnectionInfo?)
            ?.remoteAddress
            .address ??
        'unknown';
    final userAgent = request.headers['user-agent'] ?? 'Unknown';

    _addAccessLog(
      ip: clientIp,
      success: true,
      userAgent: userAgent,
      type: AccessLogType.loginAttempt,
    );

    final html = _getWebHtml();
    return shelf.Response.ok(
      html,
      headers: {'Content-Type': 'text/html; charset=utf-8'},
    );
  }

  String _getWebHtml() {
    return '''
<!DOCTYPE html>
<html lang="zh-CN">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>本地传输 - 文件传输</title>
    <style>
        * { box-sizing: border-box; margin: 0; padding: 0; }
        body {
            font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif;
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            min-height: 100vh;
            padding: 5px;
        }
        .container {
            max-width: 800px;
            margin: 0 auto;
        }
        h1 {
            color: white;
            text-align: center;
            margin-bottom: 5px;
            font-size: 18px;
        }
        .card {
            background: white;
            border-radius: 12px;
            padding: 10px;
            margin-bottom: 8px;
            box-shadow: 0 2px 10px rgba(0,0,0,0.1);
        }
        .password-card {
            max-width: 400px;
            margin: 50px auto;
        }
        .password-card h2 {
            text-align: center;
            margin-bottom: 15px;
            color: #333;
            font-size: 20px;
        }
        .password-card input {
            width: 100%;
            padding: 14px;
            border: 2px solid #eee;
            border-radius: 10px;
            font-size: 16px;
            margin-bottom: 12px;
        }
        .password-card input:focus {
            outline: none;
            border-color: #667eea;
        }
        .error-box {
            background: #ffebee;
            color: #c62828;
            padding: 10px;
            border-radius: 8px;
            margin-bottom: 12px;
            text-align: center;
            display: none;
        }
        .error-box.show { display: block; }
        .upload-area {
            border: 3px dashed #667eea;
            border-radius: 16px;
            padding: 30px 20px;
            text-align: center;
            cursor: pointer;
            transition: all 0.3s cubic-bezier(0.4, 0, 0.2, 1);
            background: linear-gradient(135deg, #f8f9ff 0%, #f0f4ff 100%);
            box-shadow: 0 2px 8px rgba(102, 126, 234, 0.1);
        }
        .upload-area:hover, .upload-area.dragover {
            background: linear-gradient(135deg, #e8ecff 0%, #dce4ff 100%);
            border-color: #764ba2;
            transform: scale(1.03);
            box-shadow: 0 8px 24px rgba(102, 126, 234, 0.2);
        }
        .upload-area input { display: none; }
        .upload-icon { font-size: 42px; margin-bottom: 8px; }
        .btn {
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            color: white;
            border: none;
            padding: 12px 16px;
            border-radius: 12px;
            cursor: pointer;
            font-size: 15px;
            font-weight: 600;
            width: 100%;
            margin-top: 10px;
            box-shadow: 0 4px 14px rgba(102, 126, 234, 0.35);
            transition: all 0.3s cubic-bezier(0.4, 0, 0.2, 1);
        }
        .btn:hover { 
            opacity: 0.95; 
            transform: translateY(-2px) scale(1.01); 
            box-shadow: 0 8px 20px rgba(102, 126, 234, 0.45); 
        }
        .btn:active { 
            transform: translateY(0) scale(0.99); 
        }
        .btn:disabled { 
            opacity: 0.5; 
            cursor: not-allowed; 
            transform: none; 
            box-shadow: none; 
            background: #ccc;
        }
        .file-list { margin-top: 15px; }
        .file-item {
            display: flex;
            align-items: center;
            justify-content: space-between;
            padding: 12px 10px;
            border-bottom: 1px solid #f0f0f0;
            border-radius: 10px;
            transition: all 0.3s cubic-bezier(0.4, 0, 0.2, 1);
            margin-bottom: 4px;
        }
        .file-item:hover { 
            background: linear-gradient(135deg, #f8f9ff 0%, #f0f4ff 100%);
            transform: translateX(4px);
            box-shadow: 0 2px 8px rgba(102, 126, 234, 0.1);
        }
        .file-item:last-child { 
            border-bottom: none; 
            margin-bottom: 0;
        }
        .file-info { flex: 1; margin-right: 12px; }
        .file-name { 
            font-weight: 600; 
            word-break: break-all; 
            font-size: 14px; 
            line-height: 1.4;
            color: #2d3748;
        }
        .file-size { 
            color: #718096; 
            font-size: 12px; 
            margin-top: 4px;
            font-weight: 500;
        }
        .file-actions button {
            color: #667eea;
            padding: 8px 14px;
            border-radius: 10px;
            background: linear-gradient(135deg, #f0f4ff 0%, #e8ecff 100%);
            border: none;
            cursor: pointer;
            font-size: 13px;
            font-weight: 600;
            transition: all 0.3s cubic-bezier(0.4, 0, 0.2, 1);
            box-shadow: 0 2px 6px rgba(102, 126, 234, 0.15);
        }
        .file-actions button:hover { 
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            color: white;
            transform: scale(1.05);
            box-shadow: 0 4px 12px rgba(102, 126, 234, 0.35);
        }
        .file-actions button.downloading { 
            opacity: 0.6; 
            transform: none; 
            box-shadow: none;
        }
        .progress-bar {
            height: 6px;
            background: #f0f0f0;
            border-radius: 3px;
            margin-top: 10px;
            overflow: hidden;
        }
        .progress-fill {
            height: 100%;
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            transition: width 0.3s ease;
            border-radius: 3px;
        }
        .status { text-align: center; padding: 8px; color: #666; font-size: 14px; }
        .empty { text-align: center; color: #999; padding: 30px 20px; font-size: 14px; }
        .download-progress {
            position: fixed;
            top: 0;
            left: 0;
            right: 0;
            background: rgba(0,0,0,0.85);
            color: white;
            padding: 12px;
            text-align: center;
            z-index: 1000;
            display: none;
            backdrop-filter: blur(5px);
        }
        .download-progress.show { display: block; }
        .main-content { display: none; }
        .main-content.show { display: block; }
        .tabs {
            display: flex;
            margin-bottom: 8px;
            background: white;
            border-radius: 14px;
            overflow: hidden;
            box-shadow: 0 4px 16px rgba(0,0,0,0.12);
        }
        .tab {
            flex: 1;
            padding: 12px 8px;
            text-align: center;
            cursor: pointer;
            background: #f8f9fa;
            border: none;
            font-size: 14px;
            font-weight: 600;
            transition: all 0.3s ease;
            color: #555;
        }
        .tab:hover { 
            background: linear-gradient(135deg, #f0f4ff 0%, #e8ecff 100%);
            color: #667eea;
        }
        .tab.active {
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            color: white;
            box-shadow: 0 4px 12px rgba(102, 126, 234, 0.4);
        }
        .chat-container {
            display: none;
            flex-direction: column;
            height: calc(100vh - 100px);
            min-height: 400px;
        }
        .chat-container.show { display: flex; }
        .file-container { display: block; }
        .file-container.hide { display: none; }
        .chat-messages {
            flex: 1;
            overflow-y: auto;
            padding: 8px;
            background: linear-gradient(180deg, #f8f9fa 0%, #eef2f7 100%);
            border-radius: 10px;
            margin-bottom: 8px;
        }
        .chat-message {
            margin-bottom: 6px;
            display: flex;
        }
        .chat-message.sent {
            justify-content: flex-end;
        }
        .chat-message.received {
            justify-content: flex-start;
        }
        .message-bubble {
            max-width: 85%;
            padding: 8px 12px;
            border-radius: 14px;
            word-wrap: break-word;
            font-size: 14px;
            line-height: 1.3;
        }
        .chat-message.sent .message-bubble {
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            color: white;
            border-bottom-right-radius: 4px;
            box-shadow: 0 2px 8px rgba(102, 126, 234, 0.3);
        }
        .chat-message.received .message-bubble {
            background: white;
            color: #333;
            border-bottom-left-radius: 4px;
            box-shadow: 0 2px 6px rgba(0,0,0,0.08);
        }
        .message-sender {
            font-size: 11px;
            font-weight: 600;
            opacity: 0.8;
            margin-bottom: 4px;
        }
        .chat-message.sent .message-sender {
            color: rgba(255,255,255,0.9);
        }
        .chat-message.received .message-sender {
            color: #667eea;
        }
        .message-time {
            font-size: 10px;
            opacity: 0.6;
            margin-top: 4px;
            text-align: right;
        }
        .chat-input-container {
            display: flex;
            gap: 6px;
            align-items: center;
        }
        .chat-input {
            flex: 1;
            padding: 12px 16px;
            border: 2px solid #e8e8e8;
            border-radius: 20px;
            font-size: 15px;
            transition: all 0.3s cubic-bezier(0.4, 0, 0.2, 1);
            background: #f8f9fa;
        }
        .chat-input:focus {
            outline: none;
            border-color: #667eea;
            background: white;
            box-shadow: 0 0 0 4px rgba(102, 126, 234, 0.15);
        }
        .send-btn {
            width: 44px;
            height: 44px;
            border-radius: 50%;
            border: none;
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            color: white;
            font-size: 18px;
            cursor: pointer;
            transition: all 0.3s cubic-bezier(0.4, 0, 0.2, 1);
            box-shadow: 0 4px 12px rgba(102, 126, 234, 0.35);
            flex-shrink: 0;
        }
        .send-btn:hover { 
            transform: scale(1.1); 
            box-shadow: 0 6px 16px rgba(102, 126, 234, 0.45); 
        }
        .send-btn:active { 
            transform: scale(1.05); 
        }
        .send-btn:disabled { 
            opacity: 0.5; 
            cursor: not-allowed; 
            transform: none; 
            box-shadow: none; 
        }
        .debug-toggle-container {
            display: flex;
            align-items: center;
            justify-content: flex-end;
            padding: 8px 0;
        }
        .debug-toggle {
            display: flex;
            align-items: center;
            gap: 6px;
            color: white;
            font-size: 13px;
            cursor: pointer;
        }
        .debug-toggle input[type="checkbox"] {
            width: 18px;
            height: 18px;
            cursor: pointer;
        }
        .debug-card {
            display: none;
            background: #1a1a2e;
            color: #e0e0e0;
            border-radius: 12px;
            padding: 15px;
            margin-bottom: 10px;
            box-shadow: 0 2px 10px rgba(0,0,0,0.1);
            font-family: 'Consolas', 'Monaco', monospace;
            font-size: 11px;
        }
        .debug-card.show {
            display: block;
        }
        .debug-card h2 {
            margin-bottom: 12px;
            color: #667eea;
            font-size: 15px;
        }
        .debug-header {
            display: flex;
            justify-content: space-between;
            align-items: center;
            margin-bottom: 12px;
        }
        .debug-clear-btn {
            background: #e74c3c;
            color: white;
            border: none;
            padding: 6px 10px;
            border-radius: 6px;
            cursor: pointer;
            font-size: 12px;
        }
        .debug-clear-btn:hover {
            background: #c0392b;
        }
        .debug-log-container {
            max-height: 250px;
            overflow-y: auto;
            background: #16213e;
            border-radius: 8px;
            padding: 8px;
        }
        .debug-log-item {
            padding: 5px 0;
            border-bottom: 1px solid #2a2a4a;
            line-height: 1.4;
        }
        .debug-log-item:last-child {
            border-bottom: none;
        }
        .debug-log-time {
            color: #888;
            margin-right: 6px;
        }
        .debug-log-type {
            display: inline-block;
            padding: 2px 5px;
            border-radius: 3px;
            font-size: 10px;
            margin-right: 6px;
            font-weight: bold;
        }
        .debug-log-type.auth {
            background: #3498db;
            color: white;
        }
        .debug-log-type.hash {
            background: #9b59b6;
            color: white;
        }
        .debug-log-type.info {
            background: #27ae60;
            color: white;
        }
        .debug-log-type.error {
            background: #e74c3c;
            color: white;
        }
        .debug-log-message {
            color: #e0e0e0;
        }
        .debug-log-details {
            margin-top: 3px;
            padding-left: 16px;
            color: #aaa;
            font-size: 10px;
        }
    </style>
</head>
<body>
    <div class="download-progress" id="downloadProgress">
        <div id="downloadStatus">正在下载...</div>
        <div class="progress-bar" style="margin-top:10px;max-width:300px;margin-left:auto;margin-right:auto;">
            <div class="progress-fill" id="downloadProgressFill" style="width:0%"></div>
        </div>
    </div>
    
    <div class="container">
        <h1>本地文件传输</h1>
        
        <div class="debug-toggle-container">
            <label class="debug-toggle">
                <input type="checkbox" id="debugToggle" onchange="toggleDebug()">
                <span>🔧 调试日志</span>
            </label>
        </div>
        
        <div class="debug-card" id="debugCard">
            <div class="debug-header">
                <h2>📋 调试日志</h2>
                <button class="debug-clear-btn" onclick="clearDebugLogs()">清空</button>
            </div>
            <div class="debug-log-container" id="debugLogContainer">
                <div style="color: #888; text-align: center; padding: 20px;">暂无调试日志</div>
            </div>
        </div>
        
        <div class="card password-card" id="passwordCard">
            <h2>🔐 请输入密码</h2>
            <div class="error-box" id="errorBox">密码错误，请重试</div>
            <input type="password" id="passwordInput" placeholder="请输入访问密码" autofocus>
            <button class="btn" id="loginBtn">验证</button>
        </div>
        
        <div class="main-content" id="mainContent">
            <div class="tabs">
                <button class="tab active" id="fileTab" onclick="switchTab('file')">📁 文件传输</button>
                <button class="tab" id="chatTab" onclick="switchTab('chat')">💬 消息聊天</button>
            </div>
            
            <div class="file-container" id="fileContainer">
                <div class="card">
                    <div class="upload-area" id="dropZone">
                        <div class="upload-icon">📁</div>
                        <p>点击或拖拽文件到此处上传</p>
                        <input type="file" id="fileInput" multiple>
                    </div>
                    <button class="btn" id="uploadBtn" disabled>上传选中的文件</button>
                    <div class="progress-bar" id="progressBar" style="display:none">
                        <div class="progress-fill" id="progressFill" style="width:0%"></div>
                    </div>
                    <div class="status" id="status"></div>
                </div>
                
                <div class="card">
                    <h2 style="margin-bottom:15px">电脑上的文件</h2>
                    <div class="file-list" id="fileList">
                        <div class="empty">加载中...</div>
                    </div>
                </div>
            </div>
            
            <div class="chat-container" id="chatContainer">
                <div class="card" style="display:flex;flex-direction:column;height:100%;padding:8px;">
                    <div class="chat-messages" id="chatMessages" style="margin-bottom:6px;flex:1;">
                        <div class="empty">暂无消息</div>
                    </div>
                    <div class="chat-input-container">
                        <input type="text" class="chat-input" id="chatInput" placeholder="输入消息...">
                        <button class="send-btn" id="sendBtn">➤</button>
                    </div>
                </div>
            </div>
        </div>
    </div>
    
    <script>
        const passwordCard = document.getElementById('passwordCard');
        const mainContent = document.getElementById('mainContent');
        const passwordInput = document.getElementById('passwordInput');
        const loginBtn = document.getElementById('loginBtn');
        const errorBox = document.getElementById('errorBox');
        const dropZone = document.getElementById('dropZone');
        const fileInput = document.getElementById('fileInput');
        const uploadBtn = document.getElementById('uploadBtn');
        const progressBar = document.getElementById('progressBar');
        const progressFill = document.getElementById('progressFill');
        const status = document.getElementById('status');
        const fileList = document.getElementById('fileList');
        const downloadProgress = document.getElementById('downloadProgress');
        const downloadStatus = document.getElementById('downloadStatus');
        const downloadProgressFill = document.getElementById('downloadProgressFill');
        const fileTab = document.getElementById('fileTab');
        const chatTab = document.getElementById('chatTab');
        const fileContainer = document.getElementById('fileContainer');
        const chatContainer = document.getElementById('chatContainer');
        const chatMessages = document.getElementById('chatMessages');
        const chatInput = document.getElementById('chatInput');
        const sendBtn = document.getElementById('sendBtn');
        const debugToggle = document.getElementById('debugToggle');
        const debugCard = document.getElementById('debugCard');
        const debugLogContainer = document.getElementById('debugLogContainer');
        
        let sessionId = localStorage.getItem('sessionId') || null;
        let debugLogs = [];
        let debugEnabled = localStorage.getItem('debugEnabled') === 'true';
        let selectedFiles = [];
        let downloadingFiles = new Set();
        let heartbeatTimer = null;
        let authCheckData = null;
        let chatPollingTimer = null;
        let lastMessageId = null;
        let serverPublicKey = null;
        let aesKey = null;
        let decryptedMessageCache = {};
        
        function generateAESKey() {
            const keyBytes = new Uint8Array(32);
            if (window.crypto && window.crypto.getRandomValues) {
                window.crypto.getRandomValues(keyBytes);
            } else {
                for (let i = 0; i < 32; i++) {
                    keyBytes[i] = Math.floor(Math.random() * 256);
                }
            }
            return btoa(String.fromCharCode(...keyBytes));
        }
        
        function base64ToArrayBuffer(base64) {
            const binaryString = atob(base64);
            const bytes = new Uint8Array(binaryString.length);
            for (let i = 0; i < binaryString.length; i++) {
                bytes[i] = binaryString.charCodeAt(i);
            }
            return bytes;
        }
        
        function arrayBufferToBase64(buffer) {
            const bytes = new Uint8Array(buffer);
            let binary = '';
            const len = bytes.byteLength;
            for (let i = 0; i < len; i++) {
                binary += String.fromCharCode(bytes[i]);
            }
            return btoa(binary);
        }
        
        function decodePublicKey(encodedPublicKey) {
            const jsonStr = atob(encodedPublicKey);
            const data = JSON.parse(jsonStr);
            const nBytes = base64ToArrayBuffer(data.n);
            const eBytes = base64ToArrayBuffer(data.e);
            
            let n = 0n;
            for (const byte of nBytes) {
                n = (n << 8n) | BigInt(byte);
            }
            
            let e = 0n;
            for (const byte of eBytes) {
                e = (e << 8n) | BigInt(byte);
            }
            
            return { n, e };
        }
        
        async function encryptWithRSA(plaintext, publicKey) {
            addDebugLog('auth', '开始 RSA 加密', { 
                plaintextLength: plaintext.length,
                publicKeyN: publicKey.n.toString().substring(0, 30) + '...'
            });
            
            const plaintextBytes = new TextEncoder().encode(plaintext);
            const n = publicKey.n;
            const e = publicKey.e;
            
            const blockSize = 245;
            const encryptedBlocks = [];
            
            for (let i = 0; i < plaintextBytes.length; i += blockSize) {
                const block = plaintextBytes.slice(i, i + blockSize);
                const paddedBlock = new Uint8Array(blockSize + 11);
                paddedBlock[0] = 0x00;
                paddedBlock[1] = 0x02;
                
                for (let j = 2; j < paddedBlock.length - block.length - 1; j++) {
                    let randomByte;
                    do {
                        randomByte = Math.floor(Math.random() * 256);
                    } while (randomByte === 0);
                    paddedBlock[j] = randomByte;
                }
                
                paddedBlock[paddedBlock.length - block.length - 1] = 0x00;
                paddedBlock.set(block, paddedBlock.length - block.length);
                
                let m = 0n;
                for (const byte of paddedBlock) {
                    m = (m << 8n) | BigInt(byte);
                }
                
                const c = modExp(m, e, n);
                
                let cBytes = [];
                let temp = c;
                while (temp > 0n) {
                    cBytes.unshift(Number(temp & 0xffn));
                    temp = temp >> 8n;
                }
                
                while (cBytes.length < 256) {
                    cBytes.unshift(0);
                }
                
                encryptedBlocks.push(...cBytes);
            }
            
            const result = btoa(String.fromCharCode(...encryptedBlocks));
            addDebugLog('auth', 'RSA 加密完成', { 
                resultLength: result.length 
            });
            return result;
        }
        
        function modExp(base, exp, mod) {
            let result = 1n;
            base = base % mod;
            while (exp > 0n) {
                if (exp % 2n === 1n) {
                    result = (result * base) % mod;
                }
                base = (base * base) % mod;
                exp = exp / 2n;
            }
            return result;
        }
        
        function aesSubBytes(state, sbox) {
            for (let i = 0; i < 16; i++) {
                state[i] = sbox[state[i]];
            }
        }
        
        function aesShiftRows(state) {
            let temp = state[1];
            state[1] = state[5];
            state[5] = state[9];
            state[9] = state[13];
            state[13] = temp;
            
            temp = state[2];
            state[2] = state[10];
            state[10] = temp;
            temp = state[6];
            state[6] = state[14];
            state[14] = temp;
            
            temp = state[15];
            state[15] = state[11];
            state[11] = state[7];
            state[7] = state[3];
            state[3] = temp;
        }
        
        function aesInvShiftRows(state) {
            let temp = state[13];
            state[13] = state[9];
            state[9] = state[5];
            state[5] = state[1];
            state[1] = temp;
            
            temp = state[14];
            state[14] = state[6];
            state[6] = temp;
            temp = state[10];
            state[10] = state[2];
            state[2] = temp;
            
            temp = state[3];
            state[3] = state[7];
            state[7] = state[11];
            state[11] = state[15];
            state[15] = temp;
        }
        
        function aesMul2(a) {
            return (a & 0x80) ? ((a << 1) ^ 0x1b) : (a << 1);
        }
        
        function aesMul3(a) {
            return aesMul2(a) ^ a;
        }
        
        function aesMixColumns(state) {
            for (let i = 0; i < 4; i++) {
                const s0 = state[i * 4];
                const s1 = state[i * 4 + 1];
                const s2 = state[i * 4 + 2];
                const s3 = state[i * 4 + 3];
                
                state[i * 4] = aesMul2(s0) ^ aesMul3(s1) ^ s2 ^ s3;
                state[i * 4 + 1] = s0 ^ aesMul2(s1) ^ aesMul3(s2) ^ s3;
                state[i * 4 + 2] = s0 ^ s1 ^ aesMul2(s2) ^ aesMul3(s3);
                state[i * 4 + 3] = aesMul3(s0) ^ s1 ^ s2 ^ aesMul2(s3);
            }
        }
        
        function aesInvMixColumns(state) {
            function mul9(a) { return aesMul2(aesMul2(aesMul2(a))) ^ a; }
            function mul11(a) { return mul9(a) ^ aesMul2(a); }
            function mul13(a) { return mul9(a) ^ aesMul2(aesMul2(a)); }
            function mul14(a) { return mul11(a) ^ aesMul2(aesMul2(a)); }
            
            for (let i = 0; i < 4; i++) {
                const s0 = state[i * 4];
                const s1 = state[i * 4 + 1];
                const s2 = state[i * 4 + 2];
                const s3 = state[i * 4 + 3];
                
                state[i * 4] = mul14(s0) ^ mul11(s1) ^ mul13(s2) ^ mul9(s3);
                state[i * 4 + 1] = mul9(s0) ^ mul14(s1) ^ mul11(s2) ^ mul13(s3);
                state[i * 4 + 2] = mul13(s0) ^ mul9(s1) ^ mul14(s2) ^ mul11(s3);
                state[i * 4 + 3] = mul11(s0) ^ mul13(s1) ^ mul9(s2) ^ mul14(s3);
            }
        }
        
        function aesAddRoundKey(state, roundKey, round) {
            for (let i = 0; i < 16; i++) {
                state[i] ^= roundKey[round * 16 + i];
            }
        }
        
        function aesKeyExpansion(key) {
            const sbox = [
                0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
                0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
                0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
                0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
                0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
                0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
                0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
                0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
                0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
                0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
                0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
                0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
                0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
                0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
                0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
                0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16
            ];
            
            const rcon = [0x8d, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36];
            
            const expandedKey = new Uint8Array(176);
            for (let i = 0; i < 32; i++) {
                expandedKey[i] = key[i];
            }
            
            for (let i = 32; i < 176; i += 4) {
                let temp = expandedKey.slice(i - 4, i);
                
                if (i % 32 === 0) {
                    temp = [sbox[temp[1]], sbox[temp[2]], sbox[temp[3]], sbox[temp[0]]];
                    temp[0] ^= rcon[i / 32];
                } else if (i % 32 === 16) {
                    temp = [sbox[temp[0]], sbox[temp[1]], sbox[temp[2]], sbox[temp[3]]];
                }
                
                expandedKey[i] = expandedKey[i - 32] ^ temp[0];
                expandedKey[i + 1] = expandedKey[i - 31] ^ temp[1];
                expandedKey[i + 2] = expandedKey[i - 30] ^ temp[2];
                expandedKey[i + 3] = expandedKey[i - 29] ^ temp[3];
            }
            
            return expandedKey;
        }
        
        function aesEncryptBlock(block, expandedKey) {
            const sbox = [
                0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
                0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
                0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
                0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
                0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
                0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
                0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
                0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
                0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
                0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
                0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
                0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
                0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
                0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
                0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
                0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16
            ];
            
            const state = new Uint8Array(block);
            const expandedKeyArr = new Uint8Array(expandedKey);
            
            aesAddRoundKey(state, expandedKeyArr, 0);
            
            for (let round = 1; round < 14; round++) {
                aesSubBytes(state, sbox);
                aesShiftRows(state);
                aesMixColumns(state);
                aesAddRoundKey(state, expandedKeyArr, round);
            }
            
            aesSubBytes(state, sbox);
            aesShiftRows(state);
            aesAddRoundKey(state, expandedKeyArr, 14);
            
            return state;
        }
        
        function aesDecryptBlock(block, expandedKey) {
            const invSbox = [
                0x52, 0x09, 0x6a, 0xd5, 0x30, 0x36, 0xa5, 0x38, 0xbf, 0x40, 0xa3, 0x9e, 0x81, 0xf3, 0xd7, 0xfb,
                0x7c, 0xe3, 0x39, 0x82, 0x9b, 0x2f, 0xff, 0x87, 0x34, 0x8e, 0x43, 0x44, 0xc4, 0xde, 0xe9, 0xcb,
                0x54, 0x7b, 0x94, 0x32, 0xa6, 0xc2, 0x23, 0x3d, 0xee, 0x4c, 0x95, 0x0b, 0x42, 0xfa, 0xc3, 0x4e,
                0x08, 0x2e, 0xa1, 0x66, 0x28, 0xd9, 0x24, 0xb2, 0x76, 0x5b, 0xa2, 0x49, 0x6d, 0x8b, 0xd1, 0x25,
                0x72, 0xf8, 0xf6, 0x64, 0x86, 0x68, 0x98, 0x16, 0xd4, 0xa4, 0x5c, 0xcc, 0x5d, 0x65, 0xb6, 0x92,
                0x6c, 0x70, 0x48, 0x50, 0xfd, 0xed, 0xb9, 0xda, 0x5e, 0x15, 0x46, 0x57, 0xa7, 0x8d, 0x9d, 0x84,
                0x90, 0xd8, 0xab, 0x00, 0x8c, 0xbc, 0xd3, 0x0a, 0xf7, 0xe4, 0x58, 0x05, 0xb8, 0xb3, 0x45, 0x06,
                0xd0, 0x2c, 0x1e, 0x8f, 0xca, 0x3f, 0x0f, 0x02, 0xc1, 0xaf, 0xbd, 0x03, 0x01, 0x13, 0x8a, 0x6b,
                0x3a, 0x91, 0x11, 0x41, 0x4f, 0x67, 0xdc, 0xea, 0x97, 0xf2, 0xcf, 0xce, 0xf0, 0xb4, 0xe6, 0x73,
                0x96, 0xac, 0x74, 0x22, 0xe7, 0xad, 0x35, 0x85, 0xe2, 0xf9, 0x37, 0xe8, 0x1c, 0x75, 0xdf, 0x6e,
                0x47, 0xf1, 0x1a, 0x71, 0x1d, 0x29, 0xc5, 0x89, 0x6f, 0xb7, 0x62, 0x0e, 0xaa, 0x18, 0xbe, 0x1b,
                0xfc, 0x56, 0x3e, 0x4b, 0xc6, 0xd2, 0x79, 0x20, 0x9a, 0xdb, 0xc0, 0xfe, 0x78, 0xcd, 0x5a, 0xf4,
                0x1f, 0xdd, 0xa8, 0x33, 0x88, 0x07, 0xc7, 0x31, 0xb1, 0x12, 0x10, 0x59, 0x27, 0x80, 0xec, 0x5f,
                0x60, 0x51, 0x7f, 0xa9, 0x19, 0xb5, 0x4a, 0x0d, 0x2d, 0xe5, 0x7a, 0x9f, 0x93, 0xc9, 0x9c, 0xef,
                0xa0, 0xe0, 0x3b, 0x4d, 0xae, 0x2a, 0xf5, 0xb0, 0xc8, 0xeb, 0xbb, 0x3c, 0x83, 0x53, 0x99, 0x61,
                0x17, 0x2b, 0x04, 0x7e, 0xba, 0x77, 0xd6, 0x26, 0xe1, 0x69, 0x14, 0x63, 0x55, 0x21, 0x0c, 0x7d
            ];
            
            const state = new Uint8Array(block);
            const expandedKeyArr = new Uint8Array(expandedKey);
            
            aesAddRoundKey(state, expandedKeyArr, 14);
            
            for (let round = 13; round > 0; round--) {
                aesInvShiftRows(state);
                aesSubBytes(state, invSbox);
                aesAddRoundKey(state, expandedKeyArr, round);
                aesInvMixColumns(state);
            }
            
            aesInvShiftRows(state);
            aesSubBytes(state, invSbox);
            aesAddRoundKey(state, expandedKeyArr, 0);
            
            return state;
        }
        
        function pkcs7Pad(data, blockSize) {
            const padding = blockSize - (data.length % blockSize);
            const padded = new Uint8Array(data.length + padding);
            padded.set(data);
            for (let i = data.length; i < padded.length; i++) {
                padded[i] = padding;
            }
            return padded;
        }
        
        function pkcs7Unpad(data) {
            const padding = data[data.length - 1];
            return data.slice(0, data.length - padding);
        }
        
        function aesCbcEncrypt(plaintextBytes, keyBytes, iv) {
            const expandedKey = aesKeyExpansion(keyBytes);
            const padded = pkcs7Pad(plaintextBytes, 16);
            const ciphertext = new Uint8Array(padded.length);
            
            let prevBlock = new Uint8Array(iv);
            
            for (let i = 0; i < padded.length; i += 16) {
                const block = padded.slice(i, i + 16);
                const xorBlock = new Uint8Array(16);
                for (let j = 0; j < 16; j++) {
                    xorBlock[j] = block[j] ^ prevBlock[j];
                }
                
                const encryptedBlock = aesEncryptBlock(xorBlock, expandedKey);
                ciphertext.set(encryptedBlock, i);
                prevBlock = encryptedBlock;
            }
            
            return ciphertext;
        }
        
        function aesCbcDecrypt(ciphertextBytes, keyBytes, iv) {
            const expandedKey = aesKeyExpansion(keyBytes);
            const plaintext = new Uint8Array(ciphertextBytes.length);
            
            let prevBlock = new Uint8Array(iv);
            
            for (let i = 0; i < ciphertextBytes.length; i += 16) {
                const block = ciphertextBytes.slice(i, i + 16);
                const decryptedBlock = aesDecryptBlock(block, expandedKey);
                
                const xorBlock = new Uint8Array(16);
                for (let j = 0; j < 16; j++) {
                    xorBlock[j] = decryptedBlock[j] ^ prevBlock[j];
                }
                
                plaintext.set(xorBlock, i);
                prevBlock = block;
            }
            
            return pkcs7Unpad(plaintext);
        }
        
        function isWebCryptoAvailable() {
            const hasSubtle = typeof window !== 'undefined' && 
                             window.crypto && 
                             window.crypto.subtle;
            
            addDebugLog('chat', 'Web Crypto API 检测', {
                hasSubtle: hasSubtle,
                protocol: window.location.protocol,
                hostname: window.location.hostname
            });
            
            return hasSubtle;
        }
        
        async function encryptWithAES(text, keyBase64) {
            const keyBytes = base64ToArrayBuffer(keyBase64);
            const iv = new Uint8Array(16);
            if (window.crypto && window.crypto.getRandomValues) {
                window.crypto.getRandomValues(iv);
            } else {
                for (let i = 0; i < 16; i++) {
                    iv[i] = Math.floor(Math.random() * 256);
                }
            }
            
            addDebugLog('chat', '加密准备', {
                text: text,
                keyBytesLength: keyBytes.length,
                ivHex: Array.from(iv).map(b => b.toString(16).padStart(2, '0')).join(' ')
            });
            
            try {
                if (isWebCryptoAvailable()) {
                    addDebugLog('chat', '尝试使用 Web Crypto API 加密');
                    const key = await crypto.subtle.importKey(
                        'raw',
                        keyBytes,
                        { name: 'AES-CBC' },
                        false,
                        ['encrypt']
                    );
                    
                    const encoder = new TextEncoder();
                    const dataBytes = encoder.encode(text);
                    
                    const encrypted = await crypto.subtle.encrypt(
                        { name: 'AES-CBC', iv: iv },
                        key,
                        dataBytes
                    );
                    
                    const combined = new Uint8Array(iv.length + encrypted.byteLength);
                    combined.set(iv, 0);
                    combined.set(new Uint8Array(encrypted), iv.length);
                    
                    addDebugLog('chat', '使用 Web Crypto API 加密成功');
                    return arrayBufferToBase64(combined);
                } else {
                    addDebugLog('chat', 'Web Crypto API 不可用，使用纯 JavaScript 后备实现');
                    const encoder = new TextEncoder();
                    const dataBytes = encoder.encode(text);
                    const encrypted = aesCbcEncrypt(dataBytes, keyBytes, iv);
                    const combined = new Uint8Array(iv.length + encrypted.length);
                    combined.set(iv, 0);
                    combined.set(encrypted, iv.length);
                    addDebugLog('chat', '纯 JavaScript 加密完成', {
                        encryptedLength: encrypted.length
                    });
                    return arrayBufferToBase64(combined);
                }
            } catch (e) {
                addDebugLog('error', '加密失败', { error: e.toString(), stack: e.stack });
                throw e;
            }
        }
        
        async function decryptWithAES(encryptedBase64, keyBase64) {
            addDebugLog('chat', '开始解密', {
                encryptedBase64Length: encryptedBase64.length,
                keyBase64Length: keyBase64.length
            });
            
            const combined = base64ToArrayBuffer(encryptedBase64);
            const iv = combined.slice(0, 16);
            const encryptedBytes = combined.slice(16);
            
            addDebugLog('chat', '解密参数', {
                combinedLength: combined.length,
                ivLength: iv.length,
                encryptedBytesLength: encryptedBytes.length,
                ivHex: Array.from(iv).map(b => b.toString(16).padStart(2, '0')).join(' ')
            });
            
            try {
                const keyBytes = base64ToArrayBuffer(keyBase64);
                addDebugLog('chat', '密钥字节', {
                    keyBytesLength: keyBytes.length,
                    keyHex: Array.from(keyBytes).map(b => b.toString(16).padStart(2, '0')).join(' ')
                });
                
                if (isWebCryptoAvailable()) {
                    addDebugLog('chat', '尝试使用 Web Crypto API 解密');
                    const key = await crypto.subtle.importKey(
                        'raw',
                        keyBytes,
                        { name: 'AES-CBC' },
                        false,
                        ['decrypt']
                    );
                    
                    const decrypted = await crypto.subtle.decrypt(
                        { name: 'AES-CBC', iv: iv },
                        key,
                        encryptedBytes
                    );
                    
                    const decoder = new TextDecoder();
                    const result = decoder.decode(decrypted);
                    addDebugLog('chat', '使用 Web Crypto API 解密成功', { result: result });
                    return result;
                } else {
                    addDebugLog('chat', 'Web Crypto API 不可用，使用纯 JavaScript 后备实现');
                    addDebugLog('chat', '纯 JavaScript 解密参数', {
                        encryptedBytesLength: encryptedBytes.length,
                        keyBytesLength: keyBytes.length,
                        ivLength: iv.length
                    });
                    const decrypted = aesCbcDecrypt(encryptedBytes, keyBytes, iv);
                    addDebugLog('chat', '纯 JavaScript 解密后数据', {
                        decryptedLength: decrypted.length,
                        decryptedHex: Array.from(decrypted).slice(0, 32).map(b => b.toString(16).padStart(2, '0')).join(' ')
                    });
                    const decoder = new TextDecoder();
                    const result = decoder.decode(decrypted);
                    addDebugLog('chat', '使用纯 JavaScript 解密成功', { result: result });
                    return result;
                }
            } catch (e) {
                addDebugLog('error', '解密失败', { error: e.toString(), stack: e.stack });
                throw e;
            }
        }
        
        async function encryptBytesWithAES(bytes, keyBase64) {
            const keyBytes = base64ToArrayBuffer(keyBase64);
            const iv = new Uint8Array(16);
            if (window.crypto && window.crypto.getRandomValues) {
                window.crypto.getRandomValues(iv);
            } else {
                for (let i = 0; i < 16; i++) {
                    iv[i] = Math.floor(Math.random() * 256);
                }
            }
            
            try {
                addDebugLog('transfer', '开始 Web Crypto 加密文件', {
                    originalSize: bytes.length,
                    keyBytesLength: keyBytes.length
                });
                
                const key = await crypto.subtle.importKey(
                    'raw',
                    keyBytes,
                    { name: 'AES-CBC' },
                    false,
                    ['encrypt']
                );
                
                const padded = pkcs7Pad(bytes, 16);
                const encrypted = await crypto.subtle.encrypt(
                    { name: 'AES-CBC', iv: iv },
                    key,
                    padded
                );
                
                const combined = new Uint8Array(iv.length + encrypted.byteLength);
                combined.set(iv, 0);
                combined.set(new Uint8Array(encrypted), iv.length);
                
                addDebugLog('transfer', 'Web Crypto 加密完成', {
                    paddedSize: padded.length,
                    encryptedSize: encrypted.byteLength,
                    combinedSize: combined.length
                });
                
                return combined;
            } catch (e) {
                addDebugLog('error', 'Web Crypto加密字节失败，尝试后备实现', { error: e.toString() });
                
                const encrypted = aesCbcEncrypt(bytes, keyBytes, iv);
                const combined = new Uint8Array(iv.length + encrypted.length);
                combined.set(iv, 0);
                combined.set(encrypted, iv.length);
                return combined;
            }
        }
        
        async function decryptBytesWithAES(encryptedBytes, keyBase64) {
            const iv = encryptedBytes.slice(0, 16);
            const encrypted = encryptedBytes.slice(16);
            
            try {
                addDebugLog('transfer', '开始 Web Crypto 解密文件', {
                    encryptedSize: encryptedBytes.length,
                    keyBase64Length: keyBase64.length
                });
                
                const keyBytes = base64ToArrayBuffer(keyBase64);
                const key = await crypto.subtle.importKey(
                    'raw',
                    keyBytes,
                    { name: 'AES-CBC' },
                    false,
                    ['decrypt']
                );
                
                const decrypted = await crypto.subtle.decrypt(
                    { name: 'AES-CBC', iv: iv },
                    key,
                    encrypted
                );
                
                const unpadded = pkcs7Unpad(new Uint8Array(decrypted));
                addDebugLog('transfer', 'Web Crypto 解密完成', {
                    decryptedSize: decrypted.byteLength,
                    unpaddedSize: unpadded.length
                });
                
                return unpadded;
            } catch (e) {
                addDebugLog('error', 'Web Crypto解密字节失败，尝试后备实现', { error: e.toString() });
                
                const keyBytes = base64ToArrayBuffer(keyBase64);
                const decrypted = aesCbcDecrypt(encrypted, keyBytes, iv);
                return decrypted;
            }
        }
        
        async function performKeyExchange() {
            try {
                addDebugLog('auth', '开始密钥交换流程');
                
                const publicKeyRes = await fetch('/api/encryption/web-public-key');
                if (!publicKeyRes.ok) {
                    throw new Error('获取公钥失败');
                }
                const publicKeyData = await publicKeyRes.json();
                const encodedPublicKey = publicKeyData.publicKey;
                
                addDebugLog('auth', '收到服务端公钥', {
                    publicKey: encodedPublicKey
                });
                
                const parsedPublicKey = decodePublicKey(encodedPublicKey);
                addDebugLog('auth', '解析公钥成功', {
                    nLength: parsedPublicKey.n.toString().length,
                    e: parsedPublicKey.e.toString()
                });
                
                const newAesKey = generateAESKey();
                addDebugLog('auth', '生成AES密钥', {
                    aesKey: newAesKey,
                    aesKeyLength: newAesKey.length,
                    aesKeyBytesLength: base64ToArrayBuffer(newAesKey).length
                });
                
                const encryptedAESKey = await encryptWithRSA(newAesKey, parsedPublicKey);
                addDebugLog('auth', 'RSA加密AES密钥成功', {
                    encryptedLength: encryptedAESKey.length
                });
                
                const exchangeRes = await fetch('/api/encryption/web-exchange-key', {
                    method: 'POST',
                    headers: {
                        'Content-Type': 'application/json',
                        'X-Session-Id': sessionId
                    },
                    body: JSON.stringify({
                        sessionId: sessionId,
                        encryptedAESKey: encryptedAESKey
                    })
                });
                
                if (!exchangeRes.ok) {
                    throw new Error('密钥交换失败');
                }
                
                const exchangeData = await exchangeRes.json();
                if (exchangeData.success) {
                    aesKey = newAesKey;
                    addDebugLog('auth', '密钥交换成功', {
                        sessionId: sessionId,
                        aesKey: aesKey,
                        aesKeyLength: aesKey.length
                    });
                } else {
                    throw new Error(exchangeData.error || '密钥交换失败');
                }
            } catch (e) {
                aesKey = null;
                addDebugLog('error', '密钥交换失败', { error: e.toString() });
                console.error('Key exchange failed:', e);
            }
        }
        
        async function sha256(message) {
            try {
                if (window.crypto && window.crypto.subtle) {
                    const msgBuffer = new TextEncoder().encode(message);
                    const hashBuffer = await crypto.subtle.digest('SHA-256', msgBuffer);
                    const hashArray = Array.from(new Uint8Array(hashBuffer));
                    const result = hashArray.map(b => b.toString(16).padStart(2, '0')).join('');
                    addDebugLog('hash', '使用 crypto.subtle 计算哈希', {
                        input: message,
                        inputBytes: Array.from(msgBuffer).map(b => b.toString(16).padStart(2, '0')).join(' '),
                        hash: result
                    });
                    return result;
                }
            } catch (e) {
                console.log('crypto.subtle unavailable, using fallback:', e);
                addDebugLog('hash', 'crypto.subtle 不可用，使用 fallback', { error: e.toString() });
            }
            addDebugLog('hash', '使用 fallback SHA256 实现', { input: message });
            return sha256Fallback(message);
        }

        function sha256Fallback(str) {
            var K = new Uint32Array([
                0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
                0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
                0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
                0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
                0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
                0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
                0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
                0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
            ]);
            
            var H = new Uint32Array([
                0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
            ]);
            
            var msg = unescape(encodeURIComponent(str));
            var msgLen = msg.length;
            var bitLen = msgLen * 8;
            
            var blocks = Math.ceil((msgLen + 9) / 64);
            var totalLen = blocks * 64;
            
            var data = new Uint8Array(totalLen);
            for (var i = 0; i < msgLen; i++) {
                data[i] = msg.charCodeAt(i);
            }
            data[msgLen] = 0x80;
            
            var view = new DataView(data.buffer);
            view.setUint32(totalLen - 4, bitLen, false);
            
            var W = new Uint32Array(64);
            
            for (var block = 0; block < totalLen; block += 64) {
                for (var i = 0; i < 16; i++) {
                    W[i] = view.getUint32(block + i * 4, false);
                }
                
                for (var i = 16; i < 64; i++) {
                    var s0 = rotr(W[i-15], 7) ^ rotr(W[i-15], 18) ^ (W[i-15] >>> 3);
                    var s1 = rotr(W[i-2], 17) ^ rotr(W[i-2], 19) ^ (W[i-2] >>> 10);
                    W[i] = (W[i-16] + s0 + W[i-7] + s1) >>> 0;
                }
                
                var a = H[0], b = H[1], c = H[2], d = H[3];
                var e = H[4], f = H[5], g = H[6], h = H[7];
                
                for (var i = 0; i < 64; i++) {
                    var S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
                    var ch = (e & f) ^ ((~e) & g);
                    var temp1 = (h + S1 + ch + K[i] + W[i]) >>> 0;
                    var S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
                    var maj = (a & b) ^ (a & c) ^ (b & c);
                    var temp2 = (S0 + maj) >>> 0;
                    
                    h = g;
                    g = f;
                    f = e;
                    e = (d + temp1) >>> 0;
                    d = c;
                    c = b;
                    b = a;
                    a = (temp1 + temp2) >>> 0;
                }
                
                H[0] = (H[0] + a) >>> 0;
                H[1] = (H[1] + b) >>> 0;
                H[2] = (H[2] + c) >>> 0;
                H[3] = (H[3] + d) >>> 0;
                H[4] = (H[4] + e) >>> 0;
                H[5] = (H[5] + f) >>> 0;
                H[6] = (H[6] + g) >>> 0;
                H[7] = (H[7] + h) >>> 0;
            }
            
            function rotr(x, n) {
                return ((x >>> n) | (x << (32 - n))) >>> 0;
            }
            
            var result = new Uint8Array(32);
            var resultView = new DataView(result.buffer);
            for (var i = 0; i < 8; i++) {
                resultView.setUint32(i * 4, H[i], false);
            }
            
            var hex = '';
            for (var i = 0; i < 32; i++) {
                hex += ('0' + result[i].toString(16)).slice(-2);
            }
            
            addDebugLog('hash', 'fallback SHA256 计算结果', {
                input: str,
                inputBytes: Array.from(data.slice(0, msgLen)).map(b => b.toString(16).padStart(2, '0')).join(' '),
                hash: hex
            });
            return hex;
        }
        
        async function checkAuth(retryCount = 0) {
            try {
                const res = await fetch('/api/auth/check');
                if (!res.ok) {
                    throw new Error('HTTP ' + res.status);
                }
                authCheckData = await res.json();
                
                if (authCheckData.challenge) {
                    addDebugLog('auth', '收到挑战码', {
                        challengeId: authCheckData.challengeId,
                        challenge: authCheckData.challenge,
                        salt: authCheckData.salt
                    });
                }
                
                if (!authCheckData.requiresPassword) {
                    await authenticateWithoutPassword();
                } else if (sessionId) {
                    const testRes = await fetch('/api/files', {
                        headers: { 'X-Session-Id': sessionId }
                    });
                    if (testRes.ok) {
                        showMainContent();
                        startHeartbeat();
                        await performKeyExchange();
                        addDebugLog('info', '密钥交换完成，聊天功能就绪');
                    } else {
                        showPasswordCard();
                    }
                } else {
                    showPasswordCard();
                }
            } catch (e) {
                console.error('checkAuth failed:', e);
                if (retryCount < 3) {
                    setTimeout(() => checkAuth(retryCount + 1), 2000);
                } else {
                    showPasswordCard();
                    errorBox.textContent = '连接服务器失败，请刷新页面重试';
                    errorBox.classList.add('show');
                }
            }
        }
        
        async function authenticateWithoutPassword() {
            const res = await fetch('/api/auth/verify', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({})
            });
            const data = await res.json();
            if (data.success) {
                sessionId = data.sessionId;
                localStorage.setItem('sessionId', sessionId);
                addDebugLog('info', '无需密码验证成功', { sessionId: sessionId });
                showMainContent();
                startHeartbeat();
                await performKeyExchange();
                addDebugLog('info', '密钥交换完成，聊天功能就绪');
            }
        }
        
        async function authenticate(password) {
            if (!authCheckData) {
                errorBox.textContent = '认证信息加载失败，请刷新页面重试';
                errorBox.classList.add('show');
                return;
            }
            
            loginBtn.disabled = true;
            const originalBtnText = loginBtn.textContent;
            loginBtn.textContent = '验证中...';
            
            try {
                const salt = authCheckData.salt;
                const challenge = authCheckData.challenge;
                const challengeId = authCheckData.challengeId;
                
                const hashInput = password + challenge;
                const encoder = new TextEncoder();
                const hashInputBytes = encoder.encode(hashInput);
                const bytesHex = Array.from(hashInputBytes).map(b => b.toString(16).padStart(2, '0')).join(' ');
                
                addDebugLog('auth', '收到挑战码', {
                    challengeId: challengeId,
                    challenge: challenge,
                    salt: salt
                });
                
                addDebugLog('hash', '计算哈希输入', {
                    password: password,
                    passwordLength: password.length,
                    passwordBytesHex: Array.from(new TextEncoder().encode(password)).map(b => b.toString(16).padStart(2, '0')).join(' '),
                    challenge: challenge,
                    challengeLength: challenge.length,
                    challengeBytesHex: Array.from(new TextEncoder().encode(challenge)).map(b => b.toString(16).padStart(2, '0')).join(' '),
                    hashInput: hashInput,
                    hashInputLength: hashInput.length,
                    hashInputBytesLength: hashInputBytes.length,
                    hashInputBytesHex: bytesHex
                });
                
                const hash = await sha256(hashInput);
                
                addDebugLog('hash', '计算得到哈希值', {
                    hash: hash
                });
                
                addDebugLog('auth', '发送验证请求', {
                    challengeId: challengeId,
                    hash: hash
                });
                
                const res = await fetch('/api/auth/verify', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json' },
                    body: JSON.stringify({ hash: hash, challengeId: challengeId })
                });
                
                if (!res.ok) {
                    throw new Error('网络请求失败 (HTTP ' + res.status + ')');
                }
                
                const data = await res.json();
                
                if (data.success) {
                    sessionId = data.sessionId;
                    localStorage.setItem('sessionId', sessionId);
                    errorBox.classList.remove('show');
                    addDebugLog('info', '验证成功', { sessionId: sessionId });
                    showMainContent();
                    startHeartbeat();
                    await performKeyExchange();
                    addDebugLog('info', '密钥交换完成，聊天功能就绪');
                } else if (data.error === 'challenge_required') {
                    addDebugLog('error', '挑战码已过期，正在刷新...');
                    console.log('Challenge expired, refreshing...');
                    await checkAuth();
                    if (authCheckData && authCheckData.challenge) {
                        const newChallenge = authCheckData.challenge;
                        const newChallengeId = authCheckData.challengeId;
                        const newHash = await sha256(password + newChallenge);
                        
                        addDebugLog('hash', '重新计算哈希值', {
                            hashInput: password + newChallenge,
                            hash: newHash
                        });
                        
                        const retryRes = await fetch('/api/auth/verify', {
                            method: 'POST',
                            headers: { 'Content-Type': 'application/json' },
                            body: JSON.stringify({ hash: newHash, challengeId: newChallengeId })
                        });
                        const retryData = await retryRes.json();
                        
                        if (retryData.success) {
                            sessionId = retryData.sessionId;
                            localStorage.setItem('sessionId', sessionId);
                            errorBox.classList.remove('show');
                            addDebugLog('info', '验证成功', { sessionId: sessionId });
                            showMainContent();
                            startHeartbeat();
                            await performKeyExchange();
                            addDebugLog('info', '密钥交换完成，聊天功能就绪');
                        } else {
                            addDebugLog('error', '验证失败', { error: retryData.errorMessage || retryData.error });
                            errorBox.textContent = retryData.errorMessage || retryData.error || '密码错误';
                            errorBox.classList.add('show');
                            passwordInput.value = '';
                            passwordInput.focus();
                        }
                    }
                } else {
                    addDebugLog('error', '验证失败', { error: data.errorMessage || data.error });
                    errorBox.textContent = data.errorMessage || data.error || '密码错误';
                    errorBox.classList.add('show');
                    passwordInput.value = '';
                    passwordInput.focus();
                }
            } catch (e) {
                console.error('authenticate failed:', e);
                errorBox.textContent = '验证失败: ' + e.message;
                errorBox.classList.add('show');
            } finally {
                loginBtn.disabled = false;
                loginBtn.textContent = originalBtnText;
            }
        }
        
        function showPasswordCard() {
            passwordCard.style.display = 'block';
            mainContent.classList.remove('show');
        }
        
        function showMainContent() {
            passwordCard.style.display = 'none';
            mainContent.classList.add('show');
            loadFiles();
            // 默认启动聊天轮询，这样即使用户在文件标签页也能在切换到聊天时看到消息
            startChatPolling();
        }
        
        function startHeartbeat() {
            if (heartbeatTimer) clearInterval(heartbeatTimer);
            heartbeatTimer = setInterval(async () => {
                if (!sessionId) return;
                try {
                    await fetch('/api/auth/heartbeat', {
                        method: 'POST',
                        headers: { 'X-Session-Id': sessionId }
                    });
                } catch (e) {
                    console.error('Heartbeat failed:', e);
                }
            }, 30000);
        }
        
        function startChatPolling() {
            if (chatPollingTimer) clearInterval(chatPollingTimer);
            chatPollingTimer = setInterval(async () => {
                if (!sessionId) return;
                try {
                    await loadChatMessages();
                } catch (e) {
                    console.error('Chat polling failed:', e);
                }
            }, 2000);
            addDebugLog('chat', '启动消息轮询，每2秒更新一次');
        }
        
        function stopChatPolling() {
            if (chatPollingTimer) {
                clearInterval(chatPollingTimer);
                chatPollingTimer = null;
                addDebugLog('chat', '停止消息轮询');
            }
        }
        
        async function loadChatMessages() {
            if (!sessionId) return;
            try {
                const res = await fetch('/api/chat/messages', {
                    headers: { 'X-Session-Id': sessionId }
                });
                if (!res.ok) return;
                const data = await res.json();
                
                addDebugLog('chat', '收到聊天消息', {
                    messageCount: data.messages ? data.messages.length : 0,
                    hasAesKey: aesKey ? true : false,
                    aesKeyPreview: aesKey ? aesKey.substring(0, 20) + '...' : 'null'
                });
                
                const decryptedMessages = [];
                for (const msg of data.messages) {
                    const decryptedMsg = { ...msg };
                    
                    addDebugLog('chat', '处理消息', {
                        msgId: msg.id,
                        encrypted: msg.encrypted,
                        contentPreview: msg.content ? msg.content.substring(0, 30) + '...' : 'empty'
                    });
                    
                    if (msg.encrypted && aesKey) {
                        if (decryptedMessageCache[msg.id]) {
                            decryptedMsg.content = decryptedMessageCache[msg.id];
                            addDebugLog('chat', '使用缓存的消息', { msgId: msg.id });
                        } else {
                            try {
                                addDebugLog('chat', '尝试解密消息', {
                                    msgId: msg.id,
                                    contentLength: msg.content.length,
                                    aesKeyLength: aesKey.length
                                });
                                decryptedMsg.content = await decryptWithAES(msg.content, aesKey);
                                decryptedMessageCache[msg.id] = decryptedMsg.content;
                                addDebugLog('chat', '解密聊天消息成功', {
                                    original: msg.content.substring(0, 50) + '...',
                                    decrypted: decryptedMsg.content
                                });
                            } catch (e) {
                                addDebugLog('error', '解密聊天消息失败', { 
                                    error: e.toString(),
                                    msgId: msg.id,
                                    contentLength: msg.content.length,
                                    aesKeyLength: aesKey ? aesKey.length : 0
                                });
                                decryptedMsg.content = '[解密失败]';
                            }
                        }
                    } else if (msg.encrypted && !aesKey) {
                        addDebugLog('error', '消息已加密但没有AES密钥', { msgId: msg.id });
                        decryptedMsg.content = '[等待密钥...]';
                    }
                    
                    decryptedMessages.push(decryptedMsg);
                }
                
                renderChatMessages(decryptedMessages);
            } catch (e) {
                console.error('Load chat messages failed:', e);
                addDebugLog('error', '加载聊天消息失败', { error: e.toString() });
            }
        }
        
        function renderChatMessages(messages) {
            if (messages.length === 0) {
                chatMessages.innerHTML = '<div class="empty">暂无消息</div>';
                return;
            }
            
            let html = '';
            messages.forEach(msg => {
                const time = new Date(msg.timestamp);
                const timeStr = time.toLocaleTimeString('zh-CN', { hour: '2-digit', minute: '2-digit' });
                const isSent = !msg.isFromWeb;
                const senderName = msg.senderName || (isSent ? '我' : '用户');
                html += '<div class="chat-message ' + (isSent ? 'sent' : 'received') + '">' +
                    '<div class="message-bubble">' +
                    '<div class="message-sender">' + escapeHtml(senderName) + '</div>' +
                    '<div>' + escapeHtml(msg.content) + '</div>' +
                    '<div class="message-time">' + timeStr + '</div>' +
                    '</div></div>';
            });
            chatMessages.innerHTML = html;
            chatMessages.scrollTop = chatMessages.scrollHeight;
        }
        
        function escapeHtml(text) {
            const div = document.createElement('div');
            div.textContent = text;
            return div.innerHTML;
        }
        
        async function sendChatMessage() {
            const content = chatInput.value.trim();
            if (!content || !sessionId) return;
            
            chatInput.value = '';
            sendBtn.disabled = true;
            
            try {
                let encryptedContent = content;
                if (aesKey) {
                    try {
                        encryptedContent = await encryptWithAES(content, aesKey);
                        addDebugLog('chat', '加密聊天消息成功', {
                            original: content,
                            encrypted: encryptedContent.substring(0, 50) + '...'
                        });
                    } catch (e) {
                        addDebugLog('error', '加密聊天消息失败', { error: e.toString() });
                    }
                }
                
                const res = await fetch('/api/chat/send', {
                    method: 'POST',
                    headers: {
                        'Content-Type': 'application/json',
                        'X-Session-Id': sessionId
                    },
                    body: JSON.stringify({ content: encryptedContent })
                });
                
                const data = await res.json();
                if (!data.success) {
                    alert('发送失败: ' + (data.error || '未知错误'));
                } else {
                    await loadChatMessages();
                }
            } catch (e) {
                console.error('Send message failed:', e);
                alert('发送失败: ' + e.message);
            } finally {
                sendBtn.disabled = false;
            }
        }
        

        
        function switchTab(tab) {
            if (tab === 'file') {
                fileTab.classList.add('active');
                chatTab.classList.remove('active');
                fileContainer.classList.remove('hide');
                chatContainer.classList.remove('show');
                // 保持聊天轮询运行，这样用户切换回来时能立即看到新消息
            } else {
                fileTab.classList.remove('active');
                chatTab.classList.add('active');
                fileContainer.classList.add('hide');
                chatContainer.classList.add('show');
                loadChatMessages();
                // 确保聊天轮询正在运行
                startChatPolling();
            }
        }
        
        loginBtn.addEventListener('click', () => {
            const password = passwordInput.value.trim();
            if (password) authenticate(password);
        });
        
        passwordInput.addEventListener('keypress', (e) => {
            if (e.key === 'Enter') {
                const password = passwordInput.value.trim();
                if (password) authenticate(password);
            }
        });
        
        dropZone.addEventListener('click', () => fileInput.click());
        dropZone.addEventListener('dragover', (e) => {
            e.preventDefault();
            dropZone.classList.add('dragover');
        });
        dropZone.addEventListener('dragleave', () => dropZone.classList.remove('dragover'));
        dropZone.addEventListener('drop', (e) => {
            e.preventDefault();
            dropZone.classList.remove('dragover');
            selectedFiles = Array.from(e.dataTransfer.files);
            uploadBtn.disabled = false;
            status.textContent = '已选择 ' + selectedFiles.length + ' 个文件';
        });
        
        fileInput.addEventListener('change', (e) => {
            selectedFiles = Array.from(e.target.files);
            uploadBtn.disabled = false;
            status.textContent = '已选择 ' + selectedFiles.length + ' 个文件';
        });
        
        uploadBtn.addEventListener('click', async () => {
            if (selectedFiles.length === 0) return;
            
            uploadBtn.disabled = true;
            progressBar.style.display = 'block';
            status.textContent = '上传中...';
            
            try {
                for (let fileIndex = 0; fileIndex < selectedFiles.length; fileIndex++) {
                    const file = selectedFiles[fileIndex];
                    const progressVal = Math.round((fileIndex / selectedFiles.length) * 100);
                    progressFill.style.width = progressVal + '%';
                    status.textContent = progressVal + '% - 处理: ' + file.name;
                    
                    const fileReader = new FileReader();
                    
                    const fileDataPromise = new Promise((resolve, reject) => {
                        fileReader.onload = async (e) => {
                            try {
                                const fileBytes = new Uint8Array(e.target.result);
                                let uploadBytes = fileBytes;
                                
                                const blob = new Blob([uploadBytes], { type: 'application/octet-stream' });
                                const formData = new FormData();
                                formData.append('file', blob, file.name);
                                formData.append('encrypted', 'false');
                                
                                const response = await fetch('/api/upload', {
                                    method: 'POST',
                                    headers: {
                                        'X-Session-Id': sessionId
                                    },
                                    body: formData
                                });
                                
                                if (!response.ok) {
                                    throw new Error('上传失败: ' + response.statusText);
                                }
                                
                                resolve();
                            } catch (err) {
                                reject(err);
                            }
                        };
                        fileReader.onerror = () => reject(new Error('读取文件失败'));
                        fileReader.readAsArrayBuffer(file);
                    });
                    
                    await fileDataPromise;
                }
                
                progressFill.style.width = '100%';
                status.textContent = '上传完成！';
                selectedFiles = [];
                fileInput.value = '';
                loadFiles();
                
                setTimeout(() => {
                    progressBar.style.display = 'none';
                    progressFill.style.width = '0%';
                }, 2000);
            } catch (e) {
                status.textContent = '错误: ' + e.message;
                uploadBtn.disabled = false;
            }
        });
        
        function formatSize(bytes) {
            if (bytes < 1024) return bytes + ' B';
            if (bytes < 1024*1024) return (bytes/1024).toFixed(1) + ' KB';
            if (bytes < 1024*1024*1024) return (bytes/1024/1024).toFixed(1) + ' MB';
            return (bytes/1024/1024/1024).toFixed(1) + ' GB';
        }
        
        async function loadFiles() {
            if (!sessionId) {
                fileList.innerHTML = '<div class="empty">请先验证密码</div>';
                return;
            }
            try {
                const res = await fetch('/api/files', {
                    headers: { 'X-Session-Id': sessionId }
                });
                if (res.status === 403) {
                    localStorage.removeItem('sessionId');
                    sessionId = null;
                    showPasswordCard();
                    errorBox.textContent = '会话已过期，请重新输入密码';
                    errorBox.classList.add('show');
                    return;
                }
                if (!res.ok) {
                    throw new Error('HTTP ' + res.status);
                }
                const data = await res.json();
                if (data.files.length === 0) {
                    fileList.innerHTML = '<div class="empty">暂无文件</div>';
                } else {
                    let html = '';
                    data.files.forEach(f => {
                        const safeName = f.name.replace(/'/g, "\\'").replace(/"/g, '&quot;');
                        const isDownloading = downloadingFiles.has(f.name);
                        html += '<div class="file-item">' +
                        '<div class="file-info">' +
                        '<div class="file-name">' + safeName + '</div>' +
                        '<div class="file-size">' + formatSize(f.size) + '</div>' +
                        '</div>' +
                        '<div class="file-actions">' +
                        '<button data-filename="' + encodeURIComponent(f.name) + '" data-displayname="' + safeName + '" data-size="' + f.size + '"' + (isDownloading ? ' disabled class="downloading"' : '') + '>' + (isDownloading ? '下载中...' : '下载') + '</button>' +
                        '</div></div>';
                    });
                    fileList.innerHTML = html;
                    
                    document.querySelectorAll('.file-actions button').forEach(btn => {
                        btn.addEventListener('click', function() {
                            if (!this.disabled) {
                                downloadFile(this.dataset.filename, this.dataset.displayname, parseInt(this.dataset.size));
                            }
                        });
                    });
                }
            } catch (e) {
                console.error('loadFiles failed:', e);
                fileList.innerHTML = '<div class="empty">加载失败: ' + e.message + '</div>';
            }
        }
        
        async function downloadFile(filename, displayName, fileSize) {
            const decodedName = decodeURIComponent(filename);
            if (downloadingFiles.has(decodedName)) {
                alert('该文件正在下载中');
                return;
            }
            
            downloadingFiles.add(decodedName);
            downloadProgress.classList.add('show');
            downloadStatus.textContent = '正在下载: ' + displayName;
            downloadProgressFill.style.width = '0%';
            loadFiles();
            
            try {
                const response = await fetch('/api/download/' + filename, {
                    headers: { 'X-Session-Id': sessionId }
                });
                
                if (response.status === 403) {
                    localStorage.removeItem('sessionId');
                    location.reload();
                    return;
                }
                
                if (!response.ok) {
                    throw new Error('文件不存在或下载失败');
                }
                
                const isEncrypted = response.headers.get('X-Encrypted') === 'true';
                const contentLength = response.headers.get('content-length');
                const total = contentLength ? parseInt(contentLength) : fileSize;
                let loaded = 0;
                
                const reader = response.body.getReader();
                const chunks = [];
                
                while (true) {
                    const { done, value } = await reader.read();
                    if (done) break;
                    
                    chunks.push(value);
                    loaded += value.length;
                    
                    if (total > 0) {
                        const pct = Math.round(loaded / total * 100);
                        downloadProgressFill.style.width = pct + '%';
                        downloadStatus.textContent = '下载中: ' + displayName + ' (' + pct + '%)';
                    }
                }
                
                let blob = new Blob(chunks);
                
                if (isEncrypted && aesKey) {
                    try {
                        addDebugLog('transfer', '解密下载的文件', {
                            fileName: displayName,
                            encryptedSize: loaded
                        });
                        
                        const arrayBuffer = await blob.arrayBuffer();
                        const encryptedBytes = new Uint8Array(arrayBuffer);
                        const decryptedBytes = await decryptBytesWithAES(encryptedBytes, aesKey);
                        
                        blob = new Blob([decryptedBytes]);
                        
                        addDebugLog('transfer', '文件解密成功', {
                            fileName: displayName,
                            decryptedSize: decryptedBytes.length
                        });
                    } catch (e) {
                        addDebugLog('error', '文件解密失败', { error: e.toString() });
                        alert('文件解密失败，使用原始数据');
                    }
                }
                
                const url = window.URL.createObjectURL(blob);
                const a = document.createElement('a');
                a.href = url;
                a.download = displayName;
                document.body.appendChild(a);
                a.click();
                document.body.removeChild(a);
                window.URL.revokeObjectURL(url);
                
                downloadStatus.textContent = '下载完成: ' + displayName;
                downloadProgressFill.style.width = '100%';
                
                setTimeout(() => {
                    downloadProgress.classList.remove('show');
                }, 2000);
                
            } catch (e) {
                alert('下载失败: ' + e.message);
                downloadProgress.classList.remove('show');
            } finally {
                downloadingFiles.delete(decodedName);
                loadFiles();
            }
        }
        
        sendBtn.addEventListener('click', sendChatMessage);
        chatInput.addEventListener('keypress', (e) => {
            if (e.key === 'Enter') {
                sendChatMessage();
            }
        });
        
        function initDebug() {
            if (debugEnabled) {
                debugToggle.checked = true;
                debugCard.classList.add('show');
            }
            renderDebugLogs();
        }
        
        function toggleDebug() {
            debugEnabled = debugToggle.checked;
            localStorage.setItem('debugEnabled', debugEnabled);
            if (debugEnabled) {
                debugCard.classList.add('show');
            } else {
                debugCard.classList.remove('show');
            }
        }
        
        function addDebugLog(type, message, details = null) {
            if (!debugEnabled) {
                return;
            }
            
            const time = new Date();
            const timeStr = time.toLocaleTimeString('zh-CN', { hour: '2-digit', minute: '2-digit', second: '2-digit' });
            
            const log = {
                id: Date.now(),
                time: time,
                timeStr: timeStr,
                type: type,
                message: message,
                details: details
            };
            
            debugLogs.unshift(log);
            if (debugLogs.length > 100) {
                debugLogs.pop();
            }
            
            renderDebugLogs();
            console.log('[DEBUG] [' + type.toUpperCase() + '] ' + message, details);
        }
        
        function renderDebugLogs() {
            if (debugLogs.length === 0) {
                debugLogContainer.innerHTML = '<div style="color: #888; text-align: center; padding: 20px;">暂无调试日志</div>';
                return;
            }
            
            let html = '';
            debugLogs.forEach(log => {
                html += '<div class="debug-log-item">';
                html += '<span class="debug-log-time">' + log.timeStr + '</span>';
                html += '<span class="debug-log-type ' + log.type + '">' + log.type.toUpperCase() + '</span>';
                html += '<span class="debug-log-message">' + escapeHtml(log.message) + '</span>';
                if (log.details) {
                    html += '<div class="debug-log-details">';
                    if (typeof log.details === 'object') {
                        for (const key in log.details) {
                            html += '<div>' + escapeHtml(key) + ': ' + escapeHtml(String(log.details[key])) + '</div>';
                        }
                    } else {
                        html += escapeHtml(String(log.details));
                    }
                    html += '</div>';
                }
                html += '</div>';
            });
            debugLogContainer.innerHTML = html;
        }
        
        function clearDebugLogs() {
            debugLogs = [];
            if (debugEnabled) {
                renderDebugLogs();
                addDebugLog('info', '调试日志已清空');
            }
        }
        
        checkAuth();
        initDebug();
        setInterval(loadFiles, 5000);
    </script>
</body>
</html>
''';
  }

  Future<shelf.Response> _handleListFiles(shelf.Request request) async {
    if (hasPassword) {
      final authCheck = _checkAuth(request);
      if (authCheck.statusCode != 200) return authCheck;
    }

    final files = <Map<String, dynamic>>[];

    for (final entry in _sharedFiles.entries) {
      final displayName = entry.key;
      final filePath = entry.value;
      final file = File(filePath);
      if (await file.exists()) {
        final stat = await file.stat();
        files.add({
          'name': displayName,
          'size': stat.size,
          'modified': stat.modified.toIso8601String(),
          'isShared': true,
        });
      }
    }

    if (_downloadDir != null) {
      final dir = Directory(_downloadDir!);
      if (await dir.exists()) {
        await for (final entity in dir.list()) {
          if (entity is File) {
            final fileName = entity.uri.pathSegments.last;
            if (!_sharedFiles.containsKey(fileName)) {
              final stat = await entity.stat();
              files.add({
                'name': fileName,
                'size': stat.size,
                'modified': stat.modified.toIso8601String(),
                'isShared': false,
              });
            }
          }
        }
      }
    }

    files.sort((a, b) {
      final timeA = DateTime.parse(a['modified'] as String);
      final timeB = DateTime.parse(b['modified'] as String);
      return timeB.compareTo(timeA);
    });

    return shelf.Response.ok(
      jsonEncode({'files': files}),
      headers: {'Content-Type': 'application/json'},
    );
  }

  Future<shelf.Response> _handleWebUpload(shelf.Request request) async {
    if (hasPassword) {
      final authCheck = _checkAuth(request);
      if (authCheck.statusCode != 200) return authCheck;
    }

    try {
      final sessionId = request.headers['x-session-id'];
      _addDebugLog(DebugLogEntry.info(
        type: DebugLogType.web,
        message: '开始处理网页端文件上传',
        details: {
          'sessionId': sessionId,
          'downloadDir': _downloadDir,
        },
      ));

      final contentType = request.headers['content-type'];
      if (contentType == null) {
        return shelf.Response.badRequest();
      }

      final boundaryMatch = RegExp(r'boundary=([^;]+)').firstMatch(contentType);
      if (boundaryMatch == null) {
        return shelf.Response.badRequest();
      }

      final boundary = '--${boundaryMatch.group(1)!}';
      final bytes = await request
          .read()
          .fold<List<int>>([], (buffer, data) => buffer..addAll(data));

      int searchBytes(List<int> data, List<int> pattern, int start) {
        for (int i = start; i <= data.length - pattern.length; i++) {
          bool found = true;
          for (int j = 0; j < pattern.length; j++) {
            if (data[i + j] != pattern[j]) {
              found = false;
              break;
            }
          }
          if (found) return i;
        }
        return -1;
      }

      final boundaryBytes = utf8.encode(boundary);
      final lastBoundaryBytes = utf8.encode('$boundary--');

      int pos = 0;
      int savedCount = 0;
      bool isEncrypted = false;

      while (true) {
        final start = searchBytes(bytes, boundaryBytes, pos);
        if (start == -1) break;

        pos = start + boundaryBytes.length;

        int end = searchBytes(bytes, boundaryBytes, pos);
        if (end == -1) {
          end = searchBytes(bytes, lastBoundaryBytes, pos);
        }

        if (end == -1) break;

        final partBytes = bytes.sublist(pos, end);
        pos = end;

        final partStr = utf8.decode(partBytes, allowMalformed: true);

        if (partStr.contains('name="encrypted"')) {
          final encryptedMatch =
              RegExp(r'name="encrypted"\r\n\r\n(\w+)').firstMatch(partStr);
          if (encryptedMatch != null) {
            isEncrypted = encryptedMatch.group(1) == 'true';
          }
        }

        if (partStr.contains('filename=')) {
          final filenameMatch =
              RegExp(r'filename="([^"]+)"').firstMatch(partStr);
          if (filenameMatch != null) {
            final filename = filenameMatch.group(1)!;

            final headerEnd = partStr.indexOf('\r\n\r\n');
            if (headerEnd != -1) {
              final headerBytes =
                  utf8.encode(partStr.substring(0, headerEnd + 4));
              final contentStart = headerBytes.length;
              var contentBytes = partBytes.sublist(contentStart);

              var contentEnd = contentBytes.length;

              if (contentBytes.length >= 2) {
                if (contentBytes[contentBytes.length - 2] == 13 &&
                    contentBytes[contentBytes.length - 1] == 10) {
                  contentEnd -= 2;
                }
              }

              if (contentBytes.length >= 4) {
                if (contentBytes[contentBytes.length - 4] == 13 &&
                    contentBytes[contentBytes.length - 3] == 10 &&
                    contentBytes[contentBytes.length - 2] == 45 &&
                    contentBytes[contentBytes.length - 1] == 45) {
                  contentEnd -= 4;
                }
              }

              contentBytes = contentBytes.sublist(0, contentEnd);

              if (isEncrypted &&
                  sessionId != null &&
                  _webSessionAESKeys.containsKey(sessionId)) {
                try {
                  _addDebugLog(DebugLogEntry.debug(
                    type: DebugLogType.web,
                    message: '解密上传的文件',
                    details: {
                      'filename': filename,
                      'encryptedSize': contentBytes.length,
                    },
                  ));

                  contentBytes = _encryptionService.decryptBytesWithAES(
                    Uint8List.fromList(contentBytes),
                    sessionId,
                  );

                  _addDebugLog(DebugLogEntry.info(
                    type: DebugLogType.web,
                    message: '文件解密成功',
                    details: {
                      'filename': filename,
                      'decryptedSize': contentBytes.length,
                    },
                  ));
                } catch (e) {
                  _addDebugLog(DebugLogEntry.error(
                    type: DebugLogType.web,
                    message: '文件解密失败',
                    details: {'error': e.toString()},
                  ));
                }
              }

              if (_downloadDir != null) {
                final savePath = '$_downloadDir/$filename';
                final saveFile = File(savePath);
                await saveFile.writeAsBytes(contentBytes);

                savedCount++;

                _eventController
                    .add(WebUploadEvent(filename: filename, path: savePath));

                _addDebugLog(DebugLogEntry.info(
                  type: DebugLogType.web,
                  message: '文件保存成功',
                  details: {
                    'filename': filename,
                    'size': contentBytes.length,
                    'savePath': savePath,
                  },
                ));
              }
            }
          }
        }
      }

      _addDebugLog(DebugLogEntry.info(
        type: DebugLogType.web,
        message: '上传处理完成',
        details: {'savedCount': savedCount},
      ));

      return shelf.Response.ok(
        jsonEncode({'status': 'success', 'saved': savedCount}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (e, stackTrace) {
      _addDebugLog(DebugLogEntry.error(
        type: DebugLogType.web,
        message: '网页端上传失败',
        details: {'error': e.toString(), 'stackTrace': stackTrace.toString()},
      ));
      return shelf.Response.internalServerError(
        body: jsonEncode({'error': e.toString()}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  }

  Future<shelf.Response> _handleWebDownload(
      shelf.Request request, String filename) async {
    if (hasPassword) {
      final authCheck = _checkAuth(request);
      if (authCheck.statusCode != 200) return authCheck;
    }

    final decodedFilename = Uri.decodeComponent(filename);
    final sessionId = request.headers['x-session-id'];

    _addDebugLog(DebugLogEntry.info(
      type: DebugLogType.web,
      message: '处理网页端文件下载请求',
      details: {
        'filename': decodedFilename,
        'sessionId': sessionId,
      },
    ));

    File file;
    if (_sharedFiles.containsKey(decodedFilename)) {
      file = File(_sharedFiles[decodedFilename]!);
    } else if (_downloadDir != null) {
      file = File('$_downloadDir/$decodedFilename');
    } else {
      return shelf.Response.notFound('File not found');
    }

    if (!await file.exists()) {
      return shelf.Response.notFound('File not found');
    }

    final fileBytes = await file.readAsBytes();
    var sendBytes = fileBytes;

    if (sessionId != null && _webSessionAESKeys.containsKey(sessionId)) {
      try {
        _addDebugLog(DebugLogEntry.debug(
          type: DebugLogType.web,
          message: '加密下载的文件',
          details: {
            'filename': decodedFilename,
            'originalSize': fileBytes.length,
          },
        ));

        sendBytes = _encryptionService.encryptBytesWithAES(
          fileBytes,
          sessionId,
        );

        _addDebugLog(DebugLogEntry.info(
          type: DebugLogType.web,
          message: '文件加密成功',
          details: {
            'filename': decodedFilename,
            'originalSize': fileBytes.length,
            'encryptedSize': sendBytes.length,
          },
        ));
      } catch (e) {
        _addDebugLog(DebugLogEntry.error(
          type: DebugLogType.web,
          message: '文件加密失败，使用明文',
          details: {'error': e.toString()},
        ));
        sendBytes = fileBytes;
      }
    }

    final stream = Stream.fromIterable([sendBytes]);

    return shelf.Response.ok(
      stream,
      headers: {
        'Content-Type': 'application/octet-stream',
        'Content-Disposition':
            'attachment; filename="${Uri.encodeComponent(decodedFilename)}"',
        'Content-Length': sendBytes.length.toString(),
        'Cache-Control': 'no-cache, no-store, must-revalidate',
        'Access-Control-Allow-Origin': '*',
        'X-Encrypted':
            (sessionId != null && _webSessionAESKeys.containsKey(sessionId))
                ? 'true'
                : 'false',
      },
    );
  }

  Future<shelf.Response> _handleInfoRequest(shelf.Request request) async {
    return shelf.Response.ok(
      jsonEncode({
        'version': '1.0.0',
        'name': 'LocalSend',
      }),
      headers: {'Content-Type': 'application/json'},
    );
  }

  Future<shelf.Response> _handleGetPublicKey(shelf.Request request) async {
    final publicKey =
        _encryptionService.encodePublicKey(_encryptionService.publicKey);

    _addDebugLog(DebugLogEntry.debug(
      type: DebugLogType.auth,
      message: '返回公钥',
      details: {'publicKey': publicKey},
    ));

    _addDebugLog(DebugLogEntry.info(
      type: DebugLogType.auth,
      message: '加密调试信息',
      details: _encryptionService.getDebugInfo(),
    ));

    return shelf.Response.ok(
      jsonEncode({'publicKey': publicKey}),
      headers: {'Content-Type': 'application/json'},
    );
  }

  Future<shelf.Response> _handleExchangeKey(shelf.Request request) async {
    try {
      final body = await request.readAsString();
      final data = jsonDecode(body) as Map<String, dynamic>;

      final peerId = data['peerId'] as String;
      final peerPublicKey = data['publicKey'] as String;
      final encryptedAESKey = data['encryptedAESKey'] as String?;

      _addDebugLog(DebugLogEntry.debug(
        type: DebugLogType.auth,
        message: '收到密钥交换请求',
        details: {
          'peerId': peerId,
          'peerPublicKey': peerPublicKey,
          'hasEncryptedAESKey': encryptedAESKey != null,
        },
      ));

      _encryptionService.setPeerPublicKey(peerId, peerPublicKey);

      String? aesKey;
      if (encryptedAESKey == null) {
        aesKey = _encryptionService.generateAESKey();
        _encryptionService.setAESKey(peerId, aesKey);

        final encryptedKey =
            _encryptionService.encryptAESKeyWithRSA(aesKey, peerId);

        _addDebugLog(DebugLogEntry.info(
          type: DebugLogType.auth,
          message: '生成并交换AES密钥',
          details: {
            'peerId': peerId,
            'aesKey': aesKey,
            'encryptedAESKey': encryptedKey,
          },
        ));

        _addDebugLog(DebugLogEntry.info(
          type: DebugLogType.auth,
          message: '加密调试信息',
          details: _encryptionService.getDebugInfo(),
        ));

        return shelf.Response.ok(
          jsonEncode({
            'success': true,
            'encryptedAESKey': encryptedKey,
          }),
          headers: {'Content-Type': 'application/json'},
        );
      } else {
        aesKey = _encryptionService.decryptWithRSA(encryptedAESKey);
        _encryptionService.setAESKey(peerId, aesKey);

        _addDebugLog(DebugLogEntry.info(
          type: DebugLogType.auth,
          message: '解密并存储AES密钥',
          details: {
            'peerId': peerId,
            'aesKey': aesKey,
          },
        ));

        _addDebugLog(DebugLogEntry.info(
          type: DebugLogType.auth,
          message: '加密调试信息',
          details: _encryptionService.getDebugInfo(),
        ));

        return shelf.Response.ok(
          jsonEncode({'success': true}),
          headers: {'Content-Type': 'application/json'},
        );
      }
    } catch (e) {
      _addDebugLog(DebugLogEntry.error(
        type: DebugLogType.auth,
        message: '密钥交换失败',
        details: {'error': e.toString()},
      ));

      return shelf.Response.internalServerError(
        body: jsonEncode({'success': false, 'error': e.toString()}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  }

  Future<shelf.Response> _handleGetWebPublicKey(shelf.Request request) async {
    final publicKey =
        _encryptionService.encodePublicKey(_encryptionService.publicKey);

    _addDebugLog(DebugLogEntry.debug(
      type: DebugLogType.auth,
      message: '网页端获取公钥',
      details: {'publicKey': publicKey},
    ));

    return shelf.Response.ok(
      jsonEncode({'publicKey': publicKey}),
      headers: {'Content-Type': 'application/json'},
    );
  }

  Future<shelf.Response> _handleWebExchangeKey(shelf.Request request) async {
    try {
      final body = await request.readAsString();
      final data = jsonDecode(body) as Map<String, dynamic>;

      final sessionId = data['sessionId'] as String;
      final encryptedAESKey = data['encryptedAESKey'] as String;

      _addDebugLog(DebugLogEntry.debug(
        type: DebugLogType.auth,
        message: '网页端密钥交换请求',
        details: {
          'sessionId': sessionId,
          'hasEncryptedAESKey': encryptedAESKey.isNotEmpty,
          'encryptedAESKeyLength': encryptedAESKey.length,
          'encryptedAESKeyPreview': encryptedAESKey.isNotEmpty
              ? '${encryptedAESKey.substring(0, encryptedAESKey.length > 30 ? 30 : encryptedAESKey.length)}...'
              : 'empty',
        },
      ));

      String aesKey;
      try {
        aesKey = _encryptionService.decryptWithRSA(encryptedAESKey);
        _addDebugLog(DebugLogEntry.info(
          type: DebugLogType.auth,
          message: 'RSA解密AES密钥成功',
          details: {
            'sessionId': sessionId,
            'decryptedAesKey': aesKey,
            'decryptedAesKeyLength': aesKey.length,
            'decryptedAesKeyBytesLength': base64Decode(aesKey).length,
          },
        ));
      } catch (e) {
        _addDebugLog(DebugLogEntry.warning(
          type: DebugLogType.auth,
          message: 'RSA解密失败，使用明文AES密钥',
          details: {
            'error': e.toString(),
            'encryptedAESKey': encryptedAESKey,
            'encryptedAESKeyLength': encryptedAESKey.length,
          },
        ));
        aesKey = encryptedAESKey;
      }

      _webSessionAESKeys[sessionId] = aesKey;
      _encryptionService.setAESKey(sessionId, aesKey);

      final aesKeyBytes = base64Decode(aesKey);
      _addDebugLog(DebugLogEntry.info(
        type: DebugLogType.auth,
        message: '网页端密钥交换完成',
        details: {
          'sessionId': sessionId,
          'aesKeyBase64': aesKey,
          'aesKeyBase64Length': aesKey.length,
          'aesKeyBytesLength': aesKeyBytes.length,
          'aesKeyBytesHex': aesKeyBytes
              .map((b) => b.toRadixString(16).padLeft(2, '0'))
              .join(' '),
          'storedInWebSessionKeys': _webSessionAESKeys.containsKey(sessionId),
          'storedInEncryptionService':
              _encryptionService.getAESKey(sessionId) != null,
        },
      ));

      return shelf.Response.ok(
        jsonEncode({'success': true}),
        headers: {'Content-Type': 'application/json'},
      );
    } catch (e) {
      _addDebugLog(DebugLogEntry.error(
        type: DebugLogType.auth,
        message: '网页端密钥交换失败',
        details: {'error': e.toString()},
      ));

      return shelf.Response.internalServerError(
        body: jsonEncode({'success': false, 'error': e.toString()}),
        headers: {'Content-Type': 'application/json'},
      );
    }
  }

  Future<shelf.Response> _handleTransferRequest(shelf.Request request) async {
    final body = await request.readAsString();
    final data = jsonDecode(body) as Map<String, dynamic>;

    final sessionId = data['sessionId'] as String;
    final senderDevice =
        Device.fromJson(data['sender'] as Map<String, dynamic>);
    final filesJson = data['files'] as List;
    final files = filesJson
        .map((f) => TransferFile.fromJson(f as Map<String, dynamic>))
        .toList();

    final session = TransferSession(
      id: sessionId,
      sender: senderDevice,
      files: files,
      isIncoming: true,
    );

    _incomingSessions[sessionId] = session;
    _eventController.add(TransferRequestEvent(session: session));

    return shelf.Response.ok(jsonEncode({'status': 'pending'}),
        headers: {'Content-Type': 'application/json'});
  }

  Future<shelf.Response> _handleTransferAccept(shelf.Request request) async {
    final body = await request.readAsString();
    final data = jsonDecode(body) as Map<String, dynamic>;
    final sessionId = data['sessionId'] as String;

    if (_outgoingSessions.containsKey(sessionId)) {
      _eventController.add(TransferAcceptedEvent(sessionId: sessionId));
      final session = _outgoingSessions[sessionId]!;
      unawaited(_sendAllFiles(session));
    }

    return shelf.Response.ok(jsonEncode({'status': 'accepted'}),
        headers: {'Content-Type': 'application/json'});
  }

  Future<void> _sendAllFiles(TransferSession session) async {
    for (final file in session.files) {
      await _sendSingleFile(session, file);
    }
  }

  Future<void> _sendSingleFile(
      TransferSession session, TransferFile file) async {
    file.status = TransferStatus.transferring;
    file.startTime = DateTime.now();
    _eventController
        .add(FileTransferStartedEvent(sessionId: session.id, fileId: file.id));

    try {
      final sourceFile = File(file.path);
      if (!await sourceFile.exists()) {
        throw Exception('File not found');
      }

      _addDebugLog(DebugLogEntry.info(
        type: DebugLogType.transfer,
        message: '准备发送文件，开始加密',
        details: {
          'sessionId': session.id,
          'fileId': file.id,
          'fileName': file.name,
        },
      ));

      final fileBytes = await sourceFile.readAsBytes();
      final encryptedBytes =
          _encryptionService.encryptBytesWithAES(fileBytes, session.id);

      _addDebugLog(DebugLogEntry.debug(
        type: DebugLogType.transfer,
        message: '文件加密完成',
        details: {
          'originalSize': fileBytes.length,
          'encryptedSize': encryptedBytes.length,
          'aesKey': _encryptionService.getAESKey(session.id),
        },
      ));

      await _dio.post(
        '${session.receiver!.address}/api/transfer/file?sessionId=${session.id}&fileId=${file.id}',
        data: Stream.fromIterable([encryptedBytes]),
        options: dio.Options(
          headers: {
            'Content-Type': 'application/octet-stream',
            'Content-Length': encryptedBytes.length.toString(),
          },
        ),
        onSendProgress: (sent, total) {
          if (total > 0) {
            file.progress = sent / total;
            _eventController.add(FileTransferProgressEvent(
              sessionId: session.id,
              fileId: file.id,
              progress: file.progress,
            ));
          }
        },
      );

      _addDebugLog(DebugLogEntry.info(
        type: DebugLogType.transfer,
        message: '文件传输完成',
        details: {
          'sessionId': session.id,
          'fileId': file.id,
          'fileName': file.name,
        },
      ));

      file.status = TransferStatus.completed;
      file.progress = 1.0;
      file.endTime = DateTime.now();
      _eventController.add(
          FileTransferCompletedEvent(sessionId: session.id, fileId: file.id));
    } catch (e) {
      _addDebugLog(DebugLogEntry.error(
        type: DebugLogType.transfer,
        message: '文件传输失败',
        details: {
          'sessionId': session.id,
          'fileId': file.id,
          'error': e.toString(),
        },
      ));

      file.status = TransferStatus.failed;
      file.errorMessage = e.toString();
      _eventController.add(FileTransferFailedEvent(
        sessionId: session.id,
        fileId: file.id,
        error: e.toString(),
      ));
    }
  }

  Future<shelf.Response> _handleTransferReject(shelf.Request request) async {
    final body = await request.readAsString();
    final data = jsonDecode(body) as Map<String, dynamic>;
    final sessionId = data['sessionId'] as String;

    if (_outgoingSessions.containsKey(sessionId)) {
      _outgoingSessions.remove(sessionId);
      _eventController.add(TransferRejectedEvent(sessionId: sessionId));
    }

    return shelf.Response.ok(jsonEncode({'status': 'rejected'}),
        headers: {'Content-Type': 'application/json'});
  }

  Future<shelf.Response> _handleTransferCancel(shelf.Request request) async {
    final body = await request.readAsString();
    final data = jsonDecode(body) as Map<String, dynamic>;
    final sessionId = data['sessionId'] as String;

    if (_incomingSessions.containsKey(sessionId)) {
      final session = _incomingSessions.remove(sessionId)!;
      for (var file in session.files) {
        if (file.status == TransferStatus.transferring) {
          file.status = TransferStatus.cancelled;
        }
      }
      _eventController.add(TransferCancelledEvent(sessionId: sessionId));
    }

    return shelf.Response.ok(jsonEncode({'status': 'cancelled'}),
        headers: {'Content-Type': 'application/json'});
  }

  Future<shelf.Response> _handleFileUpload(shelf.Request request) async {
    final sessionId = request.url.queryParameters['sessionId'];
    final fileId = request.url.queryParameters['fileId'];

    if (sessionId == null || fileId == null) {
      return shelf.Response.badRequest();
    }

    final session = _incomingSessions[sessionId];
    if (session == null) {
      return shelf.Response.notFound('Session not found');
    }

    final file = session.files.firstWhere((f) => f.id == fileId,
        orElse: () => throw StateError('File not found'));
    file.status = TransferStatus.transferring;
    file.startTime = DateTime.now();
    _eventController
        .add(FileTransferStartedEvent(sessionId: sessionId, fileId: fileId));

    try {
      _addDebugLog(DebugLogEntry.info(
        type: DebugLogType.transfer,
        message: '接收加密文件，准备解密',
        details: {
          'sessionId': sessionId,
          'fileId': fileId,
          'fileName': file.name,
        },
      ));

      final savePath = '$_downloadDir/${file.name}';
      final saveFile = File(savePath);

      await saveFile.parent.create(recursive: true);

      final encryptedBytes = <int>[];
      int receivedBytes = 0;

      await for (final chunk in request.read()) {
        encryptedBytes.addAll(chunk);
        receivedBytes += chunk.length;
        if (file.size > 0) {
          file.progress = receivedBytes / (file.size * 1.1);
          _eventController.add(FileTransferProgressEvent(
            sessionId: sessionId,
            fileId: fileId,
            progress: file.progress,
          ));
        }
      }

      _addDebugLog(DebugLogEntry.debug(
        type: DebugLogType.transfer,
        message: '接收完成，开始解密',
        details: {
          'encryptedSize': encryptedBytes.length,
          'aesKey': _encryptionService.getAESKey(sessionId),
        },
      ));

      final decryptedBytes = _encryptionService.decryptBytesWithAES(
        Uint8List.fromList(encryptedBytes),
        sessionId,
      );

      await saveFile.writeAsBytes(decryptedBytes);

      _addDebugLog(DebugLogEntry.info(
        type: DebugLogType.transfer,
        message: '文件解密完成并保存',
        details: {
          'sessionId': sessionId,
          'fileId': fileId,
          'fileName': file.name,
          'originalSize': decryptedBytes.length,
        },
      ));

      file.path = savePath;
      file.status = TransferStatus.completed;
      file.progress = 1.0;
      file.endTime = DateTime.now();

      _eventController.add(
          FileTransferCompletedEvent(sessionId: sessionId, fileId: fileId));

      return shelf.Response.ok(jsonEncode({'status': 'success'}),
          headers: {'Content-Type': 'application/json'});
    } catch (e) {
      _addDebugLog(DebugLogEntry.error(
        type: DebugLogType.transfer,
        message: '文件接收或解密失败',
        details: {
          'sessionId': sessionId,
          'fileId': fileId,
          'error': e.toString(),
        },
      ));

      file.status = TransferStatus.failed;
      file.errorMessage = e.toString();
      _eventController.add(FileTransferFailedEvent(
          sessionId: sessionId, fileId: fileId, error: e.toString()));

      return shelf.Response.internalServerError(
          body: jsonEncode({'error': e.toString()}));
    }
  }

  Future<String> sendFiles(
      Device targetDevice, List<String> filePaths, Device senderDevice) async {
    final sessionId = const Uuid().v4();

    _addDebugLog(DebugLogEntry.info(
      type: DebugLogType.auth,
      message: '开始密钥交换流程',
      details: {
        'sessionId': sessionId,
        'targetDevice': targetDevice.name,
        'targetAddress': targetDevice.address,
      },
    ));

    try {
      final publicKeyResponse = await _dio.get(
        '${targetDevice.address}/api/encryption/public-key',
      );

      final peerPublicKey = (publicKeyResponse.data
          as Map<String, dynamic>)['publicKey'] as String;

      _addDebugLog(DebugLogEntry.debug(
        type: DebugLogType.auth,
        message: '获取到对方公钥',
        details: {'peerPublicKey': peerPublicKey},
      ));

      _encryptionService.setPeerPublicKey(sessionId, peerPublicKey);

      final exchangeResponse = await _dio.post(
        '${targetDevice.address}/api/encryption/exchange-key',
        data: jsonEncode({
          'peerId': senderDevice.id,
          'publicKey':
              _encryptionService.encodePublicKey(_encryptionService.publicKey),
        }),
        options: dio.Options(headers: {'Content-Type': 'application/json'}),
      );

      final exchangeData = exchangeResponse.data as Map<String, dynamic>;
      final encryptedAESKey = exchangeData['encryptedAESKey'] as String;
      final aesKey = _encryptionService.decryptWithRSA(encryptedAESKey);
      _encryptionService.setAESKey(sessionId, aesKey);

      _addDebugLog(DebugLogEntry.info(
        type: DebugLogType.auth,
        message: '密钥交换完成，准备传输文件',
        details: {
          'sessionId': sessionId,
          'aesKey': aesKey,
        },
      ));

      _addDebugLog(DebugLogEntry.info(
        type: DebugLogType.auth,
        message: '加密调试信息',
        details: _encryptionService.getDebugInfo(),
      ));
    } catch (e) {
      _addDebugLog(DebugLogEntry.error(
        type: DebugLogType.auth,
        message: '密钥交换失败',
        details: {'error': e.toString()},
      ));
      rethrow;
    }

    final files = <TransferFile>[];
    for (final path in filePaths) {
      final file = File(path);
      final stat = await file.stat();
      files.add(TransferFile(
        id: const Uuid().v4(),
        name: file.uri.pathSegments.last,
        size: stat.size,
        path: path,
      ));
    }

    final session = TransferSession(
      id: sessionId,
      receiver: targetDevice,
      files: files,
      isIncoming: false,
    );
    _outgoingSessions[sessionId] = session;

    try {
      final requestData = {
        'sessionId': sessionId,
        'sender': senderDevice.toJson(),
        'files': files.map((f) => f.toJson()).toList(),
      };

      await _dio.post(
        '${targetDevice.address}/api/transfer/request',
        data: jsonEncode(requestData),
        options: dio.Options(headers: {'Content-Type': 'application/json'}),
      );

      return sessionId;
    } catch (e) {
      _outgoingSessions.remove(sessionId);
      rethrow;
    }
  }

  Future<void> acceptTransfer(String sessionId) async {
    final session = _incomingSessions[sessionId];
    if (session == null) return;

    try {
      await _dio.post(
        '${session.sender!.address}/api/transfer/accept',
        data: jsonEncode({'sessionId': sessionId}),
        options: dio.Options(headers: {'Content-Type': 'application/json'}),
      );
    } catch (e) {
      print('Accept failed: $e');
    }
  }

  Future<void> rejectTransfer(String sessionId) async {
    final session = _incomingSessions.remove(sessionId);
    if (session == null) return;

    try {
      await _dio.post(
        '${session.sender!.address}/api/transfer/reject',
        data: jsonEncode({'sessionId': sessionId}),
        options: dio.Options(headers: {'Content-Type': 'application/json'}),
      );
    } catch (e) {
      print('Reject failed: $e');
    }
  }

  Future<void> cancelTransfer(String sessionId) async {
    final session = _outgoingSessions.remove(sessionId);
    if (session == null) return;

    try {
      await _dio.post(
        '${session.receiver!.address}/api/transfer/cancel',
        data: jsonEncode({'sessionId': sessionId}),
        options: dio.Options(headers: {'Content-Type': 'application/json'}),
      );
    } catch (e) {
      print('Cancel failed: $e');
    }
  }

  TransferSession? getSession(String sessionId) {
    return _outgoingSessions[sessionId] ?? _incomingSessions[sessionId];
  }

  Future<void> stopServer() async {
    _stopSessionCleanup();
    await _server?.close();
    await _serverIPv6?.close();
    await _eventController.close();
  }
}

void unawaited(Future<void>? future) {}

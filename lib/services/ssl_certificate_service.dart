import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

class SSLCertificateService {
  late SecurityContext _securityContext;
  bool _initialized = false;

  SecurityContext get securityContext => _securityContext;
  bool get isInitialized => _initialized;

  SSLCertificateService();

  Future<void> initialize() async {
    if (_initialized) return;

    _securityContext = SecurityContext(withTrustedRoots: true);

    try {
      await _loadCertificates();
      _initialized = true;
    } catch (e) {
      print('Failed to load SSL certificates: $e');
      print('HTTPS will not be available, falling back to HTTP');
      rethrow;
    }
  }

  Future<void> _loadCertificates() async {
    final appDocDir = await getApplicationDocumentsDirectory();
    final certDir = Directory('${appDocDir.path}/LocalSend/certs');

    if (!await certDir.exists()) {
      await certDir.create(recursive: true);
    }

    final certPath = '${certDir.path}/server.crt';
    final keyPath = '${certDir.path}/server.key';

    final certFile = File(certPath);
    final keyFile = File(keyPath);

    if (await certFile.exists() && await keyFile.exists()) {
      final certBytes = await certFile.readAsBytes();
      final keyBytes = await keyFile.readAsBytes();

      _securityContext.useCertificateChainBytes(certBytes);
      _securityContext.usePrivateKeyBytes(keyBytes);
      print('Loaded SSL certificates from: $certDir');
      return;
    }

    try {
      final certBytes = await rootBundle.load('assets/certs/server.crt');
      final keyBytes = await rootBundle.load('assets/certs/server.key');

      _securityContext.useCertificateChainBytes(certBytes.buffer.asUint8List());
      _securityContext.usePrivateKeyBytes(keyBytes.buffer.asUint8List());
      print('Loaded SSL certificates from assets');
      return;
    } catch (e) {
      print('No SSL certificates found in assets or documents directory');
      print('Please provide SSL certificates or use HTTP mode');
      rethrow;
    }
  }
}

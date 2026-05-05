import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:encrypt/encrypt.dart';
import 'package:pointycastle/export.dart' as pc;

typedef LogCallback = void Function(
    String message, Map<String, dynamic>? details);

class EncryptionService {
  late pc.RSAPrivateKey _privateKey;
  late pc.RSAPublicKey _publicKey;
  final Map<String, pc.RSAPublicKey> _peerPublicKeys = {};
  final Map<String, String> _aesKeys = {};

  LogCallback? _logCallback;

  pc.RSAPublicKey get publicKey => _publicKey;

  EncryptionService({LogCallback? logCallback}) {
    _logCallback = logCallback;
    _generateRSAKeyPair();
  }

  void setLogCallback(LogCallback callback) {
    _logCallback = callback;
  }

  void _log(String message, [Map<String, dynamic>? details]) {
    if (_logCallback != null) {
      _logCallback!(message, details);
    }
    print('[Encryption] $message');
    if (details != null) {
      print('  Details: ${jsonEncode(details)}');
    }
  }

  void _generateRSAKeyPair() {
    _log('开始生成 RSA 密钥对...');

    final secureRandom = _getSecureRandom();
    final rsaKeyGen = pc.RSAKeyGenerator()
      ..init(pc.ParametersWithRandom(
        pc.RSAKeyGeneratorParameters(BigInt.from(65537), 2048, 64),
        secureRandom,
      ));
    final pair = rsaKeyGen.generateKeyPair();
    _privateKey = pair.privateKey as pc.RSAPrivateKey;
    _publicKey = pair.publicKey as pc.RSAPublicKey;

    _log('RSA 密钥对生成成功', {
      'publicKey': encodePublicKey(_publicKey),
      'privateKey': {
        'modulus': base64Encode(_bigIntToBytes(_privateKey.modulus!)),
        'privateExponent':
            base64Encode(_bigIntToBytes(_privateKey.privateExponent!)),
      },
    });
  }

  pc.SecureRandom _getSecureRandom() {
    final secureRandom = pc.FortunaRandom();
    final random = Random.secure();
    final seed = Uint8List(32);
    for (int i = 0; i < 32; i++) {
      seed[i] = random.nextInt(256);
    }
    secureRandom.seed(pc.KeyParameter(seed));
    return secureRandom;
  }

  String encodePublicKey(pc.RSAPublicKey publicKey) {
    final n = publicKey.modulus!;
    final e = publicKey.exponent!;
    final nBytes = _bigIntToBytes(n);
    final eBytes = _bigIntToBytes(e);
    return base64Encode(utf8.encode(jsonEncode({
      'n': base64Encode(nBytes),
      'e': base64Encode(eBytes),
    })));
  }

  pc.RSAPublicKey decodePublicKey(String encoded) {
    final data =
        jsonDecode(utf8.decode(base64Decode(encoded))) as Map<String, dynamic>;
    final nBytes = base64Decode(data['n'] as String);
    final eBytes = base64Decode(data['e'] as String);
    return pc.RSAPublicKey(
      _bytesToBigInt(nBytes),
      _bytesToBigInt(eBytes),
    );
  }

  Uint8List _bigIntToBytes(BigInt number) {
    final bytes = <int>[];
    var n = number;
    while (n > BigInt.zero) {
      bytes.insert(0, (n & BigInt.from(0xff)).toInt());
      n = n >> 8;
    }
    if (bytes.isEmpty) {
      bytes.add(0);
    }
    return Uint8List.fromList(bytes);
  }

  BigInt _bytesToBigInt(Uint8List bytes) {
    var result = BigInt.zero;
    for (final byte in bytes) {
      result = (result << 8) | BigInt.from(byte);
    }
    return result;
  }

  String encryptWithRSA(String plaintext, pc.RSAPublicKey publicKey) {
    _log('开始 RSA 加密', {
      'plaintextLength': plaintext.length,
      'plaintextPreview': plaintext.length > 50
          ? '${plaintext.substring(0, 50)}...'
          : plaintext,
    });
    final cipher = pc.PKCS1Encoding(pc.RSAEngine())
      ..init(true, pc.PublicKeyParameter<pc.RSAPublicKey>(publicKey));
    final inputBytes = utf8.encode(plaintext);
    final encryptedBytes = _processInBlocks(cipher, inputBytes, true);
    final result = base64Encode(encryptedBytes);
    _log('RSA 加密完成', {
      'encryptedResult': result,
      'encryptedLength': result.length,
    });
    return result;
  }

  String decryptWithRSA(String ciphertext) {
    _log('开始 RSA 解密', {
      'ciphertextLength': ciphertext.length,
    });
    final cipher = pc.PKCS1Encoding(pc.RSAEngine())
      ..init(false, pc.PrivateKeyParameter<pc.RSAPrivateKey>(_privateKey));
    final inputBytes = base64Decode(ciphertext);
    final decryptedBytes = _processInBlocks(cipher, inputBytes, false);
    final result = utf8.decode(decryptedBytes);
    _log('RSA 解密完成', {
      'decryptedResult': result,
      'decryptedLength': result.length,
    });
    return result;
  }

  Uint8List _processInBlocks(
      pc.AsymmetricBlockCipher cipher, Uint8List input, bool encrypt) {
    final blockSize = cipher.inputBlockSize;
    final output = <int>[];
    int position = 0;
    while (position < input.length) {
      final chunkSize = min(blockSize, input.length - position);
      final chunk = input.sublist(position, position + chunkSize);
      final processed = cipher.process(chunk);
      output.addAll(processed);
      position += chunkSize;
    }
    return Uint8List.fromList(output);
  }

  String generateAESKey() {
    _log('生成新的 AES 密钥');
    final secureRandom = _getSecureRandom();
    final keyBytes = secureRandom.nextBytes(32);
    final aesKey = base64Encode(keyBytes);
    _log('AES 密钥生成成功', {
      'aesKey': aesKey,
      'keyLength': keyBytes.length,
    });
    return aesKey;
  }

  void setPeerPublicKey(String peerId, String encodedPublicKey) {
    _log('设置对端公钥', {
      'peerId': peerId,
      'encodedPublicKey': encodedPublicKey,
    });
    _peerPublicKeys[peerId] = decodePublicKey(encodedPublicKey);
  }

  void setAESKey(String sessionId, String aesKey) {
    _log('设置会话 AES 密钥', {
      'sessionId': sessionId,
      'aesKey': aesKey,
    });
    _aesKeys[sessionId] = aesKey;
  }

  String? getAESKey(String sessionId) {
    return _aesKeys[sessionId];
  }

  Uint8List _pkcs7Pad(Uint8List data) {
    final blockSize = 16;
    final padLen = blockSize - (data.length % blockSize);
    final padded = Uint8List(data.length + padLen);
    padded.setRange(0, data.length, data);
    for (int i = data.length; i < padded.length; i++) {
      padded[i] = padLen;
    }
    return padded;
  }

  Uint8List _pkcs7Unpad(Uint8List data) {
    if (data.isEmpty) {
      return data;
    }
    final padding = data[data.length - 1];
    if (padding < 1 || padding > 16) {
      return data;
    }
    for (int i = data.length - padding; i < data.length; i++) {
      if (data[i] != padding) {
        return data;
      }
    }
    return data.sublist(0, data.length - padding);
  }

  String encryptWithAES(String plaintext, String sessionId) {
    final aesKey = _aesKeys[sessionId];
    if (aesKey == null) {
      throw Exception('AES key not found for session: $sessionId');
    }
    final aesKeyBytes = base64Decode(aesKey);
    _log('开始 AES 字符串加密', {
      'sessionId': sessionId,
      'aesKeyBase64': aesKey,
      'aesKeyLength': aesKey.length,
      'aesKeyBytesLength': aesKeyBytes.length,
      'aesKeyHex':
          aesKeyBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' '),
      'plaintextLength': plaintext.length,
      'plaintext': plaintext,
    });
    final key = Key(aesKeyBytes);
    final ivBytes = _getSecureRandom().nextBytes(16);
    final iv = IV(ivBytes);
    _log('AES 加密 IV', {
      'ivHex':
          ivBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' '),
    });
    final encrypter = Encrypter(AES(key, mode: AESMode.cbc, padding: null));
    final plaintextBytes = utf8.encode(plaintext);
    final paddedData = _pkcs7Pad(plaintextBytes);
    final encrypted = encrypter.encryptBytes(paddedData, iv: iv);
    _log('AES 加密中间结果', {
      'encryptedBytesHex': encrypted.bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join(' '),
      'encryptedBytesLength': encrypted.bytes.length,
    });
    final result = base64Encode(ivBytes + encrypted.bytes);
    _log('AES 字符串加密完成', {
      'sessionId': sessionId,
      'encryptedResultBase64': result,
      'encryptedLength': result.length,
    });
    return result;
  }

  String decryptWithAES(String ciphertext, String sessionId) {
    final aesKey = _aesKeys[sessionId];
    if (aesKey == null) {
      throw Exception('AES key not found for session: $sessionId');
    }
    final aesKeyBytes = base64Decode(aesKey);
    _log('开始 AES 字符串解密', {
      'sessionId': sessionId,
      'aesKeyBase64': aesKey,
      'aesKeyLength': aesKey.length,
      'aesKeyBytesLength': aesKeyBytes.length,
      'aesKeyHex':
          aesKeyBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' '),
      'ciphertextLength': ciphertext.length,
      'ciphertextBase64': ciphertext,
    });

    if (!_isValidBase64(ciphertext)) {
      _log('Base64 格式无效，可能是明文消息', {
        'ciphertext': ciphertext,
      });
      throw FormatException('Invalid Base64 format');
    }

    final key = Key(aesKeyBytes);
    final data = base64Decode(ciphertext);

    if (data.length < 16) {
      _log('数据长度不足，无法提取 IV', {
        'dataLength': data.length,
      });
      throw FormatException('Data too short, missing IV');
    }

    final ivBytes = data.sublist(0, 16);
    final iv = IV(ivBytes);
    final encryptedData = data.sublist(16);

    _log('AES 解密参数详细', {
      'ivHex':
          ivBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' '),
      'encryptedDataHex': encryptedData
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join(' '),
      'encryptedDataLength': encryptedData.length,
    });

    final encrypter = Encrypter(AES(key, mode: AESMode.cbc, padding: null));
    final decryptedWithPadding = encrypter.decryptBytes(Encrypted(encryptedData), iv: iv);
    final unpadded = _pkcs7Unpad(Uint8List.fromList(decryptedWithPadding));
    final result = utf8.decode(unpadded);
    _log('AES 字符串解密完成', {
      'sessionId': sessionId,
      'decryptedResult': result,
      'decryptedLength': result.length,
    });

    return result;
  }

  bool _isValidBase64(String str) {
    try {
      base64Decode(str);
      return true;
    } catch (e) {
      return false;
    }
  }

  Uint8List encryptBytesWithAES(Uint8List data, String sessionId) {
    final aesKey = _aesKeys[sessionId];
    if (aesKey == null) {
      throw Exception('AES key not found for session: $sessionId');
    }
    _log('开始 AES 字节加密', {
      'sessionId': sessionId,
      'aesKey': aesKey,
      'dataSize': data.length,
    });
    final key = Key(base64Decode(aesKey));
    final ivBytes = _getSecureRandom().nextBytes(16);
    final iv = IV(ivBytes);
    final encrypter = Encrypter(AES(key, mode: AESMode.cbc, padding: null));
    final paddedData = _pkcs7Pad(data);
    final encrypted = encrypter.encryptBytes(paddedData, iv: iv);
    final result = Uint8List.fromList(ivBytes + encrypted.bytes);
    _log('AES 字节加密完成', {
      'sessionId': sessionId,
      'encryptedSize': result.length,
    });
    return result;
  }

  Uint8List decryptBytesWithAES(Uint8List encryptedData, String sessionId) {
    final aesKey = _aesKeys[sessionId];
    if (aesKey == null) {
      throw Exception('AES key not found for session: $sessionId');
    }
    _log('开始 AES 字节解密', {
      'sessionId': sessionId,
      'aesKey': aesKey,
      'encryptedSize': encryptedData.length,
    });
    final key = Key(base64Decode(aesKey));
    final iv = IV(encryptedData.sublist(0, 16));
    final data = encryptedData.sublist(16);
    
    final encrypter = Encrypter(AES(key, mode: AESMode.cbc, padding: null));
    final decryptedWithPadding = Uint8List.fromList(encrypter.decryptBytes(Encrypted(data), iv: iv));
    final result = _pkcs7Unpad(decryptedWithPadding);
    
    _log('AES 字节解密完成', {
      'sessionId': sessionId,
      'decryptedSize': result.length,
    });
    
    return result;
  }

  String encryptAESKeyWithRSA(String aesKey, String peerId) {
    _log('使用 RSA 加密 AES 密钥', {
      'peerId': peerId,
      'aesKey': aesKey,
    });
    final peerPublicKey = _peerPublicKeys[peerId];
    if (peerPublicKey == null) {
      throw Exception('Public key not found for peer: $peerId');
    }
    final result = encryptWithRSA(aesKey, peerPublicKey);
    _log('AES 密钥 RSA 加密完成', {
      'peerId': peerId,
      'encryptedAESKey': result,
    });
    return result;
  }

  Map<String, dynamic> getDebugInfo() {
    return {
      'publicKey': encodePublicKey(_publicKey),
      'privateKey': {
        'n': base64Encode(_bigIntToBytes(_privateKey.modulus!)),
        'd': base64Encode(_bigIntToBytes(_privateKey.privateExponent!)),
      },
      'peerPublicKeys':
          _peerPublicKeys.map((id, key) => MapEntry(id, encodePublicKey(key))),
      'aesKeys': _aesKeys,
    };
  }
}

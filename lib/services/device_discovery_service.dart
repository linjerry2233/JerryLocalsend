import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import '../models/device.dart';

class DeviceDiscoveryService {
  static const int multicastPort = 5477;
  static const int httpPort = 5478;
  static const String multicastAddress = '224.0.0.167';
  static const String _deviceIdKey = 'device_id';

  RawDatagramSocket? _multicastSocket;
  Timer? _announcementTimer;
  final Map<String, Device> _devices = {};
  final StreamController<List<Device>> _devicesController =
      StreamController.broadcast();
  final NetworkInfo _networkInfo = NetworkInfo();

  late final String _deviceId;
  late final String _deviceName;
  late final DeviceType _deviceType;
  String? _localIp;
  String? _localIpIPv6;

  Stream<List<Device>> get devicesStream => _devicesController.stream;
  List<Device> get devices => _devices.values.toList();
  String get deviceId => _deviceId;
  String get deviceName => _deviceName;
  DeviceType get deviceType => _deviceType;
  String? get localIp => _localIp;
  String? get localIpIPv6 => _localIpIPv6;

  DeviceDiscoveryService() {
    _deviceName = _getDeviceName();
    _deviceType = _getDeviceType();
  }

  Future<void> _loadOrGenerateDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    String? deviceId = prefs.getString(_deviceIdKey);
    if (deviceId == null || deviceId.isEmpty) {
      deviceId = const Uuid().v4();
      await prefs.setString(_deviceIdKey, deviceId);
      print('生成新的设备 ID: $deviceId');
    } else {
      print('加载已保存的设备 ID: $deviceId');
    }
    _deviceId = deviceId;
  }

  String _getDeviceName() {
    if (Platform.isAndroid) return 'Android 设备';
    if (Platform.isIOS) return 'iOS 设备';
    if (Platform.isWindows) return Platform.localHostname;
    if (Platform.isMacOS) return Platform.localHostname;
    if (Platform.isLinux) return Platform.localHostname;
    return '未知设备';
  }

  DeviceType _getDeviceType() {
    if (Platform.isAndroid || Platform.isIOS) return DeviceType.mobile;
    return DeviceType.desktop;
  }

  Future<void> start() async {
    await _loadOrGenerateDeviceId();
    await _getLocalIp();
    await _startMulticastListener();
    _startAnnouncements();
  }

  Future<void> _getLocalIp() async {
    try {
      if (Platform.isAndroid || Platform.isIOS) {
        _localIp = await _networkInfo.getWifiIP();
        print('移动设备 IP: $_localIp');
      } else {
        final interfaces = await NetworkInterface.list();
        print('发现 ${interfaces.length} 个网络接口');

        final candidates = <String>[];
        final candidatesIPv6 = <String>[];
        final virtualKeywords = [
          'virtual',
          'vmware',
          'virtualbox',
          'hyper-v',
          'vpn',
          'tap',
          'tun',
          'docker',
          'wsl',
          'loopback',
          'pseudo'
        ];

        for (final interface in interfaces) {
          final nameLower = interface.name.toLowerCase();
          final isVirtual = virtualKeywords.any((k) => nameLower.contains(k));

          if (isVirtual) {
            print('跳过虚拟网卡: ${interface.name}');
            continue;
          }

          print('接口: ${interface.name}');
          for (final addr in interface.addresses) {
            print(
                '  地址: ${addr.address}, 类型: ${addr.type}, 回环: ${addr.isLoopback}');
            if (!addr.isLoopback) {
              if (addr.type == InternetAddressType.IPv4) {
                candidates.add(addr.address);
              } else if (addr.type == InternetAddressType.IPv6) {
                if (!addr.address.startsWith('fe80') &&
                    !addr.address.startsWith('::1')) {
                  candidatesIPv6.add(addr.address);
                }
              }
            }
          }
        }

        if (candidates.isNotEmpty) {
          print('所有候选 IPv4: $candidates');

          final lanPatterns = [
            RegExp(r'^192\.168\.'),
            RegExp(r'^10\.'),
            RegExp(r'^172\.(1[6-9]|2[0-9]|3[01])\.'),
          ];

          String selectedIp = '';
          for (final pattern in lanPatterns) {
            selectedIp = candidates.firstWhere(
              (ip) => pattern.hasMatch(ip),
              orElse: () => '',
            );
            if (selectedIp.isNotEmpty) break;
          }

          if (selectedIp.isNotEmpty) {
            _localIp = selectedIp;
            print('选择的局域网 IPv4: $_localIp');
          } else {
            _localIp = candidates.first;
            print('未找到标准局域网 IPv4，使用第一个候选: $_localIp');
          }
        } else {
          print('未找到合适的 IPv4 网络接口，使用 127.0.0.1');
          _localIp = '127.0.0.1';
        }

        if (candidatesIPv6.isNotEmpty) {
          print('所有候选 IPv6: $candidatesIPv6');
          String? selectedIPv6;

          for (final ip in candidatesIPv6) {
            if (!ip.startsWith('fe80') &&
                !ip.startsWith('::1') &&
                !ip.startsWith('fc') &&
                !ip.startsWith('fd')) {
              selectedIPv6 = ip;
              break;
            }
          }

          if (selectedIPv6 == null) {
            for (final ip in candidatesIPv6) {
              if (!ip.startsWith('fe80') && !ip.startsWith('::1')) {
                selectedIPv6 = ip;
                break;
              }
            }
          }

          _localIpIPv6 = selectedIPv6 ?? candidatesIPv6.first;
          print('选择的 IPv6: $_localIpIPv6');
        }
      }
    } catch (e) {
      print('获取本地 IP 失败: $e');
      _localIp = '127.0.0.1';
    }
  }

  Future<void> _startMulticastListener() async {
    try {
      _multicastSocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        multicastPort,
        reuseAddress: true,
        reusePort: true,
      );

      _multicastSocket!.joinMulticast(InternetAddress(multicastAddress));

      _multicastSocket!.listen((RawSocketEvent event) {
        if (event == RawSocketEvent.read) {
          final datagram = _multicastSocket!.receive();
          if (datagram != null) {
            _handleIncomingMessage(datagram);
          }
        }
      });
    } catch (e) {
      print('启动组播监听失败: $e');
    }
  }

  void _startAnnouncements() {
    _sendAnnouncement();
    _announcementTimer = Timer.periodic(const Duration(seconds: 3), (timer) {
      _sendAnnouncement();
      _cleanupStaleDevices();
    });
  }

  void _sendAnnouncement() {
    if (_multicastSocket == null || _localIp == null) return;

    final device = Device(
      id: _deviceId,
      name: _deviceName,
      ip: _localIp!,
      port: httpPort,
      type: _deviceType,
      lastSeen: DateTime.now(),
    );

    final message = jsonEncode(device.toJson());
    final data = utf8.encode(message);

    try {
      _multicastSocket!.send(
        data,
        InternetAddress(multicastAddress),
        multicastPort,
      );
    } catch (e) {
      print('发送公告失败: $e');
    }
  }

  void _handleIncomingMessage(Datagram datagram) {
    try {
      final message = utf8.decode(datagram.data);
      final json = jsonDecode(message) as Map<String, dynamic>;
      final device = Device.fromJson(json);

      if (device.id == _deviceId) return;

      device.lastSeen = DateTime.now();
      _devices[device.id] = device;
      _devicesController.add(_devices.values.toList());
    } catch (e) {
      print('处理传入消息失败: $e');
    }
  }

  void _cleanupStaleDevices() {
    final now = DateTime.now();
    final toRemove = <String>[];

    _devices.forEach((id, device) {
      if (device.lastSeen != null &&
          now.difference(device.lastSeen!).inSeconds > 10) {
        toRemove.add(id);
      }
    });

    for (final id in toRemove) {
      _devices.remove(id);
    }

    if (toRemove.isNotEmpty) {
      _devicesController.add(_devices.values.toList());
    }
  }

  Future<void> stop() async {
    _announcementTimer?.cancel();
    _multicastSocket?.close();
    await _devicesController.close();
  }
}

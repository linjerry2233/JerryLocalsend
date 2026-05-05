class Device {
  final String id;
  final String name;
  final String ip;
  final int port;
  final DeviceType type;
  DateTime? lastSeen;

  Device({
    required this.id,
    required this.name,
    required this.ip,
    required this.port,
    required this.type,
    this.lastSeen,
  });

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'ip': ip,
      'port': port,
      'type': type.name,
      'lastSeen': lastSeen?.toIso8601String(),
    };
  }

  factory Device.fromJson(Map<String, dynamic> json) {
    return Device(
      id: json['id'] as String,
      name: json['name'] as String,
      ip: json['ip'] as String,
      port: json['port'] as int,
      type: DeviceType.values.firstWhere(
        (e) => e.name == json['type'],
        orElse: () => DeviceType.desktop,
      ),
      lastSeen: json['lastSeen'] != null
          ? DateTime.parse(json['lastSeen'] as String)
          : null,
    );
  }

  String get address => 'http://$ip:$port';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Device && runtimeType == other.runtimeType && id == other.id;

  @override
  int get hashCode => id.hashCode;
}

enum DeviceType {
  desktop,
  mobile,
  tablet,
  unknown,
}

extension DeviceTypeExtension on DeviceType {
  String get displayName {
    switch (this) {
      case DeviceType.desktop:
        return '电脑';
      case DeviceType.mobile:
        return '手机';
      case DeviceType.tablet:
        return '平板';
      case DeviceType.unknown:
        return '未知';
    }
  }

  String get icon {
    switch (this) {
      case DeviceType.desktop:
        return '💻';
      case DeviceType.mobile:
        return '📱';
      case DeviceType.tablet:
        return '📱';
      case DeviceType.unknown:
        return '📦';
    }
  }
}

# LocalSend - 局域网快速文件传输

一款支持电脑端和 Android 手机端的局域网文件传输应用，传输速度快。

## 功能特性

- 🚀 快速发现局域网内的设备
- 📁 支持多文件同时传输
- ⚡ 高速传输，充分利用局域网带宽
- 📱 同时支持 Windows / macOS / Linux 和 Android
- 🎨 简洁美观的用户界面
- 📊 实时显示传输进度和速度

## 技术架构

- **跨平台框架**: Flutter
- **设备发现**: UDP 多播
- **文件传输**: HTTP/HTTPS
- **状态管理**: Provider

## 项目结构

```
localsend/
├── lib/
│   ├── main.dart                 # 应用入口
│   ├── models/                   # 数据模型
│   │   ├── device.dart           # 设备信息
│   │   └── transfer_file.dart    # 传输文件信息
│   ├── providers/                # 状态管理
│   │   └── app_provider.dart     # 应用状态
│   ├── screens/                  # UI 页面
│   │   ├── home_screen.dart      # 主页面
│   │   ├── transfer_dialog.dart  # 传输详情对话框
│   │   └── receive_dialog.dart   # 接收文件对话框
│   └── services/                 # 核心服务
│       ├── device_discovery_service.dart  # 设备发现服务
│       └── file_transfer_service.dart     # 文件传输服务
├── android/                      # Android 配置
├── windows/                      # Windows 配置
└── pubspec.yaml                  # 依赖配置
```

## 快速开始

### 前置条件

- Flutter SDK (3.0.0+)
- Android Studio / VS Code
- Android SDK (用于 Android 开发)
- Visual Studio (用于 Windows 桌面开发)

### 安装依赖

```bash
flutter pub get
```

### 运行应用

**Android 端:**
```bash
flutter run
```

**Windows 端:**
```bash
flutter run -d windows
```

**macOS 端:**
```bash
flutter run -d macos
```

**Linux 端:**
```bash
flutter run -d linux
```

### 构建发布版本

**Android APK:**
```bash
flutter build apk --release
```

**Windows:**
```bash
flutter build windows --release
```

## 使用说明

1. **启动应用**: 在两台设备上同时打开 LocalSend 应用
2. **选择文件**: 点击"选择文件"按钮，选择要传输的文件
3. **选择设备**: 从设备列表中选择目标设备
4. **发送文件**: 点击"发送"按钮开始传输
5. **确认接收**: 目标设备上会弹出接收确认对话框

## 网络要求

- 所有设备需连接在同一局域网
- 防火墙需允许 UDP 53317 和 TCP 53318 端口

## 端口说明

- **UDP 53317**: 设备发现多播端口
- **TCP 53318**: 文件传输 HTTP 服务端口

## 注意事项

- Android 设备需要授予存储和网络权限
- 首次使用时请允许防火墙请求
- 建议在 WiFi 5 或 WiFi 6 网络下使用以获得最佳传输速度

## 许可证

MIT License

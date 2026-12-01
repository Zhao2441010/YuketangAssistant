import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart'
    hide NotificationVisibility;

import '../api/qr_login.dart';
import '../utils/logger.dart';
import '../utils/qr_encoder.dart';
import 'login.dart' show handleLoginSuccess;

@pragma('vm:entry-point')
void _qrLoginForegroundCallback() {
  FlutterForegroundTask.setTaskHandler(_QrLoginKeepAliveHandler());
}

class _QrLoginKeepAliveHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}

/// 独立的微信扫码登录页（与账号密码登录分离）。
///
/// 走网页版 `/web` 登录页的链路：`app-web-pre-info` 取 `qrContent`，客户端自己
/// 把它画成二维码（网页版下发的 `qrImage` 是空串），再用 `app-web-login` 做 30s
/// 长轮询。扫码要切到微信，App 退到后台后那条长轮询连接会被系统掐断，因此这里
/// 起一个前台保活服务（带 WiFi 锁），和课堂 WebSocket 的做法一致。
class QRLoginPage extends StatefulWidget {
  const QRLoginPage({super.key});

  @override
  State<QRLoginPage> createState() => _QRLoginPageState();
}

class _QRLoginPageState extends State<QRLoginPage> with WidgetsBindingObserver {
  WebQrLogin? _login;

  /// 当前二维码对应的已编码矩阵，避免每帧重新编码。
  QrCode? _qrCode;
  String? _qrCodeToken;

  QrProgress _progress = const QrProgress(
    phase: QrPhase.waiting,
    countdown: 0,
    message: '正在获取二维码…',
    pollCount: 0,
  );
  bool _initializing = true;
  bool _finishing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startForegroundService();
    _start();
  }

  Future<void> _startForegroundService() async {
    try {
      FlutterForegroundTask.init(
        androidNotificationOptions: AndroidNotificationOptions(
          channelId: 'qr_login_service',
          channelName: '扫码登录保活',
          channelDescription: 'Keep QR login polling alive while scanning',
        ),
        iosNotificationOptions: const IOSNotificationOptions(
          showNotification: false,
        ),
        foregroundTaskOptions: ForegroundTaskOptions(
          eventAction: ForegroundTaskEventAction.repeat(5000),
          allowWifiLock: true,
        ),
      );

      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.restartService();
      } else {
        await FlutterForegroundTask.startService(
          notificationTitle: '扫码登录中',
          notificationText: '正在等待扫码确认…',
          callback: _qrLoginForegroundCallback,
        );
      }
    } catch (e) {
      logger.w('启动扫码登录保活服务失败：$e');
    }
  }

  Future<void> _stopForegroundService() async {
    try {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
    } catch (e) {
      logger.w('停止扫码登录保活服务失败：$e');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // 扫码通常要切到微信，回到前台时那条长轮询连接多半已被系统掐断。
    // 这里主动打断并立刻用同一个 token 重发，免得一直卡在“等待扫码确认”。
    if (state == AppLifecycleState.resumed && !_finishing) {
      _login?.kick('回到前台');
    }
  }

  Future<void> _start() async {
    setState(() {
      _initializing = true;
      _finishing = false;
      _progress = const QrProgress(
        phase: QrPhase.waiting,
        countdown: 0,
        message: '正在获取二维码…',
        pollCount: 0,
      );
    });

    _login?.dispose();
    final login = WebQrLogin();
    _login = login;
    login.onProgress = (p) {
      if (!mounted) return;
      setState(() {
        _progress = p;
        // 二维码过期后 WebQrLogin 会自动换码，这里同步刷新本地画的码。
        _syncSession(login.session);
      });
    };

    final ok = await login.start();
    if (!mounted) return;
    setState(() {
      _syncSession(login.session);
      _initializing = !ok;
    });

    if (!ok) return;
    final user = await login.waitForLogin();
    if (!mounted || _finishing) return;
    if (user == null) return; // 失败/过期状态已由 onProgress 展示，等用户刷新

    setState(() => _finishing = true);
    final success = await handleLoginSuccess(context, loggedInUser: user);
    if (mounted && success && Navigator.of(context).canPop()) {
      Navigator.pop(context, true);
    } else if (mounted) {
      setState(() => _finishing = false);
    }
  }

  Future<void> _refresh() async {
    logger.i('用户点击刷新二维码');
    await _start();
  }

  /// 同步二维码会话；`token` 变了才重新编码，避免每帧重算。
  void _syncSession(WebQrSession? session) {
    if (session == null) {
      _qrCode = null;
      _qrCodeToken = null;
      return;
    }
    if (_qrCodeToken == session.token) return;
    _qrCodeToken = session.token;
    try {
      _qrCode = QrCode.encode(session.qrContent);
    } catch (e) {
      logger.e('二维码编码失败：$e');
      _qrCode = null;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _login?.dispose();
    _stopForegroundService();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final phase = _progress.phase;
    final showRefresh = phase == QrPhase.error || phase == QrPhase.expired;

    return Scaffold(
      appBar: AppBar(
        title: const Text('微信扫码登录'),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.pop(context),
          tooltip: '取消',
        ),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 340),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '扫描二维码登录长江雨课堂',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 20),
                _buildQrBox(theme),
                const SizedBox(height: 20),
                _buildStatus(theme, phase),
                const SizedBox(height: 16),
                if (showRefresh)
                  FilledButton.icon(
                    onPressed: _refresh,
                    icon: const Icon(Icons.refresh),
                    label: const Text('重新获取二维码'),
                  ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQrBox(ThemeData theme) {
    final QrCode? code = _qrCode;
    Widget inner;
    if (_initializing || code == null) {
      inner = const Center(child: CircularProgressIndicator());
    } else if (_progress.phase == QrPhase.success) {
      inner = const Icon(Icons.check_circle, size: 64, color: Colors.green);
    } else {
      // 本地画码：网页版下发的 qrImage 是空串，qrContent 才是要编码的文本。
      inner = AspectRatio(
        aspectRatio: 1,
        child: CustomPaint(
          painter: _QrPainter(code),
          child: const SizedBox.expand(),
        ),
      );
    }

    return Container(
      height: 260,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      padding: const EdgeInsets.all(16),
      child: inner,
    );
  }

  Widget _buildStatus(ThemeData theme, QrPhase phase) {
    final isError = phase == QrPhase.error || phase == QrPhase.expired;
    final color = isError
        ? theme.colorScheme.error
        : phase == QrPhase.success
            ? Colors.green
            : theme.colorScheme.primary;

    return Column(
      children: [
        Text(
          _progress.message,
          textAlign: TextAlign.center,
          style: TextStyle(color: color, fontWeight: FontWeight.w500),
        ),
        if (phase == QrPhase.waiting || phase == QrPhase.exchanging) ...[
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
              Text(
                '二维码剩余 ${_progress.countdown}s · 轮询 ${_progress.pollCount} 次',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// 把 [QrCode] 的模块矩阵画成方图（带 quiet zone，便于微信识别）。
class _QrPainter extends CustomPainter {
  _QrPainter(this.code);

  final QrCode code;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint background = Paint()..color = Colors.white;
    final Paint foreground = Paint()..color = Colors.black;
    canvas.drawRect(Offset.zero & size, background);

    // 四周留 2 个模块的静区，否则部分扫码器（含微信）识别率会下降。
    const int quiet = 2;
    final int total = code.size + quiet * 2;
    final double module = size.shortestSide / total;
    for (int y = 0; y < code.size; y++) {
      final List<bool> row = code.modules[y];
      for (int x = 0; x < code.size; x++) {
        if (!row[x]) continue;
        canvas.drawRect(
          Rect.fromLTWH(
            (x + quiet) * module,
            (y + quiet) * module,
            // 多画 0.5 像素，避免相邻模块之间出现白缝。
            module + 0.5,
            module + 0.5,
          ),
          foreground,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrPainter oldDelegate) =>
      oldDelegate.code != code;
}

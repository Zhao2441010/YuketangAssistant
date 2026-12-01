import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import 'api_service.dart';
import '../models/user.dart';
import '../session/cookie.dart';
import '../utils/logger.dart';

/// 扫码登录阶段。
enum QrPhase { waiting, exchanging, success, expired, error }

/// 扫码进度，供页面展示。
class QrProgress {
  final QrPhase phase;
  final int countdown;
  final String message;
  final int pollCount;

  const QrProgress({
    required this.phase,
    required this.countdown,
    required this.message,
    required this.pollCount,
  });
}

/// 二维码会话信息。
///
/// 对应 `GET /api/v3/user/login/app-web-pre-info` 返回的 `data`：
/// `{ qrContent, qrImage, token }`。网页版下发的 `qrImage` 是空串，
/// `qrContent` 是一段本站 URL（`/api/v3/user/login/app-web-qr?u=..&t=..&s=..`），
/// 需要客户端自己画成二维码——见 [QrCode]`(utils/qr_encoder.dart)`。
class WebQrSession {
  /// 要编码进二维码的文本（网页版直接把它交给前端 QR 库渲染）。
  final String qrContent;

  /// 服务端下发的一次性 token（JWT，网页版默认 300s），扫码结果挂在它上面。
  final String token;

  /// 二维码有效期（秒，按 token 的 exp 推算）。
  final int expireSeconds;

  /// 生成本地毫秒时间戳，用于倒计时。
  final int createdAt;

  const WebQrSession({
    required this.qrContent,
    required this.token,
    required this.expireSeconds,
    required this.createdAt,
  });

  int get expiresAt => createdAt + expireSeconds * 1000;
}

/// 一次长轮询的结果。
///
/// 三态要分清楚，处理方式完全不同：
/// * [code] == 0        → 扫到并确认了，[payload] 里是 `UserID`/`Auth`；
/// * [code] != 0        → 服务端给了业务码（如 50001 超时），换新码继续等；
/// * [code] == null     → 请求根本没拿到业务响应（断网/连接被掐断），
///                        同一 token 还能继续用，立刻重发即可。
class QrLoginPoll {
  final int? code;
  final String? msg;
  final Map<String, dynamic>? payload;

  /// 服务端有没有给出可解析的业务响应。
  bool get responded => code != null;

  const QrLoginPoll({this.code, this.msg, this.payload});

  bool get success => code == 0;
}

/// 长江雨课堂扫码登录（对齐网页版 `/web` 登录页的真实链路）。
///
/// 链路（2026-11-28 用 Chrome 调试模式抓包实测）：
///  1. `GET  /api/v3/user/login/app-web-pre-info`
///        → `{qrContent, qrImage:"", token}`，二维码由客户端画；
///  2. `POST /api/v3/user/login/app-web-login {token}`（长轮询，扫码确认即返回）
///        → `{UserID, Auth, Name, Nickname, Avatar}`；
///  3. `POST /pc/web_login {UserID, Auth}`（带 csrftoken）
///        → `Set-Cookie: sessionid=…`，**这一步才真正拿到登录态**；
///  4. `GET  /v/course_meta/user_info` 取 `data.user_profile` 组装 [User]。
///
/// 旧实现打的是 `/api/v3/user/login/pre-info` + `/api/v3/user/login`（微信公众号
/// 二维码那条通道），且从不调用 `/pc/web_login`，所以永远拿不到 sessionid，
/// 后续 `user_info` 只会返回 `{"op":"web_redirect"}`，表现为“扫码后登录失败”。
class WebQrLogin {
  /// 网络异常后的重试间隔。参考工小湖的做法：单次挂起失败只当“本轮没等到结果”，
  /// 立刻用同一个 token 重发即可，不做长时间的退避等待。
  static const Duration _networkRetryDelay = Duration(milliseconds: 300);

  /// token 有效期内允许的重试次数上限。真正的边界是 token 过期
  /// （每轮循环开头都会检查 expiresAt，过期立刻换码）。
  static const int _maxNetworkRetry = 200;

  static const int _maxQrRefresh = 8;

  /// 服务端长轮询时长 30s，客户端留 1s 余量。
  static const int _pollTimeoutSeconds = 31;

  /// 服务端“本轮未等到扫码”的业务码（其它非 0 码一律换码）。
  static const int codePollTimeout = 50001;

  /// 网页版登录页所在地址，登录接口要求带上它做 Referer。
  static const String _referer = 'https://changjiang.yuketang.cn/web?next=/v2/web/index&type=3';

  static const String _browserUa =
      'Mozilla/5.0 (Linux; Android 13; Pixel 9 Pro) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  /// 网页版通道的请求头：`x-client`/`Xt-Agent` 必须是 web/h5，
  /// 用 APP 的头打这几个接口会被判成非法来源。
  static const Map<String, String> _webHeaders = <String, String>{
    'x-client': 'web, h5',
    'Xt-Agent': 'h5',
    'xtbz': 'ykt',
    'accept': 'application/json, text/plain, */*',
    'user-agent': _browserUa,
    'referer': _referer,
  };

  WebQrSession? _session;
  WebQrSession? get session => _session;

  final Completer<User?> _loggedIn = Completer<User?>();

  Timer? _tickTimer;
  bool _disposed = false;
  bool _polling = false;
  int _pollCount = 0;
  int _refreshCount = 0;
  int _networkFailures = 0;

  /// 当前挂起的长轮询请求；`kick()` 用它主动打断，立刻重发。
  CancelToken? _pollCancel;

  QrPhase _phase = QrPhase.waiting;
  String _message = '正在获取二维码…';

  /// 进度回调（每秒倒计时与每次轮询都会触发）。
  void Function(QrProgress progress)? onProgress;

  // ————————————————— 与后端打交道的动作 —————————————————

  /// 拉一张新二维码，返回 `app-web-pre-info` 的 `data`（`qrContent/qrImage/token`）。
  static Future<Map<String, dynamic>?> getQRCodeData() async {
    // 登录前没有账号，Cookie 一律走临时 CookieJar（userId 传空串）。
    final Response<dynamic>? resp = await ApiService.sendRequest(
      '/api/v3/user/login/app-web-pre-info',
      headers: _webHeaders,
      userId: '',
    );
    final dynamic body = resp?.data;
    if (body is! Map) {
      logger.e('获取扫码二维码失败：${resp?.statusCode ?? '无响应'}');
      return null;
    }
    final int code = int.tryParse('${body['code']}') ?? -1;
    if (code != 0) {
      logger.e('获取扫码二维码失败：code=$code msg=${body['msg']}');
      return null;
    }
    final dynamic data = body['data'];
    if (data is! Map) {
      logger.e('获取扫码二维码失败：data 不是对象');
      return null;
    }
    return Map<String, dynamic>.from(data);
  }

  /// 一次 30s 长轮询（`POST /api/v3/user/login/app-web-login {token}`）。
  ///
  /// 把“业务码”和“没有响应”分开返回，避免把网络中断当成扫码超时去做换码。
  static Future<QrLoginPoll> loginQRCode(
    String token, {
    CancelToken? cancelToken,
  }) async {
    final Response<dynamic>? resp = await ApiService.sendRequest(
      '/api/v3/user/login/app-web-login',
      method: 'POST',
      body: <String, dynamic>{'token': token},
      headers: _webHeaders,
      receiveTimeoutSeconds: _pollTimeoutSeconds,
      userId: '',
      cancelToken: cancelToken,
    );
    final dynamic body = resp?.data;
    if (body is! Map) return const QrLoginPoll(); // 没拿到业务响应
    final int code = int.tryParse('${body['code']}') ?? -1;
    final String? msg = body['msg']?.toString();
    if (code != 0) return QrLoginPoll(code: code, msg: msg);
    final dynamic data = body['data'];
    return QrLoginPoll(
      code: 0,
      msg: msg,
      payload: data is Map ? Map<String, dynamic>.from(data) : null,
    );
  }

  /// 用 `UserID` + `Auth` 换正式会话（`POST /pc/web_login`）。
  ///
  /// 这一步成功时服务端才会 `Set-Cookie: sessionid=…`，由 [CookieInterceptor]
  /// 自动写进临时 CookieJar；之后 [AccountManager.addAccount] 再把它迁移到
  /// 该用户自己的 CookieJar 里落盘。
  static Future<bool> exchangeSession({
    required String userID,
    required String auth,
  }) async {
    await _ensureCsrfToken();
    // 网页版是以 form-urlencoded 发这段 JSON 的，这里两种都试一遍。
    for (final MapEntry<String, String> plan in <MapEntry<String, String>>[
      const MapEntry<String, String>('application/json;charset=UTF-8', 'json'),
      const MapEntry<String, String>(
          'application/x-www-form-urlencoded', 'form'),
    ]) {
      final Response<dynamic>? resp = await ApiService.sendRequest(
        '/pc/web_login',
        method: 'POST',
        body: plan.value == 'json'
            ? <String, dynamic>{'UserID': userID, 'Auth': auth}
            : 'UserID=$userID&Auth=$auth',
        headers: <String, String>{
          ..._webHeaders,
          'content-type': plan.key,
        },
        userId: '',
      );
      final dynamic body = resp?.data;
      if (body is Map) {
        final bool ok = body['success'] == true;
        if (ok) {
          logger.i('会话已建立（/pc/web_login success）user_id=${body['user_id']}');
          return true;
        }
        logger.w('换取会话失败（${plan.key.split(';').first}）：$body');
      } else {
        logger.w('换取会话无响应（${plan.key.split(';').first}）：${resp?.statusCode}');
      }
    }
    return false;
  }

  /// 登录页加载时会先打一次 `user_info` 拿 `csrftoken`；这里照做，
  /// 保证 `/pc/web_login` 能带上 `X-CSRFToken`。
  static Future<void> _ensureCsrfToken() async {
    await ApiService.sendRequest(
      '/v/course_meta/user_info',
      headers: _webHeaders,
      userId: '',
      allowRedirects: false,
    );
  }

  /// 拉当前登录态的用户资料（需要在 sessionid 已就绪之后调用）。
  static Future<User?> fetchUserProfile({int attempts = 3}) async {
    for (int attempt = 0; attempt < attempts; attempt++) {
      final Response<dynamic>? resp = await ApiService.sendRequest(
        '/v/course_meta/user_info',
        headers: _webHeaders,
        userId: '',
        allowRedirects: false,
      );
      final dynamic body = resp?.data;
      final Map<dynamic, dynamic> inner = body is Map && body['data'] is Map
          ? body['data'] as Map<dynamic, dynamic>
          : (body is Map ? body : <dynamic, dynamic>{});
      final dynamic profile =
          inner['user_profile'] ?? (body is Map ? body['user_profile'] : null);
      if (profile is Map && profile['user_id'] != null) {
        return User(
          uid: profile['user_id'].toString(),
          name: profile['name'] ?? '未知用户',
          avatar: profile['avatar']?.isNotEmpty == true
              ? profile['avatar'] as String
              : (profile['avatar_96'] ?? '').toString(),
          phone: profile['phone_number'] ?? '未知手机号',
          school: profile['school'] ?? '未知学校',
          platform: 'rainClassroom',
        );
      }
      if (attempt < attempts - 1) {
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    }
    logger.e('扫码登录后拉取 user_info 失败');
    return null;
  }

  // ————————————————————— 实例侧：状态机 ——————————————————————

  int get _countdown {
    final WebQrSession? s = _session;
    if (s == null) return 0;
    final int left =
        (s.expiresAt - DateTime.now().millisecondsSinceEpoch) ~/ 1000;
    return left > 0 ? left : 0;
  }

  /// 启动登录：取一张二维码后立即开始长轮询，返回是否拿到二维码。
  Future<bool> start() async {
    _startTick();
    // 清掉临时 Cookie：新一次扫码登录的会话只能来自本轮，不能继承上一个账号
    await CookieManager.clearTempCookies();
    final bool ok = await _fetchQr();
    if (!ok || _disposed) return false;
    unawaited(_pollLoop());
    return true;
  }

  /// 拉取二维码（`app-web-pre-info`）。
  Future<bool> _fetchQr({bool refreshing = false}) async {
    if (refreshing) {
      _phase = QrPhase.waiting;
      _message = '正在刷新二维码…';
      _emit();
    }

    final Map<String, dynamic>? qr = await getQRCodeData();
    if (_disposed) return false;
    if (qr == null) {
      _fail('无法获取二维码，请检查网络后重试');
      return false;
    }

    final String token = (qr['token'] ?? '').toString();
    final String content = (qr['qrContent'] ?? '').toString();
    if (token.isEmpty || content.isEmpty) {
      logger.e('二维码数据缺失：keys=${qr.keys}');
      _fail('二维码数据异常，请重试');
      return false;
    }

    final int expire = _tokenExpireSeconds(token);
    _session = WebQrSession(
      qrContent: content,
      token: token,
      expireSeconds: expire,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    _phase = QrPhase.waiting;
    _message = refreshing ? '二维码已刷新，请重新扫码' : '等待扫码确认';
    logger.i('扫码二维码已就绪 expire=${expire}s');
    _emit();
    return true;
  }

  /// 30s 长轮询：服务端有扫码结果才返回；超时/未扫到就换码继续等。
  ///
  /// 一次只挂一个请求。连接被系统/NAT/代理掐断时，服务端的扫码状态仍挂在
  /// token 上，所以只要 token 没过期就立刻用同一个 token 重发。
  Future<void> _pollLoop() async {
    if (_polling) return;
    _polling = true;
    try {
      while (!_disposed && !_loggedIn.isCompleted) {
        final WebQrSession? s = _session;
        if (s == null) return;

        // token 已经过期，再挂 30s 也拿不到结果，直接换新码。
        if (DateTime.now().millisecondsSinceEpoch >= s.expiresAt) {
          logger.i('扫码 token 已过期，换一张二维码继续等待');
          if (!await _refreshForPoll()) return;
          continue;
        }

        _pollCount++;
        _phase = QrPhase.waiting;
        _message = '等待扫码确认';
        _emit();

        final CancelToken cancel = CancelToken();
        _pollCancel = cancel;
        final QrLoginPoll poll =
            await loginQRCode(s.token, cancelToken: cancel);
        final bool cancelled = cancel.isCancelled;
        if (identical(_pollCancel, cancel)) _pollCancel = null;
        if (_disposed || _loggedIn.isCompleted) return;

        if (poll.success) {
          _networkFailures = 0;
          final String userID = '${poll.payload?['UserID'] ?? ''}';
          final String auth = '${poll.payload?['Auth'] ?? ''}';
          if (userID.isEmpty || auth.isEmpty) {
            logger.e('扫码结果缺少 UserID/Auth：${poll.payload}');
            _fail('扫码结果异常，请重试');
            return;
          }
          final User? user = await _finishLogin(userID, auth, poll.payload);
          if (_disposed || _loggedIn.isCompleted) return;
          if (user == null) return; // _finishLogin 里已按具体原因置失败态
          _phase = QrPhase.success;
          _message = '登录成功';
          _emit();
          _safeComplete(user);
          return;
        }

        if (poll.responded) {
          _networkFailures = 0;
          if (poll.code == codePollTimeout) {
            logger.i('扫码长轮询超时（50001），换一张二维码继续等待');
          } else {
            logger.w('扫码长轮询返回 code=${poll.code} msg=${poll.msg}，换一张二维码继续等待');
          }
          if (!await _refreshForPoll()) return;
          continue;
        }

        // 被本地打断（App 回到前台）：立刻用同一 token 重发，不计失败。
        if (cancelled) {
          logger.i('扫码长轮询被本地打断，立即重发');
          continue;
        }

        // 无响应（连接被掐断/请求超时）：token 仍有效，短暂停顿后按同一 token 重试。
        if (!await _waitNetworkRetry()) return;
      }
    } finally {
      _polling = false;
      _pollCancel = null;
    }
  }

  /// App 回到前台时调用：打断当前挂起的长轮询，让它立刻用同一 token 重发。
  void kick([String reason = '']) {
    if (_disposed || _loggedIn.isCompleted) return;
    final CancelToken? running = _pollCancel;
    if (running != null && !running.isCancelled) {
      logger.i('主动重发扫码长轮询${reason.isEmpty ? '' : '（$reason）'}');
      _networkFailures = 0;
      running.cancel('repoll');
      return;
    }
    // 当前处于退避/换码阶段，把失败计数清掉，下一轮立刻继续。
    _networkFailures = 0;
  }

  /// 换一张新码继续等；超过上限则判失败（页面会显示“重新获取二维码”）。
  Future<bool> _refreshForPoll() async {
    _refreshCount++;
    if (_refreshCount > _maxQrRefresh) {
      _fail('二维码已多次过期，请点击“重新获取二维码”');
      return false;
    }
    final bool ok = await _fetchQr(refreshing: true);
    return ok && !_disposed && !_loggedIn.isCompleted;
  }

  /// 网络异常退避；连续失败超过上限才判失败。
  Future<bool> _waitNetworkRetry() async {
    _networkFailures++;
    if (_networkFailures > _maxNetworkRetry) {
      _fail('网络异常，请检查网络后重试');
      return false;
    }
    final int remainMs =
        (_session?.expiresAt ?? 0) - DateTime.now().millisecondsSinceEpoch;
    final int remain = remainMs > 0 ? remainMs ~/ 1000 : 0;
    logger.w('扫码长轮询无响应，第 $_networkFailures 次重试（token 剩余 ${remain}s）');
    _message = '网络不稳定，重试中…';
    _emit();
    await Future<void>.delayed(_networkRetryDelay);
    return !_disposed && !_loggedIn.isCompleted;
  }

  /// 扫码确认后：换 sessionid → 取用户资料。
  Future<User?> _finishLogin(
    String userID,
    String auth,
    Map<String, dynamic>? payload,
  ) async {
    _phase = QrPhase.exchanging;
    _message = '正在换取登录态…';
    _emit();

    final bool exchanged = await exchangeSession(userID: userID, auth: auth);
    if (_disposed) return null;
    if (!exchanged) {
      _fail('换取登录态失败，请重试');
      return null;
    }

    _message = '正在获取用户信息…';
    _emit();

    final User? user = await fetchUserProfile();
    if (_disposed) return null;
    if (user != null) {
      logger.i('扫码登录成功 uid=${user.uid}');
      return user;
    }

    // user_info 偶发失败时，用扫码响应里的昵称/头像兜底，至少让账号能落盘。
    final String name = '${payload?['Name'] ?? payload?['Nickname'] ?? ''}';
    if (name.isEmpty) {
      _fail('登录成功但获取用户信息失败，请重试');
      return null;
    }
    logger.w('user_info 失败，改用扫码响应兜底 uid=$userID');
    return User(
      uid: userID,
      name: name,
      avatar: '${payload?['Avatar'] ?? ''}',
      phone: '未知手机号',
      school: '未知学校',
      platform: 'rainClassroom',
    );
  }

  /// 从 JWT token 的 exp/iat 推算真实剩余有效期（网页版 300s）。
  static int _tokenExpireSeconds(String token) {
    try {
      final List<String> parts = token.split('.');
      if (parts.length >= 2) {
        final String payload =
            utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
        final Map<String, dynamic> json =
            jsonDecode(payload) as Map<String, dynamic>;
        final int exp = int.tryParse('${json['exp']}') ?? 0;
        final int iat = int.tryParse('${json['iat']}') ?? 0;
        final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        if (exp > now) return exp - now;
        if (exp > 0 && iat > 0 && exp > iat) return exp - iat;
      }
    } catch (e) {
      logger.d('解析二维码 token 有效期失败，按 300s 处理: $e');
    }
    return 300;
  }

  void _startTick() {
    _tickTimer?.cancel();
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_phase == QrPhase.waiting || _phase == QrPhase.exchanging) _emit();
    });
  }

  void _fail(String message) {
    if (_loggedIn.isCompleted) return;
    _phase = QrPhase.error;
    _message = message;
    _emit();
    _safeComplete(null);
  }

  void _emit() {
    if (_disposed) return;
    onProgress?.call(QrProgress(
      phase: _phase,
      countdown: _countdown,
      message: _message,
      pollCount: _pollCount,
    ));
  }

  Future<User?> waitForLogin() => _loggedIn.future;

  void _safeComplete(User? user) {
    if (!_loggedIn.isCompleted) _loggedIn.complete(user);
  }

  void dispose() {
    _disposed = true;
    _tickTimer?.cancel();
    // 别把一条 31s 的挂起请求留在后台。
    final CancelToken? running = _pollCancel;
    if (running != null && !running.isCancelled) running.cancel('dispose');
    _pollCancel = null;
    _safeComplete(null);
  }
}

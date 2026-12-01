import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart' hide NotificationVisibility;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:disable_battery_optimization/disable_battery_optimization.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io' show WebSocket;

import '../../api/course.dart';
import '../../api/api_service.dart';
import '../../models/presentation.dart';
import '../../session/account.dart';
import '../../push/notification.dart';
import '../../utils/logger.dart';
import '../../utils/problem_drafts.dart';
import '../../utils/storage.dart';
import '../../utils/time.dart';
import '../widget/problem_answer_card.dart';
import '../widget/quiz_section.dart';
import '../widget/slide_thumbnail_strip.dart';

part 'connect.dart';
part 'timeline.dart';
part 'ppt_view.dart';

class PresentationPage extends StatefulWidget {
  final String lessonId;
  final String title;

  const PresentationPage({
    super.key,
    required this.lessonId,
    required this.title,
  });

  @override
  State<PresentationPage> createState() => _PresentationPageState();
}

abstract class _PresentationPageStateBase extends State<PresentationPage> {
  WebSocket? _ws;
  final ScrollController _scrollController = ScrollController();
  final PageController _pageController = PageController();

  int _currentSlideIndex = 0; // 当前浏览的页码
  int _currentLessonSlideIndex = 0; // 课堂播放的页码
  int _totalCount = 0;
  List<Map<String, dynamic>> _slides = [];
  String? _currentPresentationId;
  String? _currentPresentationTitle;
  final List<String> _unlockedProblemIds = [];

  /// 已拉取过的课件（presentationId → Presentation）：答题区据此跨课件取题。
  final Map<String, Presentation> _deckCache = {};

  /// 题目 ID → 正文（来自任何已加载/补拉的课件）。
  final Map<String, Problem> _problemCache = {};

  /// 题目 ID → 所在课件 / 所在页（0 起），来自 WS timeline 的 problem 事件。
  final Map<String, String> _problemPresIds = {};
  final Map<String, int> _problemSlideIndexes = {};

  /// 本节课堂出现过的课件顺序与标题（来自 WS timeline 的 slide 事件），
  /// 测验区按这份顺序把「整节课所有课件的题目」汇总展示。
  final List<String> _deckOrder = [];
  final Map<String, String> _deckTitles = {};

  /// 正在补拉的课件，避免并发重复请求。
  final Set<String> _loadingPresIds = {};

  /// 最近一次 unlockproblem 的题目，倒计时只对它生效。
  String? _liveProblemId;

  /// 老师正在放映的课件 ID（与「用户正在看哪份课件」区分开）。
  String? _livePresId;

  /// 用户切到了别的课件、而老师又换了课件时，用这条提示条告知（不自动跟随）。
  String? _deckNoticePresId;

  bool _isLoading = false;
  bool _isInitialized = false;
  final List<TimelineEvent> _timeline = [];

  Problem? _currentProblem;

  /// 答题区当前展示的题目 ID（老师发新题时自动切过去）。
  String? _activeProblemId;

  // 倒计时相关
  int? _countdownSeconds;
  Timer? _countdownTimer;

  // 全屏状态
  bool _isFullScreen = false;

  // 控件可见性
  bool _isControlsVisible = true;

  // 下载进度
  bool _isDownloading = false;
  int _downloadedCount = 0;
  int _downloadTotal = 0;

  /// 把本节课堂里出现过的**所有**课件的题目汇总成测验区条目。
  ///
  /// 数据源是 [_deckCache]（每份课件拉到后由 [_rememberPresentation] 登记），
  /// 顺序取 [_deckOrder]（WS timeline 的 slide 事件），与当前正在看哪份课件无关。
  List<QuizEntry> get _quizEntries {
    final items = <QuizEntry>[];
    final seen = <String>{};
    for (final presId in _deckOrder) {
      final deck = _deckCache[presId];
      if (deck == null) continue;
      final title = _deckTitles[presId] ?? deck.title;
      for (int i = 0; i < deck.slides.length; i++) {
        final problem = deck.slides[i].problem;
        if (problem == null) continue;
        final key = '${problem.problemId}#$i';
        if (!seen.add(key)) continue;
        items.add(QuizEntry(
          page: i + 1,
          presTitle: title.isEmpty ? '课件' : title,
          problemRaw: jsonEncode(problem.raw),
          slideIndex: i,
          problemId: problem.problemId.isEmpty ? null : problem.problemId,
          presId: presId,
        ));
      }
    }
    return items;
  }

  /// 老师已发送的题目（按发送顺序）。
  ///
  /// 题目与「当前正在看哪份课件」解耦：老师换课件后，先前发的题仍留在答题区，
  /// 正文从 [_problemCache] 取（没缓存过的课件由 [_ensureSentProblemsLoaded] 补拉）。
  List<Problem> get _sentProblems {
    final result = <Problem>[];
    for (final id in _unlockedProblemIds) {
      final problem = _problemCache[id];
      if (problem != null) result.add(problem);
    }
    return result;
  }

  /// 已成功提交的题目 ID。
  Set<String> get _submittedProblemIds {
    final ids = <String>{};
    for (final problem in _sentProblems) {
      if (ProblemDraftStore.of(widget.lessonId, problem.problemId).submitted) {
        ids.add(problem.problemId);
      }
    }
    return ids;
  }

  /// 答题区展示的题目：优先用户选中的，否则最近一道未作答，再否则最后一道。
  Problem? get _answerProblem {
    final sent = _sentProblems;
    if (sent.isEmpty) return null;
    if (_activeProblemId != null) {
      for (final problem in sent) {
        if (problem.problemId == _activeProblemId) return problem;
      }
    }
    final submitted = _submittedProblemIds;
    for (final problem in sent.reversed) {
      if (!submitted.contains(problem.problemId)) return problem;
    }
    return sent.last;
  }

  /// 记录题目原始 JSON，便于用户复测后回传日志比对字段结构。
  void _logProblemPayload(String presentationId, Presentation presentation) {
    for (int i = 0; i < presentation.slides.length; i++) {
      final problem = presentation.slides[i].problem;
      if (problem == null) continue;
      try {
        logger.i('题目原始数据[实时] pres=$presentationId slide=${i + 1} '
            'keys=${problem.raw.keys.join(",")} json=${jsonEncode(problem.raw)}');
      } catch (e) {
        logger.w('题目原始数据[实时] 记录失败：$e');
      }
    }
  }

  /// 当前展示的是不是老师正在放映的那份课件。
  bool get _isViewingLiveDeck =>
      _livePresId == null || _currentPresentationId == _livePresId;

  void _toSlide(int slideIndex, {bool animate = true, bool followLesson = false}) {
    final targetIndex = slideIndex - 1;
    if (targetIndex < 0) return;

    setState(() {
      if (followLesson) _currentLessonSlideIndex = targetIndex;
      _currentSlideIndex = targetIndex;
      if (targetIndex < _slides.length) {
        _currentProblem = _slides[targetIndex]['problem'];
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageController.hasClients) return;

      if (animate) {
        _pageController.animateToPage(
          targetIndex,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeInOut
        );
      } else {
        _pageController.jumpToPage(targetIndex);
      }
    });
  }

  /// 老师翻页：如果用户正在看别的课件，只更新「老师讲到第几页」，不动画面。
  void _onLiveSlide(int slideIndex) {
    final targetIndex = slideIndex - 1;
    if (targetIndex < 0) return;
    if (!_isViewingLiveDeck) {
      setState(() => _currentLessonSlideIndex = targetIndex);
      return;
    }
    _toSlide(slideIndex, followLesson: true);
  }

  /// 切到另一份课件（课件数据在 [_deckCache] 里，只有没缓存过才发请求）。
  Future<void> _switchDeck(String presId) async {
    if (presId == _currentPresentationId) {
      if (_deckNoticePresId != null) setState(() => _deckNoticePresId = null);
      return;
    }
    setState(() => _deckNoticePresId = null);
    await _loadPresentation(presId);
    if (!mounted) return;
    // 切回放映中的课件就对齐老师讲到的那页；切到别的课件则保留当前页码（越界会被忽略）。
    final int target = presId == _livePresId
        ? _currentLessonSlideIndex
        : (_currentSlideIndex < _slides.length ? _currentSlideIndex : 0);
    if (target >= 0 && target < _slides.length) {
      _toSlide(target + 1, animate: false);
    }
  }

  Future<void> _loadPresentation(String presentationId) async {
    if (_isLoading || presentationId == _currentPresentationId) return;

    // 已经补拉过的课件（多课件/跨课件题目）直接用缓存，避免来回切课件重复请求。
    final cached = _deckCache[presentationId];
    if (cached != null) {
      setState(() => _applyPresentation(presentationId, cached));
      return;
    }

    setState(() {
      _isLoading = true;
    });

    try {
      final pptData = await RCCourseApi().getPresentation(presentationId);
      if (pptData != null) {
        final presentation = Presentation.fromJson(pptData);
        _logProblemPayload(presentationId, presentation);
        _rememberPresentation(presentationId, presentation);
        setState(() {
          _applyPresentation(presentationId, presentation);
          _isLoading = false;
        });
      }
    } catch (e) {
      logger.e('加载 PPT 失败：$e');
      setState(() {
        _isLoading = false;
      });
    }
  }

  /// 把一份课件套到当前页面上（不请求网络）。
  void _applyPresentation(String presentationId, Presentation presentation) {
    _slides = presentation.slides
        .map((slide) => {
              'index': slide.index,
              'cover': slide.cover,
              'coverAlt': slide.coverAlt,
              'thumbnail': slide.thumbnail,
              'problem': slide.problem,
            })
        .toList();
    _totalCount = presentation.slides.length;
    _currentPresentationId = presentationId;
    _currentPresentationTitle = presentation.title;
    if (_slides.isNotEmpty &&
        _currentSlideIndex >= 0 &&
        _currentSlideIndex < _slides.length) {
      _currentProblem = presentation.slides[_currentSlideIndex].problem;
    }
  }

  /// 把一份课件里的题目记进索引，后续跨课件作答时不必再拉。
  void _rememberPresentation(String presentationId, Presentation presentation) {
    _deckCache[presentationId] = presentation;
    if (!_deckOrder.contains(presentationId)) _deckOrder.add(presentationId);
    if (presentation.title.isNotEmpty) {
      _deckTitles.putIfAbsent(presentationId, () => presentation.title);
    }
    for (int i = 0; i < presentation.slides.length; i++) {
      final problem = presentation.slides[i].problem;
      if (problem == null || problem.problemId.isEmpty) continue;
      _problemCache[problem.problemId] = problem;
      _problemPresIds[problem.problemId] = presentationId;
      _problemSlideIndexes[problem.problemId] = i;
    }
  }

  /// 登记一节课堂里出现过的课件（timeline 的 slide / 放映事件里带 pres 与标题）。
  void _registerDeck(dynamic pres, String? title) {
    final presId = pres?.toString();
    if (presId == null || presId.isEmpty) return;
    if (!_deckOrder.contains(presId)) _deckOrder.add(presId);
    if (title != null && title.isNotEmpty) {
      _deckTitles.putIfAbsent(presId, () => title);
    }
  }

  /// 测验区要列出「整节课所有课件的题目」：按 timeline 里出现的课件顺序，
  /// 把还没拉过的课件补拉一遍（已在缓存里的跳过），拉完刷新测验区。
  Future<void> _ensureAllDecksLoaded() async {
    for (final presId in List<String>.of(_deckOrder)) {
      if (_deckCache.containsKey(presId) || !_loadingPresIds.add(presId)) {
        continue;
      }
      try {
        final data = await RCCourseApi().getPresentation(presId);
        if (data == null) {
          logger.w('补拉课件失败（空响应）pres=$presId');
          continue;
        }
        final presentation = Presentation.fromJson(data);
        _logProblemPayload(presId, presentation);
        _rememberPresentation(presId, presentation);
        logger.i('补拉课件完成 pres=$presId slides=${presentation.slides.length}');
      } catch (e) {
        logger.w('补拉课件失败 pres=$presId：$e');
      } finally {
        _loadingPresIds.remove(presId);
      }
      if (mounted) setState(() {});
    }
  }

  /// 已发送题目的正文可能属于另一份课件（老师换课件后仍要能作答）：
  /// 按 pres 补拉一次并缓存，失败只记日志，不阻塞课堂。
  Future<void> _ensureSentProblemsLoaded() async {
    final pending = <String>{};
    for (final id in _unlockedProblemIds) {
      if (_problemCache.containsKey(id)) continue;
      final presId = _problemPresIds[id];
      if (presId == null || _deckCache.containsKey(presId)) continue;
      pending.add(presId);
    }
    if (pending.isEmpty) {
      if (mounted) setState(() {});
      return;
    }
    for (final presId in pending) {
      if (!_loadingPresIds.add(presId)) continue;
      try {
        final data = await RCCourseApi().getPresentation(presId);
        if (data == null) {
          logger.w('补拉已发送题目所在课件失败（空响应）pres=$presId');
          continue;
        }
        final presentation = Presentation.fromJson(data);
        _logProblemPayload(presId, presentation);
        _rememberPresentation(presId, presentation);
        logger.i('补拉已发送题目所在课件 pres=$presId slides=${presentation.slides.length}');
      } catch (e) {
        logger.w('补拉已发送题目所在课件失败 pres=$presId：$e');
      } finally {
        _loadingPresIds.remove(presId);
      }
    }
    if (mounted) setState(() {});
  }

  void _startCountdown(int seconds) {
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }

      setState(() {
        if (_countdownSeconds != null && _countdownSeconds! > 0) {
          _countdownSeconds = _countdownSeconds! - 1;
        } else {
          timer.cancel();
        }
      });
    });
  }

  void _addTimelineEvents(List timeline) {
    for (var event in timeline) {
      final type = event['type'];
      final code = event['code'];
      final title = event['title'];
      final dt = event['dt'];
      final si = event['si'];
      final total = event['total'];
      final limit = event['limit'];
      final prob = event['prob'];
      final pres = event['pres'];

      if (type != null) {
        String eventType = type;
        String eventTitle = title ?? '';

        if (type == 'event' && code != null) {
          if (code == 'RANDOM_PICK') {
            eventType = 'randompick';
            eventTitle = title ?? '随机点名';
          }
        }

        if (eventType == 'slide') {
          // 幻灯片事件不进时间线，但要用来登记「本节课堂出现过哪些课件」，
          // 测验区据此汇总整节课的题目（见 _quizEntries）。
          _registerDeck(pres, title?.toString());
          continue;
        }
        if (pres != null) {
          _registerDeck(pres, eventTitle);
        }

        setState(() {
          _timeline.add(TimelineEvent(
            type: eventType,
            code: code,
            title: eventTitle,
            slideIndex: si,
            total: total,
            limit: limit,
            timestamp: DateTime.fromMillisecondsSinceEpoch(dt),
            problemId: prob?.toString(),
            presentationId: pres,
            problemDt: dt
          ));

          if (eventType == 'problem' && prob != null) {
            final problemId = prob.toString();
            if (!_unlockedProblemIds.contains(problemId)) {
              _unlockedProblemIds.add(problemId);
            }
            // 记下题目属于哪份课件的哪一页，供后续补拉正文 / 跳页。
            if (pres != null) _problemPresIds[problemId] = pres.toString();
            if (si is int) _problemSlideIndexes[problemId] = si;
          }
        });
      }
    }

    _scrollTimelineToBottom();
  }

  /// 时间线滚动到底部
  void _scrollTimelineToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

}

class _PresentationPageState extends _PresentationPageStateBase
    with _ConnectMixin, _TimelineMixin, _PptViewMixin {
  @override
  void initState() {
    super.initState();
    _initialize();
    _startForegroundService();
  }

  @override
  void dispose() {
    // 发送离开课堂消息
    if (_ws != null) {
      final leaveData = {
        "op": "leavelesson",
        "lessonid": widget.lessonId
      };
      _ws?.add(jsonEncode(leaveData));
    }

    _countdownTimer?.cancel();
    ProblemDraftStore.flush();
    _ws?.close();
    _pageController.dispose();
    _scrollController.dispose();
    _stopForegroundService();

    // 恢复方向与系统栏
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

    super.dispose();
  }

  Future<void> _initialize() async {
    await _checkToken();
    _connectWebSocket();
  }

  Future<void> _checkToken() async {
    final lessonToken = RCCourseApi().lessonToken;
    if (lessonToken == null) {
      final allAccounts = AccountManager.allAccounts;

      final results = await ApiService.sendForEachUser(
        allAccounts,
        (user) async {
          final api = RCCourseApi(user);
          return await api.checkIn(widget.lessonId);
        },
      );

      for (int i = 0; i < results.length; i++) {
        final result = results[i];
        final user = allAccounts[i];

        if (result != 0) {
          if (result == 50070){
            // 该课堂已开启动态二维码签到，请扫码签到进班
            if (mounted) {
              showDialog(
                context: context,
                builder: (BuildContext context) {
                  return AlertDialog(
                    content: const Text('请先扫描动态二维码'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('确定')
                      ),
                    ]
                  );
                },
              );
            }
            return;
          } else {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('Uid${user.uid}签到错误：$result'))
              );
            }
          }
        }
      }
    }
  }

  /// 老师切到别的课件时的提示条（用户正在看另一份课件，不自动跟随）。
  Widget _buildDeckNotice(ThemeData theme) {
    final presId = _deckNoticePresId;
    if (presId == null) return const SizedBox.shrink();
    final title = _deckTitles[presId] ?? '新课件';
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      child: Material(
        color: theme.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _switchDeck(presId),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(Icons.slideshow,
                    size: 16, color: theme.colorScheme.onPrimaryContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '老师已切到《$title》· 点此返回',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.onPrimaryContainer,
                    ),
                  ),
                ),
                Icon(Icons.chevron_right,
                    size: 16, color: theme.colorScheme.onPrimaryContainer),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 多课件切换（仅当本节课堂出现过两份以上课件时显示）。
  Widget _buildDeckChips(ThemeData theme) {
    if (_deckOrder.length < 2) return const SizedBox.shrink();
    final current = _currentPresentationId;
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        itemCount: _deckOrder.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final presId = _deckOrder[i];
          final title = _deckTitles[presId] ?? '课件 ${i + 1}';
          final isLive = presId == _livePresId;
          return ChoiceChip(
            selected: presId == current,
            visualDensity: VisualDensity.compact,
            label: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: Text(
                isLive ? '$title（放映中）' : title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12),
              ),
            ),
            onSelected: (_) => _switchDeck(presId),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_isFullScreen,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _isFullScreen) {
          _toggleFullScreen();
        }
      },
      child: Scaffold(
        appBar: _isFullScreen ? null : AppBar(
        title: Text(widget.title),
      ),
      body: _isLoading
          ? const Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text(
                    '加载 PPT 中...',
                    style: TextStyle(color: Colors.grey),
                  ),
                ],
              ),
            )
          : !_isInitialized
              ? const Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 16),
                      Text(
                        '等待课堂数据...',
                        style: TextStyle(color: Colors.grey),
                      ),
                    ],
                  ),
                )
              : _isFullScreen
                  ? ColoredBox(
                      color: Colors.black,
                      child: _buildFullScreenPPT(),
                    )
                  : Column(
                  children: [
                    // 教师题目·测验区：题目与课件解耦，默认折叠。
                    // entries 汇总「整节课所有课件」的题目，点某题会先切到它所在的课件。
                    QuizSection(
                      entries: _quizEntries,
                      onJump: (entry) async {
                        final problemId = entry.problemId;
                        if (problemId != null &&
                            _unlockedProblemIds.contains(problemId)) {
                          setState(() => _activeProblemId = problemId);
                        }
                        final presId = entry.presId;
                        if (presId != null && presId != _currentPresentationId) {
                          await _loadPresentation(presId);
                        }
                        _toSlide(entry.slideIndex + 1);
                      },
                    ),
                    // 课堂答题：已发送题目的作答区，从课件里解耦出来
                    ProblemAnswerCard(
                      lessonId: widget.lessonId,
                      problems: _sentProblems,
                      activeProblemId: _answerProblem?.problemId,
                      submittedIds: _submittedProblemIds,
                      countdownSeconds:
                          _answerProblem?.problemId == _liveProblemId
                              ? _countdownSeconds
                              : null,
                      onSelectProblem: (problemId) =>
                          setState(() => _activeProblemId = problemId),
                      onSubmit: _submitProblem,
                    ),
                    // 老师切课件、而用户正在看别的课件时的提示条（不自动跟随）
                    _buildDeckNotice(Theme.of(context)),
                    // 多课件切换（本节课堂出现过两份以上才显示）
                    _buildDeckChips(Theme.of(context)),
                    _buildSlideViewer(),
                    // PPT 下方的缩略图预览条（与历史课件页共用 SlideThumbnailStrip）
                    _buildSlideThumbnailStrip(),
                    Expanded(
                      child: SingleChildScrollView(
                        child: _buildTimelineList(),
                      ),
                    ),
                  ],
                ),
      ),
    );
  }
}

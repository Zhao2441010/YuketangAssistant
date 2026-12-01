import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:share_plus/share_plus.dart';

import 'dart:async';

import '../../api/content.dart';
import '../../models/course.dart';
import '../../models/courseware.dart';
import '../../session/account.dart';
import '../../utils/courseware_packager.dart';
import '../../utils/logger.dart';
import '../widget/quiz_section.dart';
import '../widget/courseware_viewer.dart';

/// 课程中心：全部课程 → 历史课时 → 课件 PPT + 顶部测验区
class CourseCenterPage extends StatefulWidget {
  const CourseCenterPage({super.key});
  @override
  State<CourseCenterPage> createState() => _CourseCenterPageState();
}

class _CourseCenterPageState extends State<CourseCenterPage> {
  String _view = 'courses';
  List<dynamic> _courses = [];
  List<CoursewareActivity> _activities = [];
  List<CoursewarePresentation> _presentations = [];
  Course? _selectedCourse;
  CoursewareActivity? _selectedLesson;
  bool _loading = false;
  String? _error;
  int _presIndex = 0;
  int _slideIndex = 0;
  bool _downloading = false;
  /// 课件打包（ZIP）是否进行中；同时用来互斥重复点击。
  bool _packing = false;
  bool _cancelPack = false;
  /// 课件查看器的 key：测验区跳页 / 切换课件时通过它驱动真实 PageView。
  final GlobalKey<CoursewareViewerState> _viewerKey = GlobalKey<CoursewareViewerState>();

  /// 已记录过原始 JSON 的题目（避免每帧 build 重复打日志）。
  final Set<String> _loggedProblems = {};

  /// 账号切换监听：切号后本页所有缓存（课程/课时/课件/题目）都属于上一个账号，
  /// 必须整页退回课程列表重新拉取，否则会显示别的账号的课程。
  StreamSubscription? _accountSub;

  @override
  void initState() {
    super.initState();
    _loadCourses();
    _accountSub = AccountChangeNotifier().accountChanges.listen((_) {
      if (!mounted) return;
      setState(() {
        _view = 'courses';
        _courses = [];
        _activities = [];
        _presentations = [];
        _selectedCourse = null;
        _selectedLesson = null;
        _presIndex = 0;
        _slideIndex = 0;
        _error = null;
        _loggedProblems.clear();
      });
      _loadCourses();
    });
  }

  @override
  void dispose() {
    _accountSub?.cancel();
    super.dispose();
  }

  Future<void> _loadCourses() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final data = await RCContentApi.getLearningList(
        userId: AccountManager.currentSessionId);
    if (!mounted) return;
    setState(() {
      _courses = data ?? [];
      _loading = false;
    });
  }

  Future<void> _enterCourse(dynamic raw) async {
    final c = RCContentApi.normalizeCourse(raw);
    final courseId = c['course_id']!;
    setState(() {
      _selectedCourse = Course(
        courseId: courseId,
        classId: courseId,
        name: c['name']!,
        teacher: c['teacher_name']!,
        image: c['image']!,
        state: true,
      );
      _view = 'activities';
      _loading = true;
      _error = null;
    });
    final data = await RCContentApi.getActivities(courseId);
    if (!mounted) return;
    setState(() {
      _activities = (data ?? [])
          .whereType<Map>()
          .map((e) => CoursewareActivity.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      _loading = false;
    });
  }

  Future<void> _enterLesson(CoursewareActivity activity) async {
    final lessonId = activity.coursewareId.isNotEmpty
        ? activity.coursewareId
        : activity.activityId;
    setState(() {
      _selectedLesson = activity;
      _view = 'slides';
      _loading = true;
      _error = null;
      _presIndex = 0;
      _slideIndex = 0;
    });
    final rawPres = await RCContentApi.fetchPresentations(lessonId);
    if (rawPres == null || rawPres.isEmpty) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final pres = <CoursewarePresentation>[];
    for (final raw in rawPres.whereType<Map>()) {
      final map = Map<String, dynamic>.from(raw);
      final base = CoursewarePresentation.fromJson(map);
      final pid = base.id;
      final rawSlides = await RCContentApi.fetchSlides(pid, lessonId);
      final slides = (rawSlides ?? [])
          .whereType<Map>()
          .map((e) => CoursewareSlide.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      pres.add(base.withSlides(slides));
    }
    if (!mounted) return;
    setState(() {
      _presentations = pres;
      _loading = false;
    });
  }

  List<QuizEntry> get _quizItems {
    final items = <QuizEntry>[];
    for (int pi = 0; pi < _presentations.length; pi++) {
      final p = _presentations[pi];
      for (int si = 0; si < p.slides.length; si++) {
        final s = p.slides[si];
        if (s.problem != null) {
          // 记录历史课件的题目原始 JSON，便于和实时课堂比对字段结构。
          if (_loggedProblems.add('${p.title}#$si')) {
            logger.i('题目原始数据[历史] pres=${p.title} slide=${s.page} '
                'json=${s.problem}');
          }
          items.add(QuizEntry(
            presIndex: pi,
            slideIndex: si,
            page: s.page,
            presTitle: p.title,
            problemRaw: s.problem,
          ));
        }
      }
    }
    return items;
  }

  void _jumpTo(int presIdx, int slideIdx) {
    setState(() {
      _presIndex = presIdx;
      _slideIndex = slideIdx;
    });
    // 驱动 CoursewareViewer 内部的真实 PageView（旧的 _pageController 已无挂载）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _viewerKey.currentState?.jumpTo(slideIdx);
    });
  }

  Future<void> _downloadAll() async {
    if (_downloading || _presentations.isEmpty) return;
    final urls = _presentations[_presIndex].slides
        .map((s) => s.imageUrl)
        .where((u) => u.isNotEmpty)
        .toList();
    if (urls.isEmpty) return;
    setState(() => _downloading = true);
    int success = 0;
    final title = _presentations[_presIndex].title.isNotEmpty
        ? _presentations[_presIndex].title
        : (_selectedLesson?.title ?? '课件');
    for (int i = 0; i < urls.length; i++) {
      try {
        final file = await DefaultCacheManager().getSingleFile(urls[i]);
        await PhotoManager.editor.saveImage(
          await file.readAsBytes(),
          filename: '${i + 1}.jpg',
          title: '${i + 1}',
          relativePath: 'Pictures/$title',
        );
        success++;
      } catch (_) {}
    }
    if (mounted) {
      setState(() => _downloading = false);
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已保存 $success/${urls.length} 页')));
    }
  }

  /// 打包该课程全部历史课件（逐课时拉取），写成 zip 到 app 目录。
  Future<void> _packCourse() async {
    final course = _selectedCourse;
    if (_packing || course == null) return;
    if (_activities.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('暂无课时可打包')));
      return;
    }
    await _runPack(
      title: '打包「${course.name}」全部课件',
      job: (packager) => packager.packCourse(
        courseName: course.name,
        lessons: _activities,
      ),
    );
  }

  /// 统一跑打包任务：进度对话框 + 取消 + 结果展示。
  Future<void> _runPack({
    required String title,
    required Future<PackResult> Function(CoursewarePackager) job,
  }) async {
    _cancelPack = false;
    setState(() => _packing = true);

    final progress = ValueNotifier<PackProgress>(
        const PackProgress(stage: '准备中', done: 0, total: 0));
    final packager = CoursewarePackager(
      onProgress: (value) => progress.value = value,
      isCancelled: () => _cancelPack,
    );

    final dialogFuture = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PackProgressDialog(
        title: title,
        progress: progress,
        onCancel: () => _cancelPack = true,
      ),
    );

    PackResult? result;
    String? error;
    var cancelled = false;
    try {
      result = await job(packager);
    } on PackCancelled {
      cancelled = true;
    } catch (e) {
      error = '$e';
    }

    if (mounted) {
      // 关掉进度框（改后缀避免和系统返回键的 pop 混淆）
      Navigator.of(context, rootNavigator: true).pop();
    }
    await dialogFuture;
    progress.dispose();
    if (!mounted) return;
    setState(() => _packing = false);

    if (cancelled) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已取消打包')));
      return;
    }
    if (result == null) {
      logger.e('课件打包失败: $error');
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('打包失败：$error')));
      return;
    }
    await _showPackDone(result);
  }

  /// 打包完成后的结果框：可以分享 zip，也可以只关闭。
  Future<void> _showPackDone(PackResult result) async {
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('打包完成'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('课时 ${result.lessons} · PDF ${result.decks} 册 · '
                '共 ${result.images} 页'),
            if (result.skipped > 0)
              Text('跳过重复课件 ${result.skipped} 套',
                  style: const TextStyle(fontSize: 12)),
            if (result.failed > 0)
              Text('${result.failed} 页下载失败（已跳过）',
                  style: TextStyle(fontSize: 12, color: Colors.orange.shade700)),
            const SizedBox(height: 10),
            Text('${result.sizeText} · ${result.zipPath}',
                style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
            const SizedBox(height: 6),
            Text('分享可发送到微信 / 电脑，或另存到下载目录。',
                style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'share'),
            child: const Text('分享 ZIP'),
          ),
        ],
      ),
    );
    if (action != 'share' || !mounted) return;
    try {
      await SharePlus.instance.share(ShareParams(
        files: [XFile(result.zipPath, mimeType: 'application/zip')],
        subject: result.zipPath.split(RegExp(r'[\\/]')).last,
      ));
    } catch (e) {
      logger.e('分享课件 ZIP 失败: $e');
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('分享失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // 只有课程列表是这一层的根：更深层级按返回键逐级退回，不直接回主页。
      canPop: _view == 'courses',
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        _back();
      },
      child: _view == 'courses'
          ? _buildCourses()
          : _view == 'activities'
              ? _buildActivities()
              : _buildSlides(),
    );
  }

  /// 返回上一级：课件 → 该课程的课时列表 → 课程列表（再退才回主页）。
  void _back() {
    if (_view == 'slides') {
      setState(() {
        _view = 'activities';
        _presentations = [];
        _presIndex = 0;
        _slideIndex = 0;
        _error = null;
      });
    } else if (_view == 'activities') {
      setState(() {
        _view = 'courses';
        _activities = [];
        _selectedCourse = null;
        _selectedLesson = null;
        _error = null;
      });
    }
  }

  Widget _header(String title, String subtitle) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title,
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
        Text(subtitle,
            style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _buildCourses() {
    return Scaffold(
      appBar: AppBar(title: const Text('课程中心')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadCourses,
              child: ListView.builder(
                padding: const EdgeInsets.all(12),
                itemCount: _courses.length,
                itemBuilder: (context, index) {
                  final raw = _courses[index];
                  final c = RCContentApi.normalizeCourse(raw);
                  final name = c['name']!;
                  final teacher = c['teacher_name']!;
                  final status = c['status']!;
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20)),
                    child: ListTile(
                      contentPadding: const EdgeInsets.all(16),
                      leading: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: Colors.blue.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: const Icon(Icons.menu_book, color: Colors.blue),
                      ),
                      title: Text(name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(teacher,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        if (status == '1')
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: Colors.green.shade50,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text('上课中',
                                style: TextStyle(
                                    fontSize: 10, color: Colors.green.shade700)),
                          ),
                        const Icon(Icons.chevron_right, color: Colors.grey),
                      ]),
                      onTap: () => _enterCourse(raw),
                    ),
                  );
                },
              ),
            ),
    );
  }

  Widget _buildActivities() {
    return Scaffold(
      appBar: AppBar(
        title: Text(_selectedCourse?.name ?? '课程'),
        leading: IconButton(
          onPressed: _back,
          icon: const Icon(Icons.arrow_back),
          tooltip: '返回课程列表',
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                _header('选择课时', '查看该课时的历史课件与题目'),
                if (_error != null) Text(_error!, style: const TextStyle(color: Colors.red)),
                // 打包入口放在列表最上方（唯一的打包入口，其它页面不再有按钮）。
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                  child: ListTile(
                    enabled: !_packing,
                    leading: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: Colors.blue.shade50,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        Icons.folder_zip_outlined,
                        color: _packing ? Colors.grey : Colors.blue,
                      ),
                    ),
                    title: const Text('下载课件并打包为zip'),
                    subtitle: Text(
                      '把本课程全部课时的历史课件打包成一个压缩包',
                      style: const TextStyle(fontSize: 11),
                    ),
                    trailing: _packing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.chevron_right, color: Colors.grey),
                    onTap: _packing ? null : _packCourse,
                  ),
                ),
                if (_activities.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: Text('暂无课时记录')),
                  ),
                ..._activities.map((a) {
                  return Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16)),
                    child: ListTile(
                      leading: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: a.type == 4
                              ? Colors.orange.shade50
                              : Colors.purple.shade50,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          a.type == 4 ? Icons.assignment : Icons.slideshow,
                          color: a.type == 4 ? Colors.orange : Colors.purple,
                        ),
                      ),
                      title: Text(a.title.isEmpty ? a.typeName : a.title),
                      subtitle: Text(
                        '${a.typeName} · ${_formatTime(a.createTime)}',
                        style: const TextStyle(fontSize: 11),
                      ),
                      trailing: a.finished
                          ? const Icon(Icons.check_circle, color: Colors.green)
                          : const Icon(Icons.chevron_right, color: Colors.grey),
                      onTap: () => _enterLesson(a),
                    ),
                  );
                }),
              ],
            ),
    );
  }

  String _formatTime(int ms) {
    if (ms <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(
        ms.toString().length <= 10 ? ms * 1000 : ms);
    return '${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')} '
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  Widget _buildSlides() {
    final pres = _presentations.isEmpty ? null : _presentations[_presIndex];
    final quizzes = _quizItems;
    return Scaffold(
      appBar: AppBar(
        title: Text(_selectedLesson?.title ?? '历史课件'),
        leading: IconButton(
          onPressed: _back,
          icon: const Icon(Icons.arrow_back),
          tooltip: '返回课时列表',
        ),
        actions: [
          IconButton(
            onPressed: _downloadAll,
            tooltip: '下载全部页',
            icon: _downloading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.download),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : pres == null
              ? const Center(child: Text('该课时暂无课件'))
              : Column(
                  children: [
                    // 课件与测验解耦：教师题目置顶集中展示（共享组件）
                    QuizSection(
                      entries: quizzes,
                      onJump: (entry) =>
                          _jumpTo(entry.presIndex, entry.slideIndex),
                    ),
                    // 课件切换栏
                    if (_presentations.length > 1)
                      SizedBox(
                        height: 44,
                        child: ListView.builder(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          itemCount: _presentations.length,
                          itemBuilder: (context, i) => Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: Text(_presentations[i].title.isEmpty
                                  ? '课件 ${i + 1}'
                                  : _presentations[i].title),
                              selected: i == _presIndex,
                              onSelected: (_) {
                                  setState(() {
                                  _presIndex = i;
                                  _slideIndex = 0;
                                });
                                WidgetsBinding.instance.addPostFrameCallback((_) {
                                  _viewerKey.currentState?.jumpTo(0);
                                });
                              },
                            ),
                          ),
                        ),
                      ),
                    // 课件查看器：主图 + 缩略图预览（滑动同步/双击全屏/两指手势）
                    Expanded(
                      child: CoursewareViewer(
                        key: _viewerKey,
                        slides: pres.slides
                            .map((s) => ViewerSlide(
                                  imageUrl: s.imageUrl,
                                  label: '${s.page}',
                                ))
                            .toList(),
                        initialIndex: _slideIndex,
                        onPageChanged: (i) {
                          if (_slideIndex != i) {
                            setState(() => _slideIndex = i);
                          }
                        },
                      ),
                    ),
                  ],
                ),
    );
  }
}

/// 打包进度对话框：展示阶段、进度条与失败页数，可取消。
class _PackProgressDialog extends StatelessWidget {
  final String title;
  final ValueNotifier<PackProgress> progress;
  final VoidCallback onCancel;

  const _PackProgressDialog({
    required this.title,
    required this.progress,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    // 禁掉返回键：进度框只能由打包结束/取消逻辑关闭，
    // 否则用户按返回提前关掉弹窗后，任务结束时的 pop 会误关掉页面。
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 16)),
        content: ValueListenableBuilder<PackProgress>(
          valueListenable: progress,
          builder: (context, value, _) {
            final counts =
                value.total > 0 ? '${value.done}/${value.total}' : '';
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(
                  value: value.total > 0 ? value.fraction : null,
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 12),
                Text('${value.stage} $counts'),
                if (value.detail.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(value.detail,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11, color: Colors.grey.shade600)),
                  ),
              ],
            );
          },
        ),
        actions: [
          // 写 zip 是本地流式写入，中途取消会留下半截文件，所以此阶段不给取消。
          ValueListenableBuilder<PackProgress>(
            valueListenable: progress,
            builder: (context, value, _) {
              if (value.stage == '生成 ZIP') return const SizedBox.shrink();
              return TextButton(onPressed: onCancel, child: const Text('取消'));
            },
          ),
        ],
      ),
    );
  }
}

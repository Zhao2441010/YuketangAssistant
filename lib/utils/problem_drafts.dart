import 'dart:async';
import 'dart:convert';

import 'storage.dart';

/// 单道已发送题目的作答草稿。
///
/// 选择题/判断题存 [answers]（选项 key），填空题按空序号存 [answers]，
/// 主观题正文存 [text]、图片存 [imageUrls]（已上传后的地址）。
class ProblemDraft {
  ProblemDraft({
    List<String>? answers,
    this.text = '',
    List<String>? imageUrls,
    this.submitted = false,
  })  : answers = answers ?? <String>[],
        imageUrls = imageUrls ?? <String>[];

  List<String> answers;
  String text;
  List<String> imageUrls;
  bool submitted;

  bool get isEmpty =>
      answers.every((a) => a.trim().isEmpty) &&
      text.trim().isEmpty &&
      imageUrls.isEmpty;

  Map<String, dynamic> toJson() => {
        'answers': answers,
        'text': text,
        'imageUrls': imageUrls,
        'submitted': submitted,
      };

  factory ProblemDraft.fromJson(Map<String, dynamic> json) {
    return ProblemDraft(
      answers:
          (json['answers'] as List?)?.map((e) => e.toString()).toList() ?? [],
      text: (json['text'] ?? '').toString(),
      imageUrls:
          (json['imageUrls'] as List?)?.map((e) => e.toString()).toList() ?? [],
      submitted: json['submitted'] == true,
    );
  }
}

/// 草稿存储：内存缓存 + SharedPreferences 落盘（300ms 去抖）。
///
/// key 用 `problem_draft_<lessonId>_<problemId>`，同一台设备上不同课堂互不干扰。
class ProblemDraftStore {
  ProblemDraftStore._();

  static final Map<String, ProblemDraft> _cache = {};
  static final Set<String> _dirty = {};
  static Timer? _flushTimer;

  static const Duration _debounce = Duration(milliseconds: 300);

  static String _key(String lessonId, String problemId) =>
      'problem_draft_${lessonId}_$problemId';

  static ProblemDraft of(String lessonId, String problemId) {
    final key = _key(lessonId, problemId);
    final cached = _cache[key];
    if (cached != null) return cached;

    ProblemDraft draft;
    final raw = StorageManager.prefs.getString(key);
    if (raw == null || raw.isEmpty) {
      draft = ProblemDraft();
    } else {
      try {
        draft = ProblemDraft.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      } catch (_) {
        draft = ProblemDraft();
      }
    }
    _cache[key] = draft;
    return draft;
  }

  static void save(String lessonId, String problemId, ProblemDraft draft) {
    final key = _key(lessonId, problemId);
    _cache[key] = draft;
    _dirty.add(key);
    _flushTimer?.cancel();
    _flushTimer = Timer(_debounce, flush);
  }

  /// 立即把待写草稿刷到磁盘（页面 dispose 时调用）。
  static Future<void> flush() async {
    if (_dirty.isEmpty) return;
    final keys = _dirty.toList();
    _dirty.clear();
    for (final key in keys) {
      final draft = _cache[key];
      if (draft == null) continue;
      await StorageManager.prefs.setString(key, jsonEncode(draft.toJson()));
    }
  }
}

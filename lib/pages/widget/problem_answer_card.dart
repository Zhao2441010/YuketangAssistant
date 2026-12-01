import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../api/image.dart';
import '../../models/presentation.dart';
import '../../utils/problem_drafts.dart';
import 'image_thumbnail.dart';

/// 「课堂答题」卡片：把老师已发送题目的作答区从课件里解耦出来，放在课件上方。
///
/// - 默认折叠；存在「已发送但未作答」的题目时自动展开，并整体转红提示；
/// - 其它状态一律灰色（原绿色需求已废弃）；
/// - 作答内容按题存进 [ProblemDraftStore]，翻页、切题、重启都不丢。
class ProblemAnswerCard extends StatefulWidget {
  const ProblemAnswerCard({
    super.key,
    required this.lessonId,
    required this.problems,
    required this.activeProblemId,
    required this.submittedIds,
    required this.onSelectProblem,
    required this.onSubmit,
    this.countdownSeconds,
  });

  final String lessonId;

  /// 老师已发送的题目，按发送顺序排列。
  final List<Problem> problems;
  final String? activeProblemId;

  /// 已成功提交过的题目 ID。
  final Set<String> submittedIds;
  final ValueChanged<String> onSelectProblem;

  /// 返回 true 表示提交成功（父页面负责弹结果框、标记已提交）。
  final Future<bool> Function(Problem problem, ProblemDraft draft) onSubmit;
  final int? countdownSeconds;

  @override
  State<ProblemAnswerCard> createState() => _ProblemAnswerCardState();
}

class _ProblemAnswerCardState extends State<ProblemAnswerCard> {
  bool _expanded = false;

  int get _unansweredCount => widget.problems
      .where((p) => !widget.submittedIds.contains(p.problemId))
      .length;

  @override
  void initState() {
    super.initState();
    _expanded = _unansweredCount > 0;
  }

  @override
  void didUpdateWidget(covariant ProblemAnswerCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasUnanswered = oldWidget.problems
        .where((p) => !oldWidget.submittedIds.contains(p.problemId))
        .length;
    // 新题发下来时自动展开，作答完不会自动收起（避免打断输入）。
    if (wasUnanswered == 0 && _unansweredCount > 0) {
      _expanded = true;
    }
  }

  Problem? get _problem {
    if (widget.problems.isEmpty) return null;
    for (final problem in widget.problems) {
      if (problem.problemId == widget.activeProblemId) return problem;
    }
    return widget.problems.last;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final problem = _problem;
    if (problem == null) {
      // 没有题也留一张灰色卡片：布局不跳动，也明确「当前无题可答」。
      return Card(
        margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        elevation: 0,
        color: theme.colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            Icon(Icons.task_alt, color: Colors.grey.shade600),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('课堂答题',
                      style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: Colors.grey.shade700)),
                  Text('老师还没有发题',
                      style: TextStyle(
                          fontSize: 11, color: Colors.grey.shade700)),
                ],
              ),
            ),
          ]),
        ),
      );
    }

    final unanswered = _unansweredCount > 0;
    final background =
        unanswered ? Colors.red.shade50 : theme.colorScheme.surfaceContainerLow;
    final border =
        unanswered ? Colors.red.shade200 : theme.colorScheme.outlineVariant;
    final accent = unanswered ? Colors.red.shade700 : Colors.grey.shade700;

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      elevation: 0,
      color: background,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                Icon(unanswered ? Icons.edit_note : Icons.task_alt, color: accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('课堂答题',
                          style: TextStyle(
                              fontWeight: FontWeight.w600, color: accent)),
                      Text(_subtitle(unanswered),
                          style: TextStyle(fontSize: 11, color: accent)),
                    ],
                  ),
                ),
                if (widget.countdownSeconds != null) _buildCountdown(accent),
                const SizedBox(width: 4),
                Icon(_expanded ? Icons.expand_less : Icons.expand_more,
                    color: accent),
              ]),
            ),
          ),
          if (_expanded) ...[
            if (widget.problems.length > 1) _buildProblemChips(),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: _AnswerEditor(
                key: ValueKey(problem.problemId),
                lessonId: widget.lessonId,
                problem: problem,
                submitted: widget.submittedIds.contains(problem.problemId),
                onSubmit: widget.onSubmit,
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _subtitle(bool unanswered) {
    final total = widget.problems.length;
    if (total == 1) {
      return unanswered ? '已发送 1 道 · 尚未作答' : '已发送 1 道 · 已作答';
    }
    return unanswered
        ? '已发送 $total 道 · 未作答 $_unansweredCount 道'
        : '已发送 $total 道 · 全部已作答';
  }

  Widget _buildCountdown(Color accent) {
    final seconds = widget.countdownSeconds!;
    final text =
        '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
    return Container(
      margin: const EdgeInsets.only(right: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.timer_outlined, size: 16, color: accent),
        const SizedBox(width: 4),
        Text(text,
            style: TextStyle(
                fontSize: 13, fontWeight: FontWeight.bold, color: accent)),
      ]),
    );
  }

  Widget _buildProblemChips() {
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: widget.problems.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final problem = widget.problems[index];
          final isActive = problem.problemId == _problem?.problemId;
          final isDone = widget.submittedIds.contains(problem.problemId);
          return ChoiceChip(
            selected: isActive,
            onSelected: (_) => widget.onSelectProblem(problem.problemId),
            label: Text('题 ${index + 1}'),
            avatar: isDone
                ? Icon(Icons.check, size: 14, color: Colors.green.shade600)
                : Icon(Icons.circle, size: 8, color: Colors.red.shade400),
          );
        },
      ),
    );
  }
}

/// 单题的作答区（按 problemId 建 key，切题时重建输入框）。
class _AnswerEditor extends StatefulWidget {
  const _AnswerEditor({
    super.key,
    required this.lessonId,
    required this.problem,
    required this.submitted,
    required this.onSubmit,
  });

  final String lessonId;
  final Problem problem;
  final bool submitted;
  final Future<bool> Function(Problem problem, ProblemDraft draft) onSubmit;

  @override
  State<_AnswerEditor> createState() => _AnswerEditorState();
}

class _AnswerEditorState extends State<_AnswerEditor> {
  static const int _maxImageCount = 9;

  late ProblemDraft _draft;
  final List<TextEditingController> _blankControllers = [];
  TextEditingController? _textController;
  final Map<String, XFile> _localFiles = {};
  bool _submitting = false;
  bool _uploading = false;

  @override
  void initState() {
    super.initState();
    _draft = ProblemDraftStore.of(widget.lessonId, widget.problem.problemId);
    _buildControllers();
  }

  void _buildControllers() {
    final problem = widget.problem;
    if (problem.problemType == 4) {
      final count = problem.blanks.isEmpty ? 1 : problem.blanks.length;
      for (int i = 0; i < count; i++) {
        _blankControllers.add(TextEditingController(
          text: i < _draft.answers.length ? _draft.answers[i] : '',
        ));
      }
    } else if (problem.problemType == 5) {
      _textController = TextEditingController(text: _draft.text);
    }
  }

  @override
  void dispose() {
    for (final controller in _blankControllers) {
      controller.dispose();
    }
    _textController?.dispose();
    _persist();
    super.dispose();
  }

  void _persist() {
    ProblemDraftStore.save(widget.lessonId, widget.problem.problemId, _draft);
  }

  @override
  Widget build(BuildContext context) {
    final problem = widget.problem;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          problem.body.isEmpty ? '（题目正文为空，可先看上方测验区）' : problem.body,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
        ),
        const SizedBox(height: 12),
        _buildAnswerArea(problem),
        const SizedBox(height: 12),
        Row(children: [
          if (widget.submitted)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.check_circle, size: 16, color: Colors.green.shade600),
                const SizedBox(width: 4),
                Text('已提交（可补交）',
                    style: TextStyle(
                        fontSize: 12, color: Colors.green.shade700)),
              ]),
            ),
          const Spacer(),
          FilledButton.icon(
            onPressed: _submitting ? null : _submit,
            icon: _submitting
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.send, size: 18),
            label: Text(widget.submitted ? '重新提交' : '提交答案'),
          ),
        ]),
      ],
    );
  }

  Widget _buildAnswerArea(Problem problem) {
    switch (problem.problemType) {
      case 1:
      case 3:
      case 6:
        return _buildChoiceOptions(problem);
      case 2:
        return _buildMultipleChoiceOptions(problem);
      case 4:
        return _buildFillBlankInputs(problem);
      case 5:
        return _buildShortAnswerInputs();
      default:
        return Text('未知题型（type=${problem.problemType}），请到测验区查看',
            style: TextStyle(fontSize: 12, color: Colors.grey.shade700));
    }
  }

  Widget _buildChoiceOptions(Problem problem) {
    final options = problem.options;
    if (options == null || options.isEmpty) {
      return Text('题目未下发选项，请到上方测验区查看题干',
          style: TextStyle(fontSize: 12, color: Colors.grey.shade700));
    }
    return RadioGroup<String>(
      groupValue: _draft.answers.isEmpty ? null : _draft.answers.first,
      onChanged: (value) {
        setState(() {
          _draft.answers = value == null ? <String>[] : [value];
        });
        _persist();
      },
      child: Column(
        children: options.map((option) {
          return Material(
            type: MaterialType.transparency,
            child: RadioListTile<String>(
              value: option.key,
              title: Text('${option.key}. ${option.value}'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              controlAffinity: ListTileControlAffinity.trailing,
              toggleable: true,
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildMultipleChoiceOptions(Problem problem) {
    final options = problem.options;
    if (options == null || options.isEmpty) {
      return Text('题目未下发选项，请到上方测验区查看题干',
          style: TextStyle(fontSize: 12, color: Colors.grey.shade700));
    }
    return Column(
      children: options.map((option) {
        final key = option.key;
        final isSelected = _draft.answers.contains(key);
        return Material(
          type: MaterialType.transparency,
          child: CheckboxListTile(
            value: isSelected,
            title: Text('$key. ${option.value}'),
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            controlAffinity: ListTileControlAffinity.trailing,
            onChanged: (value) {
              setState(() {
                final selected = _draft.answers.toSet();
                if (value == true) {
                  selected.add(key);
                } else {
                  selected.remove(key);
                }
                _draft.answers = selected.toList();
              });
              _persist();
            },
          ),
        );
      }).toList(),
    );
  }

  Widget _buildFillBlankInputs(Problem problem) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: List.generate(_blankControllers.length, (index) {
        final blank = problem.blanks.isEmpty ? null : problem.blanks[index];
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: TextField(
            controller: _blankControllers[index],
            decoration: InputDecoration(
              labelText: blank == null ? '答案' : '填空${blank.num}',
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (value) {
              final answers = List<String>.from(_draft.answers);
              while (answers.length <= index) {
                answers.add('');
              }
              answers[index] = value;
              _draft.answers = answers;
              _persist();
            },
          ),
        );
      }),
    );
  }

  Widget _buildShortAnswerInputs() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: _textController,
                decoration: const InputDecoration(
                  hintText: '请输入答案',
                  border: OutlineInputBorder(),
                ),
                maxLines: 3,
                onChanged: (value) {
                  _draft.text = value;
                  _persist();
                },
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              icon: _uploading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.add_photo_alternate_outlined, size: 30),
              onPressed: _uploading ? null : _pickImages,
              tooltip: '添加图片（最多 $_maxImageCount 张）',
            ),
          ],
        ),
        if (_draft.imageUrls.isNotEmpty) ...[
          const SizedBox(height: 8),
          SizedBox(
            height: 80,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: _draft.imageUrls.length,
              itemBuilder: (context, index) {
                final url = _draft.imageUrls[index];
                final local = _localFiles[url];
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: local != null
                      ? ImageThumbnail(
                          file: File(local.path),
                          onDelete: () => _removeImage(index),
                        )
                      : Stack(children: [
                          ImageThumbnail(url: url, width: 80, height: 80),
                          Positioned(
                            top: 0,
                            right: 0,
                            child: InkWell(
                              onTap: () => _removeImage(index),
                              child: Container(
                                color: Colors.black45,
                                child: const Icon(Icons.close,
                                    size: 16, color: Colors.white),
                              ),
                            ),
                          ),
                        ]),
                );
              },
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _pickImages() async {
    final remaining = _maxImageCount - _draft.imageUrls.length;
    if (remaining <= 0) return;
    try {
      final images = await ImagePicker().pickMultiImage(
        limit: remaining,
        imageQuality: 80,
      );
      if (images.isEmpty || !mounted) return;
      setState(() => _uploading = true);
      for (final image in images) {
        try {
          final url = await RCImageApi.uploadImage(File(image.path));
          if (url == null || url.isEmpty) continue;
          _draft.imageUrls.add(url);
          _localFiles[url] = image;
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('图片上传失败：$e')),
            );
          }
        }
      }
      _persist();
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _removeImage(int index) {
    if (index < 0 || index >= _draft.imageUrls.length) return;
    final url = _draft.imageUrls.removeAt(index);
    _localFiles.remove(url);
    _persist();
    setState(() {});
  }

  Future<void> _submit() async {
    if (_draft.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先作答再提交')),
      );
      return;
    }
    setState(() => _submitting = true);
    final ok = await widget.onSubmit(widget.problem, _draft);
    if (!mounted) return;
    setState(() => _submitting = false);
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('提交失败，请重试')),
      );
    }
  }
}

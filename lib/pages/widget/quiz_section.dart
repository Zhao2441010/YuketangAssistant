import 'dart:convert';

import 'package:flutter/material.dart';

/// 一条课件内嵌题目（已解析）。
class QuizEntry {
  final int page;
  final String presTitle;
  final String? problemRaw;
  final int slideIndex; // 课件内的页索引，用于点击跳页
  final int presIndex; // 课件索引（多课件时切换）
  final String? problemId; // 题目 ID（实时课堂用来定位作答区）
  final String? presId; // 课件 ID（实时课堂跨课件跳页）

  const QuizEntry({
    required this.page,
    required this.presTitle,
    required this.problemRaw,
    required this.slideIndex,
    this.presIndex = 0,
    this.problemId,
    this.presId,
  });
}

/// 「教师题目 · 测验区」共享组件。
///
/// 与课件视图解耦：只负责把课件内嵌题目集中展示、折叠、点击跳页，
/// 不关心课件来自历史课件还是实时课堂。默认折叠，灰色系，避免抢课件视线。
class QuizSection extends StatefulWidget {
  /// 展平后的题目列表（一个课件内所有 slides 的 problem）
  final List<QuizEntry> entries;

  /// 点击题目跳转到对应页（带上完整题目信息，便于多课件切换）
  final void Function(QuizEntry entry) onJump;

  /// 标题（默认「教师题目 · 测验区」）
  final String title;

  const QuizSection({
    super.key,
    required this.entries,
    required this.onJump,
    this.title = '教师题目 · 测验区',
  });

  @override
  State<QuizSection> createState() => _QuizSectionState();
}

class _QuizSectionState extends State<QuizSection> {
  // 默认折叠：题目多时展开会挤占课件区。
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    if (widget.entries.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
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
                Icon(Icons.quiz_outlined, color: Colors.grey.shade700),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.title,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text('共 ${widget.entries.length} 道 · 点击题目跳转对应课件页',
                          style: TextStyle(
                              fontSize: 11, color: Colors.grey.shade700)),
                    ],
                  ),
                ),
                Icon(_expanded ? Icons.expand_less : Icons.expand_more),
              ]),
            ),
          ),
          if (_expanded)
            // 题目可能很多：限制最大高度并可上下滚动，避免撑爆课件区。
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.4,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Column(
                  children: [
                    for (int i = 0; i < widget.entries.length; i++)
                      _QuizItem(
                        index: i + 1,
                        entry: widget.entries[i],
                        onTap: () => widget.onJump(widget.entries[i]),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _QuizItem extends StatelessWidget {
  final int index;
  final QuizEntry entry;
  final VoidCallback onTap;

  const _QuizItem({
    required this.index,
    required this.entry,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final problem = _parseProblem(entry.problemRaw);
    final body = problem['body']?.toString() ?? '教师题目';
    final type = problem['problemType'];
    final typeLabel = _typeLabel(type);
    final options = problem['options'];
    final answerText = _answerText(problem);
    final tokens = _answerTokens(problem);

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text('题 $index',
                      style: TextStyle(
                          fontSize: 11,
                          color: Colors.grey.shade800,
                          fontWeight: FontWeight.w600)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${entry.presTitle.isEmpty ? '课件' : entry.presTitle} · P${entry.page}',
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade700),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (answerText.isNotEmpty)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.green.shade50,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text('参考答案：$answerText',
                        style: TextStyle(
                            fontSize: 11, color: Colors.green.shade800)),
                  ),
              ]),
              const SizedBox(height: 8),
              Wrap(children: [
                _tag(typeLabel, Colors.grey),
                const SizedBox(width: 6),
                _tag('课件内嵌题目', Colors.grey),
              ]),
              const SizedBox(height: 8),
              Text(body.isEmpty ? '（题目正文为空）' : body,
                  style: const TextStyle(fontSize: 15)),
              if (options is List && options.isNotEmpty) ...[
                const SizedBox(height: 10),
                ...options.take(8).map((o) {
                  final map = o is Map
                      ? Map<String, dynamic>.from(o)
                      : <String, dynamic>{};
                  final key = (map['key'] ?? '').toString();
                  final value = (map['value'] ?? o.toString()).toString();
                  final isCorrect = tokens.isNotEmpty && _isCorrect(tokens, key, value);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: isCorrect ? Colors.green.shade50 : Colors.grey.shade50,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                            color: isCorrect
                                ? Colors.green.shade300
                                : Colors.grey.shade200),
                      ),
                      child: Row(children: [
                        Container(
                          width: 22,
                          height: 22,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: isCorrect ? Colors.green : Colors.grey.shade300,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(key,
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 12)),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(value,
                              style: TextStyle(
                                  fontSize: 13,
                                  color: isCorrect ? Colors.green.shade900 : null,
                                  fontWeight:
                                      isCorrect ? FontWeight.w600 : null)),
                        ),
                        if (isCorrect)
                          const Icon(Icons.check_circle,
                              size: 16, color: Colors.green),
                      ]),
                    ),
                  );
                }),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _tag(String label, MaterialColor color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.shade50,
        borderRadius: BorderRadius.circular(8),
      ),
      child:
          Text(label, style: TextStyle(fontSize: 11, color: color.shade800)),
    );
  }

  String _typeLabel(dynamic type) {
    final t = type?.toString() ?? '';
    if (t == '1' || t.contains('单选')) return '单选题';
    if (t == '2' || t.contains('多选')) return '多选题';
    if (t == '3' || t.contains('投票')) return '投票题';
    if (t == '4' || t.contains('填空')) return '填空题';
    if (t == '5' || t.contains('主观') || t.contains('简答')) return '主观题';
    if (t == '6' || t.contains('判断')) return '判断题';
    return t.isEmpty ? '题目' : t;
  }

  /// 把各种形态的答案归一成字符串集合，供选项匹配。
  Set<String> _answerTokens(Map<String, dynamic> problem) {
    final tokens = <String>{};
    void add(dynamic value) {
      if (value == null) return;
      final text = value.toString().trim();
      if (text.isEmpty) return;
      for (final part in text.split(RegExp(r'[,，、;；\s]+'))) {
        final token = part.trim().toLowerCase();
        if (token.isNotEmpty) tokens.add(token);
      }
    }

    final answers = problem['answers'];
    if (answers is List) {
      for (final a in answers) {
        add(a);
      }
    } else if (answers is Map) {
      for (final v in answers.values) {
        add(v);
      }
    }
    add(problem['answer']);
    return tokens;
  }

  String _answerText(Map<String, dynamic> problem) {
    final answers = problem['answers'];
    if (answers is List && answers.isNotEmpty) {
      return answers.map((e) => e.toString()).join(' / ');
    }
    final answer = problem['answer'];
    if (answer != null && answer.toString().trim().isNotEmpty) {
      return answer.toString();
    }
    final blanks = problem['blanks'];
    if (blanks is List) {
      final parts = <String>[];
      for (final blank in blanks) {
        if (blank is! Map) continue;
        final values = blank['answers'];
        if (values is List && values.isNotEmpty) {
          parts.add(values.map((e) => e.toString()).join('/'));
        }
      }
      return parts.join('；');
    }
    return '';
  }

  /// 判断题的答案可能是 true/false，也可能直接是选项 key，这里都兜住。
  bool _isCorrect(Set<String> tokens, String key, String value) {
    final k = key.trim().toLowerCase();
    final v = value.trim().toLowerCase();
    if (k.isNotEmpty && tokens.contains(k)) return true;
    if (v.isNotEmpty && tokens.contains(v)) return true;
    final isTrue =
        tokens.contains('true') || tokens.contains('1') || tokens.contains('对');
    final isFalse =
        tokens.contains('false') || tokens.contains('0') || tokens.contains('错');
    if (isTrue && (v.contains('正确') || v.contains('对') || v.contains('是'))) {
      return true;
    }
    if (isFalse && (v.contains('错误') || v.contains('错') || v.contains('否'))) {
      return true;
    }
    return false;
  }

  Map<String, dynamic> _parseProblem(String? raw) {
    if (raw == null || raw.isEmpty) return {'body': '教师题目'};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final content = decoded['content'];
        if (content is Map) {
          return {
            ...content,
            'problemType': content['problemType'] ?? decoded['problemType'],
          };
        }
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return {'body': raw};
  }
}

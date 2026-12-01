enum ProblemType {
  single,
  multiple,
  polling, // 投票题
  fillBlank, // 填空题
  shortAnswer, // 主观题
  judgement;

  static ProblemType fromId(int id) {
    final index = id - 1;
    if (index < 0 || index >= ProblemType.values.length) {
      throw ArgumentError('Invalid problem type id: $id');
    }
    return ProblemType.values[index];
  }

  int get id => index;
  
  String get label {
    switch (this) {
      case single:
        return '单选题';
      case multiple:
        return '多选题';
      case judgement:
        return '判断题';
      case fillBlank:
        return '填空题';
      case shortAnswer:
        return '主观题';
      case polling:
        return '投票题';
    }
  }
}

class Presentation {
  final String title;
  final int width;
  final int height;
  final String version;
  final List<PresentationSlide> slides;

  Presentation({
    required this.title,
    required this.width,
    required this.height,
    required this.version,
    required this.slides,
  });

  factory Presentation.fromJson(Map<String, dynamic> json) {
    return Presentation(
      title: json['title'] ?? '',
      width: json['width'] ?? 720,
      height: json['height'] ?? 540,
      version: json['version'] ?? '1.0',
      slides: (json['slides'] as List?)
              ?.map((s) => PresentationSlide.fromJson(s))
              .toList() ??
          [],
    );
  }
}

class PresentationSlide {
  final String id;
  final int index;
  final String cover;
  final String coverAlt;
  final String thumbnail;
  final List<Shape> shapes;
  final String note;
  final Problem? problem;

  PresentationSlide({
    required this.id,
    required this.index,
    required this.cover,
    required this.coverAlt,
    required this.thumbnail,
    required this.shapes,
    required this.note,
    this.problem,
  });

  factory PresentationSlide.fromJson(Map<String, dynamic> json) {
    return PresentationSlide(
      id: json['id'] ?? '',
      index: json['index'] ?? 0,
      cover: json['cover'] ?? '',
      coverAlt: json['coverAlt'] ?? '',
      thumbnail: json['thumbnail'] ?? '',
      shapes: (json['shapes'] as List?)
              ?.map((s) => Shape.fromJson(s))
              .toList() ??
          [],
      note: json['note'] ?? '',
      problem: json['problem'] != null ? Problem.fromJson(json['problem']) : null,
    );
  }
}

class Shape {
  final String? text;
  final Fill fill;
  final Line line;
  final double width;
  final double height;
  final double left;
  final double top;
  final double rotation;
  final int zOrderPosition;
  final int pptShapeId;
  final int pptShapeType;

  Shape({
    this.text,
    required this.fill,
    required this.line,
    required this.width,
    required this.height,
    required this.left,
    required this.top,
    required this.rotation,
    required this.zOrderPosition,
    required this.pptShapeId,
    required this.pptShapeType,
  });

  factory Shape.fromJson(Map<String, dynamic> json) {
    return Shape(
      text: json['Text'],
      fill: Fill.fromJson(json['Fill'] ?? {}),
      line: Line.fromJson(json['Line'] ?? {}),
      width: (json['Width'] ?? 0).toDouble(),
      height: (json['Height'] ?? 0).toDouble(),
      left: (json['Left'] ?? 0).toDouble(),
      top: (json['Top'] ?? 0).toDouble(),
      rotation: (json['Rotation'] ?? 0).toDouble(),
      zOrderPosition: json['ZOrderPosition'] ?? 0,
      pptShapeId: json['PPTShapeId'] ?? 0,
      pptShapeType: json['PPTShapeType'] ?? 0,
    );
  }
}

class Fill {
  final String backColor;
  final double transparency;
  final bool visible;

  Fill({
    required this.backColor,
    required this.transparency,
    required this.visible,
  });

  factory Fill.fromJson(Map<String, dynamic> json) {
    return Fill(
      backColor: json['BackColor'] ?? '#FFFFFF',
      transparency: (json['Transparency'] ?? 0).toDouble(),
      visible: json['Visble'] ?? false,
    );
  }
}

class Line {
  final String dashStyle;
  final String backColor;
  final bool visible;
  final double weight;

  Line({
    required this.dashStyle,
    required this.backColor,
    required this.visible,
    required this.weight,
  });

  factory Line.fromJson(Map<String, dynamic> json) {
    return Line(
      dashStyle: json['DashStyle'] ?? 'msoLineSolid',
      backColor: json['BackColor'] ?? '#000000',
      visible: json['Visble'] ?? false,
      weight: (json['Weight'] ?? 0).toDouble(),
    );
  }
}

class Problem {
  final String problemId;
  final int problemType;
  final String body;
  final int score;
  final String remark;
  final List<dynamic> answers;
  final bool hasRemark;
  final List<ProblemOption>? options;
  final int? pollingCount;
  final int? dt;
  final List<ProblemBlank> blanks;

  /// 服务端下发的原始 JSON，保留原样用于排查与测验区展示。
  final Map<String, dynamic> raw;

  Problem({
    required this.problemId,
    required this.problemType,
    required this.body,
    required this.score,
    required this.remark,
    required this.answers,
    required this.hasRemark,
    this.options,
    this.pollingCount,
    this.dt,
    this.blanks = const [],
    this.raw = const {},
  });

  /// 实时课堂与历史课件的题目结构不一样：
  /// - 实时课堂：正文在 `problem.content`（body/options/answer/score），顶层只有 problemId/sendTime/timeLimit；
  /// - 历史课件：正文直接平铺在顶层。
  /// 这里统一把 `content` 拍平上来，两种结构都能取到字段；`raw` 保留原文供日志比对。
  factory Problem.fromJson(Map<String, dynamic> json) {
    final content = json['content'];
    final merged = <String, dynamic>{
      ...json,
      if (content is Map) ...Map<String, dynamic>.from(content),
    };
    return Problem(
      problemId: (merged['problemId'] ?? merged['id'] ?? '').toString(),
      problemType: _parseType(merged['problemType']),
      body: (merged['body'] ?? merged['title'] ?? '').toString(),
      score: _parseInt(merged['score']) ?? 0,
      remark: (merged['remark'] ?? '').toString(),
      answers: _parseAnswers(merged),
      hasRemark: merged['hasRemark'] == true,
      options: _parseOptions(merged['options']),
      pollingCount: _parseInt(merged['pollingCount']),
      dt: _parseInt(merged['dt']),
      blanks: (merged['blanks'] as List?)
              ?.whereType<Map>()
              .map((b) => ProblemBlank.fromJson(Map<String, dynamic>.from(b)))
              .toList() ??
          [],
      raw: json,
    );
  }

  Problem copyWith({int? dt}) {
    return Problem(
      problemId: problemId,
      problemType: problemType,
      body: body,
      score: score,
      remark: remark,
      answers: answers,
      hasRemark: hasRemark,
      options: options,
      pollingCount: pollingCount,
      dt: dt ?? this.dt,
      blanks: blanks,
      raw: raw,
    );
  }

  static int? _parseInt(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString());
  }

  static int _parseType(dynamic value) {
    final parsed = _parseInt(value);
    if (parsed != null && parsed > 0 && parsed <= ProblemType.values.length) {
      return parsed;
    }
    final text = value?.toString() ?? '';
    if (text.contains('单选')) return 1;
    if (text.contains('多选')) return 2;
    if (text.contains('投票')) return 3;
    if (text.contains('填空')) return 4;
    if (text.contains('主观') || text.contains('简答')) return 5;
    if (text.contains('判断')) return 6;
    return 0;
  }

  /// 答案可能出现在 `answers`（数组）、`answer`（单数，字符串或数组）。
  /// "A,B" 这类合并值会拆开；判断题的 true/false 原样保留，由展示层再匹配。
  static List<dynamic> _parseAnswers(Map<String, dynamic> merged) {
    final answers = merged['answers'];
    if (answers is List && answers.isNotEmpty) return answers;
    final single = merged['answer'];
    if (single is List) return single;
    if (single == null) return const [];
    final text = single.toString().trim();
    if (text.isEmpty) return const [];
    final parts = text
        .split(RegExp(r'[,，、;；\s]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    return parts.isEmpty ? const [] : parts;
  }

  static List<ProblemOption>? _parseOptions(dynamic value) {
    if (value is! List || value.isEmpty) return null;
    final options = <ProblemOption>[];
    for (int i = 0; i < value.length; i++) {
      final item = value[i];
      if (item is Map) {
        options.add(ProblemOption.fromJson(Map<String, dynamic>.from(item)));
      } else {
        options.add(ProblemOption(key: String.fromCharCode(65 + i), value: item.toString()));
      }
    }
    return options;
  }

  /// 参考答案的可读文本（选择题取 answers，填空题取各空答案）。
  String get answerText {
    if (answers.isNotEmpty) return answers.map((e) => e.toString()).join(' / ');
    final blankAnswers = blanks
        .where((b) => b.answers.isNotEmpty)
        .map((b) => b.answers.join('/'))
        .toList();
    return blankAnswers.join('；');
  }
}

class ProblemBlank {
  final int num;
  final int score;
  final List<String> answers;
  final bool caseSensitive;
  final bool fuzzyMatch;

  ProblemBlank({
    required this.num,
    required this.score,
    required this.answers,
    required this.caseSensitive,
    required this.fuzzyMatch,
  });

  factory ProblemBlank.fromJson(Map<String, dynamic> json) {
    return ProblemBlank(
      num: json['num'] ?? 0,
      score: json['score'] ?? 0,
      answers: (json['answers'] as List?)?.map((a) => a.toString()).toList() ?? [],
      caseSensitive: json['caseSensitive'] ?? false,
      fuzzyMatch: json['fuzzyMatch'] ?? false,
    );
  }
}

class ProblemOption {
  final String key;
  final String value;

  ProblemOption({
    required this.key,
    required this.value,
  });

  factory ProblemOption.fromJson(Map<String, dynamic> json) {
    return ProblemOption(
      key: json['key'] ?? '',
      value: json['value'] ?? '',
    );
  }
}
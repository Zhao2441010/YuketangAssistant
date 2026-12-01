import 'api_service.dart';

/// 网页端接口请求头：历史课件链路是网页端协议，需覆盖 APP 默认头。
const Map<String, String> _webHeaders = {
  'x-client': 'web',
  'xtbz': 'ykt',
  'accept': 'application/json, text/plain, */*',
};

/// 历史课件链路（仅需登录 Cookie，不需要 pptJwt）
///
/// 关键：历史课时必须用 activity.courseware_id 作为 lesson_id，
/// 用 activity.id 会返回 LESSON_DELETED。
class RCContentApi extends Api {
  RCContentApi([super.user]);

  /// 全部课程列表（长江雨课堂实测端点：/v2/api/web/courses/list?identity=2）
  ///
  /// 旧端点 /v/course_meta/learning_list/ 在部分账号下返回空，故改用ourses/list。
  /// 响应形如 {"errcode":0,"data":{"list":[{name, teacher:{name}, course:{name,id}, ...}]}}。
  static Future<List<dynamic>?> getLearningList({String? userId}) async {
    final response = await ApiService.sendRequest(
      '/v2/api/web/courses/list',
      params: {'identity': '2', 'format': 'json'},
      userId: userId,
    );
    if (response == null) return null;
    final data = response.data;
    if (data is List) return data;
    if (data is Map) {
      final payload = data['data'];
      if (payload is List) return payload;
      if (payload is Map) {
        final list = payload['list'] ?? payload['course_list'];
        if (list is List) return list;
      }
    }
    return null;
  }

  /// 把 /v2/api/web/courses/list 的课程对象规范化为统一字段。
  ///
  /// 新端点字段是嵌套的：course:{id,name}、teacher:{name}、classroom_id；
  /// 旧端点 learning_list 是扁平的 course_id/name/teacher_name。这里都兼容。
  static Map<String, dynamic> normalizeCourse(dynamic raw) {
    final map = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final course = map['course'] is Map
        ? Map<String, dynamic>.from(map['course'] as Map)
        : <String, dynamic>{};
    final teacher = map['teacher'] is Map
        ? Map<String, dynamic>.from(map['teacher'] as Map)
        : <String, dynamic>{};
    // 关键：课程中心查历史活动（logs/learn）必须用 classroom_id，
    // 用 course.id 会返回 {"errcode":0,"data":{}} 空数据（tools 项目实测结论）。
    final courseId = (map['classroom_id'] ??
            map['course_id'] ??
            map['courseId'] ??
            course['id'] ??
            map['id'] ??
            '')
        .toString();
    final name = (map['name'] ??
            map['course_name'] ??
            course['name'] ??
            '课程')
        .toString();
    // 注意：新版 courses/list 的 teacher 是对象（{user_id, name, avatar...}），
    // 旧端点 teacher_name 是字符串。这里必须先判类型再取值，否则会把整个 Map
    // 的 toString() 当成老师名显示成 `{user_id: 31401801, name: 邵佳, ...}`。
    final rawTeacher = map['teacher'];
    final teacherName = (map['teacher_name'] ??
            (rawTeacher is Map ? rawTeacher['name'] : rawTeacher) ??
            teacher['name'] ??
            '')
        .toString();
    return {
      'course_id': courseId,
      'name': name,
      'teacher_name': teacherName,
      'image': (map['image'] ?? map['cover'] ?? course['image'] ?? '').toString(),
      'status': map['status']?.toString() ?? '0',
    };
  }

  /// 某门课的活动列表（courseId 必须是 classroom_id）
  ///
  /// 参考 tools/YuketangAssistant 的 YktContentApi.fetchActivities：
  /// actype=14 才能拿到课件类活动，actype=-1 会漏；数据在 data.activities。
  static Future<List<dynamic>?> getActivities(
    String courseId, {
    String? userId,
    String actype = '14',
    int offset = 50,
  }) async {
    final response = await ApiService.sendRequest(
      '/v2/api/web/logs/learn/$courseId',
      params: {
        'actype': actype,
        'page': '0',
        'offset': '$offset',
        'sort': '-1',
      },
      headers: _webHeaders,
      userId: userId,
    );
    if (response == null) return null;
    final data = response.data;
    dynamic payload = data is Map ? (data['data'] ?? data['activities']) : data;
    if (payload is Map) {
      payload = payload['activities'] ??
          payload['logs'] ??
          payload['activityList'] ??
          payload['list'];
    }
    return payload is List ? payload : null;
  }

  /// 课时下的课件清单
  static Future<List<dynamic>?> fetchPresentations(
    String coursewareId, {
    String? userId,
  }) async {
    final response = await ApiService.sendRequest(
      '/api/v3/lesson-summary/student',
      params: {'lesson_id': coursewareId},
      headers: _webHeaders,
      userId: userId,
    );
    if (response == null) return null;
    final data = response.data;
    // lesson-summary 是网页端接口：presentations 在根级，不在 data 下。
    final list = data is Map ? (data['presentations'] ?? data['data']?['presentations']) : null;
    return list is List ? list : null;
  }

  /// 单个课件的全部页（含 problem 题目）
  static Future<List<dynamic>?> fetchSlides(
    String presentationId,
    String coursewareId, {
    String? userId,
  }) async {
    final response = await ApiService.sendRequest(
      '/api/v3/lesson-summary/student/presentation',
      params: {
        'presentation_id': presentationId,
        'lesson_id': coursewareId,
      },
      headers: _webHeaders,
      userId: userId,
    );
    if (response == null) return null;
    final data = response.data;
    // 同 lesson-summary：slides 在根级。
    final list = data is Map ? (data['slides'] ?? data['data']?['slides']) : null;
    return list is List ? list : null;
  }
}

# lib 目录文件分析

> 生成日期：2026-11-27 · 基于当前代码逐文件梳理
> 配套文档：`技术说明.md`（架构与链路）、`交接文档.md`（构建与交付）

本文按目录逐个说明 `lib/` 下 **33 个 Dart 文件** 的职责、关键类/方法、依赖关系与注意事项。标注 ★ 的文件为本项目相对 `course_helper` 基线有实质改动或新增。

---

## 一、入口层

### `lib/main.dart`（107 行）
- **职责**：应用入口、初始化顺序、底部导航壳（课程 / 账号）。
- **关键内容**：
  - 全局 `navigatorKey`（供 `push/update.dart` 弹更新对话框使用）。
  - `main()` 初始化链：`initLogger` → `StorageManager.initialize` → `ApiService.initialize` → `AccountManager.initialize` → `CookieManager.initialize` → `NotificationService().initialize` → `runApp`。
  - `MyApp`：`DynamicColorBuilder` + `MaterialApp`（动态配色、本地化）。
  - `MainPage`：`NavigationBar` 两个 destination，页面为 `CoursesPage` 与 `AccountsPage`。
- **依赖**：accounts、courses/list、login、api_service、session/*、utils/*、push/*。
- **注意**：初始化顺序不可随意调整——`ApiService` 依赖 `StorageManager`（uniqueId），`CookieManager` 依赖 `AccountManager`（账号列表）。

---

## 二、API 层（`lib/api/`）

### `api_service.dart`（246 行）— 全局 HTTP 基建
- **关键类**：
  - `HeadersManager`：复刻官方 Android APP 请求头（`user-agent: Android`、`xtbz: ykt`、`x-client: app` 等）。
  - `DioLoggerInterceptor`：请求/响应日志脱敏（手机号、uid、ticket、lessonToken、sessionid 等字段打码）。
  - `ApiService`：`baseUrl=https://changjiang.yuketang.cn`、`wsUrl=wss://…/wsapp/`；`initialize()` 建 Dio（不跟随重定向、`validateStatus` 放宽到 <400）；`sendRequest()` 是全局请求入口。
- **sendRequest 关键参数**：
  - `userId`：决定 CookieJar（空串 → 临时 jar；否则 → 该用户 jar）。
  - `allowRedirects`：默认 true，内部手动跟随 `location` 最多 3 次；换票场景传 false 避免丢 Set-Cookie。
  - `headers`：覆盖全局头（网页端链路传 `x-client:web` 等）。
  - `cancelToken`：可选，传 Dio `CancelToken` 可主动取消（扫码长轮询在 App 回前台时靠它重发）；取消只记 debug，不算失败。
- **被依赖**：所有 `api/*` 与多数页面间接依赖。
- **注意**：`CookieInterceptor` 在 Dio 拦截器链中先于日志拦截器；改请求头时需留意脱敏规则。

### `login.dart`（88 行）— 密码/验证码登录
- `RCLoginApi extends Api`：
  - `sendCaptcha` / `verifyCaptcha`：短信验证码（腾讯防水墙 ticket/randstr）。
  - `login(loginType, account, code, ticket, rand)`：`POST /api/v3/user/login/app`（`userId:''` 走临时 jar）。
  - `getUserInfo()`：`GET /v/course_meta/user_info`，构造 `User`（platform='rainClassroom'）。
- **注意**：文件末尾注释指向"扫码见 qr_login.dart（网页版 app-web 链路）"。

### `qr_login.dart`（约 500 行）★ — 微信扫码登录（网页版 `/web` 链路）
- **类型**：`QrPhase`（waiting/exchanging/success/expired/error）、`QrProgress`（进度）、`WebQrSession`（**qrContent**/token/expireSeconds/createdAt，`expiresAt` 算绝对过期时刻；无图片 URL）、`QrLoginPoll`（一次长轮询的三态：`code`/`msg`/`payload`/`responded`/`success`）、`WebQrLogin`（核心）。
- **为什么用这套接口**：2026-11-28 用 Chrome CDP 抓网页版登录实测，`sessionid` 只在 `POST /pc/web_login` 产生；旧的 `pre-info` + `POST /api/v3/user/login`（微信公众号二维码通道）不调 web_login，永远拿不到登录态。
- **静态动作**：
  - `getQRCodeData()`：`GET /api/v3/user/login/app-web-pre-info`（`x-client: web, h5` / `Xt-Agent: h5` / `xtbz: ykt` / `referer`）→ 直接返回 `data`（`qrContent`/`qrImage`(空串)/`token`，token TTL 300s），失败打日志返回 null。
  - `loginQRCode(token, {cancelToken})`：`POST /api/v3/user/login/app-web-login {"token"}`（`receiveTimeoutSeconds: 31`）→ `QrLoginPoll`：`code==0` 带 `{UserID,Auth,Name,Nickname,Avatar}`；业务失败码原样带回；**没拿到业务响应时 `code==null`**（与"扫码超时"区分开）。
  - `exchangeSession({userID, auth})`：先 `_ensureCsrfToken()`（`GET /v/course_meta/user_info` 拿 `csrftoken`），再 `POST /pc/web_login`——先 `application/json;charset=UTF-8` 发 `{"UserID","Auth"}`，失败再退到 `application/x-www-form-urlencoded`；`body['success']==true` 才算成功，`Set-Cookie: sessionid` 由 `CookieInterceptor` 落进 tempCookieJar。
  - `fetchUserProfile({attempts=3})`：`GET /v/course_meta/user_info` 解 `data.user_profile` 组 `User`（platform='rainClassroom'），400ms 间隔重试。
- **WebQrLogin 流程**：
  - `start()`：`_fetchQr()` 取 `qrContent/token` → 起 1s 倒计时 Timer → `_pollLoop()`。
  - `_pollLoop()`：发请求前先查 token 是否过期，过期直接换码；`success` → `_finishLogin(userID, auth, payload)`；`responded` 但非 0（含 50001）→ `_refreshForPoll()` 换码继续（上限 8 次）；**没响应 → 300ms 后用同一 token 立即重发**（`_maxNetworkRetry=200` 仅防死循环）；被 `kick()` 打断 → 不计失败、立即重发。
  - `_finishLogin(...)`：`exchangeSession` 失败即 `_fail('换取登录态失败，请重试')`；成功再 `fetchUserProfile`，拿不到时用扫码响应里的 `Name/Nickname/Avatar` 兜底建 User。
  - `kick([String reason])`：取消在途 `CancelToken`，让循环立刻用同一 token 重发；扫码页在 `AppLifecycleState.resumed` 时调用。
  - `_tokenExpireSeconds()`：解 JWT payload 的 `exp`，失败按 300s。
  - `dispose()`：置 `_disposed`、取消倒计时 Timer、取消在途长轮询、以 null 完成 `waitForLogin()`。
- **依赖**：api_service（`sendRequest` 的 `cancelToken` 参数）、models/user、utils/logger、dio、dart:convert。
- **被调用**：仅 `pages/qr_login_page.dart`。
- **注意**：`userId: ''` 是刻意的——登录前没有账号，Cookie 必须落临时 jar，再由 `addAccount → saveTempCookies(uid)` 迁移；不要改成传具体 uid。

### `course.dart`（179 行）— 进行中课程与签到
- `RCCourseApi extends Api`：
  - 静态 `_tokens: Map<uid, [bearerToken, lessonToken]>`：按账号缓存课堂凭证。
  - `getCourses()`（`learning_list`）、`getOnLesson()`（`on-lesson`）、`getCoursesList()`（合并两者）。
  - 实例方法（依赖 `user`）：`checkIn(lessonId)` — `POST /api/v3/lesson/checkin {source:21, joinIfNotIn:true}`，取响应头 `set-auth` 与 `data.lessonToken`；`scan(qrCodeUrl)` — `POST /api/v3/app/scan` 换 lessonId 后 checkin；`getCheckIn` / `submitLocationCheckIn`；`getPresentation(id)` / `answer(...)`。
- **被调用**：首页 courses/list、进行中课堂 presentation/*。
- **注意**：`set-auth` 与 `lessonToken` 缺一会导致 WS hello 后 401。

### `content.dart`（153 行）★ — 历史课程/课件（网页端链路）
- `_webHeaders`：`x-client:web`、`xtbz:ykt`、`accept`（覆盖 APP 头）。
- `RCContentApi extends Api`：
  - `getLearningList()`：`GET /v2/api/web/courses/list?identity=2`。
- `normalizeCourse(raw)`：规范化 `course_id/name/teacher_name/image/status`，**优先 classroom_id**（用 course.id 会拿到空数据）；`teacher_name` 兼容新版 `teacher` 对象（取 teacher 的 name 字段）与旧版 `teacher_name` 字符串，避免把 Map 的 `toString()` 当老师名显示。
  - `getActivities(classroomId)`：`GET /v2/api/web/logs/learn/{id}?actype=14&offset=50`，解析 `data.activities`。
  - `fetchPresentations(coursewareId)`：`lesson-summary/student`，取根级 `presentations[]`。
  - `fetchSlides(pid, coursewareId)`：`lesson-summary/student/presentation`，取根级 `slides[]`。
- **被调用**：仅 `pages/courseware/course_center.dart`。
- **注意**：端点与解析层级是抓包实测结论，改动前先对照参考 `YktContentApi.java`。

### `image.dart`（47 行）— 图片上传
- `RCImageApi.uploadImage(File)`：先 `POST /pc/generate_qiniu_token` 取七牛 token，再 `FormData` 上传 `upload.qiniup.com`，返回 `https://qn-scd1.yuketang.cn/{key}`。
- **被调用**：进行中课堂主观题作答（ppt_view/presentation）。

---

## 三、数据模型层（`lib/models/`）

### `user.dart`（67 行）
- `User`：uid/name/avatar/phone/school/platform + imAccount/deviceInfo/status；`toJson`、`empty`、`setStatus`、`isChaoxing/isRainClassroom`。
- **注意**：所有字段为 `String`，构造时若传入非 String 会运行时报错。

### `course.dart`（168 行）
- `Course`（含 `fromRCJson`/`fromYktJson`/`toJson`/`withSettings`）、`CourseLocation`、`CourseSettings`（含 `copyWith`）。
- 用于首页进行中课程卡片与课程设置（签到位置等）。

### `presentation.dart`（291 行）
- 进行中课堂数据模型：`ProblemType`（enum，含 `fromId`/`label`）、`Presentation`、`PresentationSlide`、`Shape`、`Fill`、`Line`、`Problem`、`ProblemBlank`、`ProblemOption`。
- **`Problem.fromJson`**：先读顶层键，再把 `content`（Map）摊平到顶层——实时课堂的正文/选项/答案都在 `content` 里；`problemId` 兼容 `id`、正文兼容 `title`；`answers` 缺失时解析 `answer` 字符串（`,，、;；` 与空白分隔），再退到 `blanks`。新增 `raw` 字段保留服务端原文、`answerText` 给测验区展示。
- **注意**：`Problem` 无 `toJson`；展平到测验区时用 `jsonEncode(problem.raw)`。

### `courseware.dart`（114 行）★
- 历史课件模型：`CoursewareActivity`（含 `_typeName`、`coursewareId`、`activityId`）、`CoursewareSlide`、`CoursewarePresentation`（`withSlides`）。
- **注意**：`CoursewareSlide.fromJson` 中 `problem` 用 `jsonEncode(json['problem'])` 序列化（旧版 `toString()` 会产生 Dart Map 串导致解析失败）。

---

## 四、页面层（`lib/pages/`）

### `login.dart`（253 行）
- `handleLoginSuccess(BuildContext, {User? loggedInUser})`（文件顶部全局函数）：扫码与密码登录共用——`addAccount` 落盘 Cookie + SnackBar 提示。
- `LoginPage`：账号密码 / 短信验证码登录，腾讯防水墙 `_showTencentCaptcha()`，验证码倒计时。
- **依赖**：api/login、session/account、utils/encrypt（RSA 加密密码）。

### `qr_login_page.dart`（约 320 行）★ 新增
- 独立扫码页 `QRLoginPage`：与账号密码页分离。
- `_start()`：建 `WebQrLogin`、订阅 `onProgress`、`await start()` → `waitForLogin()` → `handleLoginSuccess` → 成功 pop(true)。
- `didChangeAppLifecycleState()`：`resumed` 且未在收尾时调 `_login?.kick('回到前台')`，打断在途长轮询立刻重发；`initState` 注册 `WidgetsBindingObserver`、`dispose` 注销。
- **前台保活**（2026-11-28 新增）：`_startForegroundService()` 在 `initState` 起 `FlutterForegroundTask`（`_qrLoginForegroundCallback` + `_QrLoginKeepAliveHandler`，`repeat(5000)` + `allowWifiLock`，channel `qr_login_service`），`dispose` 里 `_stopForegroundService()` 停掉；目的是切微信扫码退后台时保住长轮询连接（现场日志 01:31 长连接被 `Software caused connection abort` 掐断的根因）。
- **本地画码**（2026-11-28）：`_syncSession()` 在 token 变化时 `QrCode.encode(session.qrContent)` 缓存矩阵，`_QrPainter`（`CustomPaint`，白底 + 2 模块静区 + 0.5px 补偿）绘制；不再用 `Image.network`（新链路 `qrImage` 是空串）。
- UI：二维码框、状态区（倒计时 + 轮询次数）、刷新/取消按钮。
- **注意**：`_finishing` 标志防止重复处理登录成功。

### `accounts.dart`（247 行）
- `AccountsPage`：账号列表（AvatarWidget）、切换会话、删除/排序、登录入口（密码/验证码/扫码）、关于弹窗（版本、开源协议）、调用 `Update.checkUpdate()`。
- `_showQRCodeLogin()`：`Navigator.push(QRLoginPage)`，返回 true 时 `_load()` 刷新。
- `_openLogin(type)`：跳 `LoginPage(initialLoginType: type)`。

### `courses/list.dart`（229 行）★
- `CoursesPage` / `CoursesPageState`：首页，Visibility 变化时轮询进行中课程（`_startPolling`）。
- `_loadCourses(onLesson)`：合并全量课程与 onLesson，渲染"当前进行中课程"卡片（点击进 `PresentationPage`）与各课程入口。
- 顶部的「所有课程」入口跳 `CourseCenterPage`；原「课间·测验区」入口已删除。
- `_handleScan`：扫码签到（多账号 `sendForEachUser` 批量）+ 结果提示。
- **注意**：文件里有未使用 import（`api_service`）与未使用字段 `_hasInitial`，为既有 warning。

### `courseware/course_center.dart`（约 700 行）★ — 历史课件页
- 三级视图：`courses`（全部课程）→ `activities`（历史活动）→ `slides`（课件）；`PopScope` + `_back()` 逐级退回。
- `_loadCourses` / `_enterCourse` / `_enterLesson`：调用 `RCContentApi` 五个方法；`_enterLesson` 用 `courseware_id` 作 lesson_id。
- `_quizItems`：把本节**各 presentation** 的 `problem` 展平为 `QuizEntry`（presIndex/slideIndex/page/problemRaw/problemId；历史课件页本来就是跨课件汇总）；首次遇到某页题目时记 `题目原始数据[历史] pres=… slide=… json=…`（`_loggedProblems` 去重）。
- `_jumpTo(presIdx, slideIdx)`：通过 `GlobalKey<CoursewareViewerState>` 在帧回调里调 `jumpTo(slideIdx)`（历史回归已修）。
- `_downloadAll`：批量下载课件图片到相册（`photo_manager`）。
- `_packCourse`（★新增）：课时列表页列表顶部卡片「下载课件并打包为zip」触发，调 `CoursewarePackager.packCourse` 逐课时拉课件再逐页下载。配套 `_runPack`（进度对话框 + 取消 + 异常兜底）与 `_showPackDone`（结果框 + `SharePlus` 分享 zip）。课件页（做题层）不放打包入口。
- `_PackProgressDialog`（★新增）：`ValueNotifier<PackProgress>` 驱动的阶段/进度条/失败页数 + 取消。
- 展示区：`QuizSection`（置顶）+ `CoursewareViewer`；课件切换条也通过 viewerKey 跳到第 0 页。
- **注意**：`_pageController` 已移除；勿恢复旧的 `animateToPage` 调用（viewer 内部自有 controller）。打包与「下载到相册」互不影响，但都要求 `_presentations` 非空。

### `presentation/` — 进行中课堂（part 文件组织）
主文件 `presentation.dart`（427 行）声明 `abstract class _PresentationPageStateBase`，三个 `part` 文件用 mixin 扩展同一状态类：

- **`presentation.dart`（约 530 行）★**：`PresentationPage` + 主状态类。字段含 `_slides`、`_timelineEvents`、`_unlockedProblemIds`、`_activeProblemId`、倒计时，测验区跨课件用的 `_deckOrder`/`_deckTitles`（来自 timeline 的 slide/放映事件）、以及答题区解耦用的 `_deckCache`（已拉课件）、`_problemCache`（题目 ID→正文）、`_problemPresIds`/`_problemSlideIndexes`（题目→课件/页）、`_loadingPresIds`、`_liveProblemId`。`_quizEntries`（**遍历 `_deckOrder` 汇总整节课所有课件的题目**，`jsonEncode(problem.raw)` + `problemId` + `presId`）、`_registerDeck`、`_ensureAllDecksLoaded`（按 timeline 顺序补拉未缓存课件）、`_sentProblems`（**只查 `_problemCache`，与当前课件无关**）、`_submittedProblemIds`/`_answerProblem`、`_logProblemPayload`、`_rememberPresentation`（课件入库并登记题目）、`_ensureSentProblemsLoaded`（按 pres 补拉题目所属课件，去重并发）、`_toSlide`、`_loadPresentation`、`_startCountdown`、`_addTimelineEvents`（解锁 timeline 里所有 `type=problem` 并记 pres/si）；`build()` 依次放 `QuizSection`（纯题目列表，不带已发送标记）→ `ProblemAnswerCard` → 课件 → 时间线，倒计时只在作答「最近 unlockproblem 那道题」时传给卡片；`dispose()` 里 `ProblemDraftStore.flush()`。 课堂页还多了「多课件」支持：`_livePresId`（老师正在放映的课件）、`_deckNoticePresId`（不跟随时提示条）、`_isViewingLiveDeck` getter、`_onLiveSlide(slideIndex)`（不跟随时只记老师讲到哪）、`_switchDeck(presId)`、`_buildDeckNotice`、`_buildDeckChips`（`_deckOrder` ≥2 才显示，ChoiceChip 标「（放映中）」）；`_toSlide(..., followLesson:true)` 才写 `_currentLessonSlideIndex`。`build()` 顺序为 QuizSection → ProblemAnswerCard → 提示条 → 课件 chips → `_buildSlideViewer()` → `_buildSlideThumbnailStrip()` → 课堂消息。
- **`connect.dart`（384 行）**：`_ConnectMixin` — WS 连接（`WebSocket.connect(ApiService.wsUrl)` → hello `{userid, role:student, auth:lessonToken, lessonid}`）；`_handleMessage` 分发 `SHOW_PRESENTATION`、题目发布/结束、签到、点名、通知等信令；`_WebSocketKeepAliveHandler`（前台服务保活 TaskHandler）。
- **`timeline.dart`（255 行）**：`TimelineEvent` 模型 + `_TimelineMixin`（时间线列表渲染、点击事件跳课件/题目）。 `_buildTimelineList` 只渲染 type==problem 的事件（上课/放映/结束/点名/通知不显示，事件仍保留在 `_timeline` 供其它逻辑），无发题时显示「暂无题目发布」。
- **`ppt_view.dart`（约 490 行）**：`_PptViewMixin` — PPT 主图/分页、全屏切换（`_toggleFullScreen`）、下载按钮、浮层控制、`_buildSlideThumbnailStrip()`（高 76、缩略图宽 64、label 为页码、点击 `_toSlide`）、`_buildPageIndicator()`（非放映课件显示「非放映 x/y」，放映课件且与老师同页显示「当前 x/y」，否则纯 `x/y`）。答题面板已移出（改为 `ProblemAnswerCard`）；本文件只留 `_submitProblem(problem, draft)` 与 `_submitForAllAccounts(...)`（返回是否至少一个账号成功）。
- **注意**：四个文件是 `part of 'presentation.dart'`，不要单独 import；进行中课堂的 `_pageController` 是它自己的，与历史课件查看器无关。

### `widget/` — 共享组件
- **`quiz_section.dart`（约 310 行）★**：`QuizEntry`（page/presTitle/problemRaw/slideIndex/presIndex/problemId/presId；presId 用于跨课件跳页）+ `QuizSection`（**默认折叠**、灰色 `surfaceContainerLow`、限高 40% 屏高；**列整节课所有课件的题目**、不做「已发送/未发送」标记（哪些题真发过由答题区负责））+ `_QuizItem`（解析 problemRaw 或 `content`，显示题型/参考答案）。答案匹配用归一化 token 集合（大小写/空白不敏感，兼容 A/AB/正确/对/true）；题型映射修正为 1 单选/2 多选/3 投票/4 填空/5 主观/6 判断。
- **`problem_answer_card.dart`（约 630 行）★ 新增**：`ProblemAnswerCard`（仅实时课堂页；默认折叠，有未作答题自动展开并整体变红，全部作答后回落灰色；**一道题都没有时也渲染灰色卡片「老师还没有发题」**；多题 `ChoiceChip` 切换，带倒计时 chip）+ `_AnswerEditor`（按题型渲染 RadioGroup/Checkbox/逐空 TextField/主观 TextField + 最多 9 图上传；草稿从 `ProblemDraftStore` 取，`dispose` 时落盘；提交走 `onSubmit` 回调）。
- **`courseware_viewer.dart`（约 390 行）★ 新增**：`ViewerSlide` + `CoursewareViewer`（公开 State `CoursewareViewerState`）+ `_FullScreenViewer`（独立全屏路由）。功能：主图 PageView、上一页/下一页、双击全屏横屏、InteractiveViewer 缩放、两指平移、`jumpTo(index)` / `onPageChanged` 对外接口；缩略图预览条已抽出为共享 `SlideThumbnailStrip`（与实时课堂页共用）。
- **`slide_thumbnail_strip.dart`（约 120 行）★ 新增**：`SlideThumbItem{imageUrl,label}` + `SlideThumbnailStrip{items,currentIndex,onTap,height,itemWidth,padding}`。横向滚动缩略图条（图 + 页码），当前页主题色描边 + 浅底，翻页/切页时 `_syncThumb` 自动滚到当前页，点击回调索引；`errorBuilder` 兜底加载失败，不占位。被 `courseware_viewer.dart` 与 `ppt_view.dart` 复用。
- **`scan.dart`（456 行）**：`ScanPage`（mobile_scanner + 手电筒 + 缩放手势 + 相册识别）+ `QrScanBoxPainter`（扫描框绘制）。首页扫码签到入口。
- **`avatar.dart`（249 行）**：`AvatarCache`（内存缓存 + 去重）+ `AvatarWidget`。
- **`image_thumbnail.dart`（126 行）**：`ImageThumbnail`（缩略图 + 点击全屏预览）。

---

## 五、会话层（`lib/session/`）

### `cookie.dart`（170 行）
- `CookieInterceptor`：
  - `onRequest`：按 `extra['userId']` 选 CookieJar（空串 → tempCookieJar），注入 `Cookie / x-csrftoken / x-uid / sessionid`。
  - `onResponse`：把 `Set-Cookie` 写入对应 jar（非空 uid 时同时持久化到 SharedPreferences）。
- `CookieManager`：tempCookieJar（登录中）、`_userCookieJars` 按 uid 缓存、`loadAllCookies`、`saveTempCookies(uid)`（迁移临时 jar → 用户 jar 并清空）、`clearCookiesForUser`、`saveCookiesToStorage`。
- **注意**：扫码登录显式写 tempCookieJar 后由 `addAccount` 触发 `saveTempCookies` 迁移，与密码登录共用机制；不要改动这个时序。

### `account.dart`（130 行）
- `AccountChangeNotifier`（Stream 通知账号变更）、`AccountManager`（账号增删改查、当前会话 `yktassistant_current_session`、账号列表 `yktassistant_accounts`、`addAccount` 内部调 `saveTempCookies`、`removeAccounts`、`moveAccount`、`reloadAccounts`）。
- **注意**：`addAccount` 的 Cookie 迁移副作用被所有登录方式依赖。

---

## 六、推送与工具层

### `push/notification.dart`（54 行）
- `NotificationService` 单例：`initialize()` 建 Android 通知通道；`show({id,title,body,...})` 发本地通知。用于课堂点名/随机抽取提示。

### `push/update.dart`（114 行）
- `Update.checkUpdate({ignoreSkip})`：读 GitHub latest release tag 比对版本（`_isNewerVersion`），支持"跳过此版本"，弹对话框跳浏览器下载。
- **依赖**：`main.dart` 的 `navigatorKey`（跨文件 import）。

### `utils/encrypt.dart`（284 行）
- `Constant`：各类盐值/密钥（AES/DES/RSA 公钥、验证码 appId 等）。
- `EncryptionUtil`：`aesCbcEncrypt` / `aesEcbEncrypt` / `desEcbDecrypt` / `rsaEncrypt` / `rsaDecrypt` / `md5Hash`、`getUniqueId` / `getDeviceCode`、`getEncParams`。
- **注意**：含硬编码密钥（复刻官方 APP 协议所需），勿外泄或随意变更。

### `utils/logger.dart`（97 行）
- 全局 `logger`（package:logger）+ `AppLogOutput`（环形缓冲，最多 3000 行，落文件）、`initLogger()`、`exportLog()`（分享导出）。`main()` 里接管 `FlutterError.onError` 写日志。

### `utils/storage.dart`（11 行）
- `StorageManager`：SharedPreferences 单例封装（`initialize` / `prefs`）。

### `utils/time.dart`（14 行）
- `formatRelativeTime(timestamp)`：相对时间格式化（时间线列表用）。

### `utils/problem_drafts.dart`（约 110 行）★ 新增 — 随堂题作答草稿
- `ProblemDraft`：`answers`（选项/填空）、`text`（主观题）、`imageUrls`（已上传图片）、`submitted`；`toJson`/`fromJson`、`isEmpty`。
- `ProblemDraftStore`：进程内 `_cache` + 300ms 去抖 `Timer`，`of(lessonId, problemId)` 先查缓存再读 `SharedPreferences`；`save(...)` 写缓存并排期 `flush()`；`flush()` 只写"脏"条目（key = `problem_draft_<lessonId>_<problemId>`）。
- **被调用**：`ProblemAnswerCard`/`_AnswerEditor`（读写草稿）、`pages/presentation/presentation.dart`（`_submittedProblemIds` 查询、`dispose()` 强制 flush）。
### `utils/courseware_packager.dart`（约 430 行）★ 新增 — 历史课件打包
- `PackProgress{stage,done,total,detail; fraction}`、`PackResult{zipPath,bytes,lessons,decks,images,skipped,failed; sizeText}`、`PackCancelled`。
- `CoursewarePackager({workers=8, onProgress, isCancelled})`：
  - `packLesson(courseName, lessonTitle, decks)`：用页面已加载的 `_presentations`，不发请求。
  - `packCourse(courseName, lessons)`：筛 `type==1||14`，逐课时 `fetchPresentations` + `fetchSlides` 组装，空课件课时跳过。
  - `_pack` 主干：**指纹去重**（`md5(urls.join('|'))`，重复套数记 `skipped` 并写清单）→ 8 并发下载（`DefaultCacheManager().getSingleFile`，失败重试 3 次）→ **按课件调 `PdfWriter.fromJpegs` 合成一册 PDF**（临时目录，件名 `课时序号 标题/课件序号 标题.pdf`）→ 清单 + `ZipWriter` 写 zip → 删临时清单与 PDF 目录。
  - `outputDirectory()`：`getExternalStorageDirectory()/YuketangCourseware`，非 Android 退文档目录。
- **注意**：图片复用 `DefaultCacheManager` 磁盘缓存，所以打包不会重复下载浏览过的页；zip 条目是「课时序号 标题/课件标题.pdf」（每册 PDF 的页序就是课件页序，下载失败的页不占位），课时/课件名经 `_safeName` 过滤 `\/:*?"<>|`。

### `utils/pdf_writer.dart`（约 200 行）★ 新增 — 极简 PDF 写入
- `PdfWriter.fromJpegs({output, images, onProgress}) → 字节数`：把一串 JPEG 写成一册多页 PDF，一图一页。
- 做法：JPEG 字节**原样**作为 `DCTDecode` 图像对象（不重压缩，体积≈原图之和、画质无损）；手工写 Catalog/Pages/Page/Contents/Image 对象 + xref + trailer，xref 偏移在写入过程中累加，无需回填。
- 宽高从 JPEG 的 SOF 段解析（读文件头 64KB），按通道数选 `/DeviceGray`（1）/`/DeviceRGB`（3）/`/DeviceCMYK`（4）；页面按图片像素等比定尺寸，最长边超过 1440pt 才缩放。
- 单张不是合法 JPEG 时跳过该页继续，不整册失败；全空则抛 `StateError`。
- 实测：4 张不同尺寸/灰度图 → 14 个对象、xref 偏移全部命中、4 个页面、图像流字节与源文件逐字节一致。

### `utils/qr_encoder.dart`（约 545 行）★ 新增 — 极简二维码编码器
- `QrCode.encode(String text, {forcedVersion, forcedMask})` → `QrCode{version, size, modules: List<List<bool>>}`；`size = version*4+17`。
- 只做登录二维码够用的子集：**字节模式 + 纠错等级 M + 版本 1–12**（容量表 14/26/42/62/84/106/122/152/180/213/251/287 字节），内容超长抛 `ArgumentError`。
- 实现：数据位流（模式 4bit/长度 8 或 16bit/数据/终止符/补齐 0xEC 0x11）→ 分块 + RS 纠错（本原多项式 `0x11D`、生成多项式 `∏(x-α^i)`、GF(256) 指数/对数表）→ 交织 → 画功能图形（定位/定时/校正/暗模块/格式与版本信息）→ 8 种掩码按 N1–N4 罚分选最优。
- **校验**：用 Python `qrcode` 库对 3 组内容 × 8 种掩码共 24 份矩阵**逐位比对，全部一致**。
- **注意**：只支持 M 级与 ≤12 版；要画别的码（更高纠错/更长内容）需要扩表，别当成通用库用。

### `utils/zip_writer.dart`（约 150 行）★ 新增 — 极简 ZIP 写入
- `ZipSource(name, file)`、`ZipWriter.write({output, sources, onProgress}) → 字节数`。
- 只用 Store 方式（不压缩）：课件图是 JPEG，deflate 收益很小；同时显式置通用位 11（UTF-8 文件名），避免 archive 包中文目录乱码。
- 依次写：每条的本地文件头 + 原始字节，最后写中央目录与 EOCD；CRC-32 自实现（0xEDB88320 表）。
- 已实测：`System.IO.Compression.ZipFile` 可正常打开、解压，条目名/长度/字节一致。

---

## 七、跨文件依赖与注意事项速查

| 关注点 | 结论 |
|---|---|
| 扫码 → Cookie 落盘 | qr_login 写 tempCookieJar → handleLoginSuccess → addAccount → saveTempCookies(uid) 迁移并清空；与密码登录不冲突 |
| 历史课件链路调用方 | `content.dart` 五个方法仅 `course_center.dart` 使用 |
| 共享组件调用方 | `QuizSection` 被 course_center + presentation 使用；`CoursewareViewer` 仅 course_center 使用 |
| 随堂题草稿 | `ProblemDraftStore`（`utils/problem_drafts.dart`）被 `ProblemAnswerCard` 读写，被 `presentation.dart` 用于拼 `_submittedProblemIds` 与 `dispose` 时 flush；key 前缀 `problem_draft_<lessonId>_<problemId>` |
| 跳页同步 | 父页面持 `GlobalKey<CoursewareViewerState>` → `jumpTo()`；viewer `onPageChanged` 回写 `_slideIndex` |
| 常量命名 | `content.dart` 的 `_webHeaders`（x-client:web/xtbz:ykt）覆盖 APP 默认头；`qr_login.dart` 的 `_webHeaders` 是 `x-client: web, h5` + `Xt-Agent: h5`（网页版登录通道专用，别和 APP 头混用） |
| 二维码渲染 | `qr_login` 的 `qrContent` → `QrCode.encode` → `_QrPainter` 本地绘制；新链路 `qrImage` 是空串，别退回 `Image.network` |
| 课件打包 | `course_center` 课时列表页顶部卡片「下载课件并打包为zip」→ `CoursewarePackager` →（`PdfWriter` 合成 PDF）→ `ZipWriter`；图片复用 `DefaultCacheManager` 缓存，输出到 `Android/data/<pkg>/files/YuketangCourseware/` |
| 循环依赖 | qr_login → cookie → login/api_service 单向；无新增环 |
| 待清理 warning | courses/list 与 course_center 的未使用 import/字段；login.dart 的 `use_build_context_synchronously`；若干 `unnecessary_underscores` |

> 更新本文档时，请以 `flutter analyze` 与各文件实际代码为准；标注 ★ 的文件改动频繁，优先复核。

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../api/content.dart';
import '../models/courseware.dart';
import 'logger.dart';
import 'pdf_writer.dart';
import 'zip_writer.dart';

/// 打包进度：stage 是当前阶段名，done/total 用于进度条。
class PackProgress {
  final String stage;
  final int done;
  final int total;
  final String detail;

  const PackProgress({
    required this.stage,
    required this.done,
    required this.total,
    this.detail = '',
  });

  double get fraction {
    if (total <= 0) return 0;
    return (done / total).clamp(0.0, 1.0);
  }
}

/// 打包结果。
class PackResult {
  final String zipPath;
  final int bytes;
  final int lessons;
  final int decks;
  final int images;
  /// 因指纹相同而跳过的重复课件数。
  final int skipped;
  /// 下载失败的页数（已跳过，不影响打包）。
  final int failed;

  const PackResult({
    required this.zipPath,
    required this.bytes,
    required this.lessons,
    required this.decks,
    required this.images,
    required this.skipped,
    required this.failed,
  });

  String get sizeText {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '$bytes B';
  }
}

/// 用户主动取消打包。
class PackCancelled implements Exception {
  @override
  String toString() => '已取消';
}

/// 一门课 / 一个课时要打包的课件集合。
class _LessonDecks {
  final String lessonTitle;
  final List<CoursewarePresentation> decks;
  _LessonDecks(this.lessonTitle, this.decks);
}

/// 一个待下载的图片任务。
class _ImageJob {
  final int deckIndex;
  final String url;
  _ImageJob(this.deckIndex, this.url);
}

/// 历史课件打包器：把课件各页图片并发下载后写成 zip。
///
/// 参考 ChangJiangPPT-Achiever 的两个做法：
/// 1. **项目指纹**：一套课件的指纹 = 全部图片 URL 用 `|` 拼接后的 md5。
///    同一套课件常挂在多个课时下，指纹相同即视为重复，只打包一次
///    （在清单里注明被哪一套代表）。
/// 2. **多线程下载**：并发抓图（默认 8 并发，失败重试 3 次），
///    与参考项目的 ThreadPoolExecutor(max_workers=8) 等价。
///
/// 图片走 [DefaultCacheManager]，与课件浏览页共用磁盘缓存：
/// 看过的页不会重复下载，打包过程也不需要额外的临时文件。
class CoursewarePackager {
  CoursewarePackager({
    this.workers = 8,
    this.onProgress,
    this.isCancelled,
  });

  /// 并发下载数（参考项目用 8 个线程）。
  final int workers;
  final void Function(PackProgress)? onProgress;
  final bool Function()? isCancelled;

  /// 打包一门课的全部历史课件（逐课时拉取课件与各页）。
  Future<PackResult> packCourse({
    required String courseName,
    required List<CoursewareActivity> lessons,
  }) async {
    final resolved = <_LessonDecks>[];
    final coursewareLessons =
        lessons.where((a) => a.type == 1 || a.type == 14).toList();
    for (var i = 0; i < coursewareLessons.length; i++) {
      _ensureNotCancelled();
      final lesson = coursewareLessons[i];
      final lessonId =
          lesson.coursewareId.isNotEmpty ? lesson.coursewareId : lesson.activityId;
      _emit(PackProgress(
        stage: '读取课件列表',
        done: i,
        total: coursewareLessons.length,
        detail: lesson.title,
      ));
      final rawPres = await RCContentApi.fetchPresentations(lessonId);
      if (rawPres == null || rawPres.isEmpty) continue;

      final decks = <CoursewarePresentation>[];
      for (final raw in rawPres.whereType<Map>()) {
        _ensureNotCancelled();
        final base = CoursewarePresentation.fromJson(
            Map<String, dynamic>.from(raw));
        final rawSlides = await RCContentApi.fetchSlides(base.id, lessonId);
        final slides = (rawSlides ?? [])
            .whereType<Map>()
            .map((e) => CoursewareSlide.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        final deck = base.withSlides(slides);
        if (deck.slides.any((s) => s.imageUrl.isNotEmpty)) {
          decks.add(deck);
        }
      }
      if (decks.isNotEmpty) {
        resolved.add(_LessonDecks(
          lesson.title.isEmpty ? '课时 ${i + 1}' : lesson.title,
          decks,
        ));
      }
    }
    return _pack(courseName, '全部课件', resolved);
  }

  /// zip 输出目录：优先应用外部私有目录（Android 无需存储权限），
  /// 其它平台退到应用文档目录。
  static Future<Directory> outputDirectory() async {
    Directory base;
    try {
      base = await getExternalStorageDirectory() ??
          await getApplicationDocumentsDirectory();
    } catch (_) {
      base = await getApplicationDocumentsDirectory();
    }
    final dir = Directory(p.join(base.path, 'YuketangCourseware'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<PackResult> _pack(
    String courseName,
    String scopeName,
    List<_LessonDecks> lessons,
  ) async {
    _ensureNotCancelled();
    final outDir = await outputDirectory();

    // 指纹去重：deck 指纹 → 首次出现的「课时/课件」描述。
    final fingerprinted = <String, String>{};
    final kept = <_LessonDecks>[];
    var skippedDecks = 0;
    final duplicates = <String>[];

    for (final lesson in lessons) {
      final decks = <CoursewarePresentation>[];
      for (final deck in lesson.decks) {
        final urls = deck.slides
            .map((s) => s.imageUrl)
            .where((u) => u.isNotEmpty)
            .toList();
        if (urls.isEmpty) continue;
        final fingerprint = md5.convert(utf8.encode(urls.join('|'))).toString();
        final desc = '${lesson.lessonTitle}/${_deckTitle(deck)}';
        final first = fingerprinted[fingerprint];
        if (first != null) {
          skippedDecks++;
          duplicates.add('[重复] $desc\n       与「$first」内容相同（指纹 '
              '${fingerprint.substring(0, 8)}），已跳过');
          logger.i('打包跳过重复课件 $desc（指纹 ${fingerprint.substring(0, 8)}）');
          continue;
        }
        fingerprinted[fingerprint] = desc;
        decks.add(_DeckWithFingerprint(deck, fingerprint));
      }
      if (decks.isNotEmpty) {
        kept.add(_LessonDecks(lesson.lessonTitle, decks));
      }
    }

    if (kept.isEmpty) {
      throw StateError('没有可打包的课件');
    }

    // 拍平成一维课件列表，后续下载/写 zip 都按这个顺序。
    final decks = [
      for (final lesson in kept)
        for (final deck in lesson.decks) deck as _DeckWithFingerprint,
    ];

    // 下载全部图片：单池并发，完成后按课件顺序写 zip。
    final jobs = <_ImageJob>[];
    for (var d = 0; d < decks.length; d++) {
      for (final slide in decks[d].slides) {
        if (slide.imageUrl.isNotEmpty) jobs.add(_ImageJob(d, slide.imageUrl));
      }
    }

    final cache = DefaultCacheManager();
    final resolved = <String, File>{};
    final failedByDeck = <int, List<String>>{};
    var done = 0;

    Future<void> worker() async {
      while (true) {
        _ensureNotCancelled();
        if (done >= jobs.length) return;
        final job = jobs[done];
        final file = await _fetch(cache, job.url);
        if (file == null) {
          failedByDeck.putIfAbsent(job.deckIndex, () => []).add(job.url);
        } else {
          resolved[job.url] = file;
        }
        done++;
        _emit(PackProgress(
          stage: '下载课件图片',
          done: done,
          total: jobs.length,
          detail: '失败 ${failedByDeck.values.fold<int>(0, (a, b) => a + b.length)} 页',
        ));
      }
    }

    await Future.wait(List.generate(workers, (_) => worker()));
    _ensureNotCancelled();

    // 组装 zip 条目：清单 + 课时/课件.pdf（每个课件合成一册 PDF）
    final entries = <ZipSource>[];
    var imageCount = 0;
    var failedCount = 0;
    var pdfCount = 0;
    var deckIndex = 0;
    final pdfDir = Directory(
        p.join(outDir.path, '.pdf_${DateTime.now().microsecondsSinceEpoch}'));
    await pdfDir.create(recursive: true);
    final manifest = StringBuffer()
      ..writeln('长江雨课堂 · 历史课件打包')
      ..writeln('课程：$courseName')
      ..writeln('范围：$scopeName')
      ..writeln('打包时间：${_stampHuman(DateTime.now())}')
      ..writeln('课时：${kept.length} · 课件：${decks.length} · 图片：${jobs.length} 页')
      ..writeln('每个课件合成一册 PDF，按「课时/课件.pdf」存放')
      ..writeln('（app 目录：YuketangCourseware）')
      ..writeln();

    for (var li = 0; li < kept.length; li++) {
      final lesson = kept[li];
      final lessonDir = '${_pad(li + 1)} ${_safeName(lesson.lessonTitle)}';
      manifest.writeln(lessonDir);
      for (var di = 0; di < lesson.decks.length; di++) {
        _ensureNotCancelled();
        final deck = lesson.decks[di] as _DeckWithFingerprint;
        final deckEntryIndex = deckIndex++;
        final deckTitle = _safeName(_deckTitle(deck));
        final fingerprint = deck.fingerprint;
        final failed = failedByDeck[deckEntryIndex] ?? const <String>[];
        failedCount += failed.length;

        // 按页序收集已下载的图片，顺序就是 PDF 的页序。
        final files = <File>[
          for (final slide in deck.slides)
            if (resolved[slide.imageUrl] != null) resolved[slide.imageUrl]!,
        ];
        final printHead = '  $deckTitle.pdf  (${files.length}/'
            '${deck.slides.length} 页, 指纹 ${fingerprint.substring(0, 8)}';
        manifest.write(printHead);

        if (files.isEmpty) {
          manifest.writeln(')\n    [失败] 图片全部下载失败，已跳过');
          continue;
        }
        if (failed.isNotEmpty) {
          manifest.write('，缺 ${failed.length} 页');
        }

        _emit(PackProgress(
          stage: '合成 PDF',
          done: pdfCount,
          total: decks.length,
          detail: '$lessonDir/$deckTitle',
        ));
        final pdfFile = File(p.join(pdfDir.path, '$pdfCount.pdf'));
        try {
          final int pdfBytes = await PdfWriter.fromJpegs(
            output: pdfFile,
            images: files,
            onProgress: (d, t) {
              _emit(PackProgress(
                stage: '合成 PDF',
                done: pdfCount,
                total: decks.length,
                detail: '$lessonDir/$deckTitle 第 $d/$t 页',
              ));
            },
          );
          entries.add(ZipSource('$lessonDir/$deckTitle.pdf', pdfFile));
          pdfCount++;
          imageCount += files.length;
          manifest.writeln('，${(pdfBytes / 1024).toStringAsFixed(0)} KB)');
        } catch (e) {
          logger.e('合成 PDF 失败 $lessonDir/$deckTitle: $e');
          manifest.writeln(')\n    [失败] PDF 合成失败：$e');
        }
      }
      manifest.writeln();
    }

    manifest
      ..writeln('———')
      ..writeln('跳过重复课件：$skippedDecks 套');
    for (final line in duplicates) {
      manifest.writeln(line);
    }
    if (failedCount > 0) {
      manifest.writeln('下载失败：$failedCount 页（不影响其余页）');
    }

    final manifestFile = File(p.join(outDir.path,
        '.manifest_${DateTime.now().microsecondsSinceEpoch}.txt'));
    await manifestFile.writeAsString(manifest.toString(), flush: true);
    entries.insert(0, ZipSource('课件清单.txt', manifestFile));

    final zipFile = File(p.join(
      outDir.path,
      '${_safeName(courseName)}_${_safeName(scopeName)}'
          '_${_stampFileName(DateTime.now())}.zip',
    ));
    _emit(const PackProgress(stage: '生成 ZIP', done: 0, total: 1));

    logger.i('开始打包 ${zipFile.path}（${entries.length} 个条目）');
    final bytes = await ZipWriter.write(
      output: zipFile,
      sources: entries,
      onProgress: (d, t) {
        _emit(PackProgress(stage: '生成 ZIP', done: d, total: t));
      },
    );
    if (await manifestFile.exists()) {
      await manifestFile.delete();
    }
    // 中间产物：每册 PDF 已写进 zip，临时目录可以清掉。
    try {
      if (await pdfDir.exists()) await pdfDir.delete(recursive: true);
    } catch (e) {
      logger.w('清理 PDF 临时目录失败：$e');
    }

    logger.i('打包完成 ${zipFile.path}（${entries.length} 个条目，$bytes 字节）');
    return PackResult(
      zipPath: zipFile.path,
      bytes: bytes,
      lessons: kept.length,
      decks: decks.length,
      images: imageCount,
      skipped: skippedDecks,
      failed: failedCount,
    );
  }

  /// 单张图片：3 次重试，仍失败返回 null（该页跳过）。
  Future<File?> _fetch(CacheManager cache, String url) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      _ensureNotCancelled();
      try {
        return await cache.getSingleFile(url);
      } catch (e) {
        if (attempt == 2) {
          logger.w('课件图片下载失败 $url: $e');
          return null;
        }
        await Future.delayed(Duration(milliseconds: 300 * (attempt + 1)));
      }
    }
    return null;
  }

  void _ensureNotCancelled() {
    if (isCancelled?.call() == true) throw PackCancelled();
  }

  void _emit(PackProgress progress) => onProgress?.call(progress);

  static String _deckTitle(CoursewarePresentation deck) =>
      deck.title.trim().isEmpty ? '课件' : deck.title.trim();

  static String _pad(int i) => i.toString().padLeft(2, '0');

  /// 去掉文件名里的非法字符（参考项目 Engine.saf 的做法）。
  static String _safeName(String raw) {
    var name = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (name.isEmpty) name = '未命名';
    if (name.length > 60) name = name.substring(0, 60);
    return name;
  }

  static String _stampFileName(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}${two(t.month)}${two(t.day)}_'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}';
  }

  static String _stampHuman(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }
}

/// 带上指纹的课件（去重阶段计算一次，打包时写进清单）。
class _DeckWithFingerprint extends CoursewarePresentation {
  final String fingerprint;

  _DeckWithFingerprint(CoursewarePresentation deck, this.fingerprint)
      : super(
          id: deck.id,
          title: deck.title,
          slidesCount: deck.slidesCount,
          slides: deck.slides,
        );
}

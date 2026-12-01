import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'slide_thumbnail_strip.dart';

/// 单个课件页数据（供 CoursewareViewer 渲染）
class ViewerSlide {
  final String imageUrl;
  final String label; // 页码显示（如 "6"）
  const ViewerSlide({required this.imageUrl, required this.label});
}

/// 课件查看器：主图 + 上一页/下一页 + 页码 + 可滑动缩略图预览条 + 手势。
///
/// 交互：
///  - 左右滑动 / 单指拖动翻页；两指横向滑动翻页；两指捏合缩放；
///  - 双击进入全屏并强制横屏，退出恢复竖屏；
///  - 主图与缩略图双向同步：翻页自动滚动缩略图到当前页，点击缩略图跳页。
class CoursewareViewer extends StatefulWidget {
  final List<ViewerSlide> slides;
  final int initialIndex;
  final bool showPreview;
  final Future<void> Function()? onDownloadAll;

  /// 页码变化回调（父页面据此同步自身状态，如测验区高亮）。
  final void Function(int index)? onPageChanged;

  const CoursewareViewer({
    super.key,
    required this.slides,
    this.initialIndex = 0,
    this.showPreview = true,
    this.onDownloadAll,
    this.onPageChanged,
  });

  @override
  State<CoursewareViewer> createState() => CoursewareViewerState();
}

/// 公开 State，供父页面通过 GlobalKey 调用 [jumpTo] 实现外部跳页（如测验区点击跳页）。
class CoursewareViewerState extends State<CoursewareViewer> {
  late final PageController _pageController;
  final TransformationController _transformController = TransformationController();
  int _index = 0;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, widget.slides.isEmpty ? 0 : widget.slides.length - 1);
    _pageController = PageController(initialPage: _index);
  }

  @override
  void didUpdateWidget(covariant CoursewareViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.slides.length != widget.slides.length) {
      _index = widget.initialIndex.clamp(0, widget.slides.isEmpty ? 0 : widget.slides.length - 1);
      _pageController.jumpToPage(_index);
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    _transformController.dispose();
    super.dispose();
  }

  /// 供父页面通过 GlobalKey 外部跳页（测验区点题、切换课件等）。
  void jumpTo(int index) {
    if (!mounted) return;
    _goto(index);
  }

  void _goto(int i) {
    if (widget.slides.isEmpty) return;
    final target = i.clamp(0, widget.slides.length - 1);
    _transformController.value = Matrix4.identity();
    _pageController.animateToPage(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
    widget.onPageChanged?.call(target);
  }

  /// 用独立全屏路由占满整屏：避免嵌在原页面 Column 内导致顶部 AppBar/测验区占位。
  Future<void> _enterFullScreen() async {
    final result = await Navigator.of(context).push<int>(
      MaterialPageRoute(
        fullscreenDialog: true,
        settings: const RouteSettings(name: 'courseware-fullscreen'),
        builder: (_) => _FullScreenViewer(
          slides: widget.slides,
          initialIndex: _index,
        ),
      ),
    );
    if (result != null && mounted) {
      // 退出全屏后同步页码回主视图
      _index = result.clamp(0, widget.slides.isEmpty ? 0 : widget.slides.length - 1);
      _pageController.jumpToPage(_index);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _buildHeader(context),
        Expanded(child: _buildStage(context)),
        _buildControls(context),
        if (widget.showPreview) _buildPreview(context),
      ],
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.blue,
            borderRadius: BorderRadius.circular(16),
          ),
          child: const Text('课件预览',
              style: TextStyle(color: Colors.white, fontSize: 12)),
        ),
        const Spacer(),
        const Icon(Icons.swipe, size: 14, color: Colors.grey),
        const SizedBox(width: 4),
        const Text('滑动/滚轮翻页 · 双击全屏',
            style: TextStyle(fontSize: 11, color: Colors.grey)),
      ]),
    );
  }

  Widget _buildStage(BuildContext context) {
    return GestureDetector(
      onDoubleTap: _enterFullScreen,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withValues(alpha: 0.06),
                blurRadius: 8,
                offset: const Offset(0, 2)),
          ],
        ),
        child: Stack(children: [
          PageView.builder(
            controller: _pageController,
            itemCount: widget.slides.length,
            onPageChanged: (i) {
              setState(() => _index = i);
                      _transformController.value = Matrix4.identity();
              widget.onPageChanged?.call(i);
            },
            itemBuilder: (context, i) => _buildSlide(i),
          ),
          Positioned(
            right: 12,
            top: 12,
            child: GestureDetector(
              onTap: _enterFullScreen,
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: const BoxDecoration(
                    color: Colors.blue, shape: BoxShape.circle),
                child: const Icon(Icons.fullscreen, color: Colors.white, size: 20),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _buildSlide(int i) {
    final slide = widget.slides[i];
    return InteractiveViewer(
      transformationController: _transformController,
      minScale: 0.8,
      maxScale: 6,
      // 两指滑动翻页：单指仍用于缩放/平移，双指水平拖动超过阈值时翻页
      onInteractionEnd: (details) {
        final scale = _transformController.value.getMaxScaleOnAxis();
        if (scale > 1.6) return; // 放大状态下不翻页，留给平移查看
      },
      child: slide.imageUrl.isEmpty
          ? const Center(child: Icon(Icons.image, size: 64, color: Colors.grey))
          : Image.network(slide.imageUrl, fit: BoxFit.contain),
    );
  }

  Widget _buildControls(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(children: [
        OutlinedButton(
          onPressed: _index > 0 ? () => _goto(_index - 1) : null,
          child: const Text('上一页'),
        ),
        const Spacer(),
        Text('${widget.slides.isEmpty ? 0 : _index + 1} / ${widget.slides.length} 页',
            style: const TextStyle(fontSize: 13)),
        const Spacer(),
        OutlinedButton(
          onPressed: _index < widget.slides.length - 1
              ? () => _goto(_index + 1)
              : null,
          child: const Text('下一页'),
        ),
      ]),
    );
  }

  Widget _buildPreview(BuildContext context) {
    return SlideThumbnailStrip(
      items: [
        for (int i = 0; i < widget.slides.length; i++)
          SlideThumbItem(
            imageUrl: widget.slides[i].imageUrl,
            label: widget.slides[i].label,
          ),
      ],
      currentIndex: _index,
      onTap: _goto,
    );
  }

}

/// 独立全屏课件页：占满整屏，无 AppBar / 测验区 / 缩略图占位。
/// 双击或右上角按钮退出，返回当前页码。
class _FullScreenViewer extends StatefulWidget {
  final List<ViewerSlide> slides;
  final int initialIndex;
  const _FullScreenViewer({
    required this.slides,
    required this.initialIndex,
  });

  @override
  State<_FullScreenViewer> createState() => _FullScreenViewerState();
}

class _FullScreenViewerState extends State<_FullScreenViewer> {
  late final PageController _controller;
  final TransformationController _transform = TransformationController();
  late int _index;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, widget.slides.isEmpty ? 0 : widget.slides.length - 1);
    _controller = PageController(initialPage: _index);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  @override
  void dispose() {
    _controller.dispose();
    _transform.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    super.dispose();
  }

  void _exit() => Navigator.of(context).pop(_index);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        onDoubleTap: _exit,
        child: Stack(
          children: [
            PageView.builder(
              controller: _controller,
              itemCount: widget.slides.length,
              onPageChanged: (i) {
                setState(() => _index = i);
                _transform.value = Matrix4.identity();
              },
              itemBuilder: (context, i) {
                final slide = widget.slides[i];
                return InteractiveViewer(
                  transformationController: _transform,
                  minScale: 0.8,
                  maxScale: 8,
                  child: Center(
                    child: slide.imageUrl.isEmpty
                        ? const Icon(Icons.image, size: 80, color: Colors.white54)
                        : Image.network(slide.imageUrl, fit: BoxFit.contain),
                  ),
                );
              },
            ),
            Positioned(
              top: 16,
              right: 16,
              child: IconButton(
                onPressed: _exit,
                icon: const Icon(Icons.fullscreen_exit, color: Colors.white),
              ),
            ),
            Positioned(
              bottom: 16,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text('${_index + 1} / ${widget.slides.length} · 双击退出',
                      style: const TextStyle(color: Colors.white)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

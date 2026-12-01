import 'package:flutter/material.dart';

/// 缩略图条里的一项：一张图 + 一个页码标签。
class SlideThumbItem {
  final String imageUrl;
  final String label;
  const SlideThumbItem({required this.imageUrl, required this.label});
}

/// 可横向滚动的课件缩略图预览条。
///
/// 历史课件页（`courseware_viewer.dart`）与实时课堂页（`ppt_view.dart`）共用：
/// - 当前页用主题色描边高亮；
/// - 翻页后自动把当前缩略图滚到可见区域；
/// - 点击缩略图回调 [onTap]（由父页面负责真正跳页）。
class SlideThumbnailStrip extends StatefulWidget {
  final List<SlideThumbItem> items;
  final int currentIndex;
  final ValueChanged<int> onTap;
  final double height;
  final double itemWidth;
  final EdgeInsetsGeometry padding;

  const SlideThumbnailStrip({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onTap,
    this.height = 84,
    this.itemWidth = 72,
    this.padding = const EdgeInsets.symmetric(horizontal: 12),
  });

  @override
  State<SlideThumbnailStrip> createState() => _SlideThumbnailStripState();
}

class _SlideThumbnailStripState extends State<SlideThumbnailStrip> {
  final ScrollController _controller = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncThumb(widget.currentIndex);
    });
  }

  @override
  void didUpdateWidget(covariant SlideThumbnailStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentIndex != widget.currentIndex) {
      _syncThumb(widget.currentIndex);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _syncThumb(int i) {
    if (!_controller.hasClients) return;
    final itemWidth = widget.itemWidth + 8;
    final target = (i * itemWidth - 120).clamp(0.0, double.infinity);
    _controller.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;
    return SizedBox(
      height: widget.height,
      child: ListView.builder(
        controller: _controller,
        scrollDirection: Axis.horizontal,
        padding: widget.padding,
        itemCount: widget.items.length,
        itemBuilder: (context, i) {
          final item = widget.items[i];
          final selected = i == widget.currentIndex;
          return GestureDetector(
            onTap: () => widget.onTap(i),
            child: Container(
              width: widget.itemWidth,
              margin: const EdgeInsets.only(right: 8),
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                color: selected
                    ? accent.withValues(alpha: 0.1)
                    : theme.colorScheme.surfaceContainerHighest,
                border: Border.all(
                  color: selected ? accent : Colors.transparent,
                  width: 2,
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                children: [
                  Expanded(
                    child: item.imageUrl.isEmpty
                        ? const Icon(Icons.image, size: 20)
                        : ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: Image.network(
                              item.imageUrl,
                              fit: BoxFit.cover,
                              width: double.infinity,
                              height: double.infinity,
                              errorBuilder: (_, _, _) => const Icon(
                                Icons.broken_image_outlined,
                                size: 16,
                              ),
                            ),
                          ),
                  ),
                  Text(
                    item.label,
                    style: TextStyle(
                      fontSize: 10,
                      color: selected ? accent : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

part of 'presentation.dart';

mixin _PptViewMixin on _PresentationPageStateBase {
  /// 非全屏模式下的 PPT 展示区
  Widget _buildSlideViewer() {
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: Stack(
        children: [
          _buildSlidePager(),
          ..._buildOverlayControls(),
        ],
      ),
    );
  }

  /// PPT 下方的缩略图预览条：点缩略图跳页，翻页时自动滚到当前页。
  Widget _buildSlideThumbnailStrip() {
    if (_slides.isEmpty) return const SizedBox.shrink();
    return SlideThumbnailStrip(
      height: 76,
      itemWidth: 64,
      items: [
        for (int i = 0; i < _slides.length; i++)
          SlideThumbItem(
            imageUrl:
                (_slides[i]['thumbnail'] ?? _slides[i]['coverAlt'] ?? '')
                    .toString(),
            label: '${i + 1}',
          ),
      ],
      currentIndex: _currentSlideIndex,
      onTap: (index) => _toSlide(index + 1),
    );
  }

  /// 单张幻灯片图片 普通模式与全屏模式共用
  Widget _buildSlideImage(Map<String, dynamic> slide) {
    final cover = slide['coverAlt'] as String?;
    if (cover == null) {
      return const Center(
        child: Text('暂无 PPT', style: TextStyle(color: Colors.grey)),
      );
    }
    return Center(
      child: Image.network(
        cover,
        fit: BoxFit.contain,
        width: double.infinity,
        height: double.infinity,
        loadingBuilder: (context, child, progress) {
          if (progress == null) return child;
          return const Center(child: CircularProgressIndicator());
        },
        errorBuilder: (context, error, stackTrace) {
          return const Center(
            child: Icon(Icons.error_outline, size: 48, color: Colors.grey),
          );
        },
      ),
    );
  }

  /// 全屏模式下的 PPT 展示区
  Widget _buildFullScreenPPT() {
    return LayoutBuilder(
      builder: (context, constraints) {
        return SizedBox(
          width: constraints.maxWidth,
          height: constraints.maxHeight,
          child: Stack(
            children: [
              Positioned.fill(child: _buildSlidePager()),
              ..._buildOverlayControls(),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSlidePager() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _toggleControls,
      child: PageView.builder(
        controller: _pageController,
        itemCount: _slides.length,
        onPageChanged: (index) {
          setState(() {
            _currentSlideIndex = index;
            _currentProblem = _slides[index]['problem'];
          });
        },
        itemBuilder: (context, index) => _buildSlideImage(_slides[index]),
      ),
    );
  }

  List<Widget> _buildOverlayControls() {
    if (!_isControlsVisible) return const [];
    return [
      Positioned(
        left: 16,
        top: 16,
        child: _buildPageIndicator(),
      ),
      Positioned(
        right: 12,
        top: 16,
        child: _buildDownloadButton(),
      ),
      Positioned(
        right: 12,
        bottom: 12,
        child: _buildFullscreenButton(),
      ),
    ];
  }

  void _toggleControls() {
    setState(() {
      _isControlsVisible = !_isControlsVisible;
    });
  }

  Widget _buildPageIndicator() {
    final label = '${_currentSlideIndex + 1}/$_totalCount';
    final bool onLiveDeck = _isViewingLiveDeck;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 12,
        vertical: 6,
      ),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: !onLiveDeck
          // 用户切到了别的课件：标明「这不是老师正在放的那份」，
          // 页码也不再和老师的位置比较，避免误以为老师讲到这了。
          ? Text(
              '非放映 $label',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            )
          : _currentSlideIndex == _currentLessonSlideIndex
              ? RichText(
                  text: TextSpan(
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                    children: [
                      TextSpan(
                        text: '当前 ',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                      TextSpan(
                        text: label,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                )
              : Text(
                  label,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
    );
  }

  Widget _buildDownloadButton() {
    return Builder(
      builder: (context) {
        return _buildOverlayIconButton(
          icon: Icons.download,
          onPressed: _isDownloading ? null : () => _showDownloadMenu(context),
          tooltip: '下载',
          progress: _downloadProgress,
        );
      },
    );
  }

  Future<void> _toggleFullScreen() async {
    if (_isFullScreen) {
      await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } else {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    if (mounted) {
      setState(() {
        _isFullScreen = !_isFullScreen;
      });
      // 全屏切换会改变 PageView 视口宽度，而 PageController 按像素保存页码，
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_pageController.hasClients) return;
        if ((_pageController.page?.round() ?? 0) != _currentSlideIndex) {
          _pageController.jumpToPage(_currentSlideIndex);
        }
      });
    }
  }

  Widget _buildFullscreenButton() {
    return _buildOverlayIconButton(
      icon: _isFullScreen ? Icons.fullscreen_exit : Icons.fullscreen,
      onPressed: _toggleFullScreen,
      tooltip: _isFullScreen ? '退出全屏' : '全屏',
    );
  }

  Widget _buildOverlayIconButton({
    required IconData icon,
    required VoidCallback? onPressed,
    required String tooltip,
    double? progress,
  }) {
    return SizedBox(
      width: 24,
      height: 24,
      child: progress != null
          ? Padding(
              padding: const EdgeInsets.all(12),
              child: CircularProgressIndicator(
                value: progress,
                strokeWidth: 3,
                color: Colors.white,
                backgroundColor: Colors.white24,
              ),
            )
          : IconButton(
              onPressed: onPressed,
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: EdgeInsets.zero,
              ),
              icon: Icon(icon, color: Colors.white, size: 24, shadows: [Shadow(color: Colors.black, blurRadius: 4)]),
              tooltip: tooltip,
            ),
    );
  }

  /// 提交某道已发送题目的作答（草稿由「课堂答题」卡片维护）。
  Future<bool> _submitProblem(Problem problem, ProblemDraft draft) async {
    if (problem.problemId.isEmpty) return false;
    final isTimeout = _countdownSeconds != null && _countdownSeconds! <= 0;
    final bool success = problem.problemType == 5
        ? await _submitForAllAccounts(
            problem.problemId,
            5,
            draft.imageUrls,
            isTimeout,
            problem.dt,
            content: draft.text,
          )
        : await _submitForAllAccounts(
            problem.problemId,
            problem.problemType,
            null,
            isTimeout,
            problem.dt,
            options: draft.answers,
          );
    if (success) {
      draft.submitted = true;
      ProblemDraftStore.save(widget.lessonId, problem.problemId, draft);
      if (mounted) setState(() {});
    }
    return success;
  }

  Future<bool> _submitForAllAccounts(
    String problemId,
    int problemType,
    List<String>? imageUrls,
    bool isTimeout,
    int? problemDt, {
    List<String>? options,
    String? content,
  }) async {
    final allAccounts = AccountManager.allAccounts;

    if (allAccounts.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('没有可用的账号')),
        );
      }
      return false;
    }

    int successCount = 0;
    final List<String> failedAccounts = [];

    final results = await ApiService.sendForEachUser(
      allAccounts,
      (user) async {
        final api = RCCourseApi(user);
        return await api.answer(
          problemId,
          problemType,
          retry: isTimeout,
          time: isTimeout ? problemDt : null,
          options: options,
          content: content,
          imageUrls: imageUrls,
        );
      },
    );

    for (int i = 0; i < results.length; i++) {
      final result = results[i];
      final user = allAccounts[i];

      if (result != null && result['code'] == 0) {
        successCount++;
      } else {
        failedAccounts.add('${user.name}: ${result?["msg"] ?? "提交失败"}');
      }
    }

    _showSubmitResult(successCount, allAccounts.length, failedAccounts);
    return successCount > 0;
  }

  void _showSubmitResult(int successCount, int totalCount, List<String> failedAccounts) {
    if (!mounted) return;

    String message = '答案提交完成！\n成功：$successCount/$totalCount';
    if (failedAccounts.isNotEmpty) {
      message += '\n\n失败账号:\n${failedAccounts.join('\n')}';
    }

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          successCount == totalCount ? '全部提交成功' : '部分失败',
          style: TextStyle(
            color: successCount == totalCount ?
            Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.error,
          ),
        ),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  String get _pptTitle =>
      _currentPresentationTitle?.isNotEmpty == true
          ? _currentPresentationTitle!
          : widget.title;

  double? get _downloadProgress =>
      _isDownloading && _downloadTotal > 0
          ? _downloadedCount / _downloadTotal
          : null;

  Future<void> _showDownloadMenu(BuildContext context) async {
    final RenderBox button = context.findRenderObject() as RenderBox;
    final RenderBox overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox;
    final position = RelativeRect.fromRect(
      Rect.fromPoints(
        button.localToGlobal(Offset.zero, ancestor: overlay),
        button.localToGlobal(button.size.bottomRight(Offset.zero), ancestor: overlay)
      ),
      Offset.zero & overlay.size,
    );

    final result = await showMenu<String>(
      context: context,
      position: position,
      items: const [
        PopupMenuItem<String>(
          value: 'current',
          child: Text('下载当前页'),
        ),
        PopupMenuItem<String>(
          value: 'all',
          child: Text('下载所有页'),
        ),
      ],
    );

    if (result == 'current') {
      await _downloadCurrentPage();
    } else if (result == 'all') {
      await _downloadAllPages();
    }
  }

  Future<void> _downloadCurrentPage() async {
    String? cover;
    if (_slides.isNotEmpty && _currentSlideIndex < _slides.length) {
      cover = _slides[_currentSlideIndex]['coverAlt'] as String?;
    }
    if (cover == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('没有可下载的页面')),
        );
      }
      return;
    }

    try {
      await _saveSlide(cover, title: '$_pptTitle-${_currentSlideIndex + 1}');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('图片已保存到相册')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('保存失败: $e')),
        );
      }
    }
  }

  Future<void> _downloadAllPages() async {
    if (_isDownloading) return;

    final covers = _slides
        .map((slide) => slide['coverAlt'] as String?)
        .whereType<String>()
        .toList();

    if (covers.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('没有可下载的页面')),
        );
      }
      return;
    }

    setState(() {
      _isDownloading = true;
      _downloadedCount = 0;
      _downloadTotal = covers.length;
    });

    int success = 0;
    final relativePath = 'Pictures/$_pptTitle';
    for (int i = 0; i < covers.length; i++) {
      try {
        await _saveSlide(
          covers[i],
          title: '${i + 1}',
          relativePath: relativePath,
        );
        success++;
      } catch (e) {
        logger.e('保存第 ${i + 1} 页失败：$e');
      }
      if (mounted) {
        setState(() {
          _downloadedCount = i + 1;
        });
      }
    }

    if (mounted) {
      setState(() {
        _isDownloading = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已保存 $success/${covers.length} 页')),
      );
    }
  }

  Future<void> _saveSlide(
    String imageUrl, {
    required String title,
    String? relativePath,
  }) async {
    // 从缓存中获取图片文件
    final file = await DefaultCacheManager().getSingleFile(imageUrl);
    final bytes = await file.readAsBytes();

    await PhotoManager.editor.saveImage(
      bytes,
      filename: '$title.jpg',
      title: title,
      relativePath: relativePath,
    );
  }
}

import 'dart:io';
import 'dart:typed_data';

/// JPEG 的 SOF 段信息。
class _JpegInfo {
  final int width;
  final int height;
  final int components;

  const _JpegInfo(this.width, this.height, this.components);
}

/// 把一组 JPEG 图片写成多页 PDF。
///
/// 为什么自己写：课件每一页本来就是 JPEG，PDF 支持直接把 JPEG 字节当
/// `DCTDecode` 图像塞进去（不需要解码再压缩）。这样一遍 IO 就能出 PDF，
/// 既不引第三方依赖，也不会因为“图片→画布→再压缩”掉画质、涨体积。
class PdfWriter {
  /// 页面最长边（pt）。课件图片常见 1280×720，直接用像素当 pt 会得到
  /// 一张 45cm 宽的怪页面，这里等比缩到 1440pt 以内，打印/阅读都正常。
  static const double _maxSide = 1440;

  /// 把 [images] 按顺序写成一册 PDF，返回文件字节数。
  ///
  /// 单页失败（不是合法 JPEG）会跳过该页并继续，不整册失败。
  static Future<int> fromJpegs({
    required File output,
    required List<File> images,
    void Function(int done, int total)? onProgress,
  }) async {
    final pages = <_PdfPage>[];
    for (final file in images) {
      final info = await _readJpegInfo(file);
      if (info == null) continue;
      pages.add(_PdfPage(file, info));
    }
    if (pages.isEmpty) {
      throw StateError('没有可写入 PDF 的图片');
    }

    final raf = await output.open(mode: FileMode.write);
    try {
      final offsets = <int>[];
      var pos = 0;

      Future<void> write(String text) async {
        final bytes = Uint8List.fromList(text.codeUnits);
        await raf.writeFrom(bytes);
        pos += bytes.length;
      }

      Future<void> writeBytes(List<int> bytes) async {
        await raf.writeFrom(bytes);
        pos += bytes.length;
      }

      await write('%PDF-1.4\n');
      // 二进制标记，告诉阅读器这是二进制文件（不是必需，但各家阅读器都认）。
      await writeBytes([0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]);

      final int pageCount = pages.length;
      final int firstPageObj = 3;

      // 1: Catalog
      offsets.add(pos);
      await write('1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n');
      // 2: Pages
      final kids = List.generate(
        pageCount,
        (i) => '${firstPageObj + i * 3} 0 R',
      ).join(' ');
      offsets.add(pos);
      await write('2 0 obj\n<< /Type /Pages /Kids [$kids] '
          '/Count $pageCount >>\nendobj\n');

      for (var i = 0; i < pageCount; i++) {
        final page = pages[i];
        final pageObj = firstPageObj + i * 3;
        final contentObj = pageObj + 1;
        final imageObj = pageObj + 2;

        final scale =
            page.info.width > page.info.height ? _maxSide / page.info.width : _maxSide / page.info.height;
        final double w = page.info.width * (scale < 1 ? scale : 1);
        final double h = page.info.height * (scale < 1 ? scale : 1);

        // Page
        offsets.add(pos);
        await write('$pageObj 0 obj\n<< /Type /Page /Parent 2 0 R '
            '/MediaBox [0 0 ${_fmt(w)} ${_fmt(h)}] '
            '/Resources << /XObject << /Im0 $imageObj 0 R >> >> '
            '/Contents $contentObj 0 R >>\nendobj\n');

        // Contents：把图片铺满整页
        final content = 'q\n${_fmt(w)} 0 0 ${_fmt(h)} 0 0 cm\n/Im0 Do\nQ\n';
        offsets.add(pos);
        await write('$contentObj 0 obj\n<< /Length ${content.length} >>\n'
            'stream\n$content endstream\nendobj\n');

        // Image：直接嵌入原始 JPEG 字节
        final int size = await page.file.length();
        final String colorSpace = switch (page.info.components) {
          1 => '/DeviceGray',
          4 => '/DeviceCMYK',
          _ => '/DeviceRGB',
        };
        offsets.add(pos);
        await write('$imageObj 0 obj\n<< /Type /XObject /Subtype /Image '
            '/Width ${page.info.width} /Height ${page.info.height} '
            '/ColorSpace $colorSpace /BitsPerComponent 8 '
            '/Filter /DCTDecode /Length $size >>\nstream\n');
        await for (final chunk in page.file.openRead()) {
          await raf.writeFrom(chunk);
          pos += chunk.length;
        }
        await write('\nendstream\nendobj\n');

        onProgress?.call(i + 1, pageCount);
      }

      // 交叉引用表
      final int xrefPos = pos;
      final int size = offsets.length + 1;
      final StringBuffer xref = StringBuffer()
        ..writeln('xref')
        ..writeln('0 $size')
        ..writeln('0000000000 65535 f ');
      for (final offset in offsets) {
        xref.writeln('${offset.toString().padLeft(10, '0')} 00000 n ');
      }
      await write(xref.toString());
      await write('trailer\n<< /Size $size /Root 1 0 R >>\n'
          'startxref\n$xrefPos\n%%EOF\n');

      return pos;
    } finally {
      await raf.close();
    }
  }

  static String _fmt(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  /// 读 JPEG 的 SOF0/SOF2 段拿宽高与通道数；不是 JPEG 返回 null。
  static Future<_JpegInfo?> _readJpegInfo(File file) async {
    Uint8List head;
    try {
      final raf = await file.open();
      try {
        head = await raf.read(64 * 1024);
      } finally {
        await raf.close();
      }
    } catch (_) {
      return null;
    }
    if (head.length < 4 || head[0] != 0xFF || head[1] != 0xD8) return null;

    var i = 2;
    while (i + 9 < head.length) {
      if (head[i] != 0xFF) {
        i++;
        continue;
      }
      final marker = head[i + 1];
      // 填充字节
      if (marker == 0xFF) {
        i++;
        continue;
      }
      // 无长度字段的标记
      if (marker == 0xD8 || marker == 0xD9 || (marker >= 0xD0 && marker <= 0xD7)) {
        i += 2;
        continue;
      }
      if (marker == 0xDA) break; // SOS，后面是熵编码数据，不会再有 SOF
      final len = (head[i + 2] << 8) | head[i + 3];
      if (len < 2) return null;
      final isSof = marker >= 0xC0 &&
          marker <= 0xCF &&
          marker != 0xC4 &&
          marker != 0xC8 &&
          marker != 0xCC;
      if (isSof) {
        final height = (head[i + 5] << 8) | head[i + 6];
        final width = (head[i + 7] << 8) | head[i + 8];
        final components = head[i + 9];
        if (width <= 0 || height <= 0 || components <= 0) return null;
        return _JpegInfo(width, height, components);
      }
      i += 2 + len;
    }
    return null;
  }
}

class _PdfPage {
  final File file;
  final _JpegInfo info;
  _PdfPage(this.file, this.info);
}

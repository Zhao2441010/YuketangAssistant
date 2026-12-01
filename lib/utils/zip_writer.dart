import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 待写入 zip 的单个条目：zip 内路径 + 磁盘上的源文件。
class ZipSource {
  /// zip 内路径，必须使用 `/` 分隔。
  final String name;
  final File file;

  const ZipSource(this.name, this.file);
}

/// 极简 ZIP 写入器（仅 Store 方式，不压缩）。
///
/// 为什么不用 archive 包：
/// 1. 课件图片本身是 JPEG，deflate 收益极小，Store 已足够；
/// 2. archive 3.6.1 写文件名不会置「UTF-8 标志位（通用位 11）」，
///    中文目录名在 Windows 资源管理器里会显示成乱码。这里显式置位，
///    并统一用 UTF-8 编码文件名。
///
/// 写出的结构：本地文件头 + 原始数据 … + 中央目录 + EOCD，标准 zip。
class ZipWriter {
  /// 把 [sources] 按顺序写入 [output]，返回写出的字节数。
  ///
  /// [onProgress] 每写完一个条目回调一次（done 为已完成数）。
  static Future<int> write({
    required File output,
    required List<ZipSource> sources,
    void Function(int done, int total)? onProgress,
  }) async {
    final sink = output.openWrite();
    final central = BytesBuilder(copy: false);
    final dos = _dosDateTime(DateTime.now());
    var offset = 0;

    try {
      for (var i = 0; i < sources.length; i++) {
        final source = sources[i];
        final bytes = await source.file.readAsBytes();
        final crc = _crc32(bytes);
        final nameBytes = utf8.encode(source.name);

        final local = BytesBuilder(copy: false)
          ..add(_u32(0x04034b50))
          ..add(_u16(20)) // version needed
          ..add(_u16(0x0800)) // flag: UTF-8 文件名
          ..add(_u16(0)) // method: store
          ..add(_u16(dos.time))
          ..add(_u16(dos.date))
          ..add(_u32(crc))
          ..add(_u32(bytes.length))
          ..add(_u32(bytes.length))
          ..add(_u16(nameBytes.length))
          ..add(_u16(0)) // extra len
          ..add(nameBytes);
        final localBytes = local.takeBytes();

        sink.add(localBytes);
        sink.add(bytes);

        central
          ..add(_u32(0x02014b50))
          ..add(_u16(20)) // version made by
          ..add(_u16(20)) // version needed
          ..add(_u16(0x0800))
          ..add(_u16(0))
          ..add(_u16(dos.time))
          ..add(_u16(dos.date))
          ..add(_u32(crc))
          ..add(_u32(bytes.length))
          ..add(_u32(bytes.length))
          ..add(_u16(nameBytes.length))
          ..add(_u16(0)) // extra
          ..add(_u16(0)) // comment
          ..add(_u16(0)) // disk start
          ..add(_u16(0)) // internal attrs
          ..add(_u32(0)) // external attrs
          ..add(_u32(offset))
          ..add(nameBytes);

        offset += localBytes.length + bytes.length;
        onProgress?.call(i + 1, sources.length);
      }

      final centralBytes = central.takeBytes();
      sink.add(centralBytes);

      final eocd = BytesBuilder(copy: false)
        ..add(_u32(0x06054b50))
        ..add(_u16(0)) // disk num
        ..add(_u16(0)) // disk with central dir
        ..add(_u16(sources.length))
        ..add(_u16(sources.length))
        ..add(_u32(centralBytes.length))
        ..add(_u32(offset))
        ..add(_u16(0)); // comment len
      final eocdBytes = eocd.takeBytes();
      sink.add(eocdBytes);

      await sink.flush();
      await sink.close();
      return offset + centralBytes.length + eocdBytes.length;
    } catch (e) {
      await sink.flush();
      await sink.close();
      rethrow;
    }
  }

  static Uint8List _u16(int v) =>
      Uint8List(2)..buffer.asByteData().setUint16(0, v & 0xffff, Endian.little);

  static Uint8List _u32(int v) =>
      Uint8List(4)..buffer.asByteData().setUint32(0, v & 0xffffffff, Endian.little);

  /// MS-DOS 时间/日期各 16 位（本地时间，秒精度 2 秒）。
  static ({int time, int date}) _dosDateTime(DateTime t) {
    final date = ((t.year - 1980).clamp(0, 127) << 9) | (t.month << 5) | t.day;
    final time = (t.hour << 11) | (t.minute << 5) | (t.second ~/ 2);
    return (time: time, date: date);
  }

  static List<int>? _crcTable;

  /// CRC-32（IEEE 802.3，多项式 0xEDB88320），zip 要求的校验值。
  static int _crc32(List<int> data) {
    final table = _crcTable ??= _buildCrcTable();
    var crc = 0xffffffff;
    for (final b in data) {
      crc = table[(crc ^ b) & 0xff] ^ (crc >> 8);
    }
    return (crc ^ 0xffffffff) & 0xffffffff;
  }

  static List<int> _buildCrcTable() {
    final table = List<int>.filled(256, 0);
    for (var i = 0; i < 256; i++) {
      var c = i;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
      }
      table[i] = c;
    }
    return table;
  }
}

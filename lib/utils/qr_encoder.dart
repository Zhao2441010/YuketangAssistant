import 'dart:convert';

/// 极简 QR 码编码器（字节模式，纠错等级 M，版本 1–12）。
///
/// 项目里没有二维码生成依赖，而长江雨课堂网页版登录下发的 `qrContent` 是一段
/// URL 文本（服务端不返回图片），必须由客户端自己画成二维码，所以这里按
/// ISO/IEC 18004 实现最小可用的一套：字节模式 + 纠错 M + 自动选版本 + 自动选掩码。
///
/// 正确性用 Python 的 `qrcode` 库（同样 M 级、同样内容）逐模块比对过。
class QrCode {
  final int version;

  /// 边长（模块数，不含静区）。
  final int size;

  /// `modules[row][col]`，true 表示黑块。
  final List<List<bool>> modules;

  const QrCode._(this.version, this.size, this.modules);

  /// 编码 [text]；[forcedVersion] 仅用于测试对齐参考实现。
  factory QrCode.encode(String text, {int? forcedVersion, int? forcedMask}) {
    final List<int> data = utf8.encode(text);
    final int version = forcedVersion ?? _pickVersion(data.length);
    if (version < 1 || version > 12) {
      throw ArgumentError('QR 版本超出范围: $version');
    }

    final _Spec spec = _specFor(version);
    final List<int> dataCodewords = _buildDataCodewords(data, spec, version);
    final List<int> finalCodewords = _interleave(dataCodewords, spec, version);
    final int mask = forcedMask ?? _chooseMask(finalCodewords, spec, version);
    final _Matrix matrix = _Matrix(version);
    matrix.placeFunctionPatterns();
    matrix.placeCodewords(finalCodewords, mask);
    matrix.placeFormatInfo(mask);
    matrix.placeVersionInfo();
    return QrCode._(version, matrix.size, matrix.toBooleans());
  }

  /// 版本容量表（字节模式，纠错等级 M）。
  static const List<int> _capacityM = <int>[
    14, 26, 42, 62, 84, 106, 122, 152, 180, 213, 251, 287,
  ];

  static int _pickVersion(int byteLength) {
    for (int v = 1; v <= 12; v++) {
      if (byteLength <= _capacityM[v - 1]) return v;
    }
    throw ArgumentError('内容过长（$byteLength 字节），超出 QR 12 版 M 级容量');
  }

  /// 每个版本的块结构：纠错码字数/块、块数、每块数据码字数。
  static _Spec _specFor(int version) => _specs[version - 1];

  static const List<_Spec> _specs = <_Spec>[
    _Spec(10, 1, 16), // v1
    _Spec(16, 1, 28), // v2
    _Spec(26, 1, 44), // v3
    _Spec(18, 2, 32), // v4
    _Spec(24, 2, 43), // v5
    _Spec(16, 4, 27), // v6
    _Spec(18, 4, 31), // v7
    _Spec(22, 2, 38, 2, 39), // v8
    _Spec(22, 3, 36, 2, 37), // v9
    _Spec(26, 4, 43, 1, 44), // v10
    _Spec(30, 1, 50, 4, 51), // v11
    _Spec(22, 6, 36, 2, 37), // v12
  ];

  static List<int> _buildDataCodewords(
      List<int> data, _Spec spec, int version) {
    final List<int> bits = <int>[];
    void put(int value, int length) {
      for (int i = length - 1; i >= 0; i--) {
        bits.add((value >> i) & 1);
      }
    }

    put(0x4, 4); // 字节模式
    put(data.length, version <= 9 ? 8 : 16);
    for (final int b in data) {
      put(b, 8);
    }

    final int capacityBits = spec.dataCodewords * 8;
    if (bits.length > capacityBits) {
      throw ArgumentError('数据超出容量');
    }
    // 终止符（最多 4 位）
    final int terminator = capacityBits - bits.length;
    put(0, terminator < 4 ? terminator : 4);
    // 补零到整字节
    while (bits.length % 8 != 0) {
      bits.add(0);
    }

    final List<int> out = <int>[];
    for (int i = 0; i < bits.length; i += 8) {
      int byte = 0;
      for (int j = 0; j < 8; j++) {
        byte = (byte << 1) | bits[i + j];
      }
      out.add(byte);
    }
    // 填充字节 0xEC / 0x11 交替
    bool pad = true;
    while (out.length < spec.dataCodewords) {
      out.add(pad ? 0xEC : 0x11);
      pad = !pad;
    }
    return out;
  }

  /// 分块 → 计算纠错码 → 交织。
  static List<int> _interleave(List<int> data, _Spec spec, int version) {
    final List<List<int>> blocks = <List<int>>[];
    final List<List<int>> ecBlocks = <List<int>>[];
    final List<int> ecPoly = _rsGenerator(spec.ecCodewords);

    int offset = 0;
    for (int i = 0; i < spec.blockCount; i++) {
      final int len = spec.dataLengthAt(i);
      final List<int> block = data.sublist(offset, offset + len);
      offset += len;
      blocks.add(block);
      ecBlocks.add(_rsRemainder(block, ecPoly));
    }

    final List<int> out = <int>[];
    final int maxData = spec.maxDataLength;
    for (int i = 0; i < maxData; i++) {
      for (final List<int> block in blocks) {
        if (i < block.length) out.add(block[i]);
      }
    }
    for (int i = 0; i < spec.ecCodewords; i++) {
      for (final List<int> block in ecBlocks) {
        out.add(block[i]);
      }
    }
    return out;
  }

  // ——————————————————— Reed-Solomon ———————————————————

  static final List<int> _exp = () {
    final List<int> t = List<int>.filled(512, 0);
    int x = 1;
    for (int i = 0; i < 255; i++) {
      t[i] = x;
      x <<= 1;
      if (x & 0x100 != 0) x ^= 0x11D;
    }
    for (int i = 255; i < 512; i++) {
      t[i] = t[i - 255];
    }
    return t;
  }();

  static final List<int> _log = () {
    final List<int> t = List<int>.filled(256, 0);
    for (int i = 0; i < 255; i++) {
      t[_exp[i]] = i;
    }
    return t;
  }();

  static int _mul(int a, int b) {
    if (a == 0 || b == 0) return 0;
    return _exp[_log[a] + _log[b]];
  }

  /// 生成多项式 ∏(x - α^i)，i ∈ [0, ecLen)。
  static List<int> _rsGenerator(int ecLen) {
    List<int> poly = <int>[1];
    for (int i = 0; i < ecLen; i++) {
      final List<int> next = List<int>.filled(poly.length + 1, 0);
      for (int j = 0; j < poly.length; j++) {
        next[j] ^= poly[j];
        next[j + 1] ^= _mul(poly[j], _exp[i]);
      }
      poly = next;
    }
    return poly;
  }

  static List<int> _rsRemainder(List<int> data, List<int> generator) {
    final List<int> result = List<int>.filled(generator.length - 1, 0);
    for (final int b in data) {
      final int factor = b ^ result[0];
      for (int i = 0; i < result.length - 1; i++) {
        result[i] = result[i + 1] ^ _mul(generator[i + 1], factor);
      }
      result[result.length - 1] = _mul(generator[result.length], factor);
    }
    return result;
  }

  // ——————————————————— 掩码选择 ———————————————————

  static int _chooseMask(List<int> codewords, _Spec spec, int version) {
    int best = 0;
    int bestPenalty = 1 << 30;
    for (int mask = 0; mask < 8; mask++) {
      final _Matrix m = _Matrix(version);
      m.placeFunctionPatterns();
      m.placeCodewords(codewords, mask);
      m.placeFormatInfo(mask);
      m.placeVersionInfo();
      final int p = m.penalty();
      if (p < bestPenalty) {
        bestPenalty = p;
        best = mask;
      }
    }
    return best;
  }
}

class _Spec {
  final int ecCodewords;
  final int blockCount1;
  final int dataLength1;
  final int blockCount2;
  final int dataLength2;

  const _Spec(this.ecCodewords, this.blockCount1, this.dataLength1,
      [this.blockCount2 = 0, this.dataLength2 = 0]);

  int get blockCount => blockCount1 + blockCount2;

  int dataLengthAt(int index) =>
      index < blockCount1 ? dataLength1 : dataLength2;

  int get maxDataLength => dataLength2 > dataLength1 ? dataLength2 : dataLength1;

  int get dataCodewords => blockCount1 * dataLength1 + blockCount2 * dataLength2;
}

/// 模块矩阵与绘制（含功能图形、数据放置、格式/版本信息）。
class _Matrix {
  _Matrix(this.version)
      : size = version * 4 + 17,
        modules = List<List<int?>>.generate(
            version * 4 + 17, (_) => List<int?>.filled(version * 4 + 17, null),
            growable: false),
        reserved = List<List<bool>>.generate(
            version * 4 + 17, (_) => List<bool>.filled(version * 4 + 17, false),
            growable: false);

  final int version;
  final int size;
  final List<List<int?>> modules;
  final List<List<bool>> reserved;

  void _set(int row, int col, int value) {
    modules[row][col] = value;
    reserved[row][col] = true;
  }

  static const List<List<int>> _alignPositions = <List<int>>[
    <int>[],
    <int>[],
    <int>[6, 18],
    <int>[6, 22],
    <int>[6, 26],
    <int>[6, 30],
    <int>[6, 34],
    <int>[6, 22, 38],
    <int>[6, 24, 42],
    <int>[6, 26, 46],
    <int>[6, 28, 50],
    <int>[6, 30, 54],
    <int>[6, 32, 58],
  ];

  void placeFunctionPatterns() {
    // 定位图形 + 分隔符
    _finder(0, 0);
    _finder(0, size - 7);
    _finder(size - 7, 0);

    // 定时图形
    for (int i = 8; i < size - 8; i++) {
      final int v = i % 2 == 0 ? 1 : 0;
      _set(6, i, v);
      _set(i, 6, v);
    }

    // 校正图形
    final List<int> pos = _alignPositions[version];
    for (final int r in pos) {
      for (final int c in pos) {
        if (r == 6 && c == 6) continue;
        if (r == 6 && c == size - 7) continue;
        if (r == size - 7 && c == 6) continue;
        _alignment(r, c);
      }
    }

    // 固定黑块
    _set(size - 8, 8, 1);

    // 预留格式信息区
    for (int i = 0; i < 9; i++) {
      if (i != 6) {
        _reserve(8, i);
        _reserve(i, 8);
      }
    }
    for (int i = 0; i < 8; i++) {
      _reserve(8, size - 1 - i);
      _reserve(size - 1 - i, 8);
    }
    _reserve(8, size - 8);
    _reserve(size - 8, 8);

    // 预留版本信息区（v7+）
    if (version >= 7) {
      for (int i = 0; i < 6; i++) {
        for (int j = 0; j < 3; j++) {
          _reserve(size - 11 + j, i);
          _reserve(i, size - 11 + j);
        }
      }
    }
  }

  void _reserve(int row, int col) {
    if (!reserved[row][col]) reserved[row][col] = true;
  }

  void _finder(int row, int col) {
    for (int r = -1; r <= 7; r++) {
      for (int c = -1; c <= 7; c++) {
        final int rr = row + r;
        final int cc = col + c;
        if (rr < 0 || rr >= size || cc < 0 || cc >= size) continue;
        final bool inRing = (r >= 0 && r <= 6 && c >= 0 && c <= 6) &&
            ((r == 0 || r == 6 || c == 0 || c == 6) ||
                (r >= 2 && r <= 4 && c >= 2 && c <= 4));
        _set(rr, cc, inRing ? 1 : 0);
      }
    }
  }

  void _alignment(int row, int col) {
    for (int r = -2; r <= 2; r++) {
      for (int c = -2; c <= 2; c++) {
        final bool dark = r.abs() == 2 || c.abs() == 2 || (r == 0 && c == 0);
        _set(row + r, col + c, dark ? 1 : 0);
      }
    }
  }

  void placeCodewords(List<int> codewords, int mask) {
    final int totalBits = codewords.length * 8;
    int bitIndex = 0;
    bool upward = true;
    for (int right = size - 1; right >= 1; right -= 2) {
      if (right == 6) right = 5; // 跳过定时图形列
      for (int vert = 0; vert < size; vert++) {
        final int row = upward ? size - 1 - vert : vert;
        for (int k = 0; k < 2; k++) {
          final int col = right - k;
          if (reserved[row][col]) continue;
          int bit = 0;
          if (bitIndex < totalBits) {
            final int byte = codewords[bitIndex >> 3];
            bit = (byte >> (7 - (bitIndex & 7))) & 1;
            bitIndex++;
          }
          if (_maskBit(mask, row, col)) bit ^= 1;
          modules[row][col] = bit;
        }
      }
      upward = !upward;
    }
  }

  static bool _maskBit(int mask, int row, int col) {
    switch (mask) {
      case 0:
        return (row + col) % 2 == 0;
      case 1:
        return row % 2 == 0;
      case 2:
        return col % 3 == 0;
      case 3:
        return (row + col) % 3 == 0;
      case 4:
        return ((row ~/ 2) + (col ~/ 3)) % 2 == 0;
      case 5:
        return (row * col) % 2 + (row * col) % 3 == 0;
      case 6:
        return ((row * col) % 2 + (row * col) % 3) % 2 == 0;
      default:
        return ((row + col) % 2 + (row * col) % 3) % 2 == 0;
    }
  }

  void placeFormatInfo(int mask) {
    // 纠错等级 M = 0b00
    final int data = (0x00 << 3) | mask;
    int bch = data << 10;
    for (int i = 0; i < 5; i++) {
      if ((bch >> (14 - i)) & 1 == 1) bch ^= 0x537 << (4 - i);
    }
    final int format = ((data << 10) | bch) ^ 0x5412;

    // 第一份：左上角（bit14 在 (8,0) 起，沿行 8 向右，再沿列 8 向上）
    for (int i = 14; i >= 9; i--) {
      _set(8, 14 - i, (format >> i) & 1); // (8,0)..(8,5)
    }
    _set(8, 7, (format >> 8) & 1);
    _set(8, 8, (format >> 7) & 1);
    _set(7, 8, (format >> 6) & 1);
    for (int i = 5; i >= 0; i--) {
      _set(i, 8, (format >> i) & 1); // (5,8)..(0,8)
    }

    // 第二份：右上横条（bit7..0）+ 左下竖条（bit8..14）
    for (int i = 0; i <= 7; i++) {
      _set(8, size - 1 - i, (format >> i) & 1);
    }
    for (int i = 8; i <= 14; i++) {
      _set(size - 15 + i, 8, (format >> i) & 1);
    }
  }

  void placeVersionInfo() {
    if (version < 7) return;
    int bch = version << 12;
    for (int i = 0; i < 6; i++) {
      if ((bch >> (17 - i)) & 1 == 1) bch ^= 0x1F25 << (5 - i);
    }
    final int info = (version << 12) | bch;
    for (int i = 0; i < 18; i++) {
      final int bit = (info >> i) & 1;
      final int row = i ~/ 3;
      final int col = i % 3;
      _set(size - 11 + col, row, bit);
      _set(row, size - 11 + col, bit);
    }
  }

  int penalty() {
    int score = 0;
    // 规则 1：连续同色 5 个以上
    for (int i = 0; i < size; i++) {
      score += _runPenalty(<int>[
        for (int j = 0; j < size; j++) modules[i][j] ?? 0
      ]);
      score += _runPenalty(<int>[
        for (int j = 0; j < size; j++) modules[j][i] ?? 0
      ]);
    }
    // 规则 2：2x2 同色块
    for (int r = 0; r < size - 1; r++) {
      for (int c = 0; c < size - 1; c++) {
        final int v = modules[r][c] ?? 0;
        if (v == (modules[r][c + 1] ?? 0) &&
            v == (modules[r + 1][c] ?? 0) &&
            v == (modules[r + 1][c + 1] ?? 0)) {
          score += 3;
        }
      }
    }
    // 规则 3：类似定位图形的 1011101 0000
    final List<int> pattern = <int>[1, 0, 1, 1, 1, 0, 1, 0, 0, 0, 0];
    final List<int> reversed = pattern.reversed.toList();
    for (int i = 0; i < size; i++) {
      for (int j = 0; j <= size - 11; j++) {
        bool hit = true;
        for (int k = 0; k < 11; k++) {
          if ((modules[i][j + k] ?? 0) != pattern[k]) {
            hit = false;
            break;
          }
        }
        if (hit) score += 40;
        hit = true;
        for (int k = 0; k < 11; k++) {
          if ((modules[i][j + k] ?? 0) != reversed[k]) {
            hit = false;
            break;
          }
        }
        if (hit) score += 40;
        hit = true;
        for (int k = 0; k < 11; k++) {
          if ((modules[j + k][i] ?? 0) != pattern[k]) {
            hit = false;
            break;
          }
        }
        if (hit) score += 40;
        hit = true;
        for (int k = 0; k < 11; k++) {
          if ((modules[j + k][i] ?? 0) != reversed[k]) {
            hit = false;
            break;
          }
        }
        if (hit) score += 40;
      }
    }
    // 规则 4：黑块比例偏离 50%
    int dark = 0;
    for (int r = 0; r < size; r++) {
      for (int c = 0; c < size; c++) {
        if (modules[r][c] == 1) dark++;
      }
    }
    final int total = size * size;
    final int percent = (dark * 100) ~/ total;
    score += ((percent - 50).abs() ~/ 5) * 10;
    return score;
  }

  int _runPenalty(List<int> line) {
    int score = 0;
    int run = 1;
    for (int i = 1; i < line.length; i++) {
      if (line[i] == line[i - 1]) {
        run++;
      } else {
        if (run >= 5) score += 3 + (run - 5);
        run = 1;
      }
    }
    if (run >= 5) score += 3 + (run - 5);
    return score;
  }

  List<List<bool>> toBooleans() => List<List<bool>>.generate(
        size,
        (r) => List<bool>.generate(size, (c) => (modules[r][c] ?? 0) == 1),
      );
}

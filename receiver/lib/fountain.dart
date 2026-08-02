import 'dart:math' as math;
import 'dart:typed_data';

/// LT (Luby Transform) 喷泉码解码器 — 剥洋葱（Peeling）算法。
///
/// 与 Python 发送端逐位对齐：同一 (sessionId, seq) 用相同的 splitmix32 PRNG
/// 和鲁棒孤子分布生成相同的源块索引集合，因此帧里不需携带系数向量。
/// 接收端凑够 ~K×1.15 个任意帧即可剥出全部源块，解码 O(K) 而非 O(K³)。

// ============================================================
// 确定性数学函数（与 Python 发送端逐位一致）
// ============================================================

const double _ln2 = 0.6931471805599453;
const double _solitonC = 0.5;
const double _solitonDelta = 0.5;

/// 确定性自然对数。范围归约 + atanh 级数，避免各语言 Math.log 的 ulp 差异。
double dlog(double x) {
  int e = 0;
  double m = x;
  while (m >= 1.5) {
    m /= 2.0;
    e++;
  }
  while (m < 0.75) {
    m *= 2.0;
    e--;
  }
  final z = (m - 1.0) / (m + 1.0);
  final z2 = z * z;
  double term = z;
  double s = 0.0;
  for (int n = 1; n <= 21; n += 2) {
    s += term / n;
    term *= z2;
  }
  return e * _ln2 + 2.0 * s;
}

/// splitmix32 PRNG（decimen 变体）。有状态，跨语言逐位一致。
class SplitMix32 {
  int _s;

  SplitMix32(int seed) : _s = seed & 0xFFFFFFFF;

  /// 返回下一个 32 位无符号随机数。
  int next() {
    _s = (_s + 0x9E3779B9) & 0xFFFFFFFF;
    int t = _s ^ (_s >> 16);
    t = (t * 0x21F0AAAD) & 0xFFFFFFFF;
    t ^= t >> 15;
    t = (t * 0x735A2D97) & 0xFFFFFFFF;
    t ^= t >> 15;
    return t;
  }
}

/// 由 sessionId + seq 确定性派生帧种子。
int frameSeed(int sessionId, int seq) {
  int h = (((sessionId + 1) * 0x9E3779B1) & 0xFFFFFFFF) ^
      ((seq + 0x85EBCA6B) & 0xFFFFFFFF);
  h &= 0xFFFFFFFF;
  h = ((h ^ (h >> 13)) * 0xC2B2AE35) & 0xFFFFFFFF;
  return (h ^ (h >> 16)) & 0xFFFFFFFF;
}

/// 鲁棒孤子分布 CDF。返回长为 k 的 Float64List。
Float64List solitonCdf(int k) {
  final cdf = Float64List(k);
  if (k == 1) {
    cdf[0] = 1.0;
    return cdf;
  }

  final double rr = _solitonC * dlog(k / _solitonDelta) * math.sqrt(k);
  final double r = rr > 1.0 ? rr : 1.0;
  final int spike = (k / r).ceil().clamp(0, k);

  double total = 0.0;
  for (int d = 1; d <= k; d++) {
    final double rho = (d == 1) ? (1.0 / k) : (1.0 / (d * (d - 1)));
    double tau = 0.0;
    if (d < spike) {
      tau = r / (d * k);
    } else if (d == spike) {
      tau = (r * math.max(0.0, dlog(r / _solitonDelta))) / k;
    }
    total += rho + tau;
    cdf[d - 1] = total;
  }

  final invTotal = 1.0 / total;
  for (int i = 0; i < k; i++) {
    cdf[i] *= invTotal;
  }
  cdf[k - 1] = 1.0;
  return cdf;
}

/// 返回该帧参与异或的源块索引列表。
List<int> frameIndices(int k, Float64List cdf, int sessionId, int seq) {
  // 系统阶段：seq < K → 块=seq；K ≤ seq < 2K → 块=seq-K（每块发两遍）
  if (seq < k) return [seq];
  if (seq < 2 * k) return [seq - k];

  final rng = SplitMix32(frameSeed(sessionId, seq));

  // 逆 CDF 采样度数 d：rng.next() * 2^-32
  final double uu = rng.next() * (math.pow(2.0, -32) as double);
  int lo = 0, hi = k - 1;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (cdf[mid] >= uu) {
      hi = mid;
    } else {
      lo = mid + 1;
    }
  }
  final int d = (lo + 1).clamp(0, k);

  if (d > (k >> 3)) {
    // 大度数：部分 Fisher-Yates
    final scratch = Uint32List(k);
    for (int i = 0; i < k; i++) {
      scratch[i] = i;
    }
    final out = <int>[];
    for (int i = 0; i < d; i++) {
      final j = i + (rng.next() % (k - i));
      final t = scratch[i];
      scratch[i] = scratch[j];
      scratch[j] = t;
      out.add(scratch[i]);
    }
    return out;
  } else {
    // 小度数：拒绝采样
    final seen = <int>{};
    while (seen.length < d) {
      seen.add(rng.next() % k);
    }
    return seen.toList();
  }
}


// ============================================================
// LT Peeling 解码器
// ============================================================

class _PendingFrame {
  final Set<int> indices;
  final Uint8List data;
  _PendingFrame(this.indices, this.data);
}

class LTDecoder {
  bool _init = false;
  int _sessionId = 0;

  int k = 0;
  int blockLen = 0;
  int totalLen = 0;
  int solvedCount = 0;
  int framesNew = 0;
  int framesDup = 0;

  final Set<int> _seen = {}; // 已处理的 seq（去重）
  final List<Uint8List?> _solved = []; // 索引→已解源块
  final List<Set<_PendingFrame>> _byBlock = []; // 索引→等待该块的帧集合

  Float64List? _cdf;

  bool get ready => _init;
  bool get isComplete => _init && solvedCount >= k;
  double get progress => k == 0 ? 0.0 : solvedCount / k;

  /// 喂入一个解码后的帧（已 AES 解密）。返回是否推进了解码。
  /// [seq] 帧序号
  /// [kk] 源块总数
  /// [blockLen] 每块字节数
  /// [sessionId] 会话标识
  /// [totalLen] 原始文件总长
  /// [payload] 编码符号数据（blockLen 字节）
  bool addFrame(int seq, int kk, int bLen, int sessionId, int tLen, Uint8List payload) {
    // 会话变更 → 自动重置
    if (!_init || sessionId != _sessionId) {
      _reset(kk, bLen, sessionId, tLen);
    }
    if (kk != k || bLen != blockLen || tLen != totalLen) return false;

    // 去重
    if (_seen.contains(seq)) {
      framesDup++;
      return false;
    }
    _seen.add(seq);
    framesNew++;
    if (isComplete) return false;

    // 计算该帧涉及的源块索引
    final idxSet = frameIndices(k, _cdf!, sessionId, seq).toSet();
    final data = Uint8List.fromList(payload);

    // 用已解块消去已知项
    for (final b in idxSet.toList()) {
      final s = _solved[b];
      if (s != null) {
        _xorInto(data, s);
        idxSet.remove(b);
      }
    }

    if (idxSet.isEmpty) return false; // 完全冗余
    if (idxSet.length == 1) {
      _resolve(idxSet.first, data);
      return true;
    }

    // 存入待处理队列
    final pf = _PendingFrame(idxSet, data);
    for (final b in idxSet) {
      _byBlock[b].add(pf);
    }
    return true;
  }

  /// 剥洋葱：解出一个块后，递归消去所有依赖它的帧。
  void _resolve(int b0, Uint8List w0) {
    final queue = <(int, Uint8List)>[(b0, w0)];
    while (queue.isNotEmpty) {
      final (b, w) = queue.removeAt(0);
      if (_solved[b] != null) continue;
      _solved[b] = w;
      solvedCount++;

      final waiting = _byBlock[b];
      for (final pf in waiting.toList()) {
        _xorInto(pf.data, w);
        pf.indices.remove(b);
        _byBlock[b].remove(pf);
        if (pf.indices.length == 1) {
          final r = pf.indices.first;
          _byBlock[r].remove(pf);
          if (_solved[r] == null) {
            queue.add((r, pf.data));
          }
        }
      }
    }
  }

  /// 拼接已解块为完整 tar.gz 字节（含末尾补零，gzip 会忽略）。
  Uint8List assemble() {
    final out = Uint8List(totalLen);
    for (int b = 0; b < k; b++) {
      final start = b * blockLen;
      final len = (start + blockLen <= totalLen) ? blockLen : (totalLen - start);
      if (len > 0) {
        out.setRange(start, start + len, _solved[b]!);
      }
    }
    return out;
  }

  void _reset(int kk, int bLen, int sessionId, int tLen) {
    k = kk;
    blockLen = bLen;
    _sessionId = sessionId;
    totalLen = tLen;
    solvedCount = 0;
    framesNew = 0;
    framesDup = 0;
    _seen.clear();
    _solved.clear();
    _byBlock.clear();
    for (int i = 0; i < k; i++) {
      _solved.add(null);
      _byBlock.add({});
    }
    _cdf = solitonCdf(k);
    _init = true;
  }

  void reset() {
    _init = false;
    solvedCount = 0;
    k = 0;
    blockLen = 0;
    totalLen = 0;
  }

  void _xorInto(Uint8List a, Uint8List b) {
    final len = a.length;
    var i = 0;
    // Process 4 bytes at a time via Int32 view (Dart int ^ is C-level fast)
    // Note: Int32List.view uses byteOffset + element count, so words = len~/4 elements
    if (len >= 4) {
      final words = len >> 2;
      final a32 = Int32List.view(a.buffer, a.offsetInBytes, words);
      final b32 = Int32List.view(b.buffer, b.offsetInBytes, words);
      for (var w = 0; w < words; w++) {
        a32[w] ^= b32[w];
      }
      i = words << 2;
    }
    // Tail bytes (0-3)
    for (; i < len; i++) {
      a[i] ^= b[i];
    }
  }
}

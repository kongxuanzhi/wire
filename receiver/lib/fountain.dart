import 'dart:typed_data';

/// GF(2) 随机线性喷泉码解码器（在线高斯消元）。
///
/// 与 Python 发送端逐位对齐：同一 `seed` 用相同 PRNG 生成相同的 K 位系数向量，
/// 因此帧里不需携带系数向量。接收端凑够 K 个线性无关符号即可解出全部源块。
///
/// PRNG：splitmix32 终结器（mix32），32 位无符号运算，跨语言可复现。
int mix32(int z) {
  z &= 0xFFFFFFFF;
  z = (z + 0x9E3779B9) & 0xFFFFFFFF;
  z ^= z >> 16;
  z = (z * 0x85EBCA6B) & 0xFFFFFFFF;
  z ^= z >> 13;
  z = (z * 0xC2B2AE35) & 0xFFFFFFFF;
  z ^= z >> 16;
  return z & 0xFFFFFFFF;
}

/// 由种子生成长度 ceil(k/32) 的 32 位系数字数组，超过 k 的高位清零。
Uint32List coeffWords(int seed, int k) {
  final n = (k + 31) >> 5;
  final base = mix32(seed ^ 0xDEADBEEF);
  final w = Uint32List(n);
  for (var i = 0; i < n; i++) {
    w[i] = mix32((base + (i + 1) * 0x9E3779B9) & 0xFFFFFFFF);
  }
  final rem = k & 31;
  if (rem != 0) w[n - 1] &= (1 << rem) - 1;
  return w;
}

class FountainDecoder {
  int k = 0;
  int bs = 0;
  int rank = 0;
  bool _init = false;

  late List<Uint32List?> _pivotCoeffs; // 槽 p 存主元列为 p 的行
  late List<Uint8List?> _pivotData;

  bool get ready => _init;
  bool get isComplete => _init && rank == k;
  double get progress => k == 0 ? 0.0 : rank / k;

  void _ensure(int kk, int blocksize) {
    if (_init) return;
    k = kk;
    bs = blocksize;
    _pivotCoeffs = List<Uint32List?>.filled(k, null);
    _pivotData = List<Uint8List?>.filled(k, null);
    _init = true;
  }

  /// 加入一个编码符号；返回是否提升了秩（即线性无关的新符号）。
  bool addSymbol(int seed, int kk, Uint8List payload) {
    _ensure(kk, payload.length);
    if (kk != k || payload.length != bs) return false; // 参数不一致，丢弃
    final coeffs = coeffWords(seed, k);
    final data = Uint8List.fromList(payload);
    var piv = _lowestSet(coeffs);
    while (piv != -1 && _pivotCoeffs[piv] != null) {
      _xorInto(coeffs, data, _pivotCoeffs[piv]!, _pivotData[piv]!);
      piv = _lowestSet(coeffs);
    }
    if (piv == -1) return false; // 线性相关，无用
    _pivotCoeffs[piv] = coeffs;
    _pivotData[piv] = data;
    rank++;
    return true;
  }

  /// 秩满后回代求解，返回拼接的 K×bs 字节（含末尾补零，gzip 会忽略）。
  Uint8List solve() {
    for (var p = k - 1; p >= 0; p--) {
      final coeffs = _pivotCoeffs[p]!;
      final data = _pivotData[p]!;
      for (var q = p + 1; q < k; q++) {
        if (((coeffs[q >> 5] >> (q & 31)) & 1) != 0) {
          final bq = _pivotData[q]!;
          for (var b = 0; b < bs; b++) {
            data[b] ^= bq[b];
          }
        }
      }
    }
    final out = Uint8List(k * bs);
    for (var p = 0; p < k; p++) {
      out.setRange(p * bs, (p + 1) * bs, _pivotData[p]!);
    }
    return out;
  }

  void reset() {
    _init = false;
    rank = 0;
    k = 0;
    bs = 0;
  }

  int _lowestSet(Uint32List w) {
    for (var i = 0; i < w.length; i++) {
      final v = w[i];
      if (v != 0) return i * 32 + _ctz(v);
    }
    return -1;
  }

  int _ctz(int v) {
    var n = 0;
    v &= 0xFFFFFFFF;
    while ((v & 1) == 0) {
      v >>= 1;
      n++;
    }
    return n;
  }

  void _xorInto(Uint32List ac, Uint8List ad, Uint32List bc, Uint8List bd) {
    for (var i = 0; i < ac.length; i++) {
      ac[i] ^= bc[i];
    }
    for (var i = 0; i < ad.length; i++) {
      ad[i] ^= bd[i];
    }
  }
}

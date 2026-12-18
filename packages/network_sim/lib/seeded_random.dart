/// The ONLY source of randomness in `simulation/`. xorshift128 so the sequence
/// is reproducible across platforms and Dart versions — `dart:math`'s Random
/// gives no such guarantee, which determinism tests and replay depend on.
class SeededRandom {
  int _x, _y, _z, _w;

  SeededRandom(int seed)
    : _x = seed == 0 ? 0x9E3779B9 : seed & 0xFFFFFFFF,
      _y = 0x243F6A88,
      _z = 0xB7E15162,
      _w = 0xDEADBEEF;

  int nextInt(int max) => max <= 0 ? 0 : _next() % max;

  double nextDouble() => _next() / 0x100000000;

  /// Uniform in [min, max).
  double range(double min, double max) => min + nextDouble() * (max - min);

  T pick<T>(List<T> items) => items[nextInt(items.length)];

  int _next() {
    final t = (_x ^ ((_x << 11) & 0xFFFFFFFF)) & 0xFFFFFFFF;
    _x = _y;
    _y = _z;
    _z = _w;
    _w = (_w ^ (_w >> 19) ^ t ^ (t >> 8)) & 0xFFFFFFFF;
    return _w;
  }

  /// Snapshot/restore so a save or a replay resumes the exact stream.
  List<int> get state => [_x, _y, _z, _w];
  set state(List<int> s) {
    _x = s[0];
    _y = s[1];
    _z = s[2];
    _w = s[3];
  }
}

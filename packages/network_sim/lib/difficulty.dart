/// The difficulty curve: one scalar D per level, and the human limits no
/// generated level may breach.
///
/// D is the peak request rate (requests per second across every door, at the
/// spike of the level's last required wave). Chapters 1–2 ramp linearly from
/// [teachStart] to the first tier's floor. From chapter 3 on, every chapter
/// group ([tierSize] chapters) is a tier whose floor closes in on [dCap]:
/// `dCap - (dCap - d0) / g^(tier - 1)`, big steps early and small ones late;
/// inside a chapter D ramps linearly from that chapter's floor to the next
/// chapter's. Chapters in the same tier share a floor. A region's last level
/// (its boss) plays [bossSpike] times its place on the curve.
///
/// Plain numbers with in-binary defaults, so Remote Config can override the
/// parameters (never the rule).
///
/// B-1 retune (2.0): since the Plan phase (F-6) the zero-spend bot builds
/// with the clock stopped and cleared 100% of every chapter on the old
/// curve (10 -> 36). It now fails where boxes run out of room, about D 50 on
/// the early shop and 60-66 once balancers, caches, queues and edges are for
/// sale, and the late chapters' twists and hazards bring that edge closer.
/// So the curve climbs fast through Region 2 (15 -> 30) and Region 3
/// (30 -> 49) and then flattens toward 66, where the late rules do the rest.
/// Higher D is not harder in a useful way: past it whole templates go from
/// cleared to never cleared within a few points of D.
class DifficultyCurve {
  const DifficultyCurve({
    this.chapterLevels = const [
      5, 6, 6, 6, 6, // ch1–5
      10, 10, 10, // ch6–8
      10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, // ch9–19
      13, // ch20, the first exam: 180 levels so far, as released
      12, 12, 12, 12, 12, 12, 12, 12, 12, 12, // ch21–30: 300 levels in all
    ],
    this.teachingChapters = 2,
    this.tierSize = 3,
    this.teachStart = 6.0,
    this.d0 = 15.0,
    this.g = 1.43,
    this.dCap = 66.0,
    this.regionChapters = 5,
    this.bossSpike = 1.1,
    this.maxActionsPerMinute = 30,
    this.minSpikeTelegraph = 1.5,
    this.minGatewayGap = 40,
    this.maxStrugglingNodes = 4,
    this.minTapTarget = 44,
    // Floors per chapter, falling region by region (B-1). Region means are
    // also held under [botClearCeiling] at full traffic.
    this.botClearTarget = const [
      90, 90, // ch1–2 (Region 1 plays hand-built levels instead)
      90, 90, 90, 90, 90, // Region 2: ch3–7
      85, 85, 85, 85, 85, // Region 3: ch8–12
      80, 80, 80, 80, 80, // Region 4: ch13–17
      75, 75, 75, 75, 75, // Region 5: ch18–22
      70, 70, 70, 70, 70, // Region 6: ch23–27
      60, 60, 60, // Region 7: ch28–30
    ],
    this.botClearCeiling = const [100, 100, 99, 99, 97, 92],
  });

  /// Levels per chapter, chapter 1 first.
  final List<int> chapterLevels;

  /// Chapters that ramp linearly before the tiers start.
  final int teachingChapters;

  /// Chapters per tier from [teachingChapters] + 1 on.
  final int tierSize;

  /// D of the very first level.
  final double teachStart;

  /// D at the floor of tier 1 (the first chapter after teaching).
  final double d0;

  /// How fast the tiers close in on [dCap]: the gap left shrinks by this
  /// factor a tier. Big steps early, smaller ones late.
  final double g;

  /// D approaches this and never exceeds it (bosses aside).
  final double dCap;

  /// Chapters per region after the teaching chapters; a region's last
  /// level is its boss. Matches the app's `LevelSpec.chaptersPerRegion`.
  final int regionChapters;

  /// A boss plays this many times its place on the curve: a spike, not a
  /// step (the next region starts back on the curve).
  final double bossSpike;

  // ---- human-limit ceilings (R2) -------------------------------------------

  /// Taps a level may demand, sustained.
  final int maxActionsPerMinute;

  /// Seconds between a spike's warning and its arrival.
  final double minSpikeTelegraph;

  /// Seconds between one new door and the next.
  final double minGatewayGap;

  /// Doors the player can be asked to serve at once.
  final int maxStrugglingNodes;

  /// Logical pixels: every node stays this big at default zoom.
  final double minTapTarget;

  /// Percent of levels per chapter the zero-spend bot must clear.
  final List<int> botClearTarget;

  /// Percent of a region's levels the bot may clear at most, at full
  /// traffic, from Region 2 on: above it the region is too easy (B-1).
  /// Eased traffic (Q5) is held to the floors only.
  final List<int> botClearCeiling;

  /// The region [chapter] belongs to: 1 for the teaching chapters, then one
  /// every [regionChapters] chapters.
  int regionOf(int chapter) => chapter <= teachingChapters
      ? 1
      : 2 + (chapter - teachingChapters - 1) ~/ regionChapters;

  int get chapters => chapterLevels.length;

  int get totalLevels => chapterLevels.fold(0, (a, b) => a + b);

  int levelsIn(int chapter) => chapterLevels[chapter - 1];

  /// 0 for a teaching chapter, 1 for the first tier, and so on.
  int tierOf(int chapter) => chapter <= teachingChapters
      ? 0
      : (chapter - teachingChapters - 1) ~/ tierSize + 1;

  double _tierFloor(int tier) {
    var gap = dCap - d0;
    for (var i = 1; i < tier; i++) {
      gap /= g;
    }
    return dCap - gap;
  }

  /// D at the first level of [chapter]. Past the last chapter, one more
  /// tier, so the last chapter still ramps.
  double floorOf(int chapter) {
    if (chapter > teachingChapters) return _tierFloor(tierOf(chapter));
    final teachingLevels = chapterLevels
        .take(teachingChapters)
        .fold(0, (a, b) => a + b);
    var before = 0;
    for (var c = 1; c < chapter; c++) {
      before += chapterLevels[c - 1];
    }
    return teachStart + (d0 - teachStart) * before / teachingLevels;
  }

  /// D for [level] (1-based) of [chapter]: linear from this chapter's floor to
  /// the next chapter's, so D(n + 1) >= D(n) across every boundary.
  double d(int chapter, int level) {
    final n = levelsIn(chapter);
    final from = floorOf(chapter);
    final to = chapter < chapters
        ? floorOf(chapter + 1)
        : _tierFloor(tierOf(chapter) + 1);
    final d = from + (to - from) * (level - 1) / n;
    return isBoss(chapter, level) ? d * bossSpike : d;
  }

  /// The last level of a region after the teaching chapters (Region 1's
  /// boss is hand-placed by the app).
  bool isBoss(int chapter, int level) =>
      chapter > teachingChapters &&
      level == levelsIn(chapter) &&
      ((chapter - teachingChapters) % regionChapters == 0 ||
          chapter == chapters);

  /// Every (chapter, level) in play order.
  Iterable<(int, int)> get allLevels sync* {
    for (var c = 1; c <= chapters; c++) {
      for (var l = 1; l <= levelsIn(c); l++) {
        yield (c, l);
      }
    }
  }

  factory DifficultyCurve.fromJson(Map<String, Object?> json) {
    List<int>? ints(String key) =>
        (json[key] as List?)?.map((e) => (e as num).toInt()).toList();
    double? dbl(String key) => (json[key] as num?)?.toDouble();
    int? int_(String key) => (json[key] as num?)?.toInt();
    const base = DifficultyCurve();
    return DifficultyCurve(
      chapterLevels: ints('chapterLevels') ?? base.chapterLevels,
      teachingChapters: int_('teachingChapters') ?? base.teachingChapters,
      tierSize: int_('tierSize') ?? base.tierSize,
      teachStart: dbl('teachStart') ?? base.teachStart,
      d0: dbl('d0') ?? base.d0,
      g: dbl('g') ?? base.g,
      dCap: dbl('dCap') ?? base.dCap,
      regionChapters: int_('regionChapters') ?? base.regionChapters,
      bossSpike: dbl('bossSpike') ?? base.bossSpike,
      maxActionsPerMinute:
          int_('maxActionsPerMinute') ?? base.maxActionsPerMinute,
      minSpikeTelegraph: dbl('minSpikeTelegraph') ?? base.minSpikeTelegraph,
      minGatewayGap: dbl('minGatewayGap') ?? base.minGatewayGap,
      maxStrugglingNodes: int_('maxStrugglingNodes') ?? base.maxStrugglingNodes,
      minTapTarget: dbl('minTapTarget') ?? base.minTapTarget,
      botClearTarget: ints('botClearTarget') ?? base.botClearTarget,
      botClearCeiling: ints('botClearCeiling') ?? base.botClearCeiling,
    );
  }
}

import Foundation
import WhoopProtocol

// DaytimeStress.swift: an intraday (hour-by-hour) read of the autonomic stress proxy the daily
// Stress monitor shows, computed from the day's banked HR (+ R-R for display).
//
// Each waking hour is read as ADDITIONAL HEART RATE: the hour's mean HR minus a calm daytime
// floor, in bpm. The floor is the wearer's personal one (the P10 of waking-hour means, folded
// across past days, `.baselineRelative`) or, before that history exists, the day's own P10
// (`.dayRelative`). The excess goes onto the shared 0–3 scale through ONE fixed-bpm logistic
// (`level(excessBPM:)`): at the floor ≈ 0.6 (calm), `calmExcessBPM` above it = 1.0 (the calm/medium
// edge), `baselineRelativeHighMarginBPM` above it = 2.0 (the HIGH edge). Same bands as the daily
// score, so 0 calm · 3 high.
//
// Why bpm and not a z-score (2026-12 rework): the earlier day-relative read centred on the day's
// own calm quartile and DIVIDED BY THE DAY'S OWN SPREAD, so a typical hour landed near 2.4 whatever
// the pulse (a flat 55–57 bpm day read 88 % high, real days 58 % high), and the personal lens put
// its calm floor at 1.5, so calm needed a pulse 15 bpm UNDER the floor (0 % calm on real data).
// A fixed bpm scale cannot inflate a flat day, and it tracks a varying input: a day 10 bpm warmer
// against the same floor reads higher, not the same. Plausible on real data, never validated: there
// is no independent hourly stress reference.
//
// Daytime RMSSD does not enter the day-relative read (see `daytimeRMSSDScoringEnabled` for why it
// is artifact-dominated off the wrist); it is still reported per hour for display.
//
// "Sustained high stress" is an honest, conservative flag: the most recent `sustainedHours` covered
// hours must ALL sit in the HIGH band (≥ highBandFloor). It drives a passive in-app suggestion to
// run a Breathe session, never a notification.
//
// APPROXIMATE and non-clinical: an hour with too little data (few HR samples / too few
// clean beats) is reported as `.noData` and never invented.

public enum DaytimeStress {

    // MARK: - Tunables

    /// Minimum HR samples in an hour before its mean HR is trusted (~5 min at 1 Hz).
    public static let minHourHRSamples: Int = 300
    /// Bucket width for the timeline, in seconds (one hour).
    public static let bucketSeconds: Int = 3_600
    /// How far the DISPLAY timeline slides its window between points.
    ///
    /// The scored unit stays a full `bucketSeconds` hour. This only decides how often that hour is
    /// re-read, so a half-step gives two points an hour, each still an hour of data, rather than
    /// half-hours of thinner data. Shrinking `bucketSeconds` itself would have been a scoring change
    /// wearing a display change's clothes: the calm reference is a quartile ACROSS buckets, the
    /// post-exercise shadow looks back exactly one bucket, and `sustainedHours` counts them.
    ///
    /// Half rather than a quarter because adjacent points then share half their samples instead of
    /// three quarters. The curve is smoother either way, and a denser line invites the reader to see
    /// detail it cannot resolve: a 30-minute spike still moves an hour's worth of weight, just sooner.
    /// Half is the least overlap that still doubles the resolution, and it keeps every on-the-hour
    /// point exactly where the hourly pass put it. Byte-twin of the Kotlin `timelineStepSeconds`.
    public static let timelineStepSeconds: Int = 1_800
    /// Band floor for "high" on the shared 0–3 scale (matches StressBand .high).
    public static let highBandFloor: Double = 2.0
    /// Band floor for "medium" on the shared 0–3 scale (matches StressBand .medium and `calmShare`).
    public static let calmBandCeiling: Double = 1.0
    /// Additional heart rate (bpm above the calm daytime floor) at which an hour leaves the calm band.
    /// With `baselineRelativeHighMarginBPM` it fixes the one excess→level curve every mode uses: at the
    /// floor itself an hour reads ≈ 0.6, so an hour as calm as the wearer's calm floor reads calm. A
    /// CALIBRATION CHOICE (2026-12), not a validated figure: chosen so the floor reads calm and the
    /// medium band spans the ten bpm below the one externally compared figure (15).
    public static let calmExcessBPM: Double = 5.0
    /// Consecutive most-recent covered hours that must all be HIGH to flag sustained stress.
    public static let sustainedHours: Int = 3
    /// First/last local hour-of-day treated as "waking" for the timeline (06:00–22:00).
    public static let wakingStartHour: Int = 6
    public static let wakingEndHour: Int = 22

    // MARK: - Motion gate
    //
    // Cardiac signals alone cannot separate psychological stress from EXERTION: a brisk walk and a
    // tense meeting both raise HR and suppress HRV. Without a motion channel an ambulatory hour is
    // scored as "stress". The gate reads the SMOOTHED activity intensity (`WorkoutDetector`'s
    // `motionSmoothS` trailing mean), the series `motionThreshold` is calibrated on; per-record raw
    // intensity crossed that floor in only about a fifth of the records of a fully walked hour on
    // real data, so walks went unmasked and read as stress. When the caller supplies the day's gravity (wrist accelerometer), an hour
    // that was substantially ambulatory is MASKED (`level == nil`, `HourPoint.maskedForActivity ==
    // true`) rather than scored, and it is excluded from the calm reference and the coverage totals.
    // No gravity → no masking → byte-identical prior behaviour, so the gate only applies when motion
    // is actually observable. Orthogonal to `ScoringMode` below: masking decides WHICH hours score,
    // the mode decides WHAT reference they score against.

    /// An hour whose gravity-derived activity is ambulatory for at least this fraction of its records
    /// is EXERTION, not stress: masked, not scored. "Ambulatory" = a SMOOTHED activity intensity
    /// above `WorkoutDetector.motionThreshold` (0.20 L2-g, the codebase's calibrated walk floor: desk
    /// ≈ 0.05–0.10 g, walking ≈ 0.2–0.4 g). 0.30 means "at least 30 % of the hour was walking or
    /// moving"; below it, a stray reach or one trip to the kitchen does not mask a desk hour. An
    /// hourly grain is coarse. This is the gate that later allows finer epochs, at which point the
    /// fraction can tighten. Range (0, 1].
    public static let activityMaskFraction: Double = 0.30
    /// Post-exercise shadow: HR stays elevated for a while AFTER exertion ends, so the single hour
    /// that immediately FOLLOWS a directly-ambulatory hour is ALSO masked WHILE its mean HR is still
    /// above the calm reference by this margin (bpm). A following hour whose HR has already returned
    /// to the calm reference is scored normally, so the shadow self-limits to genuine cardiac
    /// recovery. Deliberately ONE hour deep (keyed on the directly-active hour, not chained through
    /// prior shadows) so a genuinely tense afternoon that happens to follow a workout is not masked
    /// away. Range ≥ 0.
    public static let postActivityShadowBPM: Double = 8.0

    /// Compared once (26-day Oura-reference correlation, HR-only, one person): a personal daytime-HR
    /// elevation of ~15 bpm over a POOLED/ROLLING baseline (the 10th-percentile daytime HR pooled
    /// across days, ~65 bpm in the reference set) is where elevated HR starts reading as
    /// Oura-comparable "high" stress (r≈0.6 against Oura's own stress signal). A PER-DAY
    /// (day-relative) baseline scored WORSE in the same comparison (r 0.43–0.53): an all-day
    /// elevated day pulls its own floor up and masks the stress, which is exactly why
    /// `.baselineRelative` leans on `Baselines`' cross-day rolling EWMA instead of a day-local
    /// reference. It is the HIGH edge of `level(excessBPM:)` in every mode. TUNING SEAM: HR-only;
    /// re-check it once an HR+HRV comparison exists.
    public static let baselineRelativeHighMarginBPM: Double = 15.0

    /// Gate for whether the personal daytime-RMSSD baseline feeds the live 0–3 score. `false`:
    /// `.baselineRelative` scores HR-only, exactly the channel the r≈0.6 margin above was validated
    /// on. The RMSSD half of the pipeline (`dayDaytimeAggregate`, `foldDaytimeBaselines`, the
    /// `daytime_rmssd` config, and the hourly RMSSD z-term) is built and unit-tested, but stays OUT
    /// of the live score until it has its OWN Oura-reference validation pass.
    ///
    /// WHY OFF (validated against real WHOOP data, 2026-07): daytime RMSSD off the wrist is
    /// artifact-dominated: hourly values swing ~40→430 ms as posture / motion / talking break the
    /// R-R stream, an order of magnitude noisier than the overnight recumbent HRV the nightly
    /// baselines use. The RMSSD z-term adds to the HR logit at full weight, so an artifact hour can
    /// swing the combined score by ±3 (the full band) on noise alone. Enabling it before it is shown
    /// to IMPROVE the correlation risks pushing the combined score BELOW the HR-only r≈0.6 ceiling.
    /// The exact regression `baselineRelativeHighMarginBPM`'s comment warns against. Flip to `true`
    /// only once daytime HR+RMSSD is validated to beat HR-only on an Oura-style stress reference.
    public static let daytimeRMSSDScoringEnabled: Bool = false

    // MARK: - Scoring mode

    /// WHERE each hour's "calm" reference point + spread come from. Every other step (bucketing,
    /// the waking-hour filter, the squash curve, sustained-high, high-stress-minutes) is identical
    /// between modes; only the reference differs.
    ///
    /// Relationship to the rest of the Stress screen (StressView.swift): the DAILY 0–3 score
    /// (`StressModel`) already compares last night's NIGHTLY resting-HR/HRV to a plain trailing
    /// 30-day mean/SD, computed locally in StressView (not via `Baselines`). That's a once-a-day
    /// number from SLEEP vitals. The Advanced HRV card (`StressIndex`, `HRVFreqDomain`) is a
    /// today-only descriptive lens with no baseline at all. `.baselineRelative` is neither: it's an
    /// HOURLY breakdown of TODAY from DAYTIME/waking-hours HR+RMSSD against a PERSONAL cross-day
    /// rolling baseline. Daytime HR runs warmer than nocturnal resting HR (posture, thermic effect),
    /// so it needs its OWN baseline (`daytime_hr`/`daytime_rmssd`, below) rather than reusing the
    /// nightly `resting_hr`/`hrv` configs. Reusing the nightly ones would systematically over-read
    /// stress. The three surfaces are complementary lenses on the same underlying autonomic signal,
    /// not competing implementations of one baseline.
    public enum ScoringMode: Equatable, Sendable {
        /// DEFAULT, and the cold-start fallback of the personal lens. Each hour's additional heart
        /// rate is read against THIS DAY's own calm floor: the `daytimeHRAggregatePercentile` (P10)
        /// of the day's still waking-hour means, the same quantity the personal baseline folds per
        /// day. No personal history needed, so it cannot tell a warm day from a cool one; it does
        /// show which hours of the day ran above the day's calm floor, in bpm, through the same
        /// curve as `.baselineRelative`.
        case dayRelative

        /// Oura-style: each hour is z-scored against the PERSONAL rolling baseline for daytime HR
        /// (and, when available, daytime RMSSD): the SAME Winsorized-EWMA machinery
        /// (`Baselines.update` / `Baselines.foldHistory`) that backs the nightly HRV / resting-HR
        /// baselines elsewhere in the app, using `Baselines.metricCfg["daytime_hr"]` /
        /// `["daytime_rmssd"]` (see `Baselines.daytimeHRCfg` / `daytimeRMSSDCfg`). A caller builds
        /// `hr` (and, when it has the history, `rmssd`) by folding this person's past daytime
        /// aggregates. VALIDATED as each day's 10th-percentile daytime HR (a pooled "how low does
        /// my HR run when I'm calm and awake" floor), the same way the nightly baselines are folded
        /// from past nights.
        ///
        /// The HR reference point is `hr.baseline`, the calm FLOOR: an hour at it reads calm (≈ 0.6),
        /// and the HIGH band starts `baselineRelativeHighMarginBPM` above it. The band edges do NOT
        /// scale with this person's own day-to-day `hr.spread`: the compared model is a roughly
        /// FIXED bpm margin over the personal floor. `hr.spread` still rides along on the passed-in
        /// state for other consumers; this mode simply doesn't read it for the HR term.
        ///
        /// `rmssd` is `nil` when no personal RMSSD baseline exists yet, e.g. an imported, Oura-era day
        /// with no R-R stream, so there is no history to fold one from. The stressor then honestly
        /// falls back to HR-only scoring for the whole read and flags `Result.hrOnlyFallback`; this
        /// mirrors the per-hour graceful-nil already in per-hour RMSSD term, just at the
        /// whole-baseline grain instead of the single-hour grain. The RMSSD term (when present) DOES
        /// still scale by `rmssd.spread` via `Baselines.sigma`, only the HR term has a validated
        /// fixed-margin figure so far.
        case baselineRelative(hr: BaselineState, rmssd: BaselineState?)
    }

    // MARK: - Output

    /// One hour of the daytime timeline. `level` is the shared 0–3 stress proxy, or nil
    /// when the hour had too little signal to score honestly.
    public struct HourPoint: Equatable, Sendable {
        /// Hour-of-day on the LOCAL clock (0–23), the bucket this point covers.
        public let hour: Int
        /// Unix seconds at the start of the bucket (wall-clock).
        public let startTs: Int
        /// Shared 0–3 stress proxy for the hour, or nil when `.noData`.
        public let level: Double?
        /// Mean HR over the hour (bpm), or nil.
        public let meanHR: Double?
        /// RMSSD over the hour's clean R-R (ms), or nil (too few clean beats).
        public let rmssd: Double?
        /// True when this hour was left unscored because it was AMBULATORY (exertion), not because it
        /// lacked HR, so `level == nil` here means "masked as activity", not "no data". Lets the UI
        /// separate "you were moving" from "no reading" and keeps active hours out of the calm
        /// reference and the coverage totals. See the motion-gate constants above.
        public let maskedForActivity: Bool

        /// True when the hour was scored (had enough HR to place on the curve).
        public var hasData: Bool { level != nil }

        public init(hour: Int, startTs: Int, level: Double?, meanHR: Double?, rmssd: Double?,
                    maskedForActivity: Bool = false) {
            self.hour = hour
            self.startTs = startTs
            self.level = level
            self.meanHR = meanHR
            self.rmssd = rmssd
            self.maskedForActivity = maskedForActivity
        }
    }

    /// The full daytime read: the hourly timeline plus the sustained-high summary.
    public struct Result: Equatable, Sendable {
        /// Waking-hour timeline, earliest → latest. Hours with no signal carry `level == nil`.
        public let hours: [HourPoint]
        /// True when the most recent `sustainedHours` SCORED hours all sit in the HIGH band.
        public let sustainedHigh: Bool
        /// Count of trailing high hours backing `sustainedHigh` (0 when not sustained).
        public let sustainedRun: Int
        /// Mean stress across the SCORED hours, or nil when none were scorable.
        public let dayMean: Double?
        /// Peak scored hour (highest `level`), or nil.
        public let peak: HourPoint?
        /// Count of waking hours left unscored because they were AMBULATORY (the motion gate fired),
        /// i.e. `hours.filter { $0.maskedForActivity }.count`. Lets a caller report honest coverage
        /// ("N hours excluded. You were moving") instead of a silently short timeline. 0 when no
        /// gravity was supplied or nothing was masked; 0 for `.empty`.
        public let activityMaskedHours: Int
        /// ADDITIVE: total minutes across SCORED waking hours at/above `highBandFloor`, the
        /// Oura-comparable "time in high stress" figure. Each scored hour is one `bucketSeconds`
        /// bucket, so this is `(# high-band scored hours) * bucketSeconds / 60`. Compare against
        /// Oura's `stress_high_s / 60`. NOOP's timeline is hourly-grain vs Oura's ~5-minute grain,
        /// so treat this as a coarse approximation, not a precise match. 0 for `.empty` and for any
        /// day with no scored hours.
        public let highStressMinutes: Int
        /// ADDITIVE: true when `.baselineRelative` mode was requested but had no personal RMSSD
        /// baseline to score against (e.g. an imported Oura-era day with no R-R history), so the
        /// whole read honestly fell back to HR-only scoring. Always false in `.dayRelative` mode
        /// (there RMSSD never enters the score, so there is nothing to fall back from) and false
        /// for `.empty`.
        public let hrOnlyFallback: Bool

        /// DISPLAY-ONLY sliding read of the same day: `hours` plus a point every
        /// `timelineStepSeconds`, each still scored over a full `bucketSeconds` window against the
        /// SAME reference `hours` used. Defaults to `hours` so a caller that never asked for it, and
        /// every existing test, sees exactly what it saw before.
        ///
        /// Deliberately NOT the input to anything that counts hours. `sustainedHigh`,
        /// `highStressMinutes`, `dayMean` and `peak` all stay on the non-overlapping `hours`, because
        /// overlapping windows would count the same minute more than once.
        public let timeline: [HourPoint]

        public init(hours: [HourPoint], sustainedHigh: Bool, sustainedRun: Int,
                    dayMean: Double?, peak: HourPoint?, activityMaskedHours: Int = 0,
                    highStressMinutes: Int = 0, hrOnlyFallback: Bool = false,
                    timeline: [HourPoint]? = nil) {
            self.hours = hours
            self.timeline = timeline ?? hours
            self.sustainedHigh = sustainedHigh
            self.sustainedRun = sustainedRun
            self.dayMean = dayMean
            self.peak = peak
            self.activityMaskedHours = activityMaskedHours
            self.highStressMinutes = highStressMinutes
            self.hrOnlyFallback = hrOnlyFallback
        }

        /// The scored hours only (level non-nil), in time order.
        public var scored: [HourPoint] { hours.filter { $0.level != nil } }

        /// Empty read: used when the day had no usable intraday HR at all.
        public static let empty = Result(hours: [], sustainedHigh: false, sustainedRun: 0,
                                         dayMean: nil, peak: nil, activityMaskedHours: 0,
                                         highStressMinutes: 0, hrOnlyFallback: false)
    }

    // MARK: - Shared stress math (the daily StressModel's squash, an hourly bpm curve)

    static func mean(_ xs: [Double]) -> Double? {
        guard !xs.isEmpty else { return nil }
        return xs.reduce(0, +) / Double(xs.count)
    }

    /// Logistic squash of the raw z-sum onto 0–3 (baseline 0 → 1.5). Identical to
    /// StressMath.squash, so an hourly point shares the daily score's scale and bands.
    static func squash(_ raw: Double) -> Double {
        let s = 3.0 / (1.0 + exp(-raw))
        return min(max(s, 0), 3)
    }

    /// The logit an hour's additional heart rate (bpm above the calm floor) feeds `squash`: centred
    /// midway between `calmExcessBPM` and `baselineRelativeHighMarginBPM`, scaled so those two land
    /// exactly on `calmBandCeiling` (1.0) and `highBandFloor` (2.0). `3 / (1 + e^(∓ln 2))` is 1 and 2,
    /// so the half-width of the medium band is `ln 2` logit units.
    static func excessLogit(_ excessBPM: Double) -> Double {
        let mid = (calmExcessBPM + baselineRelativeHighMarginBPM) / 2
        let scale = (baselineRelativeHighMarginBPM - calmExcessBPM) / (2 * log(2.0))
        return (excessBPM - mid) / scale
    }

    /// The 0–3 level of an hour whose mean HR runs `excessBPM` above the calm daytime floor. The ONE
    /// curve both scoring modes use; only where the floor comes from differs.
    public static func level(excessBPM: Double) -> Double {
        squash(excessLogit(excessBPM))
    }

    /// The bucket a local timestamp falls in for a grid offset by `phase`.
    ///
    /// `phase = 0` is the on-the-hour grid every existing reading uses. `phase = timelineStepSeconds`
    /// is the same grid slid forward, so its windows straddle the hour boundaries rather than
    /// replacing them.
    private static func bucketOf(_ localTs: Int, phase: Int) -> Int {
        floorDiv(localTs - phase, bucketSeconds) * bucketSeconds + phase
    }

    // MARK: - Public API

    /// Build the daytime stress timeline from a day's banked HR + R-R.
    ///
    /// - Parameters:
    ///   - hr: the day's `[HRSample]` (any order; bucketed by ts here).
    ///   - rr: the day's `[RRInterval]`.
    ///   - gravity: the day's `[GravitySample]` (wrist accelerometer), for the motion gate. Defaults
    ///     empty: with no gravity NOTHING is masked and the read is byte-identical to before. When
    ///     present, ambulatory hours are masked out of the score (see the motion-gate constants).
    ///   - tzOffsetSeconds: seconds east of UTC, for placing each bucket on the LOCAL
    ///     clock (so "waking hours" and the hour labels are local). Defaults to UTC.
    ///   - mode: `.dayRelative` (DEFAULT: unchanged existing behaviour) or
    ///     `.baselineRelative` (Oura-style, vs a personal rolling baseline). ADDITIVE and
    ///     opt-in: existing callers that don't pass `mode` keep the exact prior behaviour.
    ///
    /// Returns `.empty` when there isn't a single hour with enough HR to score.
    ///   - includeTimeline: also compute `Result.timeline`, the sliding read is OPT-IN because half the callers do not want it.

    ///     The Stress screen reads `hours` and draws its own interactive timeline; making it pay for a
    ///     second pass of bucketing and one RMSSD per extra window, on the screen that already does three
    ///     200 000-row reads, would be cost for nothing. The widget and the Today card ask for it.
    /// How much of the scored day was calm: the share of hours whose level sits in the low band, over the
    /// hours that have a level at all. Nil before any hour scores.
    ///
    /// Shared because both phones say it in words on the stress tile, and a share each of them counted for
    /// itself would be the same fact with two answers. Hours an activity masked are left out: they are not
    /// calm, they are not scored, and counting them either way would be a claim about minutes the method
    /// deliberately did not read. The band is the one the whole app reads stress in: under one of three.
    public static func calmShare(_ hours: [HourPoint]) -> Double? {
        let scored = hours.filter { $0.level != nil && !$0.maskedForActivity }
        guard !scored.isEmpty else { return nil }
        let calm = scored.filter { ($0.level ?? 0) < calmBandCeiling }.count
        return Double(calm) / Double(scored.count)
    }

    public static func analyze(hr: [HRSample], rr: [RRInterval],
                               gravity: [GravitySample] = [],
                               tzOffsetSeconds: Int = 0,
                               mode: ScoringMode = .dayRelative,
                               includeTimeline: Bool = false) -> Result {
        // v7.0.2 perf (#707): buckets the day's full HR + R-R streams into per-hour aggregates and runs an
        // RMSSD per hour: invoked from the Stress view, so a `body` re-evaluation re-buckets the whole day.
        // Memoize on the streams' fingerprint + tz offset + scoring mode; result is a small `Result`, raw
        // arrays not held. The mode key folds in only (baseline, spread) for baseline-relative (the two
        // fields that can change the score) not the whole BaselineState (nValid/status/etc. never do).
        let modeKey: ModeKey
        switch mode {
        case .dayRelative:
            modeKey = .dayRelative
        case .baselineRelative(let hrBaseline, let rmssdBaseline):
            modeKey = .baselineRelative(hrBaseline: hrBaseline.baseline, hrSpread: hrBaseline.spread,
                                        rmssdBaseline: rmssdBaseline?.baseline, rmssdSpread: rmssdBaseline?.spread)
        }
        let key = StressKey(
            hr: StreamFingerprint.of(hr, ts: { $0.ts }, quant: { Int($0.bpm) }),
            rr: StreamFingerprint.of(rr, ts: { $0.ts }, quant: { Int($0.rrMs) }),
            // Fold all three axes into one quant so two different gravity streams cannot share a key
            // (same hr/rr with different motion must NOT reuse a cached result).
            gravity: StreamFingerprint.of(gravity, ts: { $0.ts }, quant: {
                gravityQuant($0.x) &+ gravityQuant($0.y) &* 257 &+ gravityQuant($0.z) &* 66_049
            }),
            // The flag is part of the KEY, not just the call. Without it a screen read (false)
            // would seed the cache with a hourly-only result and the next widget read (true) would be
            // handed it, silently losing the sliding series with nothing to show why.
            tz: tzOffsetSeconds, mode: modeKey, includeTimeline: includeTimeline)
        return analyzeCache.value(key) {
            analyzeUncached(hr: hr, rr: rr, gravity: gravity, tzOffsetSeconds: tzOffsetSeconds,
                            mode: mode, includeTimeline: includeTimeline)
        }
    }

    /// One gravity axis for the cache key. `Int(_:)` traps on a non-finite or out-of-range value, and one broken
    /// record must not crash the Stress screen, so those get a sentinel no real reading (±a few g) reaches.
    static func gravityQuant(_ v: Double) -> Int {
        guard v.isFinite, abs(v) < 1e6 else { return Int(Int32.min) }
        return Int((v * 128).rounded())
    }

    private struct StressKey: Hashable {
        let hr: StreamFingerprint; let rr: StreamFingerprint; let gravity: StreamFingerprint
        let tz: Int; let mode: ModeKey; let includeTimeline: Bool
    }

    /// Hashable fingerprint of `ScoringMode` for the memo cache, `BaselineState` itself isn't
    /// `Hashable`, and only its `baseline`/`spread` can change the score, so those are what get
    /// folded in (see the `analyze` doc above).
    private enum ModeKey: Hashable {
        case dayRelative
        case baselineRelative(hrBaseline: Double, hrSpread: Double, rmssdBaseline: Double?, rmssdSpread: Double?)
    }

    private static let analyzeCache = AnalyticsMemoCache<StressKey, Result>(capacity: 8)

    private static func analyzeUncached(hr: [HRSample], rr: [RRInterval],
                                        gravity: [GravitySample],
                                        tzOffsetSeconds: Int, mode: ScoringMode,
                                        includeTimeline: Bool) -> Result {
        guard !hr.isEmpty else { return .empty }

        // 1) Bucket HR + R-R into LOCAL hour-of-day buckets, keyed by the bucket start
        //    (floored to the hour on the local clock).
        func hrBuckets(_ phase: Int) -> [Int: [Double]] {
            var m: [Int: [Double]] = [:]
            for s in hr { m[bucketOf(s.ts + tzOffsetSeconds, phase: phase), default: []].append(Double(s.bpm)) }
            return m
        }
        func rrBuckets(_ phase: Int) -> [Int: [Double]] {
            var m: [Int: [Double]] = [:]
            for s in rr { m[bucketOf(s.ts + tzOffsetSeconds, phase: phase), default: []].append(Double(s.rrMs)) }
            return m
        }
        let hrByBucket = hrBuckets(0)
        let rrByBucket = rrBuckets(0)

        // 2) Per-hour mean HR + RMSSD (RMSSD via the shared HRV cleaner, so ectopic
        //    beats can't fabricate variability). An hour with < minHourHRSamples HR is
        //    left unscored (noData), never invented.
        struct HourAgg { let bucket: Int; let meanHR: Double?; let rmssd: Double?; let nHR: Int }
        func aggregate(_ hrGrid: [Int: [Double]], _ rrGrid: [Int: [Double]]) -> [HourAgg] {
            let ordered = hrGrid.keys.sorted()
            var out: [HourAgg] = []
            out.reserveCapacity(ordered.count)
            for b in ordered {
                let hrs = hrGrid[b] ?? []
                let mHR = hrs.count >= minHourHRSamples ? mean(hrs) : nil
                let rrRes = HRVAnalyzer.analyze(rawRR: rrGrid[b] ?? [])
                out.append(HourAgg(bucket: b, meanHR: mHR, rmssd: rrRes.rmssd, nHR: hrs.count))
            }
            return out
        }
        let aggs = aggregate(hrByBucket, rrByBucket)

        // 2b) Motion gate: bucket the day's gravity-derived activity by the SAME local hour and mark
        //     each hour AMBULATORY when at least `activityMaskFraction` of its records clear the
        //     calibrated walk floor (`WorkoutDetector.motionThreshold`): reusing the exact activity
        //     series `SedentaryDetector` / `WorkoutDetector` already trust. Empty gravity → no active
        //     buckets → nothing masked below (byte-identical to the pre-motion behaviour).
        // Derived ONCE and re-bucketed per grid. `activitySeries` walks the whole day's gravity, so
        // recomputing it for the second grid would have doubled the most expensive part of the motion
        // gate to answer the same question about the same samples.
        let activity = gravity.isEmpty ? [] : WorkoutDetector.activitySeries(gravity)
        // Thresholded on the SMOOTHED intensity, as `WorkoutDetector.detect` does: the walk floor is
        // calibrated on that series, not on single records (see the motion-gate note above).
        let smoothed = activity.isEmpty ? []
            : WorkoutDetector.smoothedIntensity(activity, windowS: WorkoutDetector.motionSmoothS)
        func activeFractions(_ phase: Int) -> [Int: Double] {
            var out: [Int: Double] = [:]
            guard !activity.isEmpty else { return out }
            var counts: [Int: (active: Int, total: Int)] = [:]
            for (p, intensity) in zip(activity, smoothed) {
                let bucket = bucketOf(p.ts + tzOffsetSeconds, phase: phase)
                var e = counts[bucket] ?? (0, 0)
                e.total += 1
                if intensity > WorkoutDetector.motionThreshold { e.active += 1 }
                counts[bucket] = e
            }
            for (b, e) in counts where e.total > 0 {
                out[b] = Double(e.active) / Double(e.total)
            }
            return out
        }
        let activeFracByBucket = activeFractions(0)
        func isAmbulatory(_ bucket: Int) -> Bool {
            (activeFracByBucket[bucket] ?? 0) >= activityMaskFraction
        }

        // 3) The reference point + spread for each signal: WHERE they come from depends on
        //    `mode`. Every other step (bucketing above incl. the motion gate, the waking-hour
        //    filter, the squash curve, sustained-high, high-stress-minutes below) is identical
        //    between modes; only the reference differs.
        let refHR: Double?
        let refRMSSD: Double?
        let sdRMSSD: Double
        let hrOnlyFallback: Bool
        switch mode {
        case .dayRelative:
            // The day's OWN calm floor: the P10 of its still waking-hour mean HRs, the same
            // quantity `dayDaytimeAggregate` folds into the personal baseline. No spread is read:
            // the excess is scored in bpm (`level(excessBPM:)`), so a flat day cannot be inflated
            // by dividing by its own tiny spread. RMSSD does not enter (see the file header).
            //
            // Built from the WAKING hours only: the same hours scored in step 4. Sleep is the
            // calmest, lowest-HR / highest-HRV stretch of the day, and the analysis window always
            // begins at local midnight, so the current day routinely carries several hours of it.
            // Letting those night hours into the reference drags the "calm" anchor far beneath
            // every waking hour, inflating an ordinary calm day toward HIGH and falsely tripping
            // the sustained-high Breathe nudge.
            // Ambulatory hours are excluded from the day's OWN calm reference too (the motion
            // gate): an exertion hour's elevated HR / suppressed HRV must not pull the calm
            // anchor up or inflate the across-hour spread the z-scores divide by.
            let referenceAggs = aggs.filter { isWakingHour($0.bucket) && !isAmbulatory($0.bucket) }
            let hrMeans = referenceAggs.compactMap { $0.meanHR }
            refHR = hrMeans.isEmpty ? nil : quantile(hrMeans.sorted(), daytimeHRAggregatePercentile)
            refRMSSD = nil
            sdRMSSD = 0
            hrOnlyFallback = false

        case .baselineRelative(let hrBaseline, let rmssdBaseline):
            // The PERSONAL cross-day baseline, folded by the caller from past daytime
            // aggregates via `Baselines.update`/`foldHistory` (see the `ScoringMode` doc).
            // Ambulatory hours are still masked out of the SCORE in step 4 (the motion gate),
            // but the reference itself is external, so it needs no ambulatory exclusion here.
            // The personal calm floor. Not `Baselines.sigma(hrBaseline)`: the correlation study behind
            // `baselineRelativeHighMarginBPM` found a roughly FIXED bpm margin over the personal
            // floor, not one scaled by this person's own day-to-day spread, so the HR term is the
            // shared bpm curve `level(excessBPM:)`.
            refHR = hrBaseline.baseline
            if let rmssdBaseline {
                refRMSSD = rmssdBaseline.baseline
                // No independently validated RMSSD margin yet (see the constant's doc). This term
                // still scales by the person's own spread via the shared σ conversion.
                sdRMSSD = Baselines.sigma(rmssdBaseline)
                hrOnlyFallback = false
            } else {
                // No personal RMSSD baseline exists (e.g. an Oura-era day with no R-R history to
                // fold one from). The scorer treats a nil RMSSD reference as "skip this term", so
                // passing nil here gracefully degrades to HR-only scoring: flagged honestly in the
                // output rather than silently.
                refRMSSD = nil
                sdRMSSD = 0
                hrOnlyFallback = true
            }
        }

        // 4) Score each waking-hour bucket on the shared 0–3 curve.
        //
        // Written against a supplied bucket grid so the SAME expression scores the on-the-hour pass
        // and the half-step display pass. One copy, so the two can never drift into scoring the same
        // hour differently, which is the whole reason the sliding read reuses the references
        // computed above rather than deriving its own.
        func scoreGrid(_ gridAggs: [HourAgg], _ activeFrac: [Int: Double]) -> [HourPoint] {
            func ambulatory(_ bucket: Int) -> Bool {
                (activeFrac[bucket] ?? 0) >= activityMaskFraction
            }
            var points: [HourPoint] = []
            points.reserveCapacity(gridAggs.count)
            for a in gridAggs {
            guard isWakingHour(a.bucket) else { continue }
            let hourOfDay = floorDiv(a.bucket, bucketSeconds) % 24
            // The wall-clock bucket start (undo the local shift applied above).
            let wallStart = a.bucket - tzOffsetSeconds
            // Motion gate: an AMBULATORY hour (or the post-exercise shadow hour whose HR has not yet
            // recovered to the calm reference) is EXERTION, so its elevated HR is masked out of the
            // score instead of read as stress. The shadow is gated on `refHR` so it self-limits to
            // genuine cardiac recovery (a following hour already back at baseline scores normally).
            // Only meaningful when the hour actually HAD a reading to withhold. A no-HR hour is plain
            // `.noData`, not "masked".
            let shadow = ambulatory(a.bucket - bucketSeconds)
                && a.meanHR != nil && refHR != nil && a.meanHR! > refHR! + postActivityShadowBPM
            let masked = a.meanHR != nil && (ambulatory(a.bucket) || shadow)
            // Score only when at least one signal is present AND HR cleared the count gate AND the
            // hour was not motion-masked (HR is the always-available anchor; RMSSD enriches it).
            // HR is the score: its excess over the calm floor through the one bpm curve. An RMSSD
            // z-term joins only when a caller supplied a personal RMSSD baseline (never the live
            // path while `daytimeRMSSDScoringEnabled` is off); its sign matches the daily score.
            let level: Double? = {
                guard let hrMean = a.meanHR, let ref = refHR, !masked else { return nil }
                var logit = excessLogit(hrMean - ref)
                if let r = a.rmssd, let m = refRMSSD, sdRMSSD > 0.0001 {
                    logit += (m - r) / sdRMSSD          // HRV (RMSSD) down = stress
                }
                return squash(logit)
            }()
            points.append(HourPoint(hour: hourOfDay, startTs: wallStart,
                                    level: level, meanHR: a.meanHR, rmssd: a.rmssd,
                                    maskedForActivity: masked))
            }
            return points
        }
        let points = scoreGrid(aggs, activeFracByBucket)
        let activityMaskedHours = points.reduce(0) { $0 + ($1.maskedForActivity ? 1 : 0) }

        // 4b) The half-step DISPLAY timeline: the same hour-long window re-read every
        //     `timelineStepSeconds`, scored against the SAME references, and merged with the
        //     on-the-hour points. Every hourly point survives untouched; only the straddling
        //     midpoints are new, so the curve still passes through exactly the values scored above.
        //     Nothing that counts hours reads this. See `Result.timeline`.
        let timeline: [HourPoint] = {
            guard includeTimeline,
                  timelineStepSeconds > 0, timelineStepSeconds < bucketSeconds else { return points }
            let midAggs = aggregate(hrBuckets(timelineStepSeconds), rrBuckets(timelineStepSeconds))
            return (points + scoreGrid(midAggs, activeFractions(timelineStepSeconds)))
                .sorted { $0.startTs < $1.startTs }
        }()

        let scored = points.compactMap { p -> (HourPoint, Double)? in p.level.map { (p, $0) } }
        guard !scored.isEmpty else {
            // No scorable waking hour: still return the (unscored) timeline so the UI can show "not
            // enough data" rather than nothing. `hrOnlyFallback` is a MODE property (whether a
            // personal RMSSD baseline existed to score against), so it's still worth reporting even
            // though nothing ended up scored.
            return points.isEmpty ? .empty
                : Result(hours: points, sustainedHigh: false, sustainedRun: 0,
                         dayMean: nil, peak: nil, activityMaskedHours: activityMaskedHours,
                         highStressMinutes: 0, hrOnlyFallback: hrOnlyFallback, timeline: timeline)
        }

        // 5) Sustained-high flag: walk back from the latest SCORED hour while each is HIGH.
        var run = 0
        for (_, lvl) in scored.reversed() {
            if lvl >= highBandFloor { run += 1 } else { break }
        }
        let sustained = run >= sustainedHours

        let dayMean = mean(scored.map { $0.1 })
        let peak = scored.max { $0.1 < $1.1 }?.0

        // 6) Oura-comparable "time in high stress": each scored hour at/above `highBandFloor`
        //    is one full `bucketSeconds` bucket, converted to minutes. Uses the SAME threshold
        //    `StressBand.high` (StressView) and the sustained-high check above already use, so
        //    all three stay in lockstep by construction.
        let highStressMinutes = scored.filter { $0.1 >= highBandFloor }.count * (bucketSeconds / 60)

        return Result(hours: points, sustainedHigh: sustained, sustainedRun: run,
                      dayMean: dayMean, peak: peak, activityMaskedHours: activityMaskedHours,
                      highStressMinutes: highStressMinutes, hrOnlyFallback: hrOnlyFallback,
                      timeline: timeline)
    }

    // MARK: - Helpers

    /// Floor-division that is correct for negative numerators (so a local time just before
    /// the UTC epoch still buckets to the hour below, not toward zero).
    static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b, r = a % b
        return (r != 0 && (r < 0) != (b < 0)) ? q - 1 : q
    }

    /// Whether a local hour-bucket start falls inside the waking window the timeline scores
    /// (06:00–22:00). The single source of truth for "waking": used both to build the calm
    /// reference and to pick the hours to score, so the two can never drift apart.
    static func isWakingHour(_ bucket: Int) -> Bool {
        let hourOfDay = floorDiv(bucket, bucketSeconds) % 24
        return hourOfDay >= wakingStartHour && hourOfDay < wakingEndHour
    }

    /// Linear-interpolated quantile of an already-sorted, non-empty array.
    static func quantile(_ sorted: [Double], _ q: Double) -> Double {
        let n = sorted.count
        guard n > 0 else { return 0 }   // defensive: callers guard emptiness; never trap on []
        if n == 1 { return sorted[0] }
        let pos = q * Double(n - 1)
        let lo = Int(pos), hi = min(lo + 1, n - 1)
        let frac = pos - Double(lo)
        return sorted[lo] + frac * (sorted[hi] - sorted[lo])
    }
}

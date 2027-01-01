import Foundation
import Combine
import SwiftUI
import WattwindCore

enum TimeRange: String, CaseIterable, Identifiable {
    case h1 = "1h"
    case h6 = "6h"
    case h24 = "24h"
    case d7 = "7d"
    case d30 = "30d"

    var id: String { rawValue }
    var displayKey: String {
        switch self {
        case .h1: return "Last hour"
        case .h6: return "Last 6 hours"
        case .h24: return "Last 24 hours"
        case .d7: return "Last 7 days"
        case .d30: return "Last 30 days"
        }
    }
    /// SwiftUI Text içinde otomatik localize edilir.
    var displayName: LocalizedStringKey {
        return LocalizedStringKey(displayKey)
    }
    var seconds: Int64 {
        switch self {
        case .h1: return 3600
        case .h6: return 6 * 3600
        case .h24: return 86400
        case .d7: return 7 * 86400
        case .d30: return 30 * 86400
        }
    }
    var bucketSeconds: Int {
        switch self {
        case .h1: return 60
        case .h6: return 5 * 60
        case .h24: return 10 * 60
        case .d7: return 60 * 60
        case .d30: return 4 * 60 * 60
        }
    }
}

struct TimelineSample: Identifiable {
    let id = UUID()
    let date: Date
    let energyRaw: Int64
    let cpuNs: Int64
}

struct BatterySample: Identifiable {
    let id = UUID()
    let date: Date
    let percent: Double
    let onBattery: Bool
}

struct DBStats {
    var sampleCount: Int64 = 0
    var sizeBytes: Int64 = 0
    var oldest: Date? = nil
    var newest: Date? = nil
    var calibrationFactor: Double? = nil
}

struct SleepInterval: Identifiable {
    let id = UUID()
    let start: Date
    let end: Date
}

struct HeroSummary {
    var firstPercent: Int?
    var lastPercent: Int?
    var onBatterySeconds: Int64
    var onAcSeconds: Int64
    var sleepSeconds: Int64
    var topThree: [GroupedApp]
    var totalUserEnergy: Int64

    var deltaPercent: Int? {
        guard let f = firstPercent, let l = lastPercent else { return nil }
        return l - f
    }
}

struct AppNarrative {
    let activeMinutes: Int        // ~ enerji tüketen sample sayısı * bucket dakika
    let peakHourLocal: Int?       // 0..23
    let peakDay: Date?
}

/// Önceki periyodun aynı uzunluğa göre karşılaştırması.
struct PeriodCompare {
    let currentTotalEnergy: Int64
    let previousTotalEnergy: Int64
    let hasPrevious: Bool
    /// Yüzde değişim: pozitif = arttı, negatif = azaldı. nil = baseline çok küçük.
    var deltaPercent: Double? {
        guard hasPrevious, previousTotalEnergy > 1000 else { return nil }
        let cur = Double(currentTotalEnergy)
        let prev = Double(previousTotalEnergy)
        return (cur - prev) / prev * 100.0
    }
}

/// Per-app anomali: bu periyodda enerji önceki periyodun X katından fazla mı.
struct AppAnomaly {
    let ratio: Double      // current / previous
    let label: String      // "×3 normalden çok"
}

@MainActor
final class AppModel: ObservableObject {
    let displayBrightness = DisplayBrightnessController()
    let fans = FanController()
    let chargeLimit = ChargeLimitController()
    let logo = LogoControl()
    lazy var batterySaver = BatterySaverController(brightness: displayBrightness)
    lazy var extra = ExtraBrightnessController(screens: BoostHardware(brightness: displayBrightness))
    lazy var extraKeys = ExtraBrightnessKeys(extra: extra)
    private let levelPanel = LevelPanel()
    private var saverChanges: AnyCancellable?
    @Published var brightnessImpact = BrightnessImpactSummary()
    enum Page: String { case battery, activity, fans }
    @Published var page = Page(rawValue: UserDefaults.standard.string(forKey: "page") ?? "") ?? .battery {
        didSet {
            UserDefaults.standard.set(page.rawValue, forKey: "page")
            if page != .battery { refreshActivity() }
            else if batteryIsStale || Date().timeIntervalSince(lastRefresh) >= 60 { refreshNow() }
        }
    }
    @Published var activity = ActivitySnapshot()
    /// The time range changed while another page was showing.
    private var batteryIsStale = false
    /// The dropdown is open, so the numbers in it should stay current.
    var panelVisible = false { didSet { if panelVisible && !oldValue { refreshActivity() } } }
    @Published var range: TimeRange = .h24 { didSet {
        guard range != oldValue else { return }
        batteryIsStale = true
        refreshPage()
        // The dropdown lists the apps whichever page the window was left on.
        if panelVisible && page != .battery { refreshNow() }
    } }
    /// The time range the list of apps is about. It trails `range` while a longer one is read.
    @Published private(set) var appsRange: TimeRange = .h24
    @Published var onBattery: Bool = false { didSet { refreshNow() } }
    @Published var showSystem: Bool = false { didSet { refreshNow() } }
    @Published var apps: [GroupedApp] = []
    @Published var totalUserEnergy: Int64 = 0
    @Published var batteryUsage = BatteryUsageEstimate()
    @Published var selectedAppIds: Set<String> = [] { didSet { reloadDetail() } }
    var selectedAppId: String? {
        get { apps.first(where: { selectedAppIds.contains($0.id) })?.id }
        set { selectedAppIds = newValue.map { Set([$0]) } ?? [] }
    }
    @Published var detailTimeline: [TimelineSample] = []
    @Published var batteryTimeline: [BatterySample] = []
    @Published var sleepPeriods: [SleepInterval] = []
    @Published var sparklines: [String: [Double]] = [:]
    @Published var hero = HeroSummary(firstPercent: nil, lastPercent: nil, onBatterySeconds: 0, onAcSeconds: 0, sleepSeconds: 0, topThree: [], totalUserEnergy: 0)
    @Published var narrative: AppNarrative? = nil
    @Published var compare = PeriodCompare(currentTotalEnergy: 0, previousTotalEnergy: 0, hasPrevious: false)
    @Published var anomalies: [String: AppAnomaly] = [:]
    @Published var liveAppPower = LiveAppPowerState()
    private let liveAppSampler = LiveAppPowerSampler()
    private var samplingAppPower = false
    @Published var liveWatts: LivePowerReading? = nil
    @Published var batterySnapshot: BatterySnapshot? = nil
    @Published var avgWatts1h: Double? = nil              // son 1 saatlik ortalama gerçek W
    @Published var stats = DBStats()
    @Published var lastRefresh: Date = Date()
    /// The first list of apps has been read.
    private(set) var hasLoaded = false
    @Published var lastLiveRefresh: Date = Date()
    @Published var loading: Bool = false
    @Published var errorMessage: String? = nil

    private let analytics = AnalyticsStore(path: Database.defaultPath())
    /// On a connection of its own, so it never waits for the battery history.
    private let activityStore = AnalyticsStore(path: Database.defaultPath())
    private var lastAverageRefresh = Date.distantPast
    private var averaging = false
    private var analyticsVisible = false
    private var screensAsleep = false
    private var notifications: [NSObjectProtocol] = []
    private var lastAnalyticsRefresh = Date.distantPast
    private var liveTimer: Timer?
    private var powerEvents: PowerSourceEvents?

    init() {
        configureRefreshTimer()
        powerEvents = PowerSourceEvents { [weak self] in
            Task { @MainActor in
                guard let self, !self.screensAsleep else { return }
                self.refreshLiveWatts()
            }
        }
        extra.onStep = { [weak self] in self?.levelPanel.show($0) }
        extra.onChange = { [weak self] in self?.extraKeys.refresh() }
        displayBrightness.onChange = { [weak self] in self?.extra.baseChanged($0, to: $1) }
        saverChanges = batterySaver.$enabled.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.tellPower() }
        notifications.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.extra.stop() }
        })
        let center = NSWorkspace.shared.notificationCenter
        notifications.append(center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.screensAsleep = true
                self?.liveTimer?.invalidate()
                self?.displayBrightness.pauseMonitoring()
                self?.liveAppPower = .init()
                await self?.liveAppSampler.reset()
            }
        })
        notifications.append(center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.screensAsleep = false
                self?.configureRefreshTimer()
                self?.displayBrightness.resumeMonitoringIfNeeded()
                self?.extra.update()
                self?.refreshLiveWatts()
                if self?.analyticsVisible == true { self?.refreshPage() }
            }
        })
        refreshLiveWatts()
    }

    private func configureRefreshTimer() {
        liveTimer?.invalidate()
        guard !screensAsleep else { return }
        let interval: TimeInterval = analyticsVisible ? 15 : 60
        liveTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshLiveWatts()
                if self.analyticsVisible && Date().timeIntervalSince(self.lastAnalyticsRefresh) >= 60 {
                    self.lastAnalyticsRefresh = Date()
                    self.refreshPage()
                } else if self.panelVisible { self.refreshActivity() }
            }
        }
        liveTimer?.tolerance = analyticsVisible ? 3 : 12
    }

    func setAnalyticsVisible(_ visible: Bool) {
        guard visible != analyticsVisible else { return }
        analyticsVisible = visible
        configureRefreshTimer()
        if visible {
            lastAnalyticsRefresh = Date()
            refreshAll()
        } else {
            liveAppPower = .init()
            Task { await liveAppSampler.reset() }
        }
    }

    /// Refresh battery sensors and an independent short-window app energy sample.
    func refreshLiveWatts() {
        if analyticsVisible && !screensAsleep && !samplingAppPower {
            samplingAppPower = true
            Task { @MainActor in
                let state = await liveAppSampler.sample()
                if analyticsVisible && !screensAsleep { liveAppPower = state }
                samplingAppPower = false
            }
        }
        let snap = PowerSourceReader.batterySnapshot()
        self.liveWatts = snap.flatMap {
            guard $0.voltage_mV > 0, $0.amperage_mA != 0 else { return nil }
            return LivePowerReading.compute(amperage_mA: $0.amperage_mA, voltage_mV: $0.voltage_mV)
        }
        self.batterySnapshot = snap
        if analyticsVisible { displayBrightness.refresh() }
        if let snap { batterySaver.update(onBattery: !snap.externalConnected) }
        tellPower()
        if analyticsVisible, !averaging, Date().timeIntervalSince(lastAverageRefresh) >= 60,
           let snap, snap.fullWh > 0 {
            averaging = true
            lastAverageRefresh = Date()
            Task(priority: .utility) { @MainActor in
                avgWatts1h = try? await analytics.averageWatts(fullWh: snap.fullWh)
                averaging = false
            }
        }
        self.lastLiveRefresh = Date()
    }

    private func tellPower() {
        guard let snap = batterySnapshot else { extra.update(); return }
        extra.power(onBattery: !snap.externalConnected, percent: snap.percent, saverDims: batterySaver.enabled)
    }

    func refreshAll() {
        refreshLiveWatts()
        if !analyticsVisible { displayBrightness.refresh() }
        refreshPage()
    }

    /// Only the page that shows is read again. The battery queries are the heavy ones.
    private func refreshPage() {
        if page != .battery { refreshActivity() } else { refreshNow() }
    }

    func refreshNow() {
        refreshTask?.cancel()
        // Someone waiting for a list comes before background work.
        refreshTask = Task(priority: panelVisible || appsRange != range ? .userInitiated : .utility) { await self.reload() }
    }

    func refreshActivity() {
        activityTask?.cancel()
        activityTask = Task(priority: .utility) {
            let history = page != .battery && analyticsVisible
            guard var snapshot = try? await activityStore.activity(range: range, history: history), !Task.isCancelled else { return }
            if !history {
                snapshot.range = activity.range
                snapshot.points = activity.points
                snapshot.top = activity.top
                snapshot.overload = activity.overload
                snapshot.fans = activity.fans
                snapshot.hasHistory = activity.hasHistory
            }
            activity = snapshot
        }
    }

    private var activityTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?

    func reload() async {
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        let range = range
        do {
            // The dropdown only lists apps, which is much quicker to read than the charts.
            if panelVisible || !analyticsVisible {
                let list = try await analytics.apps(range: range, onBattery: onBattery, showSystem: showSystem)
                guard !Task.isCancelled else { return }
                batteryUsage = list.usage
                apps = list.apps
                appsRange = range
                hasLoaded = true
                lastRefresh = Date()
                errorMessage = nil
                batteryIsStale = true
                if !analyticsVisible { return }
            }
            let snapshot = try await analytics.load(range: range, onBattery: onBattery, showSystem: showSystem)
            guard !Task.isCancelled else { return }
            brightnessImpact = snapshot.brightnessImpact
            batteryUsage = snapshot.batteryUsage
            apps = snapshot.apps
            appsRange = range
            totalUserEnergy = snapshot.totalUserEnergy
            batteryTimeline = snapshot.batteryTimeline
            sleepPeriods = snapshot.sleepPeriods
            sparklines = snapshot.sparklines
            compare = snapshot.compare
            anomalies = snapshot.anomalies
            hero = snapshot.hero
            stats = snapshot.stats
            hasLoaded = true
            lastRefresh = Date()
            batteryIsStale = false
            errorMessage = nil
            let retained = selectedAppIds.intersection(Set(apps.map(\.id)))
            let selection = retained.isEmpty ? Set(apps.prefix(1).map(\.id)) : retained
            if selection != selectedAppIds { selectedAppIds = selection }
            else { reloadDetail() }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { errorMessage = "Could not read analytics: \(error)" }
        }
    }

    private func reloadDetail() {
        guard let id = selectedAppId,
              let app = apps.first(where: { $0.id == id }) else {
            self.detailTimeline = []
            return
        }
        detailTask?.cancel()
        detailTask = Task(priority: .utility) { await self.loadDetail(app: app) }
    }

    private func loadDetail(app: GroupedApp) async {
        do {
            let pts = try await analytics.detail(app: app, range: range)
            guard !Task.isCancelled, selectedAppId == app.id else { return }
            self.detailTimeline = pts
            self.narrative = computeNarrative(samples: pts, bucketSec: range.bucketSeconds)
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { self.errorMessage = "Could not read app history: \(error)" }
        }
    }

    private func computeNarrative(samples: [TimelineSample], bucketSec: Int) -> AppNarrative? {
        guard !samples.isEmpty else { return nil }
        // Aktif bucket: enerji veya cpu>0 olanlar
        let activeBuckets = samples.filter { $0.energyRaw > 0 || $0.cpuNs > 0 }
        let activeMinutes = (activeBuckets.count * bucketSec) / 60

        // En yüksek enerjili bucket (peak)
        let peakSample = samples.max(by: { $0.energyRaw < $1.energyRaw })
        var peakHour: Int? = nil
        var peakDay: Date? = nil
        if let peakSample, peakSample.energyRaw > 0 {
            peakHour = Calendar.current.component(.hour, from: peakSample.date)
            peakDay = Calendar.current.startOfDay(for: peakSample.date)
        }
        return AppNarrative(activeMinutes: activeMinutes, peakHourLocal: peakHour, peakDay: peakDay)
    }

    /// Yüzde — atomik, app içine gömülü; race-free.
    func batteryPoints(of app: GroupedApp) -> Double {
        app.memberKeys.reduce(0.0) { $0 + (batteryUsage.pointsByKey[$1] ?? 0) }
    }

    func batteryUsedLabel(of app: GroupedApp) -> String {
        let points = batteryPoints(of: app)
        if points > 0 && points < 0.1 { return "≈<0.1% used" }
        return String(format: "≈%.1f%% used", points)
    }
}

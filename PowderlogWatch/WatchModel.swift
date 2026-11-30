import Foundation
import HealthKit
import Observation
import WatchConnectivity

/// Everything the watch app knows: what the phone says about the recording, and the watch's own workout,
/// which exists to measure heart rate and energy and to keep the app running with the wrist down.
///
/// The phone owns the day. The workout here is never saved: the heart rate and energy the watch measures
/// are stored in Health by the watch itself, and the phone writes the one workout for the day, with its route and runs.
@Observable
final class WatchModel: NSObject, WCSessionDelegate, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    static let shared = WatchModel()

    private(set) var status = WatchStatus()
    /// When `status` arrived, on this watch's clock, so the timer can tick between updates.
    private(set) var statusAt = Date()
    /// The totals of the day that just ended, until the rider dismisses them.
    private(set) var summary: WatchStatus?
    private(set) var heartRate: Double?
    private(set) var averageHeart: Double?
    /// Active kilocalories since the workout began.
    private(set) var energy: Double?
    private(set) var workout: WatchWorkout.State = .none
    private(set) var phoneReachable = false
    /// A button press is on its way to the phone.
    private(set) var busy = false
    private(set) var note: String?

    @ObservationIgnored private let store = HKHealthStore()
    @ObservationIgnored private var session: HKWorkoutSession?
    @ObservationIgnored private var builder: HKLiveWorkoutBuilder?
    @ObservationIgnored private var starting = false
    @ObservationIgnored private var lastHeartSent = Date.distantPast

    private static let heartType = HKQuantityType(.heartRate)
    private static let energyType = HKQuantityType(.activeEnergyBurned)
    private static let bpm = HKUnit.count().unitDivided(by: .minute())

    /// Elapsed recording time right now, carried forward from the last update while recording.
    func elapsed(at now: Date) -> TimeInterval {
        status.phase == .recording && !status.simulated ? status.elapsed + max(0, now.timeIntervalSince(statusAt)) : status.elapsed
    }

    // MARK: Link to the phone

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Sends a button press to the phone and shows whatever status it answers with.
    func send(_ action: WatchCommand.Action) {
        let quiet = action == .refresh
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable else {
            if !quiet { note = "Your iPhone is out of reach." }
            return
        }
        if !quiet { busy = true; note = nil }
        WCSession.default.sendMessage(
            WatchMessage.command(WatchCommand(action: action)).dictionary,
            replyHandler: { reply in
                DispatchQueue.main.async {
                    if !quiet { self.busy = false }
                    guard case .status(let s)? = WatchMessage(dictionary: reply) else { return }
                    self.apply(s)
                    if action == .start, s.phase == .idle { self.note = "Powderlog on your iPhone did not start. Open it there." }
                }
            },
            errorHandler: { _ in
                DispatchQueue.main.async {
                    guard !quiet else { return }
                    self.busy = false
                    self.note = "Could not reach Powderlog on your iPhone."
                }
            })
    }

    func dismissSummary() { summary = nil }

    /// The app came to the front: make sure what is on screen is still true.
    func cameForward() { send(.refresh) }

    /// Takes in a status from the phone and makes the workout follow it.
    private func apply(_ new: WatchStatus, fromContext: Bool = false) {
        guard WatchWorkout.accepts(new, over: status) else { return }
        // A context can be days old. Ask the phone what is true now rather than resurrect an old recording.
        if fromContext, WatchWorkout.isStale(new, now: Date().timeIntervalSinceReferenceDate) { send(.refresh); return }
        let wasLive = status.phase != .idle
        status = new
        statusAt = Date()
        if new.phase != .idle {
            summary = nil
            note = nil
        } else if wasLive, new.ended != nil {
            summary = new
        }
        switch WatchWorkout.step(workout: workout, status: new) {
        case .start(let sport): startWorkout(Self.configuration(for: sport), requireLive: true)
        case .pause: session?.pause()
        case .resume: session?.resume()
        case .end: endWorkout()
        case .none: break
        }
    }

    private func receive(_ dictionary: [String: Any], fromContext: Bool = false) {
        guard case .status(let s)? = WatchMessage(dictionary: dictionary) else { return }
        DispatchQueue.main.async { self.apply(s, fromContext: fromContext) }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let reachable = session.isReachable
        let context = session.receivedApplicationContext
        DispatchQueue.main.async {
            self.phoneReachable = reachable
            self.receive(context, fromContext: true)
            self.send(.refresh)
        }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        DispatchQueue.main.async {
            self.phoneReachable = reachable
            if reachable { self.send(.refresh) }
        }
    }

    /// The iPhone app was installed or removed. Right after a first install the watch can start before the phone app is known.
    func sessionCompanionAppInstalledDidChange(_ session: WCSession) {
        DispatchQueue.main.async { self.send(.refresh) }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { receive(message) }
    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        receive(message)
        replyHandler([:])
    }
    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) { receive(applicationContext, fromContext: true) }

    // MARK: Workout

    static func configuration(for sport: Sport) -> HKWorkoutConfiguration {
        let c = HKWorkoutConfiguration()
        c.activityType = switch sport {
        case .snowboard, .splitboard: .snowboarding
        case .nordic: .crossCountrySkiing
        case .ski, .telemark: .downhillSkiing
        }
        c.locationType = .outdoor
        return c
    }

    /// The phone started recording and woke this app to measure heart rate.
    func startFromPhone(_ configuration: HKWorkoutConfiguration) {
        startWorkout(configuration, requireLive: false)
        send(.refresh)
    }

    /// `requireLive` drops the start if the recording ended while the Health permission sheet was showing.
    private func startWorkout(_ configuration: HKWorkoutConfiguration, requireLive: Bool) {
        guard session == nil, !starting else { return }
        guard HKHealthStore.isHealthDataAvailable() else { note = "Health is not available on this watch."; return }
        starting = true
        store.requestAuthorization(toShare: [HKObjectType.workoutType()], read: [Self.heartType, Self.energyType]) { _, error in
            DispatchQueue.main.async {
                self.starting = false
                guard self.session == nil else { return }
                if requireLive, self.status.phase != .recording { return }
                if let error { self.note = "Health access failed: \(error.localizedDescription)"; return }
                do {
                    let s = try HKWorkoutSession(healthStore: self.store, configuration: configuration)
                    let b = s.associatedWorkoutBuilder()
                    b.dataSource = HKLiveWorkoutDataSource(healthStore: self.store, workoutConfiguration: configuration)
                    s.delegate = self
                    b.delegate = self
                    self.session = s
                    self.builder = b
                    self.workout = .running
                    self.heartRate = nil
                    self.averageHeart = nil
                    self.energy = nil
                    let now = Date()
                    s.startActivity(with: now)
                    b.beginCollection(withStart: now) { _, _ in }
                } catch {
                    self.note = "Heart rate could not start: \(error.localizedDescription)"
                }
            }
        }
    }

    /// Ends the workout without saving one. What the watch measured stays in Health; the phone saves the day's workout.
    private func endWorkout() {
        guard let s = session, let b = builder else { workout = .none; return }
        session = nil
        builder = nil
        workout = .none
        s.end()
        b.endCollection(withEnd: Date()) { _, _ in b.discardWorkout() }
    }

    /// watchOS restarted the app while a workout was running, e.g. after a crash.
    func recoverWorkout() {
        store.recoverActiveWorkoutSession { recovered, _ in
            DispatchQueue.main.async {
                guard let recovered, self.session == nil else { return }
                let b = recovered.associatedWorkoutBuilder()
                recovered.delegate = self
                b.delegate = self
                self.session = recovered
                self.builder = b
                self.workout = recovered.state == .paused ? .paused : .running
                // If the phone has stopped recording since, its answer ends this workout.
                self.send(.refresh)
            }
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {
        DispatchQueue.main.async {
            guard workoutSession === self.session else { return }
            switch toState {
            case .running: self.workout = .running
            case .paused: self.workout = .paused
            default: break
            }
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        DispatchQueue.main.async {
            guard workoutSession === self.session else { return }
            self.session = nil
            self.builder = nil
            self.workout = .none
            self.note = "Heart rate stopped: \(error.localizedDescription)"
        }
    }

    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let heart = workoutBuilder.statistics(for: Self.heartType)
        let latest = heart?.mostRecentQuantity()?.doubleValue(for: Self.bpm)
        let at = heart?.mostRecentQuantityDateInterval()?.end
        let average = heart?.averageQuantity()?.doubleValue(for: Self.bpm)
        let kcal = workoutBuilder.statistics(for: Self.energyType)?.sumQuantity()?.doubleValue(for: .kilocalorie())
        let newHeart = collectedTypes.contains(Self.heartType)
        DispatchQueue.main.async {
            guard workoutBuilder === self.builder else { return }
            if let latest { self.heartRate = latest }
            if let average { self.averageHeart = average }
            if let kcal { self.energy = kcal }
            guard newHeart, let latest, let at, Date().timeIntervalSince(self.lastHeartSent) >= 2 else { return }
            guard WCSession.default.activationState == .activated, WCSession.default.isReachable else { return }
            self.lastHeartSent = Date()
            let reading = WatchHeart(t: at.timeIntervalSinceReferenceDate, bpm: latest, kcal: kcal)
            WCSession.default.sendMessage(WatchMessage.heart(reading).dictionary, replyHandler: nil, errorHandler: nil)
        }
    }

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
}

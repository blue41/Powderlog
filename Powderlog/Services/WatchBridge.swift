import Foundation
import HealthKit
import Observation
import OSLog
import WatchConnectivity

/// The phone's end of the link to the Apple Watch app. The phone stays the recorder: it sends the watch what to show,
/// takes start, pause and finish from the wrist, and receives heart rate and energy from the watch's workout.
@Observable
final class WatchBridge: NSObject, WCSessionDelegate {
    private static let log = Logger(subsystem: "dev.powderlog.ios", category: "watch")

    private(set) var paired = false
    private(set) var appInstalled = false
    private(set) var reachable = false
    /// When the watch last sent a heart-rate reading.
    private(set) var lastHeartAt: Date?

    /// Carries out something the rider asked for on the watch and returns the status to show afterwards. Called on the main thread.
    @ObservationIgnored var onCommand: ((WatchCommand) -> WatchStatus)?
    /// Called on the main thread.
    @ObservationIgnored var onHeart: ((WatchHeart) -> Void)?
    @ObservationIgnored private var lastSent: WatchStatus?
    @ObservationIgnored private var lastSentAt = Date.distantPast
    /// Seconds between routine updates while nothing notable changes. Each one costs both batteries a little.
    @ObservationIgnored var interval: TimeInterval = 2

    var supported: Bool { WCSession.isSupported() }

    /// What Settings shows.
    var summary: String {
        if !supported { return "Unavailable" }
        if !paired { return "No watch paired" }
        if !appInstalled { return "App not on watch" }
        if let at = lastHeartAt, Date().timeIntervalSince(at) < 30 { return "Sending heart rate" }
        return reachable ? "Connected" : "Ready"
    }

    func activate() {
        guard supported else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private var session: WCSession? {
        guard supported, WCSession.default.activationState == .activated else { return nil }
        return WCSession.default
    }

    /// Sends the watch the latest status. Routine updates are rationed; changes the rider would notice go at once
    /// and are also left as the context a watch app that opens later will read.
    func push(_ status: WatchStatus, force: Bool = false) {
        guard let s = session, s.isPaired, s.isWatchAppInstalled else { return }
        let notable = force || lastSent.map { status.differsMeaningfully(from: $0) } ?? true
        guard notable || Date().timeIntervalSince(lastSentAt) >= interval else { return }
        lastSent = status
        lastSentAt = Date()
        let body = WatchMessage.status(status).dictionary
        if s.isReachable { s.sendMessage(body, replyHandler: nil, errorHandler: nil) }
        if notable { try? s.updateApplicationContext(body) }
    }

    /// Wakes the watch app and asks it to start its workout, which is what makes the watch measure heart rate
    /// every few seconds instead of every few minutes.
    func launchWatchApp(for sport: Sport, store: HKHealthStore) {
        guard let s = session, s.isPaired, s.isWatchAppInstalled else { return }
        let config = HKWorkoutConfiguration()
        config.activityType = HealthService.activityType(for: sport)
        config.locationType = .outdoor
        store.startWatchApp(with: config) { _, _ in }
    }

    private func refresh(_ s: WCSession) {
        let paired = s.isPaired, installed = s.isWatchAppInstalled, reachable = s.isReachable
        DispatchQueue.main.async {
            self.paired = paired
            self.appInstalled = installed
            self.reachable = reachable
        }
    }

    private func receive(_ dictionary: [String: Any], reply: (([String: Any]) -> Void)?) {
        guard let message = WatchMessage(dictionary: dictionary) else { reply?([:]); return }
        DispatchQueue.main.async {
            switch message {
            case .command(let c):
                let status = self.onCommand?(c) ?? WatchStatus()
                self.lastSent = status
                self.lastSentAt = Date()
                reply?(WatchMessage.status(status).dictionary)
            case .heart(let h):
                Self.log.debug("heart \(h.bpm, format: .fixed(precision: 0)) bpm, sample age \(Date().timeIntervalSinceReferenceDate - h.t, format: .fixed(precision: 1)) s, \(h.kcal ?? -1, format: .fixed(precision: 2)) kcal")
                self.lastHeartAt = Date()
                self.onHeart?(h)
                reply?([:])
            case .status:
                reply?([:])
            }
        }
    }

    // MARK: WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) { refresh(session) }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    /// The rider switched to another watch; connect to that one.
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    func sessionWatchStateDidChange(_ session: WCSession) { refresh(session) }
    func sessionReachabilityDidChange(_ session: WCSession) { refresh(session) }
    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { receive(message, reply: nil) }
    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        receive(message, reply: replyHandler)
    }
}

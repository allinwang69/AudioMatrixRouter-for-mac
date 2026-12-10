import Foundation

@MainActor
final class CalibrationRunCoordinator {
    enum Kind {
        case level
        case sweep
        case lowFrequency
        case firVerification
        case loudnessMeasurement
        case commonTiming
    }

    private(set) var activeKind: Kind?
    private(set) var runID: UUID?
    var isActive: Bool { activeKind != nil }

    func begin(_ kind: Kind) -> Bool {
        guard activeKind == nil else { return false }
        activeKind = kind
        runID = UUID()
        return true
    }

    func finish(router: RouterStore, expectedRunID: UUID? = nil) {
        if let expectedRunID, expectedRunID != runID { return }
        guard activeKind != nil else { return }
        router.stopCalibrationSignal()
        router.stopCalibrationSweep()
        router.endCalibrationAudio()
        activeKind = nil
        runID = nil
    }
}

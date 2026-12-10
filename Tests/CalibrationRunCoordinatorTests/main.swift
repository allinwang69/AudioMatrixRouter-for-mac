import Foundation

// No hardware, microphone permission, or persistence: exercise the production
// coordinator against a playback stub, including cancellation/old-task cleanup.
@MainActor
final class RouterStore {
    var stoppedSignals = 0
    var stoppedSweeps = 0
    var endedAudio = 0
    func stopCalibrationSignal() { stoppedSignals += 1 }
    func stopCalibrationSweep() { stoppedSweeps += 1 }
    func endCalibrationAudio() { endedAudio += 1 }
}

@main
struct CoordinatorTests {
    @MainActor static func main() {
        let router = RouterStore()
        let coordinator = CalibrationRunCoordinator()
        precondition(coordinator.begin(.sweep))
        let firstRun = coordinator.runID!
        precondition(!coordinator.begin(.level))
        precondition(coordinator.runID == firstRun)
        coordinator.finish(router: router) // immediate user stop
        precondition(!coordinator.isActive && coordinator.runID == nil)
        precondition(router.stoppedSweeps == 1 && router.endedAudio == 1)
        precondition(coordinator.begin(.level))
        let secondRun = coordinator.runID!
        precondition(secondRun != firstRun)
        coordinator.finish(router: router, expectedRunID: firstRun) // late old defer
        precondition(coordinator.isActive && coordinator.activeKind == .level)
        precondition(router.stoppedSweeps == 1 && router.endedAudio == 1)
        coordinator.finish(router: router, expectedRunID: secondRun)
        precondition(!coordinator.isActive && router.stoppedSignals == 2
                     && router.stoppedSweeps == 2 && router.endedAudio == 2)
        coordinator.finish(router: router, expectedRunID: secondRun)
        precondition(router.endedAudio == 2)
        print("CalibrationRunCoordinatorTests: passed")
    }
}

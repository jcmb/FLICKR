import Foundation
import GameController
import Combine

/// Tracks whether a physical game controller (not the Siri Remote) is connected.
@MainActor
final class TVGameControllerMonitor: ObservableObject {
    @Published private(set) var hasGameController = false

    private var observers: [NSObjectProtocol] = []

    init() {
        refresh()
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            },
            center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            },
        ]
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    func refresh() {
        hasGameController = GCController.controllers().contains(where: Self.isPhysicalGameController)
    }

    /// Siri Remote exposes `microGamepad` only; Xbox / PlayStation / MFi use `extendedGamepad`.
    static func isPhysicalGameController(_ controller: GCController) -> Bool {
        controller.extendedGamepad != nil
    }
}

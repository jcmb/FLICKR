import SwiftUI
import UIKit
import GameController

/// Siri Remote (black clickpad):
/// - A physical click is always `.select` / buttonA — never leftArrow/rightArrow by side alone
/// - Side-of-pad clicks: read GameController absolute d‑pad at the moment of select
/// - Swipes: UISwipeGestureRecognizer
struct TVRemotePad: UIViewRepresentable {
    var onSelect: () -> Void
    var onLeft: () -> Void
    var onRight: () -> Void
    var onUp: () -> Void
    var onDown: () -> Void
    /// Physical game controller only (extendedGamepad button Y) — album / privacy editing.
    var onEdit: (() -> Void)?
    var onDebug: ((String) -> Void)?

    func makeUIView(context: Context) -> PadView {
        let view = PadView()
        view.apply(
            onSelect: onSelect,
            onLeft: onLeft,
            onRight: onRight,
            onUp: onUp,
            onDown: onDown,
            onEdit: onEdit,
            onDebug: onDebug
        )
        return view
    }

    func updateUIView(_ uiView: PadView, context: Context) {
        uiView.apply(
            onSelect: onSelect,
            onLeft: onLeft,
            onRight: onRight,
            onUp: onUp,
            onDown: onDown,
            onEdit: onEdit,
            onDebug: onDebug
        )
    }

    final class PadView: UIView {
        var onSelect: (() -> Void)?
        var onLeft: (() -> Void)?
        var onRight: (() -> Void)?
        var onUp: (() -> Void)?
        var onDown: (() -> Void)?
        var onEdit: (() -> Void)?
        var onDebug: ((String) -> Void)?

        private var dpadX: Float = 0
        private var dpadY: Float = 0
        /// Only treat as a side-click when clearly out on the edge.
        private let threshold: Float = 0.55
        private var gesturesInstalled = false
        private var lastSelectAt: Date = .distantPast
        private var lastEditAt: Date = .distantPast
        private var boundControllerIDs = Set<ObjectIdentifier>()

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isUserInteractionEnabled = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override var canBecomeFocused: Bool { true }

        func apply(
            onSelect: @escaping () -> Void,
            onLeft: @escaping () -> Void,
            onRight: @escaping () -> Void,
            onUp: @escaping () -> Void,
            onDown: @escaping () -> Void,
            onEdit: (() -> Void)?,
            onDebug: ((String) -> Void)?
        ) {
            self.onSelect = onSelect
            self.onLeft = onLeft
            self.onRight = onRight
            self.onUp = onUp
            self.onDown = onDown
            self.onEdit = onEdit
            self.onDebug = onDebug
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            installGesturesIfNeeded()
            observeControllers()
            bindExistingControllers()
            claimFocus()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            claimFocus()
        }

        private func claimFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                self.setNeedsFocusUpdate()
                self.updateFocusIfNeeded()
            }
        }

        private func installGesturesIfNeeded() {
            guard !gesturesInstalled else { return }
            gesturesInstalled = true

            let select = UITapGestureRecognizer(target: self, action: #selector(handleSelectPress))
            select.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
            addGestureRecognizer(select)

            addArrowTap(.leftArrow, #selector(fireLeft))
            addArrowTap(.rightArrow, #selector(fireRight))
            addArrowTap(.upArrow, #selector(fireUp))
            addArrowTap(.downArrow, #selector(fireDown))

            addSwipe(.left, #selector(fireLeft))
            addSwipe(.right, #selector(fireRight))
            addSwipe(.up, #selector(fireUp))
            addSwipe(.down, #selector(fireDown))
        }

        private func addArrowTap(_ type: UIPress.PressType, _ action: Selector) {
            let g = UITapGestureRecognizer(target: self, action: action)
            g.allowedPressTypes = [NSNumber(value: type.rawValue)]
            addGestureRecognizer(g)
        }

        private func addSwipe(_ direction: UISwipeGestureRecognizer.Direction, _ action: Selector) {
            let g = UISwipeGestureRecognizer(target: self, action: action)
            g.direction = direction
            addGestureRecognizer(g)
        }

        private func observeControllers() {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(controllerConnected(_:)),
                name: .GCControllerDidConnect,
                object: nil
            )
        }

        @objc private func controllerConnected(_ note: Notification) {
            if let controller = note.object as? GCController {
                bind(controller)
            }
        }

        private func bindExistingControllers() {
            let list = GCController.controllers()
            list.forEach(bind)
            onDebug?("controllers=\(list.count)")
        }

        private func bind(_ controller: GCController) {
            let id = ObjectIdentifier(controller)
            guard !boundControllerIDs.contains(id) else { return }
            boundControllerIDs.insert(id)

            if let micro = controller.microGamepad {
                micro.reportsAbsoluteDpadValues = true
                micro.dpad.valueChangedHandler = { [weak self] _, x, y in
                    self?.dpadX = x
                    self?.dpadY = y
                }
                // Primary click on the Siri Remote maps to buttonA.
                micro.buttonA.pressedChangedHandler = { [weak self] _, _, pressed in
                    guard pressed else { return }
                    self?.onDebug?("buttonA pressed")
                    self?.handleSelectPress()
                }
                onDebug?("bound microGamepad \(controller.vendorName ?? "?")")
            }

            // Album editing is game-controller only — never Siri Remote Play/Pause (used by music).
            if let extended = controller.extendedGamepad {
                extended.buttonY.pressedChangedHandler = { [weak self] _, _, pressed in
                    guard pressed else { return }
                    self?.fireEdit()
                }
                extended.dpad.valueChangedHandler = { [weak self] _, x, y in
                    self?.dpadX = x
                    self?.dpadY = y
                }
                extended.buttonA.pressedChangedHandler = { [weak self] _, _, pressed in
                    guard pressed else { return }
                    self?.handleSelectPress()
                }
                onDebug?("bound extendedGamepad \(controller.vendorName ?? "?") (Y=edit)")
            }
        }

        /// Also catch Select through the responder chain if gestures miss it.
        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            var handled = false
            for press in presses {
                switch press.type {
                case .select:
                    onDebug?("pressesBegan select")
                    handleSelectPress()
                    handled = true
                case .leftArrow:
                    fireLeft()
                    handled = true
                case .rightArrow:
                    fireRight()
                    handled = true
                case .upArrow:
                    fireUp()
                    handled = true
                case .downArrow:
                    fireDown()
                    handled = true
                default:
                    // Intentionally ignore playPause — reserved for system music.
                    break
                }
            }
            if !handled {
                super.pressesBegan(presses, with: event)
            }
        }

        @objc private func handleSelectPress() {
            // Debounce: buttonA + UITap + pressesBegan can all fire for one click.
            let now = Date()
            guard now.timeIntervalSince(lastSelectAt) > 0.25 else {
                onDebug?("select ignored (debounce)")
                return
            }
            lastSelectAt = now

            let x = dpadX
            let y = dpadY
            onDebug?(String(format: "select dpad x=%.2f y=%.2f", x, y))

            if x <= -threshold {
                onDebug?("select→LEFT")
                onLeft?()
            } else if x >= threshold {
                onDebug?("select→RIGHT")
                onRight?()
            } else if y >= threshold {
                onDebug?("select→UP")
                onUp?()
            } else if y <= -threshold {
                onDebug?("select→DOWN")
                onDown?()
            } else {
                onDebug?("select→CENTER")
                onSelect?()
            }
        }

        @objc private func fireLeft() { onDebug?("LEFT"); onLeft?() }
        @objc private func fireRight() { onDebug?("RIGHT"); onRight?() }
        @objc private func fireUp() { onDebug?("UP"); onUp?() }
        @objc private func fireDown() { onDebug?("DOWN"); onDown?() }

        @objc private func fireEdit() {
            let now = Date()
            guard now.timeIntervalSince(lastEditAt) > 0.35 else {
                onDebug?("edit ignored (debounce)")
                return
            }
            lastEditAt = now
            onDebug?("EDIT (game controller Y)")
            onEdit?()
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}

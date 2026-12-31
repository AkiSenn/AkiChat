import SwiftUI
import UIKit

/// Observe public UIScrollView properties without replacing SwiftUI's delegate.
final class ScrollFollowController: NSObject, ObservableObject {
    @Published private(set) var following = true
    private weak var scroll: UIScrollView?
    private var observations: [NSKeyValueObservation] = []
    private var pending: DispatchWorkItem?
    private var dragStartBottom: CGFloat?
    static func nearBottom(offset: CGFloat, content: CGFloat, viewport: CGFloat, bottomInset: CGFloat,
                           dragStartBottom: CGFloat? = nil) -> Bool {
        // Allow a wide landing zone on the way back, but respect a short pull into history.
        let visibleBottom = offset + viewport - bottomInset
        let pulledAway = (dragStartBottom ?? visibleBottom) - visibleBottom > 8
        return content - visibleBottom <= (pulledAway ? 8 : 48)
    }
    func attach(_ view: UIScrollView) {
        guard scroll !== view else { return }; detach(); scroll = view
        view.keyboardDismissMode = .interactive
        view.panGestureRecognizer.addTarget(self, action: #selector(panChanged(_:)))
        observations = [view.observe(\.contentSize, options: [.new]) { [weak self] _, _ in self?.schedule() },
                        view.observe(\.bounds, options: [.new]) { [weak self] _, _ in self?.schedule() },
                        view.observe(\.contentOffset, options: [.new]) { [weak self] view, _ in
                            if view.isDragging || view.isDecelerating { self?.userScrolled(view) }
                        }]
        schedule()
    }
    func detach() {
        pending?.cancel(); pending = nil
        scroll?.panGestureRecognizer.removeTarget(self, action: #selector(panChanged(_:)))
        observations = []; scroll = nil; dragStartBottom = nil
    }
    func resume() {
        dragStartBottom = nil
        if !following { following = true }
        schedule()
    }
    func pause() { if following { following = false }; pending?.cancel(); pending = nil }
    private func userScrolled(_ view: UIScrollView) {
        let bottom = Self.nearBottom(offset: view.contentOffset.y, content: view.contentSize.height,
                                     viewport: view.bounds.height, bottomInset: view.adjustedContentInset.bottom,
                                     dragStartBottom: dragStartBottom)
        if !bottom { pause() }
        else if !following { following = true }
    }
    @objc private func panChanged(_ gesture: UIPanGestureRecognizer) {
        handlePan(gesture.state)
    }
    func handlePan(_ state: UIGestureRecognizer.State) {
        guard let view = scroll else { return }
        let scrollable = view.contentSize.height + view.adjustedContentInset.top + view.adjustedContentInset.bottom > view.bounds.height + 8
        if state == .began {
            // Interactive keyboard dismissal can change both the offset and the viewport.
            dragStartBottom = view.contentOffset.y + view.bounds.height - view.adjustedContentInset.bottom
            if scrollable { pause() }
        } else if state == .ended || state == .cancelled {
            if !scrollable { resume(); return }
            // Keep the same origin for offset callbacks during deceleration.
            userScrolled(view)
            schedule()
        }
    }
    func schedule() {
        guard following, pending == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }; self.pending = nil
            guard self.following, let view = self.scroll, !view.isDragging, !view.isDecelerating else { return }
            let target = max(-view.adjustedContentInset.top, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
            if abs(view.contentOffset.y - target) > 1 { view.setContentOffset(CGPoint(x: view.contentOffset.x, y: target), animated: false) }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
    deinit { detach() }
}

struct ScrollMetricsReader: UIViewRepresentable {
    let controller: ScrollFollowController
    final class Marker: UIView {
        weak var controller: ScrollFollowController?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.window != nil else { return }
                var candidate = self.superview
                while let view = candidate {
                    if let scroll = view as? UIScrollView { self.controller?.attach(scroll); return }
                    candidate = view.superview
                }
            }
        }
    }
    func makeUIView(context: Context) -> Marker {
        let view = Marker(); view.controller = controller; view.isUserInteractionEnabled = false; return view
    }
    func updateUIView(_ view: Marker, context: Context) {}
    static func dismantleUIView(_ view: Marker, coordinator: ()) { view.controller?.detach() }
}

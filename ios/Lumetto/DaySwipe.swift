import SwiftUI

private struct SidewaysSwipe: ViewModifier {
    let step: (Int) -> Void

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 30, coordinateSpace: .global).onEnded { drag in
                let x = drag.translation.width, y = drag.translation.height
                guard abs(x) > 60, abs(x) > 2 * abs(y) else { return }
                // Fingers moving left bring the next day in.
                step(x < 0 ? 1 : -1)
            }
        )
    }
}

extension View {
    func sidewaysSwipe(step: @escaping (Int) -> Void) -> some View {
        modifier(SidewaysSwipe(step: step))
    }
}

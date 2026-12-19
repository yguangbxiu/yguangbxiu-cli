import SwiftUI

/// One folder's task-row motion. The actual drawing lives in
/// `SidebarRowFlowRenderer` (Core Animation): two state-coloured scan bands
/// sweeping each active row left→right continuously, plus a status-coloured
/// arc travelling the row's rounded-rectangle perimeter (per-state dash
/// pattern / lap duration / step cadence).
///
/// Only rows with a live `StatusFlowKind` participate. Reduce Motion keeps
/// the static border tracks + arcs and omits the scan bands. Animations run on
/// the render server, so motion stays smooth regardless of main-thread load.
struct SidebarRowFlowLayer: View {
    let frames: [WireRowFrame]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SidebarRowFlowRepresentable(
            frames: frames,
            animated: !reduceMotion,
            light: Theme.resolved.isLight
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

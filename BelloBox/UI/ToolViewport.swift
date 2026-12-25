import AppKit
import SwiftUI

/// Keep the native window inside the display while making every control
/// reachable on displays smaller than a tool's usable layout. The scroll view
/// has no active axes at normal sizes, leaving the tool's own canvas/editor
/// scrolling in charge.
struct ToolViewport<Content: View>: View {
    let minimumSize: CGSize
    let content: Content

    init(minimumSize: CGSize, @ViewBuilder content: () -> Content) {
        self.minimumSize = minimumSize
        self.content = content()
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = ToolViewportLayout(minimum: minimumSize, available: geometry.size,
                                            scrollerWidth: NSScroller.preferredScrollerStyle == .legacy
                                                ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0)
            ScrollView(layout.axes) {
                content.frame(width: layout.contentSize.width, height: layout.contentSize.height)
                    .clearScrollerTrack()
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        // The hosted tool owns its glass/solid surface. An opaque viewport
        // underneath would cover the desktop through translucent materials.
    }

}

struct ToolViewportLayout {
    let contentSize: CGSize
    let axes: Axis.Set

    init(minimum: CGSize, available: CGSize, scrollerWidth: CGFloat) {
        // A scroll bar that takes space on one axis must not call up the other one:
        // a window a few points too low would get two bars and lose its footer.
        // The tool is laid out that much narrower instead. So a view hosted here
        // must not repeat its minimum in a frame of its own.
        let horizontal = minimum.width > available.width
        let vertical = minimum.height > available.height
        axes = [horizontal ? .horizontal : [], vertical ? .vertical : []]
        let free = CGSize(width: available.width - (vertical ? scrollerWidth : 0), height: available.height - (horizontal ? scrollerWidth : 0))
        contentSize = CGSize(width: horizontal ? minimum.width : free.width, height: vertical ? minimum.height : free.height)
    }
}

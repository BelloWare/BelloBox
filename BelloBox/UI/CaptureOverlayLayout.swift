import CoreGraphics

/// Places the scroll-to-capture HUD next to the live selection. The selection is sampled
/// continuously, so the HUD must stay outside it whenever there is any room: below,
/// above, right, then left; only a selection that fills the display gets the HUD inside
/// (along its bottom edge).
struct ScrollCaptureHUDLayout {
    /// `size` is the panel's full size; `padding` is its transparent margin, which may
    /// overlap the selection. The returned frame is the full panel frame.
    static func frame(selection: CGRect, bounds: CGRect, size: CGSize, padding: CGFloat = 0, gap: CGFloat = 4, inset: CGFloat = 4) -> CGRect {
        let visible = CGSize(width: max(1, size.width - padding * 2), height: max(1, size.height - padding * 2))
        return visibleFrame(selection: selection, bounds: bounds, size: visible, gap: gap, inset: inset)
            .insetBy(dx: -padding, dy: -padding)
    }

    /// Tries each candidate panel size in order and returns the first whose visible card
    /// stays outside the selection, or the last candidate (placed inside) when none does.
    static func placement(
        selection: CGRect,
        bounds: CGRect,
        sizes: [CGSize],
        padding: CGFloat = 0,
        gap: CGFloat = 4,
        inset: CGFloat = 4
    ) -> (sizeIndex: Int, frame: CGRect) {
        precondition(!sizes.isEmpty, "at least one HUD size is required")
        var result = (sizeIndex: 0, frame: CGRect.zero)
        for (index, size) in sizes.enumerated() {
            let frame = frame(selection: selection, bounds: bounds, size: size, padding: padding, gap: gap, inset: inset)
            result = (index, frame)
            if !frame.insetBy(dx: padding, dy: padding).intersects(selection) {
                break
            }
        }
        return result
    }

    /// When the visible HUD card had to be placed inside the selection, returns the part of
    /// the selection above the card (so sampled frames never contain the HUD); nil when
    /// too little would remain. Returns the selection unchanged when they do not overlap.
    static func selectionAvoiding(hud: CGRect, selection: CGRect, gap: CGFloat, minimumHeight: CGFloat) -> CGRect? {
        guard hud.intersects(selection) else { return selection }
        let height = hud.minY - gap - selection.minY
        guard height >= minimumHeight else { return nil }
        return CGRect(x: selection.minX, y: selection.minY, width: selection.width, height: height)
    }

    private static func visibleFrame(selection: CGRect, bounds: CGRect, size: CGSize, gap: CGFloat, inset: CGFloat) -> CGRect {
        let width = min(size.width, max(1, bounds.width - inset * 2))
        let height = min(size.height, max(1, bounds.height - inset * 2))
        let clampedX = min(max(selection.minX, bounds.minX + inset), bounds.maxX - width - inset)
        let clampedY = min(max(selection.midY - height / 2, bounds.minY + inset), bounds.maxY - height - inset)

        let below = selection.maxY + gap
        if below + height <= bounds.maxY - inset {
            return CGRect(x: clampedX, y: below, width: width, height: height)
        }
        let above = selection.minY - gap - height
        if above >= bounds.minY + inset {
            return CGRect(x: clampedX, y: above, width: width, height: height)
        }
        let right = selection.maxX + gap
        if right + width <= bounds.maxX - inset {
            return CGRect(x: right, y: clampedY, width: width, height: height)
        }
        let left = selection.minX - gap - width
        if left >= bounds.minX + inset {
            return CGRect(x: left, y: clampedY, width: width, height: height)
        }
        let insideY = min(max(selection.maxY - height - inset, bounds.minY + inset), bounds.maxY - height - inset)
        return CGRect(x: clampedX, y: insideY, width: width, height: height)
    }
}

struct CaptureOverlayAccessoryLayout {
    static func frame(
        selection: CGRect,
        bounds: CGRect,
        preferredSize: CGSize,
        gap: CGFloat = 10,
        inset: CGFloat = 12
    ) -> CGRect {
        let width = min(preferredSize.width, max(280, bounds.width - inset * 2))
        let height = min(preferredSize.height, max(52, bounds.height - inset * 2))
        let x = min(max(selection.minX, inset), bounds.maxX - width - inset)
        var y = selection.minY - height - gap
        if y < bounds.minY + inset {
            y = selection.maxY + gap
        }
        y = min(max(y, bounds.minY + inset), bounds.maxY - height - inset)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

import AppKit
import ScreenCaptureKit

struct CaptureOptions: Equatable {
    var includeCursor: Bool
    var hideBelloBoxWindows: Bool
    var delayAfterHidingOverlays: TimeInterval

    static let `default` = CaptureOptions(
        includeCursor: false,
        hideBelloBoxWindows: true,
        delayAfterHidingOverlays: 0.15
    )
}

@MainActor
protocol ScreenshotCapturing {
    func capture(_ target: CaptureTarget, options: CaptureOptions) async throws -> ScreenshotDocument
}

@MainActor
protocol CapturableWindowProviding {
    func capturableWindows() async throws -> [CaptureWindow]
}

@MainActor
final class ScreenCaptureService {
    enum CaptureError: LocalizedError, Equatable {
        case permissionDenied
        case userCancelled
        case noDisplayFound
        case noWindowFound
        case captureFailed(String)
        case protectedContent

        var errorDescription: String? {
            switch self {
            case .permissionDenied:
                return "Screen Recording permission is required to capture screenshots."
            case .userCancelled:
                return "Screenshot capture was cancelled."
            case .noDisplayFound:
                return "No display could be found for this capture."
            case .noWindowFound:
                return "No capturable window could be found."
            case let .captureFailed(message):
                return "The screenshot couldn't be taken. \(message)"
            case .protectedContent:
                return "This content cannot be captured."
            }
        }
    }

    var beforeCapture: (() -> Void)?
    var afterCapture: (() -> Void)?
    private let captureEngineProvider: () -> ScreenshotCaptureEngine
    private let diagnosticsEnabledProvider: () -> Bool
    private let diagnosticsWriter: (String, Bool, [String]) -> Void
    private var cachedShareableContent: (date: Date, content: SCShareableContent)?
    private var screenParametersObserver: NSObjectProtocol?

    init(
        captureEngineProvider: @escaping () -> ScreenshotCaptureEngine = { AppSettings.shared.screenshotCaptureEngine },
        diagnosticsEnabledProvider: @escaping () -> Bool = { AppSettings.shared.captureDiagnosticsEnabled },
        diagnosticsWriter: @escaping (String, Bool, [String]) -> Void = { event, enabled, details in
            CaptureDiagnostics.log(event, enabled: enabled, details: details)
        }
    ) {
        self.captureEngineProvider = captureEngineProvider
        self.diagnosticsEnabledProvider = diagnosticsEnabledProvider
        self.diagnosticsWriter = diagnosticsWriter
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.cachedShareableContent = nil
                DisplayCaptureTrustCache.shared.invalidateAll()
                self?.diagnosticsWriter(
                    "displayCapture.verify.cacheInvalidated",
                    self?.diagnosticsEnabledProvider() ?? false,
                    ["reason=screenParametersChanged"]
                )
            }
        }
    }

    deinit {
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
        }
    }

    func document(fromSnapshot snapshot: DisplaySnapshot, cocoaRect: CGRect, source: ScreenshotSource) throws -> ScreenshotDocument {
        let boundedRect = cocoaRect.intersection(snapshot.screenFrame).standardized
        guard boundedRect.width >= 1, boundedRect.height >= 1 else {
            throw CaptureError.captureFailed("The selected area was outside the display bounds.")
        }
        let pixelRect = ScreenCoordinateSpace.cocoaRectToImagePixelRect(
            boundedRect,
            screenFrame: snapshot.screenFrame,
            imageSize: CGSize(width: snapshot.image.width, height: snapshot.image.height)
        )
        let imageBounds = CGRect(x: 0, y: 0, width: snapshot.image.width, height: snapshot.image.height)
        let cropRect = pixelRect.intersection(imageBounds).integral
        guard cropRect.width > 0, cropRect.height > 0,
              let crop = snapshot.image.cropping(to: cropRect)
        else {
            throw CaptureError.captureFailed("The selected area was outside the display bounds.")
        }
        let scale = ScreenCoordinateSpace.imageScale(pixelWidth: snapshot.image.width, screenFrame: snapshot.screenFrame)
        try validate(crop)
        return ScreenshotDocument(
            baseImage: crop,
            scale: scale,
            source: source
        )
    }

    /// Builds a selection from the exact pixels shown by the overlay, including windows
    /// spanning displays with different backing scales. No window visibility changes.
    func document(fromSnapshots snapshots: [DisplaySnapshot], cocoaRect: CGRect, source: ScreenshotSource) throws -> ScreenshotDocument {
        let intersecting = snapshots.filter { $0.screenFrame.intersects(cocoaRect) }
        guard let first = intersecting.first else {
            throw CaptureError.captureFailed("This display could not be frozen. Please start a new capture.")
        }
        if intersecting.count == 1 {
            return try document(fromSnapshot: first, cocoaRect: cocoaRect, source: source)
        }
        let scale = intersecting.map { CGFloat($0.image.width) / $0.screenFrame.width }.max() ?? 1
        let width = max(1, Int((cocoaRect.width * scale).rounded()))
        let height = max(1, Int((cocoaRect.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CaptureError.captureFailed("Could not combine the display snapshots.")
        }
        context.interpolationQuality = .high
        for snapshot in intersecting {
            context.draw(snapshot.image, in: CGRect(
                x: (snapshot.screenFrame.minX - cocoaRect.minX) * scale,
                y: (snapshot.screenFrame.minY - cocoaRect.minY) * scale,
                width: snapshot.screenFrame.width * scale,
                height: snapshot.screenFrame.height * scale
            ))
        }
        guard let image = context.makeImage() else { throw CaptureError.protectedContent }
        return ScreenshotDocument(baseImage: image, scale: scale, source: source)
    }

    /// Captures every display as it is right now. The overlay shows these frozen images
    /// instead of the live screen, so transient UI (hover states, menus, tooltips) that
    /// was visible when the shortcut fired survives, and no second capture is needed
    /// after the selection. Displays that fail are skipped; the call only throws when no
    /// display could be captured.
    func captureDisplaySnapshots(options: CaptureOptions = .default) async throws -> [DisplaySnapshot] {
        guard ScreenCapturePermission.isTrusted else { throw CaptureError.permissionDenied }
        if options.hideBelloBoxWindows {
            beforeCapture?()
        }
        defer {
            if options.hideBelloBoxWindows {
                afterCapture?()
            }
        }
        if options.delayAfterHidingOverlays > 0 {
            // The list of displays is asked for while our panels go away, not after.
            let content = Task { _ = try? await shareableContent() }
            try await Task.sleep(nanoseconds: UInt64(options.delayAfterHidingOverlays * 1_000_000_000))
            await content.value
        }

        var snapshots: [DisplaySnapshot] = []
        var firstCaptureError: Error?
        for screen in NSScreen.screens {
            guard let displayID = ScreenCoordinateSpace.displayID(for: screen) else { continue }
            try Task.checkCancellation()
            do {
                let image = try await captureDisplay(displayID, includeCursor: options.includeCursor)
                try validate(image)
                snapshots.append(DisplaySnapshot(
                    displayID: displayID,
                    screenFrame: screen.frame,
                    scale: ScreenCoordinateSpace.imageScale(pixelWidth: image.width, screenFrame: screen.frame),
                    image: image
                ))
            } catch {
                if error is CancellationError { throw error }
                logDisplayCapture(
                    "displaySnapshot.error",
                    ["displayID=\(displayID)", "error=\(error.localizedDescription)"]
                )
                if firstCaptureError == nil {
                    firstCaptureError = error
                }
            }
        }
        if snapshots.isEmpty {
            throw firstCaptureError ?? CaptureError.noDisplayFound
        }
        return snapshots
    }

    /// Captures just `area`, resampled to exactly `pixelSize`, for cheap repeated sampling
    /// (scroll-to-capture). Uses whichever engine earlier full captures established as
    /// trustworthy for the display; the legacy engine is the fallback when
    /// ScreenCaptureKit cannot serve the region.
    func captureRegionImage(_ area: CaptureArea, pixelSize: CGSize) async throws -> CGImage {
        guard ScreenCapturePermission.isTrusted else { throw CaptureError.permissionDenied }
        let (screen, displayID) = try resolveDisplay(for: area)
        let boundedRect = area.cocoaRect.intersection(screen.frame).standardized
        guard boundedRect.width >= 1, boundedRect.height >= 1 else {
            throw CaptureError.captureFailed("The selected area was outside the display bounds.")
        }
        let width = max(1, Int(pixelSize.width.rounded()))
        let height = max(1, Int(pixelSize.height.rounded()))
        // Both engines take the region in display points with a top-left origin.
        let displayRect = CGRect(
            x: boundedRect.minX - screen.frame.minX,
            y: screen.frame.maxY - boundedRect.maxY,
            width: boundedRect.width,
            height: boundedRect.height
        )
        let topology = DisplayCaptureTopology.current()
        let decision = DisplayCaptureEnginePolicy.decision(
            setting: captureEngineProvider(),
            cachedVerdict: DisplayCaptureTrustCache.shared.cachedVerdict(displayID: displayID, topology: topology),
            legacyAvailable: true
        )
        if decision.engine == .legacy,
           let image = Self.legacyRegionImage(displayID: displayID, displayRect: displayRect, width: width, height: height) {
            return image
        }
        do {
            // Region sampling runs several times per second; enumerating shareable
            // content each time costs more than the capture itself, and the display
            // list does not change mid-session (a failure falls back to legacy below).
            let content = try await shareableContent(maxAge: 10)
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw CaptureError.noDisplayFound
            }
            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = displayRect
            configuration.width = width
            configuration.height = height
            configuration.showsCursor = false
            configuration.capturesAudio = false
            let image = try await capture(filter: filter, configuration: configuration)
            try validate(image)
            return try Self.resampled(image, width: width, height: height)
        } catch {
            if error is CancellationError { throw error }
            if let image = Self.legacyRegionImage(displayID: displayID, displayRect: displayRect, width: width, height: height) {
                return image
            }
            throw error
        }
    }

    private static func legacyRegionImage(displayID: CGDirectDisplayID, displayRect: CGRect, width: Int, height: Int) -> CGImage? {
        guard let image = CGDisplayCreateImage(displayID, rect: displayRect) else { return nil }
        return try? resampled(image, width: width, height: height)
    }

    private static func resampled(_ image: CGImage, width: Int, height: Int) throws -> CGImage {
        guard image.width != width || image.height != height else { return image }
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw CaptureError.captureFailed("Could not resample the captured region.")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let output = context.makeImage() else {
            throw CaptureError.captureFailed("Could not resample the captured region.")
        }
        return output
    }

    /// Builds a document that keeps the entire display image and expresses the selection
    /// as the crop rect, so the editor can grow or move the selection afterwards without
    /// capturing again. A selection covering the whole display leaves the crop unset.
    func displayDocument(fromSnapshot snapshot: DisplaySnapshot, selectionCocoaRect: CGRect, source: ScreenshotSource) throws -> ScreenshotDocument {
        try validate(snapshot.image)
        let imageSize = CGSize(width: snapshot.image.width, height: snapshot.image.height)
        let cropRect = try Self.selectionPixelRect(
            selectionCocoaRect,
            screenFrame: snapshot.screenFrame,
            imageSize: imageSize
        )
        let scale = ScreenCoordinateSpace.imageScale(pixelWidth: snapshot.image.width, screenFrame: snapshot.screenFrame)
        let fullImage = CGRect(origin: .zero, size: imageSize)
        return ScreenshotDocument(
            baseImage: snapshot.image,
            scale: scale,
            source: source,
            cropRect: cropRect == fullImage ? nil : cropRect
        )
    }

    /// Captures the whole display hosting `area` and returns a display-backed document
    /// whose crop rect is the selected area (see `displayDocument(fromSnapshot:...)`).
    func captureAreaWithinDisplay(_ area: CaptureArea, options: CaptureOptions = .default) async throws -> ScreenshotDocument {
        guard ScreenCapturePermission.isTrusted else { throw CaptureError.permissionDenied }
        if options.hideBelloBoxWindows {
            beforeCapture?()
        }
        defer {
            if options.hideBelloBoxWindows {
                afterCapture?()
            }
        }
        if options.delayAfterHidingOverlays > 0 {
            try await Task.sleep(nanoseconds: UInt64(options.delayAfterHidingOverlays * 1_000_000_000))
        }

        let (screen, displayID) = try resolveDisplay(for: area)
        let image = try await captureDisplay(displayID, includeCursor: options.includeCursor)
        try validate(image)
        let snapshot = DisplaySnapshot(
            displayID: displayID,
            screenFrame: screen.frame,
            scale: ScreenCoordinateSpace.imageScale(pixelWidth: image.width, screenFrame: screen.frame),
            image: image
        )
        return try displayDocument(
            fromSnapshot: snapshot,
            selectionCocoaRect: area.cocoaRect,
            source: .area(rect: area.cocoaRect, displayID: displayID)
        )
    }

    func capture(_ target: CaptureTarget, options: CaptureOptions = .default) async throws -> ScreenshotDocument {
        guard ScreenCapturePermission.isTrusted else { throw CaptureError.permissionDenied }
        if options.hideBelloBoxWindows {
            beforeCapture?()
        }
        defer {
            if options.hideBelloBoxWindows {
                afterCapture?()
            }
        }
        if options.delayAfterHidingOverlays > 0 {
            try await Task.sleep(nanoseconds: UInt64(options.delayAfterHidingOverlays * 1_000_000_000))
        }

        switch target {
        case let .display(display):
            let image = try await captureDisplay(display.displayID, includeCursor: options.includeCursor)
            try validate(image)
            return ScreenshotDocument(
                baseImage: image,
                scale: displayScale(displayID: display.displayID, image: image),
                source: .display(displayID: display.displayID)
            )
        case let .area(area):
            let (screen, displayID) = try resolveDisplay(for: area)
            let boundedRect = area.cocoaRect.intersection(screen.frame).standardized
            guard boundedRect.width >= 1, boundedRect.height >= 1 else {
                throw CaptureError.captureFailed("The selected area was outside the display bounds.")
            }
            let image = try await captureDisplay(displayID, includeCursor: options.includeCursor)
            let pixelRect = ScreenCoordinateSpace.cocoaRectToImagePixelRect(
                boundedRect,
                screenFrame: screen.frame,
                imageSize: CGSize(width: image.width, height: image.height)
            )
            let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let cropRect = pixelRect.intersection(imageBounds).integral
            guard cropRect.width > 0, cropRect.height > 0,
                  let crop = image.cropping(to: cropRect)
            else { throw CaptureError.captureFailed("The selected area was outside the display bounds.") }
            let scale = ScreenCoordinateSpace.imageScale(pixelWidth: image.width, screenFrame: screen.frame)
            try validate(crop)
            return ScreenshotDocument(
                baseImage: crop,
                scale: scale,
                source: .area(rect: area.cocoaRect, displayID: displayID)
            )
        case let .window(window):
            let image = try await captureWindow(window, includeCursor: options.includeCursor)
            try validate(image)
            return ScreenshotDocument(
                baseImage: image,
                scale: window.frame.map { Self.windowImageScale(image: image, frame: $0) } ?? 1,
                source: .window(title: window.title, ownerName: window.ownerName, windowID: window.windowID)
            )
        }
    }

    func captureScreenUnderMouse(options: CaptureOptions = .default) async throws -> ScreenshotDocument {
        let screen = ScreenCoordinateSpace.screenContainingMouse()
        guard let displayID = ScreenCoordinateSpace.displayID(for: screen) else { throw CaptureError.noDisplayFound }
        return try await capture(.display(CaptureDisplay(displayID: displayID, frame: screen.frame)), options: options)
    }

    func capturableWindows() async throws -> [CaptureWindow] {
        let content = try await shareableContent()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return content.windows.compactMap { window in
            guard window.windowID != 0 else { return nil }
            if window.owningApplication?.processID == ownPID { return nil }
            if window.frame.width <= 20 || window.frame.height <= 20 { return nil }
            let cocoaFrame = ScreenCoordinateSpace.cgWindowBoundsToCocoaRect(window.frame)
            return CaptureWindow(
                windowID: window.windowID,
                title: window.title,
                ownerName: window.owningApplication?.applicationName,
                ownerBundleID: window.owningApplication?.bundleIdentifier,
                ownerProcessID: window.owningApplication?.processID,
                frame: cocoaFrame,
                captureMode: .independentWindow,
                allowsVisibleFrameFallback: Self.coversDisplay(cocoaFrame)
            )
        }
        .includingSystemSurfaces()
        .sorted {
            let left = "\($0.ownerName ?? "") \($0.title ?? "")"
            let right = "\($1.ownerName ?? "") \($1.title ?? "")"
            return left.localizedCaseInsensitiveCompare(right) == .orderedAscending
        }
    }

    private func captureDisplay(_ displayID: CGDirectDisplayID, includeCursor: Bool) async throws -> CGImage {
        let requestedBounds = CGDisplayBounds(displayID)
        let topology = DisplayCaptureTopology.current()
        let engineSetting = captureEngineProvider()
        let cachedVerdict = DisplayCaptureTrustCache.shared.cachedVerdict(displayID: displayID, topology: topology)
        var engineDecision = DisplayCaptureEnginePolicy.decision(
            setting: engineSetting,
            cachedVerdict: cachedVerdict,
            legacyAvailable: true
        )

        if engineDecision.engine == .legacy {
            if let image = legacyCaptureDisplayIfAvailable(
                displayID,
                reason: "engineSetting=\(engineSetting.rawValue) cachedVerify=\(engineDecision.verify.rawValue)",
                requestedBounds: requestedBounds,
                topology: topology,
                verify: engineDecision.verify,
                sckAvailability: engineSetting == .legacy ? .skipped : .available
            ) {
                return image
            }
            if engineSetting == .legacy {
                throw CaptureError.noDisplayFound
            }
            logDisplayCapture(
                "displayCapture.verify.legacyUnavailable",
                [
                    "requestedDisplayID=\(displayID)",
                    "topology=\(topology.description)",
                    "cachedVerify=\(engineDecision.verify.rawValue)",
                    "fallback=screenCaptureKit",
                ]
            )
            engineDecision = DisplayCaptureEnginePolicy.Decision(
                engine: .sck,
                verify: engineDecision.verify,
                usesCachedVerdict: engineDecision.usesCachedVerdict
            )
        }

        let content: SCShareableContent
        do {
            content = try await shareableContent()
        } catch {
            if error is CancellationError { throw error }
            return try legacyCaptureDisplay(
                displayID,
                reason: "shareableContentFailed error=\(error.localizedDescription)",
                requestedBounds: requestedBounds,
                originalError: error,
                topology: topology,
                verify: .skipped,
                sckAvailability: .unavailable
            )
        }
        let initialCandidates = Self.displayCandidates(from: content.displays)
        logDisplayCapture(
            "displayCapture.resolve.initial",
            [
                "requestedDisplayID=\(displayID)",
                "requestedBounds=\(Self.serialize(requestedBounds))",
                "availableSCKDisplayIDs=\(Self.displayIDSummary(initialCandidates))",
            ]
        )

        let refreshedContent: SCShareableContent?
        let refreshedCandidates: [DisplayCaptureCandidate]?
        if initialCandidates.contains(where: { $0.displayID == displayID }) {
            refreshedContent = nil
            refreshedCandidates = nil
        } else {
            do {
                refreshedContent = try await shareableContent(forceRefresh: true)
                refreshedCandidates = refreshedContent.map { Self.displayCandidates(from: $0.displays) }
            } catch {
                if error is CancellationError { throw error }
                return try legacyCaptureDisplay(
                    displayID,
                    reason: "shareableContentRefreshFailed error=\(error.localizedDescription)",
                    requestedBounds: requestedBounds,
                    originalError: error,
                    topology: topology,
                    verify: .skipped,
                    sckAvailability: .unavailable
                )
            }
            logDisplayCapture(
                "displayCapture.resolve.refreshed",
                [
                    "requestedDisplayID=\(displayID)",
                    "availableSCKDisplayIDs=\(Self.displayIDSummary(refreshedCandidates ?? []))",
                ]
            )
        }

        let resolution = DisplayCaptureResolver.resolve(
            requestedDisplayID: displayID,
            requestedBounds: requestedBounds,
            initialCandidates: initialCandidates,
            refreshedCandidates: refreshedCandidates,
            legacyFallbackAvailable: true
        )
        let contentForCapture: SCShareableContent
        let candidate: DisplayCaptureCandidate
        let matchPath: DisplayCaptureResolver.MatchPath
        switch resolution {
        case let .screenCaptureKit(resolvedCandidate, source, path):
            candidate = resolvedCandidate
            contentForCapture = (source == .refreshed ? refreshedContent : content) ?? content
            matchPath = path
        case let .legacyFallback(reason):
            return try legacyCaptureDisplay(
                displayID,
                reason: "resolver=\(reason)",
                requestedBounds: requestedBounds,
                topology: topology,
                verify: .skipped,
                sckAvailability: .unavailable
            )
        case .noDisplayFound:
            throw CaptureError.noDisplayFound
        }

        guard let display = contentForCapture.displays.first(where: { $0.displayID == candidate.displayID }) else {
            return try legacyCaptureDisplay(
                displayID,
                reason: "resolvedSCKDisplayMissing path=\(matchPath) resolvedDisplayID=\(candidate.displayID)",
                requestedBounds: requestedBounds,
                topology: topology,
                verify: .skipped,
                sckAvailability: .unavailable
            )
        }

        let pixelSize = ScreenCoordinateSpace.displayPixelSize(
            for: display.displayID,
            fallbackScreen: screen(for: display.displayID) ?? screen(for: displayID)
        )
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.width = max(1, Int(pixelSize.width.rounded()))
        configuration.height = max(1, Int(pixelSize.height.rounded()))
        configuration.showsCursor = includeCursor
        configuration.capturesAudio = false
        logDisplayCapture(
            "displayCapture.sck.begin",
            [
                "requestedDisplayID=\(displayID)",
                "resolvedDisplayID=\(display.displayID)",
                "matchPath=\(matchPath)",
                "engine=sck",
                "verify=\(engineDecision.verify.logValue)",
                "engineSetting=\(engineSetting.rawValue)",
                "resolvedFrame=\(Self.serialize(candidate.frame))",
                "configuration=\(configuration.width)x\(configuration.height)",
                "filter=excludingApplications",
            ]
        )
        do {
            let image = try await capture(filter: filter, configuration: configuration)
            let verifiedImage = verifyScreenCaptureKitDisplayImage(
                image,
                displayID: displayID,
                resolvedDisplayID: display.displayID,
                matchPath: matchPath,
                requestedBounds: requestedBounds,
                topology: topology,
                engineSetting: engineSetting,
                cachedVerdict: cachedVerdict
            )
            logDisplayCapture(
                "displayCapture.sck.success",
                [
                    "requestedDisplayID=\(displayID)",
                    "resolvedDisplayID=\(display.displayID)",
                    "matchPath=\(matchPath)",
                    "engine=\(verifiedImage.engine.rawValue)",
                    "verify=\(verifiedImage.verdict.logValue)",
                    "outputPixels=\(verifiedImage.image.width)x\(verifiedImage.image.height)",
                ]
            )
            return verifiedImage.image
        } catch {
            if error is CancellationError { throw error }
            return try legacyCaptureDisplay(
                displayID,
                reason: "sckCaptureFailed path=\(matchPath) resolvedDisplayID=\(display.displayID) error=\(error.localizedDescription)",
                requestedBounds: requestedBounds,
                originalError: error,
                topology: topology,
                verify: .skipped,
                sckAvailability: .available
            )
        }
    }

    private func captureWindow(_ target: CaptureWindow, includeCursor: Bool) async throws -> CGImage {
        if target.captureMode == .visibleFrame {
            return try await captureVisibleFrame(of: target, includeCursor: includeCursor)
        }

        let content = try await shareableContent()
        guard let window = content.windows.first(where: { $0.windowID == target.windowID }) else {
            if target.allowsVisibleFrameFallback {
                return try await captureVisibleFrame(of: target, includeCursor: includeCursor)
            }
            throw CaptureError.noWindowFound
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let cocoaFrame = target.frame ?? ScreenCoordinateSpace.cgWindowBoundsToCocoaRect(window.frame)
        let pixelSize = windowPixelSize(for: cocoaFrame)
        configuration.width = max(1, Int(pixelSize.width.rounded()))
        configuration.height = max(1, Int(pixelSize.height.rounded()))
        configuration.showsCursor = includeCursor
        configuration.capturesAudio = false
        return try await capture(filter: filter, configuration: configuration)
    }

    private func captureVisibleFrame(of target: CaptureWindow, includeCursor: Bool) async throws -> CGImage {
        guard let frame = target.frame else { throw CaptureError.noWindowFound }
        guard let screen = ScreenCoordinateSpace.strictDisplayForCocoaRect(frame),
              let displayID = ScreenCoordinateSpace.displayID(for: screen)
        else { throw CaptureError.noDisplayFound }
        let boundedRect = frame.intersection(screen.frame).standardized
        guard boundedRect.width >= 1, boundedRect.height >= 1 else {
            throw CaptureError.captureFailed("The selected window was outside the display bounds.")
        }
        let image = try await captureDisplay(displayID, includeCursor: includeCursor)
        let pixelRect = ScreenCoordinateSpace.cocoaRectToImagePixelRect(
            boundedRect,
            screenFrame: screen.frame,
            imageSize: CGSize(width: image.width, height: image.height)
        )
        let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let cropRect = pixelRect.intersection(imageBounds).integral
        guard cropRect.width > 0, cropRect.height > 0,
              let crop = image.cropping(to: cropRect)
        else {
            throw CaptureError.captureFailed("The selected window was outside the display bounds.")
        }
        return crop
    }

    private func capture(filter: SCContentFilter, configuration: SCStreamConfiguration) async throws -> CGImage {
        do {
            if #available(macOS 14.0, *) {
                return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            }
            return try await ScreenCaptureFrameGrabber().capture(filter: filter, configuration: configuration)
        } catch {
            if error is CancellationError {
                throw error
            }
            if let captureError = error as? CaptureError {
                throw captureError
            }
            throw CaptureError.captureFailed(error.localizedDescription)
        }
    }

    private func shareableContent(maxAge: TimeInterval = 0.35, forceRefresh: Bool = false) async throws -> SCShareableContent {
        if forceRefresh {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            cachedShareableContent = (Date(), content)
            return content
        }
        if let cachedShareableContent,
           Date().timeIntervalSince(cachedShareableContent.date) <= maxAge {
            return cachedShareableContent.content
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        cachedShareableContent = (Date(), content)
        return content
    }

    private func resolveDisplay(for area: CaptureArea) throws -> (screen: NSScreen, displayID: CGDirectDisplayID) {
        if let explicitDisplayID = area.displayID {
            guard let explicitScreen = screen(for: explicitDisplayID) else {
                throw CaptureError.noDisplayFound
            }
            return (explicitScreen, explicitDisplayID)
        }
        guard let resolvedScreen = ScreenCoordinateSpace.strictDisplayForCocoaRect(area.cocoaRect),
              let resolvedDisplayID = ScreenCoordinateSpace.displayID(for: resolvedScreen)
        else {
            throw CaptureError.noDisplayFound
        }
        return (resolvedScreen, resolvedDisplayID)
    }

    private static func selectionPixelRect(_ cocoaRect: CGRect, screenFrame: CGRect, imageSize: CGSize) throws -> CGRect {
        let boundedRect = cocoaRect.intersection(screenFrame).standardized
        guard boundedRect.width >= 1, boundedRect.height >= 1 else {
            throw CaptureError.captureFailed("The selected area was outside the display bounds.")
        }
        let pixelRect = ScreenCoordinateSpace.cocoaRectToImagePixelRect(
            boundedRect,
            screenFrame: screenFrame,
            imageSize: imageSize
        )
        let cropRect = pixelRect.intersection(CGRect(origin: .zero, size: imageSize)).integral
        guard cropRect.width > 0, cropRect.height > 0 else {
            throw CaptureError.captureFailed("The selected area was outside the display bounds.")
        }
        return cropRect
    }

    private func validate(_ image: CGImage) throws {
        guard image.width > 0, image.height > 0 else { throw CaptureError.captureFailed("The captured image was empty.") }
    }

    private func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { ScreenCoordinateSpace.displayID(for: $0) == displayID }
    }

    private func displayScale(displayID: CGDirectDisplayID, image: CGImage) -> CGFloat {
        guard let screen = screen(for: displayID) else { return 1 }
        return ScreenCoordinateSpace.imageScale(pixelWidth: image.width, screenFrame: screen.frame)
    }

    private func windowPixelSize(for cocoaFrame: CGRect) -> CGSize {
        guard let screen = ScreenCoordinateSpace.displayForCocoaRect(cocoaFrame),
              let displayID = ScreenCoordinateSpace.displayID(for: screen)
        else {
            return CGSize(width: max(1, cocoaFrame.width), height: max(1, cocoaFrame.height))
        }
        return ScreenCoordinateSpace.pixelSize(
            forCocoaSize: cocoaFrame.size,
            screenFrame: screen.frame,
            displayPixelSize: ScreenCoordinateSpace.displayPixelSize(for: displayID, fallbackScreen: screen)
        )
    }

    private static func windowImageScale(image: CGImage, frame: CGRect) -> CGFloat {
        guard frame.width > 0 else { return 1 }
        return CGFloat(image.width) / frame.width
    }

    private static func coversDisplay(_ rect: CGRect) -> Bool {
        NSScreen.screens.contains { screen in
            let inset: CGFloat = 2
            return abs(rect.minX - screen.frame.minX) <= inset
                && abs(rect.minY - screen.frame.minY) <= inset
                && abs(rect.width - screen.frame.width) <= inset * 2
                && abs(rect.height - screen.frame.height) <= inset * 2
        }
    }

    private struct VerifiedDisplayImage {
        var image: CGImage
        var verdict: DisplayCaptureVerificationVerdict
        var engine: DisplayCaptureChosenEngine
    }

    private func verifyScreenCaptureKitDisplayImage(
        _ image: CGImage,
        displayID: CGDirectDisplayID,
        resolvedDisplayID: CGDirectDisplayID,
        matchPath: DisplayCaptureResolver.MatchPath,
        requestedBounds: CGRect,
        topology: DisplayCaptureTopology,
        engineSetting: ScreenshotCaptureEngine,
        cachedVerdict: DisplayCaptureVerificationVerdict?
    ) -> VerifiedDisplayImage {
        if engineSetting == .screenCaptureKit {
            DisplayCaptureTrustCache.shared.record(
                displayID: displayID,
                topology: topology,
                sckAvailability: .available,
                verificationVerdict: .skipped,
                chosenEngine: .sck,
                reason: "engineSetting=screenCaptureKit"
            )
            return VerifiedDisplayImage(image: image, verdict: .skipped, engine: .sck)
        }

        switch cachedVerdict {
        case .match:
            DisplayCaptureTrustCache.shared.record(
                displayID: displayID,
                topology: topology,
                sckAvailability: .available,
                verificationVerdict: .match,
                chosenEngine: .sck,
                reason: "cachedMatch"
            )
            return VerifiedDisplayImage(image: image, verdict: .match, engine: .sck)
        case .mismatch:
            DisplayCaptureTrustCache.shared.record(
                displayID: displayID,
                topology: topology,
                sckAvailability: .available,
                verificationVerdict: .mismatch,
                chosenEngine: .sck,
                reason: "cachedMismatchLegacyUnavailable"
            )
            return VerifiedDisplayImage(image: image, verdict: .mismatch, engine: .sck)
        case .unverified:
            DisplayCaptureTrustCache.shared.record(
                displayID: displayID,
                topology: topology,
                sckAvailability: .available,
                verificationVerdict: .unverified,
                chosenEngine: .sck,
                reason: "cachedUnverified"
            )
            return VerifiedDisplayImage(image: image, verdict: .unverified, engine: .sck)
        case .skipped, .none:
            break
        }

        logDisplayCapture(
            "displayCapture.verify.legacy.begin",
            [
                "requestedDisplayID=\(displayID)",
                "resolvedDisplayID=\(resolvedDisplayID)",
                "matchPath=\(matchPath)",
                "requestedBounds=\(Self.serialize(requestedBounds))",
                "topology=\(topology.description)",
            ]
        )
        guard let legacyImage = CGDisplayCreateImage(displayID) else {
            logDisplayCapture(
                "displayCapture.verify.legacyUnavailable",
                [
                    "requestedDisplayID=\(displayID)",
                    "resolvedDisplayID=\(resolvedDisplayID)",
                    "matchPath=\(matchPath)",
                    "topology=\(topology.description)",
                    "fallback=screenCaptureKit",
                ]
            )
            DisplayCaptureTrustCache.shared.record(
                displayID: displayID,
                topology: topology,
                sckAvailability: .available,
                verificationVerdict: .unverified,
                chosenEngine: .sck,
                reason: "legacyVerificationUnavailable"
            )
            return VerifiedDisplayImage(image: image, verdict: .unverified, engine: .sck)
        }

        guard let comparison = ImageFingerprintComparator.compare(image, legacyImage) else {
            logDisplayCapture(
                "displayCapture.verify.unavailable",
                [
                    "requestedDisplayID=\(displayID)",
                    "resolvedDisplayID=\(resolvedDisplayID)",
                    "matchPath=\(matchPath)",
                    "fallback=screenCaptureKit",
                ]
            )
            DisplayCaptureTrustCache.shared.record(
                displayID: displayID,
                topology: topology,
                sckAvailability: .available,
                verificationVerdict: .unverified,
                chosenEngine: .sck,
                reason: "fingerprintUnavailable"
            )
            return VerifiedDisplayImage(image: image, verdict: .unverified, engine: .sck)
        }

        let comparisonDetails = [
            "requestedDisplayID=\(displayID)",
            "resolvedDisplayID=\(resolvedDisplayID)",
            "matchPath=\(matchPath)",
            "rawMAD=\(Self.serialize(comparison.rawMeanAbsoluteDifference))",
            "normalizedMAD=\(Self.serialize(comparison.normalizedMeanAbsoluteDifference))",
            "offset=\(comparison.offsetX),\(comparison.offsetY)",
        ]
        if comparison.matches {
            logDisplayCapture("displayCapture.verify.match", comparisonDetails)
            DisplayCaptureTrustCache.shared.record(
                displayID: displayID,
                topology: topology,
                sckAvailability: .available,
                verificationVerdict: .match,
                chosenEngine: .sck,
                reason: "fingerprintMatch"
            )
            return VerifiedDisplayImage(image: image, verdict: .match, engine: .sck)
        }

        logDisplayCapture("displayCapture.verify.mismatch", comparisonDetails + ["fallback=legacy"])
        DisplayCaptureTrustCache.shared.record(
            displayID: displayID,
            topology: topology,
            sckAvailability: .available,
            verificationVerdict: .mismatch,
            chosenEngine: .legacy,
            reason: "fingerprintMismatch"
        )
        return VerifiedDisplayImage(image: legacyImage, verdict: .mismatch, engine: .legacy)
    }

    private func legacyCaptureDisplay(
        _ displayID: CGDirectDisplayID,
        reason: String,
        requestedBounds: CGRect,
        originalError: Error? = nil,
        topology: DisplayCaptureTopology,
        verify: DisplayCaptureVerificationVerdict,
        sckAvailability: DisplayCaptureSCKAvailability
    ) throws -> CGImage {
        guard let image = legacyCaptureDisplayIfAvailable(
            displayID,
            reason: reason,
            requestedBounds: requestedBounds,
            topology: topology,
            verify: verify,
            sckAvailability: sckAvailability,
            originalError: originalError
        ) else {
            if let originalError {
                throw CaptureError.captureFailed(originalError.localizedDescription)
            }
            throw CaptureError.noDisplayFound
        }
        return image
    }

    private func legacyCaptureDisplayIfAvailable(
        _ displayID: CGDirectDisplayID,
        reason: String,
        requestedBounds: CGRect,
        topology: DisplayCaptureTopology,
        verify: DisplayCaptureVerificationVerdict,
        sckAvailability: DisplayCaptureSCKAvailability,
        originalError: Error? = nil
    ) -> CGImage? {
        logDisplayCapture(
            "displayCapture.legacy.begin",
            [
                "requestedDisplayID=\(displayID)",
                "requestedBounds=\(Self.serialize(requestedBounds))",
                "engine=legacy",
                "verify=\(verify.logValue)",
                "reason=\(reason)",
            ]
        )
        guard let image = CGDisplayCreateImage(displayID) else {
            logDisplayCapture(
                "displayCapture.legacy.failure",
                [
                    "requestedDisplayID=\(displayID)",
                    "reason=\(reason)",
                    "originalError=\(originalError?.localizedDescription ?? "none")",
                ]
            )
            DisplayCaptureTrustCache.shared.record(
                displayID: displayID,
                topology: topology,
                sckAvailability: sckAvailability,
                verificationVerdict: verify == .mismatch ? .mismatch : .unverified,
                chosenEngine: .legacy,
                reason: "legacyUnavailable \(reason)",
                cacheVerdict: verify == .mismatch
            )
            return nil
        }
        logDisplayCapture(
            "displayCapture.legacy.success",
            [
                "requestedDisplayID=\(displayID)",
                "reason=\(reason)",
                "engine=legacy",
                "verify=\(verify.logValue)",
                "outputPixels=\(image.width)x\(image.height)",
            ]
        )
        DisplayCaptureTrustCache.shared.record(
            displayID: displayID,
            topology: topology,
            sckAvailability: sckAvailability,
            verificationVerdict: verify,
            chosenEngine: .legacy,
            reason: reason
        )
        return image
    }

    private func logDisplayCapture(_ event: String, _ details: [String]) {
        diagnosticsWriter(event, diagnosticsEnabledProvider(), details)
    }

#if DEBUG
    func debugLogDisplayCaptureForTesting(_ event: String, details: [String] = []) {
        logDisplayCapture(event, details)
    }
#endif

    private static func displayCandidates(from displays: [SCDisplay]) -> [DisplayCaptureCandidate] {
        displays.map { DisplayCaptureCandidate(displayID: $0.displayID, frame: $0.frame) }
    }

    private static func displayIDSummary(_ candidates: [DisplayCaptureCandidate]) -> String {
        candidates
            .map { "\($0.displayID)@\(serialize($0.frame))" }
            .joined(separator: ";")
    }

    private static func serialize(_ rect: CGRect) -> String {
        "\(Int(rect.origin.x.rounded())),\(Int(rect.origin.y.rounded())),\(Int(rect.size.width.rounded())),\(Int(rect.size.height.rounded()))"
    }

    private static func serialize(_ value: Double) -> String {
        String(format: "%.4f", value)
    }
}

extension ScreenCaptureService: ScreenshotCapturing, CapturableWindowProviding {}

private extension Array where Element == CaptureWindow {
    func includingSystemSurfaces() -> [CaptureWindow] {
        let existingIDs = Set(map(\.windowID))
        let systemSurfaces = CaptureWindowCatalog.currentWindows().filter { window in
            window.captureMode == .visibleFrame && !existingIDs.contains(window.windowID)
        }
        return self + systemSurfaces
    }
}

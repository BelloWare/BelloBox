import AppKit
import XCTest
@testable import BelloBox

@MainActor
final class AnnotationEditingTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "AnnotationEditingTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func editor(width: Int = 600, height: Int = 400, scale: CGFloat = 1) -> ScreenshotPopupViewModel {
        ScreenshotPopupViewModel(document: ScreenshotDocument(baseImage: ScreenshotTestHelpers.image(width: width, height: height), scale: scale, source: .importedClipboard),
                                 settings: AppSettings(defaults: defaults))
    }

    private func press(_ model: ScreenshotPopupViewModel, _ key: String, code: UInt16 = 0, _ modifiers: NSEvent.ModifierFlags = []) throws -> Bool {
        model.handleEditKey(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)))
    }

    func testADrawnBoxIsResizedAndTurnedOverInOneUndoStep() throws {
        let model = editor()
        model.activeTool = .rectangle
        model.addVisibleAnnotation(.rectangle(CGRect(x: 100, y: 100, width: 100, height: 50)))
        let id = try XCTUnwrap(model.selectedAnnotationID, "What was just drawn can be adjusted")
        XCTAssertEqual(model.visibleAnnotationHandles.count, 8)
        let drawn = model.document.annotations
        model.beginMovingSelectedAnnotation()
        for x in stride(from: CGFloat(190), through: 40, by: -10) { model.resizeSelectedAnnotation(.edge(.bottomRight), toVisiblePoint: CGPoint(x: x, y: 180)) }
        model.endMovingSelectedAnnotation()
        XCTAssertEqual(model.document.annotations[0].kind, .rectangle(CGRect(x: 40, y: 100, width: 60, height: 80)))
        XCTAssertEqual(model.document.annotations[0].id, id)
        model.undo()
        XCTAssertEqual(model.document.annotations, drawn, "One drag is one step")
    }

    func testShiftSquaresABoxAndStraightensAnArrow() {
        let box = ScreenshotAnnotation(kind: .rectangle(CGRect(x: 10, y: 10, width: 40, height: 20)))
        XCTAssertEqual(AnnotationResize.resized(box, handle: .edge(.bottomRight), to: CGPoint(x: 90, y: 40), constrained: true).kind, .rectangle(CGRect(x: 10, y: 10, width: 80, height: 80)))
        let arrow = ScreenshotAnnotation(kind: .arrow(start: .zero, end: CGPoint(x: 50, y: 0)))
        guard case let .arrow(_, end) = AnnotationResize.resized(arrow, handle: .end, to: CGPoint(x: 100, y: 8), constrained: true).kind else { return XCTFail() }
        XCTAssertEqual(end.y, 0, accuracy: 0.001)
        XCTAssertEqual(end.x, 100, accuracy: 0.001)
    }

    func testErasedPartsStayWhereTheyWereInAResizedDrawing() {
        var arrow = ScreenshotAnnotation(kind: .arrow(start: .zero, end: CGPoint(x: 100, y: 0)))
        arrow.erasures = [EraserStroke(points: [CGPoint(x: 50, y: 0)], width: 10)]
        let turned = AnnotationResize.resized(arrow, handle: .end, to: CGPoint(x: 0, y: 200), constrained: false)
        XCTAssertEqual(turned.erasures[0].points[0].x, 0, accuracy: 0.001)
        XCTAssertEqual(turned.erasures[0].points[0].y, 100, accuracy: 0.001)
        var box = ScreenshotAnnotation(kind: .rectangle(CGRect(x: 0, y: 0, width: 100, height: 100)))
        box.erasures = [EraserStroke(points: [CGPoint(x: 50, y: 100)], width: 10)]
        XCTAssertEqual(AnnotationResize.resized(box, handle: .edge(.bottomRight), to: CGPoint(x: 200, y: 50), constrained: false).erasures[0].points, [CGPoint(x: 100, y: 50)])
    }

    func testRestylingThePickedDrawingChangesItAndTheNextOne() throws {
        let model = editor()
        let blue = AnnotationStyle.strokePresets[4].color
        model.activeTool = .arrow
        model.addVisibleAnnotation(.arrow(start: CGPoint(x: 10, y: 10), end: CGPoint(x: 200, y: 10)))
        let before = model.document.annotations
        for width in 5...9 { model.restyle("width") { $0.lineWidth = CGFloat(width) } }
        XCTAssertEqual(model.document.annotations[0].style.lineWidth, 9)
        model.undo()
        XCTAssertEqual(model.document.annotations, before, "One slider drag is one step")
        model.restyle("color") { $0.strokeColor = blue }
        XCTAssertEqual(model.document.annotations[0].style.strokeColor, blue)
        model.addVisibleAnnotation(.arrow(start: CGPoint(x: 10, y: 60), end: CGPoint(x: 200, y: 60)))
        XCTAssertEqual(model.document.annotations[1].style.strokeColor, blue)
        XCTAssertEqual(editor().style.strokeColor, blue, "And the next screenshot's")
    }

    func testStepsKeepCountingWithoutGaps() throws {
        let model = editor()
        model.activeTool = .step
        for x in [50, 150, 250] { model.handleCanvasTap(visiblePoint: CGPoint(x: x, y: 50)) }
        XCTAssertEqual(model.document.annotations.count, 3)
        let three = try AnnotationRenderer.render(model.document)
        model.activeTool = .select
        XCTAssertTrue(model.selectAnnotation(atVisiblePoint: CGPoint(x: 55, y: 55), tolerance: 2), "A step is picked anywhere on its circle")
        model.deleteSelectedAnnotation()
        let two = try AnnotationRenderer.render(model.document)
        func circle(_ image: CGImage, _ x: Int) -> [UInt8] { ScreenshotTestHelpers.rgbaPixels(image.cropping(to: CGRect(x: x - 16, y: 34, width: 32, height: 32))!) }
        XCTAssertNotEqual(circle(three, 50), circle(two, 50))
        XCTAssertEqual(circle(three, 50), circle(two, 150), "The second step is now number one")
    }

    func testSizesAreInPointsOnEveryDisplay() throws {
        let retina = editor(width: 1200, height: 800, scale: 2), plain = editor()
        XCTAssertEqual(retina.style.fontSize, 2 * plain.style.fontSize)
        XCTAssertEqual(retina.style.lineWidth, 2 * plain.style.lineWidth)
        retina.activeTool = .pen
        retina.restyle("width") { $0.lineWidth = 12 }
        XCTAssertEqual(editor().style.lineWidth, 6)
        XCTAssertEqual(editor(scale: 2).style.lineWidth, 12)
    }

    func testAnUnreadableMemoryNeverBreaksDrawing() {
        defaults.set(Data(#"{"lineWidth":900,"shape":"star","labelPlate":true}"#.utf8), forKey: AnnotationMemory.key)
        let memory = AnnotationMemory.load(from: defaults)
        XCTAssertEqual(memory.lineWidth, 12)
        XCTAssertEqual(memory.shape, .box)
        XCTAssertTrue(memory.labelPlate)
        defaults.set(Data("junk".utf8), forKey: AnnotationMemory.key)
        XCTAssertEqual(AnnotationMemory.load(from: defaults), AnnotationMemory())
    }

    func testAMaskIsOpaqueWhateverIsRemembered() {
        var memory = AnnotationMemory()
        memory.maskFill = CodableColor(red: 1, green: 0, blue: 0, alpha: 0.1)
        memory.save(to: defaults)
        XCTAssertEqual(editor().maskStyle.maskFill.alpha, 1)
    }

    func testALabelHugsItsWordsAndTakesMoreLines() throws {
        let model = editor()
        model.beginTextAnnotation(atVisiblePoint: CGPoint(x: 20, y: 20))
        model.updateEditingText("Hi")
        model.endTextEditing()
        let short = AnnotationRenderer.paintedRect(for: model.document.annotations[0])
        XCTAssertLessThan(short.width, 40)
        model.editTextAnnotation(id: model.document.annotations[0].id)
        model.updateEditingText("Hi\nthere")
        model.endTextEditing()
        XCTAssertGreaterThan(AnnotationRenderer.paintedRect(for: model.document.annotations[0]).height, short.height * 1.4)
    }

    func testLettersPickToolsOnlyWhileNothingIsTyped() throws {
        let model = editor()
        for tool in AnnotationTool.allCases {
            XCTAssertTrue(try press(model, String(tool.letter)))
            XCTAssertEqual(model.activeTool, tool)
        }
        XCTAssertEqual(Set(AnnotationTool.allCases.map(\.letter)).count, AnnotationTool.allCases.count)
        XCTAssertEqual(Set(AnnotationTool.allCases.map(\.digit)).count, AnnotationTool.allCases.count)
        XCTAssertFalse(try press(model, "a", .command))
        model.beginTextAnnotation(atVisiblePoint: CGPoint(x: 20, y: 20))
        XCTAssertFalse(try press(model, "a"))
    }

    func testDuplicatePutsACopyBesideTheOriginal() throws {
        let model = editor()
        model.activeTool = .rectangle
        model.addVisibleAnnotation(.rectangle(CGRect(x: 10, y: 10, width: 50, height: 50)))
        XCTAssertTrue(try press(model, "d", .command))
        XCTAssertEqual(model.document.annotations[1].kind, .rectangle(CGRect(x: 22, y: 22, width: 50, height: 50)))
        XCTAssertEqual(model.selectedAnnotationID, model.document.annotations[1].id)
    }
}

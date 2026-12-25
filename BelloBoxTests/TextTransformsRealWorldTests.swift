import XCTest
@testable import BelloBox

final class TextTransformsRealWorldTests: XCTestCase {
    func testAcronymsAndListsOfNames() {
        XCTAssertEqual(CaseConverter.convert("parseHTTPResponse", to: .snake), "parse_http_response")
        XCTAssertEqual(CaseConverter.convert("user name\n  Created At\n\nHTMLParser", to: .snake), "user_name\n  created_at\n\nhtml_parser")
        XCTAssertEqual(CaseConverter.convert("Café à la carte: 10 €", to: .slug), "cafe-a-la-carte-10")
        XCTAssertEqual(CaseConverter.convert("hello world\nsecond line", to: .title), "Hello World\nSecond Line")
        XCTAssertEqual(CaseConverter.convert("Meet The API Team at example.com. thanks", to: .sentence), "Meet the API team at example.com. Thanks")
        XCTAssertEqual(CaseConverter.convert("ALL IN CAPITALS", to: .title), "All In Capitals")
    }

    func testEntitiesAreReadOnce() {
        for _ in 0..<20 { XCTAssertEqual(TextDecoder.htmlUnescape("&amp;lt;b&amp;gt;"), "&lt;b&gt;") }
        XCTAssertEqual(TextDecoder.htmlUnescape("&copy; caf&eacute; &#146; &ndash; R&D &bogus;"), "© café ’ – R&D &bogus;")
    }

    func testBase64AsItAppearsInTokensAndPages() {
        XCTAssertEqual(TextDecoder.base64Decode("SGVsbG8gd29ybGQ"), "Hello world")
        XCTAssertEqual(TextDecoder.base64Decode("eyJhIjoiPz8_In0"), "{\"a\":\"???\"}")
        XCTAssertEqual(TextDecoder.autoDecode("data:text/plain;base64,SGVsbG8=")?.output, "Hello")
        XCTAssertNil(TextDecoder.base64Decode("Hello, world!"), "Characters are never skipped to make a text fit")
        XCTAssertEqual(TextDecoder.explanation("iVBORw0KGgoAAAANSUhEUg==", as: .base64), "This Base64 holds 16 bytes of a PNG image, not text.")
        XCTAssertEqual(TextEncoder.encode("a?>~", .base64URL), "YT8-fg")
    }

    func testPercentTextIsReadLeniently() {
        XCTAssertEqual(TextDecoder.urlDecode("100% of caf%C3%A9"), "100% of café")
        XCTAssertEqual(TextDecoder.urlDecode("C++%20rocks"), "C++ rocks")
        XCTAssertEqual(TextDecoder.urlDecode("a+b%26c"), "a b&c")
        XCTAssertEqual(TextDecoder.hexDecode("0x48 0x69"), "Hi")
    }

    func testLinesKeepTheirEnding() {
        XCTAssertEqual(LineTool.apply("b\na\n", .sortAscending), "a\nb\n")
        XCTAssertEqual(LineTool.apply("file10\nfile2", .sortAscending), "file2\nfile10")
        XCTAssertEqual(LineTool.apply("a\nb\na", .tally), "2\ta\n1\tb")
        XCTAssertEqual(LineTool.apply("it's\n\nok\n", .quote), "'it''s', 'ok'")
        XCTAssertEqual(LineTool.apply("a, b;c", .split), "a\nb\nc")
    }

    func testCountsAgreeWithEachOther() {
        XCTAssertEqual(TextStats.words("我喜欢 Swift"), 4)
        XCTAssertEqual(TextStats.lines("a\nb\n"), 2)
        XCTAssertEqual(TextStats.charactersNoSpaces("👨‍👩‍👧 a"), 2)
    }

    /// Layout may only move spaces and line breaks, and doing it twice changes nothing more.
    func testPrettyCodeKeepsEveryCharacter() throws {
        for code in ["const a = 1 // first\nconst b = {x:1,y:[1,2,3],z:{}}\nfor(let i=0;i<3;i++){if(a){f()}else{g(a,b)}}",
                     "a:hover,a:focus{color:red;background:url(http://x.y/a.png)}@media (max-width:600px){.a{margin:0 auto}}",
                     "fetch('https://x.y/a').then(r=>{return r.json();}).catch(e=>{});", "function t(){return `a\n  b`;}",
                     "func main() {\n\tfor i := 0; i < 3; i++ {\n\t\tfmt.Println(i)\n\t}\n}", "const el = <b className=\"a\">{x}</b>; // {"] {
            let pretty = try XCTUnwrap(PrettyPrinter.prettyPrint(code), code).output
            XCTAssertEqual(pretty.filter { !$0.isWhitespace }, code.filter { !$0.isWhitespace })
            XCTAssertEqual(PrettyPrinter.prettyPrint(pretty)?.output, pretty, code)
        }
        let commented = try XCTUnwrap(PrettyPrinter.prettyPrint("a(); // note\nb();")).output
        XCTAssertEqual(commented, "a(); // note\nb();", "Code after a comment never becomes part of it")
        XCTAssertTrue(try XCTUnwrap(PrettyPrinter.prettyPrint("a:hover{color:red}")).output.contains("a:hover {\n  color: red"))
        XCTAssertNil(PrettyPrinter.prettyPrint("def f(a):\n    return {a: 1}"), "Indentation is part of Python")
        XCTAssertEqual(PrettyPrinter.prettyPrint("{\"n\":12345678901234567890}")?.output, "{\n  \"n\": 12345678901234567890\n}")
    }
}

import HelperProtocol
import Testing

@Suite struct WindowsNameTests {
    @Test(arguments: Array("\\/:*?\"<>|"))
    func forbiddenCharacters(_ c: Character) {
        #expect(WindowsName.problem(in: "a\(c)b") == .forbiddenCharacter(c))
    }

    @Test func controlCharactersAreForbidden() {
        #expect(WindowsName.problem(in: "a\u{07}b") == .forbiddenCharacter("\u{07}"))
    }

    @Test(arguments: ["a.", "a ", ".", "..", "plik.txt "])
    func trailingDotOrSpace(_ name: String) {
        #expect(WindowsName.problem(in: name) == .trailingDotOrSpace)
    }

    @Test(arguments: ["con", "CON", "COM1.txt", "lpt9", "Nul.tar.gz", "aux", "PRN.doc"])
    func reserved(_ name: String) {
        #expect(WindowsName.problem(in: name) == .reserved)
    }

    @Test(arguments: ["zażółć.txt", "COM10", ".ukryty", "console.log", "a b.c", "LPT0x", "plik (2).txt"])
    func allowed(_ name: String) {
        #expect(WindowsName.problem(in: name) == nil)
    }

    @Test func emptyAndTooLong() {
        #expect(WindowsName.problem(in: "") == .empty)
        #expect(WindowsName.problem(in: String(repeating: "a", count: 255)) == nil)
        #expect(WindowsName.problem(in: String(repeating: "a", count: 256)) == .tooLong)
    }

    @Test func macJunk() {
        #expect(WindowsName.isMacJunk("._x"))
        #expect(WindowsName.isMacJunk(".DS_Store"))
        #expect(!WindowsName.isMacJunk(".ukryty"))
        #expect(!WindowsName.isMacJunk("x._y"))
    }

    @Test func labels() {
        #expect(WindowsName.isValidLabel("PENDRIVE"))
        #expect(WindowsName.isValidLabel("Moje zdjęcia"))
        #expect(!WindowsName.isValidLabel(""))
        #expect(!WindowsName.isValidLabel("a:b"))
        #expect(WindowsName.isValidLabel(String(repeating: "a", count: 32)))
        #expect(!WindowsName.isValidLabel(String(repeating: "a", count: 33)))
    }

    @Test func pathValidation() {
        #expect(WindowsName.problem(inPath: "/Zdjęcia/a.jpg") == nil)
        #expect(WindowsName.problem(inPath: "/Zdjęcia/a:b.jpg") == .forbiddenCharacter(":"))
        #expect(WindowsName.problem(inPath: "/con/a.jpg") == .reserved)
        #expect(WindowsName.problem(inPath: "bez-ukośnika") == .empty)
        #expect(WindowsName.problem(inPath: "/a//b") == .empty)
        #expect(WindowsName.problem(inPath: "/a/../b") == .trailingDotOrSpace)
    }
}

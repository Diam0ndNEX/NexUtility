import Foundation
import Testing
@testable import NexDev

@Suite struct TextStatsTests {
    @Test func counts() {
        let s = TextStats.compute("Hello world. This is a test!\n\nSecond paragraph here.", detectLanguage: false)
        #expect(s.words == 9)
        #expect(s.sentences == 3)
        #expect(s.paragraphs == 2)
        #expect(s.lines == 3)
        #expect(s.characters == 52)
    }

    @Test func empty() {
        let s = TextStats.compute("")
        #expect(s.words == 0 && s.lines == 0 && s.characters == 0)
    }

    @Test func topWords() {
        let s = TextStats.compute("the cat and the dog and the bird", detectLanguage: false)
        #expect(s.topWords.first?.word == "the")
        #expect(s.topWords.first?.count == 3)
    }
}

@Suite struct CaseTests {
    @Test func identifierStyles() {
        let src = "HTMLParser for user_id-value"
        #expect(CaseStyle.camel.apply(src) == "htmlParserForUserIdValue")
        #expect(CaseStyle.pascal.apply(src) == "HtmlParserForUserIdValue")
        #expect(CaseStyle.snake.apply(src) == "html_parser_for_user_id_value")
        #expect(CaseStyle.kebab.apply(src) == "html-parser-for-user-id-value")
        #expect(CaseStyle.constant.apply("myValue2") == "MY_VALUE2")
    }

    @Test func roundTrip() {
        let words = "some long variable name"
        let camel = CaseStyle.camel.apply(words)
        #expect(CaseStyle.snake.apply(camel) == "some_long_variable_name")
        #expect(CaseStyle.kebab.apply(CaseStyle.snake.apply(camel)) == "some-long-variable-name")
    }

    @Test func titleAndSentence() {
        #expect(CaseStyle.title.apply("hello wORLD, it's me") == "Hello World, It's Me")
        #expect(CaseStyle.sentence.apply("HELLO. how ARE you? fine") == "Hello. How are you? Fine")
    }

    @Test func linesKept() {
        #expect(CaseStyle.snake.apply("fooBar\nbazQux") == "foo_bar\nbaz_qux")
    }
}

@Suite struct TextActionTests {
    @Test func pipeline() throws {
        let text = "banana\nApple\n\napple\ncherry\nbanana"
        let out = try TextAction.run([.removeEmptyLines, .dedupeLines(caseSensitive: false), .sortLines(.alphabetical, descending: false)], on: text)
        #expect(out == "Apple\nbanana\ncherry")
    }

    @Test func naturalSort() throws {
        #expect(try TextAction.sortLines(.natural, descending: false).apply("file10\nfile2\nfile1") == "file1\nfile2\nfile10")
    }

    @Test func filters() throws {
        let t = "error: a\ninfo: b\nERROR: c"
        #expect(try TextAction.keepLines(TextPattern("error")).apply(t) == "error: a\nERROR: c")
        #expect(try TextAction.dropLines(TextPattern("^error", isRegex: true, caseSensitive: true)).apply(t) == "info: b\nERROR: c")
    }

    @Test func numberAndJoin() throws {
        #expect(try TextAction.numberLines(start: 9, separator: ". ").apply("a\nb") == " 9. a\n10. b")
        #expect(try TextAction.joinLines(", ").apply("a\nb\nc") == "a, b, c")
        #expect(try TextAction.splitLines(",").apply("a,b") == "a\nb")
    }

    @Test func replace() throws {
        let (s, n) = try FindReplace.replace(in: "cat Cat cats", pattern: TextPattern("cat", wholeWord: true), with: "dog")
        #expect(s == "dog dog cats" && n == 2)
        let (r, _) = try FindReplace.replace(in: "2024-01-05", pattern: TextPattern("(\\d+)-(\\d+)-(\\d+)", isRegex: true), with: "$3.$2.$1")
        #expect(r == "05.01.2024")
        // Plain mode treats $ literally.
        #expect(try FindReplace.replace(in: "a", pattern: TextPattern("a"), with: "$1").0 == "$1")
    }

    @Test func badRegexThrows() {
        #expect(throws: TextToolError.self) { try TextAction.keepLines(TextPattern("(", isRegex: true)).apply("x") }
    }

    @Test func codable() throws {
        let steps: [TextAction] = [.changeCase(.snake), .replace(TextPattern("a"), with: "b"), .clean(.stripHTML)]
        let data = try JSONEncoder().encode(steps)
        #expect(try JSONDecoder().decode([TextAction].self, from: data) == steps)
    }
}

@Suite struct CleanTests {
    @Test func invisibleAndQuotes() {
        #expect(TextClean.apply(.removeInvisible, to: "a\u{200B}b\u{FEFF}c") == "abc")
        #expect(TextClean.apply(.straightQuotes, to: "“Hi” it’s") == "\"Hi\" it's")
    }

    @Test func emoji() {
        #expect(TextClean.apply(.removeEmoji, to: "Hi 👋🏽 there ❤️ #1") == "Hi  there  #1")
    }

    @Test func whitespace() {
        #expect(TextClean.apply(.collapseSpaces, to: "a    b\t\tc") == "a b c")
        #expect(TextClean.apply(.collapseBlankLines, to: "a\n\n\n\nb") == "a\n\nb")
        #expect(TextClean.apply(.fixLineEndings, to: "a\r\nb\rc") == "a\nb\nc")
    }

    @Test func html() {
        #expect(TextClean.apply(.stripHTML, to: "<p>Fish &amp; chips</p><script>x()</script>") == "Fish & chips\n")
    }

    @Test func markdown() {
        #expect(TextClean.apply(.stripMarkdown, to: "# Title\n**bold** and [link](http://x.y)") == "Title\nbold and link")
    }
}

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

@Suite struct RedactTests {
    @Test func findsAndMasks() {
        let t = "Mail anna@example.com, IBAN AT61 1904 3002 3457 3201, card 4111 1111 1111 1111, fake 1234 5678 9012 3456."
        let m = TextRedactor.find(in: t, kinds: [.email, .iban, .card])
        #expect(m.map(\.kind) == [.email, .iban, .card])
        let out = TextRedactor.redact(t, matches: m, style: .label)
        #expect(out == "Mail [EMAIL], IBAN [IBAN], card [CARD], fake 1234 5678 9012 3456.")
        #expect(TextRedactor.redact(t, matches: [m[2]], style: .keepLast4).contains("**** **** **** 1111"))
    }

    @Test func checksums() {
        #expect(TextRedactor.luhn("4111111111111111"))
        #expect(!TextRedactor.luhn("4111111111111112"))
        #expect(TextRedactor.validIBAN("DE89 3704 0044 0532 0130 00"))
        #expect(!TextRedactor.validIBAN("DE89 3704 0044 0532 0130 01"))
    }
}

@Suite struct LinkCleanerTests {
    @Test func stripsTrackers() {
        #expect(LinkCleaner.clean("https://example.com/a?id=7&utm_source=x&utm_medium=y&fbclid=abc").cleaned == "https://example.com/a?id=7")
        #expect(LinkCleaner.clean("https://www.youtube.com/watch?v=dQw4w9WgXcQ&si=abc&feature=share").cleaned == "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        #expect(LinkCleaner.clean("https://open.spotify.com/track/123?si=xyz").cleaned == "https://open.spotify.com/track/123")
        #expect(LinkCleaner.clean("https://www.amazon.de/dp/B0ABC/ref=sr_1_1?tag=aff-21&keywords=x").cleaned == "https://www.amazon.de/dp/B0ABC")
        #expect(LinkCleaner.clean("https://x.com/user/status/1?s=20&t=abc").cleaned == "https://x.com/user/status/1")
        #expect(!LinkCleaner.clean("https://example.com/?q=search").changed)
    }

    @Test func unwrapsRedirectsAndAMP() {
        #expect(LinkCleaner.clean("https://www.google.com/url?q=https://example.com/page?utm_source=g&sa=D").cleaned == "https://example.com/page")
        #expect(LinkCleaner.clean("https://l.facebook.com/l.php?u=https%3A%2F%2Fexample.org%2F&h=AT0").cleaned == "https://example.org/")
        #expect(LinkCleaner.clean("https://www.google.com/amp/s/www.example.com/news/story").cleaned == "https://www.example.com/news/story")
        #expect(LinkCleaner.clean("https://www.example.com/news/story/amp").cleaned == "https://www.example.com/news/story")
    }

    @Test func cleansLinksInText() {
        let (out, results) = LinkCleaner.cleanAll(in: "See https://a.com/x?utm_campaign=1 and https://b.com/y")
        #expect(out == "See https://a.com/x and https://b.com/y")
        #expect(results.count == 2)
    }
}

@Suite struct SequenceTests {
    @Test func sequence() throws {
        var o = SequenceOptions(); o.start = 8; o.step = 2; o.count = 3; o.padding = 3; o.prefix = "N"
        #expect(try NumberSequence.generate(o) == ["N008", "N010", "N012"])
        o = SequenceOptions(); o.start = 0.5; o.step = 0.25; o.count = 3; o.decimals = 2
        #expect(try NumberSequence.generate(o) == ["0.50", "0.75", "1.00"])
        o = SequenceOptions(); o.start = -2; o.count = 2; o.padding = 2
        #expect(try NumberSequence.generate(o) == ["-02", "-01"])
    }

    @Test func randomNoRepeats() throws {
        var o = SequenceOptions(); o.random = true; o.randomMin = 1; o.randomMax = 45; o.count = 45
        let v = try NumberSequence.generate(o)
        #expect(Set(v).count == 45)
        o.count = 46
        #expect(throws: CodecError.self) { try NumberSequence.generate(o) }
    }

    @Test func subtitles() {
        let segs = SubtitleWriter.group(words: [("Hello", 0, 0.5), ("world", 0.6, 1.0), ("again", 3.0, 3.4)])
        #expect(segs.count == 2)
        #expect(SubtitleWriter.render(segs, as: .srt) == "1\n00:00:00,000 --> 00:00:01,000\nHello world\n\n2\n00:00:03,000 --> 00:00:03,400\nagain\n")
        #expect(SubtitleWriter.render(segs, as: .vtt).hasPrefix("WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nHello world\n"))
    }
}

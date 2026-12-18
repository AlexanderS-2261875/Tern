import Foundation
import Testing
@testable import TernCore

@Suite struct MarkdownTests {
    private func html(_ text: String) -> String { Markdown.html(text).trimmingCharacters(in: .newlines) }

    @Test func headingsAndParagraphs() {
        #expect(html("# Tern & co") == "<h1 id=\"tern--co\">Tern &amp; co</h1>")
        #expect(html("### Three ###") == "<h3 id=\"three\">Three</h3>")
        #expect(html("#hashtag") == "<p>#hashtag</p>")
        #expect(html("Title\n=====\n\nSub\n---") == "<h1 id=\"title\">Title</h1>\n<h2 id=\"sub\">Sub</h2>")
        #expect(html("one\ntwo\n\nthree") == "<p>one\ntwo</p>\n<p>three</p>")
        #expect(html("line  \nbreak") == "<p>line<br>\nbreak</p>")
        #expect(html("a\n\n---\n\nb") == "<p>a</p>\n<hr>\n<p>b</p>")
        #expect(html("---\ntitle: x\n---\ntext") == "<p>text</p>")
    }

    @Test func emphasisAndCode() {
        #expect(html("*a* and **b** and ***c***") == "<p><em>a</em> and <strong>b</strong> and <strong><em>c</em></strong></p>")
        #expect(html("_a_ __b__ snake_case_name 2 * 3 * 4") == "<p><em>a</em> <strong>b</strong> snake_case_name 2 * 3 * 4</p>")
        #expect(html("*a **b** c*") == "<p><em>a <strong>b</strong> c</em></p>")
        #expect(html("~~gone~~ \\*kept\\*") == "<p><del>gone</del> *kept*</p>")
        #expect(html("`a < b` and ``x ` y`` and `*no*`") == "<p><code>a &lt; b</code> and <code>x ` y</code> and <code>*no*</code></p>")
        #expect(html("5 < 6 & 7 > 2") == "<p>5 &lt; 6 &amp; 7 &gt; 2</p>")
    }

    @Test func linksAndImages() {
        #expect(html("[ty](https://docs.astral.sh/ty/ \"Docs\")") == "<p><a href=\"https://docs.astral.sh/ty/\" title=\"Docs\">ty</a></p>")
        #expect(html("[**bold**](a(b).md)") == "<p><a href=\"a(b).md\"><strong>bold</strong></a></p>")
        #expect(html("![Bird](bird.png)") == "<p><img src=\"bird.png\" alt=\"Bird\"></p>")
        #expect(html("[x](javascript:alert(1))") == "<p><a href=\"#\">x</a></p>")
        #expect(html("See [the guide][g] and [g].\n\n[g]: https://example.org 'Guide'")
                == "<p>See <a href=\"https://example.org\" title=\"Guide\">the guide</a> and <a href=\"https://example.org\" title=\"Guide\">g</a>.</p>")
        #expect(html("<https://example.org> or https://example.org/a.") == "<p><a href=\"https://example.org\">https://example.org</a> or <a href=\"https://example.org/a\">https://example.org/a</a>.</p>")
        #expect(html("not [a link] here") == "<p>not [a link] here</p>")
    }

    @Test func lists() {
        #expect(html("- one\n- two\n  more\n- three") == "<ul>\n<li>one</li>\n<li>two\nmore</li>\n<li>three</li>\n</ul>")
        #expect(html("3. c\n4. d") == "<ol start=\"3\">\n<li>c</li>\n<li>d</li>\n</ol>")
        #expect(html("- a\n  - b\n  - c\n- d") == "<ul>\n<li>a\n<ul>\n<li>b</li>\n<li>c</li>\n</ul></li>\n<li>d</li>\n</ul>")
        #expect(html("- a\n\n- b") == "<ul>\n<li><p>a</p></li>\n<li><p>b</p></li>\n</ul>")
        #expect(html("- [ ] todo\n- [x] done") == "<ul>\n<li class=\"task\"><input type=\"checkbox\" disabled> todo</li>\n<li class=\"task\"><input type=\"checkbox\" disabled checked> done</li>\n</ul>")
        #expect(html("1. Run\n\n   ```bash\n   ./build.sh\n   ```\n2. Done").contains("<pre><code class=\"language-bash\">"))
        #expect(html("text\n- item") == "<p>text</p>\n<ul>\n<li>item</li>\n</ul>")
        #expect(html("In\n2012. it rained") == "<p>In\n2012. it rained</p>")
        #expect(html("- a\n\ntext") == "<ul>\n<li>a</li>\n</ul>\n<p>text</p>")
    }

    @Test func codeBlocks() {
        #expect(html("```\n<b> & *x*\n```") == "<pre><code>&lt;b&gt; &amp; *x*</code></pre>")
        #expect(html("~~~text\n```\n~~~") == "<pre><code class=\"language-text\">```</code></pre>")
        #expect(html("    indented\n      more\n\nafter") == "<pre><code>indented\n  more</code></pre>\n<p>after</p>")
        #expect(html("```python\nx = 1  # one\n```") == "<pre><code class=\"language-python\">x = <span class=\"t-number\">1</span>  <span class=\"t-comment\"># one</span></code></pre>")
        #expect(html("```\nnever closed") == "<pre><code>never closed</code></pre>")
    }

    @Test func quotesTablesAndHTML() {
        #expect(html("> quoted\n> **text**\n\nafter") == "<blockquote>\n<p>quoted\n<strong>text</strong></p>\n</blockquote>\n<p>after</p>")
        #expect(html("| Action | Keys |\n| --- | :-: |\n| Run | `⌘R` |\n| a \\| b |")
                == "<table>\n<thead><tr><th>Action</th><th style=\"text-align:center\">Keys</th></tr></thead>\n<tbody>\n"
                + "<tr><td>Run</td><td style=\"text-align:center\"><code>⌘R</code></td></tr>\n<tr><td>a | b</td><td style=\"text-align:center\"></td></tr>\n</tbody>\n</table>")
        #expect(html("a | b") == "<p>a | b</p>")
        #expect(html("<p align=\"center\"><img src=\"icon.png\"></p>\n\n# T") == "<p align=\"center\"><img src=\"icon.png\"></p>\n<h1 id=\"t\">T</h1>")
        #expect(html("press <kbd>R</kbd> if a<b") == "<p>press <kbd>R</kbd> if a&lt;b</p>")
    }
}

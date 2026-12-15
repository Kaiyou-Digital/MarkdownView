@testable import Litext
@testable import MarkdownView
import Testing

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

/// Kaiyou fork patches on top of upstream: heading scale by level, and inline images
/// drawn from `MarkdownContent.loadedImages`. These must survive every upstream merge.
@MainActor
struct ForkPatchTests {
    private static func makeImage(width: CGFloat, height: CGFloat) -> PlatformImage {
        #if canImport(UIKit)
            UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { _ in }
        #else
            NSImage(size: CGSize(width: width, height: height))
        #endif
    }

    private static func show(_ markdown: String, images: [String: PlatformImage] = [:], contentWidth: CGFloat = 0) -> NSAttributedString {
        let content = RenderProbe.content(markdown)
        content.loadedImages = images
        content.contentWidth = contentWidth
        let view = MarkdownTextView()
        view.setContentImmediately(content)
        view.frame = CGRect(x: 0, y: 0, width: 480, height: view.boundingSize(for: 480).height)
        RenderProbe.layout(view)
        return view.textLabelView.attributedText
    }

    private static func imageAttachment(in text: NSAttributedString) -> TextLabel.Attachment? {
        text.attributeRuns(for: .litextAttachment, as: TextLabel.Attachment.self).first?.value
    }

    // MARK: Headings

    @Test(arguments: [(1, 2.0), (2, 1.5), (3, 1.25), (4, 1.0), (5, 0.875), (6, 0.85)] as [(Int, CGFloat)])
    func `Heading font is the body size times the level's scale`(level: Int, scale: CGFloat) throws {
        let text = RenderProbe.show(String(repeating: "#", count: level) + " Title", in: MarkdownTextView())
        let font = try #require(RenderProbe.font(at: "Title", in: text))
        #expect(abs(font.pointSize - MarkdownTheme.default.fonts.body.pointSize * scale) < 0.001)
    }

    @Test
    func `Only h1 and h2 get extra space before`() throws {
        let before = MarkdownTheme.default.spacings.headingBefore
        func spacing(_ level: Int) throws -> CGFloat {
            let text = RenderProbe.show("para\n\n" + String(repeating: "#", count: level) + " Title", in: MarkdownTextView())
            return try #require(RenderProbe.paragraphStyle(at: "Title", in: text)).paragraphSpacingBefore
        }
        #expect(try spacing(1) == before * 1.5)
        #expect(try spacing(2) == before * 1.5)
        #expect(try spacing(3) == before)
    }

    @Test
    func `Inline code in a heading keeps its monospace font`() throws {
        let text = RenderProbe.show("## Call `foo()`", in: MarkdownTextView())
        let code = try #require(RenderProbe.font(at: "foo", in: text))
        let title = try #require(RenderProbe.font(at: "Call", in: text))
        #expect(code.pointSize != title.pointSize || code.fontName != title.fontName)
    }

    // MARK: Images

    @Test
    func `A loaded image becomes an attachment of its own size`() throws {
        let text = Self.show("![alt text](pic.png)", images: ["pic.png": Self.makeImage(width: 100, height: 50)], contentWidth: 400)
        let attachment = try #require(Self.imageAttachment(in: text))
        #expect(attachment.size == CGSize(width: 100, height: 50))
        #expect(attachment.attributedStringRepresentation().string == "alt text")
    }

    @Test
    func `An image wider than the content width is scaled down`() throws {
        let text = Self.show("![](pic.png)", images: ["pic.png": Self.makeImage(width: 200, height: 100)], contentWidth: 100)
        #expect(try #require(Self.imageAttachment(in: text)).size == CGSize(width: 100, height: 50))
    }

    @Test
    func `An image with no loaded data falls back to a highlighted link`() throws {
        let text = Self.show("![alt text](missing.png)")
        #expect(Self.imageAttachment(in: text) == nil)
        #expect(RenderProbe.attribute(.link, at: "alt text", in: text) as String? == "missing.png")
        #expect(RenderProbe.color(at: "alt text", in: text) == MarkdownTheme.default.colors.highlight)
    }

    @Test
    func `Same image at two sizes does not compare equal`() throws {
        // Upstream compares attachments by value (FlowDown #452); size must be part of that value
        // or a width change would not rebuild the image.
        let image = Self.makeImage(width: 200, height: 100)
        let wide = try #require(Self.imageAttachment(in: Self.show("![a](p.png)", images: ["p.png": image], contentWidth: 200)))
        let narrow = try #require(Self.imageAttachment(in: Self.show("![a](p.png)", images: ["p.png": image], contentWidth: 100)))
        #expect(wide.size != narrow.size)
        #expect(!wide.isEqual(narrow))
    }

    @Test
    func `A non-ASCII image path still gets its attributes fixed`() throws {
        let text = Self.show("![漢字](画像.png)", images: ["画像.png": Self.makeImage(width: 20, height: 20)], contentWidth: 400)
        try RenderProbe.expectFixedAttributes(text)
    }
}

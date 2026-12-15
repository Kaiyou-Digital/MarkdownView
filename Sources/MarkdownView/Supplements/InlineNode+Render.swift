import LRUCache
import MarkdownParser

extension [MarkdownInlineNode] {
    @MainActor
    func render(theme: MarkdownTheme, context: MarkdownContent, decoration: TextBuilder.InlineTextDecoration? = nil) -> NSMutableAttributedString {
        var needsFixAttributes = false
        return render(theme: theme, context: context, decoration: decoration, needsFixAttributes: &needsFixAttributes)
    }

    @MainActor
    func render(theme: MarkdownTheme, context: MarkdownContent, decoration: TextBuilder.InlineTextDecoration? = nil, needsFixAttributes: inout Bool) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        for node in self { result.append(node.render(theme: theme, context: context, decoration: decoration, needsFixAttributes: &needsFixAttributes)) }
        return result
    }
}

extension MarkdownInlineNode {
    @MainActor
    func render(theme: MarkdownTheme, context: MarkdownContent, decoration: TextBuilder.InlineTextDecoration? = nil) -> NSAttributedString {
        var needsFixAttributes = false
        return render(theme: theme, context: context, decoration: decoration, needsFixAttributes: &needsFixAttributes)
    }

    @MainActor
    func render(theme: MarkdownTheme, context: MarkdownContent, decoration: TextBuilder.InlineTextDecoration? = nil, needsFixAttributes: inout Bool) -> NSAttributedString {
        assert(Thread.isMainThread)

        func renderChildren(_ children: [MarkdownInlineNode], adding attributes: [NSAttributedString.Key: Any] = [:]) -> NSMutableAttributedString {
            let ans = children.render(theme: theme, context: context, decoration: decoration, needsFixAttributes: &needsFixAttributes)
            if !attributes.isEmpty { ans.addAttributes(attributes, range: NSRange(location: 0, length: ans.length)) }
            return ans
        }

        switch self {
        case let .text(string):
            // Decorate after cache lookup so view-owned attachments never enter the shared cache.
            let rendered = context.cachedBodyText(string, theme: theme)
            guard let decoration else { return rendered }
            let decorated = decoration(rendered)
            if decorated !== rendered { needsFixAttributes = true }
            return decorated
        case .softBreak: return context.cachedBodyText(" ", theme: theme)
        case .lineBreak: return context.cachedBodyText("\n", theme: theme)
        case let .html(string) where InlineCode.isLineBreak(string): return RenderCaches.newline(font: theme.fonts.body)
        case let .code(string), let .html(string): return InlineCode.attributedString(string, theme: theme)
        case let .emphasis(children):
            return renderChildren(children, adding: [.underlineStyle: NSUnderlineStyle.thick.rawValue, .underlineColor: theme.colors.emphasis])
        case let .strong(children):
            let ans = renderChildren(children)
            let bodyFont = theme.fonts.body, boldBodyFont = theme.fonts.bold
            ans.enumerateAttribute(.font, in: NSRange(location: 0, length: ans.length)) { value, range, _ in
                let font = (value as? PlatformFont).flatMap { $0 == bodyFont ? nil : RenderCaches.boldFont(for: $0) } ?? boldBodyFont
                ans.addAttribute(.font, value: font, range: range)
            }
            return ans
        case let .strikethrough(children):
            return renderChildren(children, adding: [.strikethroughStyle: NSUnderlineStyle.thick.rawValue])
        case let .link(destination, children):
            return renderChildren(children, adding: [.link: destination, .foregroundColor: theme.colors.highlight])
        case let .image(source, children):
            // Kaiyou fork: draw images the host already loaded (`MarkdownContent.loadedImages`).
            // An attachment or alt text in any script: let the fix pass run, as for math.
            needsFixAttributes = true
            let altText = children.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
            guard let image = context.loadedImages[source] else {
                return NSAttributedString(string: altText.isEmpty ? source : altText, attributes: [.link: source, .font: theme.fonts.body, .foregroundColor: theme.colors.highlight])
            }
            return Self.renderImage(image, source: source, altText: altText, maxWidth: context.contentWidth > 0 ? context.contentWidth : 600)
        case let .math(content, replacementIdentifier):
            needsFixAttributes = true
            return Self.renderMath(content: content, identifier: replacementIdentifier, theme: theme, context: context)
        }
    }

    @MainActor
    private static func renderImage(_ image: PlatformImage, source: String, altText: String, maxWidth: CGFloat) -> NSAttributedString {
        var size = image.size
        if size.width > maxWidth { size = CGSize(width: maxWidth, height: size.height * maxWidth / size.width) }
        let drawSize = size
        // Same descent the attachment reports, so the drawing sits exactly in the line Litext reserved.
        let descent = drawSize.height * 0.1
        let contextKey = NSAttributedString.Key.contextIdentifier.rawValue as CFString
        let drawing = TextLabel.LineDrawingAction { cgContext, line, lineOrigin in
            var runOffsetX: CGFloat = 0
            for run in line.glyphRuns() {
                if (run.attributeValue(for: contextKey) as? String) == source { break }
                runOffsetX += CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil)
            }
            let rect = CGRect(x: lineOrigin.x + runOffsetX, y: lineOrigin.y - descent, width: drawSize.width, height: drawSize.height)
            cgContext.saveGState()
            defer { cgContext.restoreGState() }
            #if canImport(UIKit)
                cgContext.translateBy(x: 0, y: rect.origin.y + rect.size.height)
                cgContext.scaleBy(x: 1, y: -1)
                cgContext.translateBy(x: 0, y: -rect.origin.y)
                image.draw(in: rect)
            #elseif canImport(AppKit)
                if let cgImage = image.cgImageRepresentation { cgContext.draw(cgImage, in: rect) }
            #endif
        }
        // size and descent go through `hold` because upstream compares attachments by value (FlowDown #452).
        let attachment = TextLabel.Attachment.hold(attrString: NSAttributedString(string: altText.isEmpty ? source : altText), size: drawSize, descent: descent)
        return NSAttributedString(string: TextLabel.Attachment.replacementText, attributes: [
            .litextAttachment: attachment,
            .litextLineDrawingAction: drawing,
            kCTRunDelegateAttributeName as NSAttributedString.Key: attachment.runDelegate,
            .contextIdentifier: source,
        ])
    }

    @MainActor
    private static func renderMath(content: String, identifier: String, theme: MarkdownTheme, context: MarkdownContent) -> NSAttributedString {
        let latex = context.rendered[identifier]?.text ?? content
        guard let image = context.rendered[identifier]?.image else { return InlineCode.attributedString(latex, theme: theme) }
        let textColor = theme.colors.body
        let key = InlineMathCache.Key(image: ObjectIdentifier(image), identifier: identifier, latex: latex, color: textColor)
        return InlineMathCache.storage.getOrSet(key) {
            let imageSize = image.size, contextKey = NSAttributedString.Key.contextIdentifier.rawValue as CFString
            let drawing = TextLabel.LineDrawingAction { cgContext, line, lineOrigin in
                var runOffsetX: CGFloat = 0
                for run in line.glyphRuns() {
                    if (run.attributeValue(for: contextKey) as? String) == identifier { break }
                    runOffsetX += CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil)
                }
                var ascent: CGFloat = 0, descent: CGFloat = 0
                CTLineGetTypographicBounds(line, &ascent, &descent, nil)
                let drawSize = imageSize.height > ascent
                    ? CGSize(width: imageSize.width * (ascent / imageSize.height), height: ascent)
                    : imageSize
                let rect = CGRect(x: lineOrigin.x + runOffsetX, y: lineOrigin.y, width: drawSize.width, height: drawSize.height)
                cgContext.saveGState()
                defer { cgContext.restoreGState() }
                #if canImport(UIKit)
                    cgContext.translateBy(x: 0, y: rect.origin.y + rect.size.height)
                    cgContext.scaleBy(x: 1, y: -1)
                    cgContext.translateBy(x: 0, y: -rect.origin.y)
                    image.draw(in: rect)
                #elseif canImport(AppKit)
                    assert(image.isTemplate)
                    if let cgImage = image.cgImageRepresentation {
                        cgContext.clip(to: rect, mask: cgImage)
                        cgContext.setFillColor(textColor.cgColor)
                        cgContext.fill(rect)
                    } else { assertionFailure() }
                #endif
            }
            let attachment = TextLabel.Attachment.hold(attrString: .init(string: latex), size: imageSize, descent: 0)
            return NSAttributedString(string: TextLabel.Attachment.replacementText, attributes: [
                .litextAttachment: attachment,
                .litextLineDrawingAction: drawing,
                .coreTextRunDelegate: attachment.runDelegate,
                .contextIdentifier: identifier,
                .mathLatexContent: latex,
            ])
        }
    }
}

@MainActor
private enum InlineMathCache {
    struct Key: Hashable, @unchecked Sendable { let image: ObjectIdentifier; let identifier: String; let latex: String; let color: PlatformColor }
    static let storage = LRUCache<Key, NSAttributedString>(countLimit: 512)
}

import UIKit

enum SmallDisplay {
    static let width = 240
    static let height = 320
    static let defaultReservedTop = 34
    static let clearance = 34...64
    static let captionHeight: CGFloat = 46
    static let captionFontSize: CGFloat = 16
    static let captionHorizontalPadding: CGFloat = 8
    static let nextCaptionColor = UIColor(white: 0.84, alpha: 1)

    static func captionRows(_ caption: String) -> [String] {
        caption.split(whereSeparator: \.isNewline).prefix(2).map(String.init)
    }

    static func compose(_ image: UIImage, reservedTop: Int, fill: Bool, zoom: CGFloat = 1,
                        offset: CGSize = .zero, width: CGFloat = CGFloat(SmallDisplay.width),
                        caption: String? = nil) -> UIImage {
        let scale = width / CGFloat(Self.width)
        let top = CGFloat(reservedTop) * scale
        let height = CGFloat(Self.height) * scale
        let content = CGRect(x: 0, y: top, width: width, height: height - top)
        let rect = imageRect(size: image.size, in: content, fill: fill, zoom: zoom, offset: offset)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.cgContext.saveGState()
            ctx.cgContext.clip(to: content)
            ctx.cgContext.interpolationQuality = .high
            image.draw(in: rect)
            ctx.cgContext.restoreGState()
            if let caption {
                let visible = content.intersection(rect)
                let bandHeight = min(visible.height, captionHeight * scale)
                let inset = captionHorizontalPadding * scale
                guard visible.width > 2 * inset, bandHeight > 6 * scale else { return }
                let band = CGRect(x: visible.minX, y: visible.maxY - bandHeight, width: visible.width, height: bandHeight)
                UIColor.black.withAlphaComponent(0.82).setFill()
                ctx.fill(band)
                drawCaption(caption, in: band.insetBy(dx: inset, dy: 0), scale: scale)
            }
        }
    }

    private static func drawCaption(_ caption: String, in band: CGRect, scale: CGFloat) {
        let rows = captionRows(caption)
        guard let current = rows.first else { return }
        if rows.count == 1 {
            drawCaptionRow(current, in: band, scale: scale, color: .white, wrap: true)
        } else {
            let (top, bottom) = band.divided(atDistance: band.height / 2, from: .minYEdge)
            drawCaptionRow(current, in: top, scale: scale, color: .white, wrap: false)
            drawCaptionRow(rows[1], in: bottom, scale: scale, color: nextCaptionColor, wrap: false)
        }
    }

    private static func drawCaptionRow(_ caption: String, in band: CGRect, scale: CGFloat, color: UIColor, wrap: Bool) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let line = NSAttributedString(string: caption, attributes: [
            .font: UIFont.systemFont(ofSize: captionFontSize * scale, weight: .semibold),
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ])
        let available = wrap ? band.insetBy(dx: 0, dy: 3 * scale) : band
        let options: NSStringDrawingOptions = wrap ? [.usesLineFragmentOrigin, .truncatesLastVisibleLine] : []
        let measured = line.boundingRect(with: available.size, options: options, context: nil)
        let height = min(available.height, ceil(measured.height))
        let rect = CGRect(x: available.minX, y: available.midY - height / 2, width: available.width, height: height)
        line.draw(with: rect, options: options, context: nil)
    }

    private static func imageRect(size: CGSize, in content: CGRect, fill: Bool, zoom: CGFloat,
                                  offset: CGSize) -> CGRect {
        let ratios = (content.width / size.width, content.height / size.height)
        let scale = (fill ? max(ratios.0, ratios.1) : min(ratios.0, ratios.1)) * zoom
        let width = size.width * scale
        let height = size.height * scale
        func clamp(_ v: CGFloat, travel: CGFloat) -> CGFloat { min(travel, max(-travel, v)) }
        let dx = clamp(offset.width * content.width, travel: max(0, (width - content.width) / 2))
        let dy = clamp(offset.height * content.height, travel: max(0, (height - content.height) / 2))
        return CGRect(x: content.midX - width / 2 + dx, y: content.midY - height / 2 + dy, width: width, height: height)
    }
}

import CoreGraphics
import CoreText
import Foundation
import PDFKit

private struct PDFNotWritten: Error {}

/// PDFs made on the spot, in a folder the caller owns and removes.
enum TestPDFs {
    static func colour(_ pixel: Pixel) -> CGColor {
        CGColor(srgbRed: CGFloat(pixel.red) / 255, green: CGFloat(pixel.green) / 255, blue: CGFloat(pixel.blue) / 255, alpha: 1)
    }

    static func write(_ url: URL, pages: Int = 1, media: CGRect, crop: CGRect? = nil, info: [CFString: Any] = [:],
                      draw: (_ page: Int, CGContext) -> Void = { _, _ in }) throws {
        var mediaBox = media
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, info as CFDictionary) else { throw PDFNotWritten() }
        var pageInfo: [CFString: Any] = [:]
        if var cropBox = crop { pageInfo[kCGPDFContextCropBox] = Data(bytes: &cropBox, count: MemoryLayout<CGRect>.size) }
        for page in 1...pages {
            context.beginPDFPage(pageInfo as CFDictionary)
            draw(page, context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    /// What Core Graphics cannot write (page rotation, annotations) is added with PDFKit.
    static func edit(_ url: URL, _ change: (PDFDocument) -> Void) throws {
        guard let document = PDFDocument(url: url) else { throw PDFNotWritten() }
        change(document)
        guard document.write(to: url) else { throw PDFNotWritten() }
    }

    /// Objects numbered from 1, the first being the catalog: for files no writer would produce.
    static func writeRaw(_ url: URL, objects: [String]) throws {
        var text = "%PDF-1.4\n"
        var table = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for (index, object) in objects.enumerated() {
            table += String(format: "%010d 00000 n \n", text.utf8.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let start = text.utf8.count
        text += table + "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
        try Data(text.utf8).write(to: url)
    }

    /// Red top left, green top right, blue bottom left, white bottom right of `rect`.
    static func drawQuarters(in rect: CGRect, on context: CGContext) {
        let width = rect.width / 2, height = rect.height / 2
        for (pixel, x, y) in [(Pixel.blue, 0.0, 0.0), (.white, width, 0), (.red, 0, height), (.green, width, height)] {
            context.setFillColor(colour(pixel))
            context.fill(CGRect(x: rect.minX + x, y: rect.minY + y, width: width, height: height))
        }
    }

    static func drawText(_ text: String, at point: CGPoint, on context: CGContext) {
        let font = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
        let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        context.setFillColor(colour(.black))
        context.textPosition = point
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), context)
    }
}

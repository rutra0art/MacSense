import Foundation
import CoreGraphics
import CoreImage
import CoreText
import ImageIO
import UniformTypeIdentifiers

enum Mark8: String, CaseIterable {
    case arrow = "Стрелка", text = "Текст", blur = "Размыть", cover = "Закрыть", crop = "Обрезать"

    var hint: String {
        switch self {
        case .arrow: "Проведите от начала стрелки к её острию."
        case .text: "Введите надпись и нажмите на снимок в нужном месте."
        case .blur:
            "Выделите прямоугольник. В PNG размытие станет частью изображения. Для секретов используйте «Закрыть»."
        case .cover: "Выделите область, чтобы заменить её пиксели сплошным чёрным цветом."
        case .crop: "Выделите часть снимка, которую нужно оставить."
        }
    }
}

enum Ink8: String, CaseIterable {
    case red = "Красный", blue = "Синий", white = "Белый", black = "Чёрный"

    var color: CGColor {
        switch self {
        case .red: CGColor(srgbRed: 0.96, green: 0.15, blue: 0.21, alpha: 1)
        case .blue: CGColor(srgbRed: 0.1, green: 0.36, blue: 0.97, alpha: 1)
        case .white: CGColor(gray: 1, alpha: 1)
        case .black: CGColor(gray: 0, alpha: 1)
        }
    }
}

// Points are in image pixels measured from the top left, including on Retina displays.
struct Edit8: Sendable {
    let tool: Mark8
    let start: CGPoint
    let end: CGPoint
    var ink: Ink8 = .red
    var label = ""
    var size: CGFloat = 40

    func apply(_ image: CGImage) throws -> CGImage {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let selection = CGRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: abs(end.x - start.x), height: abs(end.y - start.y)
        ).integral.intersection(bounds)
        if tool != .text, tool != .arrow, selection.width < 2 || selection.height < 2 {
            throw LabFailure("Выделите область побольше.")
        }
        let crop = tool == .crop
        let width = crop ? Int(selection.width) : image.width
        let height = crop ? Int(selection.height) : image.height
        guard let ctx = Image8.context(width, height) else { throw LabFailure("Не хватает памяти для снимка.") }
        if crop {
            // Draw only the selected pixels into a new allocation. A cropped CGImage can retain the original bitmap.
            ctx.draw(image, in: bounds.offsetBy(dx: -selection.minX, dy: selection.maxY - bounds.height))
        } else {
            ctx.draw(image, in: bounds)
        }
        let rect = CGRect(
            x: selection.minX, y: bounds.height - selection.maxY, width: selection.width, height: selection.height)
        let a = CGPoint(x: start.x, y: bounds.height - start.y)
        let b = CGPoint(x: end.x, y: bounds.height - end.y)
        ctx.setFillColor(ink.color)
        switch tool {
        case .crop: break
        case .cover:
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(rect)
        case .blur:
            guard let area = image.cropping(to: selection) else { throw LabFailure("Не удалось выделить область.") }
            let source = CIImage(cgImage: area)
            let effect = source.clampedToExtent().applyingGaussianBlur(sigma: max(8, size / 2))
            guard let result = CIContext().createCGImage(effect, from: source.extent) else {
                throw LabFailure("Не удалось размыть область.")
            }
            ctx.setBlendMode(.copy)
            ctx.draw(result, in: rect)
        case .arrow:
            let distance = hypot(b.x - a.x, b.y - a.y)
            guard distance >= 5 else { throw LabFailure("Проведите стрелку по снимку.") }
            let head = min(size, distance * 0.55)
            ctx.translateBy(x: b.x, y: b.y)
            ctx.rotate(by: atan2(b.y - a.y, b.x - a.x))
            ctx.setStrokeColor(ink.color)
            ctx.setLineWidth(max(1, head * 0.21))
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: -distance, y: 0))
            ctx.addLine(to: CGPoint(x: -head * 0.68, y: 0))
            ctx.strokePath()
            ctx.move(to: .zero)
            ctx.addLine(to: CGPoint(x: -head, y: head * 0.44))
            ctx.addLine(to: CGPoint(x: -head * 0.72, y: 0))
            ctx.addLine(to: CGPoint(x: -head, y: -head * 0.44))
            ctx.closePath()
            ctx.fillPath()
        case .text:
            let text = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw LabFailure("Введите текст надписи.") }
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(
                    "Helvetica-Bold" as CFString, size, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink.color,
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            var up: CGFloat = 0, down: CGFloat = 0
            let length = CTLineGetTypographicBounds(line, &up, &down, nil)
            guard length <= bounds.width, up + down <= bounds.height else {
                throw LabFailure("Надпись не помещается. Сократите текст или уменьшите размер.")
            }
            ctx.textPosition = CGPoint(x: min(a.x, bounds.width - length), y: max(down, a.y - up))
            CTLineDraw(line, ctx)
        }
        guard let output = ctx.makeImage() else { throw LabFailure("Не удалось создать снимок.") }
        return output
    }
}

enum Image8 {
    static func context(_ width: Int, _ height: Int) -> CGContext? {
        guard let rgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    static func load(_ data: Data, thumbnail: Int? = nil) throws -> CGImage {
        guard data.count <= 100_000_000, let src = CGImageSourceCreateWithData(data as CFData, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
            w > 0, h > 0, w <= 20_000, h <= 20_000, w * h <= 25_000_000
        else { throw LabFailure("Выберите изображение до 25 Мп и 100 МБ.") }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnail ?? max(w, h),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            throw LabFailure("Формат изображения не поддерживается.")
        }
        return image
    }

    static func png(_ image: CGImage) throws -> Data {
        let buffer = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil) else {
            throw LabFailure("Не удалось создать PNG.")
        }
        CGImageDestinationAddImage(dst, image, nil)
        guard CGImageDestinationFinalize(dst) else { throw LabFailure("Не удалось сохранить PNG.") }
        return buffer as Data
    }

    @concurrent static func open(_ source: ImageSource8) async throws -> CGImage {
        switch source {
        case .file(let url):
            guard let file = FileStamp(url), file.size <= 100_000_000 else {
                throw LabFailure("Выберите обычный локальный файл до 100 МБ.")
            }
            return try load(Data(contentsOf: url))
        case .clipboard(let data):
            return try load(data)
        }
    }

    @concurrent static func draw(_ edit: Edit8, on image: CGImage) async throws -> CGImage {
        try edit.apply(image)
    }

    @concurrent static func save(_ image: CGImage, to url: URL) async throws {
        let data = try png(image)
        try Task.checkCancellation()
        try data.write(to: url, options: .withoutOverwriting)
    }
}

enum ImageSource8: Sendable {
    case file(URL), clipboard(Data)
}

import SwiftUI
import UIKit

/// Renders a profile picture to the square JPEG a library photo becomes.
enum AvatarRenderer {
    static let backgrounds: [UIColor] = [
        .systemBlue, .systemIndigo, .systemPurple, .systemPink, .systemRed, .systemOrange,
        .systemYellow, .systemGreen, .systemTeal, .systemCyan, .systemBrown, .systemGray,
    ]
    private static let side: CGFloat = 256

    /// A subtle diagonal gradient: the color mixed with white at the top left, the plain color at the bottom right.
    private static func endpoints(for color: UIColor) -> (UIColor, UIColor) {
        let base = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        base.getRed(&r, green: &g, blue: &b, alpha: &a)
        let mix: CGFloat = 0.3
        let light = UIColor(red: r + (1 - r) * mix, green: g + (1 - g) * mix, blue: b + (1 - b) * mix, alpha: 1)
        return (light, base)
    }

    static func gradient(for color: UIColor) -> LinearGradient {
        let (light, base) = endpoints(for: color)
        return LinearGradient(colors: [Color(uiColor: light), Color(uiColor: base)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private static func render(background: UIColor, _ draw: (CGRect) -> Void) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        return UIGraphicsImageRenderer(size: rect.size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
            let (light, base) = endpoints(for: background)
            if let context = UIGraphicsGetCurrentContext(),
               let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [light.cgColor, base.cgColor] as CFArray, locations: [0, 1]) {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
            } else {
                base.setFill()
                UIRectFill(rect)
            }
            draw(rect)
        }
    }

    static func jpeg(emoji: String, background: UIColor) -> Data? {
        render(background: background) { rect in
            let text = NSAttributedString(string: emoji, attributes: [.font: UIFont.systemFont(ofSize: side * 0.55)])
            let size = text.size()
            text.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        }
    }

    static func jpeg(symbol: String, background: UIColor) -> Data? {
        let config = UIImage.SymbolConfiguration(pointSize: side * 0.42, weight: .semibold)
        guard let image = UIImage(systemName: symbol, withConfiguration: config)?
            .withTintColor(.white, renderingMode: .alwaysOriginal) else { return nil }
        return render(background: background) { rect in
            image.draw(at: CGPoint(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2))
        }
    }

    static func jpeg(image: UIImage, background: UIColor) -> Data? {
        render(background: background) { rect in
            let inset = rect.insetBy(dx: side * 0.08, dy: side * 0.08)
            let scale = min(inset.width / image.size.width, inset.height / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                                  width: size.width, height: size.height))
        }
    }
}

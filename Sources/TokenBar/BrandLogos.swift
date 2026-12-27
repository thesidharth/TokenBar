import AppKit
import SwiftUI

/// Loads the user's exact original brand logo PNGs from TokenBar.app/Contents/Resources.
/// Preserves original full colors in both the popover cards and the macOS top menu bar.
enum BrandLogos {
    private static var rawCache: [Provider: NSImage] = [:]
    private static var invertedChatGPTCache: NSImage?

    private static func resourceName(for provider: Provider) -> String {
        switch provider {
        case .chatgpt: return "chatgpt_logo"
        case .claude: return "claude_logo"
        case .antigravity: return "antigravity_logo"
        }
    }

    static func originalImage(for provider: Provider) -> NSImage {
        if let cached = rawCache[provider] { return cached }
        let name = resourceName(for: provider)
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            img.isTemplate = false
            rawCache[provider] = img
            return img
        }
        // Fallback when running via `swift run` from the repo root
        let cwdFallback = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/\(name).png")
        if let img = NSImage(contentsOf: cwdFallback) {
            img.isTemplate = false
            rawCache[provider] = img
            return img
        }
        return NSImage(systemSymbolName: provider.sfSymbol, accessibilityDescription: provider.displayName) ?? NSImage()
    }

    /// Returns a white-tinted version of the black ChatGPT knot for Dark Mode menu bars,
    /// while preserving original black for Light Mode and original colors for Claude & Antigravity.
    static func menuBarImage(for provider: Provider, isDarkMenuBar: Bool) -> NSImage {
        let base = originalImage(for: provider)
        guard provider == .chatgpt && isDarkMenuBar else { return base }
        if let cached = invertedChatGPTCache { return cached }

        let size = base.size
        let tinted = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            NSColor.white.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.isTemplate = false
        invertedChatGPTCache = tinted
        return tinted
    }
}

struct ProviderLogoView: View {
    let provider: Provider
    var size: CGFloat = 22
    var showWhiteBacking: Bool = true

    var body: some View {
        let img = Image(nsImage: BrandLogos.originalImage(for: provider))
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)

        if showWhiteBacking {
            img
                .padding(size * 0.22)
                .background(
                    RoundedRectangle(cornerRadius: size * 0.34, style: .continuous)
                        .fill(Color.white.opacity(0.95))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.34, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.08), lineWidth: 0.75)
                )
        } else {
            img
        }
    }
}

import SwiftUI
import UIKit
import ImageIO

enum Theme {
    static let bg = Color(red: 0.035, green: 0.035, blue: 0.047)
    static let card = Color(red: 0.10, green: 0.10, blue: 0.12)
    static let raised = Color(red: 0.15, green: 0.15, blue: 0.17)
    static let red = Color(red: 229 / 255, green: 9 / 255, blue: 20 / 255)
    static let dim = Color.white.opacity(0.62)
    static let uiRed = UIColor(red: 229 / 255, green: 9 / 255, blue: 20 / 255, alpha: 1)
    static let uiBg = UIColor(red: 0.035, green: 0.035, blue: 0.047, alpha: 1)

    enum W { case regular, medium, semibold, bold, heavy }

    static func font(_ size: CGFloat, _ w: W = .regular) -> Font {
        Font.custom(name(w), size: size)
    }

    static func name(_ w: W) -> String {
        switch w {
        case .regular: return "Poppins-Regular"
        case .medium: return "Poppins-Medium"
        case .semibold: return "Poppins-SemiBold"
        case .bold: return "Poppins-Bold"
        case .heavy: return "Poppins-ExtraBold"
        }
    }

    static func ui(_ size: CGFloat, _ w: W = .regular) -> UIFont {
        let sys: UIFont.Weight
        switch w {
        case .regular: sys = .regular
        case .medium: sys = .medium
        case .semibold: sys = .semibold
        case .bold: sys = .bold
        case .heavy: sys = .heavy
        }
        return UIFont(name: name(w), size: size) ?? .systemFont(ofSize: size, weight: sys)
    }

    static func configureAppearance() {
        let nav = UINavigationBarAppearance()
        nav.configureWithOpaqueBackground()
        nav.backgroundColor = uiBg
        nav.shadowColor = .clear
        nav.titleTextAttributes = [.font: ui(17, .semibold), .foregroundColor: UIColor.white]
        nav.largeTitleTextAttributes = [.font: ui(30, .bold), .foregroundColor: UIColor.white]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        UINavigationBar.appearance().compactAppearance = nav
        UINavigationBar.appearance().tintColor = .white

        let tab = UITabBarAppearance()
        tab.configureWithOpaqueBackground()
        tab.backgroundColor = UIColor(white: 0.02, alpha: 0.96)
        let item = UITabBarItemAppearance()
        item.normal.titleTextAttributes = [.font: ui(10, .medium), .foregroundColor: UIColor(white: 1, alpha: 0.55)]
        item.selected.titleTextAttributes = [.font: ui(10, .semibold), .foregroundColor: UIColor.white]
        item.normal.iconColor = UIColor(white: 1, alpha: 0.55)
        item.selected.iconColor = .white
        tab.stackedLayoutAppearance = item
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab
    }
}

// MARK: - images

enum ImageMemory {
    static let cache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 500
        return c
    }()
}

enum ImageLoader {
    static func load(_ u: URL, maxPixel: CGFloat) async -> UIImage? {
        if let c = ImageMemory.cache.object(forKey: u as NSURL) { return c }
        guard let res = try? await URLSession.shared.data(from: u) else { return nil }
        if let h = res.1 as? HTTPURLResponse, h.statusCode >= 400 { return nil }
        let data = res.0
        let img = await Task.detached(priority: .utility) { downsample(data, maxPixel) }.value
        if let img { ImageMemory.cache.setObject(img, forKey: u as NSURL) }
        return img
    }

    static func downsample(_ d: Data, _ maxPixel: CGFloat) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Loads the first URL that works; fills its frame.
struct RemoteImage<P: View>: View {
    let urls: [URL]
    var maxPixel: CGFloat = 600
    let placeholder: () -> P
    @State private var image: UIImage?
    @State private var failed = false

    init(urls: [URL], maxPixel: CGFloat = 600, @ViewBuilder placeholder: @escaping () -> P) {
        self.urls = urls
        self.maxPixel = maxPixel
        self.placeholder = placeholder
        let first = urls.first.flatMap { ImageMemory.cache.object(forKey: $0 as NSURL) }
        _image = State(initialValue: first)
    }

    var body: some View {
        Color.clear
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                } else if failed {
                    placeholder()
                } else {
                    Color.white.opacity(0.04)
                }
            }
            .clipped()
            .task(id: urls) {
                if image != nil, let f = urls.first, ImageMemory.cache.object(forKey: f as NSURL) === image { return }
                failed = false
                for u in urls {
                    if let img = await ImageLoader.load(u, maxPixel: maxPixel) {
                        withAnimation(.easeOut(duration: 0.2)) { image = img }
                        return
                    }
                    if Task.isCancelled { return }
                }
                failed = true
            }
    }
}

// MARK: - small pieces

struct Chip: View {
    let title: String
    let on: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.font(13, on ? .semibold : .medium))
                .foregroundColor(on ? .black : .white)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(Capsule().fill(on ? Color.white : Color.white.opacity(0.1)))
                .overlay(Capsule().stroke(Color.white.opacity(on ? 0 : 0.16), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

struct ProgressLine: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.25))
                Rectangle().fill(Theme.red).frame(width: g.size.width * max(0, min(1, value)))
            }
        }
        .frame(height: 3)
    }
}

func timeText(_ seconds: Double) -> String {
    let s = Int(max(0, seconds))
    let h = s / 3600, m = s % 3600 / 60, sec = s % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

func agoText(_ ms: Double) -> String {
    guard ms > 0 else { return "never" }
    let mins = Int((Date().timeIntervalSince1970 * 1000 - ms) / 60000)
    if mins < 1 { return "just now" }
    if mins < 60 { return "\(mins) min ago" }
    if mins < 1440 { return "\(mins / 60) h ago" }
    return "\(mins / 1440) d ago"
}

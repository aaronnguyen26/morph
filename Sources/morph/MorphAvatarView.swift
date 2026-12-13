import SwiftUI
import AppKit

/// Reusable circular avatar view that renders local NSImage (instant), remote Google/YouTube GAIA URL,
/// or graceful initials/icon fallback.
/// Strictly enforces geometric bounds so external Google avatar images never blow up the layout.
public struct MorphAvatarView: View {
    public let image: NSImage?
    public let imageURL: String?
    public let initials: String
    public let size: CGFloat
    
    public init(
        image: NSImage? = nil,
        imageURL: String? = nil,
        initials: String = "",
        size: CGFloat = 20
    ) {
        self.image = image
        self.imageURL = imageURL
        self.initials = initials
        self.size = size
    }
    
    public var body: some View {
        avatarContent
            .frame(width: size, height: size)
            .clipShape(Circle())
            .clipped()
    }
    
    @ViewBuilder
    private var avatarContent: some View {
        if let rawUrl = imageURL?.trimmingCharacters(in: .whitespacesAndNewlines), !rawUrl.isEmpty,
           let url = URL(string: rawUrl.hasPrefix("//") ? "https:\(rawUrl)" : rawUrl) {
            CachedRemoteAvatarImage(url: url, size: size) {
                if let img = image {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size, height: size)
                        .clipped()
                } else {
                    fallbackInitials
                }
            }
        } else if let img = image {
            Image(nsImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipped()
        } else {
            fallbackInitials
        }
    }
    
    private var fallbackInitials: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color(hex: "#a78bfa"), Color(hex: "#6a5cff")],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            if !initials.isEmpty {
                Text(initials.prefix(2).uppercased())
                    .font(.system(size: max(6, size * 0.42), weight: .bold, design: .rounded))
                    .foregroundColor(.white)
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: size * 0.75, weight: .bold))
                    .foregroundColor(.white.opacity(0.85))
            }
        }
        .frame(width: size, height: size)
    }
}

/// In-memory cached remote avatar loader so Google / YouTube profile pictures render reliably without flickering.
private final class MorphAvatarImageCache: @unchecked Sendable {
    static let shared = MorphAvatarImageCache()
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 40
        c.totalCostLimit = 8 * 1024 * 1024
        return c
    }()
    
    func image(for url: URL) -> NSImage? {
        cache.object(forKey: url.absoluteString as NSString)
    }
    
    func setImage(_ img: NSImage, for url: URL) {
        let cost = Int(img.size.width * img.size.height * 4)
        cache.setObject(img, forKey: url.absoluteString as NSString, cost: max(1, cost))
    }
}

private struct CachedRemoteAvatarImage<Placeholder: View>: View {
    let url: URL
    let size: CGFloat
    @ViewBuilder let placeholder: () -> Placeholder
    
    @State private var loadedImage: NSImage? = nil
    
    var body: some View {
        Group {
            if let img = loadedImage ?? MorphAvatarImageCache.shared.image(for: url) {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                placeholder()
            }
        }
        .frame(width: size, height: size)
        .clipped()
        .task(id: url) {
            if let cached = MorphAvatarImageCache.shared.image(for: url) {
                loadedImage = cached
                return
            }
            loadedImage = nil
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await URLSession.shared.data(for: request),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let img = NSImage(data: data) {
                MorphAvatarImageCache.shared.setImage(img, for: url)
                loadedImage = img
            }
        }
    }
}

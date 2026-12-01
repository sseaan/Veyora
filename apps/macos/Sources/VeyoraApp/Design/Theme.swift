import SwiftUI
import VeyoraCore

enum Format {
    /// "12 小时 30 分" for readability, "45 分钟" when short.
    static func playtime(_ seconds: Int64) -> String {
        guard seconds > 0 else { return "0 分钟" }
        let minutes = Int((seconds + 30) / 60)
        if minutes < 60 { return "\(minutes) 分钟" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours) 小时" : "\(hours) 小时 \(rest) 分"
    }

    /// Compact form for cards: "12.5 h", "45 min".
    static func compactPlaytime(_ seconds: Int64) -> String {
        guard seconds > 0 else { return "—" }
        let hours = Double(seconds) / 3600
        if hours >= 1 {
            return String(format: hours >= 10 ? "%.0f h" : "%.1f h", hours)
        }
        return "\(max(1, Int((seconds + 30) / 60))) min"
    }

    static func shortDate(_ date: CivilDate) -> String {
        "\(date.month)月\(date.day)日"
    }

    static func fullDate(_ date: CivilDate) -> String {
        "\(date.year)年\(date.month)月\(date.day)日"
    }

    static func relativeDate(_ date: CivilDate, today: CivilDate = CivilDate(date: Date())) -> String {
        let delta = date.days(until: today)
        switch delta {
        case 0: return "今天"
        case 1: return "昨天"
        case 2...6: return "\(delta) 天前"
        default: return shortDate(date)
        }
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    static func rating(_ value: Double?) -> String {
        guard let value else { return "未评分" }
        return value == value.rounded() ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }
}

enum Palette {
    static let accent = Color(red: 0.45, green: 0.38, blue: 0.95)
    static let accentSoft = Color(red: 0.62, green: 0.52, blue: 1.0)

    static func coverGradient(for title: String) -> LinearGradient {
        let hash = title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        let hue = Double(hash % 360) / 360.0
        return LinearGradient(
            colors: [
                Color(hue: hue, saturation: 0.55, brightness: 0.85),
                Color(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.55),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

struct StatusBadge: View {
    let status: GameStatus
    var compact = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: status.symbolName)
                .font(.system(size: compact ? 9 : 10, weight: .semibold))
            Text(status.label)
                .font(.system(size: compact ? 10 : 11, weight: .medium))
        }
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 2 : 3)
        .background(background, in: Capsule())
        .foregroundStyle(foreground)
    }

    private var foreground: Color {
        switch status {
        case .playing: return .white
        case .completed: return Color(red: 0.13, green: 0.5, blue: 0.32)
        case .backlog: return .secondary
        case .paused: return Color(red: 0.6, green: 0.4, blue: 0.05)
        case .dropped: return Color(red: 0.65, green: 0.25, blue: 0.25)
        }
    }

    private var background: Color {
        switch status {
        case .playing: return Palette.accent
        case .completed: return Color(red: 0.85, green: 0.96, blue: 0.9)
        case .backlog: return Color.secondary.opacity(0.12)
        case .paused: return Color(red: 0.99, green: 0.95, blue: 0.85)
        case .dropped: return Color(red: 0.99, green: 0.9, blue: 0.9)
        }
    }
}

struct StarRating: View {
    let rating: Double?
    var size: CGFloat = 11

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { index in
                Image(systemName: symbol(for: index))
                    .font(.system(size: size))
                    .foregroundStyle(Color.orange)
            }
        }
        .accessibilityLabel(Format.rating(rating))
    }

    private func symbol(for index: Int) -> String {
        guard let rating else { return "star" }
        let stars = rating / 2 // 0...10 -> 0...5
        let lower = Double(index)
        if stars >= lower + 1 { return "star.fill" }
        if stars >= lower + 0.5 { return "star.leadinghalf.filled" }
        return "star"
    }
}

struct CoverView: View {
    let title: String
    let url: String?
    var cornerRadius: CGFloat = 10

    var body: some View {
        Group {
            if let urlString = url, let imageURL = URL(string: urlString) {
                AsyncImage(url: imageURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.08), lineWidth: 1)
        )
    }

    private var placeholder: some View {
        ZStack {
            Palette.coverGradient(for: title)
            Text(initials)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
        }
    }

    private var initials: String {
        let words = title.split(separator: " ").prefix(2)
        let letters = words.compactMap { $0.first.map(String.init) }.joined()
        return letters.isEmpty ? "?" : letters.uppercased()
    }
}

struct SectionCard<Content: View>: View {
    let title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct StatTile: View {
    let title: String
    let value: String
    let symbol: String
    var detail: String?

    init(title: String, value: String, symbol: String, detail: String? = nil) {
        self.title = title
        self.value = value
        self.symbol = symbol
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let detail {
                Text(detail)
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

import SwiftUI
import UIKit

/// The bundled emoji list (Unicode's order and categories) plus recently used ones.
@MainActor
enum EmojiCatalog {
    struct Category: Identifiable {
        let name: String
        let symbol: String
        let emoji: [String]
        var id: String { name }
    }

    private static let recentsKey = "recentEmoji"
    private static let symbols: [String: String] = [
        "Smileys & People": "face.smiling",
        "Animals & Nature": "pawprint",
        "Food & Drink": "fork.knife",
        "Activities": "basketball",
        "Travel & Places": "car",
        "Objects": "lightbulb",
        "Symbols": "number",
        "Flags": "flag",
    ]

    static let all: [Category] = {
        guard let url = Bundle.main.url(forResource: "emoji", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var order: [String] = []
        var groups: [String: [String]] = [:]
        for line in text.split(separator: "\n") {
            let cols = line.split(separator: "\t")
            guard cols.count == 2 else { continue }
            let name = String(cols[0])
            if groups[name] == nil { order.append(name) }
            groups[name, default: []].append(String(cols[1]))
        }
        return order.map { Category(name: $0, symbol: symbols[$0] ?? "circle", emoji: groups[$0] ?? []) }
    }()

    static var recents: [String] {
        UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
    }

    static func noteUsed(_ emoji: String) {
        var list = recents.filter { $0 != emoji }
        list.insert(emoji, at: 0)
        UserDefaults.standard.set(Array(list.prefix(30)), forKey: recentsKey)
    }

    /// Recents first (or a starter set before anything has been used), then every category.
    static func sections() -> [Category] {
        let used = recents
        let first = used.isEmpty ? ["😂", "❤️", "😍", "🤣", "😊", "🙏", "👍", "😭", "😘", "🥰", "😅", "🔥", "✨", "🎉", "🤔"] : used
        return [Category(name: "Frequently Used", symbol: "clock", emoji: first)] + all
    }
}

/// Apple-style emoji keyboard: a category title, a sideways-scrolling grid of five rows, and a
/// bottom bar with ABC, the categories and delete.
struct EmojiPanel: View {
    @ObservedObject var typist: Typist
    @State private var sections = EmojiCatalog.sections()
    @State private var current = 0
    @State private var jump: String?

    private let rowsCount = 5

    var body: some View {
        GeometryReader { geo in
            let barHeight: CGFloat = 40
            let titleHeight: CGFloat = 26
            let gridHeight = max(100, geo.size.height - barHeight - titleHeight)
            let cell = floor(gridHeight / CGFloat(rowsCount))
            VStack(spacing: 0) {
                Text(sections[safe: current]?.name.uppercased() ?? "")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
                    .frame(height: titleHeight)
                grid(cell: cell)
                    .frame(height: cell * CGFloat(rowsCount))
                bar
                    .frame(height: barHeight)
            }
        }
    }

    private func grid(cell: CGFloat) -> some View {
        let columnsBefore = sections.reduce(into: [Int]()) { acc, s in
            acc.append((acc.last ?? 0) + Int((Double(s.emoji.count) / Double(rowsCount)).rounded(.up)))
        }
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHGrid(rows: Array(repeating: GridItem(.fixed(cell), spacing: 0), count: rowsCount), spacing: 0) {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                        ForEach(Array(section.emoji.enumerated()), id: \.offset) { i, emoji in
                            Button {
                                UIDevice.current.playInputClick()
                                typist.insertEmoji(emoji)
                            } label: {
                                Text(emoji)
                                    .font(.system(size: cell * 0.68))
                                    .frame(width: cell, height: cell)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(EmojiPress())
                            .id(i == 0 ? section.id : "\(section.id)-\(i)")
                        }
                        // Finish the last column so each category starts on a fresh one.
                        let pad = (rowsCount - section.emoji.count % rowsCount) % rowsCount
                        ForEach(0..<pad, id: \.self) { _ in
                            Color.clear.frame(width: cell, height: cell)
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
            .scrollIndicators(.hidden)
            .hidingSystemScrollEdgeEffect()
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in
                let column = Int((x + cell * 2) / cell)
                let index = columnsBefore.firstIndex { column < $0 } ?? sections.count - 1
                if index != current { current = index }
            }
            .onChange(of: jump) { _, target in
                guard let target else { return }
                proxy.scrollTo(target, anchor: .leading)
                jump = nil
            }
        }
    }

    private var bar: some View {
        HStack(spacing: 0) {
            Button {
                UIDevice.current.playInputClick()
                typist.showsEmoji = false
            } label: {
                Text(typist.mode == .pinyin ? "拼音" : "ABC")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 48, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Letters")

            ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                Button {
                    current = index
                    jump = section.id
                } label: {
                    Image(systemName: section.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(index == current ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(index == current ? KeyStyle.secondaryKey.opacity(0.55) : .clear, in: Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(section.name)
            }

            Button {
                UIDevice.current.playInputClick()
                typist.key(.delete)
            } label: {
                Image(systemName: "delete.left")
                    .font(.system(size: 18))
                    .foregroundStyle(.primary)
                    .frame(width: 48, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete")
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 4)
    }
}

private struct EmojiPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? KeyStyle.secondaryKey.opacity(0.6) : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

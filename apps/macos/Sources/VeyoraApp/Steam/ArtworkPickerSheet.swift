import SwiftUI
import VeyoraCore

/// SteamGridDB picker for covers and hero art. Only documented endpoints are
/// used; the selected URL is written into the synced artwork fields.
struct ArtworkPickerSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let gameID: String
    let steamAppID: String
    let gameTitle: String

    @State private var kind: SGDBKind
    @State private var images: [SGDBImage] = []
    @State private var loading = false
    @State private var error: String?
    @State private var currentCover: String?
    @State private var currentHero: String?

    private var game: Game? { model.game(id: gameID) }

    init(gameID: String, steamAppID: String, gameTitle: String, initialKind: SGDBKind = .grid) {
        self.gameID = gameID
        self.steamAppID = steamAppID
        self.gameTitle = gameTitle
        _kind = State(initialValue: initialKind)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 760, height: 620)
        .task { await load(force: false) }
        .onChange(of: kind) { _, _ in
            Task { await load(force: false) }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("更换艺术图")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Spacer()
                Link("在 SteamGridDB 打开", destination: URL(string: "https://steamgriddb.com/steam/app/\(steamAppID)")!)
                    .font(.system(size: 11))
            }
            Text(gameTitle)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Picker("类型", selection: $kind) {
                ForEach(SGDBKind.allCases, id: \.self) { value in
                    Text(value.label).tag(value)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 220)
        }
        .padding(20)
    }

    @ViewBuilder
    private var content: some View {
        if loading {
            VStack {
                ProgressView("正在获取 \(kind.label)…")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error {
            VStack(spacing: 10) {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") {
                    Task { await load(force: true) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(20)
        } else if images.isEmpty {
            ContentUnavailableView(
                "没有可用的\(kind.label)",
                systemImage: "photo.on.rectangle.angled",
                description: Text("SteamGridDB 还没有这张游戏的\(kind.label)。")
            )
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: kind == .grid ? 108 : 200), spacing: 12)], spacing: 12) {
                    ForEach(images) { image in
                        Button {
                            select(image)
                        } label: {
                            cell(image)
                        }
                        .buttonStyle(.plain)
                        .help(SteamGridDBClient.attribution(for: image))
                    }
                }
                .padding(20)
            }
        }
    }

    private func cell(_ image: SGDBImage) -> some View {
        let selected = (kind == .grid ? currentCover : currentHero) == image.url
        return VStack(spacing: 4) {
            AsyncImage(url: URL(string: image.previewURL)) { phase in
                switch phase {
                case .success(let loaded):
                    loaded.resizable().aspectRatio(contentMode: .fill)
                case .failure:
                    ZStack {
                        Rectangle().fill(.quaternary)
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
                default:
                    ZStack {
                        Rectangle().fill(.quaternary)
                        ProgressView()
                    }
                }
            }
            .frame(height: kind == .grid ? 150 : 92)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2)
            )
            if let author = image.author?.name, !author.isEmpty {
                Text(author)
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let game, let attribution = game.artworkAttribution {
                Text(attribution)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                if let source = game.artworkSourceURL, let url = URL(string: source) {
                    Link("查看来源", destination: url)
                        .font(.system(size: 10))
                }
                Button("恢复 Steam 官方图") {
                    model.resetArtwork(gameID: gameID)
                    dismiss()
                }
                .controlSize(.small)
            } else {
                Text("选择会随同步数据一起保存；图片本身只保存链接。")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            Button("关闭") { dismiss() }
        }
        .padding(16)
    }

    private func select(_ image: SGDBImage) {
        model.selectArtwork(gameID: gameID, kind: kind, image: image)
        dismiss()
    }

    private func load(force: Bool) async {
        loading = true
        error = nil
        currentCover = model.game(id: gameID)?.coverArtURL
        currentHero = model.game(id: gameID)?.heroArtURL
        defer { loading = false }
        do {
            images = try await model.loadArtwork(steamAppID: steamAppID, kind: kind, force: force)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

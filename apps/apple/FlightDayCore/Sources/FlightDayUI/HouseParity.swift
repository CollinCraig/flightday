import SwiftUI
import FlightDayCore
#if !os(watchOS)
import AVKit
#endif

public struct MediaGroups: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var favouriteSpeaker: String?
    public init() {}
    public var body: some View {
        VStack(spacing: 12) {
            HouseAppliances()
            group("TVs", entities: model.home.televisions)
            group("Speakers", entities: model.home.speakers)
            if !model.home.pairedScreen && !model.home.speakers.isEmpty {
                if model.home.contract == 3 {
                    Tile("Favourites", fill: false) {
                        ForEach(model.home.speakers) { speaker in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(speaker.name).ofont(.body)
                                let items = model.home.mediaFavorites[speaker.entityID]?["items"].array ?? []
                                if items.isEmpty { Text("No favourites shared").ofont(.secondary).foregroundStyle(theme.mut) }
                                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                                    Button(item["title"].string ?? "Favourite") {
                                        Task { await model.home.media(speaker.entityID, "play_media", data: ["media_content_type": item["media_content_type"], "media_content_id": item["media_content_id"]]) }
                                    }.buttonStyle(OButtonStyle())
                                }
                            }.task(id: speaker.entityID) {
                                while !Task.isCancelled {
                                    await model.home.refreshMediaFavorites(speaker.entityID)
                                    do { try await Task.sleep(for: .seconds(600)) } catch { return }
                                }
                            }
                        }
                    }
                } else {
            Tile("Sonos favourites", fill: false) {
                let items = model.home.favoriteSensor?["items"].object ?? [:]
                let speakers = model.home.speakers.filter { $0.entityID.contains("sonos") && !$0.isUnavailable }
                if items.isEmpty { Text("No favourites shared").ofont(.body).foregroundStyle(theme.mut) }
                if !items.isEmpty {
                    Text("Choose a speaker").ofont(.secondary).foregroundStyle(theme.fg)
                    FlowLayout(spacing: 8) {
                        ForEach(speakers) { speaker in
                            Button { favouriteSpeaker = speaker.entityID } label: {
                                Text(ParityRules.roomName(speaker.name)).ofont(.button).padding(10)
                            }.buttonStyle(OButtonStyle(prominent: favouriteSpeaker == speaker.entityID))
                        }
                    }
                }
                ForEach(items.keys.sorted(), id: \.self) { key in
                    Button(items[key]?.string ?? key) {
                        if let target = speakers.first(where: { $0.entityID == favouriteSpeaker }) { Task { await model.home.media(target.entityID, "play_media", data: ["media_content_type": "favorite_item_id", "media_content_id": .string(key)]) } }
                    }.buttonStyle(OButtonStyle()).disabled(!speakers.contains { $0.entityID == favouriteSpeaker })
                }
            }
                }
            }
            if !model.home.sensors.isEmpty {
                Tile("Sensors", fill: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.home.sensors) { sensor in
                            Text("\(ParityRules.roomName(sensor.name)) · \(sensor.state)").ofont(.body).foregroundStyle(theme.fg).lineLimit(2)
                        }
                    }
                }
            }
        }
    }
    private func group(_ title: String, entities: [HAEntity]) -> some View {
        Tile(title, fill: false) {
            VStack(alignment: .leading, spacing: 12) {
                if entities.isEmpty { AddIntegrationOffer(title == "TVs" ? "Add a TV" : "Add a speaker") }
                ForEach(entities) { entity in
                    HStack {
                        Text(ParityRules.roomName(entity.name)).ofont(.body).foregroundStyle(theme.fg2).lineLimit(2)
                        Spacer()
                        Chip(ParityRules.mediaState(entity))
                    }
                }
            }
        }
    }
}

public struct LastEventCamera: View {
    let camera: HAEntity
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var image: DecodedImage?
    public init(_ camera: HAEntity) { self.camera = camera }
    private var still: HAEntity? { model.home.entities[role: RolesStore.current.roles.cameras.first { $0.entity == camera.entityID }?.last_event] }
    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                theme.bg3
                if let image { Image(decorative: image.cg, scale: 1).resizable().aspectRatio(contentMode: .fit) }
                else { Text("No last-event image").ofont(.secondary).foregroundStyle(theme.mut) }
            }.aspectRatio(16 / 9, contentMode: .fit).clipped()
            Text(camera.name).ofont(.secondary).foregroundStyle(theme.fg2).lineLimit(2)
            Text(still?.helperDate.map { "last event · \(Fmt.ago($0))" } ?? "last event · unavailable").ofont(.secondary).foregroundStyle(theme.mut)
        }
        .task(id: still?.state) {
            guard let still, let client = model.home.client,
                  let data = try? await client.send("image_proxy/\(still.entityID)") else { return }
            image = ImageLoader.decode(data, maxPixel: 960)
        }
    }
}

public struct CameraLivePreview: View {
    let camera: HAEntity
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    #if !os(watchOS)
    @State private var player: AVPlayer?
    #endif
    @State private var unavailable = false
    public init(_ camera: HAEntity) { self.camera = camera }
    public var body: some View {
        VStack {
            Text(camera.name).ofont(.title)
            #if !os(watchOS)
            if let player { VideoPlayer(player: player).frame(minHeight: 300) }
            #endif
            if unavailable { Text("Live camera unavailable").ofont(.body) }
            Button("Done") { dismiss() }.buttonStyle(OButtonStyle())
        }
        .padding(24)
        .task {
            #if !os(watchOS)
            guard let client = model.home.client else { unavailable = true; return }
            do {
                let url = try await haCameraStreamURL(client.connection, entityID: camera.entityID)
                let active = AVPlayer(url: url)
                player = active; active.play()
                defer { active.pause(); active.replaceCurrentItem(with: nil); player = nil }
                try await Task.sleep(for: .seconds(60))
                dismiss()
            } catch { if !Task.isCancelled { unavailable = true } }
            #endif
        }
    }
}

import SwiftUI
import FlightDayCore

public struct RoborockView: View {
    @Environment(AppModel.self) private var model
    @State private var map: DecodedImage?
    @State private var pending = false
    @State private var message: String?
    public init() {}
    public var body: some View {
        if RolesStore.current.roles.vacuum != nil && RolesStore.current.modules.vacuum {
            let robot = model.home.roborock
            Tile("Roborock", fill: false) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(robot.available ? robot.status.replacingOccurrences(of: "_", with: " ").capitalized : "Offline").ofont(.body)
                    Text(robot.battery.map { "\(Int($0.rounded()))% battery" } ?? "Battery unavailable").ofont(.secondary)
                    if !robot.errors.isEmpty { Text("Needs a hand · " + robot.errors.joined(separator: " · ")).ofont(.secondary) }
                    if let id = RolesStore.current.roles.vacuum, !model.home.canControl(id) {
                        Text(model.home.controlExplanation(id)).ofont(.secondary)
                    }
                    FlowLayout(spacing: 8) {
                        action("Start", "start"); action("Pause", "pause"); action("Return to dock", "dock")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        if let map { Image(decorative: map.cg, scale: 1).resizable().aspectRatio(contentMode: .fit).frame(maxHeight: 320).accessibilityLabel("Roborock’s latest floor map") }
                        else { Text("Map unavailable").ofont(.secondary) }
                        if let at = model.home.entities[Roborock.mapID]?.lastUpdated { TimeText("Latest map · \(Fmt.time(at))").ofont(.chip) }
                    }
                    #if os(tvOS)
                    .focusable()
                    #endif
                    if !model.home.pairedScreen {
                        if model.home.contract == 3 {
                            if !model.home.v3VacuumRooms.isEmpty {
                                Text("Clean a room").ofont(.body, .semibold)
                                FlowLayout(spacing: 8) {
                                    ForEach(Array(model.home.v3VacuumRooms.enumerated()), id: \.offset) { _, room in
                                        Button(room["name"].string ?? "Room") {
                                            guard let id = room["id"].string else { return }
                                            Task { await model.home.cleanVacuumRoom(id) }
                                        }.buttonStyle(OButtonStyle(padded: true))
                                    }
                                }
                            }
                        } else {
                            Text("Clean a room").ofont(.body, .semibold)
                            if robot.rooms.isEmpty { Text("Room choices unavailable").ofont(.secondary) }
                            FlowLayout(spacing: 8) { ForEach(robot.rooms) { room in action(room.name, "room", room: room.id) } }
                        }
                    }
                    Text("Maintenance").ofont(.body, .semibold)
                    ForEach(robot.maintenance, id: \.id) { item in
                        HStack {
                            Text(item.label)
                            Spacer()
                            Text(item.hours.map { $0 <= 0 ? "Overdue" : String(format: "%.0f h left", floor($0)) } ?? "Unavailable")
                        }.ofont(.secondary).accessibilityElement(children: .combine)
                        #if os(tvOS)
                        .focusable()
                        #endif
                    }
                    if pending { ProgressView("Waiting for Roborock…") }
                    if let message { Text(message).ofont(.secondary) }
                }
            }
            .task(id: "\(model.home.status.isConnected)-\(model.home.entities[Roborock.mapID]?.state ?? "")") {
                map = nil
                await model.home.refreshRoborockRooms()
                guard robot.available, model.home.entities[Roborock.mapID]?.isUnavailable == false, let client = model.home.client,
                      let data = try? await client.send("image_proxy/" + Roborock.mapID), !Task.isCancelled else { return }
                map = ImageLoader.decode(data, maxPixel: 1200)
            }

        }
    }
    private func action(_ label: String, _ kind: String, room: Int? = nil) -> some View {
        Button(label) {
            guard !pending, let command = model.home.roborock.command(kind, room: room) else { return }
            pending = true
            Task {
                let ok = await model.home.perform(command)
                message = ok ? "Request sent · status comes from Roborock" : model.home.lastError ?? "Could not send request"
                pending = false
            }
        }.buttonStyle(OButtonStyle(padded: true))
            .disabled(pending || !model.home.canControl(RolesStore.current.roles.vacuum ?? "") || model.home.roborock.command(kind, room: room) == nil)
    }
}

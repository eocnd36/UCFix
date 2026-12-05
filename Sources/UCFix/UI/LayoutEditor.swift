import SwiftUI
import UCFixCore

/// Drag-to-arrange editor for Independent mode, scaled to fit. Each Mac's displays are drawn individually.
struct LayoutEditor: View {
    @EnvironmentObject var model: AppModel
    @State private var dragging: String?
    @State private var dragOffset = CGSize.zero

    var body: some View {
        let world = model.config.screenWorld
        GeometryReader { geo in
            let bounds = world.devices.compactMap(\.worldBounds)
            // Explicit CGFloat: Swift 6.1 (CI) can't resolve the mixed Double/CGFloat arithmetic below.
            let minX = CGFloat(bounds.map(\.minX).min() ?? 0), minY = CGFloat(bounds.map(\.minY).min() ?? 0)
            let maxX = CGFloat(bounds.map(\.maxX).max() ?? 1), maxY = CGFloat(bounds.map(\.maxY).max() ?? 1)
            let pad: CGFloat = 0.25
            let w: CGFloat = (maxX - minX) * (1 + 2 * pad), h: CGFloat = (maxY - minY) * (1 + 2 * pad)
            let scale: CGFloat = min(geo.size.width / max(w, 1), geo.size.height / max(h, 1))
            let ox: CGFloat = (geo.size.width - (maxX - minX) * scale) / 2 - minX * scale
            let oy: CGFloat = (geo.size.height - (maxY - minY) * scale) / 2 - minY * scale

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8).fill(Color(NSColor.underPageBackgroundColor))
                ForEach(world.devices, id: \.deviceID) { d in
                    DeviceShape(device: d, name: name(d.deviceID), isLocal: d.deviceID == model.identity.deviceID,
                                isTarget: model.controlTarget == d.deviceID || (model.controlTarget == nil && d.deviceID == model.identity.deviceID),
                                scale: scale, origin: CGPoint(x: ox, y: oy),
                                shift: dragging == d.deviceID ? dragOffset : .zero)
                        .gesture(d.deviceID == model.identity.deviceID ? nil : DragGesture()
                            .onChanged { v in dragging = d.deviceID; dragOffset = v.translation }
                            .onEnded { v in
                                model.moveDevice(d.deviceID, dx: v.translation.width / scale, dy: v.translation.height / scale, snap: true)
                                dragging = nil; dragOffset = .zero
                            })
                }
            }
        }
        .frame(height: 260)
        if world.placement(model.identity.deviceID)?.displays.isEmpty ?? true {
            Text("No active displays detected on this Mac (display off or asleep).").font(.caption).foregroundColor(.orange)
        }
        if world.devices.count < 2 {
            Text("Connect a paired Mac to arrange it here.").font(.caption).foregroundColor(.secondary)
        }
        // Keyboard / VoiceOver alternative to dragging.
        ForEach(world.devices.filter { $0.deviceID != model.identity.deviceID }, id: \.deviceID) { d in
            HStack {
                Text(name(d.deviceID))
                Spacer()
                Button("Left") { place(d, .left) }
                Button("Right") { place(d, .right) }
                Button("Above") { place(d, .top) }
                Button("Below") { place(d, .bottom) }
            }
        }
    }

    private func name(_ id: String) -> String { id == model.identity.deviceID ? L("This Mac") : model.displayName(id) }

    private func place(_ d: DevicePlacement, _ edge: UCFixCore.Edge) {
        guard let local = model.config.screenWorld.placement(model.identity.deviceID)?.worldBounds, let b = d.worldBounds else { return }
        let (dx, dy): (Double, Double)
        switch edge {
        case .left: (dx, dy) = (local.minX - b.maxX, local.minY - b.minY)
        case .right: (dx, dy) = (local.maxX - b.minX, local.minY - b.minY)
        case .top: (dx, dy) = (local.minX - b.minX, local.minY - b.maxY)
        case .bottom: (dx, dy) = (local.minX - b.minX, local.maxY - b.minY)
        }
        model.moveDevice(d.deviceID, dx: dx, dy: dy, snap: true)
    }
}

private struct DeviceShape: View {
    let device: DevicePlacement
    let name: String
    let isLocal: Bool
    let isTarget: Bool
    let scale: Double
    let origin: CGPoint
    let shift: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(device.worldDisplays.enumerated()), id: \.offset) { i, r in
                screen(r, labeled: i == 0)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(name))
        .accessibilityValue(Text(isTarget ? L("Active input target") : ""))
    }

    private func screen(_ r: WireRect, labeled: Bool) -> some View {
        let fill: Color = isLocal ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.25)
        let stroke: Color = isTarget ? Color.accentColor : Color.secondary
        let x: CGFloat = CGFloat(r.x * scale) + origin.x + shift.width
        let y: CGFloat = CGFloat(r.y * scale) + origin.y + shift.height
        return RoundedRectangle(cornerRadius: 3)
            .fill(fill)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(stroke, lineWidth: isTarget ? 2.5 : 1))
            .overlay(Text(labeled ? name : "").font(.caption).lineLimit(1).padding(2))
            .frame(width: CGFloat(r.width * scale), height: CGFloat(r.height * scale))
            .offset(x: x, y: y)
    }
}

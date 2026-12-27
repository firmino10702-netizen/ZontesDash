import MapKit
import SwiftUI

struct MapHUDView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        ZStack(alignment: .bottom) {
            Map(coordinateRegion: $store.location.region, showsUserLocation: true)
                .ignoresSafeArea(edges: .top)

            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    hudTile(title: "ความเร็ว", value: String(format: "%.0f", store.location.speedKmh), unit: "km/h")
                    hudTile(title: "ทิศทาง", value: String(format: "%.0f°", store.location.headingDeg), unit: "HDG")
                    hudTile(
                        title: "ยางหน้า/หลัง",
                        value: "\(formatBar(store.ble.frontTireBar))/\(formatBar(store.ble.rearTireBar))",
                        unit: "bar"
                    )
                }

                HStack {
                    Circle()
                        .fill(store.wifi.isConnected ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(store.wifi.isConnected ? "กำลังส่งภาพไปยัง TFT" : "ยังไม่เชื่อมต่อสตรีม TFT")
                        .font(.caption)
                    Spacer()
                    Text("ODO \(Int(store.currentOdometerKm)) km")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
            }
            .padding()
        }
    }

    private func hudTile(title: String, value: String, unit: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(.white)
            Text(unit)
                .font(.caption2)
                .foregroundStyle(.orange)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func formatBar(_ value: Double?) -> String {
        guard let value else { return "--" }
        return String(format: "%.1f", value)
    }
}

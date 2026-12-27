import MapKit
import SwiftUI

struct CarPlayStyleView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 22) {
                Image(systemName: "map.fill")
                Image(systemName: "music.note")
                Image(systemName: "phone.fill")
                Spacer()
                Text(String(format: "%.0f", store.location.speedKmh))
                    .font(.title3.bold().monospacedDigit())
                Text("km/h").font(.caption2).foregroundStyle(.secondary)
            }
            .font(.title3)
            .foregroundStyle(.orange)
            .padding(.vertical, 18)
            .frame(width: 64)
            .background(Color.black.opacity(0.85))

            ZStack(alignment: .bottomTrailing) {
                Map(coordinateRegion: $store.location.region, showsUserLocation: true)
                    .ignoresSafeArea(edges: .top)
                VStack(alignment: .leading, spacing: 6) {
                    Label(store.wifi.isConnected ? "สตรีม TFT เชื่อมอยู่" : "สตรีม TFT ยังไม่เชื่อม", systemImage: "wifi")
                        .font(.caption.bold())
                    Text("ODO \(Int(store.currentOdometerKm)) km")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding()
            }
        }
    }
}

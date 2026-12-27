import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        TabView {
            HomeView()
                .tabItem {
                    Label("รถของฉัน", systemImage: "bicycle")
                }

            MapHUDView()
                .tabItem {
                    Label("แผนที่ HUD", systemImage: "map.fill")
                }

            GarageLogView()
                .tabItem {
                    Label("บันทึก", systemImage: "fuelpump.fill")
                }

            SettingsView()
                .tabItem {
                    Label("ตั้งค่า", systemImage: "gearshape.fill")
                }
        }
        .tint(.orange)
        .onAppear {
            store.location.requestAndStart()
        }
    }
}

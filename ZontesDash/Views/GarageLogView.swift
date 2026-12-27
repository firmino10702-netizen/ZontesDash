import SwiftUI

struct GarageLogView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showAddFuel = false

    var body: some View {
        NavigationStack {
            List {
                Section("สรุปตัวรถ") {
                    HStack {
                        Text("เลขไมล์ปัจจุบัน (km)")
                        Spacer()
                        TextField("0", value: $store.currentOdometerKm, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 110)
                    }
                    if let avg = store.averageKmPerLiter {
                        HStack {
                            Text("อัตราสิ้นเปลืองเฉลี่ย")
                            Spacer()
                            Text(String(format: "%.1f km/L", avg))
                                .foregroundStyle(.orange)
                                .bold()
                        }
                    }
                }

                Section("รอบเช็กระยะ") {
                    ForEach($store.maintenanceItems) { $item in
                        let remain = item.remainingKm(currentOdo: store.currentOdometerKm)
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.title)
                                Text("ทุก \(Int(item.intervalKm)) km (ล่าสุด \(Int(item.lastServiceKm)) km)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(remain <= 0 ? "ครบกำหนด" : "อีก \(Int(remain)) km")
                                .font(.caption.bold())
                                .foregroundStyle(remain <= 300 ? .red : .green)
                        }
                        .swipeActions {
                            Button("รีเซ็ต") {
                                item.lastServiceKm = store.currentOdometerKm
                            }
                            .tint(.orange)
                        }
                    }
                }

                Section("ประวัติเติมน้ำมัน") {
                    if store.fuelLogs.isEmpty {
                        Text("ยังไม่มีบันทึก")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.fuelLogs.sorted { $0.date > $1.date }) { log in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(log.date, style: .date)
                                Text("ไมล์ \(Int(log.odometerKm)) km · \(String(format: "%.2f", log.liters)) L")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(String(format: "฿%.0f", log.totalCost))
                                .bold()
                        }
                    }
                    .onDelete { indexSet in
                        let sorted = store.fuelLogs.sorted { $0.date > $1.date }
                        let idsToRemove = indexSet.map { sorted[$0].id }
                        store.fuelLogs.removeAll { idsToRemove.contains($0.id) }
                    }
                }
            }
            .navigationTitle("บันทึกการใช้งาน")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddFuel = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showAddFuel) {
                AddFuelSheet()
            }
        }
    }
}

private struct AddFuelSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var odo: String = ""
    @State private var liters: String = ""
    @State private var pricePerLiter: String = "35.5"
    @State private var fullTank: Bool = true

    var body: some View {
        NavigationStack {
            Form {
                TextField("เลขไมล์ (km)", text: $odo)
                    .keyboardType(.decimalPad)
                TextField("ปริมาณน้ำมัน (ลิตร)", text: $liters)
                    .keyboardType(.decimalPad)
                TextField("ราคาต่อลิตร (บาท)", text: $pricePerLiter)
                    .keyboardType(.decimalPad)
                Toggle("เติมเต็มถัง", isOn: $fullTank)
            }
            .navigationTitle("บันทึกเติมน้ำมัน")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ยกเลิก") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("บันทึก") {
                        let odoVal = Double(odo) ?? store.currentOdometerKm
                        let literVal = Double(liters) ?? 0
                        let priceVal = Double(pricePerLiter) ?? 0
                        guard literVal > 0 else { return }
                        store.fuelLogs.append(FuelLogEntry(
                            odometerKm: odoVal,
                            liters: literVal,
                            pricePerLiter: priceVal,
                            fullTank: fullTank
                        ))
                        if odoVal > store.currentOdometerKm {
                            store.currentOdometerKm = odoVal
                        }
                        dismiss()
                    }
                }
            }
            .onAppear {
                if store.currentOdometerKm > 0 {
                    odo = String(format: "%.0f", store.currentOdometerKm)
                }
            }
        }
    }
}

import SwiftUI
import UIKit

/// จอบันทึกเหตุการณ์เต็มจอ คัดลอกทั้งหมดส่งตรวจได้ในแตะเดียว
struct EventLogView: View {
    @ObservedObject private var logger = EventLogger.shared
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if logger.lines.isEmpty {
                        Text("ยังไม่มีเหตุการณ์")
                            .foregroundStyle(Color.secondary)
                    }
                    ForEach(Array(logger.lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding()
            }
            .navigationTitle("บันทึกเหตุการณ์")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("ปิด") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        logger.clear()
                    } label: {
                        Image(systemName: "trash")
                    }
                    Button {
                        UIPasteboard.general.string = logger.allText
                        copied = true
                    } label: {
                        Label(copied ? "คัดลอกแล้ว" : "คัดลอกทั้งหมด", systemImage: "doc.on.doc")
                    }
                }
            }
        }
    }
}

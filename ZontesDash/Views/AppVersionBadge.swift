import SwiftUI

public extension Bundle {
    /// อ่านเลขเวอร์ชันจาก Info.plist (CFBundleShortVersionString)
    var appShortVersion: String {
        infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0"
    }

    /// อ่านเลข Build จาก Info.plist (CFBundleVersion)
    var appBuildNumber: String {
        infoDictionary?["CFBundleVersion"] as? String ?? "0"
    }

    /// รูปแบบพร้อมแสดง เช่น "v2.2 (15)"
    var appVersionDisplay: String {
        "v\(appShortVersion) (\(appBuildNumber))"
    }
}

/// ป้ายแสดงเลขเวอร์ชันขนาดเล็ก ใช้แปะได้ทั้งหน้าแรกและหน้าสำรวจจอ
public struct LegacyAppVersionBadge: View {
    public enum Style {
        case pill      // เหมาะแปะมุมบน/toolbar
        case footer    // เหมาะแปะท้ายหน้าจอ
    }

    private let style: Style

    public init(style: Style = .pill) {
        self.style = style
    }

    public var body: some View {
        switch style {
        case .pill:
            Text(Bundle.main.appVersionDisplay)
                .font(.system(.caption2, design: .monospaced).bold())
                .foregroundColor(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(.tertiarySystemFill))
                .clipShape(Capsule())
        case .footer:
            Text("ZontesDash \(Bundle.main.appVersionDisplay)")
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 6)
        }
    }
}

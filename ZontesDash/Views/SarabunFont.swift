//
//  SarabunFont.swift
//  ZontesDash — ฟอนต์ Sarabun สำหรับใช้งานทั้งแอป (SwiftUI + UIKit)
//

import SwiftUI
import UIKit

enum SarabunWeight {
    case regular
    case medium
    case semibold
    case bold

    public var postScriptName: String {
        switch self {
        case .regular: return "Sarabun-Regular"
        case .medium: return "Sarabun-Medium"
        case .semibold: return "Sarabun-SemiBold"
        case .bold: return "Sarabun-Bold"
        }
    }

    public var fallbackUIWeight: UIFont.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        }
    }
}

extension Font {
    /// ใช้แทน .system(size:weight:) เพื่อให้ทั้งแอปแสดงผลด้วยฟอนต์ Sarabun
    static func sarabun(_ size: CGFloat, weight: SarabunWeight = .regular) -> Font {
        .custom(weight.postScriptName, size: size)
    }
}

extension UIFont {
    /// สำหรับ UIKit / CoreGraphics (เช่น Test Pattern หรือ Canvas)
    static func sarabun(size: CGFloat, weight: SarabunWeight = .regular) -> UIFont {
        UIFont(name: weight.postScriptName, size: size)
            ?? UIFont.systemFont(ofSize: size, weight: weight.fallbackUIWeight)
    }
}

/// Modifier ตั้งค่าฟอนต์เริ่มต้นของทั้งหน้าจอเป็น Sarabun
struct ZontesSarabunAppFontModifier: ViewModifier {
    let baseSize: CGFloat

    public func body(content: Content) -> some View {
        content.font(.sarabun(baseSize, weight: .regular))
    }
}

extension View {
    func zontesSarabunAppFont(baseSize: CGFloat = 16) -> some View {
        modifier(ZontesSarabunAppFontModifier(baseSize: baseSize))
    }
}

/// ตรวจตอนเปิดแอปว่าไฟล์ฟอนต์ Sarabun ลงทะเบียนใน Info.plist / Bundle ครบหรือยัง
enum SarabunFontVerifier {
    public static func missingFontNames() -> [String] {
        let required: [SarabunWeight] = [.regular, .medium, .semibold, .bold]
        return required.compactMap { weight in
            UIFont(name: weight.postScriptName, size: 16) == nil ? weight.postScriptName : nil
        }
    }
}

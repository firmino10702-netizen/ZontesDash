//
//  SarabunFont.swift
//  ZontesDash — ฟอนต์ Sarabun ทั้งแอป + ตัวอ่านเลขเวอร์ชันจาก Bundle.main (ห้ามเขียนเลขตายตัว)
//

import SwiftUI
import UIKit

public enum SarabunWeight {
    case regular, medium, semibold, bold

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

public extension Font {
    static func sarabun(_ size: CGFloat, weight: SarabunWeight = .regular) -> Font {
        .custom(weight.postScriptName, size: size)
    }
}

public extension UIFont {
    static func sarabun(size: CGFloat, weight: SarabunWeight = .regular) -> UIFont {
        UIFont(name: weight.postScriptName, size: size)
            ?? UIFont.systemFont(ofSize: size, weight: weight.fallbackUIWeight)
    }
}

public enum SarabunFontVerifier {
    public static func missingFontNames() -> [String] {
        let weights: [SarabunWeight] = [.regular, .medium, .semibold, .bold]
        return weights.compactMap { w in
            UIFont(name: w.postScriptName, size: 16) == nil ? w.postScriptName : nil
        }
    }
}

// Font for the original-mode SwiftUI overlay menus (Android RpgOverlayUi uses the custom font + the weight option the same way):
// the user's custom TTF/OTF when one is installed, otherwise the system font; "bold" is only honoured when the 글꼴 굵기 option is on.

import SwiftUI
import UIKit
import CoreText
import FarlandCore

enum OrigFont {
    private static func uiStyle(_ s: Font.TextStyle) -> UIFont.TextStyle {
        switch s {
        case .largeTitle: return .largeTitle
        case .title: return .title1
        case .title2: return .title2
        case .title3: return .title3
        case .headline: return .headline
        case .subheadline: return .subheadline
        case .callout: return .callout
        case .footnote: return .footnote
        case .caption: return .caption1
        case .caption2: return .caption2
        default: return .body
        }
    }

    static func make(_ style: Font.TextStyle, bold: Bool = false) -> Font {
        let size = UIFont.preferredFont(forTextStyle: uiStyle(style)).pointSize
        let wantBold = bold && FontPrefs.bold
        if let custom = FontPrefs.customFont {
            let base = CTFontCreateWithGraphicsFont(custom, size, nil, nil)
            if wantBold, let b = CTFontCreateCopyWithSymbolicTraits(base, size, nil, .traitBold, .traitBold) { return Font(b) }
            return Font(base)
        }
        return .system(size: size, weight: wantBold ? .bold : .regular)
    }
}

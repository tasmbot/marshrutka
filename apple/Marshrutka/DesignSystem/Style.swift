import SwiftUI

struct Palette {
    let scheme: ColorScheme
    private var dark: Bool { scheme == .dark }
    var canvas: Color { dark ? Color(rgb: 0x141715) : Color(rgb: 0xf3f6f1) }
    var card: Color { dark ? Color(rgb: 0x222923) : .white }
    var accent: Color { dark ? Color(rgb: 0xbaf5a5) : Color(rgb: 0x215b32) }
    var onAccent: Color { dark ? Color(rgb: 0x122413) : .white }
}

extension Color {
    init(rgb: Int) {
        self.init(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}

extension View {
    func sheetSize() -> some View {
        #if os(macOS)
        frame(minWidth: 530, idealWidth: 640, minHeight: 540, idealHeight: 680)
        #else
        self
        #endif
    }
    func entryStyle() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never).autocorrectionDisabled()
        #else
        self
        #endif
    }
}
struct MessageRow: View {
    var text: String
    var icon = "info.circle"
    var body: some View {
        Label(text, systemImage: icon)
            .font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

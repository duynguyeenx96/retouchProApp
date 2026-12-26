import SwiftUI

/// The app's settings: the window behind ⌘, on the Mac, a sheet on the iPhone.
public struct SettingsView: View {
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.dark

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RPSectionLabel(title: "Giao diện", size: 11)
            HStack(spacing: 8) {
                ForEach(AppAppearance.allCases, id: \.self) { choice in
                    let isOn = appearance == choice
                    let shape = RoundedRectangle(cornerRadius: 8)
                    Button {
                        appearance = choice
                    } label: {
                        Text(choice.title)
                            .font(RPTheme.text(13, weight: isOn ? .semibold : .regular))
                            .foregroundStyle(isOn ? RPTheme.textPrimary : RPTheme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .rpSelected(isOn, in: shape, idle: RPTheme.fillNeutralSoft)
                            .contentShape(shape)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? [.isSelected] : [])
                }
            }
            Text(
                "Xám là kiểu giống Lightroom: nền quanh ảnh là xám trung tính nên nhìn độ sáng và màu của ảnh chuẩn hơn nền đen. Theo máy thì app đổi giữa Đen và Sáng cùng với máy."
            )
            .font(RPTheme.text(11.5))
            .foregroundStyle(RPTheme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        #if os(macOS)
            .frame(width: 400)
        #else
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, 8)
        #endif
        .background(RPTheme.sheet)
        .tint(RPTheme.accent)
        .followsAppAppearance()
    }
}

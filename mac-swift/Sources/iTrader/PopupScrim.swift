import SwiftUI

/// 所有自绘弹窗 / 浮层共用的遮罩变暗色：深色 0.45 / 浅色 0.2（对齐入口弹窗原 dialogMask）。
enum PopupScrim {
    static func color(_ scheme: ColorScheme) -> Color {
        Color.black.opacity(scheme == .dark ? 0.45 : 0.2)
    }
}

/// 点空白处关闭的遮罩按钮：盖在浮层卡片下方，用 Button 而不是 onTapGesture，
/// 以免被 ScrollView 吞掉手势。卡片自身吃掉点击，不穿透到遮罩。
struct PopupScrimButton: View {
    let onClose: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button { onClose() } label: {
            PopupScrim.color(scheme)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

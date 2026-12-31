import SwiftUI

/// 所有自绘弹窗 / 浮层共用的遮罩：全透明，只起拦截下层点击的作用（不压暗画面）。
/// 对齐服务端 0.4.121 起的交易明细浮层遮罩口径。
enum PopupScrim {
    static func color(_ scheme: ColorScheme) -> Color {
        Color.black.opacity(0.0001)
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

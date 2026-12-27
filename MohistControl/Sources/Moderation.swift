import SwiftUI

struct ModerationReasonField: View {
    @Binding var reason: String
    private static let choices = ["破坏建筑", "恶意 PVP", "刷物品 / 作弊", "辱骂骚扰", "挂机", "违反服务器规则"]

    // One console command per line, including when the user pastes a multiline reason.
    static func clean(_ raw: String) -> String {
        let text = raw.components(separatedBy: .controlCharacters.union(.newlines))
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "未说明原因" : text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            TextField("输入原因，或选择常用原因", text: $reason)
                .textFieldStyle(.plain).font(.system(size: 12)).valueField()
                .accessibilityLabel("原因")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 3), spacing: 6) {
                ForEach(Self.choices, id: \.self) { choice in
                    Button(choice) { reason = choice }
                        .buttonStyle(ChoiceStyle(selected: reason == choice))
                        .accessibilityAddTraits(reason == choice ? .isSelected : [])
                }
            }
        }
    }
}

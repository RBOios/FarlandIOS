// Android v1.0.39 FaceLayoutDialog: edit virtual/physical face-button orders as a draft;
// nothing applies until 저장. Positions are below/right/left/above; letters name functions
// (A 확인, B 취소, X 유닛, Y 지도). Physical pads are matched by position, not printed label.

import SwiftUI
import FarlandCore

struct FaceLayoutSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var virtual: String
    @State private var physical: String
    let onSave: (String, String) -> Void

    init(virtual: String, physical: String, onSave: @escaping (String, String) -> Void) {
        _virtual = State(initialValue: FaceLayout.valid(virtual, xbox: false))
        _physical = State(initialValue: FaceLayout.valid(physical, xbox: false))
        self.onSave = onSave
    }

    var body: some View {
        NavigationView {
            Form {
                section(title: "가상패드", order: $virtual, physical: false)
                section(title: "물리패드", order: $physical, physical: true)
                Section {
                    Text("물리패드는 인쇄된 글자가 아니라 버튼 위치(아래·오른쪽·왼쪽·위) 기준으로 맞춰요. 위치를 누르면 그 자리에 둘 기능을 고를 수 있고, 기존 기능과 서로 맞바꿔요.")
                        .font(.footnote).foregroundColor(.secondary)
                }
            }
            .navigationTitle("패드 버튼 배열")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") { onSave(virtual, physical); dismiss() }
                }
            }
        }
    }

    private func section(title: String, order: Binding<String>, physical: Bool) -> some View {
        Section(header: Text("\(title) · \(FaceLayout.name(order.wrappedValue))")) {
            HStack {
                Button("닌텐도") { order.wrappedValue = FaceLayout.nintendo }
                Spacer()
                Button("Xbox") { order.wrappedValue = FaceLayout.xbox }
            }
            ForEach(0..<4, id: \.self) { pos in
                Menu {
                    ForEach(Array("ABXY"), id: \.self) { letter in
                        Button(label(letter)) {
                            order.wrappedValue = FaceLayout.swap(order.wrappedValue, position: pos, action: letter)
                        }
                    }
                } label: {
                    HStack {
                        Text(rowTitle(pos, order.wrappedValue, physical: physical)).foregroundColor(.primary)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    private func label(_ letter: Character) -> String {
        switch letter {
        case "A": return "A 확인"
        case "B": return "B 취소"
        case "X": return "X 유닛"
        default: return "Y 지도"
        }
    }

    private func rowTitle(_ pos: Int, _ order: String, physical: Bool) -> String {
        let letter = FaceLayout.action(at: pos, in: order)
        let reported = Array("ABXY")[pos]
        return physical
            ? "\(FaceLayout.positionNames[pos]) (\(reported)) → \(label(letter))"
            : "\(FaceLayout.positionNames[pos]) → \(label(letter))"
    }
}

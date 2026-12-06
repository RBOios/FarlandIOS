// Log viewer / exporter (Documents/logs). Reachable from the launcher ("실행 로그 보기") and from the original player's
// "실행 중단" screen ("로그 공유").

import SwiftUI
import UIKit
import FarlandCore

struct ShareItems: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

private func formatSize(_ n: Int) -> String {
    n >= 1_048_576 ? String(format: "%.1fMB", Double(n) / 1_048_576) : n >= 1024 ? String(format: "%.1fKB", Double(n) / 1024) : "\(n)B"
}

private func formatDate(_ d: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "M/d HH:mm:ss"
    return f.string(from: d)
}

struct LogsSheet: View {
    @Binding var isPresented: Bool
    @State private var files: [FtLog.LogFile] = []
    @State private var share: ShareItems?
    @State private var confirmDelete = false

    var body: some View {
        NavigationView {
            Group {
                if files.isEmpty {
                    VStack(spacing: 10) {
                        Text("아직 로그가 없어요").font(.headline)
                        Text("게임을 시작하면 \u{201C}리마스터 / 원본\u{201D} 실행마다 로그 파일이 하나씩 만들어져요.\n문제가 생기면 이 화면에서 최신 로그를 공유해 주세요.")
                            .font(.footnote).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }.padding()
                } else {
                    List(files) { f in
                        NavigationLink(destination: LogTextView(file: f)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.name).font(.system(size: 13, weight: .semibold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.7)
                                Text("\(formatDate(f.modified)) · \(formatSize(f.size))").font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("실행 로그")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("닫기") { isPresented = false } }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button("전체 공유") { share = ShareItems(items: files.map { $0.url }) }.disabled(files.isEmpty)
                    Button("삭제") { confirmDelete = true }.disabled(files.isEmpty)
                }
            }
            .alert(isPresented: $confirmDelete) {
                Alert(title: Text("로그를 모두 삭제할까요?"), message: Text("지금 실행 중인 세션의 로그는 남겨요."),
                      primaryButton: .destructive(Text("삭제")) {
                          FtLog.deleteAll(in: GameHost.logsDirectory, except: FtLog.shared.currentURL)
                          files = FtLog.list(in: GameHost.logsDirectory)
                      }, secondaryButton: .cancel(Text("취소")))
            }
            .sheet(item: $share) { ShareSheet(items: $0.items) }
        }
        .onAppear { files = FtLog.list(in: GameHost.logsDirectory) }
    }
}

struct LogTextView: View {
    let file: FtLog.LogFile
    @State private var text = ""
    @State private var share: ShareItems?

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "(비어 있음)" : text)
                .font(.system(size: 10.5, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        }
        .navigationTitle(file.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button("복사") { UIPasteboard.general.string = text }
                Button("공유") { share = ShareItems(items: [file.url]) }
            }
        }
        .sheet(item: $share) { ShareSheet(items: $0.items) }
        .onAppear { text = FtLog.tail(file.url) }
    }
}

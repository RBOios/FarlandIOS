// Launcher screen — port of the Unified Android app's MainActivity.buildLauncherUi (v1.0.3).
//
//   header (title, subtitle, 3 control-mode tabs) -> gold rule -> scrolling body:
//   two game cards (side by side when wide, stacked on phones) -> 3 option pills -> 3 option pills (the last one opens 공통 설정).
//
// Dimensions and ARGB values are the ones in the Java (dp -> pt, sp -> pt). Colours are written as the Java ints on purpose
// so they can be checked against the decompile one by one.
// iOS differences: "◆ 원본 시작" runs the native player (FarlandOrig, App/Orig); ZIPs are read in place (nothing is
// extracted), so there is no "busy" state.

import SwiftUI
import UniformTypeIdentifiers
import FarlandCore

extension Color {
    /// Java `int` ARGB (as printed by jadx) -> Color.
    init(argb v: Int32) {
        let u = UInt32(bitPattern: v)
        self.init(.sRGB, red: Double((u >> 16) & 255) / 255, green: Double((u >> 8) & 255) / 255,
                  blue: Double(u & 255) / 255, opacity: Double(u >> 24) / 255)
    }
}

private enum LC {
    static let rootBg = Color(argb: -16117728)
    static let headerBg = Color(argb: -15722192)
    static let gold = Color(argb: -533628)
    static let goldMid = Color(argb: -2842042)
    static let ivory = Color(argb: -132107)
    static let muted = Color(argb: -4664075)
    static let rowBorder = Color(argb: -9788184)
    static let winTop = Color(argb: -14921058)
    static let winBot = Color(argb: -16047794)
}

private struct RpgBox: ViewModifier {
    let colors: [Color]
    let radius: CGFloat
    let stroke: Color
    let lineWidth: CGFloat
    func body(content: Content) -> some View {
        content
            .background(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(stroke, lineWidth: lineWidth))
    }
}

private extension View {
    func rpgBox(_ colors: [Int32], radius: CGFloat, stroke: Color, lineWidth: CGFloat) -> some View {
        modifier(RpgBox(colors: colors.map { Color(argb: $0) }, radius: radius, stroke: stroke, lineWidth: lineWidth))
    }
}

/// Button that keeps the gradient look and dims a little while pressed (Android's ripple).
private struct RpgPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.78 : 1.0)
    }
}

struct LauncherView: View {
    @ObservedObject var host: GameHost
    let appVersion: String
    let onDiagnose: (GameVfs.GameVersion) -> Void
    @State private var showSettings = false
    @State private var showFaces = false
    @State private var showLogs = false
    @State private var importChoice = false
    @State private var importVersion: GameVfs.GameVersion = .ft1
    @State private var showImporter = false

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height || geo.size.width >= 600
            VStack(spacing: 0) {
                header
                Rectangle().fill(LC.gold).frame(height: 2)
                ScrollView {
                    VStack(spacing: 0) {
                        content(wide: wide)
                            .frame(width: min(wide ? 960 : 540, max(300, geo.size.width - 24)))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(EdgeInsets(top: 12, leading: 12, bottom: 16, trailing: 12))
                }
            }
            .background(LC.rootBg.ignoresSafeArea())
        }
        .background(LC.rootBg.ignoresSafeArea())
        .sheet(isPresented: $showSettings) { SettingsSheet(host: host, isPresented: $showSettings) }
        .sheet(isPresented: $showFaces) {
            FaceLayoutSheet(virtual: host.settings.virtualFace, physical: host.settings.physicalFace) { v, p in
                host.applyFaces(virtual: v, physical: p)
            }
        }
        .sheet(isPresented: $showLogs) { LogsSheet(isPresented: $showLogs) }
        .confirmationDialog("이전 세이브 가져오기", isPresented: $importChoice, titleVisibility: .visible) {
            Button("파랜드 택틱스 1") { importVersion = .ft1; showImporter = true }
            Button("파랜드 택틱스 2") { importVersion = .ft2; showImporter = true }
            Button("취소", role: .cancel) {}
        } message: {
            Text("SAVE00.DAT~SAVE29.DAT / .ftstate 파일 또는 SAVE 폴더를 선택하세요. 리마스터와 원본 양쪽에 반영돼요.")
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data, .folder], allowsMultipleSelection: true) { res in
            guard case .success(let urls) = res, !urls.isEmpty else { return }
            let v = importVersion
            DispatchQueue.global(qos: .userInitiated).async {
                let r = SaveImporter.importSaves(v, from: urls)
                DispatchQueue.main.async { host.notice = r.summary }
            }
        }
        .alert(item: Binding(get: { host.notice.map(LauncherNotice.init) }, set: { _ in host.notice = nil })) { n in
            Alert(title: Text(n.text), dismissButton: .default(Text("확인")))
        }
    }

    // MARK: header

    private var header: some View {
        VStack(spacing: 0) {
            Text("FARLAND TACTICS 1 & 2")
                .font(.system(size: 20.5, weight: .bold)).foregroundColor(LC.gold)
            Text("리마스터 · 원본 바이너리 통합 실행기")
                .font(.system(size: 11.5)).foregroundColor(LC.muted)
                .padding(.top, 2).padding(.bottom, 8)
            HStack(spacing: 6) {
                tab("가상패드 모드", host.settings.controlMode == 0, width: 112) { host.mutate { $0.controlMode = 0 } }
                tab("직접 터치", host.settings.controlMode == 1, width: 96) { host.mutate { $0.controlMode = 1 } }
                tab("터치패드", host.settings.controlMode == 2, width: 92) { host.mutate { $0.controlMode = 2 } }
            }
        }
        .padding(EdgeInsets(top: 12, leading: 12, bottom: 10, trailing: 12))
        .frame(maxWidth: .infinity)
        .background(LC.headerBg.ignoresSafeArea(edges: .top))
    }

    private func tab(_ title: String, _ selected: Bool, width: CGFloat? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.8, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                .foregroundColor(selected ? LC.gold : LC.ivory)
                .padding(.horizontal, 4)
                .frame(width: width, height: width == nil ? 38 : 35)
                .frame(maxWidth: width == nil ? .infinity : nil)
                .rpgBox(selected ? [-13926682, -15316322] : [-15121014, -15915436], radius: 8,
                        stroke: selected ? LC.gold : LC.goldMid, lineWidth: selected ? 2 : 1)
        }
        .buttonStyle(RpgPress())
    }

    // MARK: body

    @ViewBuilder
    private func content(wide: Bool) -> some View {
        let s = host.settings
        VStack(spacing: 0) {
            if wide {
                HStack(alignment: .top, spacing: 12) {
                    card(.ft1).frame(maxWidth: .infinity)
                    card(.ft2).frame(maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 12) {
                    card(.ft1)
                    card(.ft2)
                }
            }
            Spacer().frame(height: 12)
            HStack(spacing: 6) {
                tab("음성: " + (s.voiceMode ? "ON" : "OFF"), s.voiceMode) { host.mutate { $0.voiceMode.toggle() } }
                tab("패드: " + s.faceSummary, false) { showFaces = true }
                tab("FT1 하드: " + (s.hardModeFt1 ? "ON" : "OFF"), s.hardModeFt1) { host.mutate { $0.hardModeFt1.toggle() } }
            }
            Spacer().frame(height: 7)
            HStack(spacing: 6) {
                tab("FT2 뉴데이터: " + (s.newDataFt2 ? "ON" : "OFF"), s.newDataFt2) { host.mutate { $0.newDataFt2.toggle() } }
                tab("원본 디버그: " + (s.debugMode ? "ON" : "OFF"), s.debugMode) { host.mutate { $0.debugMode.toggle() } }
                tab("공통 설정 ⚙", true) { showSettings = true }
            }
            Spacer().frame(height: 7)
            HStack(spacing: 6) {
                tab("적 상세정보 도트 확대: " + (s.unitSpriteZoom ? "ON" : "OFF(원본)"), s.unitSpriteZoom) { host.mutate { $0.unitSpriteZoom.toggle() } }
            }
            footer.padding(.top, 14)
        }
    }

    /// Not in the Android launcher: the self-check that the old iOS launcher had, kept as a quiet text row.
    private var footer: some View {
        VStack(spacing: 4) {
            HStack(spacing: 18) {
                Button("FT1 데이터 점검") { onDiagnose(.ft1) }.disabled(!host.hasSource(.ft1))
                Button("FT2 데이터 점검") { onDiagnose(.ft2) }.disabled(!host.hasSource(.ft2))
                Button("실행 로그 보기") { showLogs = true }
                Button("이전 세이브 가져오기") { importChoice = true }
            }
            .font(.system(size: 11.5)).foregroundColor(LC.muted)
            Text("Files 앱의 \u{201C}파랜드 택틱스\u{201D} 폴더에 게임 ZIP을 넣어 두면 자동으로 찾아요.")
                .font(.system(size: 10.5)).foregroundColor(LC.muted.opacity(0.8)).multilineTextAlignment(.center)
            Text(appVersion).font(.system(size: 10)).foregroundColor(LC.muted.opacity(0.6))
        }
    }

    // MARK: game card (MainActivity.makeGameCard)

    private func card(_ v: GameVfs.GameVersion) -> some View {
        let ft2 = v == .ft2
        let status = host.sourceStatus(v)
        let ready = status.kind != .none
        return VStack(alignment: .leading, spacing: 0) {
            // title block
            HStack(spacing: 10) {
                Image(ft2 ? "ft2_exe_icon" : "ft1_exe_icon")
                    .resizable().interpolation(.none).aspectRatio(contentMode: .fit)
                    .frame(width: 36, height: 36).padding(3)
                    .rpgBox(ft2 ? [-9741670, -13425062] : [-13931096, -15452834], radius: 7, stroke: LC.gold, lineWidth: 2)
                VStack(alignment: .leading, spacing: 0) {
                    Text(ft2 ? "파랜드 택틱스 2" : "파랜드 택틱스 1")
                        .font(.system(size: 17, weight: .bold)).foregroundColor(LC.gold)
                    Text(ft2 ? "Farland Saga: 시간의 이정표" : "Farland Saga: 영원의 유대")
                        .font(.system(size: 11.5)).foregroundColor(LC.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(EdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10))
            .frame(maxWidth: .infinity, alignment: .leading)
            .rpgBox([ft2 ? -11581840 : -13807253, -15061428], radius: 7, stroke: Color(argb: -1140856408), lineWidth: 1)

            Spacer().frame(height: 8)
            // status badge
            VStack(alignment: .leading, spacing: 0) {
                Text(status.headline).font(.system(size: 12.5, weight: .bold)).foregroundColor(status.headlineColor)
                Text(status.detail ?? (ft2 ? "FT2.EXE" : "FT.EXE") + " 폴더 또는 ZIP 선택")
                    .font(.system(size: 11)).foregroundColor(LC.ivory).lineLimit(1).truncationMode(.middle)
            }
            .padding(EdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 10))
            .frame(maxWidth: .infinity, alignment: .leading)
            .rpgBox(ready ? [-15054285, -15584220] : [-11722712, -13233126], radius: 7,
                    stroke: Color(argb: ready ? -11081096 : -37254), lineWidth: 1)

            Spacer().frame(height: 8)
            HStack(spacing: 8) {
                pickButton("폴더 선택") { host.pickFolder(v) }
                pickButton("ZIP 선택") { host.pickZip(v) }
            }
            Spacer().frame(height: 9)
            HStack(spacing: 8) {
                startButton("★ 리마스터 시작", colors: [-14710168, -15838399], enabled: ready) { host.start(v) }
                startButton("◆ 원본 시작", colors: [-13794586, -15250016], enabled: ready) { host.startOriginal(v) }
            }
        }
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 12, trailing: 12))
        .rpgBox([-14921058, -16047794], radius: 9, stroke: LC.gold, lineWidth: 2)
    }

    private func pickButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12.5, weight: .bold)).foregroundColor(LC.ivory)
                .frame(maxWidth: .infinity).frame(height: 38)
                .rpgBox([-14857582, -15783074], radius: 8, stroke: LC.rowBorder, lineWidth: 1)
        }
        .buttonStyle(RpgPress())
    }

    private func startButton(_ title: String, colors: [Int32], enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 14, weight: .bold)).foregroundColor(LC.gold).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity).frame(height: 48)
                .rpgBox(colors, radius: 8, stroke: LC.gold, lineWidth: 2)
        }
        .buttonStyle(RpgPress())
        .disabled(!enabled)
        .opacity(enabled ? 1.0 : 0.45)
    }
}

private struct LauncherNotice: Identifiable {
    let text: String
    var id: String { text }
}

// MARK: - 공통 설정 (MainActivity.showSettingsDialog)

struct SettingsSheet: View {
    @ObservedObject var host: GameHost
    @Binding var isPresented: Bool
    @State private var showFontPicker = false
    @State private var showFaces = false
    @State private var fontName: String? = CustomFontManager.activeName
    @State private var fontMessage: String? = nil

    private typealias Row = (title: String, change: (inout LauncherSettings) -> Void)

    /// One row per Java dialog item, in the same order. Built with append() so the type checker stays fast.
    private var rows: [Row] {
        let s = host.settings
        var r: [Row] = []
        r.append(("조작 모드: " + s.controlModeName, { $0.cycleControlMode() }))
        r.append(("패드 배열: " + s.faceSummary + " · 버튼 지정 ▶", { _ in }))
        r.append(("가상패드 크기: " + percent(s.padScale), { $0.cyclePadScale() }))
        r.append(("가상패드 투명도: " + percent(s.padOpacity), { $0.cyclePadOpacity() }))
        r.append(("마우스 감도 (원본): " + s.sensitivityName, { $0.cycleMouseSensitivity() }))
        r.append(("R2 배속 동작: " + (s.r2HoldMode ? "누르는 동안 가속 (홀드)" : "누를 때마다 토글"), { $0.toggleR2Mode() }))
        r.append(("R2 가속 배율: " + String(s.r2Speed) + "x", { $0.cycleR2Speed() }))
        r.append(("상시 고정 배속: " + s.fixedSpeedName, { $0.cycleFixedSpeed() }))
        r.append(("화면 선명도: " + (s.crispPixels ? "칼픽셀 (선명, 기본)" : "부드럽게 (보간)"), { $0.crispPixels.toggle() }))
        r.append(("화면 비율: " + s.zoomModeName, { $0.cycleZoomMode() }))
        r.append(("화면 방향: " + s.screenOrientationName, { $0.cycleScreenOrientation() }))
        r.append(("글꼴 굵기: " + (s.fontBold ? "굵게 (볼드)" : "보통 (기본)"), { $0.fontBold.toggle() }))
        r.append(("진동(햅틱): " + s.hapticName, { $0.cycleHaptic() }))
        r.append(("배경음악(BGM): " + (s.bgmEnabled ? "켜짐" : "꺼짐"), { $0.bgmEnabled.toggle() }))
        r.append(("원본 BGM 볼륨: " + String(s.bgmVolumePct) + "%", { $0.cycleBgmVolume() }))
        r.append(("효과음·음성(SFX/Voice): " + (s.sfxEnabled ? "켜짐" : "꺼짐"), { $0.sfxEnabled.toggle() }))
        return r
    }

    // MARK: 글꼴 (Android v1.0.11 CustomFontManager): TTF/OTF 글꼴 파일 선택 / 기본 폰트로 복원

    private var fontSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(LC.rowBorder.opacity(0.35)).frame(height: 1)
            Text("글꼴 (TTF/OTF)").font(.system(size: 13, weight: .bold)).foregroundColor(LC.gold)
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 2)
            Text("현재: " + (fontName ?? "기본 폰트 (원본 갈무리 / 리마스터 기본)"))
                .font(.system(size: 14)).foregroundColor(LC.ivory)
                .padding(.horizontal, 16).padding(.vertical, 6)
            Button { showFontPicker = true } label: {
                Text("글꼴 파일 선택…").font(.system(size: 15)).foregroundColor(LC.ivory)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 13)
            }
            .buttonStyle(RpgPress())
            Rectangle().fill(LC.rowBorder.opacity(0.35)).frame(height: 1)
            Button {
                CustomFontManager.reset()
                fontName = nil
                fontMessage = "기본 폰트로 되돌렸어요."
            } label: {
                Text("기본 폰트로 복원").font(.system(size: 15)).foregroundColor(LC.ivory)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 13)
            }
            .buttonStyle(RpgPress())
            if let m = fontMessage {
                Text(m).font(.system(size: 12)).foregroundColor(LC.muted)
                    .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 4)
            }
            Text("새 글꼴은 다음 장면부터 적용돼요. 원본 모드는 게임을 다시 시작하면 완전히 바뀝니다.")
                .font(.system(size: 11)).foregroundColor(LC.muted.opacity(0.8))
                .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 10)
        }
    }

    private func percent(_ v: Float) -> String { String(Int((v * 100).rounded())) + "%" }

    // MARK: 볼륨 (iOS 추가): BGM / 효과음 / 음성 을 따로 조절

    private var volumeSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(LC.rowBorder.opacity(0.35)).frame(height: 1)
            Text("소리 크기").font(.system(size: 13, weight: .bold)).foregroundColor(LC.gold)
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 2)
            levelRow("BGM 볼륨", \.bgmLevel)
            levelRow("효과음 볼륨", \.sfxLevel)
            levelRow("음성 볼륨", \.voiceLevel)
            Text("ON/OFF 와 별개로 크기만 조절해요. MIDI 음원은 크기 조절이 되지 않아요.")
                .font(.system(size: 11)).foregroundColor(LC.muted.opacity(0.8))
                .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 10)
        }
    }

    private func levelRow(_ title: String, _ key: WritableKeyPath<LauncherSettings, Int>) -> some View {
        let value = Binding<Double>(
            get: { Double(host.settings[keyPath: key]) },
            set: { v in host.mutate { $0[keyPath: key] = Int((v / 5).rounded()) * 5 } })
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.system(size: 15)).foregroundColor(LC.ivory)
                Spacer()
                Text(GameConfig.levelName(host.settings[keyPath: key]))
                    .font(.system(size: 14, weight: .bold)).foregroundColor(LC.gold)
            }
            Slider(value: value, in: 0...100, step: 5).accentColor(Color(argb: -533628))
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
    }

    var body: some View {
        let list = rows
        ZStack {
            Color(argb: -16117728).ignoresSafeArea()
            VStack(spacing: 0) {
                Text("◆ 공통 설정 (리마스터 · 원본 동기화)")
                    .font(.system(size: 17, weight: .bold)).foregroundColor(LC.gold)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(0..<list.count, id: \.self) { i in
                            Button { if i == 1 { showFaces = true } else { host.mutate(list[i].change) } } label: {
                                Text(list[i].title).font(.system(size: 15)).foregroundColor(LC.ivory)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 16).padding(.vertical, 13)
                            }
                            .buttonStyle(RpgPress())
                            if i < list.count - 1 { Rectangle().fill(LC.rowBorder.opacity(0.35)).frame(height: 1) }
                        }
                        volumeSection
                        fontSection
                    }
                }
                HStack {
                    Spacer()
                    Button("완료") { isPresented = false }
                        .font(.system(size: 15, weight: .bold)).foregroundColor(LC.muted).padding(16)
                }
            }
            .rpgBox([-14921058, -16047794], radius: 10, stroke: LC.gold, lineWidth: 2)
            .padding(14)
        }
        .sheet(isPresented: $showFaces) {
            FaceLayoutSheet(virtual: host.settings.virtualFace, physical: host.settings.physicalFace) { v, p in
                host.applyFaces(virtual: v, physical: p)
            }
        }
        .fileImporter(isPresented: $showFontPicker, allowedContentTypes: [.font, .data], allowsMultipleSelection: false) { res in
            guard case .success(let urls) = res, let url = urls.first else { return }
            do {
                let name = try CustomFontManager.install(from: url)
                fontName = name
                fontMessage = "글꼴을 적용했어요: " + name
            } catch {
                fontMessage = error.localizedDescription
            }
        }
    }
}

/// What the badge on a game card shows (MainActivity.styleStatusBadge).
struct LauncherSourceStatus {
    enum Kind { case none, folder, zip }
    var kind: Kind
    var headline: String
    var headlineColor: Color
    var detail: String?

    static func make(_ kind: Kind, path: String, voicePack: Bool) -> LauncherSourceStatus {
        let url = URL(fileURLWithPath: path)
        let detail = "\(url.lastPathComponent)  (\(url.deletingLastPathComponent().path))"
        switch kind {
        case .folder:
            return LauncherSourceStatus(kind: .folder,
                                        headline: voicePack ? "공용 데이터 준비 완료 · 음성팩 확인" : "공용 데이터 준비 완료",
                                        headlineColor: Color(argb: -10030454), detail: detail)
        case .zip:
            return LauncherSourceStatus(kind: .zip, headline: "ZIP 인식됨 (압축 해제 없이 바로 실행)",
                                        headlineColor: Color(argb: -8062), detail: detail)
        case .none:
            return LauncherSourceStatus(kind: .none, headline: "외부 데이터 필요 (앱 미포함)",
                                        headlineColor: Color(argb: -23131), detail: nil)
        }
    }
}

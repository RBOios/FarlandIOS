// ◆ 원본 시작 — screen: frame view + touch input (Java EmuSurfaceView), system menu and the modal UIs (Java RpgOverlayUi).

import SwiftUI
import UIKit
import FarlandCore

// MARK: - frame view + touch

final class OrigEmuView: UIView {
    private let runner: OrigRunner
    private var link: CADisplayLink?
    private var pixels = [UInt8](repeating: 0, count: 640 * 480 * 4)
    private let content = CALayer()
    private var viewport = CGRect.zero

    // touch state
    private var touchStart = CGPoint.zero
    private var touchStartTime: TimeInterval = 0
    private var lastPoint = CGPoint.zero
    private var moved = false
    private var maxTouches = 0
    private var consumed = false
    private var lastTap: (pos: (Int, Int), time: TimeInterval)? = nil
    private var panRemainderX = 0.0
    private var panRemainderY = 0.0
    private var longPress: DispatchWorkItem?

    init(runner: OrigRunner) {
        self.runner = runner
        super.init(frame: .zero)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        content.magnificationFilter = runner.settings.crispPixels ? .nearest : .linear
        content.minificationFilter = .linear
        content.isOpaque = true
        layer.addSublayer(content)
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFramesPerSecond = 60
        l.add(to: .main, forMode: .common)
        link = l
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit { link?.invalidate() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        let fit = min(b.width / 640, b.height / 480)
        let fill = max(b.width / 640, b.height / 480)
        let w: CGFloat, h: CGFloat
        switch runner.settings.zoomMode {
        case 2: w = b.width; h = b.height
        case 1: w = 640 * fill; h = 480 * fill
        default: w = 640 * fit; h = 480 * fit
        }
        viewport = CGRect(x: (b.width - w) / 2, y: (b.height - h) / 2, width: w, height: h)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.frame = viewport
        CATransaction.commit()
    }

    @objc private func tick() {
        guard runner.phase == .running else { return }
        let ok = pixels.withUnsafeMutableBufferPointer { runner.copyFrame(into: $0.baseAddress!) }
        guard ok else { return }
        let image: CGImage? = pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: 640, height: 480, bitsPerComponent: 8, bytesPerRow: 640 * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            return ctx.makeImage()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.contents = image
        CATransaction.commit()
    }

    private func toGame(_ p: CGPoint) -> (Int, Int) {
        guard viewport.width > 0, viewport.height > 0 else { return (0, 0) }
        let x = (p.x - viewport.minX) / viewport.width * 640
        let y = (p.y - viewport.minY) / viewport.height * 480
        return (max(0, min(639, Int(x))), max(0, min(479, Int(y))))
    }

    private var touchpad: Bool { runner.settings.controlMode == 2 }
    /// Virtual-pad mode: the pad overlay owns button/stick touches; touches elsewhere only pan
    /// the map on drag and tap through during nested modals (Java EmuSurfaceView pad branch).
    private var padMode: Bool { runner.showsVirtualPad }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard runner.phase == .running, !runner.menuOpen else { return }
        let all = event?.allTouches?.count ?? touches.count
        maxTouches = max(maxTouches, all)
        guard let t = touches.first else { return }
        let p = t.location(in: self)
        if all == 1 {
            touchStart = p; lastPoint = p; moved = false; consumed = false
            panRemainderX = 0; panRemainderY = 0
            touchStartTime = t.timestamp
            if !touchpad && !padMode { let g = toGame(p); runner.pointerMove(g.0, g.1) }
            if !padMode { scheduleLongPress() }
        } else {
            longPress?.cancel()
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard runner.phase == .running, !runner.menuOpen, maxTouches == 1, let t = touches.first else { return }
        let p = t.location(in: self)
        if hypot(p.x - touchStart.x, p.y - touchStart.y) > 18 { moved = true; longPress?.cancel() }
        if touchpad {
            let dx = p.x - lastPoint.x, dy = p.y - lastPoint.y
            let dt = max(0.004, t.timestamp - max(0, t.timestamp - 0.016))
            let speed = hypot(dx, dy) / dt
            let accel = 1 + min(1.15, Double(speed) / 1500)
            let base = (640 / max(1, Double(viewport.width))) * 1.45 * Double(runner.settings.mouseSensitivity)
            let c = runner.cursor
            let nx = max(0, min(639, Double(c.0) + Double(dx) * base * accel))
            let ny = max(0, min(479, Double(c.1) + Double(dy) * base * accel))
            runner.pointerMove(Int(nx), Int(ny))
        } else if moved {
            // Android v1.0.11: in direct-touch mode a drag scrolls the map (a short tap still clicks the tile).
            // Virtual-pad mode pans too, 1.25x faster (Java pad branch).
            consumed = true
            let scale = (640 / max(1, Double(viewport.width))) * (padMode ? 1.25 : 1.0)
            panRemainderX += -Double(p.x - lastPoint.x) * scale
            panRemainderY += -Double(p.y - lastPoint.y) * scale
            let ix = Int(panRemainderX.rounded(.towardZero)), iy = Int(panRemainderY.rounded(.towardZero))
            panRemainderX -= Double(ix); panRemainderY -= Double(iy)
            runner.panCamera(ix, iy)
        } else if !padMode {
            let g = toGame(p)
            runner.pointerMove(g.0, g.1)
        }
        lastPoint = p
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        longPress?.cancel()
        let remaining = (event?.allTouches ?? []).filter { $0.phase != .ended && $0.phase != .cancelled }.count
        guard remaining == 0 else { return }
        defer { maxTouches = 0 }
        guard runner.phase == .running, !runner.menuOpen, let t = touches.first else { return }
        if padMode {
            // Pad mode: a plain tap only clicks through during nested banners/modals (Java inStepFrame).
            if maxTouches == 1 && !moved && runner.inModal {
                let g = toGame(t.location(in: self))
                runner.click(g.0, g.1)
            }
            return
        }
        let dur = t.timestamp - touchStartTime
        if maxTouches >= 2 {
            if dur < 0.5 {
                // Android v1.0.15: in direct touch, tap a unit and then tap with two fingers within 4 s -> right-click THAT unit
                // (its command menu / magic), otherwise where the first finger landed — never where the last finger lifted.
                var g = touchpad ? runner.cursor : toGame(touchStart)
                if !touchpad, let tap = lastTap, t.timestamp - tap.time < 4.0 { g = tap.pos }
                if !touchpad { runner.pointerMove(g.0, g.1) }
                runner.click(g.0, g.1, button: 1)
                lastTap = nil
            }
            return
        }
        if consumed { return }
        if touchpad {
            if dur < 0.3 && !moved { let c = runner.cursor; runner.click(c.0, c.1) }
        } else {
            let g = toGame(t.location(in: self))
            runner.click(g.0, g.1)
            lastTap = (g, t.timestamp)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        longPress?.cancel()
        maxTouches = 0
    }

    private func scheduleLongPress() {
        longPress?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, !self.moved, self.maxTouches == 1 else { return }
            self.consumed = true
            let g = self.touchpad ? self.runner.cursor : self.toGame(self.touchStart)
            self.runner.click(g.0, g.1, button: 1)
        }
        longPress = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: item)
    }
}

struct OrigEmuViewRep: UIViewRepresentable {
    let runner: OrigRunner
    func makeUIView(context: Context) -> OrigEmuView { OrigEmuView(runner: runner) }
    func updateUIView(_ uiView: OrigEmuView, context: Context) {}
}

// MARK: - screen

struct OrigGameScreen: View {
    @ObservedObject var runner: OrigRunner
    @State private var page = 0     // 0 main, 1 slots, 2 cheats, 3 settings
    @State private var slotSave = true
    @State private var padCustomize = false
    @State private var shareLog: ShareItems?
    @State private var showFaces = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch runner.phase {
            case .preparing(let f, let text):
                VStack(spacing: 14) {
                    Text("◆ 원본 시작").font(OrigFont.make(.title2, bold: true)).foregroundColor(.white)
                    ProgressView(value: f).frame(width: 260)
                    Text(text).font(OrigFont.make(.footnote)).foregroundColor(.gray)
                }
            case .failed(let msg):
                VStack(spacing: 16) {
                    Text("◆ 실행 중단").font(OrigFont.make(.title3, bold: true)).foregroundColor(.orange)
                    Text(msg).font(OrigFont.make(.footnote)).foregroundColor(.white).multilineTextAlignment(.center).padding(.horizontal, 30)
                    if let url = FtLog.shared.currentURL {
                        Button("로그 공유") { shareLog = ShareItems(items: [url]) }
                            .padding(.horizontal, 28).padding(.vertical, 10)
                            .background(Color.gray.opacity(0.55)).foregroundColor(.white).cornerRadius(10)
                    }
                    Button("런처로") { runner.finishToLauncher() }
                        .padding(.horizontal, 28).padding(.vertical, 10)
                        .background(Color.blue).foregroundColor(.white).cornerRadius(10)
                }
            case .running:
                OrigEmuViewRep(runner: runner).ignoresSafeArea()
            }

            if runner.phase == .running {
                OrigVirtualPadRep(runner: runner, customize: padCustomize, onOpenPage: { p in
                    if p == 1 { slotSave = true }
                    page = p
                    runner.setMenuOpen(true)
                }, onCustomizeDone: {
                    padCustomize = false
                    page = 3
                    runner.setMenuOpen(true)   // Java: finishing the customizer reopens settings
                })
                .ignoresSafeArea()
                menuButton
                if let s = runner.statusLine {
                    VStack { Spacer(); Text(s).font(OrigFont.make(.footnote)).padding(8).background(Color.black.opacity(0.75))
                        .foregroundColor(.white).cornerRadius(8).padding(.bottom, 24) }
                }
                if runner.menuOpen { systemMenu }
                if let d = runner.dialog { OrigDialogView(runner: runner, dialog: d).id("dlg\(d.id)") }
                if let p = runner.popup { OrigPopupView(runner: runner, root: p) }
                if let m = runner.messageBox { OrigMessageBoxView(runner: runner, box: m) }
            }
        }
        .font(OrigFont.make(.body))      // default for every overlay text without its own font (custom TTF + weight option)
        .sheet(item: $shareLog) { ShareSheet(items: $0.items) }
        .sheet(isPresented: $showFaces) {
            FaceLayoutSheet(virtual: runner.settings.virtualFace, physical: runner.settings.physicalFace) { v, p in
                runner.updateFaces(virtual: v, physical: p)
            }
        }
        .onAppear {
            bgmOn = runner.settings.bgmEnabled; sfxOn = runner.settings.sfxEnabled; bgmVol = Double(runner.settings.bgmVolumePct)
            runner.start()
        }
    }

    private var menuButton: some View {
        VStack {
            HStack {
                Spacer()
                Button { page = 0; runner.setMenuOpen(true) } label: {
                    Text("☰").font(OrigFont.make(.title3, bold: true)).foregroundColor(.white)
                        .frame(width: 44, height: 44).background(Color.black.opacity(0.45)).clipShape(Circle())
                }
                // In virtual-pad mode the + 메뉴 capsule opens the menu and R2 sits top-right,
                // so the ☰ button would only overlap the pad.
                .opacity(runner.menuOpen || runner.dialog != nil || runner.popup != nil || runner.messageBox != nil
                         || runner.showsVirtualPad || padCustomize ? 0 : 1)
                .allowsHitTesting(!(runner.menuOpen || runner.dialog != nil || runner.popup != nil
                                    || runner.messageBox != nil || runner.showsVirtualPad || padCustomize))
                .padding(10)
            }
            Spacer()
        }
    }

    // MARK: system menu

    private var systemMenu: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { runner.setMenuOpen(false) }
            VStack(spacing: 0) {
                HStack {
                    if page != 0 { Button("‹ 뒤로") { page = 0 } }
                    Spacer()
                    Text(pageTitle).font(OrigFont.make(.headline, bold: true))
                    Spacer()
                    Button("닫기") { runner.setMenuOpen(false) }
                }
                .padding(12)
                Divider()
                ScrollView {
                    VStack(spacing: 0) {
                        switch page {
                        case 1: slotsPage
                        case 2: cheatsPage
                        case 3: settingsPage
                        default: mainPage
                        }
                    }
                }
            }
            .frame(maxWidth: 420, maxHeight: 520)
            .background(Color(UIColor.systemBackground))
            .cornerRadius(14)
            .padding(16)
        }
    }

    private var pageTitle: String {
        ["시스템 메뉴", slotSave ? "세이브스테이트 저장" : "세이브스테이트 불러오기", "치트", "설정"][page]
    }

    private func row(_ title: String, detail: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack { Text(title).foregroundColor(.primary); Spacer()
                if let d = detail { Text(d).foregroundColor(.secondary).font(OrigFont.make(.footnote)) } }
                .padding(.horizontal, 16).padding(.vertical, 13)
        }
    }

    private func gameCommand(_ cmd: Int) {
        runner.setMenuOpen(false)
        runner.menuCommand(cmd)
    }

    private var mainPage: some View {
        VStack(spacing: 0) {
            row("빠른 저장 (슬롯 1)") { runner.saveState(1); runner.setMenuOpen(false) }
            row("빠른 불러오기 (슬롯 1)") { runner.loadState(1); runner.setMenuOpen(false) }
            row("세이브스테이트 저장…") { slotSave = true; page = 1 }
            row("세이브스테이트 불러오기…") { slotSave = false; page = 1 }
            Divider()
            row("다음 미행동 아군", detail: "\(runner.unactedAllies)명") { runner.setMenuOpen(false); runner.jumpNextUnactedAlly() }
            row("유니트 일람 (F2)") { gameCommand(40010) }
            row("전체 지도 (F3)") { gameCommand(40030) }
            row("클리어 조건") { gameCommand(40032) }
            row("턴 종료 (F10)") { gameCommand(40009) }
            row("원본 저장 (F5)") { gameCommand(40029) }
            Divider()
            row("우클릭") {
                runner.setMenuOpen(false)
                let c = runner.cursor
                runner.click(c.0, c.1, button: 1)
            }
            row("치트…") { page = 2 }
            row("설정…") { page = 3 }
            Divider()
            row("런처로") { runner.setMenuOpen(false); runner.finishToLauncher() }
        }
    }

    private var slotsPage: some View {
        VStack(spacing: 0) {
            ForEach(1...5, id: \.self) { n in
                row("슬롯 \(n)", detail: runner.slotExists(n) ? "저장됨" : "비어 있음") {
                    if slotSave { runner.saveState(n) } else { runner.loadState(n) }
                    runner.setMenuOpen(false)
                }
            }
        }
    }

    private func toggleRow(_ title: String, _ binding: Binding<Bool>) -> some View {
        Toggle(title, isOn: binding).padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var cheatsPage: some View {
        VStack(spacing: 0) {
            toggleRow("무적", Binding(get: { runner.godMode }, set: { runner.godMode = $0; runner.applyCheats() }))
            toggleRow("일격 필살", Binding(get: { runner.oneHitKill }, set: { runner.oneHitKill = $0; runner.applyCheats() }))
            toggleRow("무한 행동", Binding(get: { runner.infiniteActions }, set: { runner.infiniteActions = $0; runner.applyCheats() }))
            toggleRow("경험치 5배", Binding(get: { runner.exp5x }, set: { runner.exp5x = $0; runner.applyCheats() }))
            Divider()
            row("아군 목록 새로고침") { runner.cheatAction(4); runner.setMenuOpen(false) }
            row("골드 +999999") { runner.cheatAction(1); runner.setMenuOpen(false) }
            row("전원 회복") { runner.cheatAction(2); runner.setMenuOpen(false) }
            row("레벨 +1") { runner.cheatAction(3); runner.setMenuOpen(false) }
            row("즉시 클리어") { runner.cheatAction(5); runner.setMenuOpen(false) }
        }
    }

    private var settingsPage: some View {
        VStack(spacing: 0) {
            toggleRow("배경음", Binding(get: { bgmOn }, set: { bgmOn = $0; runner.updateAudioSettings(bgm: $0, sfx: sfxOn, bgmVolumePct: Int(bgmVol)) }))
            toggleRow("효과음", Binding(get: { sfxOn }, set: { sfxOn = $0; runner.updateAudioSettings(bgm: bgmOn, sfx: $0, bgmVolumePct: Int(bgmVol)) }))
            VStack(alignment: .leading) {
                Text("BGM 볼륨 \(Int(bgmVol))%")
                Slider(value: Binding(get: { bgmVol }, set: { bgmVol = $0; runner.updateAudioSettings(bgm: bgmOn, sfx: sfxOn, bgmVolumePct: Int($0)) }), in: 0...100)
            }.padding(.horizontal, 16).padding(.vertical, 8)
            row("패드 배열: \(runner.settings.faceSummary) · 버튼 지정 ▶") { showFaces = true }
            row("가상 패드 위치 커스텀") {
                runner.setMenuOpen(false)
                padCustomize = true
            }
            Text("조작 방식·속도 등 나머지 설정은 런처에서 바꿀 수 있어요.")
                .font(OrigFont.make(.footnote)).foregroundColor(.secondary).padding(16)
        }
    }

    @State private var bgmOn = true
    @State private var sfxOn = true
    @State private var bgmVol: Double = 80
}

// MARK: - message box / popup / dialog

struct OrigMessageBoxView: View {
    let runner: OrigRunner
    let box: OrigMessageBox

    private var buttons: [(String, Int)] {
        switch box.flags & 0x0F {
        case 1: return [("확인", 1), ("취소", 2)]
        case 3: return [("예", 6), ("아니오", 7), ("취소", 2)]
        case 4: return [("예", 6), ("아니오", 7)]
        default: return [("확인", 1)]
        }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 14) {
                if !box.title.isEmpty { Text(box.title).font(OrigFont.make(.headline, bold: true)) }
                ScrollView { Text(box.text).font(OrigFont.make(.subheadline)).multilineTextAlignment(.center) }.frame(maxHeight: 220)
                HStack(spacing: 10) {
                    ForEach(Array(buttons.enumerated()), id: \.offset) { _, b in
                        Button(b.0) { runner.answerMessageBox(b.1) }
                            .padding(.horizontal, 18).padding(.vertical, 9)
                            .background(Color.blue).foregroundColor(.white).cornerRadius(8)
                    }
                }
            }
            .padding(18).frame(maxWidth: 360)
            .background(Color(UIColor.systemBackground)).cornerRadius(14).padding(20)
        }
    }
}

struct OrigPopupView: View {
    let runner: OrigRunner
    let root: [OrigMenuItem]
    @State private var stack: [[OrigMenuItem]] = []

    private var current: [OrigMenuItem] { stack.last ?? root }

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { runner.answerPopup(0) }
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 0) {
                        if !stack.isEmpty {
                            Button("← 상위 메뉴로 돌아가기") { stack.removeLast() }
                                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            Divider()
                        }
                        ForEach(current) { it in
                            if it.separator { Divider() }
                            else {
                                Button {
                                    if !it.children.isEmpty { stack.append(it.children) } else { runner.answerPopup(it.id) }
                                } label: {
                                    HStack {
                                        Text((it.checked ? "✓ " : "") + it.text).foregroundColor(it.enabled ? .primary : .gray)
                                        Spacer()
                                        if !it.children.isEmpty { Text("›").foregroundColor(.secondary) }
                                    }.padding(.horizontal, 14).padding(.vertical, 11)
                                }
                                .disabled(!it.enabled)
                            }
                        }
                    }
                }
                Divider()
                Button("닫기") { runner.answerPopup(0) }.padding(11)
            }
            .frame(maxWidth: 340, maxHeight: 460)
            .background(Color(UIColor.systemBackground)).cornerRadius(14).padding(20)
        }
    }
}

struct OrigDialogView: View {
    let runner: OrigRunner
    let dialog: OrigDialog
    @State private var editText = ""

    private static let defaultTitles: [Int: String] = [
        107: "유니트 일람", 109: "환경 설정", 156: "환경 설정", 124: "스테이지 선택", 126: "확인", 163: "확인",
        143: "데이터 선택", 144: "유니트 상세 정보", 145: "유니트 상세 정보", 150: "상점", 160: "BGM 선택", 162: "경험치 배분",
    ]
    private static let listLabels: [Int: String] = [
        1035: "무기", 1036: "방어구", 1037: "장신구1", 1034: "장신구2", 1032: "소지품", 1002: "유니트 목록",
    ]

    private var title: String {
        let t = dialog.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? (OrigDialogView.defaultTitles[dialog.dlgId] ?? "대화상자") : t
    }

    private func clean(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }

    private var tab: OrigDialogControl? { dialog.controls.first { $0.cls == "TAB" } }
    private var body_: [OrigDialogControl] {
        dialog.controls.filter { $0.cls != "TAB" }.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
    }
    private var canClose: Bool { dialog.controls.contains { $0.ctrlId == 2 && $0.cls == "BUTTON" } }

    private func send(type: Int, ctrl: Int, index: Int = -1, text: String = "") {
        runner.answerDialog(type: type, ctrl: ctrl, index: index, owner: dialog.id, text: text)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Text(title).font(OrigFont.make(.headline, bold: true))
                    Spacer()
                    if canClose { Button("✕") { send(type: 1, ctrl: 2) } }
                }.padding(12)
                Divider()
                if let t = tab, !t.items.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(t.items.enumerated()), id: \.offset) { i, name in
                                Button(clean(name)) { send(type: 6, ctrl: t.ctrlId, index: i) }
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(i == t.selected ? Color.blue : Color.gray.opacity(0.25))
                                    .foregroundColor(i == t.selected ? .white : .primary).cornerRadius(8)
                            }
                        }.padding(8)
                    }
                    Divider()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(body_) { c in control(c) }
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: 460, maxHeight: 560)
            .background(Color(UIColor.systemBackground)).cornerRadius(14).padding(16)
        }
    }

    @ViewBuilder
    private func control(_ c: OrigDialogControl) -> some View {
        switch c.cls {
        case "BUTTON":
            Button(clean(c.text).isEmpty ? "확인" : clean(c.text)) { send(type: 1, ctrl: c.ctrlId, text: editText) }
                .disabled(!c.enabled)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(c.enabled ? Color.blue : Color.gray).foregroundColor(.white).cornerRadius(8)
        case "CHECKBOX", "RADIO":
            Button { send(type: 4, ctrl: c.ctrlId) } label: {
                HStack { Text(c.cls == "RADIO" ? (c.checked ? "◉" : "○") : (c.checked ? "☑" : "☐")); Text(clean(c.text)); Spacer() }
            }.disabled(!c.enabled).foregroundColor(c.enabled ? .primary : .gray)
        case "GROUPBOX":
            Text(clean(c.text)).font(OrigFont.make(.footnote, bold: true)).foregroundColor(.secondary).padding(.top, 6)
        case "LISTBOX":
            VStack(alignment: .leading, spacing: 0) {
                if let label = OrigDialogView.listLabels[c.ctrlId] {
                    Text(label).font(OrigFont.make(.footnote, bold: true)).foregroundColor(.secondary).padding(.bottom, 2)
                }
                ForEach(Array(c.items.enumerated()), id: \.offset) { i, item in
                    Button {
                        if i == c.selected { send(type: 3, ctrl: c.ctrlId, index: i) }
                        else { send(type: 2, ctrl: c.ctrlId, index: i) }
                    } label: {
                        Text(clean(item)).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background(i == c.selected ? Color.blue.opacity(0.25) : Color.clear)
                            .foregroundColor(.primary)
                    }
                }
            }
            .padding(4).overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.4)))
        case "EDIT":
            if let lo = c.rangeMin, let hi = c.rangeMax, hi > lo {
                // Quantity box with an UpDown buddy: +/- steps send the new text to the guest (EN_CHANGE).
                let cur = Int(clean(c.text).trimmingCharacters(in: .whitespaces)) ?? lo
                HStack {
                    Text("수량 \(cur)").font(OrigFont.make(.subheadline))
                    Spacer()
                    Stepper("", value: Binding(get: { cur }, set: { send(type: 5, ctrl: c.ctrlId, text: String(max(lo, min(hi, $0)))) }),
                            in: lo...hi).labelsHidden()
                }
            } else {
                TextField(clean(c.text), text: $editText).textFieldStyle(.roundedBorder)
            }
        case "EXP":
            // Android v1.0.39: FT2 experience distribution row — face, name, current (+added), two-colour bar.
            HStack(spacing: 10) {
                if let img = c.image {
                    Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                        .frame(width: 60, height: 44)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(clean(c.text)).font(OrigFont.make(.subheadline, bold: true))
                        Spacer()
                        Text("\(c.expCurrent) (+\(c.expAdded))").font(OrigFont.make(.subheadline))
                    }
                    GeometryReader { geo in
                        let scale = Double(max(1, c.expScale))
                        let curW = geo.size.width * min(1, Double(max(0, c.expCurrent)) / scale)
                        let addW = geo.size.width * min(1 - min(1, Double(max(0, c.expCurrent)) / scale),
                                                       Double(max(0, c.expAdded)) / scale)
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.gray.opacity(0.25))
                            Rectangle().fill(Color.yellow).frame(width: curW)
                            Rectangle().fill(Color.green).frame(width: addW).offset(x: curW)
                        }
                    }.frame(height: 8)
                }
            }
        case "IMAGE":
            if let img = c.image {
                // FT1 DLG 117: the portrait (240x176) tops the status tab; the small element icons stay small.
                Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                    .frame(width: img.size.width >= 64 ? 160 : img.size.width / 2,
                           height: img.size.width >= 64 ? 117 : img.size.height / 2)
            }
        default:   // STATIC and anything else
            let t = clean(c.text)
            if !t.isEmpty { Text(t).font(OrigFont.make(.subheadline)) }
        }
    }
}

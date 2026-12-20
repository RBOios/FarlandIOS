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
    /// Android v1.0.40: pad focus for the system menu (Java RpgOverlayUi SYSTEM /
    /// SAVESTATE / CHEATS / SETTINGS). revealSeq bumps only on pad moves, so a
    /// manual drag is never snapped back (Java revealFocus cleared by dragging).
    @State private var menuFocus = OrigOverlayFocus()
    @State private var menuRevealSeq = 0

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
                menuButton
                if let s = runner.statusLine {
                    VStack { Spacer(); Text(s).font(OrigFont.make(.footnote)).padding(8).background(Color.black.opacity(0.75))
                        .foregroundColor(.white).cornerRadius(8).padding(.bottom, 24) }
                }
                if runner.menuOpen { systemMenu }
                if let d = runner.dialog { OrigDialogView(runner: runner, dialog: d).id("dlg\(d.id)") }
                if let p = runner.popup { OrigPopupView(runner: runner, root: p) }
                if let m = runner.messageBox { OrigMessageBoxView(runner: runner, box: m) }
                // Android v1.0.40: the pad floats above the overlay so virtual-pad
                // list navigation works while a menu/dialog is open; its hitTest
                // only claims the pad controls, everything else reaches the overlay.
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
                ScrollViewReader { proxy in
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
                    .onChange(of: menuRevealSeq) { _ in
                        // Reveal at the row's real height, minimal scroll (Java updateScroll).
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo("menu-\(page)-\(menuFocus.focus)")
                        }
                    }
                }
            }
            .frame(maxWidth: 420, maxHeight: 520)
            .background(Color(UIColor.systemBackground))
            .cornerRadius(14)
            .padding(16)
        }
        .onAppear { menuFocus.reset() }
        .onChange(of: page) { _ in menuFocus.reset() }
        .onChange(of: runner.overlayPadSeq) { _ in handleMenuPad(runner.overlayPadButton) }
    }

    /// Pad navigation for the system menu; Win32 modals above it handle their own.
    private func handleMenuPad(_ btn: OrigPadButton) {
        guard runner.menuOpen, runner.dialog == nil, runner.popup == nil,
              runner.messageBox == nil else { return }
        switch btn {
        case .b, .l1:
            if page != 0 { page = 0 } else { runner.setMenuOpen(false) }
        case .menu:
            runner.setMenuOpen(false)
        case .up, .down:
            menuFocus.moveWrapped(step: btn == .up ? -1 : 1, count: menuRowCount)
            menuRevealSeq += 1
        case .left, .right:
            let step = btn == .left ? -1 : 1
            if page == 1 {
                slotSave = step < 0   // Java SAVESTATE: left = save, right = load
            } else if page == 3 {
                execSettingRow(menuFocus.focus, step: step)
            }
        case .a:
            switch page {
            case 1: slotRows[safe: menuFocus.focus]?.action()
            case 2: cheatRows[safe: menuFocus.focus]?.action()
            case 3: execSettingRow(menuFocus.focus, step: 1)
            default: mainRows[safe: menuFocus.focus]?.action()
            }
        default:
            break   // swallowed like the Java overlay
        }
    }

    private var menuRowCount: Int {
        switch page {
        case 1: return slotRows.count
        case 2: return cheatRows.count
        case 3: return 5
        default: return mainRows.count
        }
    }

    private var pageTitle: String {
        ["시스템 메뉴", slotSave ? "세이브스테이트 저장" : "세이브스테이트 불러오기", "치트", "설정"][page]
    }

    /// One focusable system-menu row; the same model drives touch and pad (A).
    private struct MenuRow {
        let title: String
        var detail: String? = nil
        var dividerAfter = false
        let action: () -> Void
    }

    private func rowView(_ r: MenuRow, index: Int) -> some View {
        Button(action: { menuFocus.focus = index; r.action() }) {
            HStack { Text(r.title).foregroundColor(.primary); Spacer()
                if let d = r.detail { Text(d).foregroundColor(.secondary).font(OrigFont.make(.footnote)) } }
                .padding(.horizontal, 16).padding(.vertical, 13)
                .background(menuFocus.focus == index ? Color.blue.opacity(0.18) : Color.clear)
        }
        .id("menu-\(page)-\(index)")
    }

    private func gameCommand(_ cmd: Int) {
        runner.setMenuOpen(false)
        runner.menuCommand(cmd)
    }

    private var mainRows: [MenuRow] {
        [
            MenuRow(title: "빠른 저장 (슬롯 1)") { runner.saveState(1); runner.setMenuOpen(false) },
            MenuRow(title: "빠른 불러오기 (슬롯 1)") { runner.loadState(1); runner.setMenuOpen(false) },
            MenuRow(title: "세이브스테이트 저장…") { slotSave = true; page = 1 },
            MenuRow(title: "세이브스테이트 불러오기…", dividerAfter: true) { slotSave = false; page = 1 },
            MenuRow(title: "다음 미행동 아군", detail: "\(runner.unactedAllies)명") {
                runner.setMenuOpen(false); runner.jumpNextUnactedAlly()
            },
            MenuRow(title: "유니트 일람 (F2)") { gameCommand(40010) },
            MenuRow(title: "전체 지도 (F3)") { gameCommand(40030) },
            MenuRow(title: "클리어 조건") { gameCommand(40032) },
            MenuRow(title: "턴 종료 (F10)") { gameCommand(40009) },
            MenuRow(title: "원본 저장 (F5)", dividerAfter: true) { gameCommand(40029) },
            MenuRow(title: "우클릭") {
                runner.setMenuOpen(false)
                let c = runner.cursor
                runner.click(c.0, c.1, button: 1)
            },
            MenuRow(title: "치트…") { page = 2 },
            MenuRow(title: "설정…", dividerAfter: true) { page = 3 },
            MenuRow(title: "런처로") { runner.setMenuOpen(false); runner.finishToLauncher() },
        ]
    }

    private var mainPage: some View {
        VStack(spacing: 0) {
            ForEach(Array(mainRows.enumerated()), id: \.offset) { i, r in
                rowView(r, index: i)
                if r.dividerAfter { Divider() }
            }
        }
    }

    private var slotRows: [MenuRow] {
        (1...5).map { n in
            MenuRow(title: "슬롯 \(n)", detail: runner.slotExists(n) ? "저장됨" : "비어 있음") {
                if slotSave { runner.saveState(n) } else { runner.loadState(n) }
                runner.setMenuOpen(false)
            }
        }
    }

    private var slotsPage: some View {
        VStack(spacing: 0) {
            ForEach(Array(slotRows.enumerated()), id: \.offset) { i, r in rowView(r, index: i) }
        }
    }

    private func toggleRow(_ title: String, _ binding: Binding<Bool>, index: Int) -> some View {
        Toggle(title, isOn: binding)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(menuFocus.focus == index ? Color.blue.opacity(0.18) : Color.clear)
            .id("menu-\(page)-\(index)")
    }

    private var cheatRows: [MenuRow] {
        [
            MenuRow(title: "무적", detail: runner.godMode ? "ON" : "OFF") {
                runner.godMode.toggle(); runner.applyCheats()
            },
            MenuRow(title: "일격 필살", detail: runner.oneHitKill ? "ON" : "OFF") {
                runner.oneHitKill.toggle(); runner.applyCheats()
            },
            MenuRow(title: "무한 행동", detail: runner.infiniteActions ? "ON" : "OFF") {
                runner.infiniteActions.toggle(); runner.applyCheats()
            },
            MenuRow(title: "경험치 5배", detail: runner.exp5x ? "ON" : "OFF", dividerAfter: true) {
                runner.exp5x.toggle(); runner.applyCheats()
            },
            MenuRow(title: "아군 목록 새로고침") { runner.cheatAction(4); runner.setMenuOpen(false) },
            MenuRow(title: "골드 +999999") { runner.cheatAction(1); runner.setMenuOpen(false) },
            MenuRow(title: "전원 회복") { runner.cheatAction(2); runner.setMenuOpen(false) },
            MenuRow(title: "레벨 +1") { runner.cheatAction(3); runner.setMenuOpen(false) },
            MenuRow(title: "즉시 클리어") { runner.cheatAction(5); runner.setMenuOpen(false) },
        ]
    }

    private var cheatsPage: some View {
        VStack(spacing: 0) {
            toggleRow("무적", Binding(get: { runner.godMode }, set: { runner.godMode = $0; runner.applyCheats() }), index: 0)
            toggleRow("일격 필살", Binding(get: { runner.oneHitKill }, set: { runner.oneHitKill = $0; runner.applyCheats() }), index: 1)
            toggleRow("무한 행동", Binding(get: { runner.infiniteActions }, set: { runner.infiniteActions = $0; runner.applyCheats() }), index: 2)
            toggleRow("경험치 5배", Binding(get: { runner.exp5x }, set: { runner.exp5x = $0; runner.applyCheats() }), index: 3)
            Divider()
            ForEach(Array(cheatRows.dropFirst(4).enumerated()), id: \.offset) { i, r in
                rowView(r, index: i + 4)
            }
        }
    }

    /// Settings pad rows: 0 배경음, 1 효과음, 2 BGM 볼륨, 3 패드 배열, 4 위치 커스텀.
    /// A/right steps forward, left steps back (Java execSettingRow).
    private func execSettingRow(_ index: Int, step: Int) {
        switch index {
        case 0:
            bgmOn.toggle()
            runner.updateAudioSettings(bgm: bgmOn, sfx: sfxOn, bgmVolumePct: Int(bgmVol))
        case 1:
            sfxOn.toggle()
            runner.updateAudioSettings(bgm: bgmOn, sfx: sfxOn, bgmVolumePct: Int(bgmVol))
        case 2:
            bgmVol = max(0, min(100, bgmVol + Double(step * 5)))
            runner.updateAudioSettings(bgm: bgmOn, sfx: sfxOn, bgmVolumePct: Int(bgmVol))
        case 3:
            if step > 0 { showFaces = true }
        case 4:
            if step > 0 {
                runner.setMenuOpen(false)
                padCustomize = true
            }
        default:
            break
        }
    }

    private var settingsPage: some View {
        VStack(spacing: 0) {
            toggleRow("배경음", Binding(get: { bgmOn }, set: { bgmOn = $0; runner.updateAudioSettings(bgm: $0, sfx: sfxOn, bgmVolumePct: Int(bgmVol)) }), index: 0)
            toggleRow("효과음", Binding(get: { sfxOn }, set: { sfxOn = $0; runner.updateAudioSettings(bgm: bgmOn, sfx: $0, bgmVolumePct: Int(bgmVol)) }), index: 1)
            VStack(alignment: .leading) {
                Text("BGM 볼륨 \(Int(bgmVol))%")
                Slider(value: Binding(get: { bgmVol }, set: { bgmVol = $0; runner.updateAudioSettings(bgm: bgmOn, sfx: sfxOn, bgmVolumePct: Int($0)) }), in: 0...100)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(menuFocus.focus == 2 ? Color.blue.opacity(0.18) : Color.clear)
            .id("menu-\(page)-2")
            rowView(MenuRow(title: "패드 배열: \(runner.settings.faceSummary) · 버튼 지정 ▶") { showFaces = true }, index: 3)
            rowView(MenuRow(title: "가상 패드 위치 커스텀") {
                runner.setMenuOpen(false)
                padCustomize = true
            }, index: 4)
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
    /// Android v1.0.40: left/right chooses, A presses, B cancels (Java WIN_MSGBOX).
    @State private var focus = OrigOverlayFocus()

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
                    ForEach(Array(buttons.enumerated()), id: \.offset) { i, b in
                        Button(b.0) { runner.answerMessageBox(b.1) }
                            .padding(.horizontal, 18).padding(.vertical, 9)
                            .background(i == focus.subCol ? Color.blue : Color.gray.opacity(0.55))
                            .foregroundColor(.white).cornerRadius(8)
                    }
                }
            }
            .padding(18).frame(maxWidth: 360)
            .background(Color(UIColor.systemBackground)).cornerRadius(14).padding(20)
        }
        .onAppear { focus.reset() }
        .onChange(of: runner.overlayPadSeq) { _ in
            switch runner.overlayPadButton {
            case .left: focus.moveSubCol(step: -1, count: buttons.count)
            case .right: focus.moveSubCol(step: 1, count: buttons.count)
            case .a:
                if let b = buttons[safe: focus.subCol] { runner.answerMessageBox(b.1) }
            case .b, .l1:
                runner.answerMessageBox((box.flags & 0x0F) == 4 ? 7 : 2)
            default:
                break
            }
        }
    }
}

struct OrigPopupView: View {
    let runner: OrigRunner
    let root: [OrigMenuItem]
    @State private var stack: [[OrigMenuItem]] = []
    /// Android v1.0.40: pad focus (Java WIN_POPUP); focusStack restores the parent
    /// row when coming back from a submenu, like popupFocusStack.
    @State private var focus = OrigOverlayFocus()
    @State private var focusStack: [Int] = []
    @State private var revealSeq = 0

    private var current: [OrigMenuItem] { stack.last ?? root }
    private var offset: Int { stack.isEmpty ? 0 : 1 }   // submenu "back" row
    private var selectable: [Bool] {
        (offset == 1 ? [true] : []) + current.map { !$0.separator && $0.enabled }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { runner.answerPopup(0) }
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            if !stack.isEmpty {
                                Button("← 상위 메뉴로 돌아가기") { popBack() }
                                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(focus.focus == 0 ? Color.blue.opacity(0.18) : Color.clear)
                                    .id("pop-0")
                                Divider()
                            }
                            ForEach(Array(current.enumerated()), id: \.offset) { i, it in
                                if it.separator { Divider() }
                                else {
                                    Button { exec(row: i + offset) } label: {
                                        HStack {
                                            Text((it.checked ? "✓ " : "") + it.text).foregroundColor(it.enabled ? .primary : .gray)
                                            Spacer()
                                            if !it.children.isEmpty { Text("›").foregroundColor(.secondary) }
                                        }
                                        .padding(.horizontal, 14).padding(.vertical, 11)
                                        .background(focus.focus == i + offset ? Color.blue.opacity(0.18) : Color.clear)
                                    }
                                    .disabled(!it.enabled)
                                    .id("pop-\(i + offset)")
                                }
                            }
                        }
                    }
                    .onChange(of: revealSeq) { _ in
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo("pop-\(focus.focus)") }
                    }
                }
                Divider()
                Button("닫기") { runner.answerPopup(0) }.padding(11)
            }
            .frame(maxWidth: 340, maxHeight: 460)
            .background(Color(UIColor.systemBackground)).cornerRadius(14).padding(20)
        }
        .onAppear { focus.reset(focus: OrigOverlayFocus.firstSelectable(selectable)) }
        .onChange(of: runner.overlayPadSeq) { _ in
            guard runner.messageBox == nil else { return }
            switch runner.overlayPadButton {
            case .up, .down:
                focus.movePopup(step: runner.overlayPadButton == .up ? -1 : 1, selectable: selectable)
                revealSeq += 1
            case .right:
                if let it = current[safe: focus.focus - offset], !it.children.isEmpty {
                    exec(row: focus.focus)
                }
            case .left, .b, .l1:
                if !stack.isEmpty { popBack() } else { runner.answerPopup(0) }
            case .a:
                exec(row: focus.focus)
            default:
                break
            }
        }
    }

    private func exec(row: Int) {
        if offset == 1 && row == 0 { popBack(); return }
        guard let it = current[safe: row - offset], !it.separator, it.enabled else { return }
        if !it.children.isEmpty {
            focusStack.append(row)
            stack.append(it.children)
            // First real entry, not the back row (Java execPopupRow).
            focus.reset(focus: 1 + OrigOverlayFocus.firstSelectable(
                it.children.map { !$0.separator && $0.enabled }))
            revealSeq += 1
        } else {
            runner.answerPopup(it.id)
        }
    }

    private func popBack() {
        guard !stack.isEmpty else { return }
        stack.removeLast()
        let restore = focusStack.popLast() ?? -1
        focus.reset(focus: restore >= 0 && restore < selectable.count
                    ? restore : OrigOverlayFocus.firstSelectable(selectable))
        revealSeq += 1
    }
}

struct OrigDialogView: View {
    let runner: OrigRunner
    let dialog: OrigDialog
    @State private var editText = ""
    /// Android v1.0.40: pad focus over dialog rows + footer buttons (Java
    /// RpgOverlayUi WIN_DIALOG), and the double-tap tracker that a new dialog resets.
    @State private var focus = OrigOverlayFocus()
    @State private var tapTracker = OrigRowTapTracker()
    @State private var revealSeq = 0
    @State private var seenDialogId: Int? = nil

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
    /// Pushbuttons live in the footer, chosen with left/right (Java dlgButtons).
    private var footer: [OrigDialogControl] {
        body_.filter { $0.cls == "BUTTON" && !clean($0.text).isEmpty }
    }
    private var bodyControls: [OrigDialogControl] {
        body_.filter { !($0.cls == "BUTTON" && !clean($0.text).isEmpty) }
    }

    /// One pad-focusable row (Java DlgRow): list items expand, everything else is
    /// one row per control. Kinds match OrigDialogRowKind.
    private struct NavRow {
        let kind: Int
        let ctrl: OrigDialogControl
        let itemIndex: Int   // LISTBOX item, else -1
        var selected: Bool { itemIndex >= 0 && itemIndex == ctrl.selected }
    }

    private var navRows: [NavRow] {
        var rows: [NavRow] = []
        for c in bodyControls {
            switch c.cls {
            case "LISTBOX":
                if c.ctrlId == 1043 || c.ctrlId == 1048 {
                    // Column-header listboxes render as a header, not items (Java).
                    if let first = c.items.first, !clean(first).isEmpty {
                        rows.append(NavRow(kind: OrigDialogRowKind.header, ctrl: c, itemIndex: -1))
                    }
                } else {
                    for i in c.items.indices {
                        rows.append(NavRow(kind: OrigDialogRowKind.listItem, ctrl: c, itemIndex: i))
                    }
                }
            case "CHECKBOX", "RADIO":
                rows.append(NavRow(kind: OrigDialogRowKind.check, ctrl: c, itemIndex: -1))
            case "EDIT":
                let stepper = c.rangeMin != nil && c.rangeMax != nil && c.rangeMax! > c.rangeMin!
                rows.append(NavRow(kind: stepper ? OrigDialogRowKind.stepper : OrigDialogRowKind.header,
                                   ctrl: c, itemIndex: -1))
            case "IMAGE":
                if c.image != nil {
                    rows.append(NavRow(kind: OrigDialogRowKind.picture, ctrl: c, itemIndex: -1))
                }
            case "EXP":
                rows.append(NavRow(kind: OrigDialogRowKind.exp, ctrl: c, itemIndex: -1))
            case "GROUPBOX":
                if !clean(c.text).isEmpty {
                    rows.append(NavRow(kind: OrigDialogRowKind.header, ctrl: c, itemIndex: -1))
                }
            case "BUTTON":
                break   // empty-text button: tappable inline, not a footer/row (Java)
            default:    // STATIC and anything else
                if !clean(c.text).isEmpty {
                    rows.append(NavRow(kind: OrigDialogRowKind.header, ctrl: c, itemIndex: -1))
                }
            }
        }
        return rows
    }

    private func navIndex(ctrl: OrigDialogControl, itemIndex: Int = -1) -> Int? {
        navRows.firstIndex { $0.ctrl.id == ctrl.id && $0.itemIndex == itemIndex }
    }

    private func isFocused(ctrl: OrigDialogControl, itemIndex: Int = -1) -> Bool {
        focus.subCol == 0 && navIndex(ctrl: ctrl, itemIndex: itemIndex) == focus.focus
    }

    private func send(type: Int, ctrl: Int, index: Int = -1, text: String = "") {
        tapTracker.noteAction(type: type)
        runner.answerDialog(type: type, ctrl: ctrl, index: index, owner: dialog.id, text: text)
    }

    /// New dialog: forget the previous window's tap, focus the selection/stepper.
    private func resetForNewDialog() {
        tapTracker.reset()
        let rows = navRows
        focus.reset(focus: OrigOverlayFocus.initialDialogFocus(
            rowKinds: rows.map { $0.kind }, selected: rows.map { $0.selected }))
        revealSeq += 1
    }

    private func cycleTab(_ delta: Int) {
        guard let t = tab, !t.items.isEmpty else { return }
        let n = t.items.count
        send(type: 6, ctrl: t.ctrlId, index: ((t.selected + delta) % n + n) % n)
    }

    private func handlePad(_ btn: OrigPadButton) {
        guard runner.popup == nil, runner.messageBox == nil else { return }
        let rows = navRows
        switch btn {
        case .up, .down:
            focus.moveDialog(step: btn == .up ? -1 : 1,
                             rowKinds: rows.map { $0.kind }, dlgId: dialog.dlgId)
            revealSeq += 1
        case .left, .right:
            let step = btn == .left ? -1 : 1
            if let r = rows[safe: focus.focus], r.kind == OrigDialogRowKind.stepper,
               let lo = r.ctrl.rangeMin, let hi = r.ctrl.rangeMax {
                let cur = Int(clean(r.ctrl.text)) ?? lo
                send(type: 5, ctrl: r.ctrl.ctrlId, text: String(max(lo, min(hi, cur + step))))
            } else {
                focus.moveSubCol(step: step, count: footer.count)
            }
        case .a:
            let r = rows[safe: focus.focus]
            switch focus.dialogConfirm(rowKind: r?.kind, rowEnabled: r?.ctrl.enabled ?? false,
                                       footerEnabled: footer.map { $0.enabled }) {
            case .row:
                if let r = r {
                    if r.kind == OrigDialogRowKind.check {
                        send(type: 4, ctrl: r.ctrl.ctrlId)
                    } else {
                        send(type: r.selected ? 3 : 2, ctrl: r.ctrl.ctrlId, index: r.itemIndex)
                    }
                }
            case .footer(let i):
                if let b = footer[safe: i] { send(type: 1, ctrl: b.ctrlId, text: editText) }
            case .close:
                send(type: 0, ctrl: 0)
            case .none:
                break
            }
        case .b:
            send(type: 0, ctrl: 0)   // Java close() for WIN_DIALOG
        case .l1:
            if tab != nil { cycleTab(-1) } else { send(type: 0, ctrl: 0) }
        case .r1:
            if tab != nil { cycleTab(1) }
        default:
            break   // MENU and the rest are swallowed while a modal is open (Java)
        }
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
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(bodyControls) { c in
                                control(c).id(navIndex(ctrl: c).map { "dlgrow-\($0)" } ?? "dlgctrl-\(c.id)")
                            }
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: revealSeq) { _ in
                        // Actual row heights (wrapped text, portraits) via scrollTo;
                        // only on pad moves, so manual dragging keeps priority.
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo("dlgrow-\(focus.focus)")
                        }
                    }
                }
                if !footer.isEmpty {
                    Divider()
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(footer.enumerated()), id: \.offset) { i, b in
                                Button(clean(b.text)) {
                                    focus.subCol = i
                                    send(type: 1, ctrl: b.ctrlId, text: editText)
                                }
                                .disabled(!b.enabled)
                                .padding(.horizontal, 16).padding(.vertical, 8)
                                .background(!b.enabled ? Color.gray
                                            : i == focus.subCol ? Color.blue : Color.gray.opacity(0.55))
                                .foregroundColor(.white).cornerRadius(8)
                            }
                        }.padding(10)
                    }
                }
            }
            .frame(maxWidth: 460, maxHeight: 560)
            .background(Color(UIColor.systemBackground)).cornerRadius(14).padding(16)
        }
        .onAppear {
            if seenDialogId != dialog.id {
                seenDialogId = dialog.id
                resetForNewDialog()
            }
        }
        .onChange(of: dialog.id) { id in
            if seenDialogId != id {
                seenDialogId = id
                resetForNewDialog()
            }
        }
        .onChange(of: dialog.revision) { _ in
            // Same dialog, new step: keep focus, clamp + reveal if rows shrank.
            if focus.focus >= navRows.count {
                focus.focus = max(0, navRows.count - 1)
                revealSeq += 1
            }
        }
        .onChange(of: runner.overlayPadSeq) { _ in handlePad(runner.overlayPadButton) }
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
            Button {
                if let i = navIndex(ctrl: c) { focus.focus = i; focus.subCol = 0 }
                send(type: 4, ctrl: c.ctrlId)
            } label: {
                HStack { Text(c.cls == "RADIO" ? (c.checked ? "◉" : "○") : (c.checked ? "☑" : "☐")); Text(clean(c.text)); Spacer() }
                    .background(isFocused(ctrl: c) ? Color.blue.opacity(0.18) : Color.clear)
            }.disabled(!c.enabled).foregroundColor(c.enabled ? .primary : .gray)
        case "GROUPBOX":
            Text(clean(c.text)).font(OrigFont.make(.footnote, bold: true)).foregroundColor(.secondary).padding(.top, 6)
                .background(isFocused(ctrl: c) ? Color.blue.opacity(0.18) : Color.clear)
        case "LISTBOX":
            VStack(alignment: .leading, spacing: 0) {
                if let label = OrigDialogView.listLabels[c.ctrlId] {
                    Text(label).font(OrigFont.make(.footnote, bold: true)).foregroundColor(.secondary).padding(.bottom, 2)
                }
                ForEach(Array(c.items.enumerated()), id: \.offset) { i, item in
                    Button {
                        // Android v1.0.40: tap focuses the row; a second tap within
                        // 450 ms (or on the selected row) executes. The tracker is
                        // reset by a new dialog, so taps never leak across windows.
                        let idx = navIndex(ctrl: c, itemIndex: i) ?? -1
                        if idx >= 0 { focus.focus = idx; focus.subCol = 0 }
                        let dbl = tapTracker.tap(row: idx, now: ProcessInfo.processInfo.systemUptime,
                                                 wasSelected: i == c.selected)
                        send(type: dbl ? 3 : 2, ctrl: c.ctrlId, index: i)
                    } label: {
                        Text(clean(item)).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background(isFocused(ctrl: c, itemIndex: i) ? Color.blue.opacity(0.4)
                                        : i == c.selected ? Color.blue.opacity(0.25) : Color.clear)
                            .foregroundColor(.primary)
                    }
                    .id(navIndex(ctrl: c, itemIndex: i).map { "dlgrow-\($0)" } ?? "dlgitem-\(c.id)-\(i)")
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
                .background(isFocused(ctrl: c) ? Color.blue.opacity(0.18) : Color.clear)
            } else {
                TextField(clean(c.text), text: $editText).textFieldStyle(.roundedBorder)
                    .background(isFocused(ctrl: c) ? Color.blue.opacity(0.18) : Color.clear)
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
            .background(isFocused(ctrl: c) ? Color.blue.opacity(0.18) : Color.clear)
        case "IMAGE":
            if let img = c.image {
                // FT1 DLG 117: the portrait (240x176) tops the status tab; the small element icons stay small.
                Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                    .frame(width: img.size.width >= 64 ? 160 : img.size.width / 2,
                           height: img.size.width >= 64 ? 117 : img.size.height / 2)
                    .background(isFocused(ctrl: c) ? Color.blue.opacity(0.18) : Color.clear)
            }
        default:   // STATIC and anything else
            let t = clean(c.text)
            if !t.isEmpty {
                Text(t).font(OrigFont.make(.subheadline))
                    .background(isFocused(ctrl: c) ? Color.blue.opacity(0.18) : Color.clear)
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

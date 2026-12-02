// Step 5a: the real game loop on iOS.
//   GameHost   = owns IosPlatform + GameEngine + CustomUi (FarlandCore)         (Java: MainActivity's setup)
//   GameUIView = CADisplayLink loop + touch forwarding + CoreGraphicsCanvas     (Java: GameSurfaceView)
//   GameScreen = SwiftUI wrapper: launcher overlay (pick data / start) and a small debug bar (stage warp)
//
// Everything runs on the main thread, so the Java `synchronized (engine)` blocks are not needed.

import SwiftUI
import UIKit
import FarlandCore

final class GameHost: ObservableObject {
    let platform = IosPlatform()
    let engine: GameEngine
    private let ui: CustomUi

    @Published var isLauncher = true
    @Published var ft1Info = ""
    @Published var ft2Info = ""
    @Published var stateText = ""

    init() {
        engine = GameEngine(platform: platform, restoreSources: true)
        ui = CustomUi(engine)
        engine.ui = ui
        platform.onToast = { [weak self] message in self?.engine.showBanner(message, 2400) }
        platform.onExit = { [weak self] in self?.engine.returnToLauncher() }
        platform.onSourcePicked = { [weak self] url, version in
            _ = self?.engine.registerGameSource(url, version, true)
            self?.syncState()
        }
        // Java discoverGameSources(): look inside the app's Documents folder (Files app -> "파랜드 택틱스").
        engine.autoScanDirectories([IosPlatform.documentsDir])
        syncState()
    }

    func syncState() {
        let launcher = engine.state == .launcher
        if launcher != isLauncher { isLauncher = launcher }
        if engine.ft1SourceInfo != ft1Info { ft1Info = engine.ft1SourceInfo }
        if engine.ft2SourceInfo != ft2Info { ft2Info = engine.ft2SourceInfo }
        let s = "\(engine.state)"
        if s != stateText { stateText = s }
    }

    func start(_ version: GameVfs.GameVersion) {
        _ = engine.launchGame(version)
        syncState()
    }

    func pick(_ version: GameVfs.GameVersion) { platform.requestPickGameData(version, false) }
    func backToLauncher() { engine.returnToLauncher(); syncState() }
    func warp(_ stage: Int) { engine.warpToStage(stage); syncState() }
}

// MARK: - UIKit view

final class GameUIView: UIView {
    private let host: GameHost
    private var link: CADisplayLink?

    init(host: GameHost) {
        self.host = host
        super.init(frame: .zero)
        backgroundColor = UIColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1)
        isMultipleTouchEnabled = false
        contentScaleFactor = UIScreen.main.scale
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFramesPerSecond = 60
        l.add(to: .main, forMode: .common)
        link = l
        NotificationCenter.default.addObserver(self, selector: #selector(willResign),
                                               name: UIApplication.willResignActiveNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        link?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func willResign() {
        host.engine.ui?.cancelPointer()
        host.engine.clearHeldInputs()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        host.engine.ui?.cancelPointer()       // Java onApplyWindowInsets
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        host.engine.ui?.cancelPointer()       // Java surfaceChanged
    }

    @objc private func tick() {
        let now = Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
        host.engine.update(now)
        host.syncState()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let scale = contentScaleFactor
        let ins = safeAreaInsets
        let wPx = Int(((bounds.width - ins.left - ins.right) * scale).rounded())
        let hPx = Int(((bounds.height - ins.top - ins.bottom) * scale).rounded())
        guard wPx > 0, hPx > 0 else { return }
        ctx.setFillColor(UIColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1).cgColor)
        ctx.fill(bounds)
        ctx.saveGState()
        // Same idea as GameSurfaceView: render into the area inside the safe insets, in device pixels.
        ctx.translateBy(x: ins.left, y: ins.top)
        ctx.scaleBy(x: 1 / scale, y: 1 / scale)
        ctx.clip(to: CGRect(x: 0, y: 0, width: wPx, height: hPx))
        let canvas = CoreGraphicsCanvas(context: ctx, width: wPx, height: hPx)
        host.engine.render(canvas, Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)))
        ctx.restoreGState()
    }

    // MARK: touch (GameSurfaceView.onTouchEvent) – coordinates are device pixels relative to the inset area

    private func point(_ t: UITouch) -> (Float, Float) {
        let p = t.location(in: self)
        let ins = safeAreaInsets
        let s = contentScaleFactor
        return (Float((p.x - ins.left) * s), Float((p.y - ins.top) * s))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        let (x, y) = point(t)
        host.engine.onPointerDown(x, y)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        let (x, y) = point(t)
        host.engine.onPointerMove(x, y, true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = touches.first else { return }
        let (x, y) = point(t)
        host.engine.onPointerUp(x, y)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        host.engine.ui?.cancelPointer()
    }
}

struct GameCanvas: UIViewRepresentable {
    let host: GameHost
    func makeUIView(context: Context) -> GameUIView { GameUIView(host: host) }
    func updateUIView(_ uiView: GameUIView, context: Context) {}
}

// MARK: - SwiftUI screen

struct GameScreen: View {
    @ObservedObject var host: GameHost
    @Environment(\.dismiss) private var dismiss
    @State private var stage = 1

    var body: some View {
        ZStack {
            GameCanvas(host: host).ignoresSafeArea()
            if host.isLauncher { launcher } else { debugBar }
        }
        .background(Color.black.ignoresSafeArea())
        .statusBar(hidden: true)
    }

    private var launcher: some View {
        VStack(spacing: 18) {
            Text("파랜드 택틱스").font(.title.bold()).foregroundColor(.white)
            row("파랜드 택틱스 1", host.ft1Info, .ft1)
            row("파랜드 택틱스 2", host.ft2Info, .ft2)
            Button("닫기") { dismiss() }.buttonStyle(.bordered)
        }
        .padding(24)
        .background(Color.black.opacity(0.75))
        .cornerRadius(16)
        .frame(maxWidth: 560)
    }

    private func row(_ title: String, _ info: String, _ v: GameVfs.GameVersion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).foregroundColor(.white).font(.headline)
            Text(info).foregroundColor(.gray).font(.footnote).lineLimit(2)
            HStack {
                Button("데이터 선택") { host.pick(v) }
                Button("시작") { host.start(v) }
            }.buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Temporary test controls (5a): no in-game menus exist until CustomUi is ported (5b).
    private var debugBar: some View {
        VStack {
            HStack(spacing: 8) {
                Button("런처") { host.backToLauncher() }
                Stepper("스테이지 \(stage)", value: $stage, in: 0...99).labelsHidden()
                Text("\(stage)").foregroundColor(.white).frame(minWidth: 24)
                Button("이동") { host.warp(stage) }
                Spacer()
                Text(host.stateText).font(.caption2).foregroundColor(.gray)
            }
            .buttonStyle(.bordered)
            .padding(8)
            .background(Color.black.opacity(0.55))
            Spacer()
        }
    }
}

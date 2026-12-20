// Step 5a: the real game loop on iOS.
//   GameHost   = owns IosPlatform + GameEngine + CustomUi (FarlandCore)         (Java: MainActivity's setup)
//   GameUIView = CADisplayLink loop + touch forwarding + CoreGraphicsCanvas     (Java: GameSurfaceView)
//   GameScreen = SwiftUI wrapper: launcher overlay (pick data / start / self-check)
//
// Everything runs on the main thread, so the Java `synchronized (engine)` blocks are not needed.

import SwiftUI
import UIKit
import FarlandCore

final class GameHost: ObservableObject {
    let platform = IosPlatform()
    let engine: GameEngine
    private let ui: CustomUi
    private(set) var gamepad: GamepadInput!

    @Published var isLauncher = true
    @Published var ft1Info = ""
    @Published var ft2Info = ""
    /// 공통 설정 (Java OrigConfig). Every change is saved and mirrored into the remaster's preferences at once.
    @Published var settings = LauncherSettings()
    /// Message for the launcher's alert (e.g. "original binary not available on iOS").
    @Published var notice: String? = nil
    /// Running original-binary session (◆ 원본 시작), nil while the launcher / remaster is shown.
    @Published var orig: OrigRunner? = nil
    /// Android v1.0.39 face-button editor, opened from launcher / in-game settings.
    @Published var showFaceEditor = false

    static var appVersion: String {
        let d = Bundle.main.infoDictionary
        return "\(d?["CFBundleShortVersionString"] as? String ?? "?") (\(d?["CFBundleVersion"] as? String ?? "?"))"
    }

    /// Documents/logs (Files app -> On My iPhone -> FarlandTactics -> logs). One file per game start.
    static var logsDirectory: URL { IosPlatform.documentsDir.appendingPathComponent("logs", isDirectory: true) }

    init() {
        FtLog.shared.configure(directory: GameHost.logsDirectory)
        engine = GameEngine(platform: platform, restoreSources: true)
        ui = CustomUi(engine)
        engine.ui = ui
        // Event trace (diagnostic): Documents/event_trace.txt (Files app -> On My iPhone -> FarlandTactics)
        let traceURL = IosPlatform.documentsDir.appendingPathComponent("event_trace.txt")
        try? FileManager.default.removeItem(at: traceURL)
        let writeTrace: (String) -> Void = { line in
            let data = Data((line + "\n").utf8)
            if let h = try? FileHandle(forWritingTo: traceURL) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: traceURL)
            }
        }
        EventVm.traceSink = writeTrace
        SoftwareRenderer.traceSink = writeTrace
        platform.onToast = { [weak self] message in self?.engine.showBanner(message, 2400) }
        platform.onExit = { [weak self] in self?.engine.returnToLauncher() }
        platform.onEditFaces = { [weak self] in self?.showFaceEditor = true }
        platform.onSourcePicked = { [weak self] url, version in
            _ = self?.engine.registerGameSource(url, version, true)
            self?.syncState()
        }
        // Java discoverGameSources(): look inside the app's Documents folder (Files app -> "파랜드 택틱스").
        engine.autoScanDirectories([IosPlatform.documentsDir])
        gamepad = GamepadInput(engine: engine)
        CustomFontManager.loadSaved()
        settings = LauncherSettings.load(platform)
        OrientationLock.mode = settings.screenOrientation
        syncState()
    }

    func syncState() {
        let launcher = engine.state == .launcher
        if launcher != isLauncher {
            isLauncher = launcher
            if launcher {
                settings = LauncherSettings.load(platform)   // the in-game settings may have changed since
                if orig == nil && FtLog.shared.isActive { FtLog.shared.endSession("런처로 돌아감") }
            }
        }
        if engine.ft1SourceInfo != ft1Info { ft1Info = engine.ft1SourceInfo }
        if engine.ft2SourceInfo != ft2Info { ft2Info = engine.ft2SourceInfo }
    }

    /// Java `saveAndSyncSettings()` after a launcher change.
    func mutate(_ change: (inout LauncherSettings) -> Void) {
        var s = settings
        change(&s)
        let orientationChanged = s.screenOrientation != settings.screenOrientation
        settings = s
        s.save(platform)
        engine.config.load(platform)
        if orientationChanged { OrientationLock.apply(s.screenOrientation) }
    }

    /// "★ 리마스터 시작"
    func start(_ version: GameVfs.GameVersion) {
        settings = LauncherSettings.load(platform)   // in-game changes (pad offsets etc.) must not be overwritten by a stale copy
        settings.save(platform)
        engine.config.load(platform)
        let tag = version == .ft1 ? "ft1" : "ft2"
        var header = FtLog.deviceHeader(appVersion: GameHost.appVersion)
        header.append("모드: 리마스터 (\(tag.uppercased()))")
        header.append("데이터 정보: \(version == .ft1 ? ft1Info : ft2Info)")
        header.append("데이터 경로 설정: \(platform.getPreference(version == .ft1 ? "ft1_path" : "ft2_path", ""))")
        header.append("공통 설정: \(settings)")
        FtLog.shared.beginSession(name: "remaster-\(tag)", header: header)
        FtLog.shared.snapshot = { [weak self] in self?.engine.logSnapshot() ?? "(엔진 없음)" }
        FtLog.shared.startWatching(label: "remaster-\(tag)")
        if !engine.launchGame(version) {
            FtLog.shared.e("game", "launchGame 실패")
            FtLog.shared.endSession("시작 실패")
            notice = "게임을 시작하지 못했어요. 데이터 폴더 또는 ZIP을 다시 선택해 주세요."
        }
        syncState()
    }

    /// "◆ 원본 시작": original binary through the native x86/Win32 player (FarlandOrig).
    func startOriginal(_ version: GameVfs.GameVersion) {
        let path = platform.getPreference(version == .ft1 ? "ft1_path" : "ft2_path", "")
        guard !path.isEmpty, hasSource(version) else {
            notice = "게임 데이터 폴더 또는 ZIP을 먼저 선택해 주세요."
            return
        }
        settings = LauncherSettings.load(platform)   // in-game changes (pad offsets etc.) must not be overwritten by a stale copy
        settings.save(platform)
        engine.config.load(platform)
        let tag = version == .ft1 ? "ft1" : "ft2"
        var header = FtLog.deviceHeader(appVersion: GameHost.appVersion)
        header.append("모드: 원본 실행 (\(tag.uppercased()))")
        header.append("데이터 경로 설정: \(path)")
        header.append("공통 설정: \(settings)")
        FtLog.shared.beginSession(name: "orig-\(tag)", header: header)
        let runner = OrigRunner(version: version, sourcePath: path, settings: settings)
        runner.onSettingsChanged = { [weak self] changed in
            guard let self = self else { return }
            var s = LauncherSettings.load(self.platform)   // merge only the in-game fields into the freshest copy
            s.bgmEnabled = changed.bgmEnabled
            s.sfxEnabled = changed.sfxEnabled
            s.bgmVolumePct = changed.bgmVolumePct
            s.padOffsets = changed.padOffsets   // original-mode pad customizer (shared groups sync with remaster)
            s.setFaces(virtual: changed.virtualFace, physical: changed.physicalFace)
            self.settings = s
            s.save(self.platform)
        }
        runner.logPath = FtLog.shared.currentURL?.path
        runner.onFinished = { [weak self] in
            FtLog.shared.endSession("원본 실행 종료")
            self?.orig = nil
            self?.syncState()
        }
        orig = runner
    }

    /// Face editor save: clear held inputs first (Android RemasterActivity), then persist both orders.
    func applyFaces(virtual: String, physical: String) {
        engine.clearHeldInputs()
        mutate { $0.setFaces(virtual: virtual, physical: physical) }
        orig?.updateFaces(virtual: virtual, physical: physical)
    }

    func pickFolder(_ version: GameVfs.GameVersion) { platform.requestPickGameData(version, false) }
    func pickZip(_ version: GameVfs.GameVersion) { platform.requestPickGameData(version, true) }

    func sourceStatus(_ version: GameVfs.GameVersion) -> LauncherSourceStatus {
        guard hasSource(version) else { return .make(.none, path: "", voicePack: false) }
        let path = platform.getPreference(version == .ft1 ? "ft1_path" : "ft2_path", "")
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        let folder = exists ? isDir.boolValue : URL(fileURLWithPath: path).pathExtension.lowercased() != "zip"
        return .make(folder ? .folder : .zip, path: path, voicePack: folder && GameHost.hasVoicePack(path))
    }

    /// Java `hasVoicePack`: DATA/VOICE01.DAT in the game folder (case-insensitive).
    static func hasVoicePack(_ path: String) -> Bool {
        let fm = FileManager.default
        guard let top = try? fm.contentsOfDirectory(atPath: path) else { return false }
        for name in top where name.lowercased() == "data" {
            let dataDir = (path as NSString).appendingPathComponent(name)
            if let files = try? fm.contentsOfDirectory(atPath: dataDir),
               files.contains(where: { $0.lowercased() == "voice01.dat" }) { return true }
        }
        return false
    }

    /// True once a data source for this game was picked / found (the engine stores its path under these keys).
    func hasSource(_ version: GameVfs.GameVersion) -> Bool {
        !platform.getPreference(version == .ft1 ? "ft1_path" : "ft2_path", "").isEmpty
            && !(version == .ft1 ? ft1Info : ft2Info).hasPrefix("미설정")
    }

    /// Opens the data a second time for the self-check (the engine keeps its own handle).
    func openVfsForDiagnostics(_ version: GameVfs.GameVersion) -> GameVfs? {
        let path = platform.getPreference(version == .ft1 ? "ft1_path" : "ft2_path", "")
        if path.isEmpty { return nil }
        return try? GameVfs(source: URL(fileURLWithPath: path), cacheDir: platform.cacheDir)
    }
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
        host.gamepad.releaseAll()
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
        host.gamepad.tick(ProcessInfo.processInfo.systemUptime)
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
    @StateObject private var diag = Diagnostics()
    @State private var diagVfs: GameVfs?
    @State private var showDiag = false

    private var appVersion: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "v\(v) (\(b))"
    }

    var body: some View {
        ZStack {
            GameCanvas(host: host).ignoresSafeArea()
            if let orig = host.orig {
                OrigGameScreen(runner: orig).ignoresSafeArea()
            } else if host.isLauncher {
                LauncherView(host: host, appVersion: appVersion) { version in
                    diagVfs = host.openVfsForDiagnostics(version)
                    showDiag = true
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .statusBar(hidden: true)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }       // no auto-lock while playing
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .sheet(isPresented: $showDiag) { DiagnosticsView(diag: diag, vfs: diagVfs) }
        .sheet(isPresented: $host.showFaceEditor) {
            FaceLayoutSheet(virtual: host.settings.virtualFace, physical: host.settings.physicalFace) { v, p in
                host.applyFaces(virtual: v, physical: p)
            }
        }
    }
}

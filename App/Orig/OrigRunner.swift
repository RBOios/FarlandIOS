// ◆ 원본 시작 — owns the native player (FarlandOrig C API) for one play session.
//   Java equivalent: OrigActivity + NativeBridge + the emulation thread of EmuSurfaceView.
//
// Threads
//   * main        : UI, input forwarding (the native input functions only touch queues)
//   * engine queue: Android v1.0.46 ENGINE_IO parity — one serial queue owns data prep, callback install,
//                   ft_orig_load_game, the voice-pack check, ft_orig_close_game and callback clearing, so a
//                   replaced session's close always runs before the next session's load and the main thread
//                   never blocks reading the game data directory.
//   * emu thread  : loops ft_orig_step_frame(); native modal callbacks (message box / popup / dialog) are called ON this thread and
//                   block here until the SwiftUI layer answered (DispatchSemaphore). Shutdown answers them with the cancel default.

import Foundation
import SwiftUI
import UIKit
import FarlandCore
import FarlandOrig

// MARK: - models shown by the SwiftUI layer

struct OrigMenuItem: Identifiable {
    let id: Int            // command id sent back to the guest (unique per menu)
    let key: Int           // list position (unique key for SwiftUI)
    let text: String
    let enabled: Bool
    let checked: Bool
    let separator: Bool
    let children: [OrigMenuItem]
}

struct OrigMessageBox: Identifiable {
    let id = UUID()
    let title: String
    let text: String
    let flags: Int
}

struct OrigDialogControl: Identifiable {
    let id: Int            // index in the control list (SwiftUI key)
    let ctrlId: Int
    let owner: Int
    let x: Int, y: Int, w: Int, h: Int
    let cls: String
    let enabled: Bool
    let checked: Bool
    let selected: Int
    let text: String
    let items: [String]
    var rangeMin: Int? = nil   // UpDown buddy range (shop quantity etc.)
    var rangeMax: Int? = nil
    var image: UIImage? = nil  // cls IMAGE: FT1 unit-list portrait / element icon (owner-drawn picture)
    var expCurrent = 0, expAdded = 0, expScale = 0  // cls EXP: FT2 DLG 162 experience row
}

struct OrigDialog: Identifiable {
    let id: Int            // hwnd
    let dlgId: Int
    let title: String
    let controls: [OrigDialogControl]
    let revision: Int
}

private struct ModalResult {
    var value = 0
    var type = 0
    var ctrl = 0
    var index = -1
    var owner = 0
    var text = ""
}

enum OrigPhase: Equatable {
    case preparing(Double, String)
    case running
    case failed(String)
}

// MARK: - runner

final class OrigRunner: ObservableObject {
    let version: GameVfs.GameVersion
    let sourcePath: String
    private(set) var settings: LauncherSettings

    @Published var phase: OrigPhase = .preparing(0, "준비 중…")
    @Published var messageBox: OrigMessageBox?
    @Published var popup: [OrigMenuItem]?
    @Published var dialog: OrigDialog?
    @Published var menuOpen = false
    @Published var godMode = false
    @Published var oneHitKill = false
    @Published var infiniteActions = false
    @Published var exp5x = false
    @Published var statusLine: String?
    /// Android OrigConfig.physicalGamepadConnected: hides the virtual pad while a pad is attached.
    @Published var physicalGamepadConnected = false
    /// R2 speed state (Java OrigConfig.r2Held / r2ToggleSpeed), driven by the virtual pad.
    @Published var r2Held = false
    @Published var r2ToggleSpeed = 1
    /// Android v1.0.40: pad presses while an overlay (system menu / dialog / popup /
    /// message box) is open are routed here for list navigation instead of the game
    /// (Java RpgOverlayUi.handlePadButton). Views observe the sequence counter.
    @Published var overlayPadSeq = 0
    private(set) var overlayPadButton: OrigPadButton = .a
    func overlayPad(_ btn: OrigPadButton) {
        overlayPadButton = btn
        overlayPadSeq += 1
    }

    var effectiveSpeed: Int {
        OrigPadLayout.effectiveSpeed(fixed: settings.fixedSpeed, r2HoldMode: settings.r2HoldMode,
                                     r2Held: r2Held, r2Speed: settings.r2Speed, r2ToggleSpeed: r2ToggleSpeed)
    }
    /// Java OrigConfig.shouldShowVirtualPad().
    var showsVirtualPad: Bool { settings.controlMode == 0 && !physicalGamepadConnected }

    /// Called on the main thread when the session is over (quit / "런처로").
    var onFinished: (() -> Void)?
    /// Android v1.0.37 parity: in-game original-mode settings are saved, not reset on relaunch.
    var onSettingsChanged: ((LauncherSettings) -> Void)?

    /// Settings page audio controls: apply now, keep in `settings`, and let the host persist them.
    func updateAudioSettings(bgm: Bool, sfx: Bool, bgmVolumePct: Int) {
        settings.bgmEnabled = bgm
        settings.sfxEnabled = sfx
        settings.bgmVolumePct = max(0, min(100, bgmVolumePct))
        audio.setEnabled(bgm: bgm, sfx: sfx)
        audio.setBgmVolume(settings.bgmVolumePct)
        onSettingsChanged?(settings)
    }
    /// Session log file (FtLog). The native player appends to the same file.
    var logPath: String?

    let audio = OrigAudio()
    private let rasterizer = OrigTextRasterizer()

    /// Android v1.0.46: dedicated single-thread executor for load / voice check / close.
    private static let engineQueue = DispatchQueue(label: "ft.orig.load", qos: .userInitiated)
    /// Android sEngineOwner: only the owning session may close the shared native engine;
    /// a newer session retires the older one first (its close queues ahead of the new load).
    private static weak var engineOwner: OrigRunner?
    private static let ownerLock = NSLock()

    private var gameRoot: URL?
    private var emuThread: Thread?
    private let threadDone = DispatchSemaphore(value: 0)
    /// Guards startClaimed / shutdownClaimed / emuThread and makes the final
    /// "start the emu thread" decision atomic against shutdown (Android cleanedUp).
    private let stateLock = NSLock()
    private var startClaimed = false
    private var shutdownClaimed = false
    private let cancelled = AtomicFlag()
    private let running = AtomicFlag()
    private let paused = AtomicFlag()
    private let stepLock = NSLock()
    private var dialogRevision = 0

    // modal hand-over
    private let modalLock = NSLock()
    private var modalSem: DispatchSemaphore?
    private var modalResult = ModalResult()
    private var modalDefault = ModalResult()
    private var closing = false

    init(version: GameVfs.GameVersion, sourcePath: String, settings: LauncherSettings) {
        self.version = version
        self.sourcePath = sourcePath
        self.settings = settings
        godMode = false
    }

    var saveSlotDir: URL {
        IosPlatform.documentsDir.appendingPathComponent("savestates_orig", isDirectory: true)
            .appendingPathComponent(version.rawValue, isDirectory: true)
    }

    // MARK: start / stop

    /// Android v1.0.46 loading label, shown until the native load finishes.
    private var loadingText: String {
        "파랜드 택틱스 \(version == .ft2 ? "2" : "1")\n원본 데이터를 불러오는 중입니다…"
    }

    func start() {
        // SwiftUI onAppear may fire again (sheet / re-appear): one session loads once.
        stateLock.lock()
        if startClaimed { stateLock.unlock(); return }
        startClaimed = true
        stateLock.unlock()
        // Retire the previous owner first so its close is queued before this load.
        Self.ownerLock.lock()
        let previous = Self.engineOwner
        Self.engineOwner = self
        Self.ownerLock.unlock()
        if let previous = previous, previous !== self { previous.shutdown() }
        FtLog.shared.i("orig", "원본 실행 준비 시작: \(version.rawValue) 원본경로=\(sourcePath)")
        phase = .preparing(0, loadingText)
        let version = self.version, path = self.sourcePath
        Self.engineQueue.async { [weak self] in
            guard let self = self, !self.cancelled.get() else { return }
            var prepareFraction = 0.0
            do {
                let root = try OrigDataPrep.prepare(version: version, sourcePath: path) { f, text in
                    prepareFraction = f
                    DispatchQueue.main.async { if !self.cancelled.get() { self.phase = .preparing(f, text) } }
                }
                if self.cancelled.get() { return }
                let fraction = prepareFraction, text = self.loadingText
                DispatchQueue.main.async { if !self.cancelled.get() { self.phase = .preparing(fraction, text) } }
                self.launchNative(root)
            } catch let f as OrigDataPrep.Failure {
                FtLog.shared.e("orig", "데이터 준비 실패: \(f.message)")
                DispatchQueue.main.async { if !self.cancelled.get() { self.phase = .failed(f.message) } }
            } catch {
                FtLog.shared.e("orig", "데이터 준비 중 오류: \(error)")
                DispatchQueue.main.async { if !self.cancelled.get() { self.phase = .failed("\(error)") } }
            }
        }
    }

    /// Runs on engineQueue only (callback install + native load + voice check stay serialized with close).
    private func launchNative(_ root: URL) {
        if cancelled.get() { return }
        gameRoot = root
        FtLog.shared.i("orig", "데이터 준비 완료: 게임 루트=\(root.path)")
        let fm = IosPlatform.documentsDir.appendingPathComponent("saves_orig", isDirectory: true)
            .appendingPathComponent(version.rawValue, isDirectory: true)
        try? FileManager.default.createDirectory(at: fm, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: saveSlotDir, withIntermediateDirectories: true)
        audio.configure(gameRoot: root, bgm: settings.bgmEnabled, sfx: settings.sfxEnabled, bgmVolume: settings.bgmVolumePct)

        installCallbacks()
        if let p = logPath { ft_orig_log_set_path(p) }
        FtLog.shared.i("orig", "네이티브 플레이어 시작: 설정 speed=\(settings.fixedSpeed) voice=\(settings.voiceMode) bgm=\(settings.bgmEnabled) sfx=\(settings.sfxEnabled) hard/newdata=\(version == .ft2 ? settings.newDataFt2 : settings.hardModeFt1) debug=\(settings.debugMode)")
        var err = [CChar](repeating: 0, count: 512)
        let ft2: Int32 = version == .ft2 ? 1 : 0
        let hardOrNew: Int32 = (version == .ft2 ? settings.newDataFt2 : settings.hardModeFt1) ? 1 : 0
        ft_orig_set_unit_sprite_zoom(settings.unitSpriteZoom ? 1 : 0)
        let ok = ft_orig_load_game(root.path, fm.path, ft2, settings.voiceMode ? 1 : 0, hardOrNew,
                                   settings.debugMode ? 1 : 0, &err, Int32(err.count))
        if ok == 0 {
            // Android finishLoading: a session closed/replaced during load never surfaces its result.
            if cancelled.get() { return }
            let msg = String(cString: err)
            DispatchQueue.main.async { if !self.cancelled.get() { self.phase = .failed(msg.isEmpty ? "원본 게임을 불러오지 못했어요." : msg) } }
            return
        }
        if cancelled.get() { return }   // shutdown queued the close behind this load on engineQueue
        // Android v1.0.46: voice-pack check also runs on the load thread, before the UI starts the game.
        let missingVoice = settings.voiceMode && !Self.hasVoiceData(root)
        let thread = Thread { [weak self] in self?.emuLoop() }
        thread.name = "ft.orig.emu"
        thread.stackSize = 8 << 20
        thread.qualityOfService = .userInteractive
        // Atomic against shutdown: either shutdown already claimed (never start), or it
        // will see emuThread and wait for this thread to observe running == false.
        stateLock.lock()
        if cancelled.get() { stateLock.unlock(); return }
        running.set(true)
        emuThread = thread
        stateLock.unlock()
        DispatchQueue.main.async { if !self.cancelled.get() { self.phase = .running } }
        thread.start()
        if missingVoice {
            // Android v1.0.15: without the voice pack the dialogue voice is silent — tell the user instead of failing silently.
            let name = version == .ft2 ? "2" : "1"
            FtLog.shared.w("orig", "음성팩 없음 (DATA/VOICE01.DAT · WAVE/stage01)")
            let msg = "파랜드 택틱스 \(name): 음성팩이 없어 대사 음성이 나오지 않습니다 (DATA/VOICE01.DAT · WAVE/stage01 필요)"
            DispatchQueue.main.async {
                if self.cancelled.get() { return }
                self.statusLine = msg
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if self.statusLine == msg { self.statusLine = nil } }
            }
        }
    }

    /// Case-insensitive check for DATA/VOICE01.DAT and WAVE/stage01 under the game folder.
    static func hasVoiceData(_ root: URL) -> Bool {
        func child(_ dir: URL, _ name: String) -> Bool {
            let items = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            return items.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        func sub(_ dir: URL, _ name: String) -> URL? {
            let items = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            return items.first { $0.caseInsensitiveCompare(name) == .orderedSame }.map { dir.appendingPathComponent($0) }
        }
        guard let data = sub(root, "DATA"), child(data, "VOICE01.DAT"),
              let wave = sub(root, "WAVE"), child(wave, "stage01") else { return false }
        return true
    }

    /// Stops everything. Safe to call more than once; blocks until the emulation thread has ended.
    /// Android v1.0.46: the native close + callback clearing are queued on engineQueue (behind any
    /// in-flight load, ahead of the next session's load) instead of running on the caller's thread,
    /// and happen even when shutdown arrives before the emu thread ever started.
    func shutdown() {
        stateLock.lock()
        if shutdownClaimed { stateLock.unlock(); return }
        shutdownClaimed = true
        cancelled.set(true)
        let hadThread = emuThread != nil
        stateLock.unlock()
        running.set(false)
        modalLock.lock()
        closing = true
        let sem = modalSem
        modalResult = modalDefault
        modalSem = nil
        modalLock.unlock()
        sem?.signal()
        if hadThread {
            threadDone.wait()
            stateLock.lock(); emuThread = nil; stateLock.unlock()
        }
        Self.ownerLock.lock()
        let isOwner = Self.engineOwner === self
        if isOwner { Self.engineOwner = nil }
        Self.ownerLock.unlock()
        if isOwner {
            // Strong capture keeps the callback `user` pointer valid until callbacks are cleared.
            Self.engineQueue.async { [self] in
                ft_orig_close_game()
                ft_orig_set_callbacks(nil)
                ft_orig_log_set_path("")
            }
        }
        audio.shutdown()
    }

    func finishToLauncher() {
        shutdown()
        DispatchQueue.main.async { self.onFinished?() }
    }

    // MARK: emulation loop

    private func emuLoop() {
        var last = DispatchTime.now().uptimeNanoseconds
        while running.get() {
            if paused.get() {
                Thread.sleep(forTimeInterval: 0.016)
                last = DispatchTime.now().uptimeNanoseconds
                continue
            }
            let now = DispatchTime.now().uptimeNanoseconds
            var dt = Double(now - last) / 1_000_000
            last = now
            dt = min(50, max(1, dt))
            let speed = Float(effectiveSpeed)
            stepLock.lock()
            let alive = ft_orig_step_frame(dt, speed)
            stepLock.unlock()
            if alive == 0 {
                if running.get() { handleEnded() }
                break
            }
            let spent = Double(DispatchTime.now().uptimeNanoseconds - now) / 1_000_000
            if spent < 16 { Thread.sleep(forTimeInterval: (16 - spent) / 1000) }
        }
        threadDone.signal()
    }

    private func handleEnded() {
        var buf = [CChar](repeating: 0, count: 1024)
        let faulted = ft_orig_get_fault(&buf, Int32(buf.count)) != 0
        let msg = faulted ? "원본 게임 실행이 중단됐어요.\n\n\(String(cString: buf))" : nil
        if faulted { FtLog.shared.e("orig", "게임 CPU 오류로 중단: \(String(cString: buf))") }
        else { FtLog.shared.i("orig", "게임이 스스로 종료함 (ExitProcess/창 닫기)") }
        DispatchQueue.main.async {
            if let msg = msg { self.phase = .failed(msg) }
            else { self.finishToLauncher() }
        }
    }

    /// Runs `body` while the emulation thread is between frames. Returns false if the guest is inside a modal.
    @discardableResult
    func whilePaused(_ body: () -> Void) -> Bool {
        paused.set(true)
        defer { paused.set(false) }
        for _ in 0..<60 {
            if stepLock.try() {
                body()
                stepLock.unlock()
                return true
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return false
    }

    var inModal: Bool { ft_orig_in_modal() != 0 }

    func setMenuOpen(_ open: Bool) {
        menuOpen = open
        paused.set(open)
        FtLog.shared.d("orig", "☰ 메뉴 \(open ? "열림(게임 일시정지)" : "닫힘")")
        if open { audio.pause() } else { audio.resume() }
    }

    // MARK: input (thread-safe native queues)

    func pointerMove(_ x: Int, _ y: Int) { ft_orig_mouse_move(Int32(x), Int32(y)) }

    /// Two-frame click like the Android app: move, press now, release ~2 frames later.
    func click(_ x: Int, _ y: Int, button: Int = 0) {
        ft_orig_mouse_move(Int32(x), Int32(y))
        ft_orig_mouse_button(Int32(button), 1, Int32(x), Int32(y))
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.045) {
            ft_orig_mouse_button(Int32(button), 0, Int32(x), Int32(y))
        }
    }

    func menuCommand(_ id: Int) {
        FtLog.shared.i("orig", "메뉴 명령 전송 id=\(id)")
        ft_orig_menu_command(Int32(id))
    }
    func key(_ vk: Int) {
        ft_orig_key(Int32(vk), 1)
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.045) { ft_orig_key(Int32(vk), 0) }
    }
    var cursor: (Int, Int) { (Int(ft_orig_cursor_x()), Int(ft_orig_cursor_y())) }

    // MARK: virtual pad input (Java EmuSurfaceView.padListener)

    /// D-pad tile step; the native side computes the height-adjusted tile center.
    func tileStep(_ dx: Int, _ dy: Int) { ft_orig_tile_step(Int32(dx), Int32(dy)) }
    /// Mouse press/release at the current native cursor (A = left, B = right).
    func mouseButton(_ button: Int, down: Bool) {
        let c = cursor
        ft_orig_mouse_button(Int32(button), down ? 1 : 0, Int32(c.0), Int32(c.1))
    }
    func keyDown(_ vk: Int) { ft_orig_key(Int32(vk), 1) }
    func keyUp(_ vk: Int) { ft_orig_key(Int32(vk), 0) }
    /// R1: jump to the next unacted ally (native ends the turn when none are left).
    func padNextUnacted() { if unactedAllies >= 0 { jumpNextUnactedAlly() } }
    /// Persist customized pad offsets through the host (shared with the remaster groups 0...5).
    /// Android v1.0.39: face orders edited in original-mode settings (persisted via the host).
    func updateFaces(virtual: String, physical: String) {
        settings.setFaces(virtual: virtual, physical: physical)
        objectWillChange.send()
        onSettingsChanged?(settings)
    }
    func updatePadOffsets(_ offsets: [Float]) {
        settings.padOffsets = offsets
        onSettingsChanged?(settings)
    }
    var unactedAllies: Int { Int(ft_orig_unacted_allies()) }
    func jumpNextUnactedAlly() { ft_orig_jump_next_unacted_ally() }
    /// Android v1.0.11: drag-to-scroll — moves the battle camera by (dx, dy) game pixels via the native SetCameraCenter.
    func panCamera(_ dx: Int, _ dy: Int) { if dx != 0 || dy != 0 { ft_orig_pan_camera(Int32(dx), Int32(dy)) } }

    func copyFrame(into dst: UnsafeMutablePointer<UInt8>) -> Bool { ft_orig_blit_rgba(dst) != 0 }

    // MARK: save states / cheats

    func slotURL(_ n: Int) -> URL { saveSlotDir.appendingPathComponent("slot\(n).ftstate") }
    func slotExists(_ n: Int) -> Bool { FileManager.default.fileExists(atPath: slotURL(n).path) }

    func saveState(_ n: Int) {
        var ok = false
        let done = whilePaused { ok = ft_orig_save_state(slotURL(n).path) != 0 }
        FtLog.shared.log(done && ok ? .info : .error, "orig", "세이브스테이트 저장 슬롯\(n) 일시정지성공=\(done) 결과=\(ok) 파일=\(slotURL(n).path)")
        flash(done && ok ? "슬롯 \(n)에 저장했어요." : "저장하지 못했어요.")
    }

    func loadState(_ n: Int) {
        guard slotExists(n) else { flash("슬롯 \(n)이 비어 있어요."); return }
        var ok = false
        let done = whilePaused { ok = ft_orig_load_state(slotURL(n).path) != 0 }
        FtLog.shared.log(done && ok ? .info : .error, "orig", "세이브스테이트 불러오기 슬롯\(n) 일시정지성공=\(done) 결과=\(ok)")
        flash(done && ok ? "슬롯 \(n)을 불러왔어요." : "불러오지 못했어요.")
    }

    func applyCheats() {
        FtLog.shared.i("orig", "치트 설정 god=\(godMode) oneHit=\(oneHitKill) infiniteActions=\(infiniteActions) exp5x=\(exp5x)")
        ft_orig_set_cheats(godMode ? 1 : 0, oneHitKill ? 1 : 0, infiniteActions ? 1 : 0, exp5x ? 1 : 0)
    }

    func cheatAction(_ a: Int) {
        FtLog.shared.i("orig", "치트 동작 action=\(a)")
        whilePaused { ft_orig_cheat_action(Int32(a)) }
    }

    func flash(_ s: String) {
        DispatchQueue.main.async {
            self.statusLine = s
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { if self.statusLine == s { self.statusLine = nil } }
        }
    }

    // MARK: modal hand-over

    private func block(default d: ModalResult) -> ModalResult {
        let sem = DispatchSemaphore(value: 0)
        modalLock.lock()
        if closing || !running.get() { modalLock.unlock(); return d }
        modalSem = sem
        modalDefault = d
        modalResult = d
        modalLock.unlock()
        sem.wait()
        modalLock.lock()
        let r = modalResult
        modalLock.unlock()
        return r
    }

    private func answer(_ r: ModalResult) {
        modalLock.lock()
        let sem = modalSem
        if sem != nil { modalResult = r; modalSem = nil }
        modalLock.unlock()
        sem?.signal()
    }

    // answers from the UI
    func answerMessageBox(_ result: Int) {
        FtLog.shared.i("orig-ui", "메시지 박스 응답=\(result)")
        messageBox = nil; var r = ModalResult(); r.value = result; answer(r)
    }
    func answerPopup(_ id: Int) {
        FtLog.shared.i("orig-ui", "팝업 메뉴 선택 id=\(id)")
        popup = nil; var r = ModalResult(); r.value = id; answer(r)
    }
    func answerDialog(type: Int, ctrl: Int, index: Int, owner: Int, text: String = "") {
        var r = ModalResult()
        r.type = type; r.ctrl = ctrl; r.index = index; r.owner = owner; r.text = text
        FtLog.shared.i("orig-ui", "대화상자 응답 type=\(type) ctrl=\(ctrl) index=\(index) owner=\(owner) text='\(text.prefix(60))'")
        answer(r)
    }

    // MARK: native callbacks (emulation thread)

    fileprivate func onMessageBox(_ title: String, _ text: String, _ flags: Int) -> Int {
        let def = (flags & 0x0F) == 4 ? 7 : 2
        var d = ModalResult(); d.value = def
        let box = OrigMessageBox(title: title, text: text, flags: flags)
        FtLog.shared.i("orig-ui", "메시지 박스 표시 flags=0x\(String(flags, radix: 16)) 제목='\(title)' 내용='\(text.prefix(300))' (사용자 응답 대기)")
        DispatchQueue.main.async { if self.running.get() { self.messageBox = box } }
        return block(default: d).value
    }

    fileprivate func onPopup(_ items: [OrigMenuItem]) -> Int {
        FtLog.shared.i("orig-ui", "팝업 메뉴 표시 항목수=\(items.count) (사용자 선택 대기)")
        DispatchQueue.main.async { if self.running.get() { self.popup = items } }
        return block(default: ModalResult()).value
    }

    fileprivate func onDialogStep(hwnd: Int, dlgId: Int, title: String, controls: [OrigDialogControl]) -> ModalResult {
        dialogRevision += 1
        FtLog.shared.limited(.info, "orig-ui", key: "dlg\(dlgId)#\(controls.count)", max: 3, "대화상자 표시 dlg=\(dlgId) hwnd=\(hwnd) 제목='\(title)' 컨트롤수=\(controls.count) (사용자 입력 대기)")
        let dlg = OrigDialog(id: hwnd, dlgId: dlgId, title: title, controls: controls, revision: dialogRevision)
        DispatchQueue.main.async { if self.running.get() { self.dialog = dlg } }
        var d = ModalResult(); d.owner = hwnd
        return block(default: d)
    }

    fileprivate func onDialogClose(_ hwnd: Int) {
        DispatchQueue.main.async { if self.dialog?.id == hwnd { self.dialog = nil } }
    }

    fileprivate func onPlay(_ id: Int, _ data: Data, _ rate: Int, _ ch: Int, _ bits: Int, _ loop: Bool, _ vol: Int) {
        audio.playPcm(id: id, data: data, rate: rate, channels: ch, bits: bits, loop: loop, volume: vol)
    }

    fileprivate func onRasterize(_ cp949: [UInt8], _ px: Int, _ bold: Bool, _ needPixels: Bool) -> (Int, Int, [UInt8]?) {
        rasterizer.rasterize(cp949: cp949, fontPx: px, bold: bold, needPixels: needPixels)
    }

    // MARK: install C callbacks

    private func installCallbacks() {
        var cb = FtOrigCallbacks()
        cb.user = Unmanaged.passUnretained(self).toOpaque()

        cb.rasterize_text = { user, cp, len, px, bold, need, outW, outH, buf, cap in
            let r = OrigRunner.from(user)
            let bytes: [UInt8] = (cp != nil && len > 0) ? Array(UnsafeBufferPointer(start: cp, count: Int(len))) : []
            let wantPixels = need != 0 && buf != nil
            let res = r.onRasterize(bytes, Int(px), bold != 0, wantPixels)
            outW?.pointee = Int32(res.0)
            outH?.pointee = Int32(res.1)
            if wantPixels, let a = res.2, let buf = buf, res.0 * res.1 <= Int(cap), a.count >= res.0 * res.1 {
                a.withUnsafeBufferPointer { src in
                    if let base = src.baseAddress { buf.update(from: base, count: res.0 * res.1) }
                }
            }
        }
        cb.play_pcm = { user, id, pcm, len, rate, ch, bits, loop, vol in
            guard let pcm = pcm, len > 0 else { return }
            OrigRunner.from(user).onPlay(Int(id), Data(bytes: pcm, count: Int(len)), Int(rate), Int(ch), Int(bits), loop != 0, Int(vol))
        }
        cb.stop_pcm = { user, id in OrigRunner.from(user).audio.stopPcm(id: Int(id)) }
        cb.bgm_play = { user, rel, loop in
            guard let rel = rel else { return }
            OrigRunner.from(user).audio.playBgm(String(cString: rel), loop: loop != 0)
        }
        cb.bgm_stop = { user in OrigRunner.from(user).audio.stopBgm() }
        cb.bgm_volume = { _, _ in }    // the launcher's BGM volume is used; the guest's own volume calls are ignored like on Android

        cb.message_box = { user, t, tl, x, xl, flags in
            let r = OrigRunner.from(user)
            let title = OrigRunner.text(t, Int(tl))
            let body = OrigRunner.text(x, Int(xl))
            return Int32(r.onMessageBox(title, body, Int(flags)))
        }
        cb.popup_menu = { user, json, _, _ in
            guard let json = json else { return 0 }
            let items = OrigRunner.parseMenu(Data(String(cString: json).utf8))
            return Int32(OrigRunner.from(user).onPopup(items))
        }
        cb.dialog_step = { user, hwnd, dlgId, t, tl, json, outAction, textBuf, textCap in
            let r = OrigRunner.from(user)
            let title = OrigRunner.text(t, Int(tl))
            let controls = json.map { OrigRunner.parseControls(Data(String(cString: $0).utf8)) } ?? []
            let res = r.onDialogStep(hwnd: Int(hwnd), dlgId: Int(dlgId), title: title, controls: controls)
            if let out = outAction {
                out[0] = Int32(res.type); out[1] = Int32(res.ctrl); out[2] = Int32(res.index)
                out[3] = Int32(res.owner != 0 ? res.owner : Int(hwnd))
            }
            if let tb = textBuf, textCap > 1 {
                let bytes = Array(res.text.utf8.prefix(Int(textCap) - 1))
                for (i, b) in bytes.enumerated() { tb[i] = CChar(bitPattern: b) }
                tb[bytes.count] = 0
            }
        }
        cb.dialog_close = { user, hwnd in OrigRunner.from(user).onDialogClose(Int(hwnd)) }
        ft_orig_set_callbacks(&cb)
    }

    // MARK: parsing helpers

    private static func from(_ user: UnsafeMutableRawPointer?) -> OrigRunner {
        Unmanaged<OrigRunner>.fromOpaque(user!).takeUnretainedValue()
    }

    /// First byte 0x01 = CP949 payload, otherwise UTF-8.
    static func text(_ p: UnsafePointer<UInt8>?, _ len: Int) -> String {
        guard let p = p, len > 0 else { return "" }
        let bytes = Array(UnsafeBufferPointer(start: p, count: len))
        return decodeGuestText(bytes)
    }

    static func decodeGuestText(_ bytes: [UInt8]) -> String {
        if bytes.first == 1 { return TextCodec.decode(bytes.dropFirst(), as: TextCodec.cp949) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func hexBytes(_ s: String) -> [UInt8] {
        var out: [UInt8] = []
        var hi: UInt8? = nil
        for u in s.utf8 {
            let v: UInt8
            switch u {
            case 48...57: v = u - 48
            case 97...102: v = u - 87
            case 65...70: v = u - 55
            default: continue
            }
            if let h = hi { out.append(h << 4 | v); hi = nil } else { hi = v }
        }
        return out
    }

    private static func jsonText(_ o: [String: Any]) -> String {
        if let h = o["hex"] as? String { return TextCodec.decode(hexBytes(h)[...], as: TextCodec.cp949) }
        return o["txt"] as? String ?? ""
    }

    private static func int(_ any: Any?) -> Int { (any as? NSNumber)?.intValue ?? 0 }
    private static func bool(_ any: Any?) -> Bool { (any as? NSNumber)?.boolValue ?? false }

    static func parseMenu(_ data: Data) -> [OrigMenuItem] {
        guard let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return menuItems(arr)
    }

    private static func menuItems(_ arr: [[String: Any]]) -> [OrigMenuItem] {
        arr.enumerated().map { (i, o) in
            let subs = (o["sub"] as? [[String: Any]]).map { menuItems($0) } ?? []
            return OrigMenuItem(id: int(o["id"]), key: i, text: jsonText(o).replacingOccurrences(of: "&", with: ""),
                                enabled: o["en"] == nil ? true : bool(o["en"]), checked: bool(o["ck"]),
                                separator: bool(o["sep"]), children: subs)
        }
    }

    static func parseControls(_ data: Data) -> [OrigDialogControl] {
        guard let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return arr.enumerated().map { (i, o) in
            let items = (o["items"] as? [[String: Any]])?.map { jsonText($0) } ?? []
            var picture: UIImage? = nil
            if let imgId = o["imgid"] as? String { picture = OrigRunner.dialogImage(id: imgId, o) }
            return OrigDialogControl(id: i, ctrlId: int(o["id"]), owner: int(o["own"]),
                                     x: int(o["x"]), y: int(o["y"]), w: int(o["w"]), h: int(o["h"]),
                                     cls: (o["cls"] as? String ?? "").uppercased(),
                                     enabled: o["en"] == nil ? true : bool(o["en"]), checked: bool(o["ck"]),
                                     selected: o["sel"] == nil ? -1 : int(o["sel"]), text: jsonText(o), items: items,
                                     rangeMin: o["rmin"] == nil ? nil : int(o["rmin"]),
                                     rangeMax: o["rmax"] == nil ? nil : int(o["rmax"]), image: picture,
                                     expCurrent: int(o["exp"]), expAdded: int(o["share"]), expScale: int(o["scale"]))
        }
    }

    private static var dialogImages: [String: UIImage] = [:]
    private static let dialogImagesLock = NSLock()

    /// Decodes an owner-drawn dialog picture (base64 RGB, sent once per distinct image) and caches it by id.
    private static func dialogImage(id: String, _ o: [String: Any]) -> UIImage? {
        dialogImagesLock.lock(); defer { dialogImagesLock.unlock() }
        if let c = dialogImages[id] { return c }
        guard let b64 = o["img"] as? String, let raw = Data(base64Encoded: b64) else { return nil }
        let iw = int(o["iw"]), ih = int(o["ih"])
        guard iw > 0, ih > 0, raw.count >= iw * ih * 3 else { return nil }
        var rgba = [UInt8](repeating: 255, count: iw * ih * 4)
        raw.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            for k in 0..<(iw * ih) {
                rgba[k * 4] = p[k * 3]; rgba[k * 4 + 1] = p[k * 3 + 1]; rgba[k * 4 + 2] = p[k * 3 + 2]
            }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let cg = CGImage(width: iw, height: ih, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: iw * 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        let img = UIImage(cgImage: cg)
        dialogImages[id] = img
        return img
    }
}

/// Tiny lock-protected Bool shared between threads.
final class AtomicFlag {
    private let lock = NSLock()
    private var value = false
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
}

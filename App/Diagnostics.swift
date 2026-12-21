// On-device self-check. Runs the same real-data checks as RealDataSmokeTests / RealDataRenderSmokeTests /
// RealDataPathfinderTests, but inside the app, so the port can be verified from an iPhone/iPad without a Mac.
//
// Crash breadcrumbs: before every heavy step the current step is stored in UserDefaults. If the app dies in the
// middle of a check (a Swift trap cannot be caught), the next launch shows the step that was running.

import AVFoundation
import SwiftUI
import UIKit
import FarlandCore

final class Diagnostics: ObservableObject {
    @Published var lines: [String] = []
    @Published var running = false
    @Published var previousCrash: String?

    private static let stepKey = "diag.currentStep"
    private static let runKey = "diag.running"
    private let previewQueue = DispatchQueue(label: "ft.diag.ogg")

    init() {
        let d = UserDefaults.standard
        if d.bool(forKey: Self.runKey) {
            previousCrash = d.string(forKey: Self.stepKey) ?? "(알 수 없음)"
            d.set(false, forKey: Self.runKey)
        }
    }

    var report: String { lines.joined(separator: "\n") }

    /// Plays a few real music/*.ogg tracks (first, middle, last; 4 s each) so the SFBAudioEngine path can be heard.
    func previewOgg(vfs: GameVfs) {
        guard !running else { return }
        running = true
        previousCrash = nil
        lines.append("")
        lines.append("── ogg 들어보기 (곡마다 4초)")
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: Self.runKey)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            func say(_ s: String) { DispatchQueue.main.async { self.lines.append(s) } }
            func finish() {
                defaults.set(false, forKey: Self.runKey)
                DispatchQueue.main.async { self.running = false }
            }
            let all = vfs.listFiles("music", ".ogg")
            guard !all.isEmpty else {
                say("music/*.ogg 가 없어요 (FT1이거나 ogg가 없는 데이터)")
                finish()
                return
            }
            var picks = [all[0]]
            if all.count > 2 { picks.append(all[all.count / 2]) }
            if all.count > 1 { picks.append(all[all.count - 1]) }
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default, options: [])
            try? session.setActive(true)
            let player = self.previewQueue.sync { OggBgmPlayer(queue: self.previewQueue) }
            var failed = 0
            for path in picks {
                defaults.set("ogg 들어보기 \(path)", forKey: Self.stepKey)
                guard let url = vfs.fileForStreaming(path) else {
                    say("FAIL  파일 준비 실패: \(path)")
                    failed += 1
                    continue
                }
                if self.previewQueue.sync(execute: { player.start(url) }) {
                    say("▶ 재생 중: \(path) — 소리가 나는지 들어보세요")
                    Thread.sleep(forTimeInterval: 4)
                } else {
                    say("FAIL  재생 시작 실패: \(path)")
                    failed += 1
                }
                self.previewQueue.sync { player.stop() }
            }
            say(failed == 0 ? "PASS  ogg \(picks.count)곡 재생 시작 성공 (실제로 소리가 났는지는 귀로 확인)" : "FAIL  ogg 재생 실패 \(failed)곡")
            finish()
        }
    }

    func run(vfs: GameVfs) {
        guard !running else { return }
        running = true
        lines = []
        previousCrash = nil
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: Self.runKey)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let started = Date()
            var passes = 0
            var failures = 0

            func say(_ s: String) { DispatchQueue.main.async { self.lines.append(s) } }
            func step(_ s: String) { defaults.set(s, forKey: Self.stepKey) }
            func check(_ ok: Bool, _ msg: String) {
                say((ok ? "PASS  " : "FAIL  ") + msg)
                if ok { passes += 1 } else { failures += 1 }
            }
            func section(_ s: String) { say(""); say("── \(s)"); step(s) }

            let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            say("자체 점검 시작 (앱 \(appVersion), iOS \(UIDevice.current.systemVersion), \(UIDevice.current.model))")

            // 1. VFS
            section("1. 데이터 열기")
            say("버전 \(vfs.version.rawValue), 파일 \(vfs.fileCount)개, zip=\(vfs.isZip)")
            check(vfs.version != .unknown, "게임 버전 인식")
            let minFiles = vfs.version == .ft1 ? 2500 : 3000
            check(vfs.fileCount > minFiles, "파일 수 > \(minFiles) (\(vfs.fileCount))")
            let size = (try? FileManager.default.attributesOfItem(atPath: vfs.sourceURL.path)[.size] as? NSNumber)?.int64Value
            say("원본 크기: \(size.map { "\($0) bytes" } ?? "알 수 없음")")
            say("참고(개발에 쓴 기준 zip): FT1 파일 3376 / SZDD 980 / 115272236 bytes,  FT2 파일 4200 / SZDD 1078 / 350223141 bytes")

            // 2. every file readable, every SZDD inflates to its declared size
            section("2. 모든 파일 읽기 + SZDD 해제")
            let all = vfs.listFiles("", nil)
            var szdd = 0
            var bad: [String] = []
            var perFolder: [String: (files: Int, szdd: Int)] = [:]
            for (i, p) in all.enumerated() {
                step("read \(p)")
                let top = p.contains("/") ? String(p.split(separator: "/", maxSplits: 1)[0]) : "(root)"
                var entry = perFolder[top] ?? (0, 0)
                entry.files += 1
                guard let raw = vfs.readRaw(p) else { perFolder[top] = entry; bad.append("읽기 실패: \(p)"); continue }
                if SzddDecompressor.isSzdd(raw) {
                    szdd += 1
                    entry.szdd += 1
                    step("szdd \(p)")
                    if SzddDecompressor.decompress(raw).count != Bytes.s32(raw, 10) { bad.append("크기 불일치: \(p)") }
                }
                perFolder[top] = entry
                if i % 1000 == 999 { say("   … \(i + 1)/\(all.count)") }
            }
            check(bad.isEmpty, "\(all.count)개 읽기, SZDD \(szdd)개 해제 크기 일치")
            bad.prefix(10).forEach { say("   ! \($0)") }
            let minSzdd = vfs.version == .ft1 ? 800 : 900
            check(szdd > minSzdd, "SZDD 파일 수 > \(minSzdd) (\(szdd))")
            say("   폴더별 파일 수 / SZDD 수:")
            for (name, v) in perFolder.sorted(by: { $0.value.files > $1.value.files }) {
                say("   · \(name): \(v.files) / \(v.szdd)")
            }

            // 3. BMP decode (informational: unsupported formats return nil like the Java)
            section("3. BMP 디코드")
            let bmps = vfs.listFiles("", ".bmp")
            var decoded = 0
            var failedBmp: [String] = []
            for p in bmps {
                step("bmp \(p)")
                if BmpImage.decode(vfs.readDecompressed(p)) != nil { decoded += 1 } else { failedBmp.append(p) }
            }
            check(!bmps.isEmpty && decoded * 100 >= bmps.count * 95, "BMP \(decoded)/\(bmps.count) 디코드 성공 (95% 이상)")
            failedBmp.prefix(8).forEach { say("   · 디코드 못한 파일: \($0)") }

            // 4. GameData
            section("4. 게임 데이터 표")
            step("GameData.load")
            let gd = GameData.load(vfs, hard: false, newData: false)
            check(gd.races.count > 60, "종족 \(gd.races.count)개 (> 60)")
            check(gd.items.count > 100, "아이템 \(gd.items.count)개 (> 100)")
            check(gd.magics.count > 50, "마법 \(gd.magics.count)개 (> 50)")
            check(!gd.openingText.isEmpty, "오프닝 텍스트")

            // 5. maps: load + render
            section("5. 맵 로드 + 렌더")
            let renderer = SoftwareRenderer()
            var mapIds: [Int] = []
            for p in vfs.listFiles("map", ".map") {
                let name = (p as NSString).lastPathComponent
                if let id = Int(name.dropFirst(5).dropLast(4)) { mapIds.append(id) }
            }
            mapIds.sort()
            var loaded = 0
            var flat: [String] = []
            var missing: [Int] = []
            let renderStart = Date()
            for id in mapIds {
                step("map \(id) load")
                guard let map = Fm2Map.load(vfs, id) else { missing.append(id); continue }
                loaded += 1
                step("map \(id) render")
                renderer.renderMap(map, camX: max(map.camMinX, map.originX - 320), camY: max(map.camMinY, map.originY), isFt2: vfs.version == .ft2)
                if Set(renderer.fb).count <= 4 {
                    let parts = map.tiles.reduce(0) { $0 + ($1?.parts.count ?? 0) }
                    let walkable = map.tiles.reduce(0) { $0 + (($1?.isWalkableBase() ?? false) ? 1 : 0) }
                    flat.append("맵\(id) (타일 조각 \(parts)개, 이동 가능 \(walkable)칸)")
                }
            }
            let per = mapIds.isEmpty ? 0 : Date().timeIntervalSince(renderStart) / Double(mapIds.count)
            check(loaded > 30 && missing.isEmpty, "맵 \(loaded)/\(mapIds.count) 로드 (> 30)")
            // Informational: some maps are legitimately (almost) empty — e.g. FT2 stage90 has no picture at all.
            say("   색이 4개 이하로 그려진 맵 \(flat.count)개 (정보용: 빈 연출용 맵이면 정상)")
            flat.forEach { say("   · \($0)") }
            say(String(format: "   맵 1장 로드+렌더 평균 %.0f ms", per * 1000))

            // 6. title screen
            section("6. 타이틀 화면")
            step("title")
            if let title = BmpImage.decode(vfs.readDecompressed("bmp/title.bmp")) {
                renderer.renderTitle(title, fade: 0)
                check(Set(renderer.fb).count > 16, "타이틀이 단색이 아님")
            } else {
                check(false, "bmp/title.bmp 디코드")
            }

            // 7. sprites
            section("7. 스프라이트(.apd)")
            let apds = vfs.listFiles("sprite", ".apd")
            var sprites = 0
            var emptyAnims = 0
            var failedApd: [String] = []
            for p in apds {
                step("apd \(p)")
                if let s = ApdSprite.load(vfs, p) {
                    sprites += 1
                    if s.anims.isEmpty { emptyAnims += 1 }
                } else {
                    failedApd.append(p)
                }
            }
            check(sprites > 100, "스프라이트 \(sprites)/\(apds.count) 로드 (> 100)")
            check(failedApd.isEmpty, "로드 못한 .apd 없음")
            failedApd.prefix(8).forEach { say("   ! \($0)") }
            say("   애니메이션이 하나도 없는 스프라이트: \(emptyAnims)개 (정보용)")

            // 8. pathfinder invariants on real maps
            section("8. 이동 범위 계산")
            var pathProblems: [String] = []
            for id in 1...20 {
                step("pathfinder map \(id)")
                guard let map = Fm2Map.load(vfs, id) else { continue }
                var tried = 0
                outer: for y in 0..<map.gridSize {
                    for x in 0..<map.gridSize {
                        guard let t = map.getTile(x, y), t.blockA == 0, t.terrain > 0 else { continue }
                        let u = FarlandCore.Unit()
                        u.unitId = 1; u.curHp = 10; u.maxHp = 10; u.mapX = x; u.mapY = y; u.raceId = 1
                        let mm = Pathfinder.computeMoveRange(map, gd, u, [u])
                        if !mm.canReach(x, y) { pathProblems.append("맵\(id) (\(x),\(y)) 시작칸 도달 불가") }
                        for tile in mm.reachableTiles {
                            if mm.cost[tile[1] * map.gridSize + tile[0]] > u.getMovePoints(gd) {
                                pathProblems.append("맵\(id) 이동력 초과 \(tile)")
                            }
                            let path = mm.getPath(tile[0], tile[1])
                            if path.first != [x, y] || path.last != tile { pathProblems.append("맵\(id) 경로 양끝 불일치 \(tile)") }
                            for (a, b) in zip(path, path.dropFirst()) where Pathfinder.manhattan(a[0], a[1], b[0], b[1]) != 1 {
                                pathProblems.append("맵\(id) 경로가 끊김 \(tile)")
                            }
                        }
                        tried += 1
                        if tried >= 5 { break outer }
                    }
                }
            }
            check(pathProblems.isEmpty, "이동 범위/경로 규칙 위반 없음")
            pathProblems.prefix(8).forEach { say("   ! \($0)") }

            // 9. ogg BGM (Farland Tactics 2: music/trackNN.ogg, played through SFBAudioEngine)
            section("9. ogg BGM")
            let oggs = vfs.listFiles("music", ".ogg")
            if oggs.isEmpty {
                say("   music/*.ogg 없음 (정보용: FT1에는 없음)")
            } else {
                var opened = 0
                var badOgg: [String] = []
                var oggOnly = 0
                for p in oggs {
                    step("ogg \(p)")
                    if let url = vfs.fileForStreaming(p), let info = OggProbe.describe(url) {
                        opened += 1
                        if opened <= 2 { say("   \(p): \(info)") }
                    } else {
                        badOgg.append(p)
                    }
                    if !vfs.exists("bgm/" + (p as NSString).lastPathComponent.replacingOccurrences(of: ".ogg", with: ".mp3")) { oggOnly += 1 }
                }
                check(badOgg.isEmpty, "ogg \(opened)/\(oggs.count) 열기 성공")
                badOgg.prefix(8).forEach { say("   ! \($0)") }
                say("   mp3 없이 ogg만 있는 트랙: \(oggOnly)개 (mp3가 있는 트랙은 mp3가 먼저 재생돼서 ogg는 쓰이지 않아요)")
                say("   실제로 들어보려면 아래 'ogg 들어보기'를 누르세요.")
            }

            // summary
            say("")
            say(String(format: "== 완료: PASS %d / FAIL %d, %.1f초", passes, failures, Date().timeIntervalSince(started)))
            defaults.set(false, forKey: Self.runKey)
            DispatchQueue.main.async { self.running = false }
        }
    }
}

struct DiagnosticsView: View {
    @ObservedObject var diag: Diagnostics
    let vfs: GameVfs?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 8) {
                if let crash = diag.previousCrash {
                    Text("⚠️ 지난 점검이 중간에 멈췄어요. 멈춘 단계: \(crash)")
                        .font(.footnote).foregroundColor(.orange)
                }
                if vfs == nil {
                    Text("먼저 메인 화면에서 게임 데이터(ZIP/폴더)를 열어주세요.").font(.footnote)
                }
                ScrollView {
                    Text(diag.report.isEmpty ? "점검 시작을 누르면 실제 데이터로 로더·렌더러·이동 계산을 검사해요." : diag.report)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                HStack {
                    Button(diag.running ? "점검 중…" : "점검 시작") {
                        if let v = vfs { diag.run(vfs: v) }
                    }
                    .disabled(vfs == nil || diag.running)
                    Button("ogg 들어보기") {
                        if let v = vfs { diag.previewOgg(vfs: v) }
                    }
                    .disabled(vfs == nil || diag.running)
                    Button("결과 복사") { UIPasteboard.general.string = diag.report }
                        .disabled(diag.lines.isEmpty)
                }
                .buttonStyle(.bordered)
            }
            .padding()
            .navigationTitle("자체 점검")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { Button("닫기") { dismiss() } }
            }
        }
    }
}

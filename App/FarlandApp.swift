// Step 3 milestone app: pick FT1/FT2 zip (or an extracted folder) -> title screen at 640x480,
// then a map viewer (drag to pan, buttons to switch map). Game loop / input arrive in steps 4-5.
// Add these files to an iOS App target that depends on the FarlandCore package product.

import SwiftUI
import UIKit
import UniformTypeIdentifiers
import FarlandCore

@main
struct FarlandApp: App {
    var body: some Scene {
        WindowGroup { RootView().background(Color.black).ignoresSafeArea() }
    }
}

enum ViewerMode { case title, map }

final class Session: ObservableObject {
    @Published var status = "게임 데이터(ZIP 또는 폴더)를 선택하세요"
    @Published var mapIds: [Int] = []
    @Published var mapIndex = 0
    @Published var mode: ViewerMode = .title

    let renderer = SoftwareRenderer()
    private(set) var vfs: GameVfs?
    private var scopedURL: URL?
    private var title: BmpImage?
    private var map: Fm2Map?
    var camX = 0
    var camY = 0

    func open(_ url: URL) {
        close()
        if url.startAccessingSecurityScopedResource() { scopedURL = url }
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        do {
            let v = try GameVfs(source: url, cacheDir: cache)
            vfs = v
            title = BmpImage.decode(v.readDecompressed("bmp/title.bmp"))
            mapIds = v.listFiles("map", ".map").compactMap { p -> Int? in
                let name = (p as NSString).lastPathComponent          // stageNN.map
                return Int(name.dropFirst(5).dropLast(4))
            }.sorted()
            mapIndex = 0
            mode = .title
            status = "\(v.version.rawValue) 로드됨: 파일 \(v.fileCount)개, 맵 \(mapIds.count)개"
        } catch {
            status = "열기 실패: \(error)"
        }
    }

    func close() {
        vfs?.close(); vfs = nil
        scopedURL?.stopAccessingSecurityScopedResource(); scopedURL = nil
        title = nil; map = nil; mapIds = []
    }

    func showMap(offset: Int) {
        guard let v = vfs, !mapIds.isEmpty else { return }
        mapIndex = (mapIndex + offset + mapIds.count) % mapIds.count
        let id = mapIds[mapIndex]
        map = Fm2Map.load(v, id)
        if let m = map {
            camX = max(m.camMinX, min(m.camMaxX, m.originX - 320))
            camY = max(m.camMinY, min(m.camMaxY, m.originY))
            mode = .map
            status = "stage\(String(format: "%02d", id)) (\(m.w)x\(m.h))"
        } else {
            status = "stage\(String(format: "%02d", id)) 로드 실패"
        }
    }

    func pan(dx: Int, dy: Int) {
        guard let m = map else { return }
        camX = max(m.camMinX, min(m.camMaxX, camX - dx))
        camY = max(m.camMinY, min(m.camMaxY, camY - dy))
    }

    /// Called every display frame (main thread).
    func renderFrame() {
        switch mode {
        case .title:
            renderer.renderTitle(title, fade: 0)
        case .map:
            if let m = map { renderer.renderMap(m, camX: camX, camY: camY) }
        }
    }
}

struct RootView: View {
    @StateObject private var session = Session()
    @State private var picking = false

    var body: some View {
        VStack(spacing: 0) {
            FrameView(session: session)
                .aspectRatio(640.0 / 480.0, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(session.status).font(.footnote).foregroundColor(.white).padding(6)
            HStack {
                Button("열기") { picking = true }
                Button("타이틀") { session.mode = .title }
                Button("◀ 맵") { session.showMap(offset: -1) }
                Button("맵 ▶") { session.showMap(offset: 1) }
            }
            .buttonStyle(.bordered)
            .padding(.bottom, 8)
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.zip, .folder]) { result in
            if case .success(let url) = result { session.open(url) }
        }
    }
}

/// Displays SoftwareRenderer.fb: CADisplayLink -> CGImage -> layer.contents with nearest-neighbour scaling.
struct FrameView: UIViewRepresentable {
    let session: Session
    func makeUIView(context: Context) -> FrameUIView { FrameUIView(session: session) }
    func updateUIView(_ uiView: FrameUIView, context: Context) {}
}

final class FrameUIView: UIView {
    private let session: Session
    private var link: CADisplayLink?
    private var last = CGPoint.zero

    init(session: Session) {
        self.session = session
        super.init(frame: .zero)
        layer.magnificationFilter = .nearest
        layer.contentsGravity = .resizeAspect
        backgroundColor = .black
        let pan = UIPanGestureRecognizer(target: self, action: #selector(onPan(_:)))
        addGestureRecognizer(pan)
        link = CADisplayLink(target: self, selector: #selector(tick))
        link?.preferredFramesPerSecond = 30
        link?.add(to: .main, forMode: .common)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { link?.invalidate() }

    @objc private func tick() {
        session.renderFrame()
        let r = session.renderer
        layer.contents = PixelImage.opaque(r.fb, SoftwareRenderer.fbW, SoftwareRenderer.fbH)
    }

    @objc private func onPan(_ g: UIPanGestureRecognizer) {
        guard session.mode == .map, bounds.width > 0 else { return }
        let t = g.translation(in: self)
        let scale = 640.0 / bounds.width
        session.pan(dx: Int(t.x * scale), dy: Int(t.y * scale))
        g.setTranslation(.zero, in: self)
    }
}

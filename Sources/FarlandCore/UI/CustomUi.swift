// Port of com.ftport.core.ui.CustomUi (APK v1.0.75) — step 5b-1: skeleton + common widgets.
//
// CustomUi lives in the FarlandCore module (not in the app target) because it reads a lot of engine state that is
// module-internal, and so that it can be unit-tested against a recording UiCanvas.
//
// Split of the 5.8k-line Java class across files:
//   CustomUi.swift          fields, GameUi conformance, render() dispatcher, viewport / metrics, pointer + action input   (5b-1)
//   CustomUi+Widgets.swift  drawRpgWindow, modal frame, menu row, buttons, gauge, scroll footer, text helpers             (5b-1)
//   CustomUi+Scenes.swift   title menu, event dialogue, stage / turn / exp cards, story scroll, popups, banner,
//                           yes-no / notice / choice, stage select, BGM test                                              (5b-1)
//   CustomUi+Battle.swift   battle HUD, action menu, magic / item pickers, forecast + hint banners, original unit window,
//                           town HUD + spot menu, battle sub-menu input                                                   (5b-2)
//   (5b-3) unit sheet, shop, settings, system menu, save/load, minimap, exp distribution, cheat menu
//
// Not ported on purpose: `renderLauncher` (the launcher is a SwiftUI screen, see App/GameHost.swift) and, for now,
// the pad overlay over the launcher (the SwiftUI launcher has its own buttons). The pad itself is in CustomUi+Pad.swift.
//
// Colors: Java ARGB ints -> `argb(Int32)`; sizes: `dp()` / `sp()` scale with the surface exactly like Java.

import Foundation

public final class CustomUi: GameUi {
    /// `renderVirtualGamepad` is ported (CustomUi+Pad.swift). Kept as a switch for tests / emergency disable.
    static let virtualPadImplemented = true

    enum Overlay {
        case none, systemMenu, unitSheet, minimap, saveLoad, shop, expDist, expAck, levelNotice, settings, cheatMenu, stageSelect, bgmPlayer, yesNo, townMenu, padCustomize
    }

    final class HitBox {
        let x: Float, y: Float, w: Float, h: Float
        let id: String
        let onClick: (() -> Void)?
        let onPress: (() -> Void)?
        let onRelease: (() -> Void)?
        var hapticCue: GameEngine.HapticCue = .confirm

        init(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ id: String, _ onClick: @escaping () -> Void) {
            self.x = x; self.y = y; self.w = w; self.h = h; self.id = id
            self.onClick = onClick; self.onPress = nil; self.onRelease = nil
        }

        init(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ id: String,
             press: @escaping () -> Void, release: @escaping () -> Void) {
            self.x = x; self.y = y; self.w = w; self.h = h; self.id = id
            self.onClick = nil; self.onPress = press; self.onRelease = release
        }

        func contains(_ px: Float, _ py: Float) -> Bool { px >= x && py >= y && px <= x + w && py <= y + h }
    }

    // MARK: state (names follow the Java fields)

    unowned let eng: GameEngine
    var hitBoxes: [HitBox] = []
    var overlay: Overlay = .none
    var focusIdx = 0
    /// Settings screen: indexes (into `CustomUi.settingGroups`) of the groups that are currently unfolded.
    var settingsOpenGroups = Set<Int>()
    /// Settings scrollbar geometry of the last frame (nil when everything fits) and whether it is being dragged.
    var settingsBar: (x: Float, y: Float, w: Float, h: Float, thumbH: Float, total: Int, perPage: Int)? = nil
    var draggingSettingsBar = false
    var scrollOffset = 0
    var screenW = 1280
    var screenH = 720
    var surfaceH = 720
    var vpX = 0, vpY = 0, vpW = 0, vpH = 0

    var pointerDown = false
    var pointerDragged = false
    var pressedId: String? = nil
    var pressedHitBox: HitBox? = nil
    var dragStartX: Float = 0, dragStartY: Float = 0
    var lastPtrX: Float = 0, lastPtrY: Float = 0

    var titleIdx = 0
    var nextRowTextColor: Int32 = 0

    // battle sub-menus / town menu (5b-2)
    var actionMenuIdx = 0
    var magicPickIdx = 0
    var itemPickIdx = 0
    var sheetTab = 0                       // set by the action menu's "장비" / "스테이터스" before the unit sheet (5b-3) opens
    var townMenuSpots: [Int] = []
    var minimapOverview: MapOverview? = nil
    /// Android v1.0.16: tight-cropped STAND picture of monsters (they have no face bitmap) for the unit list.
    var spritePortraitCache: [ObjectIdentifier: (sprite: ApdSprite, portrait: (w: Int, h: Int, px: [UInt32])?)] = [:]
    /// Android v1.0.31: 96x100 STAND render per sprite sheet for the battle unit card (monsters
    /// without a face bitmap). One buffer per sheet: a shared buffer kept showing the first unit.
    var unitWindowSprites: [ObjectIdentifier: (sprite: ApdSprite, buf: [UInt32])] = [:]

    // unit sheet / minimap (5b-3)
    var sheetUnits: [Unit] = []
    var sheetUnitIdx = 0
    var sheetRow = 0
    var minimapX = 0, minimapY = 0
    var expColumn = 2

    // save / load
    var saveMode = true
    var saveSlots: [SaveData.SlotInfo]? = nil

    // shop
    var shopItemIds: [Int] = []
    var shopSellTab = false
    var shopSelectedRow = 0
    var shopQty = 1
    var shopRecipientIdx = 0
    var shopListLeft: Float = 0, shopListTop: Float = 0, shopListRight: Float = 0, shopListBottom: Float = 0
    var shopDragY: Float = 0
    var draggingShopList = false

    // Android v1.0.38: magic picker drag scroll
    var magicListLeft: Float = 0, magicListTop: Float = 0, magicListRight: Float = 0, magicListBottom: Float = 0
    var magicDragY: Float = 0
    var draggingMagicList = false

    // Android v1.0.37: virtual-pad position customizer
    var padGroupBounds = [[Float]](repeating: [0, 0, 0, 0], count: 6)   // x, y, w, h per group
    var draggingPadGroup = -1
    /// Android v1.0.29: unit sheet opened from the shop returns to the shop (scroll restored) instead of closing.
    var sheetFromShop = false
    var shopScrollBeforeSheet = 0

    // FT2 exp distribution
    var expPoolTotal = 0
    var expPoolRemain = 0
    var expParty: [Unit] = []
    var expAlloc = [Int](repeating: 0, count: 10)

    var yesNoTitle = ""
    var yesNoMessage = ""
    var yesLabel = "예 (A)"
    var noLabel: String? = "아니오 (B)"
    var yesAction: (() -> Void)? = nil
    var noAction: (() -> Void)? = nil
    var choiceCancel: (() -> Void)? = nil

    public init(_ engine: GameEngine) {
        self.eng = engine
    }

    // MARK: - GameUi: lifecycle

    public var isShopOverlayOpen: Bool { overlay == .shop }
    public var isNoOverlay: Bool { overlay == .none }
    public var isExpAckOpen: Bool { overlay == .expAck }
    public var isExpFlowOverlayOpen: Bool {
        overlay == .levelNotice || overlay == .expDist
            || (overlay == .yesNo && eng.eventVm.isWaitingForExpDist())
    }
    public func openExpAck() { overlay = .expAck }

    public func hasOverlay() -> Bool {
        overlay != .none || eng.state == .launcher || eng.state == .title || eng.eventVm.isWaitingForYesNo()
    }

    public func closeAllOverlays() {
        overlay = .none
        focusIdx = 0
        scrollOffset = 0
    }

    public func onEnterLauncher() { closeAllOverlays() }

    public func onEnterTitle() {
        closeAllOverlays()
        titleIdx = 0
    }

    // MARK: - GameUi: windows

    public func openSystemMenu() {
        overlay = .systemMenu
        focusIdx = 0
        scrollOffset = 0
    }

    public func openActionMenu(_ unit: Unit) {
        actionMenuIdx = 0
        // Android v1.0.35: with "대기" restored, "이동" is disabled once the move is spent/planned;
        // focus the first enabled entry so a stray confirm cannot end the turn instead of attacking.
        if battleActionEnabled(unit, 0) { return }
        moveBattleActionFocus(1, unit)
    }

    public func openTownMenu() {
        overlay = .townMenu
        townMenuSpots = (0..<GameData.FT2_TOWN_SPOTS.count).filter { eng.isTownSpotAvailable($0) }
        focusIdx = max(0, townMenuSpots.firstIndex(of: eng.townHoverSpot) ?? 0)
        scrollOffset = 0
    }

    public func openMagicPicker(_ unit: Unit) {
        magicPickIdx = 0
        scrollOffset = 0
    }

    public func openItemPicker() {
        itemPickIdx = 0
        scrollOffset = 0
    }
    public func openUnitSheet() { openUnitSheetFor(nil) }

    /// GameUi requirement (non-optional). A witness taking `Unit?` does not satisfy `func openUnitSheetFor(_ unit: Unit)`.
    public func openUnitSheetFor(_ unit: Unit) { openUnitSheetFor(Optional(unit)) }

    public func openUnitSheetFor(_ target: Unit?) {
        sheetFromShop = false
        sheetUnits.removeAll()
        // In town the scene maps of spot events hide the party, so the list is every player unit there, shown or not.
        let town = eng.state == .town
        for u in eng.units {
            guard let u = u, u.isActive(), u.team != 7, u.raceId != 0x44, u.raceId != 69 else { continue }
            if town ? u.team == 0 : u.visible { sheetUnits.append(u) }
        }
        // Android v1.0.50 (report 2026-12-27): player heroes in exact original PC join order
        // (FT1: 레온-랄프-브라이언-팜-마시아-카린-오필리아-T.T.-루루; FT2: 카린-알-아리스-사라-라딧슈-루루-리안),
        // then NPC allies, then enemies in slot order.
        let ft2 = eng.isFt2()
        sheetUnits.sort {
            let ga = $0.isPlayerControlled() ? 0 : ($0.isNpcAlly() ? 1 : 2)
            let gb = $1.isPlayerControlled() ? 0 : ($1.isNpcAlly() ? 1 : 2)
            if ga != gb { return ga < gb }
            if ga == 0 {
                let ra = CustomUi.partyJoinOrderRank(ft2, $0.unitId)
                let rb = CustomUi.partyJoinOrderRank(ft2, $1.unitId)
                if ra != rb { return ra < rb }
            }
            return $0.slotIndex < $1.slotIndex
        }
        sheetUnitIdx = 0
        if let t = target, let idx = sheetUnits.firstIndex(where: { $0 === t }) { sheetUnitIdx = idx }
        sheetTab = 0
        sheetRow = 0
        overlay = .unitSheet
        focusIdx = 0
        scrollOffset = 0
    }

    /// Android v1.0.29: from the shop, "유닛 · 장비" (or pad X) opens the party sheet on the equip tab;
    /// unequipped gear lands in the bag and shows up in the shop's sell list on return.
    func openUnitSheetFromShop() {
        shopScrollBeforeSheet = scrollOffset
        openUnitSheetFor(nil)
        sheetUnits = getPartyHeroes()
        sheetUnitIdx = max(0, min(sheetUnits.count - 1, shopRecipientIdx))
        sheetTab = 1
        sheetFromShop = true
    }

    func closeUnitSheet() {
        if sheetFromShop {
            sheetFromShop = false
            overlay = .shop
            focusIdx = 0
            scrollOffset = shopScrollBeforeSheet
            shopQty = 1
            return
        }
        closeAllOverlays()
    }

    public func openMinimap() {
        guard eng.currentMap != nil else { return }
        minimapX = clampMapCoordinate(eng.cursorX)
        minimapY = clampMapCoordinate(eng.cursorY)
        // Android v1.0.43: if the cursor rests on empty sky/decoration, start on the first ally.
        if !eng.isCursorTile(minimapX, minimapY) {
            for case let ally? in eng.units
            where ally.visible && ally.isPlayerControlled() && eng.isCursorTile(ally.mapX, ally.mapY) {
                minimapX = ally.mapX
                minimapY = ally.mapY
                break
            }
        }
        overlay = .minimap
    }

    func openSaveLoad(_ isSave: Bool) {
        saveMode = isSave
        saveSlots = eng.listSaveSlots()
        overlay = .saveLoad
        focusIdx = 0
        scrollOffset = 0
    }

    public func openShop(_ items: [Int]) {
        shopItemIds = items
        shopSellTab = false
        shopSelectedRow = 0
        shopQty = 1
        shopRecipientIdx = 0
        scrollOffset = 0
        overlay = .shop
    }

    public func openExpDistribution(_ exp: Int) {
        expPoolTotal = exp
        expPoolRemain = exp
        expParty.removeAll()
        for i in 0..<10 {
            if let u = eng.units[i], u.isPlayerControlled() { expParty.append(u) }
        }
        expAlloc = [Int](repeating: 0, count: max(1, expParty.count))
        expColumn = 2
        overlay = .expDist
        focusIdx = 0
        scrollOffset = 0
    }

    public func openSettings() {
        overlay = .settings
        focusIdx = 0
        scrollOffset = 0
    }

    public func toggleCheatMenu() {
        if overlay == .cheatMenu {
            closeAllOverlays()
        } else {
            overlay = .cheatMenu
            focusIdx = 0
            scrollOffset = 0
        }
    }

    func openStageSelect() {
        overlay = .stageSelect
        focusIdx = 0
        scrollOffset = 0
    }

    func openBgmPlayer() {
        overlay = .bgmPlayer
        focusIdx = 0
        scrollOffset = 0
    }

    // MARK: - GameUi: confirmations

    private func originalEndTurnQuestion() -> String {
        eng.isFt2() ? "턴을 종료해도 좋습니까?" : "턴을 종료해도 됩니까？"
    }

    public func confirmEndTurn() {
        openYesNo("턴 종료", originalEndTurnQuestion(), { [unowned self] in self.eng.endPlayerTurn() },
                  { [unowned self] in self.closeAllOverlays() })
    }

    public func confirmCompletedPlayerTurn() {
        openYesNo("턴 종료", originalEndTurnQuestion(), { [unowned self] in self.eng.endPlayerTurn() },
                  { [unowned self] in self.closeAllOverlays() })
    }

    public func confirmMagicCast(_ onConfirm: @escaping () -> Void) {
        openYesNo("마법", eng.isFt2() ? "여기에서 마법을 겁니까?" : "여기에서 마법을 씁니까?", { [unowned self] in
            self.closeAllOverlays()
            onConfirm()
        }, { [unowned self] in self.closeAllOverlays() })
    }

    func openYesNo(_ title: String, _ message: String, _ yes: (() -> Void)?, _ no: (() -> Void)?) {
        yesNoTitle = title
        yesNoMessage = message
        yesAction = yes
        noAction = no
        yesLabel = "예 (A)"
        noLabel = "아니오 (B)"
        choiceCancel = nil
        focusIdx = 0
        overlay = .yesNo
    }

    public func showNotice(_ message: String) {
        let close: () -> Void = { [unowned self] in
            self.overlay = .none
            self.eng.playWav("click", false)
        }
        openYesNo("", message, close, nil)
        yesLabel = "확인"
        noLabel = nil
        choiceCancel = close
    }

    func openChoice(_ title: String, _ message: String, _ yesText: String, _ yes: (() -> Void)?,
                    _ noText: String, _ no: (() -> Void)?, _ cancel: (() -> Void)?) {
        openYesNo(title, message, yes, no)
        yesLabel = yesText
        noLabel = noText
        choiceCancel = cancel
    }

    // MARK: - metrics

    var padModeActive: Bool { Self.virtualPadImplemented && eng.isVirtualPadModeActive() }
    var isPortrait: Bool { screenW < surfaceH }

    func layoutScale() -> Float {
        isPortrait ? min(Float(screenW) / 540, Float(surfaceH) / 940)
                   : max(0.7, min(Float(screenW) / 1280, Float(surfaceH) / 720))
    }

    func dp(_ f: Float) -> Float { f * layoutScale() }
    func sp(_ f: Float) -> Float { max(0.7 * f, f * layoutScale() * eng.config.uiScale) }

    func fitTextSize(_ c: UiCanvas, _ s: String, _ size: Float, _ maxWidth: Float, _ bold: Bool) -> Float {
        size * min(1, max(1, maxWidth) / max(1, c.measureText(s, size, bold)))
    }

    var showsPadFocus: Bool { eng.physicalGamepadConnected || padModeActive }

    func padScale() -> Float {
        !isPortrait ? eng.config.padScale
                    : min(eng.config.padScale, min(Float(screenW) / dp(440), ((Float(surfaceH) / 2) - dp(156)) / dp(180)))
    }

    func padLeftCenter(_ f: Float) -> Float { max(dp(90) * f + dp(14), dp(122) * f) }
    func padRightInset(_ f: Float) -> Float { max(dp(95) * f + dp(14), dp(126) * f) }

    func padSafeContentWidth() -> Float {
        if !padModeActive || isPortrait { return Float(screenW) }
        let f = eng.config.padScale
        let w = Float(screenW) - (max(padLeftCenter(f) + dp(90) * f, padRightInset(f) + dp(98) * f) + dp(8)) * 2
        return w >= dp(420) ? w : Float(screenW)
    }

    func modalWidth(_ f: Float, _ margin: Float) -> Float {
        min(min(Float(screenW) - dp(margin), dp(f)), padSafeContentWidth())
    }

    func computeViewport() {
        let w = Float(screenW), h = Float(screenH)
        if isPortrait {
            var f = min(w / 640, h / 480)
            if eng.config.zoomMode != 0 {
                f = min(h / 480, f * (eng.config.zoomMode == 1 ? 1.5 : 1.25))
            }
            vpW = JavaMath.round(640 * f)
            vpH = JavaMath.round(f * 480)
        } else if eng.config.zoomMode == 1 {
            let f = max(w / 640, h / 480)
            vpW = Int(640 * f)
            vpH = Int(f * 480)
        } else if eng.config.zoomMode == 2 {
            let f = min(w / 640, h / 480) * 1.25
            vpW = Int(640 * f)
            vpH = Int(f * 480)
        } else if w / h > 1.3333334 {
            vpH = screenH
            vpW = Int(Float(vpH) * 1.3333334)
        } else {
            vpW = screenW
            vpH = Int(Float(vpW) / 1.3333334)
        }
        vpX = (screenW - vpW) / 2
        vpY = (screenH - vpH) / 2
    }

    // MARK: - render (Java CustomUi.render)

    public func render(_ canvas: UiCanvas, _ nowMs: Int64) {
        let w = max(1, canvas.width)
        let h = max(1, canvas.height)
        if w != screenW || h != surfaceH { cancelPointer() }
        screenW = w
        surfaceH = h
        screenH = surfaceH
        if (padModeActive || overlay == .padCustomize) && isPortrait {
            screenH -= min(JavaMath.round(dp(180) * padScale() + dp(156)), surfaceH / 2)
        }
        canvas.setCrispPixels(eng.config.crispPixels)
        hitBoxes.removeAll()

        if eng.eventVm.isWaitingForYesNo() && overlay != .yesNo {
            let prompt = eng.eventVm.yesNoPrompt.isEmpty ? "진행하시겠습니까?" : eng.eventVm.yesNoPrompt
            openYesNo("선택", prompt, { [unowned self] in
                self.closeAllOverlays()
                self.eng.eventVm.onYesNoAnswer(true)
            }, { [unowned self] in
                self.closeAllOverlays()
                self.eng.eventVm.onYesNoAnswer(false)
            })
        }

        canvas.fillRect(0, 0, Float(screenW), Float(surfaceH), argb(-16315628))
        if eng.state == .launcher { return }          // SwiftUI launcher draws itself
        if eng.state == .storyScroll {
            renderStoryScroll(canvas)
            if padModeActive { renderVirtualGamepad(canvas) }
            return
        }

        computeViewport()
        canvas.drawFramebuffer(eng.renderer.fb, SoftwareRenderer.fbW, SoftwareRenderer.fbH, vpX, vpY, vpW, vpH)
        if eng.isInBattleState() { renderFloatingPopups(canvas, nowMs) }
        if eng.isStageCardVisible(nowMs) { renderStageCard(canvas) }
        if eng.isFt2TurnCardVisible(nowMs) { renderFt2TurnCard(canvas) }
        if eng.isExpWindowVisible(nowMs) { renderExpWindow(canvas, nowMs) }

        if eng.state == .title {
            if overlay == .none { renderTitleMenu(canvas) }
        } else if eng.state == .event {
            renderEventDialogue(canvas)
        } else if eng.state == .town {
            renderTownHud(canvas)
        } else if eng.isInBattleState() {
            renderBattleHud(canvas)
            if overlay == .none { renderBattleSubUi(canvas) }
        }

        if overlay != .none { hitBoxes.removeAll() }
        switch overlay {
        case .stageSelect: renderStageSelect(canvas)
        case .bgmPlayer: renderBgmPlayer(canvas)
        case .expAck:
            hitBoxes.append(HitBox(0, 0, Float(screenW), Float(screenH), "exp_ack",
                                   { [unowned self] in self.eng.onActionDown(.confirm) }))
        case .levelNotice, .yesNo: renderYesNo(canvas)
        case .townMenu: renderTownMenu(canvas)
        case .systemMenu: renderSystemMenu(canvas)
        case .unitSheet: renderUnitSheet(canvas)
        case .minimap: renderMinimap(canvas, nowMs)
        case .saveLoad: renderSaveLoad(canvas)
        case .shop: renderShop(canvas)
        case .expDist: renderExpDistribution(canvas)
        case .settings: renderSettings(canvas)
        case .cheatMenu: renderCheatMenu(canvas)
        case .padCustomize: break   // pad + toolbar drawn below, on top of everything
        case .none: break
        }

        renderBanner(canvas, nowMs)
        if padModeActive || overlay == .padCustomize {
            renderVirtualGamepad(canvas, editMode: overlay == .padCustomize)
        }
        if overlay == .padCustomize { renderPadCustomizerOverlay(canvas) }
    }

    // MARK: - pointer (Java onPointerDown / Move / Up)

    public func onPointerDown(_ x: Float, _ y: Float) {
        pointerDown = true
        pointerDragged = false
        lastPtrX = x; dragStartX = x
        lastPtrY = y; dragStartY = y
        pressedId = nil
        pressedHitBox = nil
        if overlay == .settings, let bar = settingsBar,
           x >= bar.x - dp(14), x <= bar.x + bar.w + dp(14), y >= bar.y, y <= bar.y + bar.h {
            draggingSettingsBar = true
            pointerDragged = true                     // so the release does not click the row underneath
            scrollSettings(toY: y)
            return
        }
        for box in hitBoxes.reversed() where box.contains(x, y) {
            pressedId = box.id
            if box.onPress != nil || box.onRelease != nil {
                pressedHitBox = box
                box.onPress?()
            }
            break
        }
        draggingShopList = overlay == .shop && (pressedId == nil || !pressedId!.hasPrefix("v_"))
            && x >= shopListLeft && x < shopListRight && y >= shopListTop && y < shopListBottom
        shopDragY = y
        draggingMagicList = overlay == .none && eng.state == .battlePlayer && eng.battleSub == .magicPick
            && (pressedId == nil || !pressedId!.hasPrefix("v_"))
            && x >= magicListLeft && x < magicListRight && y >= magicListTop && y < magicListBottom
        magicDragY = y
        if overlay == .padCustomize && pressedId == nil {
            // toolbar hit boxes win (they set pressedId); otherwise grab a pad group (topmost first)
            for g in stride(from: 5, through: 0, by: -1) {
                let b = padGroupBounds[g]
                if x >= b[0] - dp(10) && x < b[0] + b[2] + dp(10) && y >= b[1] - dp(10) && y < b[1] + b[3] + dp(10) {
                    draggingPadGroup = g
                    break
                }
            }
        }
    }

    public func onPointerMove(_ x: Float, _ y: Float, _ dragging: Bool) {
        if draggingSettingsBar && pointerDown && dragging {
            scrollSettings(toY: y)
            lastPtrX = x; lastPtrY = y
            return
        }
        if dragging && pointerDown {
            let dx = x - lastPtrX
            let dy = y - lastPtrY
            if overlay == .padCustomize && draggingPadGroup >= 0 {
                pointerDragged = true
                applyPadGroupDragDelta(draggingPadGroup, dx, dy)
            } else if draggingMagicList && overlay == .none && eng.battleSub == .magicPick {
                if abs(y - dragStartY) > dp(12) { pointerDragged = true }
                let stepHeight = dp(34)
                let steps = Int((magicDragY - y) / stepHeight)
                if steps != 0 {
                    magicDragY -= Float(steps) * stepHeight
                    if let unit = eng.selectedUnit, let gd = eng.data {
                        let list = unit.getKnownMagics(gd)
                        let perPage = magicPickerVisibleRows()
                        if list.count > perPage {
                            let next = max(0, min(list.count - 1, magicPickIdx + steps))
                            if next != magicPickIdx {
                                magicPickIdx = next
                                clampScroll(magicPickIdx, list.count, perPage)
                                eng.playHaptic(.navigate)
                            }
                        }
                    }
                }
            } else if draggingShopList && overlay == .shop {
                if abs(y - dragStartY) > dp(12) { pointerDragged = true }
                let stepHeight = dp(34)
                let steps = Int((shopDragY - y) / stepHeight)
                if steps != 0 {
                    shopDragY -= Float(steps) * stepHeight
                    let count = shopSellTab ? getActiveBagSlots().count : shopItemIds.count
                    let next = max(0, min(count - 1, shopSelectedRow + steps))
                    if next != shopSelectedRow {
                        shopSelectedRow = next
                        shopQty = 1
                        eng.playHaptic(.navigate)
                    }
                }
            } else if pressedId == nil && hypot(x - dragStartX, y - dragStartY) > dp(8) {
                pointerDragged = true
                if eng.isWorldTouchAllowed() && overlay == .none && eng.isInBattleState() && vpW > 0 && vpH > 0 {
                    eng.panCameraBy((-dx * 640 * 1.5) / Float(vpW), (-dy * 480 * 1.5) / Float(vpH))
                }
            }
        } else if !dragging && eng.isWorldTouchAllowed() && overlay == .none && vpW > 0 && vpH > 0 {
            let wx = Int(((x - Float(vpX)) * 640) / Float(vpW))
            let wy = Int(((y - Float(vpY)) * 480) / Float(vpH))
            if wx >= 0 && wx < 640 && wy >= 0 && wy < 480 { eng.onWorldHover(wx, wy) }
        }
        lastPtrX = x
        lastPtrY = y
    }

    public func onPointerUp(_ x: Float, _ y: Float) {
        guard pointerDown else { return }
        lastPtrX = x
        lastPtrY = y
        if overlay == .padCustomize && draggingPadGroup >= 0 {
            draggingPadGroup = -1
            eng.config.save(eng.platform)   // Android v1.0.37: releasing a drag saves at once
        }
        let dragged = pointerDragged
        let hadPressedId = pressedId != nil
        let held = pressedHitBox
        cancelPointer()
        if held != nil || dragged { return }
        for box in hitBoxes.reversed() where box.contains(x, y) {
            if let click = box.onClick {
                click()
                if !box.id.hasPrefix("v_") { eng.playHaptic(box.hapticCue) }
            }
            return
        }
        if !hadPressedId && overlay == .none && (eng.state == .event || eng.state == .storyScroll) {
            eng.onActionDown(.confirm)
            return
        }
        if !hadPressedId && eng.isWorldTouchAllowed() && overlay == .none && eng.state != .launcher
            && eng.state != .title && vpW > 0 && vpH > 0 {
            let wx = Int(((x - Float(vpX)) * 640) / Float(vpW))
            let wy = Int(((y - Float(vpY)) * 480) / Float(vpH))
            if wx >= 0 && wx < 640 && wy >= 0 && wy < 480 { eng.onWorldTap(wx, wy) }
        }
    }

    public func cancelPointer() {
        draggingSettingsBar = false
        draggingShopList = false
        draggingMagicList = false
        draggingPadGroup = -1
        let held = pressedHitBox
        pointerDown = false
        pointerDragged = false
        pressedId = nil
        pressedHitBox = nil
        held?.onRelease?()
    }

    public func onRightClick(_ x: Float, _ y: Float) {
        if overlay == .none {
            if eng.state == .battlePlayer {
                eng.cancelBattleSub()
            } else if eng.state == .town {
                openSystemMenu()
            }
            return
        }
        _ = onActionDown(.cancel)
    }

    // MARK: - actions (Java onActionDown / handleMenuAction, 5b-1 subset: title, yes/no, stage select, BGM test)

    private static func isNavigationAction(_ a: InputAction) -> Bool {
        switch a {
        case .up, .down, .left, .right, .minimap, .prevUnit, .nextUnit: return true
        default: return false
        }
    }

    func menuSelection() -> Int {
        switch overlay {
        case .none:
            if eng.state == .title { return titleIdx }
            switch eng.battleSub {
            case .actionMenu: return actionMenuIdx
            case .magicPick: return magicPickIdx
            case .itemPick: return itemPickIdx
            default: return 0
            }
        case .unitSheet: return (sheetTab * 128 + sheetUnitIdx) * 128 + sheetRow
        case .minimap: return (minimapX << 32) | minimapY
        case .shop: return (((shopSellTab ? 128 : 0) + shopSelectedRow) * 16 + shopRecipientIdx) * 32 + shopQty
        case .expDist: return focusIdx * 5 + expColumn
        default:
            return focusIdx
        }
    }

    func isMenuConfirmation(_ a: InputAction) -> Bool {
        if a == .cancel { return overlay == .expDist || overlay == .yesNo || overlay == .expAck || overlay == .levelNotice }
        if a == .menu { return overlay == .townMenu }
        if a == .minimap {
            if overlay == .expDist { return !expParty.isEmpty }
            if overlay == .saveLoad, let slots = saveSlots, focusIdx >= 0, focusIdx < slots.count { return slots[focusIdx].exists }
            return false
        }
        if eng.state == .launcher { return false }
        if a != .confirm { return false }
        switch overlay {
        case .unitSheet: return canActivateSheetRow()
        case .shop: return shopSellTab ? !getShopSellEntries().isEmpty : !shopItemIds.isEmpty
        case .expDist: return !expParty.isEmpty
        case .stageSelect: return overlayItemCount() > 0
        case .none:
            if eng.state == .title { return true }
            return eng.state == .battlePlayer && battleMenuConfirmation()
        default: return true
        }
    }

    public func onActionDown(_ action: InputAction) -> Bool {
        if overlay == .expAck { eng.onActionDown(action); return true }   // Android v1.0.48
        let before = menuSelection()
        let confirmation = isMenuConfirmation(action)
        let handled = handleMenuAction(action)
        if handled {
            if confirmation {
                eng.playHaptic(.confirm)
            } else if before != menuSelection() && Self.isNavigationAction(action) {
                eng.playHaptic(.navigate)
            }
        }
        return handled
    }

    private func handleMenuAction(_ a: InputAction) -> Bool {
        if eng.state == .launcher { return true }        // launcher input is SwiftUI; swallow pad actions like Java
        if overlay == .padCustomize {
            // Android v1.0.37: only cancel leaves the customizer (saving first); every other action is swallowed.
            if a == .cancel {
                eng.config.save(eng.platform)
                overlay = .settings
            }
            return true
        }
        if overlay == .levelNotice {
            if a == .confirm || a == .cancel { yesAction?() }
            return true
        }
        if overlay != .none {
            if a == .cancel || (overlay == .systemMenu && a == .menu) || (overlay == .minimap && a == .minimap)
                || (overlay == .unitSheet && a == .unitList)
                || (overlay == .settings && a == .settings) || (overlay == .cheatMenu && a == .cheatMenu) {
                if overlay == .shop {
                    requestCloseShop()
                } else if overlay == .unitSheet {
                    closeUnitSheet()
                } else if overlay == .expDist {
                    commitExpDistribution()
                } else if overlay == .yesNo, let cancel = choiceCancel {
                    cancel()
                } else if overlay == .yesNo, let no = noAction {
                    no()
                } else {
                    closeAllOverlays()
                }
                return true
            }
            if overlay == .yesNo {
                if (a == .left || a == .right) && noLabel != nil {
                    focusIdx = 1 - focusIdx
                } else if a == .confirm {
                    if focusIdx == 0, let yes = yesAction { yes() }
                    else if focusIdx == 1, let no = noAction { no() }
                }
                return true
            }
            switch overlay {
            case .unitSheet: handleUnitSheetAction(a); return true
            case .minimap: handleMinimapAction(a); return true
            case .shop: handleShopAction(a); return true
            case .expDist: handleExpAction(a); return true
            case .saveLoad:
                if a == .minimap {
                    confirmDeleteSave()
                    return true
                }
            case .townMenu:
                if a == .menu {
                    openSystemMenu()
                    return true
                }
            case .settings:
                // left / right on a volume row changes it by 10 % (keyboard, controller, virtual pad)
                if a == .left || a == .right, let flat = settingFlatIndex(focusIdx), let which = Self.volumeRow(flat) {
                    setVolumeLevel(which, GameConfig.stepLevel(volumeLevel(which), a == .right ? 10 : -10))
                    return true
                }
            default: break
            }
            let count = overlayItemCount()
            if a == .up && count > 0 {
                focusIdx = ((focusIdx - 1) + count) % count
            } else if a == .down && count > 0 {
                focusIdx = (focusIdx + 1) % count
            } else if a == .confirm {
                executeFocusedOverlayItem()
            }
            return true
        }
        if eng.state == .title {
            if a == .up {
                titleIdx = (titleIdx + 5) % 6
            } else if a == .down {
                titleIdx = (titleIdx + 1) % 6
            } else if a == .confirm {
                executeTitleMenu(titleIdx)
            }
            return true
        }
        guard eng.state == .battlePlayer, a != .menu, a != .unitList, a != .minimap,
              a != .nextUnit, a != .prevUnit else { return false }   // L1/R1 jump to the next unacted ally even in the menu
        return handleBattleSubAction(a)
    }

    func stageSelectEntries() -> [Int] {
        var list: [Int] = []
        if eng.isFt2() { list.append(0) }
        if let d = eng.data { list.append(contentsOf: d.availableStages) }
        return list
    }

    func bgmTrackCount() -> Int { eng.isFt2() ? 25 : 26 }

    func overlayItemCount() -> Int {
        switch overlay {
        case .stageSelect: return stageSelectEntries().count
        case .bgmPlayer: return bgmTrackCount()
        case .systemMenu: return 12
        case .saveLoad: return 32
        case .settings: return settingVisibleRows().count
        case .cheatMenu: return 10
        case .townMenu: return townMenuSpots.count
        default: return 0
        }
    }

    private func executeFocusedOverlayItem() {
        switch overlay {
        case .stageSelect:
            let list = stageSelectEntries()
            if focusIdx >= 0 && focusIdx < list.count { eng.warpToStage(list[focusIdx]) }
        case .bgmPlayer:
            eng.playBgm(focusIdx)
        case .townMenu:
            if focusIdx >= 0 && focusIdx < townMenuSpots.count { eng.triggerTownSpot(townMenuSpots[focusIdx]) }
        case .systemMenu:
            executeSystemMenu(focusIdx)
        case .settings:
            activateSettingRow(focusIdx)
        case .cheatMenu:
            executeCheat(focusIdx)
        case .saveLoad:
            if saveMode { requestSaveSlot(focusIdx) } else { requestLoadSlot(focusIdx) }
        default:
            break
        }
    }
}

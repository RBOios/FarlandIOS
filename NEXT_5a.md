# Step 5a-1 (APK v1.0.75 기준 작업 시작)
- App/IosPlatform.swift  : PlatformBridge (UserDefaults 설정, 북마크로 게임 데이터 경로 유지, 세이브 Documents/saves/FT1|FT2, 햅틱)
- App/IosAudio.swift     : AudioBridge (mp3=AVAudioPlayer, mid=AVMIDIPlayer, 효과음=AVAudioEngine 12채널, 음성/큰 파일=원샷)
- App/GameHost.swift     : 엔진 소유 + CADisplayLink 루프 + 터치 전달 + 런처/디버그 SwiftUI 화면
- App/StubUi.swift       : 임시 GameUi (프레임버퍼 표시, 배너, 탭→월드). CustomUi 포팅(5b)에서 교체
- GameUi.cancelPointer() 추가 (기본 구현 있음 -> 테스트 영향 없음)
- 앱 0.2.0: 메인 화면 "게임" 버튼 -> 런처(데이터 선택/시작) -> 디버그 바(스테이지 이동)
미구현: 유닛 그리기(다음, 5a-2), 메뉴/대사창(5b), 게임패드

# Step 5a-1b (앱 0.2.1): ogg BGM
- App/OggBgmPlayer.swift : .ogg 전용 재생기 (SFBAudioEngine `AudioPlayer`, 곡이 끝나면 `audioPlayerEndOfAudio`에서 같은 파일을 다시 재생 = 반복)
- App/IosAudio.swift     : .ogg 후보를 OggBgmPlayer로 재생(실패하면 예전처럼 다음 후보로). mp3/mid 경로는 그대로
- project.yml            : 패키지 SFBAudioEngine 0.15.0 (정확히 이 버전) 추가
- 알려진 한계: ogg 곡은 BGM 볼륨(페이드) 조절이 안 됨 — setBgmVolume은 mp3에만 적용

# Step 5a-1c (앱 0.2.2): ogg 점검
- FT2에는 BGM/TrackNN.mp3 와 MUSIC/TrackNN.ogg 가 같은 25곡(02~26)으로 둘 다 있음 -> 후보 순서(mp3 먼저) 때문에 평소엔 mp3만 재생되고 ogg는 쓰이지 않음
- Diagnostics: 9번 항목(ogg 파일을 SFBAudioEngine으로 열 수 있는지 + mp3 없이 ogg만 있는 트랙 수) 추가
- Diagnostics: '재생 시험' 옆에 'ogg 들어보기' 버튼 — music 폴더의 첫/중간/마지막 곡을 4초씩 직접 재생

# Step 5a-2: 유닛 그리기 (v1.0.75)
- Render/SoftwareRenderer+Battlefield.swift : renderBattlefield 전체 (타일/하이라이트/유닛 대각선 인터리브, 유닛 스프라이트, 쓰러진 아군 DEAD/DOWN2, 대시 잔상, 화살 비행, 이펙트, 커서, HP바, 방향 화살표, 데미지 숫자, 대시 줌)
- smali 확인: 전투 흔들림/화살 진행도/사망 페이드는 실수 나눗셈, HP바 색(아군 초록↔회색, 적 -1092784)
- 테스트: RendererBattlefieldTests (맵 없는 프레임, 쓰러진 아군 판정, 페이드)
- 다음(5b): CustomUi (메뉴/대사창/HUD)

# Step 5b-1 (앱 0.3.0): CustomUi 뼈대 + 공통 위젯  (APK v1.0.75)
- Sources/FarlandCore/UI/CustomUi.swift         : 필드, GameUi 구현, render() 분기, 뷰포트/dp/sp, 포인터·액션 입력 (title / yes-no / 스테이지 선택 / BGM 테스트 범위)
- Sources/FarlandCore/UI/CustomUi+Widgets.swift: drawRpgWindow, drawModalFrame, drawMenuRow, drawButton, drawPillButton, drawHoldPillButton, drawGauge, drawScrollFooter, drawWrappedText, drawItemDescription
- Sources/FarlandCore/UI/CustomUi+Scenes.swift : 타이틀 메뉴, 이벤트 대사창(원작/현대 레이아웃), 스테이지·FT2 턴·경험치 카드, 스토리 스크롤, 데미지 팝업, 배너, 예/아니오·알림·선택 모달, 스테이지 선택, BGM 테스트
- App/StubUi.swift 삭제, GameHost 가 CustomUi 사용 (CustomUi 는 FarlandCore 안 — 엔진 내부 상태를 읽고 단위 테스트하기 위해)
- Tests/CustomUiTests.swift
- 일부러 뺀 것: renderLauncher (SwiftUI 런처 사용), renderVirtualGamepad (virtualPadImplemented=false, iOS 기본값은 패드 꺼짐)
- 아직 "UI 미구현" 배너가 뜨는 것: 시스템 메뉴, 행동 메뉴, 마법/아이템 선택, 유닛 정보, 상점, 환경 설정, 미니맵, 경험치 분배, 치트, 저장/불러오기 (5b-2: 전투 HUD·행동 메뉴 / 5b-3: 나머지)
- 알려진 불확실: 데미지 팝업 진행도(jadx 가 캐스트를 생략) 는 실수 나눗셈으로 가정

# Step 5b-3 (앱 0.4.0): 시스템 메뉴 · 유닛 정보 · 미니맵 · 저장/불러오기 · 상점 · 경험치 분배 · 환경 설정 · 치트 (APK v1.0.75, 실제 소스 기준)
- UI/CustomUi+Sheets.swift: 시스템 메뉴(+타이틀 복귀 확인), 유닛 정보 4탭(스테이터스/장비/공용 도구/마법, 팔기·주기), 미니맵, 저장/불러오기(원작 행 서식), getPartyHeroes/formatItemBrief/setControlMode
- UI/CustomUi+Menus.swift: 상점(사기/팔기, 수량, 수령자, 드래그 스크롤), FT2 경험치 분배, 환경 설정 23행(overlayItemCount 는 원본대로 25), 치트 메뉴
- UI/CustomUi.swift: 상태 필드 추가, open* 구현(미구현 배너 `notYet` 삭제), render 분기, 포인터 상점 드래그, menuSelection/isMenuConfirmation/handleMenuAction/executeFocusedOverlayItem 확장 (UNIT_LIST 로 유닛창 닫기 포함)
- Tests/CustomUiMenuTests.swift (컴파일 안 해봄, CI 로 확인)
- 남은 것: 가상 패드(renderVirtualGamepad), 런처 정리, 오디오/피커 다듬기

# Step 5b-3 fix (정적 점검, 컴파일은 못 함)
- CustomUi.openUnitSheetFor(_ Unit?) 만으로는 GameUi 의 openUnitSheetFor(_ Unit) 요구사항을 만족하지 못할 수 있어 Unit 용 오버로드 추가 (nil 호출은 Optional 쪽으로 감)
- 같이 확인한 것(문제 없음): UI 파일들이 쓰는 eng.* 멤버 102개 모두 엔진에 존재, 다른 파일의 private 멤버 접근 없음, GameUi 나머지 요구사항 시그니처 일치

# Step 5b-4 (앱 0.5.0): 가상 패드  (원본 Java 소스 기준)
- UI/CustomUi+Pad.swift: renderVirtualGamepad + drawSleekTrigger/HoldTrigger/Capsule/DpadArmHit/FaceBtn (L2·L1·R2·R1, 십자 D-pad, A/B/X/Y 스위치·엑스박스 배열, −/+ 캡슐)
- CustomUi.swift: virtualPadImplemented = true, render() 끝(스토리 화면 포함)에서 패드를 그림. 세로 화면은 패드 영역만큼 screenH 를 줄임(원본과 동일)
- iOS 기본값은 가상 패드 꺼짐(GameConfig isAndroid=false). 켜려면 환경 설정에서 조작 방식을 바꿔야 함. 블루투스 컨트롤러 감지(GCController → physicalGamepadConnected)는 아직 없음
- Tests/CustomUiPadTests.swift (컴파일 안 해봄)

# Step 6 (앱 0.6.0): 오디오 보강 + 런처 정리
오디오
- OggBgmPlayer: setVolume(mainMixerNode.outputVolume — AudioPlayer.setVolume 은 macOS 전용), resumeIfStopped. 이제 BGM 페이드가 ogg 에도 적용됨
- IosAudio: AVAudioSession 인터럽션 종료 / AVAudioEngine 구성 변경(헤드폰 뽑기 등) / 앱 복귀 시 세션 재활성화 + SFX 엔진 재시작 + 멈춘 BGM(mp3·mid·ogg) 재개 (recoverPlayback)
- 알려진 한계: MIDI 는 볼륨 조절 없음, MIDI 사운드뱅크는 시스템 기본(실기기에서 소리 나는지 미확인)
런처
- FarlandApp.swift: 초기 뷰어(타이틀/맵 넘기기) 제거 → 앱을 켜면 바로 런처. Session/FrameView 삭제
- GameScreen: 게임별 카드(데이터 선택 / 시작 / 점검), 데이터 없으면 시작·점검 비활성, Files 폴더 안내, 앱 버전 표시, 닫기 버튼과 임시 디버그 바(스테이지 이동) 제거 (스테이지 선택은 타이틀 메뉴에 있음)
- 점검은 게임별로 해당 데이터를 다시 열어서 실행(DiagnosticsView 는 그대로)
- 플레이 중 화면 자동 잠금 끔
가상 패드(0.5.0 분): 위 5b-4 항목 참고

# Step 7 (앱 0.7.0): 컨트롤러·키보드 입력
- App/GamepadInput.swift: GameController(MFi/Xbox/PS/Switch Pro) — A 확인, B 취소, X 유닛, Y 지도, L1/R1 이전·다음 유닛, L2 화면비·R2 배속(누름/뗌), Menu 메뉴, Options 치트, 십자키, 스틱(데드존 0.18, Y 반전) → engine.onAnalogSticks
- 컨트롤러가 연결되면 engine.setPhysicalGamepadConnected(true) → 가상 패드 숨김 + 필드 터치 허용 (연결 해제하면 복귀)
- 하드웨어 키보드(GCKeyboard): RemasterActivity.mapAndroidKey 와 같은 키표(WASD/방향키, Z·Enter·Space 확인, X·Esc·Backspace 취소, U/F2 유닛, M/F3 지도, Q·E / PageUp·PageDown 이전·다음, V 화면비, R 배속, Shift 빨리감기, Tab 메뉴, C/F12 치트, F5/F1 빠른 저장·불러오기, F10 턴 종료, F11 설정). 방향키는 0.35초 뒤부터 0.08초 간격 반복
- GameHost: gamepad 소유, 프레임마다 tick, 백그라운드 진입 시 releaseAll
- 컴파일 안 해봄: GCKeyCode 상수 이름(.keyA, .returnOrEnter, .spacebar, .deleteOrBackspace, .F1 …)이 SDK 와 다르면 CI 에서 에러로 드러남

# Rebase to the latest unified APK (on step7, 앱 버전은 그대로)
- Render/SoftwareRenderer+Battlefield.swift: 전체 지도 지면 패스와 isRaisedOverRear 제거, 대각선 스윕이 pass 0 파츠 전부(drawTileParts)를 그림, 컬링 y -280..660 → -360..720 (smali 명령 단위 비교로 확인)
- Engine/Bridges.swift + GameEngine+Core.swift: PlatformBridge.onReturnToLauncher() (기본 false), returnToLauncher 가 먼저 플랫폼에 물어봄 (true 면 ui.onEnterLauncher 생략). iOS 는 기본값 사용
- 나머지 core(CustomUi, EventVm, CombatEngine, …)는 v1.0.75 와 smali 가 동일 → 이식할 것 없음. jadx 텍스트 diff 의 수백 줄은 변수 번호/throws/상수 이름 노이즈
- Tests/LatestApkRebaseTests.swift (컴파일 안 해봄, CI 로 확인)

# 앱 아이콘 (step7b 위에)
- App/Assets.xcassets/AppIcon.appiconset: 1024x1024 단일 아이콘(Xcode 14+ 방식, 알파 없음). 안드로이드 런처 아이콘의 픽셀 캐릭터(ic_launcher_fg)를 정수 3배 확대 + 같은 남색(#020935) 배경 + 금색 테두리
- project.yml: ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon

# Rebase to Unified APK v1.0.3 (step7c_icon 위에, 앱 버전은 그대로)
- 비교 방법: v1.0.75 와 v1.0.3 의 smali 를 레지스터/라벨/줄번호를 지우고 명령 단위로 비교 → 달라진 core 클래스는 SoftwareRenderer / GameVfs / GameEngine(8줄) / PlatformBridge(7줄) 뿐
- SoftwareRenderer, PlatformBridge.onReturnToLauncher, GameEngine.returnToLauncher: 이미 "latest unified" 리베이스에 들어 있음 (v1.0.3 의 -360..720 컬링, isRaisedOverRear 삭제 확인). 나머지 GameEngine 줄은 `$SwitchMap`/람다 번호/import 노이즈
- 새로 이식: VFS/GameVfs.swift
  - ZIP 목록에서 macOS 쓰레기 항목(`__MACOSX/`, `._*`, `.DS_Store`, `Thumbs.db`)을 색인에서 제외 (isIgnoredArchiveEntry)
  - 감싸는 폴더 제거: race.dat(없으면 item.dat)가 여러 개면 가장 짧은 접두사(= 가장 바깥 폴더)를 선택 (이전: 정렬 순서 첫 번째). 쓰레기 항목은 후보에서 제외
  - hasCoreGameAssets(): race/item/magic.dat + (FT1: event01.dat, stage001/stage01.dat, map/stage01.map | FT2: event00/01.dat, map/stage02/01.map). probeSource 가 이것을 통과해야 버전을 돌려줌 → 일부만 복사한 폴더/관계없는 ZIP 은 "유효하지 않음"으로 거절
  - 실제 FT1/FT2 zip 을 파이썬으로 확인: 둘 다 통과 (FT1: event01 + stage001 + map/stage01, FT2: event00/01 + map/stage02)
- Tests/VFSTests.swift: 기존 probe 테스트 픽스처에 필수 파일 추가, 새 테스트 4개 (쓰레기 항목, 가장 짧은 접두사, item.dat 대체, 필수 파일 판정)
- 안 옮긴 것: Java 의 ZipFile 인코딩 재시도(단일 패스 open+index) — Swift ZipArchive 는 이미 파일 전체를 CP949 로 한 번에 폴백하는 구조라 같은 결과

# 앱 0.7.1: 대사 음성이 겹치는 문제
- 증상: 대사창을 터치로 넘기면 앞 캐릭터의 목소리가 끝나지 않은 채 다음 캐릭터 목소리와 섞여서 나옴
- 원인: 안드로이드(AndroidAudio)는 음성/큰 효과음용 MediaPlayer 를 하나(`voicePlayer`)만 두고, 새 음성이 시작되면 이전 것을 stop+release 한다.
  iOS 이식은 AVAudioPlayer 를 배열(`voicePlayers`)에 쌓아서 이전 음성이 끝까지 계속 재생됨. 또 `stopLoopSfx`(스크립트 sfx 연산에서 이름이 빈 경우)가
  음성을 멈추지 않았음 (Java 는 멈춤)
- 수정(App/IosAudio.swift): 플레이어 하나(`voicePlayer`). 새 음성이 시작되기 직전 이전 것을 멈춤(새 파일이 열리지 않아도 이전 음성은 멈춘 상태 = Java 순서),
  `stopLoopSfx`/`stopAll` 도 음성을 멈춤
- 안 바꾼 것: 터치로 넘길 때 음성을 즉시 끊지는 않음 (Java 도 안 끊음 — 다음 음성이 있을 때만 끊김, 대사에 음성이 없으면 앞 음성은 끝까지 재생)

# 0.8.0: BGM / 효과음 / 음성 볼륨 조절 (iOS 추가 기능 — 원본 APK 에는 없음)
- GameConfig.bgmLevel / sfxLevel / voiceLevel (0...100, 기본 100, 키 "bgmLevel"/"sfxLevel"/"voiceLevel"). ON/OFF(bgmEnabled, sfxEnabled, voiceMode)와 별개. levelName / stepLevel(±10, 5% 단위) / cycleLevel(100→80→60→40→20→0→100)
- LauncherSettings 도 같은 키를 읽고 씀 → 런처 "공통 설정" 시트 맨 아래 "소리 크기" 슬라이더 3개(0~100, 5% 단위). 기존 "원본 BGM 볼륨"(orig.bgmVolumePct)은 원본 실행기용이라 그대로 둠
- 인게임 환경 설정: "효과음 (SFX)" 바로 아래 행 16~18 = BGM / 효과음 / 음성 볼륨. 행을 누르면 100→80→…→0 순환, 오른쪽 끝 − / + 버튼은 ±10%, 막대를 누르면 그 위치로 설정(넓은 화면), 방향키/패드 좌우는 ±10%. 행 수 25 → 28, 뒤쪽 행 번호는 3씩 밀렸고 toggleSetting 이 보정함(테스트 있음)
- 엔진: update() 첫머리에서 레벨이 바뀌었을 때만 AudioBridge.setMixLevels(bgm:sfx:voice:) 호출 (런처·인게임·prefs 어디서 바뀌어도 동기화). 기본 구현은 빈 함수라 다른 AudioBridge 구현체는 그대로 컴파일됨
- IosAudio: BGM = 엔진 페이드 × bgmLevel (mp3 AVAudioPlayer, ogg SFB 믹서), 효과음 = 12채널 노드 + 루프 노드(0.9×) × sfxLevel, 대사 음성 = 공용 원샷 플레이어 × voiceLevel (같은 플레이어를 쓰는 큰 효과음 파일은 sfxLevel 적용). 재생 중인 소리에도 즉시 적용
- 한계: MIDI(.mid, AVMIDIPlayer)는 볼륨 조절 API 가 없어 BGM 볼륨이 적용되지 않음
- 테스트: Tests/VolumeLevelTests.swift (컴파일·실행 안 해봄)
- 원본 바이너리 실행기를 iOS 에 붙일 때(별도 작업): 같은 세 값을 ftorig 의 on_play_pcm(vol) / on_bgm_volume 에 곱해 주면 됨

# 앱 0.8.1: 이동 후 자동 공격 지정 / 공격 후 확인 버튼 상태창
- 이동 후 자동 공격 지정 (Android 리마스터 사용자 요청: "원본처럼 이동 후 범위 안에 공격 가능한 대상이 있으면 바로 공격 지정")
  - GameEngine+PlayerTurn: 이동을 확정한 뒤(걸어간 직후, 또는 걷기 전 이동 예약 상태) 도착 칸에서 때릴 수 있는 적이 있으면 행동 메뉴 대신
    곧바로 공격 대상 선택(`beginAttackSelect`)으로 들어감. 커서는 범위 안의 첫 적. 취소하면 행동 메뉴로 돌아감(기존 cancelBattleSub 동작 그대로)
  - 제자리 선택(걸음 수 0)이나 공격할 수 없는 상태(행동 소진, 행동불능)는 예전처럼 행동 메뉴
  - 환경 설정 맨 아래에 "이동 후 자동 공격 지정" 켜짐/꺼짐 (기본 켜짐, 설정 29줄). `GameConfig.autoAttackAfterMove`, 저장 키 autoAttackAfterMove
- 공격 후 확인 버튼으로 맞은 적 상태창이 뜨는 문제
  - 원인: 공격 대상 선택 때 커서가 적 칸에 있고, 행동이 끝나면(FT1) 커서가 그대로 적 위에 남음 → 대기 상태에서 확인 = 그 칸 유닛의 상태창
    (FT2는 방향 정하기 단계로 커서가 아군에게 가지만, 방향 확정 뒤 확인을 한 번 더 누르면 같은 일이 생김)
  - 수정: 아군 유닛의 턴이 끝나는 순간(`finishUnitTurn`, `finishUnitTurnKeepState`)부터 0.7초 동안 지도 위 확인 입력을 무시 (`mapConfirmBlockedUntilMs`).
    그 뒤에는 예전처럼 유닛을 눌러 상태창을 열 수 있음
- 테스트: BattleFlowTweaksTests (설정 저장/토글, 확인 입력 보호 시간, 아군/적군 턴 종료, 자동 공격 꺼짐일 때 행동 메뉴), VolumeLevelTests 설정 줄 수 28 -> 29

# 앱 0.8.6: 원본 게임의 SAVE 폴더를 세이브 목록에서 제외
- 증상: 게임 데이터(폴더/ZIP) 안에 원본 게임의 `SAVE/SAVE00.DAT` 같은 파일이 있으면 불러오기 목록에 그 세이브가 나타남 (예: "1: Stage 1 - Turn 1 ... 8/4 0:9")
- 원인: Java(Android) SaveData.readSlotBytes 의 호환 기능. 앱 전용 저장 폴더(getSaveDir)에 슬롯 파일이 없으면 `save/saveNN.dat`(게임 데이터 안)를 읽음.
  iOS 이식도 그대로 옮겨져 있었음
- 수정: `SaveData.readsOriginalGameSaves = false` (SaveData.readSlotBytes 의 폴백을 끔). 앱의 자체 저장 폴더(Documents/saves/FT1·FT2)만 읽음.
  저장/불러오기/삭제는 원래부터 앱 폴더만 사용. 원본 실행(OrigRunner)의 saves_orig / savestates_orig 는 이 코드를 쓰지 않아 영향 없음.
  되돌리려면 이 상수를 true 로
- 테스트: SaveIsolationTests — 원본 SAVE 폴더(7000바이트 SAVE00/05.DAT)가 있는 데이터를 열어도 목록·불러오기에 안 보이고, 앱 저장은 정상

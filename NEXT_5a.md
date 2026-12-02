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

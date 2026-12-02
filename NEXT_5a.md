# Step 5a-1 (APK v1.0.75 기준 작업 시작)
- App/IosPlatform.swift  : PlatformBridge (UserDefaults 설정, 북마크로 게임 데이터 경로 유지, 세이브 Documents/saves/FT1|FT2, 햅틱)
- App/IosAudio.swift     : AudioBridge (mp3=AVAudioPlayer, mid=AVMIDIPlayer, 효과음=AVAudioEngine 12채널, 음성/큰 파일=원샷)
- App/GameHost.swift     : 엔진 소유 + CADisplayLink 루프 + 터치 전달 + 런처/디버그 SwiftUI 화면
- App/StubUi.swift       : 임시 GameUi (프레임버퍼 표시, 배너, 탭→월드). CustomUi 포팅(5b)에서 교체
- GameUi.cancelPointer() 추가 (기본 구현 있음 -> 테스트 영향 없음)
- 앱 0.2.0: 메인 화면 "게임" 버튼 -> 런처(데이터 선택/시작) -> 디버그 바(스테이지 이동)
미구현: 유닛 그리기(다음, 5a-2), 메뉴/대사창(5b), 게임패드, ogg BGM

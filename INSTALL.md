# 아이폰/아이패드에서 테스트하기 (맥 없이)

## 1. IPA 만들기 (GitHub 웹/앱에서 버튼만 누르면 됨)
1. GitHub 레포 → **Actions** → **build-ipa** → **Run workflow** (`publish` 체크 유지).
2. 약 3~6분 뒤 초록 체크가 뜨면 두 곳에서 받을 수 있어요.
   * **Releases → `latest-ipa`** 의 `FarlandTactics-unsigned.ipa` (Safari에서 바로 다운로드, 레포가 private이면 GitHub 로그인 필요)
   * 해당 실행(run) 페이지 하단 **Artifacts** 의 `FarlandTactics-ipa-and-log` (zip 안에 ipa + `build.log`)
3. 실패하면 같은 페이지의 `build.log`(또는 Build 단계 로그)를 보내주세요. 컴파일 에러가 있으면 거기 나옵니다.

## 2. 설치 — 서명 없는 IPA라서 설치할 때 서명해야 해요
| 방법 | 컴퓨터 | 조건 | 비고 |
|---|---|---|---|
| **TrollStore** | 필요 없음 | 기기 iOS가 지원 범위일 때만 (iOS 14.0 ~ 16.6.1, 16.7 RC, 17.0 등. 최신 지원 목록은 TrollStore 공식 문서 확인) | 서명 만료 없음. IPA를 "TrollStore로 열기" |
| **Sideloadly / AltStore / SideStore** | 처음 설치(또는 페어링)에 PC 필요 | 무료 Apple ID 가능 | 7일마다 재서명(AltStore/SideStore는 자동 갱신 가능) |
| 유료 Apple Developer 계정 | 서명 서비스/앱에 따라 다름 | 연 $99 | 1년 인증서 |

## 3. 게임 데이터 넣기
* 앱 첫 화면 **열기** → 파일 앱에서 `FT1_Win_*.zip` 또는 `FT2_Win_*.zip`(또는 압축 푼 폴더) 선택. ZIP은 풀지 않아도 됩니다.
* 파일이 iCloud Drive에 있으면 먼저 "다운로드"되어 있어야 해요(350MB).
* 게임 데이터는 앱에 포함되지 않습니다. 앱 안에서 복사/전송하지 않고 선택한 위치에서 직접 읽어요.

## 4. 자체 점검 (맥에서 돌리던 `swift test` 실데이터 테스트의 대체)
데이터를 연 뒤 **점검 → 점검 시작**. 파일 읽기/SZDD, BMP, 데이터 표, 맵 로드+렌더, 타이틀, 스프라이트, 이동 계산을 검사하고
`PASS/FAIL` 줄을 보여줘요. **결과 복사**로 복사해서 보내주면 돼요.
점검 도중 앱이 꺼지면 다음 실행 때 "멈춘 단계"를 알려줍니다.

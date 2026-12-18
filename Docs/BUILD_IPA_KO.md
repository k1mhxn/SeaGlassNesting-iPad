# Mac 없이 무서명 IPA 생성하기

## 1. GitHub에 올리기

`SeaGlassNesting-iPad` 폴더의 **내용물**을 새 GitHub 저장소의 루트에 올립니다. `.github`는 숨김 폴더지만 반드시 포함해야 합니다.

저장소 루트에서 다음 항목이 바로 보여야 합니다.

```text
.github/
Docs/
FieldKit/
SeaGlassNesting/
SeaGlassNestingTests/
scripts/
project.yml
README.md
```

## 2. 빌드 실행

1. GitHub 저장소에서 **Actions** 탭을 엽니다.
2. 왼쪽에서 **Build unsigned iPad IPA**를 선택합니다.
3. **Run workflow**를 누릅니다.
4. 보통 다음 순서로 진행됩니다.
   - Xcode 버전 확인
   - XcodeGen 설치 및 `.xcodeproj` 생성
   - iPad Simulator에서 기하/NFP/솔버 XCTest 실행
   - iPhoneOS SDK로 서명 없이 Release 앱 빌드
   - `Payload/*.app`을 무서명 IPA로 패키징
   - SHA-256 체크섬 생성

## 3. 내려받기

성공한 실행 화면 아래의 **Artifacts**에서 `SeaGlassNesting-unsigned-ipa`를 내려받습니다.

압축에는 다음 두 파일이 있습니다.

- `SeaGlassNesting-unsigned.ipa`
- `SeaGlassNesting-unsigned.ipa.sha256`

## 4. 서명할 때 확인할 값

- 기본 Bundle ID: `kr.hs.songdo.SeaGlassNesting`
- 최소 OS: iPadOS 17.0
- 대상 기기: iPad 전용
- 필요한 권한: 카메라
- 필요한 하드웨어 검사: ARKit 및 런타임 `sceneDepth`
- 별도 서버, 로그인, 네트워크 권한, 사진 보관 권한 없음

서명 도구에서 Bundle ID를 바꾸는 경우 프로비저닝 프로파일과 동일하게 맞춥니다. 앱은 서명 인증서나 Team ID를 소스에 고정하지 않았습니다.

## 5. 실패 시 보는 곳

- `Generate Xcode project` 실패: `project.yml`이 저장소 루트에 있는지 확인합니다.
- `Run unit tests` 실패: Actions 로그의 첫 번째 `error:` 줄과 실패한 XCTest 이름을 확인합니다.
- `Build unsigned device app` 실패: 사용된 Xcode 버전과 iOS SDK 버전을 로그에서 확인합니다.
- IPA가 없다는 오류: `Release-iphoneos` 아래 `.app` 생성 로그를 확인합니다.
- 설치 후 LiDAR 오류: 실제 기기가 `ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)`를 지원하는지 확인합니다.

## 6. 첫 실기기 점검

1. 카메라 권한을 허용합니다.
2. 무늬가 적은 책상 위에 색이 있는 바다유리를 서로 2 cm 이상 떨어뜨려 펼칩니다. 스캔을 시작한 뒤 화면 화살표에 맞춰 iPad를 최초 위치에서 왼쪽·오른쪽·위쪽·아래쪽으로 각각 3~5 cm 이동합니다. 조각은 계속 화면 중앙에 두고, 책상 위 30~90 cm에서 iPad를 거의 평행하게 유지합니다. AR 평면 앵커가 늦어도 LiDAR 깊이점으로 책상 높이를 복원하므로 측정 매트는 필요하지 않습니다.
3. 규격 시험편으로 측정값을 10회씩 확인합니다.
4. 투명·반투명 유리는 색이 보일 정도의 부드러운 측면 조명을 사용합니다. AI, 색상 마스크, LiDAR 높이 마스크가 서로 보완하지만 조각끼리 닿으면 한 인스턴스로 합쳐질 수 있으므로 간격을 유지합니다.
5. 반복 오차보다 큰 값을 앱의 `틀 가장자리 여백`과 `바다유리 사이 간격`에 설정합니다.

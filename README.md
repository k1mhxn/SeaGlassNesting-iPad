# 바다유리 네스팅 - iPad Pro LiDAR 체험 앱

송도고등학교 수학체험부의 **「공간 활용도 만점의 비결: NFP와 민코프스키 합」** 부스용 iPadOS 앱입니다.

앱은 다음 순서로 동작합니다.

1. LiDAR와 ARKit으로 측정 매트의 수평면과 실제 미터 좌표를 확인합니다.
2. RGB 카메라와 Vision으로 바다유리의 2차원 윤곽을 찾습니다.
3. 윤곽점을 측정 평면에 투영해 mm 단위 다각형으로 바꿉니다.
4. 운영자가 미리 설정한 바다유리 개수와 인식·선택된 개수가 정확히 같은지 확인합니다.
5. 민코프스키 합 `A + (-B)`로 NFP 충돌 영역을 계산합니다.
6. 한 조각도 건너뛰지 않고 회전·위치 후보를 제한된 예산 안에서 비교합니다.
7. 모든 조각을 배치한 경우에만 충돌과 여백을 다시 검증해 추천 배치와 놓는 순서를 보여 줍니다.

## 준비물

- LiDAR Scanner가 있는 iPad Pro
  - 12.9형 5세대(M1, 2021) 또는 6세대(M2, 2022)
  - 11형을 쓸 경우 같은 시기의 3세대/4세대가 M1/M2 모델입니다.
- iPadOS 17 이상
- 태블릿을 측정 매트와 평행하게 고정할 수 있는 거치대
- `FieldKit/SeaGlass-Scan-Mat-A3.pdf` 1쪽을 A3 가로, 100% 실제 크기로 출력한 무광 매트
- 실측 오차 확인용 10·30·50·100 mm 규격 시험편

## Mac 없이 무서명 IPA 만들기

이 폴더를 GitHub 저장소의 루트에 올리면 포함된 Actions 작업이 macOS에서 Xcode 프로젝트를 생성하고 단위 테스트 후 무서명 IPA를 만듭니다.

1. GitHub에서 빈 저장소를 만듭니다.
2. 이 폴더 안의 파일과 숨김 폴더 `.github`를 저장소 루트에 모두 올립니다.
3. 저장소의 **Actions** 탭에서 **Build unsigned iPad IPA**를 선택합니다.
4. **Run workflow**를 누릅니다.
5. 완료된 실행의 Artifacts에서 `SeaGlassNesting-unsigned-ipa`를 내려받습니다.
6. 압축 안의 `SeaGlassNesting-unsigned.ipa`를 사용 중인 도구로 서명한 뒤 설치합니다.

자세한 설명은 `Docs/BUILD_IPA_KO.md`에 있습니다.

## 중요한 정확성 설명

- LiDAR는 바다유리의 가장자리를 단독으로 따는 장치가 아닙니다. 반사·투과가 있는 유리는 깊이 신뢰도가 낮을 수 있어, **LiDAR 평면 실측 + RGB 윤곽**을 결합합니다.
- 이 앱은 평평하게 놓인 바다유리의 **2차원 투영 윤곽**을 배치합니다. 두께와 3차원 안정성은 계산하지 않습니다.
- 충돌 판정은 선택한 회전의 NFP에 대해 수행하지만, 위치와 각도는 연속이고 조합 수가 매우 크므로 결과는 **탐색한 후보 중 추천 배치**입니다. 전역 최적을 증명한다고 표시하지 않습니다.
- 설정한 개수와 선택된 개수가 다르면 계산을 시작하지 않습니다. 모든 조각을 넣는 후보를 찾지 못한 경우에도 일부 조각만 배치한 결과를 성공으로 표시하지 않고, 틀·간격·회전·탐색량 설정을 조정하도록 안내합니다.
- 실제 mm 오차는 Apple이 이 용도에 대해 보증하지 않습니다. 행사 전 실기기·실조명에서 반복 측정하고 운영 설정의 가장자리 여백과 조각 간격에 오차를 반영해야 합니다.

## 폴더 구조

```text
SeaGlassNesting/
  App/                  앱 상태와 서비스 인터페이스
  Core/Geometry/        다각형, 볼록 분해, 민코프스키 합, NFP
  Core/Nesting/         후보 예산 기반 결정론적 beam search
  Core/Sensing/         ARKit LiDAR 및 Vision 윤곽 측정
  Features/             SwiftUI 체험 화면
  Resources/            Info.plist, 개인정보 manifest, 앱 아이콘
SeaGlassNestingTests/    기하/NFP/배치 단위 테스트
FieldKit/               A3 촬영 매트와 운영 체크리스트
.github/workflows/      무서명 IPA 자동 빌드
project.yml             XcodeGen 프로젝트 정의
```

## 현재 검증 범위

- 소스 구조, XML/plist, YAML, 자산과 PDF 렌더링은 Windows에서 정적 검증합니다.
- 실제 iOS SDK 컴파일과 XCTest는 포함된 GitHub Actions macOS 작업에서 수행하도록 구성했습니다.
- ARKit 카메라·LiDAR는 시뮬레이터에서 시험할 수 없으므로 최종 센서 조정은 실제 iPad Pro에서 해야 합니다.

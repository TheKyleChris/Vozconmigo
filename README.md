# Vozconmigo
Sing and be assessed.

## 자유 연습

![예시 음정을 표시하는 자유 연습 미리보기](docs/free-practice.png)

[개발 기획서 v0.2](docs/PLAN_v0.2.md)

- macOS에서 Xcode로 `Vozconmigo.xcodeproj`를 열고 Vozconmigo 스킴을 실행합니다. 실제 마이크 입력과 지연 시간은 기기에서 확인합니다.
- Swift 6 및 Apple SDK가 설치된 Mac에서 `swift test`로 코어 테스트를 실행합니다.
- `Preview/App.swift`는 고정된 예시 데이터로 화면 구성을 확인하는 별도 SwiftUI 데모입니다. 앱 타깃에는 포함되지 않습니다.

## 개발 팀을 맥에 한 번만 저장하기

서명이 필요한 기기에서 사용합니다. Xcode에서 팀을 직접 선택하면 Git이 추적하는 프로젝트 파일에 값이 기록될 수 있습니다. 이 변경을 Stash하면 다시 적용할 때까지 팀 선택이 사라질 수 있습니다.

1. Xcode에서 **Integrate → Pull**을 실행합니다. 변경 사항을 보관하라는 창이 뜨면 **Stash Changes**를 선택합니다. 다른 작업도 함께 보관했다면 Pull 후 해당 변경을 별도로 확인하세요.
2. Finder에서 복제한 저장소를 열고 `Vozconmigo.xcodeproj` 옆의 **SetupSigning.command**를 더블클릭합니다. 현재 프로젝트와 최근 Stash에서 찾은 팀이 맞으면 Enter를 누릅니다. 여러 팀이 있으면 사용할 10자리 Team ID를 입력합니다.
3. ID를 찾지 못하면 창을 닫고 Xcode의 **Signing & Capabilities → Team**에서 본인 팀을 선택한 뒤 저장합니다. 설정 도구를 다시 실행하고, 프로젝트에 직접 기록된 팀 변경은 **Integrate → Stash Changes**로 보관합니다.
4. 프로젝트를 닫았다가 다시 열고 **⌘R**로 실행합니다. 이후에는 같은 복제본에서 Pull만 하면 됩니다.

`Signing.xcconfig`가 Debug와 Release에서 맥 전용 `LocalSigning.xcconfig`를 읽습니다. 팀을 바꾸려면 이 파일의 `DEVELOPMENT_TEAM` 값을 수정하세요. 도구는 기존 파일을 덮어쓰거나 Stash를 적용·삭제하지 않습니다. 타깃에 직접 지정한 팀이 있으면 그 값이 우선합니다.

## 맥에서 허밍 확인하기

1. Xcode에서 **Integrate → Pull**로 최신 코드를 받고 **My Mac**을 선택한 뒤 **⌘R**로 실행합니다.
2. **설정 → 화면 반응 속도**에서 **안정**을 선택하고 **자유 연습에서 작은 허밍 감지**가 켜져 있는지 확인합니다.
3. **자유 연습 → 마이크 켜기**를 누르고 편한 중저음으로 3초간 ‘음’을 냅니다. 소리를 줄였다가 키우고 한 음 위로 이동합니다. 차단 기준이 목소리를 따라 올라가는지, 음을 바꿀 때 미터와 그래프가 함께 이동하는지 봅니다.
4. ‘입력 작음’이 계속 보이면 **설정 → 목소리 감지**에서 **보통**이나 **민감**을 선택합니다. 주변 기계음이 잡히면 작은 허밍 감지를 끌 수 있습니다.

## 클라우드에서 오디오 처리 테스트 실행

저장소 루트에서 다음 명령으로 입력 큐, 타임스탬프, 가이드 음 생성과 재생 종료 후 무음을 검사합니다.

```sh
cc -std=gnu11 -Wall -Wextra -I Sources/VozDSP/include Sources/VozDSP/Realtime.c Tests/VozDSP/realtime_test.c -lm -o /tmp/voz-dsp-test && /tmp/voz-dsp-test
```

# Vozconmigo
Sing and be assessed.

## 자유 연습

![예시 음정을 표시하는 자유 연습 미리보기](docs/free-practice.png)

[개발 기획서 v0.2](docs/PLAN_v0.2.md)

- macOS에서 Xcode로 `Vozconmigo.xcodeproj`를 열고 Vozconmigo 스킴을 실행합니다. 실제 마이크 입력과 지연 시간은 기기에서 확인합니다.
- Swift 6 및 Apple SDK가 설치된 Mac에서 `swift test`로 코어 테스트를 실행합니다.
- `Preview/App.swift`는 고정된 예시 데이터로 화면 구성을 확인하는 별도 SwiftUI 데모입니다. 앱 타깃에는 포함되지 않습니다.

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

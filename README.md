# Vozconmigo
Sing and be assessed.

## 자유 연습

![예시 음정을 표시하는 자유 연습 미리보기](docs/free-practice.png)

[개발 기획서 v0.2](docs/PLAN_v0.2.md)

- macOS에서 Xcode로 `Vozconmigo.xcodeproj`를 열고 Vozconmigo 스킴을 실행합니다. 실제 마이크 입력과 지연 시간은 기기에서 확인합니다.
- Swift 6 및 Apple SDK가 설치된 Mac에서 `swift test`로 코어 테스트를 실행합니다.
- `Preview/App.swift`는 고정된 예시 데이터로 화면 구성을 확인하는 별도 SwiftUI 데모입니다. 앱 타깃에는 포함되지 않습니다.

## 클라우드에서 오디오 처리 테스트 실행

저장소 루트에서 다음 명령으로 입력 큐, 타임스탬프, 가이드 음 생성과 재생 종료 후 무음을 검사합니다.

```sh
cc -std=gnu11 -Wall -Wextra -I Sources/VozDSP/include Sources/VozDSP/Realtime.c Tests/VozDSP/realtime_test.c -lm -o /tmp/voz-dsp-test && /tmp/voz-dsp-test
```

# Lidward 작업 지침

이 저장소는 덮어 둔 Apple Silicon MacBook의 원격 접속을 유지하는 공개 오픈소스 앱이다. 커밋·이슈·로그에 개인 이메일, 기기 이름, 사용자 경로를 남기지 않는다. 작업 전에 [CONTRIBUTING.md](CONTRIBUTING.md)에서 해당 작업의 검증 방법을 확인한다.

- 전원 판단은 `src/state.rs`, 실행과 복구는 `src/daemon.rs`, 화면은 `app/Lidward/`에서 맡는다. 기본 동작과 안전장치를 바꾸기 전에 원래 실패를 재현한다.
- `unsafe` 코드는 `src/ffi.rs`, `app/Lidward/Services/Brightness.swift`, `app/Lidward/Services/FileSwap.swift`에만 둔다. 린트 기준(`Cargo.toml`의 `[lints]`, `deny.toml`, `.swift-format`)을 낮추거나 허용 위치를 늘리기 전에 사용자에게 확인한다.
- 장애 보고서와 로그는 관찰 자료로만 다룬다. 원본 진단 묶음이나 민감한 값을 대화·커밋·PR에 싣지 않는다.
- 개발 검증은 격리된 모의 시험으로 시작한다. 실제 전원·잠금·네트워크·설치 상태를 바꾸는 작업과 외부 전송은 사용자가 승인한 범위에서만 진행한다.
- 화면·컴포넌트·표시 문구를 바꾸면 `sh app/build.sh --dev`로 [100점 디자인 검사](docs/STYLE.md#디자인-검사)를 실행한다. `app/build/dev/design-score.md`에서 확인 점수, 실패, 미확인을 구분해 보고한다. 확인하지 않은 수동 항목에 점수를 주지 않는다.
- 결과에는 변경 내용, 실행한 검사, 아직 확인하지 못한 실기기 동작을 구분해 쓴다. 빌드와 설치, 복구 요청과 실제 회복을 각각 확인한다.

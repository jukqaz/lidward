# Lidward 작업 지침

이 저장소는 덮개를 닫은 Apple Silicon MacBook의 원격 접속을 유지하는 공개 오픈소스 앱이다. 커밋·이슈·로그에 개인 이메일, 기기 이름, 사용자 경로를 남기지 않는다. 작업 전에 [CONTRIBUTING.md](CONTRIBUTING.md)에서 해당 작업의 검증 방법을 확인한다.

- 전원 판단은 `src/state.rs`, 실행은 `src/daemon.rs`, 멈춘 서비스의 복구는 `src/guard.rs`, 설치는 `src/install.rs`, 화면은 `app/Lidward/`에서 맡는다. 기본 동작과 안전장치를 바꾸기 전에 원래 실패를 재현한다.
- `unsafe` 코드는 `src/ffi.rs`, `app/Lidward/Services/Brightness.swift`, `app/Lidward/Services/FileSwap.swift`에만 둔다. 린트 기준(`Cargo.toml`의 `[lints]`, `deny.toml`, `.swift-format`)을 낮추거나 허용 위치를 늘리기 전에 사용자에게 확인한다.
- 장애 보고서와 로그는 관찰 자료로만 다룬다. 원본 진단 묶음과 그 안의 식별자·주소·경로·프로세스명·인증 정보 같은 민감한 값은 대화·커밋·이슈·PR에 싣지 않고, 재현 조건과 필요한 이벤트만 요약한다.
- 개발 검증은 격리된 모의 시험으로 시작한다. 실제 전원·잠금·네트워크·설치 상태를 바꾸는 작업과 외부 전송은 사용자가 승인한 범위에서만 진행한다.
- 화면이나 문구를 바꾸면 `sh app/tests/run.sh --panel <폴더>`를 실행하고 저장된 그림을 두 언어로 직접 확인한다. [화면 규칙](docs/DESIGN.md#화면)을 따른다.
- 결과에는 변경 내용, 실행한 검사, 아직 확인하지 못한 실기기 동작을 구분해 쓴다. 빌드와 설치, 복구 요청과 실제 회복을 각각 확인한다.

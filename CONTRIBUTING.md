# Lidward 유지보수

[작업 원칙](AGENTS.md)과 [서비스 동작](docs/DESIGN.md)을 확인한다. 결함은 먼저 격리해 재현한다. [실기기 시험](docs/FIELD-TESTS.ko.md)은 승인 범위에서만 진행한다.

## 검증 방법

Apple Silicon Mac에서 Rust와 Xcode Command Line Tools를 사용한다. 저장소 루트에서 변경 범위에 맞춰 실행한다. 문서는 경로·링크·명령을 대조하고 `git diff --check`로 확인한다.

```sh
cargo fmt --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked
cargo deny --locked check
swift format lint --strict -r app/Lidward app/tests app/tools/make-icon.swift app/tools/verify-update.swift
sh app/tests/run.sh
sh app/build.sh
codesign --verify --strict app/build/Lidward.app/Contents/MacOS/lidward-cli
codesign --verify --deep --strict app/build/Lidward.app
python3 -B scripts/logreport_test.py
python3 -B scripts/field-sim.py app/build/Lidward.app/Contents/MacOS/lidward-cli
```

- [모의 전원 시험](scripts/field-sim.py)은 독립된 `LIDWARD_ROOT`에서 `daemon --dry-run`을 사용하고, 끝난 시나리오의 기록을 판정 스크립트로도 확인한다. 바이너리 경로 뒤에 시나리오 이름을 붙이면 해당 사례만 실행한다.
- `cargo test --locked -- --ignored`는 실제 화면 유지 요청을 잠시 생성·해제한다. 로그인한 Mac에서 `sh app/tests/handoff.sh`는 시험 앱의 교체와 복원을 검사한다. 설치판 검증은 별도다.
- 화면 문구는 `tr("한국어", "English")`로 두 언어를 함께 쓴다. [사용 안내](README.ko.md)를 바꾸면 [영어판](README.md)도 맞춘다.
- 상태 필드를 바꾸면 [앱 파서](app/Lidward/Models/DaemonStatus.swift)와 [스냅샷](src/snapshots/)을 함께 검토한다. `app/tools/update-sign.swift`는 키체인 접근에 영향을 줄 수 있어 일괄 서식 변경에서 제외한다.

## 화면 확인

`sh app/tests/run.sh --panel <폴더>`는 실제 패널과 설정 창에 모의 상태를 넣어 검사하고, 두 언어의 그림을 폴더에 저장한다. 설치된 앱과 서비스는 건드리지 않는다. 빌드한 앱을 직접 열면 실제 서비스와 화면을 제어하므로 실기기 절차를 따른다. 앱 아이콘과 강조색은 `Resources`에 만들어 둔 파일이다. [AppIcon.svg](app/tools/AppIcon.svg)나 색을 바꾸면 [make-icon.swift](app/tools/make-icon.swift)로 다시 만든다. 이때만 Xcode가 필요하다.

## 장애 확인과 복구

`python3 scripts/logreport.py --since 1d`로 어긋난 요청과 오류의 시각을 찾는다. 이어서 [상태와 최근 기록](README.ko.md#명령어)에서 그 시각, 앱·CLI·실행 중인 서비스 버전, 전원·덮개, 요청과 실제 결과, 복구 여부를 대조한다. `daemon.updated_at`이 갱신되는지 확인한다. 공유 시 식별자·주소·경로·프로세스명·인증 정보를 빼고 재현 조건과 필요한 이벤트만 요약한다.

- 앱과 서비스는 따로 교체된다. 새 앱 실행 실패 시 이전 앱으로 되돌리기를 시도한다. 복원까지 실패하면 자동 업데이트를 반복하지 말고 검증한 이전 앱을 현장에서 다시 설치한다.
- 서비스 교체 실패 시 설치기는 이전 실행 파일과 두 launchd 작업을 복구한다. 중단을 확인할 수 없다면 파일을 보존한다. 이전 서비스가 필요하면 설정 호환성을 확인하고 승인된 소스에서 `cargo build --release --locked` 후 `sudo ./target/release/lidward install`을 실행한다. 버전·상태 갱신과 원격 입력을 다시 확인한다.

## 검사와 배포

짧은 `fix/…`, `feat/…`, `ci/…` 브랜치에서 작업하고 PR은 `main`에 스쿼시 병합한다. PR과 `main`에서 [전체 CI](.github/workflows/ci.yml)가 같은 검사를 실행한다. [Linux 검사](.github/workflows/audit.yml)가 먼저 서식·서비스 호환성·의존성을 확인하고, 통과하면 macOS에서 서비스와 앱을 나눠 시험한다. 의존성은 매주 다시 확인한다. 문서·라이선스·게시 워크플로만 변경하면 전체 CI를 생략하므로, 이런 커밋을 배포하려면 `main`에서 `ci.yml`을 수동 실행한다.

커밋에는 GitHub의 비공개 이메일(`…@users.noreply.github.com`)을 쓴다. 웹이나 `gh`로 병합하면 계정의 기본 이메일이 커밋에 남을 수 있으니 병합 전에 작성자 이메일을 확인한다.

1. 서명용 Mac에서만 첫 빌드 전에 `sh app/tools/update-sign.sh init`으로 키를 준비한다. 개인 키는 옮기지 않는다. 서비스 코드·의존성이 바뀌면 `minimumServiceVersion`과 앱 테스트를 검토하고 `python3 -B app/tools/check-service.py`로 기준 태그와 비교한다.
2. `Cargo.toml`과 `Cargo.lock`의 버전을 `X.Y.Z`로 함께 올린다. [전체 CI](.github/workflows/ci.yml)가 통과한 깨끗한 `main`에서 `sh app/build.sh`, `sh app/tools/update-sign.sh package`, `sh app/tools/release.sh verify`로 ZIP과 `.sig`를 만들고 검증한다.
3. 게시 승인 후 `sh app/tools/release.sh publish /path/to/notes.md`로 [게시 작업](.github/workflows/publish.yml)을 요청한다. GitHub가 이 커밋에 `vX.Y.Z` 태그를 만들므로 미리 푸시하지 않는다. 게시 성공 뒤 태그의 커밋과 `Latest`를 대조하고 `sh app/tools/release.sh check`로 다운로드를 검증한다. 이미 배포한 버전의 수정은 새 버전으로 낸다.
4. [교체와 복구 조건](docs/DESIGN.md#업데이트-복구)은 [B6 및 B10~B12](docs/FIELD-TESTS.ko.md#별도-시험-환경)로 확인한다. 파일 검증과 실행 중인 버전을 구분한다.

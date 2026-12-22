# Lidward 화면 규칙

## 현재 앱

[상태 메뉴](../app/Lidward/Views/StatusMenu.swift)는 `NSStatusItem`과 `NSMenu`를 사용한다. [메뉴별 동작](../README.md#사용)은 사용 안내를 따른다.

- 상단 세 줄에는 상태, 전원·잔량, 덮개·실측 밝기를 표시한다. 클릭 동작은 없다. [서비스 보고](../app/Lidward/Models/DaemonStatus.swift)가 오래됐거나 값을 읽지 못하면 ‘미확인’으로 표시한다. 외부 방지와 출처 미확인을 구분한다.
- 첫 그룹에는 밝기 시간, 로그인 시 실행, 자동 업데이트, 업데이트 작업을 둔다. 미지원 밝기 시간은 ‘사용 불가’로 표시하고 선택은 보존한다. 앱·서비스 버전은 업데이트 도움말과 결과에 함께 표시한다.
- 서비스 버전이 불명확하면 경고 아이콘과 **서비스 버전 다시 확인…**을 표시한다. 이때 관리자 승인은 요청하지 않는다. 설치·업데이트 중에는 충돌하는 명령을 비활성화한다.
- 둘째 그룹은 최근 기록과 FileVault 재시동이다. 기록은 로딩·빈 목록·오류·직전 결과를 구분한다. 재시동은 인증과 안내를 한 창에 담고 빈 암호로 실행할 수 없게 한다. 기본 동작은 취소다. 마지막 그룹에는 종료만 둔다.

## 표현과 조작

다크 모드에서 최소 폭 240pt, 상태 영역 높이 64pt를 쓴다. 명령의 여백·호버·체크·하위 메뉴는 [macOS 기본 메뉴](https://developer.apple.com/design/human-interface-guidelines/menus)에 맡긴다. 읽기 전용 기록도 충분한 대비를 유지한다. [접근성 지침](https://developer.apple.com/design/human-interface-guidelines/accessibility)을 참고하고 배점과 크기는 프로젝트 기준으로 평가한다.

<a name="11-디자인-검사"></a>

## 디자인 검사

`sh app/build.sh --dev`를 실행한 뒤 `app/build/dev/design-score.md`에서 통과·실패·미확인을 구분한다. 누락된 항목은 환산하지 않는다. 키보드와 VoiceOver는 채점에서 제외한다.

| 배점 | 확인 기준 |
|---|---|
| 자동 80점 | [평가표](../app/tests/design.py)의 16개 항목을 각 5점으로 계산한다. 같은 항목의 모든 장면이 통과해야 한다. |
| 화면 전체 대비 10점 | 기본 상태·호버·하위 메뉴에서 일반 글자 4.5∶1, 의미가 있는 그래픽 3∶1 이상을 확인한다. 색이 없어도 상태를 구분할 수 있어야 한다. |
| 사용성 10점 | 처음 쓰는 사람이 모의 앱에서 도움 없이 밝기 시간 변경, 자동 업데이트 확인, 로그 폴더 찾기를 완료하고 긴 문구를 읽을 수 있어야 한다. |

수동 확인은 `app/build/dev/design-review-template.json`을 복사해 `passed`와 `evidence`를 채운다. 미확인은 `null`로 둔다. `LIDWARD_DESIGN_REVIEW=app/build/dev/my-review.json sh app/build.sh --dev`로 합산한다. [화면 검사](../CONTRIBUTING.md#화면-확인)과 [실기기 검증](FIELD-TESTS.ko.md)은 구분한다.

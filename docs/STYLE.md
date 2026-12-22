# Lidward 화면 규칙

## 현재 앱

메뉴 막대 아이콘을 누르면 [패널](../app/Lidward/Views/PanelView.swift)이 열린다. 목록은 [기본 메뉴](../app/Lidward/Views/PanelMenus.swift)로 연다. 별도 설정 창은 두지 않는다. [동작 설명](../README.ko.md#사용)은 사용 안내를 따른다.

- **무대:** 덮은 맥북 틈으로 새는 빛이 지금 상태다. 호박색은 켜 둠, 빛이 없는 열린 맥북은 잠들 수 있음, 붉은색은 보호로 멈춤이다. 라이트 모드에서도 어둡게 둔다. 외관이 바뀌는 동작은 ‘동작 줄이기’를 따른다.
- **제목과 설명:** [서비스 보고](../app/Lidward/Models/DaemonStatus.swift)에 따라 제목은 지금 상태를, 다음 한 줄은 언제 바뀌는지를 말한다. 보고가 오래됐거나 읽지 못한 값은 추측하지 않는다. 다른 앱의 잠자기 방지와 출처를 모르는 방지를 구분한다. 화면이 잠길 수 있으면 제목으로 알린다.
- **두 줄:** “덮개를 닫으면” 아래에 충전 중과 배터리를 둔다. 지금 쓰는 전원에 ‘지금’을 붙이고 오른쪽에 고른 동작을 쓴다. 조건 이름 대신 결과를 쓰며, 줄을 누르면 고를 수 있는 동작이 메뉴로 열린다. 서비스를 설치하거나 업데이트해야 하면 이 자리에 단추 하나를 둔다.
- **배터리에서 고른 값:** 한 번만 쓴다. 끝나는 시각은 Mac의 12·24시간제를 따른다.
- **아래 줄:** 배터리 기준을 쓴다. 화면 밝기 조절에 문제가 있으면 그 내용을 대신 쓴다.
- 덮개를 닫은 채 고른 값 때문에 바로 잠들게 되면 먼저 확인한다. 앱을 종료할 때 서비스가 계속 켜 두고 있으면 그대로 둘지 묻는다. FileVault 재시동은 인증과 안내를 한 창에 담고 기본 동작을 취소로 둔다.

## 표현과 조작

폭은 312pt이고 모든 상태의 높이가 같다. 라이트·다크 색은 [Palette](../app/Lidward/Support/Palette.swift) 한 곳에서 정한다. 문구는 `tr("한국어", "English")`로 두 언어를 나란히 쓰고, 두 언어 모두 잘리지 않아야 한다. 메뉴의 여백·호버·체크는 [macOS 기본 메뉴](https://developer.apple.com/design/human-interface-guidelines/menus)에 맡긴다. [접근성 지침](https://developer.apple.com/design/human-interface-guidelines/accessibility)을 참고하고 배점과 크기는 프로젝트 기준으로 평가한다.

<a name="11-디자인-검사"></a>

## 디자인 검사

`sh app/build.sh --dev`를 실행한 뒤 `app/build/dev/design-score.md`에서 통과·실패·미확인을 구분한다. 누락된 항목은 환산하지 않는다. 같은 폴더의 `panel-*.png`에 두 언어와 두 외관의 상태별 화면을 남긴다. 키보드와 VoiceOver는 채점에서 제외한다.

| 배점 | 확인 기준 |
|---|---|
| 자동 80점 | [평가표](../app/tests/design.py)의 16개 항목을 각 5점으로 계산한다. 같은 항목의 모든 장면이 통과해야 한다. |
| 화면 전체 대비 10점 | 기본 상태·호버·메뉴에서 일반 글자 4.5∶1, 의미가 있는 그래픽 3∶1 이상을 확인한다. 색이 없어도 상태를 구분할 수 있어야 한다. |
| 사용성 10점 | 처음 쓰는 사람이 모의 앱에서 도움 없이 충전기 빼고 1시간 켜 두기, 배터리 기준 변경, 최근 기록 찾기를 완료하고 긴 문구를 읽을 수 있어야 한다. |

수동 확인은 `app/build/dev/design-review-template.json`을 복사해 `passed`와 `evidence`를 채운다. 미확인은 `null`로 둔다. `LIDWARD_DESIGN_REVIEW=app/build/dev/my-review.json sh app/build.sh --dev`로 합산한다. [화면 검사](../CONTRIBUTING.md#화면-확인)과 [실기기 검증](FIELD-TESTS.ko.md)은 구분한다.

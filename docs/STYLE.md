# Lidward 화면 규칙

## 구성

메뉴 막대의 등대를 누르면 [패널](../app/Lidward/Views/PanelView.swift)이 열린다. 왼쪽과 오른쪽 클릭이 같다. 패널에는 매일 쓰는 것만 두고 나머지는 [설정 창](../app/Lidward/Views/SettingsView.swift)에 둔다.

- **하늘:** 낮은 켜짐, 밤은 꺼짐, 흐림은 중지됨이거나 확인이 필요한 상태다. 장식이므로 같은 뜻을 아래 글자로도 말한다. 바뀌는 동작은 ‘동작 줄이기’를 따른다.
- **제목과 설명:** [문구](../app/Lidward/Models/StatusText.swift)는 제목으로 지금 상태를, 다음 한 줄로 언제 바뀌는지를 말한다. 보고가 오래됐거나 읽지 못한 값은 추측하지 않는다.
- **선택:** 끄기·자동·계속 켜기 중 고른 값을 늘 보여 준다. 잠깐 켜기가 도는 동안에는 고른 값을 회색으로 두고 시간 단추를 강조한다.
- **설치:** 서비스를 설치하거나 업데이트해야 하면 선택 대신 단추 하나를 둔다.
- **설정 창:** 표준 도구 막대 탭(일반·화면·안전·상태)과 묶음 양식을 쓴다. ‘저장’ 단추 없이 바로 적용한다.
- **확인 창:** 덮개를 닫은 채 바로 잠들게 되는 선택, 켜진 채 종료, FileVault 재시동에서만 묻는다. 재시동은 취소가 기본이다.

## 표현과 조작

- **유리:** 패널에서 조작부 한 장에만 Liquid Glass를 쓴다. 유리 위에 유리를 겹치지 않는다. 떠 있는 톱니만 따로 유리 단추다.
- **색:** [Palette](../app/Lidward/Support/Palette.swift) 한 곳에서 정한다. 강조색 위의 흰 글자는 두 외관 모두 4.5∶1 이상이다. 나머지는 시스템 색을 쓴다.
- **등대:** [메뉴 막대 아이콘](../app/Lidward/Support/MenuBarIcon.swift), 패널, [앱 아이콘](../app/tools/make-icon.swift)이 같은 등대다. 빛줄기는 켜짐, 빈 등실은 꺼짐, 느낌표는 확인 필요다. 다른 앱과 겹치는 커피잔·달·번개는 쓰지 않는다.
- **크기:** 패널 폭은 344pt다. 설치 안내를 빼면 모든 상태의 높이가 같다.
- **문구:** `tr("한국어", "English")`로 두 언어를 나란히 쓰고, 두 언어 모두 잘리지 않아야 한다. 짧은 일상어로 쓴다. 기능 이름은 ‘절전 방지’, 상태는 ‘켜짐·꺼짐·중지됨’이다. ‘유지’, ‘해제’, ‘트리거’, ‘세션’ 같은 내부 용어는 화면에 쓰지 않는다.

[Apple 재질 지침](https://developer.apple.com/design/human-interface-guidelines/materials)과 [접근성 지침](https://developer.apple.com/design/human-interface-guidelines/accessibility)을 따르고 배점과 크기는 프로젝트 기준으로 평가한다.

<a name="11-디자인-검사"></a>

## 디자인 검사

`sh app/build.sh --dev`를 실행한 뒤 `app/build/dev/design-score.md`에서 통과·실패·미확인을 구분한다. 누락된 항목은 환산하지 않는다. 같은 폴더의 `panel-*.png`와 `settings-*.png`에 두 언어의 화면을 남긴다. 키보드와 VoiceOver는 채점에서 제외한다.

| 배점 | 확인 기준 |
|---|---|
| 자동 80점 | [평가표](../app/tests/design.py)의 16개 항목을 각 5점으로 계산한다. 같은 항목의 모든 장면이 통과해야 한다. |
| 화면 전체 대비 10점 | 패널과 설정 창에서 일반 글자 4.5∶1, 의미가 있는 그래픽 3∶1 이상을 확인한다. 색이 없어도 상태를 구분할 수 있어야 한다. |
| 사용성 10점 | 처음 쓰는 사람이 모의 앱에서 도움 없이 충전기 빼고 1시간 켜 두기, 배터리 기준 변경, 최근 기록 찾기를 완료하고 긴 문구를 읽을 수 있어야 한다. |

수동 확인은 `app/build/dev/design-review-template.json`을 복사해 `passed`와 `evidence`를 채운다. 미확인은 `null`로 둔다. `LIDWARD_DESIGN_REVIEW=app/build/dev/my-review.json sh app/build.sh --dev`로 합산한다. [화면 검사](../CONTRIBUTING.md#화면-확인)과 [실기기 검증](FIELD-TESTS.ko.md)은 구분한다.

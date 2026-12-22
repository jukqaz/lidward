# 덮개를 닫을 때의 전원과 화면

MacBook은 보통 [덮개를 닫으면 잠든다](https://support.apple.com/ko-kr/guide/mac-help/mh10330/mac). Lidward는 [외장 화면](https://support.apple.com/ko-kr/102501) 없이 원격으로 사용하는 경우를 다룬다.

| 목적 | 동작과 한계 |
|---|---|
| Mac을 깨어 있게 유지 | [유휴 잠자기 방지](https://developer.apple.com/documentation/iokit/kiopmassertiontypepreventuseridlesystemsleep)만으로는 덮개 잠자기를 막을 수 없다. 서비스가 켜져 있는 동안 `pmset -a disablesleep 1`을 적용한다. [전역 값](https://github.com/apple-oss-distributions/PowerManagement/blob/main/pmset/pmset.m)이라 여러 앱이 동시에 쓰면 마지막 변경자를 알 수 없다. 직접 설정한 값만 해제한다. |
| 화면 자동 꺼짐 방지 | [IOKit 화면 유지 요청](https://developer.apple.com/documentation/iokit/kiopmassertiontypepreventuseridledisplaysleep)을 사용한다. 이미 꺼진 화면을 켜지는 않는다. 서비스 교체 중에는 설치기가 같은 요청을 유지한다. |
| 내장 화면 어둡게 유지 | [메뉴 앱](../app/Lidward/Services/Brightness.swift)이 밝기를 저장하고 0%로 낮춘다. 디스플레이 끄기와 [잠금 설정](https://support.apple.com/ko-kr/guide/mac-help/mchlp2270/mac)은 건드리지 않는다. 화면이 어두워도 잠기지 않을 수 있다. |

## 밝기 복원

밝기만 비공개 `DisplayServices`에 의존한다. 기존 [CGDisplayIOServicePort](https://developer.apple.com/documentation/coregraphics/cgdisplayioserviceport%28_%3A%29) 방식은 [Apple Silicon에서 제약](https://developer.apple.com/forums/thread/779945)이 있다. macOS 27.3에서 덮개를 닫고 읽었을 때 기존 방식은 포트를 반환하지 않았고 `DisplayServicesGetBrightness`는 0%를 반환했다.

처음부터 2% 이하면 손대지 않는다. 밝기가 돌아오지 않으면 덮개를 열고 포인터를 움직인 뒤 필요하면 밝기 키를 쓴다. 복원을 확인하기 전에 데이터나 앱을 지우지 않는다. API를 쓸 수 없어도 전원 서비스는 동작한다. [밝기 정책](../app/Lidward/Services/BrightnessPolicy.swift) · [저장과 복원](../app/Lidward/Services/BrightnessSession.swift)

## 잠자기와 복귀

전원 분리 후에도 닫힌 Mac이 깨어 있을 수 있어 [조건 확인](DESIGN.md#유지와-해제) 후 `pmset sleepnow`를 요청한다. 전원이 돌아오면 `caffeinate -u -t 30`으로 사용자 활동을 알린다. 30초 내에는 실제 잠자기를 감지한 경우만 반복한다. [실제 깨우기와 원격 복귀](FIELD-TESTS.ko.md)는 별도로 확인한다.

## FileVault 재시동

[메뉴 앱](../app/Lidward/Services/FileVaultRestart.swift)은 로그인 암호를 한 번 받아 별도 익명 파이프로 `sudo`와 `fdesetup`에 전달한다. 현재 계정에 관리자와 디스크 잠금 해제 권한이 모두 필요하다. 명령행 인수·환경 변수·파일·로그에 암호를 남기지 않으며 `sudo -k`로 기존 인증 기록을 재사용하거나 갱신하지 않는다. 입력 취소·2분 만료·사용자 전환 시 중단한다.

재시동까지 키가 메모리에 남아 보호 수준이 낮아진다. 한 번만 디스크 잠금을 자동으로 풀며 Mac 로그인 설정은 유지한다.

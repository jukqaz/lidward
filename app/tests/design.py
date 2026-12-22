"""Score the native panel and settings window with isolated service snapshots on every dev build."""
import hashlib
import json
import os
import platform
import subprocess
import sys
from datetime import datetime
from pathlib import Path

APP = Path(__file__).resolve().parents[1]
OUT = APP / "build/dev"
# One result per independent criterion. More samples never increase its weight.
AUTO = {
    "appearance": ("외관", "라이트·다크와 낮·밤·흐림의 하늘 색이 모두 다름, 메뉴 막대 등대 세 개는 22×18pt 템플릿"),
    "contrast": ("대비", "두 외관의 실제 색 조합에서 흰 글자 4.5∶1, 의미 있는 흰 그림 3∶1 이상"),
    "size": ("크기", "모든 상태와 두 언어에서 폭 344pt, 안내가 없을 때 높이가 같고 400pt 이내"),
    "placement": ("위치", "메뉴 막대 양 끝에서도 패널 전체가 화면 안에 표시"),
    "states": ("상태", "모든 상태의 하늘·메뉴 막대 아이콘·제목이 일치하고 다음에 언제 바뀌는지 한 줄로 설명"),
    "fit": ("정렬", "두 언어의 모든 상태를 실제 글꼴로 재서 잘리는 문구 없음"),
    "language": ("언어", "한국어 화면은 한국어, 영어 화면에는 한글 없음"),
    "choices": ("선택", "끄기·자동·계속 켜기를 누른 대로 표시하고 명령 하나만 전달, 취소하면 원래대로"),
    "timers": ("잠깐 켜기", "네 시간의 단추와 명령 일치, 다시 누르면 끄고 남은 시간 표시"),
    "service": ("설치", "서비스 미설치·중단·구버전·버전 미확인 구분, 실행할 수 없으면 클릭 차단"),
    "safety": ("중복 방지", "적용 중에는 선택·시간·설치 명령 차단"),
    "general": ("일반", "로그인·알림·자동 업데이트가 서로 독립적, 확인·진행·새 버전·미지원 구분"),
    "sliders": ("밝기와 배터리", "안 쓸 때 밝기와 배터리 기준의 표시·범위·명령 일치, 적용할 수 없으면 비활성"),
    "history": ("기록", "상태 탭을 열 때 조회, 중간 상태 구별, 최신 8개만 표시하고 원문 노출 없음"),
    "structure": ("탐색", "패널에는 선택·시간·톱니만, 설정은 표준 도구 막대 탭 4개, ⌘,·⌘W·⌘Q 동작"),
    "restart": ("재시동", "보안 입력창 하나, 취소가 기본. 관리자와 FileVault 입력 분리"),
}
MANUAL = {
    "visibility": ("화면 전체 대비", "실제 화면의 패널과 설정 창에서 일반 글자 4.5∶1, 의미 있는 그래픽 3∶1 이상. 색 없이 상태 구별"),
    "usability": ("사용성", "처음 쓰는 사람이 충전기 빼고 1시간 켜 두기·배터리 기준 변경·최근 기록 찾기를 도움 없이 완료. 잘림·겹침 0건"),
}
AUTO_POINTS = 5
MANUAL_POINTS = 10
SOURCES = (
    "[Apple 접근성](https://developer.apple.com/design/human-interface-guidelines/accessibility) · "
    "[Apple 대비](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/sufficient-contrast-evaluation-criteria/) · "
    "[설정](https://developer.apple.com/design/human-interface-guidelines/settings) · "
    "[로딩](https://developer.apple.com/design/human-interface-guidelines/loading) · "
    "[WCAG 글자 대비](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html) · "
    "[그래픽 대비](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html)"
)


def revision():
    """Invalidate manual observations if UI sources, scoring rules or host OS change."""
    digest = hashlib.sha256(platform.mac_ver()[0].encode())
    paths = list((APP / "Lidward").rglob("*.swift"))
    paths += (APP / "tests/panel").glob("*.swift")
    paths += [APP / name for name in ("tests/run.sh", "tests/design.py", "build.sh", "../Cargo.toml", "Lidward/Resources/AppIcon.icns")]
    for path in sorted(paths):
        digest.update(str(path.relative_to(APP)).encode() + b"\0")
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def collect(command):
    result = subprocess.run(command, cwd=APP, text=True, stdout=subprocess.PIPE,
                            env=dict(os.environ, LIDWARD_RENDER=str(OUT)))
    data = {}
    for line in result.stdout.splitlines():
        if not line.startswith(("PASS\t", "FAIL\t")):
            if result.returncode:
                print(line, file=sys.stderr)
            continue
        state, key, detail = line.split("\t", 2)
        if key not in AUTO or key in data or not detail.strip():
            raise ValueError(f"잘못된 검사 결과 {key}")
        data[key] = (state == "PASS", detail)
    if result.returncode and not any(not ok for ok, _ in data.values()):
        raise ValueError(f"{command[-1]} 검사 실행 실패 ({result.returncode})")
    return data


def review(path, version):
    obj = json.loads(Path(path).read_text())
    if obj.get("revision") != version:
        raise ValueError("수동 검토본과 현재 앱 또는 검사 환경이 다릅니다.")
    results = {}
    for key, item in obj["checks"].items():
        if key not in MANUAL or not isinstance(item, dict):
            raise ValueError(f"잘못된 수동 항목 {key}")
        if item.get("passed") is None:
            continue
        note = item.get("evidence")
        if type(item["passed"]) is not bool or not isinstance(note, str) or not note.strip():
            raise ValueError(f"{key} 항목의 통과 여부와 관찰 근거가 필요합니다.")
        results[key] = (item["passed"], note.strip())
    return results


def report(results, errors, version):
    weights = {**dict.fromkeys(AUTO, AUTO_POINTS), **dict.fromkeys(MANUAL, MANUAL_POINTS)}
    if sum(weights.values()) != 100 or AUTO.keys() & MANUAL.keys():
        raise ValueError("배점 합계 또는 중복 항목을 확인하세요.")
    auto = sum(weights[k] for k in AUTO if k in results and results[k][0])
    manual = sum(weights[k] for k in MANUAL if k in results and results[k][0])
    pending = sum(weights[k] for k in weights.keys() - results.keys())
    failed = [key for key, (ok, _) in results.items() if not ok]
    reviewed = len(MANUAL.keys() & results.keys())
    status = "검사 오류" if errors else "수정 필요" if failed else "수동 확인 필요" if pending else "모두 통과"
    heading = f"Lidward 디자인 · 확인 {auto + manual}/100점 · 미확인 {pending}점 · {status}"
    lines = [
        f"# {heading}", "",
        f"자동 {auto}/{len(AUTO)*AUTO_POINTS}점 · 수동 {reviewed}/{len(MANUAL)}건 확인 · 실패 {len(failed)}건",
        "", f"{datetime.now().astimezone():%Y-%m-%d %H:%M %Z} · macOS {platform.mac_ver()[0]} · {version[:12]}",
        "", f"자동 항목은 각 {AUTO_POINTS}점, 수동 항목은 각 {MANUAL_POINTS}점입니다. 미확인은 합산하지 않습니다. 자동 검사 하나라도 실패하거나 누락되면 빌드 검증이 실패합니다.",
        "", "| 관점 | 통과 기준 | 판정 | 측정 또는 관찰 |", "|---|---|---|---|",
    ]
    groups = {**AUTO, **MANUAL}
    for key, (group, criterion) in groups.items():
        ok, evidence = results.get(key, (None, "직접 확인 필요" if key in MANUAL else "결과 누락"))
        verdict = {True: f"통과 {weights[key]}점", False: "실패 0점", None: f"미확인 {weights[key]}점"}[ok]
        evidence = evidence.replace("|", r"\|").replace("\n", " ")
        lines.append(f"| {group} | {criterion} | {verdict} | {evidence} |")
    lines.extend([
        "", *errors,
        "모의 데이터를 실제 패널과 설정 창에 넣어 검사했습니다. 설치판과 시스템 설정은 변경하지 않습니다.",
        "", "이 점수는 회귀 검사와 수동 확인의 진행도를 나타냅니다. 같은 폴더의 `panel-*.png`와 `settings-*.png`에서 상태별 화면을 함께 보세요.",
        "", "크기와 배점은 Lidward 기준입니다. 자동 대비는 색 값으로 계산하며, 유리 위 글자의 대비는 실제 화면에서 따로 확인합니다.",
        "", SOURCES, "",
    ])
    return heading, "\n".join(lines)


def main():
    version = revision()
    template = {"revision": version, "checks": {
        key: {"criterion": criterion, "passed": None, "evidence": ""} for key, (_, criterion) in MANUAL.items()}}
    (OUT / "design-review-template.json").write_text(json.dumps(template, ensure_ascii=False, indent=2) + "\n")
    results = {}
    errors = []
    try:
        results = collect(["sh", "tests/run.sh", "--panel"])
    except (OSError, ValueError) as exc:
        errors.append(str(exc))
    missing = AUTO.keys() - results.keys()
    if missing:
        errors.append("자동 측정 누락 " + ", ".join(sorted(missing)))
    if version != revision():
        errors.append("검사 중 소스가 변경되었습니다. 다시 빌드하세요.")
    elif path := os.getenv("LIDWARD_DESIGN_REVIEW"):
        try:
            results.update(review(path, version))
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as exc:
            errors.append(str(exc))
    heading, markdown = report(results, errors, version)
    output = OUT / "design-score.md"
    output.write_text(markdown)
    print(heading, output, sep="\n")
    if errors or any(not ok for ok, _ in results.values()):
        print(markdown, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

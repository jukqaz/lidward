"""Score the native AppKit menu with isolated service snapshots on every dev build."""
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
    "dark": ("외관", "메뉴 세 곳은 다크 모드, 메뉴 막대 아이콘 세 개는 20×16pt 템플릿"),
    "contrast": ("대비", "다크 기준 배경에서 상태와 보조 글자 4.5∶1, 상태 점 3∶1 이상"),
    "size": ("크기", "기본·배터리·설치·오류·긴 값의 메뉴 폭 240~300pt, 높이 330pt 이내"),
    "header": ("정렬", "제목과 두 줄의 보조 문구의 왼쪽 정렬, 실제 글꼴로 잘림·겹침 없음"),
    "structure": ("탐색", "상태 다음 명령 7개와 구분선 3개, 하위 메뉴 2개, 두 단계 이내"),
    "native": ("조작", "상태를 제외한 모든 명령은 기본 메뉴 행. 클릭할 수 없는 상태 영역과 분리"),
    "delays": ("선택", "밝기 시간 5개와 이전 30분 값의 표시·체크 일치, 선택 명령 일치"),
    "toggle": ("선택", "로그인과 자동 업데이트 네 조합에서 실제 체크와 명령이 독립적"),
    "updates": ("업데이트", "확인·진행·새 버전·다시 설치·미지원의 문구와 활성 상태 일치"),
    "history": ("기록", "최근 기록을 펼칠 때 조회. 불러오는 중·없음·실패·부분·갱신 실패 구별"),
    "bounds": ("기록", "많은 기록도 최신 5개, 메뉴 폭 300pt 이내, 원문 노출 없음"),
    "states": ("상태", "전원·덮개·실측 밝기·보호·오류의 상태 문구와 아이콘 일치"),
    "service": ("설치", "서비스 미설치·중단·구버전·버전 미확인 구분, 복구 불가 시 실행 차단"),
    "safety": ("중복 방지", "작업 중 재실행과 종료 차단, 지원하지 않는 밝기 설정 비활성"),
    "restart": ("재시동", "보안 입력창 하나, 실행은 위에 두고 취소를 기본으로 설정. 관리자와 FileVault 입력 분리"),
    "commands": ("연결", "종료와 로그 명령 도달, 상태 갱신 뒤 항목 중복 없음"),
}
MANUAL = {
    "visibility": ("화면 전체 대비", "기본·호버·하위 메뉴에서 일반 글자 4.5∶1, 의미 있는 그래픽 3∶1 이상. 색 없이 상태 구별"),
    "usability": ("사용성", "처음 쓰는 사람이 밝기 시간 변경·자동 업데이트 확인·로그 폴더 찾기를 도움 없이 완료. 잘림·겹침 0건"),
}
AUTO_POINTS = 5
MANUAL_POINTS = 10
SOURCES = (
    "[Apple 접근성](https://developer.apple.com/design/human-interface-guidelines/accessibility) · "
    "[Apple 대비](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/sufficient-contrast-evaluation-criteria/) · "
    "[메뉴](https://developer.apple.com/design/human-interface-guidelines/menus) · "
    "[로딩](https://developer.apple.com/design/human-interface-guidelines/loading) · "
    "[WCAG 글자 대비](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html) · "
    "[그래픽 대비](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html)"
)


def revision():
    """Invalidate manual observations if UI sources, scoring rules or host OS change."""
    digest = hashlib.sha256(platform.mac_ver()[0].encode())
    paths = list((APP / "Lidward").rglob("*.swift"))
    paths += [APP / name for name in ("tests/menus.swift", "tests/run.sh",
                                      "tests/design.py", "build.sh", "../Cargo.toml", "Lidward/Resources/AppIcon.icns")]
    for path in sorted(paths):
        digest.update(str(path.relative_to(APP)).encode() + b"\0")
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def collect(command):
    result = subprocess.run(command, cwd=APP, text=True, stdout=subprocess.PIPE)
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
        "모의 데이터를 실제 AppKit 메뉴에 넣어 검사했습니다. 설치판과 시스템 설정은 변경하지 않습니다.",
        "", "이 점수는 회귀 검사와 수동 확인의 진행도를 나타냅니다. 기본·배터리·오류 상태에서 선택 표시와 긴 문구를 별도로 검토하세요.",
        "", "메뉴 크기와 배점은 Lidward 기준입니다. 자동 대비는 기준 배경에 대한 측정이며 실제 반투명 메뉴의 대비는 별도로 확인합니다.",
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
        results = collect(["sh", "tests/run.sh", "--menus"])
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

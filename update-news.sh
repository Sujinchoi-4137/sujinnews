#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════
# 캠핑 시장·브랜드 뉴스 매일 업데이트 배치 스크립트
#
# 사용법 1 (대화형):  ./update-news.sh
#   → 기사 정보를 차례로 입력하면 pull → 기사 삽입 → commit → push
#
# 사용법 2 (초기 수집용):  ./update-news.sh draft.json
#   → draft.json에 담은 기사(1건 또는 여러 건)를 한 번에 삽입
#
# draft.json 형식:
# [
#   { "date":"2026-12-24", "cat":"domestic", "brand":"콜오얏",
#     "title":"기사 제목", "url":"https://...", "source":"언론사",
#     "summary":"요약 2~3문장" },
#   { ... }
# ]
#
# Windows에서는 Git Bash에서 동일하게 실행합니다.
# ═══════════════════════════════════════════════════════════════
set -euo pipefail
cd "$(dirname "$0")"

PAGE="index.html"
MARKER="const ARTICLES = ["

# ── 1. 최신 상태로 ──────────────────────────────
echo "▶ 1/4 git pull"
if git remote get-url origin >/dev/null 2>&1; then
  if ! git pull --rebase; then
    echo "  ⚠ pull 실패 — 충돌을 해결한 뒤 다시 실행하세요" >&2
    exit 1
  fi
else
  echo "  ⚠ 원격 저장소(origin) 미설정 — pull 건너뜀"
fi

# ── 2. 기사 데이터 준비 ─────────────────────────
ask() { # ask "질문" "기본값" → 답변
  local prompt="$1" def="${2:-}" ans
  read -r -p "$prompt${def:+ [$def]}: " ans
  echo "${ans:-$def}"
}

make_json() { # 필드 → 기사 JSON 객체 문자열
  python3 - "$@" <<'PY'
import json, sys
date, cat, brand, title, url, source, summary = sys.argv[1:8]
obj = {"date":date,"cat":cat,"brand":brand,"title":title,
       "url":url,"source":source,"summary":summary}
print(json.dumps(obj, ensure_ascii=False, indent=2))
PY
}

declare -a NEW_ITEMS=()

if [[ $# -ge 1 ]]; then
  # ── 초기 수집 모드: draft.json 읽기 ──
  DRAFT="$1"
  [[ -f "$DRAFT" ]] || { echo "draft 파일 없음: $DRAFT" >&2; exit 1; }
  while IFS= read -r line; do NEW_ITEMS+=("$line"); done < <(
    python3 - "$DRAFT" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
if isinstance(data, dict): data = [data]
for obj in data:
    print(json.dumps(obj, ensure_ascii=False))
PY
  )
  echo "▶ draft에서 기사 ${#NEW_ITEMS[@]}건 읽었습니다"
else
  # ── 대화형 모드 ──
  while true; do
    echo "── 새 기사 입력 (Enter로 기본값) ──"
    d=$(ask "날짜 (YYYY-MM-DD)" "$(date +%F)")
    c=$(ask "분류 (domestic/global/market/policy)" "domestic")
    b=$(ask "브랜드" "")
    t=$(ask "제목" "")
    u=$(ask "원문 URL" "")
    s=$(ask "언론사" "")
    m=$(ask "요약 (2~3문장)" "")
    [[ -z "$t" || -z "$u" ]] && { echo "⚠ 제목과 URL은 필수입니다 — 다시 입력하세요"; continue; }
    NEW_ITEMS+=("$(make_json "$d" "$c" "$b" "$t" "$u" "$s" "$m")")
    more=$(ask "기사 더 추가? (y/n)" "n")
    [[ "$more" == "y" || "$more" == "Y" ]] || break
  done
fi

[[ ${#NEW_ITEMS[@]} -eq 0 ]] && { echo "추가할 기사가 없습니다"; exit 0; }

# ── 3. index.html의 ARTICLES 배열 맨 앞에 삽입 ──
echo "▶ 2/4 기사 삽입"
python3 - "$PAGE" "${NEW_ITEMS[@]}" <<'PY'
import sys
path, items = sys.argv[1], sys.argv[2:]
src = open(path, encoding="utf-8").read()
marker = "const ARTICLES = ["
idx = src.find(marker)
if idx < 0:
    sys.exit("ARTICLES 배열을 찾지 못했습니다")
at = idx + len(marker)
block = "\n" + ",\n".join("  " + it for it in items) + ","
open(path, "w", encoding="utf-8").write(src[:at] + block + src[at:])
print(f"  기사 {len(items)}건 삽입 완료")
PY

# 삽입 후 자바스크립트 문법 검증 (node가 있으면)
if command -v node >/dev/null 2>&1; then
  python3 - "$PAGE" <<'PY'
import re, sys
src = open(sys.argv[1], encoding="utf-8").read()
js = "\n".join(re.findall(r"<script>(.*?)</script>", src, re.S))
open("/tmp/news_check.js", "w", encoding="utf-8").write(js)
PY
  if ! node --check /tmp/news_check.js 2>/dev/null; then
    echo "⚠ 문법 검증 실패 — index.html을 확인하세요 (commit 중단)" >&2
    git checkout -- "$PAGE"
    exit 1
  fi
  echo "  JS 문법 검증 통과"
fi

# ── 4. 커밋 & 푸시 ──────────────────────────────
echo "▶ 3/4 commit"
git add "$PAGE"
FIRST_TITLE=$(echo "${NEW_ITEMS[0]}" | python3 -c "import json,sys; print(json.load(sys.stdin)['title'][:40])")
git commit -m "뉴스 추가 $(date +%m/%d): ${FIRST_TITLE}" || { echo "변경사항 없음"; exit 0; }

echo "▶ 4/4 push"
if git push; then
  echo "✅ 완료 — 페이지에 반영됩니다 (1~2분 내 전파)"
else
  echo "⚠ push 실패 — 네트워크/인증 확인 후 'git push'만 다시 실행하세요 (기사 삽입·커밋은 저장되어 있음)"
  exit 1
fi

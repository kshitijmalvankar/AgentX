#!/bin/bash
# Measures AgentX's on-device search and choices on invented questions, with
# Apple's own models. It takes a few minutes, so it isn't part of the tests.
#
#   scripts/eval.sh library   How well the Library finds and answers.
#   scripts/eval.sh chats     How well Chats picks Claude or ChatGPT, and tells hard questions from quick ones.
set -euo pipefail
cd "$(dirname "$0")/../AgentXKit"
what="${1:-library}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

case "$what" in
library)
  # The passages with answers are hidden among public documentation: what this
  # project's dependencies ship with, and macOS's manual pages.
  work=.build/eval
  mkdir -p "$work/man"
  for page in awk curl find git grep launchctl log networksetup pmset rsync sed ssh tar tmutil top zsh; do
    [ -s "$work/man/$page.txt" ] || man "$page" 2>/dev/null | col -b > "$work/man/$page.txt" || true
  done
  {
    find "$PWD/.build/checkouts" -name '*.md' -size +1k | sort
    find "$PWD/../agent-core/node_modules" -name '*.md' -size +1k | sort | head -100
    find "$PWD/$work/man" -name '*.txt' -size +1k | sort
  } > "$work/hay.txt"
  export AGENTX_EVAL_HAY="$PWD/$work/hay.txt"
  ;;
chats) ;;
*)
  echo "usage: scripts/eval.sh library|chats" >&2
  exit 2
  ;;
esac

log="$(mktemp -t agentx-eval)"
trap 'rm -f "$log"' EXIT
status=0
AGENTX_EVAL="$what" swift test --filter 'Eval' > "$log" 2>&1 || status=$?
grep -E '^===|error:|Expectation failed|Test run with' "$log" | sed 's/^=== //'
exit "$status"

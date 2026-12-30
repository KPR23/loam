#!/usr/bin/env bash
# Reads and appends the local friction log, which is never committed.
#   friction.sh show
#   friction.sh add "title" "who" < body
set -euo pipefail
cd "$(dirname "$0")"

# The main checkout, also when this runs from a linked worktree.
log="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/friction.md"
# Project cloud sessions cannot reach the Mac. They leave one file per entry in the
# shared project folder, with a copy of the log beside it for reading.
shared=${FRICTION_SHARED:-/mnt/project-files}

case "${1:-}" in
  show)
    if [[ -f $log ]]; then
      cat "$log"
    elif [[ -f $shared/friction/friction.md ]]; then
      cat "$shared/friction/friction.md"
    fi
    for entry in "$shared"/friction/inbox/*.md; do
      if [[ -f $entry ]]; then cat "$entry"; fi
    done
    ;;
  add)
    title=${2:?title missing}
    who=${3:?say who you are}
    body=$(cat)
    [[ -n $body ]] || { echo "friction: pass the entry on stdin" >&2; exit 2; }
    printf -v entry '\n## %s · %s\n\n- Kto: %s\n%s' "$(date -u +%F)" "$title" "$who" "$body"

    if [[ -d $shared ]]; then
      mkdir -p "$shared/friction/inbox"
      file="$shared/friction/inbox/$(date -u +%Y%m%dT%H%M%SZ)-$$-$RANDOM.md"
    # Any other cloud checkout is thrown away, so only write where the log will survive:
    # on the owner's Mac, or beside an existing log mounted from it.
    elif [[ -f $log || $(uname) == Darwin ]]; then
      file=$log
    else
      echo "friction: the entry would be lost here, put it in your final report" >&2
      exit 1
    fi
    printf '%s\n' "$entry" >> "$file"
    echo "friction: added \"$title\" to $file"
    ;;
  *)
    echo 'usage: friction.sh show | friction.sh add "title" "who" < body' >&2
    exit 2
    ;;
esac

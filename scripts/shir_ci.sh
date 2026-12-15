#!/usr/bin/env bash
# Start and follow the iOS build on GitHub Actions from any machine with the gh CLI (e.g. a Raspberry Pi).
# The iOS app itself can only be compiled on macOS, so the build runs on GitHub's macOS runner.
#   scripts/shir_ci.sh build    push current branch, start "Build Shir (iOS)", follow it
#   scripts/shir_ci.sh watch    follow the latest run
#   scripts/shir_ci.sh status   list the last few runs with step timings of the latest
#   scripts/shir_ci.sh report   download the latest Gradle profile/memory report to ./ci-report
set -euo pipefail
WF="Build Shir (iOS)"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
latest() { gh run list --workflow "$WF" -L 1 --json databaseId -q '.[0].databaseId'; }
case "${1:-status}" in
  build)
    git push
    gh workflow run "$WF" --ref "$(git branch --show-current)"
    sleep 8
    gh run watch "$(latest)" --interval 60 --exit-status && echo "Done: https://shirmusic.web.app" ;;
  watch)  gh run watch "$(latest)" --interval 60 --exit-status ;;
  status)
    gh run list --workflow "$WF" -L 5
    gh run view "$(latest)" --json jobs -q '.jobs[].steps[] | select(.startedAt != null and .completedAt != null and .startedAt != "0001-01-01T00:00:00Z") | "\(.name): \(((.completedAt|fromdate)-(.startedAt|fromdate))/60|floor) min \(.conclusion)"' 2>/dev/null || true ;;
  report)
    rm -rf ci-report && gh run download "$(latest)" -n gradle-profile -D ci-report && ls -R ci-report | head ;;
  *) echo "usage: $0 build|watch|status|report"; exit 1 ;;
esac

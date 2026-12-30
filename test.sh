#!/bin/zsh
# Tries every tweak in a separate copy of Radian, in both of its layouts. Run by make test.
set -uo pipefail
cd "${0:A:h}"
scripts/test-copy || exit 1
source scripts/test-env
cp build/Inspect.dylib $RADIANPATCH_HOME/.new && mv -f $RADIANPATCH_HOME/.new $RADIANPATCH_HOME/RadianTweaks.dylib
pid=; trap '[[ -n $pid ]] && close_copy $pid; exit 1' INT TERM
reports=()
for compact in NO YES; do
  export RADIANTWEAKS_TEST=$test/report-$compact.json
  reports+=$RADIANTWEAKS_TEST
  rm -f $RADIANTWEAKS_TEST $RADIANPATCH_HOME/safe-mode.plist
  rm -rf $RADIANPATCH_HOME/cli/RadianControl.sock $RADIANPATCH_HOME/cli/Chromium  # left by a copy that was closed
  $RADIANPATCH_APP/Contents/MacOS/Radian --isolated-profile -showsSidebar YES -controlsInSidebar $compact >$test/test.log 2>&1 & pid=$!
  # Allow for the pairwise scenarios and the time to open and close both windows.
  for _ in {1..480}; do [[ -s $RADIANTWEAKS_TEST ]] && break; kill -0 $pid 2>/dev/null || break; sleep 0.25; done
  close_copy $pid
  [[ -s $RADIANTWEAKS_TEST ]] || { echo "✗ Radian closed, or didn't finish in two minutes"; tail -5 $test/test.log; exit 1; }
done
python3 - $reports <<'P'
import json, sys
simple, compact = [json.load(open(path)) for path in sys.argv[1:]]
problems = [f"{problem} (in {name})" for name, report in (("Simple", simple), ("Compact", compact)) for problem in report["problems"]]
if simple["compact"] or not compact["compact"]: problems.append("Radian has another way to choose its layout now, so this didn't test both")
for key in simple["unseen"]:
    if key in compact["unseen"]: print(f"? {key}: Radian showed nothing for it to hide, so this didn't test it")
for problem in problems: print(f"✗ {problem}")
if not problems: print(f"✓ {simple['tweaks']} tweaks in {simple['scenarios']} combinations and both layouts, on Radian {simple['radian']}")
sys.exit(bool(problems))
P

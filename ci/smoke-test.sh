#!/usr/bin/env bash
# Runs inside the Android emulator job: Home and the scratch pad, a note with a checklist, tag and
# reminder, notebooks, Evernote-style search, the trash, templates, and the dark theme.
# Usage: smoke-test.sh <apk> <output dir> [the last release, to update from]
set -euo pipefail

APK="$1"
OUT="$2"
PKG=io.github.akrishna87.jotter
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT"

fail() {
  echo "SMOKE TEST FAILED: $*"
  adb exec-out screencap -p > "$OUT/failure.png" || true
  if adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1 && adb pull /sdcard/ui.xml "$OUT/failure.xml" > /dev/null 2>&1; then
    echo "On screen:"; grep -o 'text="[^"]\+"' "$OUT/failure.xml" | head -60 || true
    echo "Tappable:"; python3 - "$OUT/failure.xml" <<'PY' || true
import sys, xml.etree.ElementTree as ET
for n in ET.parse(sys.argv[1]).iter("node"):
    if n.get("clickable") == "true":
        print(" ", n.get("class"), repr(n.get("text")), repr(n.get("content-desc")), n.get("bounds"))
PY
    adb shell wm size || true
  fi
  adb logcat -d > "$OUT/logcat.txt" || true
  echo "Screens started and restarted:"
  adb logcat -b events -d | grep -E "wm_(create|new_intent|relaunch|destroy|restart)" | grep "$PKG" | tail -20 || true
  echo "Crashes and errors from the app:"
  grep -A 40 "FATAL EXCEPTION" "$OUT/logcat.txt" | head -80 || true
  exit 1
}
dump() {
  local i
  for i in 1 2 3; do
    adb shell uiautomator dump /sdcard/ui.xml > /dev/null 2>&1 && adb pull /sdcard/ui.xml "$OUT/$1.xml" > /dev/null 2>&1 || { sleep 2; continue; }
    # The emulator's own apps sometimes freeze while it warms up; wave the "isn't responding"
    # popup away so it doesn't cover the app. Crashes of Jotter itself are caught from logcat.
    grep -q "isn&apos;t responding\|isn't responding" "$OUT/$1.xml" || return 0
    echo "(dismissing a system 'isn't responding' popup)"
    python3 "$HERE/find_text.py" "$OUT/$1.xml" "Wait" > /dev/null 2>&1 && adb shell input tap $(python3 "$HERE/find_text.py" "$OUT/$1.xml" "Wait")
    sleep 3
  done
}
shot() { adb exec-out screencap -p > "$OUT/$1.png"; }
show() { echo "  on screen: $(tr '\n' ' ' < "$OUT/$1.xml" | grep -o 'text="[^"]\+"' | sed 's/^text=//' | head -40 | tr '\n' ' ')"; }
tap() { # tap <dump name> <text> [first|last]
  local xy
  xy=$(python3 "$HERE/find_text.py" "$OUT/$1.xml" "$2" "${3:-first}") || fail "couldn't find '$2' on screen"
  adb shell input tap $xy
}
try_tap() { # like tap, but carries on if it isn't there
  local xy
  xy=$(python3 "$HERE/find_text.py" "$OUT/$1.xml" "$2" "${3:-first}" 2> /dev/null) || return 1
  adb shell input tap $xy
}
wait_for() { # wait_for <dump name> <grep -E pattern> <seconds> <what>
  local end=$((SECONDS + $3))
  while [ $SECONDS -lt $end ]; do
    dump "$1"
    grep -Eq "$2" "$OUT/$1.xml" && return 0
    sleep 2
  done
  fail "$4 (waited $3 s)"
}
hide_keyboard() { if adb shell dumpsys input_method | grep -q "mInputShown=true"; then adb shell input keyevent KEYCODE_BACK; sleep 1; fi; }

share() { adb shell am start -W -a android.intent.action.SEND -t text/plain --es android.intent.extra.TEXT "'$1'" -n "$PKG/.MainActivity" > /dev/null; }

adb wait-for-device
if [ -f "${3:-}" ]; then
  echo "--- Updating from the last release"
  adb install -r "$3"
  adb shell am start -W -n "$PKG/.MainActivity" > /dev/null
  wait_for old-home 'text="Welcome to Jotter"' 40 "the last release didn't start"
  sleep 5
  share "Kept over the update"
  wait_for old-note 'content-desc="Note options"' 30 "the last release didn't make a note from shared text"
  hide_keyboard
  adb shell input keyevent KEYCODE_BACK
  sleep 3
  adb install -r "$APK" || fail "doesn't install over the last release"
  adb shell am start -W -n "$PKG/.MainActivity" > /dev/null
  wait_for updated 'text="Kept over the update"' 30 "a note from the last release was lost in the update"
  adb shell pm clear "$PKG"
  # Shared to Jotter while it isn't running.
  share "Shared to a closed app"
  wait_for shared-cold 'text="Shared to a closed app"' 40 "text shared while Jotter was closed was lost"
  adb shell pm clear "$PKG"
  echo "PASS: installs over the last release and keeps its notes"
else
  adb install -r "$APK"
fi
adb shell settings put global hide_error_dialogs 1 || true
adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS || true
adb shell pm grant "$PKG" android.permission.RECORD_AUDIO || true
adb logcat -c

close_panel() { hide_keyboard; adb shell input keyevent KEYCODE_BACK; sleep 1; }
scroll_until() { # scroll_until <dump name> <grep -E pattern> <tries> <what>
  local i
  for i in $(seq 1 "$3"); do
    dump "$1"
    grep -Eq "$2" "$OUT/$1.xml" && return 0
    adb shell input swipe 540 1500 540 700 300
    sleep 1
  done
  fail "$4"
}

echo "--- Launching the app (opens on Home)"
adb shell am start -W -n "$PKG/.MainActivity"
wait_for home 'text="Welcome to Jotter"' 30 "the welcome note isn't on Home"
grep -q 'text="Scratch pad"' "$OUT/home.xml" || fail "Home has no scratch pad"
shot 1-home
show home
echo "PASS: Home"

echo "--- The scratch pad becomes a note"
tap home "Scratch pad" last
sleep 1
adb shell input text "Call%sthe%splumber"
hide_keyboard
wait_for scratch 'text="Save as note"' 10 "the scratch pad has no Save as note"
tap scratch "Save as note"
wait_for scratch-note 'content-desc="Note options"' 10 "the scratch pad didn't open as a note"
grep -q 'text="Call the plumber"' "$OUT/scratch-note.xml" || fail "the scratch pad note has the wrong title"
adb shell input keyevent KEYCODE_BACK
sleep 1
echo "PASS: scratch pad"

echo "--- A note with a checklist, a tag and a reminder"
dump home-2
tap home-2 "New note"
wait_for note-new 'content-desc="Note text"' 10 "the note editor didn't open"
sleep 1
adb shell input text "Meeting%snotes"
tap note-new "Note text"
sleep 1
adb shell input text "Agenda"
adb shell input keyevent KEYCODE_ENTER
dump note-agenda
tap note-agenda "Checklist"
sleep 1
adb shell input text "Review%sbudget"
# No pause after Enter: words typed straight after it must still land in a new box.
adb shell input keyevent KEYCODE_ENTER
adb shell input text "Book%sroom"
hide_keyboard
dump note-typed
tap note-typed "Done editing"
sleep 1
dump note-view
shot 2-note
grep -q 'content-desc="Tick Review budget"' "$OUT/note-view.xml" || fail "the checklist didn't render"
grep -q 'content-desc="Tick Book room"' "$OUT/note-view.xml" || fail "the checklist didn't continue on enter"
tap note-view "Tick Review budget"
sleep 1
dump note-ticked
grep -q 'content-desc="Untick Review budget"' "$OUT/note-ticked.xml" || fail "ticking a checklist item didn't work"
tap note-ticked "Add tag"
wait_for tag-dialog 'text="New tag"' 10 "the tag dialog didn't open"
tap tag-dialog "New tag"
sleep 1
adb shell input text "work"
dump tag-typed
tap tag-typed "Add"
sleep 1
dump tag-added
tap tag-added "Done"
wait_for tagged 'text="#work"' 10 "the tag isn't on the note"
tap tagged "Add reminder"
wait_for reminder 'text="Tomorrow"' 10 "the reminder choices didn't open"
tap reminder "Tomorrow"
wait_for reminded 'content-desc="Reminder"' 10 "the reminder isn't on the note"
shot 3-note-tagged
adb shell input keyevent KEYCODE_BACK
wait_for home-3 'text="Meeting notes"' 10 "the new note isn't on Home"
scroll_until home-tasks 'content-desc="Tick Book room"' 4 "Home doesn't list the open checklist item"
shot 4-home-tasks
echo "PASS: checklist, tag, reminder and Home"

echo "--- Notes and notebooks"
tap home-tasks "Notes" last
wait_for notes 'text="Meeting notes"' 10 "the Notes tab doesn't list the note"
grep -q 'text="1/2"' "$OUT/notes.xml" || fail "the note's checklist progress isn't shown"
tap notes "New notebook"
sleep 2
adb shell input text "Work"
adb shell input keyevent KEYCODE_ENTER
wait_for notebook 'text="No notes here"' 10 "the new notebook didn't open empty"
tap notebook "New note" last
wait_for nb-note 'content-desc="Note text"' 10 "the note editor didn't open in the notebook"
sleep 1
adb shell input text "Quarterly%splan"
hide_keyboard
adb shell input keyevent KEYCODE_BACK
wait_for notebook-note 'text="Quarterly plan"' 10 "the note isn't in its notebook"
grep -q 'text="Meeting notes"' "$OUT/notebook-note.xml" && fail "a note from another notebook shows in Work"
shot 5-notebook
tap notebook-note "All notes"
wait_for all-notes 'text="Meeting notes"' 10 "All notes doesn't show every note"
echo "PASS: notebooks"

echo "--- The Notebooks tab"
tap all-notes "Notebooks" last
wait_for notebooks-tab 'content-desc="Notebook Work, 1 note"' 10 "the Notebooks tab doesn't show Work with its note"
shot 5b-notebooks
tap notebooks-tab "Notebook Work, 1 note"
wait_for work-book 'text="Quarterly plan"' 10 "opening a notebook card doesn't list its notes"
adb shell input keyevent KEYCODE_BACK
sleep 1
dump back-to-books
tap back-to-books "Notes" last
wait_for all-notes 'text="Meeting notes"' 10 "the Notes tab didn't come back"
echo "PASS: Notebooks tab"

echo "--- Search, Evernote style, and a saved search"
tap all-notes "Search"
sleep 2
adb shell input text "tag:work%sbud*"
sleep 1
hide_keyboard
wait_for search 'text="Meeting notes"' 10 "search didn't find the note by tag and word"
grep -q 'text="Quarterly plan"' "$OUT/search.xml" && fail "search found a note it shouldn't"
shot 6-search
tap search "Save search"
wait_for save-search 'text="Save search"' 10 "the save search dialog didn't open"
tap save-search "Save" last
sleep 1
adb shell input keyevent KEYCODE_BACK
sleep 1
echo "PASS: search"

echo "--- Trash"
dump before-trash
tap before-trash "Quarterly plan"
wait_for trash-open 'content-desc="Note options"' 10 "the note didn't open"
tap trash-open "Note options"
sleep 1
dump trash-menu
tap trash-menu "Move to trash"
wait_for trash-confirm 'text="Move to trash?"' 10 "no confirmation before moving to trash"
tap trash-confirm "Move to trash" last
wait_for trashed 'text="Note moved to trash"' 10 "no message after moving to trash"
grep -q 'text="Quarterly plan"' "$OUT/trashed.xml" && fail "the trashed note is still listed"
tap trashed "Browse" last
wait_for browse 'text="Saved searches"' 10 "Browse doesn't list the saved search"
shot 7-browse
scroll_until browse-trash 'text="Trash"' 4 "Browse has no Trash"
tap browse-trash "Trash"
wait_for trash 'text="Quarterly plan"' 10 "the note isn't in the trash"
shot 8-trash
tap trash "Restore Quarterly plan"
sleep 1
adb shell input keyevent KEYCODE_BACK
echo "PASS: trash"

echo "--- A note from a template"
scroll_until browse-tpl 'text="Templates"' 4 "Browse has no Templates"
tap browse-tpl "Templates"
wait_for templates 'text="Meeting notes"' 10 "the templates aren't listed"
tap templates "Weekly planner"
wait_for from-template 'text="Top priorities"' 10 "the template's text isn't in the new note"
shot 9-template
adb shell input keyevent KEYCODE_BACK
sleep 1
echo "PASS: templates"

echo "--- A template picked inside a note, and today's date"
dump tpl-start
tap tpl-start "New note" last
wait_for tpl-note 'content-desc="Use a template"' 10 "a new note doesn't offer templates"
hide_keyboard
dump tpl-note
tap tpl-note "Use a template"
wait_for tpl-pick 'text="To-do list"' 10 "the template list didn't open inside the note"
grep -q 'stays as it is' "$OUT/tpl-pick.xml" || fail "the template list doesn't say the template stays as it is"
tap tpl-pick "To-do list"
wait_for tpl-used 'Must do today' 10 "the template's text wasn't added to the note"
grep -q 'text="To do"' "$OUT/tpl-used.xml" || fail "the template didn't give the note its title"
tap tpl-used "Insert date"
today="$(date +'%A %-d %B %Y')"
wait_for tpl-dates "text=\"$today\"" 10 "the date menu doesn't offer today ($today)"
tap tpl-dates "$today"
hide_keyboard
wait_for tpl-dated "$today" 10 "today's date wasn't put in the note"
grep -q " $today" "$OUT/tpl-dated.xml" || fail "the date was run into the text before it"
shot 9b-template-in-note
hide_keyboard
tap tpl-dated "Back"
sleep 1
echo "PASS: template inside a note and insert date"

echo "--- A checklist saves itself, without tapping Done"
dump cl-start
tap cl-start "Home" last
wait_for cl-home 'text="Checklist"' 10 "Home has no Checklist button"
tap cl-home "Checklist"
wait_for cl-note 'content-desc="Note text"' 10 "the checklist note didn't open"
sleep 1
adb shell input text "Buy%smilk"
adb shell input keyevent KEYCODE_ENTER
sleep 1
adb shell input text "Call%sthe%sbank"
sleep 2
hide_keyboard
# The system Back gesture, not Done: the note has to save itself.
dump cl-typed
grep -q 'Saved automatically' "$OUT/cl-typed.xml" || fail "the checklist doesn't say it saves itself"
adb shell input keyevent KEYCODE_BACK
sleep 2
scroll_until cl-saved 'content-desc="Tick Call the bank"' 4 "the checklist wasn't saved when leaving without Done"
adb shell am force-stop "$PKG"
adb shell am start -W -n "$PKG/.MainActivity" > /dev/null
sleep 2
scroll_until cl-reopened 'content-desc="Tick Buy milk"' 4 "the checklist was lost after the app was closed"
echo "PASS: checklist saves itself"

echo "--- Tapping the empty space under a note carries on writing"
tap cl-reopened "Buy milk"
wait_for wm-note 'content-desc="Write more"' 10 "the checklist note has no space to tap to write more"
tap wm-note "Write more"
sleep 2
adb shell input text "Pay%sthe%sbills"
sleep 1
hide_keyboard
wait_for wm-typed 'Pay the bills' 10 "tapping under the note didn't let me type"
grep -qF 'Call the bank&#10;Pay the bills' "$OUT/wm-typed.xml" || fail "the new text wasn't put on a new line at the end"
tap wm-typed "Back"
sleep 1
echo "PASS: tap below to write more"

echo "--- The sketch pad's colours fit on screen"
# Phones with the three navigation buttons hid the tools under them; test with those buttons.
adb shell cmd overlay enable-exclusive --category com.android.internal.systemui.navbar.threebutton || adb shell cmd overlay enable com.android.internal.systemui.navbar.threebutton || true
sleep 5
adb shell cmd overlay list | grep -i navbar || true
# From inside a note: Attach, then Sketch.
dump sk-home
tap sk-home "New note" last
wait_for sk-note 'content-desc="Attach"' 10 "the new note has no Attach button"
hide_keyboard
dump sk-note
tap sk-note "Attach"
wait_for sk-menu 'text="Sketch"' 10 "the attach menu has no Sketch"
show sk-menu
tap sk-menu "Sketch"
wait_for sketch 'content-desc="Sketch pad"' 10 "the sketch pad didn't open"
shot 9c-sketch
size=$(adb shell wm size | grep -o '[0-9]*x[0-9]*' | tail -1)
# Where the system's navigation bar starts, as the window manager has it.
navbar=$(adb shell dumpsys window | grep -o 'type=navigationBars frame=\[[0-9]*,[0-9]*\]\[[0-9]*,[0-9]*\]' | head -1 || true)
echo "  navigation bar: $navbar"
python3 - "$OUT/sketch.xml" "${size%x*}" "${size#*x}" "$navbar" <<'PY' || fail "a sketch tool is off the screen"
import re, sys, xml.etree.ElementTree as ET
width, height = int(sys.argv[2]), int(sys.argv[3])
nums = list(map(int, re.findall(r"\d+", sys.argv[4])))
# Nothing may sit under the navigation bar (its top edge; the screen's bottom if it wasn't found).
bottom = nums[1] if len(nums) == 4 and nums[1] > height // 2 else height
want = ["Pen colour black", "Pen colour brown", "Pen size thin", "Pen size marker", "Eraser"]
found = {n.get("content-desc"): n.get("bounds") for n in ET.parse(sys.argv[1]).iter("node") if n.get("content-desc") in want}
for w in want:
    if w not in found:
        sys.exit(f"{w} isn't on screen")
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", found[w]))
    if x1 < 0 or x2 > width or x2 - x1 < 20 or y2 > bottom:
        sys.exit(f"{w} is cut off: {found[w]} on a {width}x{height} screen whose navigation buttons start at y={bottom}")
print("sketch tools all on screen")
PY
echo "--- Pen sizes draw lines of different thickness"
read -r px1 py1 px2 py2 < <(python3 - "$OUT/sketch.xml" <<'PY'
import re, sys, xml.etree.ElementTree as ET
for n in ET.parse(sys.argv[1]).iter("node"):
    if n.get("content-desc") == "Sketch pad":
        print(*map(int, re.findall(r"\d+", n.get("bounds")))); break
PY
)
thin_y=$((py1 + (py2 - py1) * 3 / 10)); thick_y=$((py1 + (py2 - py1) * 6 / 10))
left=$((px1 + (px2 - px1) / 5)); right=$((px2 - (px2 - px1) / 5)); mid=$(((px1 + px2) / 2))
tap sketch "Pen size thin"
sleep 1
adb shell input swipe $left $thin_y $right $thin_y 600
sleep 1
tap sketch "Pen size marker"
sleep 1
adb shell input swipe $left $thick_y $right $thick_y 600
sleep 1
shot 9d-pen-sizes
adb exec-out screencap > "$OUT/pen-sizes.raw"
python3 - "$OUT/pen-sizes.raw" "$mid" "$thin_y" "$thick_y" <<'PY' || fail "the pen sizes don't draw different thicknesses"
import struct, sys
data = open(sys.argv[1], "rb").read()
w, h = struct.unpack("<II", data[:8])
head = len(data) - w * h * 4
x, ys = int(sys.argv[2]), [int(sys.argv[3]), int(sys.argv[4])]
def thickness(y0):
    # Dark pixels in the column through the line, near where it was drawn.
    n = 0
    for y in range(max(0, y0 - 90), min(h, y0 + 90)):
        r, g, b = data[head + (y * w + x) * 4: head + (y * w + x) * 4 + 3]
        n += r < 110 and g < 110 and b < 110
    return n
thin, thick = thickness(ys[0]), thickness(ys[1])
print(f"  thin line {thin} px, marker line {thick} px")
sys.exit(0 if thin >= 2 and thick >= 4 * thin else 1)
PY
dump sketch-2
tap sketch-2 "Discard sketch"
wait_for sk-closed 'content-desc="Note options"' 10 "discarding the sketch didn't return to the note"
adb shell input keyevent KEYCODE_BACK
sleep 1
# Back to gesture navigation; switching can send the emulator to its home screen, so open Jotter again.
adb shell cmd overlay enable-exclusive --category com.android.internal.systemui.navbar.gestural || true
sleep 3
adb shell am start -W -n "$PKG/.MainActivity" > /dev/null
wait_for sk-done 'text="Browse"' 15 "Jotter didn't come back after the navigation change"
tap sk-done "Browse" last
sleep 1
echo "PASS: sketch tools fit"

echo "--- Selected lines become a checklist, then a numbered list"
dump sel-start
tap sel-start "New note" last
wait_for sel-note 'content-desc="Note text"' 10 "the new note didn't open"
sleep 1
adb shell input text "Groceries"
tap sel-note "Note text"
sleep 1
adb shell input text "Milk"
adb shell input keyevent KEYCODE_ENTER
sleep 1
adb shell input text "Eggs"
adb shell input keyevent KEYCODE_ENTER
sleep 1
adb shell input text "Bread"
sleep 1
# Select from "Milk" down to "Bread" the way a finger does: hold on the first word, then drag down
# without letting go. (The page used to scroll instead of the selection growing.)
hide_keyboard
dump sel-typed
read -r ex1 ey1 ex2 ey2 < <(python3 - "$OUT/sel-typed.xml" <<'PY'
import re, sys, xml.etree.ElementTree as ET
for n in ET.parse(sys.argv[1]).iter("node"):
    if n.get("content-desc") == "Note text":
        print(*map(int, re.findall(r"\d+", n.get("bounds")))); break
PY
)
lh=70 # one line of note text on the 420 dpi emulator
adb shell input motionevent DOWN $((ex1 + 30)) $((ey1 + lh / 2))
sleep 1.5
adb shell input motionevent MOVE $((ex1 + 60)) $((ey1 + lh + lh / 2))
sleep 0.3
adb shell input motionevent MOVE $((ex1 + 140)) $((ey1 + 2 * lh + lh / 2))
sleep 0.3
adb shell input motionevent UP $((ex1 + 140)) $((ey1 + 2 * lh + lh / 2))
sleep 1
dump sel-all
tap sel-all "Checklist"
wait_for sel-checks 'Milk' 10 "the note's text went missing"
grep -qF '[ ] Milk&#10;[ ] Eggs&#10;[ ] Bread' "$OUT/sel-checks.xml" || fail "the selected lines didn't all become checklist items: $(grep -o 'text="[^"]*Milk[^"]*"' "$OUT/sel-checks.xml" | head -1)"
tap sel-checks "Numbered list"
wait_for sel-numbers 'Milk' 10 "the note's text went missing"
grep -qF '1. Milk&#10;2. Eggs&#10;3. Bread' "$OUT/sel-numbers.xml" || fail "the selected lines didn't become a numbered list: $(grep -o 'text="[^"]*Milk[^"]*"' "$OUT/sel-numbers.xml" | head -1)"
shot 9e-selected-lines
hide_keyboard
tap sel-numbers "Done editing"
sleep 1
echo "PASS: selected lines to a list"

echo "--- Press and hold to select and copy text while reading"
dump sel-read
xy=$(python3 "$HERE/find_text.py" "$OUT/sel-read.xml" "Groceries" 2>/dev/null || true)
[ -n "$xy" ] || fail "the note's title isn't on screen"
# While reading: hold on "Milk" and drag down to "Bread" without letting go; "Bread" should turn
# highlighted (selected). The Copy bar is a pop-up the screen dump can't see.
xy=$(python3 "$HERE/find_text.py" "$OUT/sel-read.xml" "Milk") || fail "the list isn't shown for reading"
to=$(python3 "$HERE/find_text.py" "$OUT/sel-read.xml" "Bread") || fail "the list isn't shown for reading"
bounds=$(python3 - "$OUT/sel-read.xml" <<'PY'
import sys, xml.etree.ElementTree as ET
for n in ET.parse(sys.argv[1]).iter("node"):
    if n.get("text") == "Bread":
        print(n.get("bounds")); break
PY
)
adb exec-out screencap > "$OUT/sel-before.raw"
adb shell input motionevent DOWN $xy
sleep 1.5
adb shell input motionevent MOVE $(echo $to | awk '{print $1, $2 - 30}')
sleep 0.3
adb shell input motionevent MOVE $to
sleep 0.3
adb shell input motionevent UP $to
sleep 2
adb exec-out screencap > "$OUT/sel-after.raw"
shot 9f-selected-while-reading
python3 - "$OUT/sel-before.raw" "$OUT/sel-after.raw" "$bounds" <<'PY' || fail "holding and dragging over the text didn't select it"
import re, struct, sys
a, b = open(sys.argv[1], "rb").read(), open(sys.argv[2], "rb").read()
w, h = struct.unpack("<II", a[:8])
head = len(a) - w * h * 4
x1, y1, x2, y2 = map(int, re.findall(r"\d+", sys.argv[3]))
changed = total = 0
for y in range(y1, y2):
    for x in range(x1, x2):
        i = head + (y * w + x) * 4
        total += 1
        changed += a[i:i + 3] != b[i:i + 3]
print(f"  {changed} of {total} pixels of the last word dragged to changed")
sys.exit(0 if changed > total // 4 else 1)
PY
# Back clears the selection first (when it does), then leaves the note.
adb shell input keyevent KEYCODE_BACK
sleep 1
dump sel-left
if grep -q 'content-desc="Note options"' "$OUT/sel-left.xml"; then adb shell input keyevent KEYCODE_BACK; sleep 1; fi
dump sel-tabs
tap sel-tabs "Browse" last
sleep 1
echo "PASS: select and copy while reading"

echo "--- Dark theme"
dump before-settings
tap before-settings "Settings"
wait_for settings 'Theme: Dark' 10 "Settings has no theme choice"
tap settings "Theme: Dark"
sleep 1
adb shell input keyevent KEYCODE_BACK
sleep 1
dump browse-dark
tap browse-dark "Home" last
sleep 2
shot 10-home-dark
echo "PASS: dark theme"

echo "--- The passcode lock covers everything, an open dialog too"
dump lock-start
tap lock-start "Browse" last
sleep 1
dump lock-browse
tap lock-browse "Settings"
sleep 1
scroll_until lock-settings 'text="Lock with a passcode"' 6 "Settings has no passcode lock"
tap lock-settings "Lock with a passcode"
wait_for lock-new 'content-desc="New passcode"' 10 "the passcode dialog didn't open"
tap lock-new "New passcode"
sleep 1
adb shell input text "2580"
dump lock-again
tap lock-again "Passcode again"
sleep 1
adb shell input text "2580"
sleep 1
dump lock-typed
tap lock-typed "Set passcode" last
wait_for lock-on 'text="Passcode lock is on"' 10 "the passcode wasn't set"
tap lock-on "Passcode lock is on"
wait_for lock-off-dialog 'text="Turn off the passcode[?]"' 10 "no confirmation before turning the passcode off"
adb shell input keyevent KEYCODE_HOME
# It locks a minute after being left.
sleep 65
adb shell am start -W -n "$PKG/.MainActivity" > /dev/null
wait_for locked 'text="Jotter is locked"' 10 "Jotter didn't lock over the open dialog"
shot 10b-locked
for d in 1 1 1 1; do tap locked "$d"; sleep 0.3; done
tap locked "Unlock"
wait_for locked-wrong 'Try again' 10 "a wrong passcode wasn't refused"
for d in 2 5 8 0; do tap locked-wrong "$d"; sleep 0.3; done
wait_for unlocked 'text="Turn off the passcode[?]"' 10 "the right passcode didn't unlock Jotter"
tap unlocked "Turn off" last
wait_for lock-gone 'text="Lock with a passcode"' 10 "the passcode didn't turn off"
adb shell input keyevent KEYCODE_BACK
sleep 1
dump lock-end
tap lock-end "Home" last
sleep 1
echo "PASS: passcode lock"

echo "--- A recording, transcribed on the phone and summarised"
dump home-dark
tap home-dark "New note" last
wait_for rec-note 'content-desc="Note text"' 10 "the new note didn't open"
hide_keyboard
dump rec-note
tap rec-note "Record audio"
wait_for recording 'content-desc="Stop recording"' 15 "recording didn't start"
sleep 4
adb shell dumpsys activity services "$PKG" | grep -A 25 RecordingService | grep -q "isForeground=true" || fail "recording doesn't run as a foreground service, so it would go silent with the screen off"
dump recording
tap recording "Stop recording"
sleep 2
dump rec-stopped
try_tap rec-stopped "Done editing" || true
wait_for rec-view 'content-desc="Transcribe recording"' 15 "the recording has no Transcribe button"
shot 11-recording
tap rec-view "Transcribe recording"
wait_for rec-download 'text="Download"' 10 "no prompt to download the speech model"
tap rec-download "Download" last
# The model is downloaded (about 60 MB) and run on the emulator's CPU.
wait_for rec-summary 'text="Summary"|Couldn|isn.t available|stopped part-way' 900 "the recording wasn't transcribed"
grep -q 'text="Summary"' "$OUT/rec-summary.xml" || fail "transcription failed: $(grep -o 'text="[^"]*Couldn[^"]*"\|text="[^"]*available[^"]*"\|text="[^"]*stopped[^"]*"' "$OUT/rec-summary.xml" | head -1)"
shot 12-transcribed
echo "PASS: transcription"

echo "--- A spoken meeting: transcript, then a smart summary written on the phone"
espeak-ng -s 140 -w "$OUT/meeting.wav" "Good morning everyone. Today we are planning the launch of the mobile app. \
The main issue is that the marketing budget is too small for the launch in March. \
After some discussion, we agreed to move fifty thousand dollars from design to marketing. \
Priya, can you update the budget sheet by Friday? \
I will send the revised launch plan to the whole team tomorrow. Thanks everyone."
adb push "$OUT/meeting.wav" /sdcard/Music/meeting.wav > /dev/null
adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Music/meeting.wav > /dev/null
media_id=""
for i in $(seq 1 15); do
  media_id=$(adb shell content query --uri content://media/external/audio/media --projection _id --where "_display_name=\'meeting.wav\'" | grep -o '_id=[0-9]*' | head -1 | cut -d= -f2)
  [ -n "$media_id" ] && break
  sleep 2
done
[ -n "$media_id" ] || fail "the test recording didn't reach the media store"
# The read permission is granted for the intent's data, so the file goes there as well as in the extra.
uri="content://media/external/audio/media/$media_id"
adb shell am start -a android.intent.action.SEND -d "$uri" -t audio/wav --eu android.intent.extra.STREAM "$uri" --grant-read-uri-permission -n "$PKG/.MainActivity" > /dev/null
wait_for shared-audio 'content-desc="Transcribe recording"' 20 "the shared recording didn't open as a note"
tap shared-audio "Transcribe recording"
wait_for meeting-quick 'content-desc="Make smart summary"|No speech was heard|Couldn' 600 "the meeting wasn't transcribed"
grep -q 'content-desc="Make smart summary"' "$OUT/meeting-quick.xml" || fail "no speech was found in the spoken meeting"
grep -qi 'budget' "$OUT/meeting-quick.xml" || fail "the quick summary doesn't mention the budget"
shot 13-meeting-quick
tap meeting-quick "Make smart summary"
wait_for smart-download 'text="Download"' 10 "no prompt to download the summary model"
grep -o 'The [A-Za-z]* model (picked for this phone)' "$OUT/smart-download.xml" || true
tap smart-download "Download" last
# The Lite model (about 400 MB) is downloaded and run on the emulator's CPU.
wait_for smart 'text="Smart summary"|usable answer|Couldn|stopped part-way|t available' 1500 "no smart summary was written"
grep -q 'text="Smart summary"' "$OUT/smart.xml" || fail "the smart summary failed: $(grep -o 'text="[^"]*\(usable\|Couldn\|stopped\|available\)[^"]*"' "$OUT/smart.xml" | head -1)"
shot 14-smart-summary
echo "Smart summary on screen:"
grep -o 'text="[^"]*"' "$OUT/smart.xml" | sed -n '/Smart summary/,$p' | head -20
echo "PASS: smart summary"

# Only Jotter's own crashes count (the screen dump tool sometimes crashes on its own).
if adb logcat -d | grep -A2 "FATAL EXCEPTION" | grep -q "Process: $PKG"; then
  adb logcat -d > "$OUT/logcat.txt"
  fail "the app crashed (see logcat.txt)"
fi
echo "ALL SMOKE TESTS PASSED"

#!/bin/sh
# Drives the real TUI in tmux with stubbed Android commands.
# Usage: tests/tui.sh
# lazy.nvim clones itself and orgmode unless LAZY_DIR or ORGMODE_DIR name a local checkout to copy.
set -eu

repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
session="launcher-test-$$"
daemon=
trap 'tmux kill-session -t "$session" 2>/dev/null || true; [ -z "$daemon" ] || kill "$daemon"; rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/config" "$tmp/org" "$tmp/data/nvim/lazy"
ln -s "$repo" "$tmp/config/nvim"
# lazy.nvim does not count a symlink as an installed plugin.
if [ -n "${LAZY_DIR:-}" ]; then cp -R "$LAZY_DIR" "$tmp/data/nvim/lazy/lazy.nvim"; fi
if [ -n "${ORGMODE_DIR:-}" ]; then cp -R "$ORGMODE_DIR" "$tmp/data/nvim/lazy/orgmode"; fi

cat >"$tmp/bin/termux-am" <<EOF
#!/bin/sh
echo "\$*" >>"$tmp/launched"
EOF
cat >"$tmp/bin/cmd" <<'EOF'
#!/bin/sh
cat <<'OUT'
priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=false
  org.mozilla.firefox/.App
priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=false
  com.android.camera/.Camera
priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=false
  org.fdroid.fdroid/.views.main.MainActivity
priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=false
  com.termux/.app.TermuxActivity
priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=false
  com.example.determinism/.Main
OUT
EOF
cat >"$tmp/bin/pm" <<'EOF'
#!/bin/sh
for last; do :; done
echo "package:/apk/$last"
EOF
cat >"$tmp/bin/aapt" <<'EOF'
#!/bin/sh
case $3 in
  /apk/com.termux) echo "application-label:'Termux'" ;;
  /apk/com.example.determinism) echo "application-label:'Clock'" ;;
esac
EOF
cat >"$tmp/bin/curl" <<'EOF'
#!/bin/sh
cat <<'OUT'
<td data-date="2026-12-13" data-level="0"></td>
<td data-date="2026-12-14" data-level="1"></td>
<td data-date="2026-12-15" data-level="2"></td>
<td data-date="2026-12-16" data-level="3"></td>
<td data-date="2026-12-17" data-level="4"></td>
<td data-date="2026-12-18" data-level="1"></td>
<td data-date="2026-12-19" data-level="0"></td>
<td data-date="2026-12-20" data-level="2"></td>
<td data-date="2026-12-21" data-level="3"></td>
<td data-date="2026-12-22" data-level="4"></td>
<td data-date="2026-12-23" data-level="0"></td>
<td data-date="2026-12-24" data-level="1"></td>
<td data-date="2026-12-25" data-level="2"></td>
OUT
EOF
chmod +x "$tmp/bin/termux-am" "$tmp/bin/cmd" "$tmp/bin/pm" "$tmp/bin/aapt" "$tmp/bin/curl"
printf '* TODO water the plants :garden:\n  SCHEDULED: <%s>\n' "$(date +%Y-%m-%d)" >"$tmp/org/todo.org"

# With teamtype installed, sync the org directory as on the phone, so the notes go through the daemon.
if command -v teamtype >/dev/null; then
  mkdir "$tmp/org/.teamtype"
  teamtype share --directory "$tmp/org" >"$tmp/teamtype.log" 2>&1 &
  daemon=$!
  until [ -S "$tmp/org/.teamtype/socket" ]; do sleep 0.1; done
fi

export PATH="$tmp/bin:$PATH" ORG_DIR="$tmp/org" XDG_CONFIG_HOME="$tmp/config" \
  XDG_DATA_HOME="$tmp/data" XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache"

# The first start installs the plugins, and orgmode compiles its tree-sitter grammar
# and reports it with a hit-enter prompt.
nvim --headless "+Lazy! install" -c 'lua vim.wait(120000, function() return pcall(vim.treesitter.language.inspect, "org") end)' -c 'qa!' 2>/dev/null

tmux new-session -d -s "$session" -x 50 -y 24 nvim

screen() { tmux capture-pane -p -t "$session"; }
keys() { tmux send-keys -t "$session" "$@"; }
tap() { tmux send-keys -t "$session" -l "$(printf '\033[<0;%d;%dM\033[<0;%d;%dm' "$1" "$2" "$1" "$2")"; }

bar() { screen | grep -n "⌂" | cut -d: -f1; }

failed=0
expect() {
  what=$1
  shift
  i=0
  until "$@" >/dev/null 2>&1; do
    i=$((i + 1))
    if [ "$i" -gt 100 ]; then
      echo "FAIL: $what"
      screen | sed 's/^/    | /'
      failed=1
      return
    fi
    sleep 0.1
  done
  echo "ok: $what"
  if [ -n "${SHOW:-}" ]; then screen | sed "s/^/    | /"; fi
}
on_screen() { screen | grep -q -- "$1"; }
not_on_screen() { ! on_screen "$1"; }
# expect expands its arguments once, so a command substitution must sit in quotes to be re-run on each try.
holds() { eval "$1"; }

expect "home shows the org agenda" on_screen "water the plants"
expect "home shows the github heatmap" on_screen "▀"
expect "heatmap cache was written on first run" grep -q "2026-12-25	2" "$tmp/cache/nvim/launcher-heatmap.tsv"
height=$(tmux display -p -t "$session" '#{pane_height}')
expect "buttons are three rows tall at the bottom" holds 'test "$(bar)" = "$((height - 1))"'
expect "app list was built on first run" grep -q firefox "$tmp/cache/nvim/launcher-apps.tsv"

keys f i r e
expect "typing shows fuzzy results" on_screen "org.mozilla.firefox"
expect "results replace the agenda" not_on_screen "water the plants"
expect "results hide the heatmap" not_on_screen "▀"
keys Enter
expect "Enter launches the top match through termux-am" grep -qx "start -n org.mozilla.firefox/.App" "$tmp/launched"
expect "launching returns to the agenda" on_screen "water the plants"
expect "launching brings back the heatmap" on_screen "▀"

keys o r g
expect "two org.* apps listed" on_screen "org.fdroid.fdroid"
expect "best match sits directly above the prompt" sh -c "tmux capture-pane -p -t $session | grep -B2 '> org' | head -n 1 | grep -q 'org\.'"
row=$(screen | grep -n "org.fdroid.fdroid" | cut -d: -f1)
tap 10 "$row"
expect "tapping a result launches it" grep -qx "start -n org.fdroid.fdroid/.views.main.MainActivity" "$tmp/launched"

tap 40 "$height"
if [ -n "$daemon" ]; then
  # The first org buffer connects to the daemon, and that message joins the app count in a hit-enter prompt.
  expect "opening an org file connects to teamtype" on_screen "Press ENTER"
  keys Enter
fi
expect "tapping the pencil shows the note file" not_on_screen "water the plants"
expect "note mode shows a todo chip and a chip per configured tag, not the org file's tag" \
  on_screen "^ TODO   Grocery   Qualiva   Shopping   University$"
chips=$(screen | grep -n "^ TODO   Grocery" | cut -d: -f1)
fg_colors() { tmux capture-pane -e -p -t "$session" | sed -n "$1" | grep -o '38;2;[0-9;]*m' | sort -u | wc -l; }
expect "each button has its own colour" holds 'test "$(fg_colors "$((height - 1))p")" -ge 2'
expect "the todo chip and the tag chip have different colours" holds 'test "$(fg_colors "${chips}p")" -ge 2'
tap 3 "$chips"
tap 10 "$chips"
keys b u y Space m i l k Enter
button_colors() {
  tmux capture-pane -e -p -t "$session" | tail -n 3 | sed 's/ *$//' |
    grep -o '48;2;[0-9;]*m' | sort | uniq -c | tr -s ' ' | cut -d' ' -f2 | tr '\n' ' '
}
expect "the active button is one solid colour on all three rows, the other is transparent" \
  holds 'test "$(button_colors)" = "3 "'
expect "the main window has no background" sh -c \
  "! tmux capture-pane -e -p -t $session | head -n 10 | grep -q '48;2;'"
expect "tapping the todo chip, off by default here, adds TODO along with the tapped tag" grep -qx "\* TODO buy milk :Grocery:" "$tmp/org/note.org"
expect "the saved note is visible" on_screen "buy milk"
expect "the headline star shows as a bullet" on_screen "◉ TODO buy milk"
keys c a m
sleep 0.3
expect "typing in note mode does not search" not_on_screen "com.android.camera"

tap 30 "$((height - 2))"
expect "tapping the top row of the note button works too" on_screen "com.android.camera"

tap 40 "$height"
# teamtype starts tracking a newly opened file a moment later. A note saved before that
# is written by nvim while the daemon writes the same file. A person is never that quick.
sleep 0.3
keys Enter
expect "saving turned the todo chip back off and cleared the tag" grep -qx "\* cam" "$tmp/org/note.org"
tap 40 "$height"
expect "tapping the active note button returns to search" on_screen "water the plants"

keys Escape t e r m
expect "package-only match is listed" on_screen "Clock"
expect "a label match outranks a package-name match" sh -c "tmux capture-pane -p -t $session | grep -B2 '> term' | head -n 1 | grep -q 'Termux'"

tap 5 "$height"
expect "tapping home returns to the agenda" on_screen "water the plants"

# The agenda re-reads org files whose disk copy changed, which here comes from outside nvim.
# That must not reload the synced buffer, or teamtype-nvim opens note.org a second time on
# top of the first, and the daemon rejects the edits that follow.
printf '* from the desktop\n' >>"$tmp/org/note.org"
tap 5 "$height"
tap 40 "$height"
keys s y n c e d Enter
expect "a note saved after the agenda refreshed reaches the file" grep -qx "\* synced" "$tmp/org/note.org"
expect "teamtype accepts every edit" not_on_screen "Invalid edit"

exit "$failed"

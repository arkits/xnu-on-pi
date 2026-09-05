#!/bin/sh
set -eu
trap 'status=$?; if [ "$status" -ne 0 ]; then echo "SESSION FAIL: workflow status=$status"; fi' EXIT
work=$(/bin/mktemp -d /tmp/session.XXXXXX)
trap 'status=$?; /bin/rm -rf "$work"; if [ "$status" -ne 0 ]; then echo "SESSION FAIL: workflow status=$status"; fi' EXIT
/bin/mkdir -p "$work/sub"
/bin/printf 'pear\napple\napple\n' > "$work/input"
/bin/cp "$work/input" "$work/sub/copy"
/bin/mv "$work/sub/copy" "$work/sub/moved"
/bin/ln -s moved "$work/sub/link"
[ "$(/bin/realpath "$work/sub/link")" = "$work/sub/moved" ]
/bin/ls -l "$work/sub" > "$work/listing"
/bin/grep -q moved "$work/listing"
[ "$(/bin/sort "$work/input" | /bin/uniq | /bin/head -n 1)" = apple ]
[ "$(/bin/tail -n 1 "$work/input" | /bin/tr a-z A-Z)" = APPLE ]
[ "$(/bin/printf 'a:b\n' | /bin/cut -d : -f 2)" = b ]
[ "$(/bin/sed 's/pear/plum/' "$work/input" | /bin/head -n 1)" = plum ]
[ "$(/bin/find "$work/sub" -type f -print0 | /bin/xargs -0 /bin/basename)" = moved ]
[ "$(/bin/env -i PATH=/bin SESSION_ENV=ok /bin/printenv SESSION_ENV)" = ok ]
[ "$(/bin/getopt ab: -a -b value)" = ' -a -b value --' ]
/bin/printf '#!/bin/zsh\nprint -r -- SCRIPT_OK\n' > "$work/script"
/bin/chmod +x "$work/script"
[ "$("$work/script")" = SCRIPT_OK ]
/bin/zsh -fc '(( 2.0 ** 3 == 8 && 7.5 % 2.0 == 1.5 )) && [[ ~root == /var/root ]]'
/bin/zsh -fc '[[ $(cat <(print substitution)) == substitution ]] && [[ $(cat <<< here-string) == here-string ]]'
/bin/touch "$work/empty"
[ -f "$work/empty" ]
/bin/mkdir "$work/remove-dir"
/bin/rmdir "$work/remove-dir"
# Unsupported metadata preservation must fail, not claim success.
if /bin/cp -p "$work/input" "$work/preserved" 2>/dev/null; then exit 1; fi
if /bin/rm -P "$work/empty" 2>/dev/null; then exit 1; fi
[ -f "$work/empty" ]
/bin/less -F "$work/input" > "$work/pager-output"
[ "$(/bin/head -n 1 "$work/pager-output")" = pear ]
printf 'SESSION workflow PASS: files, text, scripts, math, accounts and pager\n'

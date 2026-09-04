#!/bin/sh
# Exercise standalone binaries explicitly, including builtin name collisions.
set -eu
fail() { printf 'COMMANDS FAIL: %s\n' "$*"; exit 1; }
[ "$(/bin/basename /tmp/example.txt .txt)" = example ] || fail basename
[ "$(/bin/dirname /tmp/example.txt)" = /tmp ] || fail dirname
[ "$(/bin/echo hello world)" = 'hello world' ] || fail echo
[ "$(/bin/printf '%04d:%s' 7 ok)" = '0007:ok' ] || fail printf
/bin/true || fail true
if /bin/false; then fail false; else [ "$?" = 1 ] || fail false-status; fi
/bin/test 7 -gt 2 || fail test
/bin/[ word = word ] || fail bracket
if /bin/test 2 -gt 7; then fail test-false; fi
[ "$(cd /tmp && /bin/pwd -P)" = /tmp ] || fail pwd
[ "$(COVERAGE_ENV=present /bin/printenv COVERAGE_ENV)" = present ] || fail printenv
if /bin/printenv COVERAGE_MISSING; then fail missing-environment; fi
[ "$(/bin/uname -s)" = Darwin ] || fail uname
[ "$(PATH=/bin /bin/which sh)" = /bin/sh ] || fail which
if PATH=/bin /bin/which command_does_not_exist; then fail which-missing; fi
[ "$(/bin/printf 'pipeline\n' | /bin/tee /tmp/commands-tee)" = pipeline ] || fail tee-pipe
IFS= read -r line < /tmp/commands-tee
[ "$line" = pipeline ] || fail tee-file
/bin/printf 'append\n' | /bin/tee -a /tmp/commands-tee > /tmp/commands-output
{ IFS= read -r line; IFS= read -r line; [ "$line" = append ]; } < /tmp/commands-tee || fail tee-append
/bin/sleep 0
if /bin/sleep invalid 2>/dev/null; then fail sleep-invalid; fi
/bin/yes repeated | (IFS= read -r line; [ "$line" = repeated ]) || fail yes
/bin/sleep 60 &
child=$!
/bin/kill -TERM "$child"
if wait "$child"; then fail kill; else [ "$?" = 143 ] || fail kill-status; fi
printf 'COMMANDS PASS: 15 standalone utilities, arguments, status, files and pipelines\n'

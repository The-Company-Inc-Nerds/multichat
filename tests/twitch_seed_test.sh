#!/usr/bin/env bash
# twitch_seed_test.sh: every case of ../twitch-seed.sh, run against the script
# itself with no unit, no systemd and no multichat around it.
#
#   bash tests/twitch_seed_test.sh bash twitch-seed.sh
#   bash tests/twitch_seed_test.sh --bare-path /nix/store/...-multichat-.../libexec/multichat/twitch-seed
#
# The arguments are the command that runs the script. With --bare-path that
# command is run with a PATH that holds nothing, so it has to be a full path
# and has to bring the programs it needs itself: that is what the launcher the
# package installs promises. The test's own tools (coreutils, findutils,
# diffutils, grep) come from the PATH this test was started with.
#
# The case table is the one of `checks.x86_64-linux.twitch-seed` in flake.nix,
# which runs it through the start script module.nix renders, and then what
# only a direct call can show: the exact line on stdout, both exit statuses
# that are not 0, a state directory that cannot be written, and that the token
# is in no message. `checks.x86_64-linux.twitch-seed-script` runs this file
# twice: against the repository's file the way the module runs it, and against
# the installed launcher with --bare-path. It also sets TWITCH_SEED_VECTORS
# (see "the app's own names" below), which a run by hand leaves out.
set -euo pipefail

bare=0
if [ "${1:-}" = "--bare-path" ]; then
  bare=1
  shift
fi
if [ "$#" -eq 0 ]; then
  echo "usage: tests/twitch_seed_test.sh [--bare-path] <command that runs twitch-seed.sh...>" >&2
  exit 2
fi
CMD=("$@")
if [ "$bare" = 1 ] && [ "${CMD[0]#/}" = "${CMD[0]}" ]; then
  echo "tests/twitch_seed_test.sh: with --bare-path the command must be a full path" >&2
  exit 2
fi

WORK="$(mktemp -d)"
cleanup() { rm -rf -- "$WORK"; }
trap cleanup EXIT
mkdir "$WORK/empty-path" "$WORK/state"
: >"$WORK/stderr.all"
cases=0

say() { printf '%s\n' "$*"; }
fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

# run <arguments of twitch-seed.sh...>: OUT, ERR and RC are what it printed on
# stdout, on stderr, and its exit status.
OUT="" ERR="" RC=0
run() {
  RC=0
  if [ "$bare" = 1 ]; then
    OUT="$(PATH="$WORK/empty-path" "${CMD[@]}" "$@" 2>"$WORK/stderr")" || RC=$?
  else
    OUT="$("${CMD[@]}" "$@" 2>"$WORK/stderr")" || RC=$?
  fi
  ERR="$(cat "$WORK/stderr")"
  cat "$WORK/stderr" >>"$WORK/stderr.all"
}

seed="$WORK/seed"
dir="$WORK/state"
state="$dir/twitch-refresh-42"

# start <case name>: one start of whatever runs multichat, for broadcaster 42.
start() {
  cases=$((cases + 1))
  run apply "$seed" "$dir" 42
  [ "$RC" = 0 ] || fail "($1) exit status $RC: $ERR"
}
holds() {
  [ "$(cat "$state")" = "$1" ] || fail "($2) the token file holds '$(cat "$state")', expected '$1'"
}
prints() {
  [ "$OUT" = "$1" ] || fail "($2) stdout is '$OUT', expected '$1'"
}
hash_of() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }

# The caller's umask must not decide who can read the two files.
umask 022

# ---- the table of the twitch-seed check ----

# First start: seeded (0600, the seed file byte for byte), its hash recorded
# (0600), the seed handed over on stdout as one NAME=VALUE line.
echo SEED-1 >"$seed"
start "first start"
holds SEED-1 "first start"
cmp -s "$seed" "$state" || fail "(first start) the token file is not a copy of the seed file"
[ "$(stat -c %a "$state")" = 600 ] || fail "(first start) the token file is not 0600"
[ "$(cat "$state.seed")" = "$(hash_of SEED-1)" ] || fail "(first start) the recorded hash is not that of the token"
[ "$(stat -c %a "$state.seed")" = 600 ] || fail "(first start) the hash file is not 0600"
prints "MULTICHAT_TWITCH_SEED_42=SEED-1" "first start"
[ -z "$ERR" ] || fail "(first start) stderr is not empty: $ERR"

# The app rotated the token: an unchanged seed never overwrites it. The seed
# is still handed over, it is the app's fallback.
echo ROTATED-1 >"$state"
start "unchanged seed"
holds ROTATED-1 "unchanged seed"
prints "MULTICHAT_TWITCH_SEED_42=SEED-1" "unchanged seed"

# A power cut left the state file empty: seeded again.
: >"$state"
start "empty state file"
holds SEED-1 "empty state file"

# The seed was replaced (a new login): it takes effect once, not at every
# start after.
echo ROTATED-2 >"$state"
echo SEED-2 >"$seed"
start "replaced seed"
holds SEED-2 "replaced seed"
prints "MULTICHAT_TWITCH_SEED_42=SEED-2" "replaced seed"
echo ROTATED-3 >"$state"
start "replaced seed, second start"
holds ROTATED-3 "replaced seed, second start"

# The first start of this logic over an existing token (no hash yet) only
# records the hash: it cannot tell a replaced seed from a rotated token.
rm "$state.seed"
echo SEED-3 >"$seed"
start "existing token, no hash yet"
holds ROTATED-3 "existing token, no hash yet"
[ "$(cat "$state.seed")" = "$(hash_of SEED-3)" ] || fail "(existing token, no hash yet) the hash was not recorded"
echo SEED-4 >"$seed"
start "the next replacement"
holds SEED-4 "the next replacement"

# The same token saved again without its trailing newline, or with other
# white space, is not a replacement, and is handed over trimmed.
echo ROTATED-4 >"$state"
printf 'SEED-4' >"$seed"
start "same seed, no trailing newline"
holds ROTATED-4 "same seed, no trailing newline"
printf 'SEED-4\r\n\n' >"$seed"
start "same seed, other white space"
holds ROTATED-4 "same seed, other white space"
prints "MULTICHAT_TWITCH_SEED_42=SEED-4" "same seed, other white space"

# A blank seed is ignored: not installed over the working token, not handed
# over, and not remembered as "the seed".
before="$(cat "$state.seed")"
for blank in '' '\n' ' \n\n'; do
  # shellcheck disable=SC2059
  printf "$blank" >"$seed"
  start "blank seed"
  holds ROTATED-4 "blank seed"
  prints "" "blank seed"
  [ "$(cat "$state.seed")" = "$before" ] || fail "(blank seed) the recorded hash changed"
done
echo SEED-4 >"$seed"
start "the same seed back after a blank one"
holds ROTATED-4 "the same seed back after a blank one"

# Nothing half-written is left beside the token.
left="$(find "$dir" -mindepth 1 -printf '%f\n' | sort | tr '\n' ' ')"
[ "$left" = "twitch-refresh-42 twitch-refresh-42.seed " ] || fail "left in the state directory: $left"
say "ok   the seed is installed, recorded and handed over by the rules ($cases starts)"

# ---- what only a direct call shows ----

# A seed file that is not there is a blank seed.
cases=$((cases + 1))
run apply "$WORK/no-such-seed" "$dir" 42
[ "$RC" = 0 ] && [ -z "$OUT" ] || fail "(missing seed file) status $RC, stdout '$OUT'"
holds ROTATED-4 "missing seed file"

# A state directory named with a trailing slash is the same directory.
cases=$((cases + 1))
echo SEED-5 >"$seed"
run apply "$seed" "$dir//" 42
[ "$RC" = 0 ] || fail "(trailing slash) exit status $RC: $ERR"
holds SEED-5 "trailing slash"
prints "MULTICHAT_TWITCH_SEED_42=SEED-5" "trailing slash"

# A state directory that is a symbolic link, as systemd's DynamicUser makes it
# (/var/lib/<name> -> /var/lib/private/<name>): the files land in its target.
cases=$((cases + 1))
mkdir "$WORK/linked-real"
ln -s linked-real "$WORK/linked"
run apply "$seed" "$WORK/linked" 42
[ "$RC" = 0 ] || fail "(a linked state directory) exit status $RC: $ERR"
[ "$(cat "$WORK/linked-real/twitch-refresh-42")" = SEED-5 ] || fail "(a linked state directory) the token is not in the link's target"
[ -s "$WORK/linked-real/twitch-refresh-42.seed" ] || fail "(a linked state directory) the hash is not in the link's target"
[ -L "$WORK/linked" ] || fail "(a linked state directory) the link was replaced"

# Another channel has files of its own, named by its id as given, and a
# variable named by the id with every run of other characters as one "_".
cases=$((cases + 1))
echo OTHER-1 >"$WORK/seed-other"
run apply "$WORK/seed-other" "$dir" "a-b..c"
[ "$RC" = 0 ] || fail "(a second channel) exit status $RC: $ERR"
prints "MULTICHAT_TWITCH_SEED_a_b_c=OTHER-1" "a second channel"
[ "$(cat "$dir/twitch-refresh-a-b..c")" = OTHER-1 ] || fail "(a second channel) its token file is not there"
[ "$(cat "$dir/twitch-refresh-a-b..c.seed")" = "$(hash_of OTHER-1)" ] || fail "(a second channel) its hash is not there"
holds SEED-5 "a second channel"
left="$(find "$dir" -mindepth 1 -printf '%f\n' | sort | tr '\n' ' ')"
[ "$left" = "twitch-refresh-42 twitch-refresh-42.seed twitch-refresh-a-b..c twitch-refresh-a-b..c.seed " ] \
  || fail "(a second channel) left in the state directory: $left"

# A state directory that cannot be written does not stop the start: status 0,
# the seed is still handed over, and stderr says what was not done.
cases=$((cases + 1))
run apply "$seed" "$WORK/no-such-directory" 42
[ "$RC" = 0 ] || fail "(unwritable state directory) exit status $RC"
prints "MULTICHAT_TWITCH_SEED_42=SEED-5" "unwritable state directory"
case "$ERR" in
  *"could not be written"*"not persisted"*) ;;
  *) fail "(unwritable state directory) stderr does not say so: $ERR" ;;
esac
[ ! -e "$WORK/no-such-directory" ] || fail "(unwritable state directory) the directory was created"

# A file that was written and cannot be renamed into place ends the step with
# status 1 and hands over nothing: the caller's start stops there. (Made to
# happen with a directory where the temporary file goes.)
cases=$((cases + 1))
mkdir "$WORK/stuck"
echo ROTATED-9 >"$WORK/stuck/twitch-refresh-42"
hash_of SOME-OLDER-SEED >"$WORK/stuck/twitch-refresh-42.seed"
mkdir "$WORK/stuck/twitch-refresh-42.new"
run apply "$seed" "$WORK/stuck" 42
[ "$RC" = 1 ] || fail "(a rename that fails) exit status $RC, expected 1"
prints "" "a rename that fails"
[ "$(cat "$WORK/stuck/twitch-refresh-42")" = ROTATED-9 ] || fail "(a rename that fails) the token file changed"
[ "$(cat "$WORK/stuck/twitch-refresh-42.seed")" = "$(hash_of SOME-OLDER-SEED)" ] \
  || fail "(a rename that fails) the hash was recorded for a seed that was not installed"

# The hash file is written under another name and renamed, like the token
# file: a power cut must not leave a torn hash, which the next start would read
# as a replaced seed. A directory where the temporary hash file goes makes that
# write fail. The step still ends with status 0 and hands the seed over, and
# the hash file keeps the old hash. A script that wrote the hash file in place
# would record the new hash here.
cases=$((cases + 1))
mkdir "$WORK/hashstuck"
echo ROTATED-10 >"$WORK/hashstuck/twitch-refresh-42"
hash_of SOME-OLDER-SEED >"$WORK/hashstuck/twitch-refresh-42.seed"
mkdir "$WORK/hashstuck/twitch-refresh-42.seed.new"
run apply "$seed" "$WORK/hashstuck" 42
[ "$RC" = 0 ] || fail "(a hash file that cannot be written) exit status $RC, expected 0"
prints "MULTICHAT_TWITCH_SEED_42=SEED-5" "a hash file that cannot be written"
case "$ERR" in
  *"could not be written"*"not persisted"*) ;;
  *) fail "(a hash file that cannot be written) stderr does not say so: $ERR" ;;
esac
[ "$(cat "$WORK/hashstuck/twitch-refresh-42.seed")" = "$(hash_of SOME-OLDER-SEED)" ] \
  || fail "(a hash file that cannot be written) the hash file was written in place, not renamed into place"

# Wrong arguments: status 2, nothing on stdout, nothing written.
usage_case() {
  local name="$1"
  shift
  cases=$((cases + 1))
  run "$@"
  [ "$RC" = 2 ] || fail "($name) exit status $RC, expected 2"
  prints "" "$name"
  case "$ERR" in
    "twitch-seed: "*"usage: "*) ;;
    *) fail "($name) stderr is not a reason and the usage: $ERR" ;;
  esac
}
usage_case "no arguments"
usage_case "an unknown verb" install "$seed" "$dir" 42
usage_case "apply without an id" apply "$seed" "$dir"
usage_case "apply with an argument too many" apply "$seed" "$dir" 42 43
usage_case "an empty id" apply "$seed" "$dir" ""
usage_case "an id that is a path" apply "$seed" "$dir" "../../escape"
usage_case "an empty state directory" apply "$seed" "" 42
usage_case "env-name without an id" env-name
[ -z "$(find "$WORK" -name '*escape*')" ] || fail "(an id that is a path) a file was written for it"
holds SEED-5 "wrong arguments"

# --help is not an error.
cases=$((cases + 1))
run --help
[ "$RC" = 0 ] || fail "(--help) exit status $RC"
case "$OUT" in
  "usage: twitch-seed.sh apply "*) ;;
  *) fail "(--help) stdout does not start with the usage: $OUT" ;;
esac

# env-name: the vectors of tests/twitchauth_test.ts (twitchSeedEnvVar), and
# the edges of the rule.
name_is() {
  cases=$((cases + 1))
  run env-name "$1"
  [ "$RC" = 0 ] && [ "$OUT" = "$2" ] || fail "(env-name '$1') status $RC, printed '$OUT', expected '$2'"
}
name_is 1477084215 MULTICHAT_TWITCH_SEED_1477084215
name_is "a-b..c" MULTICHAT_TWITCH_SEED_a_b_c
name_is "A.b-C" MULTICHAT_TWITCH_SEED_A_b_C
name_is "--x--" MULTICHAT_TWITCH_SEED__x_
name_is "abc_def" MULTICHAT_TWITCH_SEED_abc_def
name_is "a b" MULTICHAT_TWITCH_SEED_a_b
name_is "" MULTICHAT_TWITCH_SEED_

# ---- the app's own names ----
# TWITCH_SEED_VECTORS names a file with one line per broadcaster id, three
# fields separated by the unit separator (0x1f): the id, the variable
# twitchSeedEnvVar (src/twitchauth.ts) gives for it, and the name of the file
# twitchTokenStatePath (src/control.ts) keeps its token in. The flake check
# makes that file with deno from the app's own code. The script must print the
# same variable and, for an id that can name a file, write the same file.
if [ -n "${TWITCH_SEED_VECTORS:-}" ]; then
  mkdir "$WORK/vectors"
  echo VECTOR-1 >"$WORK/seed-vector"
  rows=0
  while IFS=$'\x1f' read -r id name file; do
    rows=$((rows + 1))
    name_is "$id" "$name"
    case "$id" in
      "" | */*) continue ;; # apply refuses these (above): they name no file
    esac
    cases=$((cases + 1))
    run apply "$WORK/seed-vector" "$WORK/vectors" "$id"
    [ "$RC" = 0 ] && [ "$OUT" = "$name=VECTOR-1" ] \
      || fail "(the app's names, id '$id') status $RC, printed '$OUT', expected '$name=VECTOR-1'"
    [ -n "$file" ] && [ "$(cat "$WORK/vectors/$file" 2>/dev/null)" = VECTOR-1 ] \
      || fail "(the app's names, id '$id') the app reads the token from '$file', which apply did not write"
  done <"$TWITCH_SEED_VECTORS"
  [ "$rows" -gt 0 ] || fail "TWITCH_SEED_VECTORS ($TWITCH_SEED_VECTORS) holds no line"
  say "ok   the script and the app name the variable and the token file alike ($rows ids)"
fi

# No message of any case above holds a token.
if grep -qE 'SEED-[0-9]|OTHER-1|ROTATED-[0-9]|VECTOR-1' "$WORK/stderr.all"; then
  fail "a token was printed on stderr: $(grep -E 'SEED-[0-9]|OTHER-1|ROTATED-[0-9]|VECTOR-1' "$WORK/stderr.all" | head -n 3)"
fi

if [ "$bare" = 1 ]; then
  say "ok   twitch-seed: $cases cases, each run with nothing on PATH"
else
  say "ok   twitch-seed: $cases cases"
fi

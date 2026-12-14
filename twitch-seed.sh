#!/usr/bin/env bash
# twitch-seed.sh: the Twitch refresh-token seed step, run before multichat starts.
#
#   twitch-seed.sh apply <seed-file> <state-directory> <broadcaster-id>
#   twitch-seed.sh env-name <broadcaster-id>
#   twitch-seed.sh --help
#
# multichat persists the refresh token Twitch rotates to, as the file
# twitch-refresh-<broadcaster-id> in its state directory, and prefers it over
# the token it was configured with. The configured token is only the SEED.
# Whatever starts multichat with a seed kept in a file runs `apply` once for
# each EventSub channel first. That is the unit of module.nix, and any other
# launcher through the copy the package installs (libexec/multichat/twitch-seed,
# which puts coreutils on PATH; build.nix names it as passthru.twitchSeed).
# This file is the only implementation of the step.
#
# apply installs the seed as the state file in two cases:
#   - there is no usable state file (it is missing, or a power cut left it
#     empty);
#   - the seed is another token than the one this step saw last. A new
#     `multichat login` and the new token in the seed file are then all that a
#     re-login takes.
# "Saw last" is the SHA-256 of the seed, kept beside the token as
# twitch-refresh-<broadcaster-id>.seed (a hash, not a secret). A first run that
# finds a token and no hash only records the hash: it cannot tell a replaced
# seed from a rotated token, and must not overwrite a token that works. The
# hash is taken of the token with its white space removed, so the same token
# saved again with a trailing newline is not a replacement. A blank seed (an
# empty file, or nothing but white space, as a cleared secret is often
# written) and a seed file that cannot be read are ignored: nothing is
# installed, nothing is recorded and nothing is printed. Both files are written
# under another name and renamed, so a power cut cannot leave half a token,
# and both are private whatever the caller's umask is.
#
# What apply prints on stdout is nothing, or the one line
#
#     MULTICHAT_TWITCH_SEED_<id>=<token>
#
# The name is the variable multichat reads the seed from: its fallback when the
# state file turns out unreadable, or when Twitch rejects the persisted token.
# The value is the seed without its white space. The caller exports the line:
#
#     line="$(twitch-seed apply "$seed_file" "$STATE_DIRECTORY" "$id")"
#     if [ -n "$line" ]; then export "$line"; fi
#
# stdout CARRIES THE TOKEN. Capture it. It must never reach a log. The token is
# on no command line: printf is a shell builtin, and the other programs read
# the seed from the file or from a pipe.
#
# env-name prints the variable's name alone. The rule is the one of
# twitchSeedEnvVar in src/twitchauth.ts: every run of characters that are not
# ASCII letters or digits becomes one "_". The flake check `twitch-seed-script`
# runs both over the same ids and fails when they differ.
#
# Exit status:
#   0  done. This is also the status when the state directory cannot be
#      written: the reason is on stderr, the line is still printed, and
#      multichat starts from the seed without a persisted copy.
#   1  a file was written and could not be renamed into place, or a program
#      this script needs is missing. Nothing is printed.
#   2  wrong arguments, or a broadcaster id that cannot name a file.
#
# Needs bash and, for apply, coreutils (tr, sha256sum, cut, cat, install, mv).
# No trap is set, so a SIGTERM ends the script at whatever instant it arrives.
set -u
umask 077
shopt -s extglob

usage() {
  printf '%s\n' \
    'usage: twitch-seed.sh apply <seed-file> <state-directory> <broadcaster-id>' \
    '       twitch-seed.sh env-name <broadcaster-id>'
}

usage_error() {
  printf 'twitch-seed: %s\n' "$1" >&2
  usage >&2
  exit 2
}

# The characters an environment variable name keeps from a broadcaster id.
# Written out, not as ranges: what a range like A-Z holds depends on the locale.
alnum=0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz

# env_name <broadcaster-id>: must give what twitchSeedEnvVar in
# src/twitchauth.ts gives for the same id.
env_name() {
  printf 'MULTICHAT_TWITCH_SEED_%s\n' "${1//+([^"$alnum"])/_}"
}

apply() {
  local seed_file="$1" state_dir="$2" id="$3"
  local tool state tok want seen unwritable=0

  # The id names two files in the state directory.
  case "$id" in
    "" | */*) usage_error 'the broadcaster id is empty or holds a "/": it cannot name the token file' ;;
  esac
  [ -n "$state_dir" ] || usage_error 'the state directory is empty'
  for tool in tr sha256sum cut cat install mv; do
    if ! command -v "$tool" >/dev/null 2>&1; then
      printf 'twitch-seed: %s is not on PATH (apply needs coreutils)\n' "$tool" >&2
      return 1
    fi
  done
  # The app names the file the same way (twitchTokenStatePath in src/control.ts).
  state="${state_dir%%+(/)}/twitch-refresh-$id"

  tok="$(tr -d '[:space:]' 2>/dev/null <"$seed_file" || true)"
  [ -n "$tok" ] || return 0

  want="$(printf '%s' "$tok" | sha256sum | cut -d' ' -f1)"
  if ! [[ "$want" =~ ^[0-9a-f]{64}$ ]]; then
    printf 'twitch-seed: sha256sum did not print a hash\n' >&2
    return 1
  fi
  seen="$(cat -- "$state.seed" 2>/dev/null || true)"

  if [ ! -s "$state" ] || { [ -n "$seen" ] && [ "$seen" != "$want" ]; }; then
    if install -m600 -- "$seed_file" "$state.new"; then
      mv -f -- "$state.new" "$state" || return 1
    else
      unwritable=1
    fi
  fi
  if [ "$seen" != "$want" ]; then
    if printf '%s\n' "$want" >"$state.seed.new"; then
      mv -f -- "$state.seed.new" "$state.seed" || return 1
    else
      unwritable=1
    fi
  fi
  if [ "$unwritable" = 1 ]; then
    printf 'twitch-seed: %s could not be written (the reason is above): the seed is handed on, but not persisted\n' \
      "${state_dir%%+(/)}" >&2
  fi

  printf '%s=%s\n' "$(env_name "$id")" "$tok"
}

case "${1:-}" in
  apply)
    [ "$#" -eq 4 ] || usage_error 'apply takes a seed file, a state directory and a broadcaster id'
    apply "$2" "$3" "$4"
    exit "$?"
    ;;
  env-name)
    [ "$#" -eq 2 ] || usage_error 'env-name takes a broadcaster id'
    env_name "$2"
    ;;
  -h | --help | help)
    usage
    printf '%s\n' \
      '' \
      'apply installs the seed refresh token into the state directory when the rules' \
      'at the top of this file say so, and prints MULTICHAT_TWITCH_SEED_<id>=<token>' \
      'for the caller to export (nothing for a blank seed). That line is a secret.' \
      'env-name prints the name of the variable for an id.'
    ;;
  *)
    usage_error 'the first argument is apply or env-name'
    ;;
esac

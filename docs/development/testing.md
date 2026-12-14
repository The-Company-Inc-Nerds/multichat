# Testing

## Running the checks

```bash
deno task test     # run the test suite
deno task check    # type-check main.ts, src/, and tests/
deno task lint      # lint
deno task fmt       # format (use `deno fmt --check` to verify only)
```

In the dev shell, `runchecks` runs all four (fmt-check + lint + check + test) —
the same gate to run before committing.

## Test layout

Tests live in `tests/`, one file per source module. They are pure unit tests and
need no permissions or network. To keep the project dependency-free, assertions
come from a small local shim (`tests/_assert.ts`) rather than `@std/assert`; a
shared fake `Emitter` (`tests/_fake.ts`) captures emitted events for assertions.

| Test file                     | Covers                 | Notable cases                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| ----------------------------- | ---------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `tests/twitch_test.ts`        | `src/twitch.ts`        | IRC parsing, badge/emote-tag parsing (versions, `badge-info`, Shared Chat source badges, art decoration via a fake `BadgeSource`), `normalizeChannels`, codepoint emote offsets, `handleCommand` for chat / action / cheer / sub / raid / CLEARMSG / CLEARCHAT / ROOMSTATE, and the EventSub `isCovered` suppression                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| `tests/badges_test.ts`        | `src/badges.ts`        | `resolveBadgeArt` order (channel exact / nearest-lower sub tier / Tier 1 fallback for Tier 2/3 subs / Helix global / snapshot / generic sub), `badgeLabel`, `decorateBadge` (title added, short label kept), snapshot spot-checks                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| `tests/eventsub_test.ts`      | `src/eventsub.ts`      | notification→`ChatMessage` mappers (follow/cheer/sub/gift/resub/raid, incl. anonymous + gifted-sub skip), `mapRedemption`, `classifyFrame`, session-field extractors, `handleNotification` (incl. the `onFollow`/`onRedemption`/`onStream` side-channels — `stream.online`/`offline` render nothing), `isLiveBroadcast`, `applySessionEvent`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| `tests/twitchauth_test.ts`    | `src/twitchauth.ts`    | OAuth/refresh/auth-code/client-credentials request builders, `parseTokenResponse` (incl. rotated token, granted `scopes`, errors) + `parseAppTokenResponse`, `/users` + create-subscription builders/parsers, the `SUBSCRIPTIONS` table (incl. the scope-less `stream.online`/`offline` pair) + `subscriptionsFor` gating + the exact scope sets, the custom-reward / redemption Helix builders + `parseHelixResponse` / reward / redemption parsers, the chat-badge builders + `parseChatBadgesResponse`, `resolveAppCredentials`, the refresh-token seed fallback (`twitchSeedEnvVar`, `chooseRefreshToken`, `shouldRetryWithSeed`)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| `tests/channelpoints_test.ts` | `src/channelpoints.ts` | `DEFAULT_CATALOG` (the contracted table, titles ≤45 + unique, prompts ≤200, cooldowns ≥60, tier colors), config + reward normalization and env override, setup problems + the scope warning, `rewardFields` / `planRewardSync` (create, match by id / exact title, drift PATCH, retire → disable), every ledger transition (admit + dedupe, stale/retired/disabled refunds, queued/attempt/requeue/resolve, finals immutable, sync + back-off, batching ≤50, prune), the durable overlay withdrawal (owed only once a POST was attempted, the in-flight case, the cancel reason, settle / back-off / due order, never pruned while owed, survives a restart), `judgeSyncBatch` (only echoed ids settle, 404/400 batches split to single ids, a single-id 404 is terminal), auto-pause hysteresis (`healthGood` needs `ready`, pause after 2 bad checks, resume on the first good), the overlay wire + outcome mapping (incl. the cancel `reason` body), the chat row, the `/api/rewards` wire                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `tests/youtube_test.ts`       | `src/youtube.ts`       | `tierColor`, `buildBadges`, `emitItem` for each `snippet.type` (incl. the backlog flag), `classifyYtError` on real Google error bodies (incl. which refusals are `keyRefused`), `redactKey` + network-error redaction, the Pacific clock, the quota ledger (incl. the persisted go-live boost count, an early search that leaves the regular slot alone, and a key that comes back the same day taking up its numbers again) + governor (per-channel discovery reserve) + search gate (incl. a boost's early search), `pickLiveVideo`, dedupe, the default sleep's listener cleanup, and fake-clock scenario tests of the poll loop: offline days, chat end → rediscovery, quota exhaustion, whole-day runs against a quota-enforcing fake Google (a 10:00–18:00 PT stream and a 24h stream never reach `error`), rate limits, re-attach, backlog catch-up, a key refused mid-chat (and reported through `onKeyRefused`), discovery back-off, abort — and the go-live hints: the boosted cadence and its return to 3 minutes, a search-only stream attached a minute in (and one the early search missed found at the regular slot, as with no hint), coalescing + the daily cap across a ledger restore, a re-sync that repeats the last hint starting no boost, no boost while parked / refused / attached, the quota park, key retry and back-off never cut short, an `offline` hint verifying at once without polling the chat early or detaching a still-live stream (also when it lands while a poll or a check is in flight, and never outliving its chat), a real-timer test that the wake leaves no waker or listener behind, and `youtubeRuntimeStatus` (attached video, parked reasons, never the key) |
| `tests/control_test.ts`       | `src/control.ts`       | loopback check, key-body parse, startup-key precedence + source (`resolveStartupKeySource`), `resentKeyNeedsStoring`, `parseLiveSignalBody` (both body shapes, the `resync` flag on a state report, ignored events, malformed bodies), `parseLiveArgs` (the `multichat live` verbs and options), the YouTube/Twitch/channel-points state-path helpers, the atomic-write temp / corrupt-file quarantine names, `createStateWriter` (coalescing, a change landing just as a write finishes, flush, an untouched writer, a failing persist), `decodeStateFile`, and `browserRequestDenied` (any `Origin` or cross-site `Sec-Fetch-Site` refused)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| `tests/server_test.ts`        | `src/server.ts`        | `colorFor` determinism and format                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| `tests/status_test.ts`        | `src/status.ts`        | `buildServerStatus` (uptime, the IRC roster, sources passed through), `formatStatus` for a healthy server and for each problem (`KEYLESS`, `PARKED`, `KEY REFUSED`, search blocked, EventSub without a token / rejected / reconnecting), `keySourceText`, the `VERSION` form `build.nix` reads                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| `tests/alerts_test.ts`        | `src/alerts.ts`        | `normalizeAlertsConfig` (valid registry, dropped/invalid themes, filtered event kinds, options coercion, junk → default) + `ALERT_EVENT_KINDS`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| `tests/fake_test.ts`          | `src/fake.ts`          | `demoActions` coverage, serialize/parse round-trip, `parseFakeAction` validation (rejects bad platform/kind/state/JSON), `describeFakeAction`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |

Pure helpers are `export`ed from the source modules for testing; the HTTP server
itself is only started by `createServer`, which the tests never call.

`nix flake check` also runs `checks.x86_64-linux.integrations`, a NixOS VM test
that stands in for chat-cards and for the cobblemon-overlay's effect API. It
covers what only the packaged service can break: the wrapper's `--allow-net`
list (the stand-ins are reached by hostname, so the module must derive them),
its `--allow-env` list, the `LoadCredential` path that keeps every token out of
the Nix store, the loopback-only `/api/rewards`, and a simulated redemption
delivered to the overlay stand-in with the credential-staged bearer and settled
from its result. It is also where the routes are exercised for real, since the
unit tests never start a server: `/api/live` and `/api/status` refused from the
VM's LAN address and from a page, both hint body shapes, `multichat live` /
`multichat status` through the packaged wrapper (and the CLI refusing a `200`
from a server that is not multichat) — and the state directory under the unit's
sandbox (the pool survives a restart; a torn pool file, and a file the service
cannot read, are moved aside, not overwritten). Without KVM the VM falls back to
software emulation and the check takes a few minutes instead of seconds.

The VM's service also has one EventSub channel (`seeded`) whose seed refresh
token is a `LoadCredential` file. It is there so that the unit's start script
runs the seed step (`twitch-seed.sh`) where it runs in production: as the
`DynamicUser`, under the sandbox, with the unit's `PATH`. The end of the test
script checks what the step left (the token, its hash, the variable in the app's
environment) and two of its rules across a restart (an unchanged seed leaves a
rotated token alone; an emptied token file is seeded again). Twitch is not
reachable from the VM, so nothing else depends on that channel.

`checks.x86_64-linux.twitch-seed` needs no VM: it runs the start script the
module really renders (with a stand-in for the binary it execs) through every
case of the refresh-token seeding — first start, a rotated token left alone, a
token file emptied by a power cut, a replaced seed, the first start over an
existing token with no seed hash yet, the same token saved again with other
whitespace, a blank seed (empty, or only a newline) — so the shell logic in
`module.nix` can't regress unnoticed. `tests/giveaway_test.ts` covers the other
half of the crash-safety work that lives in pure code (`GIVEAWAY_FILE_SHAPE`
accepts every file an earlier version wrote, and rejects a torn one).

That shell logic is the file `twitch-seed.sh` now, which the start script calls.
The `twitch-seed` check still runs the rendered start script through the cases
it had, and a few more for the script (the hash's content and mode, an id that
is not all digits). Two more checks, also without a VM:

- `checks.x86_64-linux.twitch-seed-script` runs the script by itself. It holds
  that the file the package installs is the repository's file, runs shellcheck
  on it, and runs `tests/twitch_seed_test.sh` twice: against the repository's
  file the way the module runs it, and against the launcher the package installs
  with nothing on `PATH`. It also has deno print the variable name and the token
  file name the app's own code derives for a list of broadcaster ids, and
  compares the script with them.
- `checks.x86_64-linux.package-interface` holds what a launcher that is not
  `bin/multichat` relies on (the mailroom plugin is one). It compares the
  package's `passthru` attributes with the wrapper, then starts multichat from
  the attributes alone on loopback: the token the seed step installed must be
  reported as `persisted`, the seed in the variable alone as `seed`, the overlay
  pages must answer, and state must land in the directory it was given.

`tests/twitch_seed_test.sh` also runs by hand, without Nix:

```bash
bash tests/twitch_seed_test.sh bash twitch-seed.sh
```

## Manual smoke test

Twitch works anonymously, so the live path is easy to exercise:

```bash
deno task start    # against a settings.json pointing at a busy, live Twitch channel
```

Open the UI and confirm: the channel turns `live` in the sidebar, messages show
badges / author colors / emote images, and `/me` actions render in italic.
Killing the network should flip the dot to `error`, then back to `live` on
reconnect.

## Previewing message rendering with `fake`

You don't need a live stream to see how each message kind renders. With the
server running, `multichat fake` plays a fixed, curated showcase — a plain chat
message, a colored name, role badges, an image emote, a `/me` action, a follow,
a cheer, three subs (new / resub / gift), a raid, a Super Chat, a Super Sticker,
a membership, a system row, and a live deletion — into the SSE feed, one event
at a time:

```bash
deno task start                 # (terminal 1) against any settings.json
# then, in terminal 2:
deno task fake                  # play the whole showcase into the running server
# or the standalone binary:
multichat fake
multichat fake follow           # inject just one event of a kind (e.g. a follow)
multichat fake --port 8080      # non-default port / host, like set-youtube-key
multichat fake --gap 0          # fire the events back-to-back (default gap: 450ms)
```

In the dev shell, `demoalerts [PORT]` wraps all of this into one command: it
boots a throwaway server on its own port (default 8090, loopback only, no
platform connections — your real server keeps running untouched), opens
`/alerts` in the browser, and replays the showcase on a loop until Ctrl-C. It
reuses the `alerts` block from `./settings.json` when one is configured, so it
previews _your_ theme (else the flagship company-memo look).

`multichat fake <kind>` injects a single representative event instead of the
full sequence — handy for previewing one alert (e.g. `fake follow` to see an
[alerts theme](../configuration.md#alert-themes) without waiting through the
showcase). `kind` is one of: `chat`, `action`, `cheer`, `sub`, `raid`, `follow`,
`superchat`, `supersticker`, `membership`, `system`. The showcase plays three
`sub` variants — a new Tier 1 sub, a Tier 3 resub, and a 5-sub gift — so the
company-memo hiring paperwork (title / renewal / referrals) can all be
previewed; `fake sub` injects just the first (the new Tier 1 sub).

Open the viewer (`/`), the OBS chat overlay (`/overlay`), or the alerts overlay
(`/alerts`) first so you can watch the events arrive — `/alerts` plays the
shoutout kinds (including the follow) as animated pop-ups, and
`/overlay?direction=up` shows the same stream stacking upward instead of
downward. The demo also flips two throwaway channels (`demo_twitch`, `@demo_yt`)
to `live` in the sidebar and, partway through (after the Twitch events, before
the YouTube ones), deletes one of the earlier messages so you can see the
moderation path.

Under the hood this POSTs each event to the loopback-only `POST /api/fake`
endpoint (see [HTTP & SSE API](../api.md#post-apifake)), which injects it
through the very same `Emitter` a real message takes — so what you see is
exactly what a real event would look like. The sequence and validation live in
`src/fake.ts`.

## Exercising go-live hints and `status`

`multichat status` works against any running server and is the quickest way to
see what the YouTube poller and EventSub are doing; `multichat live on|off`
sends a [go-live hint](../configuration.md#go-live-hints):

```bash
multichat status              # key source + fingerprint, quota, parked reasons, EventSub
multichat live on             # → "boost: checking now and every 20s for 5 min (boost 1/12 today)"
multichat live on             # → "coalesced: already checking every 20s for another 297s"
multichat live off            # → "verify: …" while a chat is attached, "idle: …" otherwise
curl -X POST http://127.0.0.1:8080/api/live \
  -d '{"event":"stream.started","ts":0,"data":{"streaming":true}}'   # the webhook shape
```

Each boost spends a little real quota (≈30 units) and counts against the 12 a
day, so don't loop it against a production key. The poll loop's reaction is
covered offline by the fake-clock scenarios in `tests/youtube_test.ts`; the
routes themselves (`src/server.ts`) are thin wrappers over `parseLiveSignalBody`
and `buildServerStatus`, which are unit-tested.

## Exercising the giveaway reel

With a giveaway enabled in `settings.json` (see
[Giveaway mode](../configuration.md#giveaway-mode)), open `/giveaway` on the
same machine as the server and drive it from the terminal instead of waiting for
real `!enter` chatter:

```bash
multichat giveaway demo         # inject sample entrants (+ follower progress) for the reel
multichat giveaway status       # entrant/queue/pool counts, follower progress, credits
multichat giveaway open         # accept entries
multichat giveaway draw         # pick + remove a winner (announced in chat if replies are on)
multichat giveaway winners      # the recorded winners; --csv for a mailing-list export
multichat giveaway reset        # clear the pool (keeps campaign + winners)
multichat giveaway campaign-reset --yes  # zero everything; archives the winners log
```

The quickest way to see the reveal is the **Demo** button on the `/giveaway`
page (or `multichat giveaway demo`), then **Draw winner** — the CS2-style case
reel plays with no live stream needed. Open `/giveaway?overlay` in another tab
to watch the same reel on the transparent OBS overlay. To preview **campaign
mode**, set a small split in a scratch settings.json (e.g.
`"firstN": 5,
"followerStep": 5, "milestoneDraws": 2`): demo's 16 entrants land
as 5 guaranteed + 11 pool, draws work through the queue first (the button reads
"Draw next pack"), and the follower bar shows simulated progress. Run
`campaign-reset` afterwards so demo entrants don't occupy real entry numbers.

Real entries only arrive from a viewer typing the command in the configured
channel's Twitch chat (the eligibility follow check needs the channel authorized
in `twitch.eventsub`), and real follower progress needs that same EventSub
connection. The reel, draws, winners log, open/close and persistence, though,
are all exercisable with the CLI (or the page's buttons) against any running
server. The pure pool/command/eligibility/campaign logic is covered in
`tests/giveaway_test.ts`.

## Exercising channel points

With `channelPoints` enabled (see
[Channel points](../configuration.md#channel-points)),
`multichat rewards
simulate` drives a synthetic `sim-<uuid>` redemption through
the real pipeline — ledger, `POST /effects` on the overlay, result polling,
fulfil/refund — without Twitch, so it works with no EventSub at all (and never
PATCHes Twitch):

```bash
multichat rewards simulate budget_cuts --user Nova   # queue one on the overlay
multichat rewards pending                            # watch it move: received → queued → resolved
multichat rewards refund sim-…                       # refund one (the effect is withdrawn)
multichat rewards status                             # overlay health, pause state, ledger counts
```

It needs a cobblemon-overlay with the effect routes on `overlayUrl`; with the
mod connected the effect really runs in the game (simulations are the streamer's
own tests). Real redemptions, `sync`, `pause`/`resume` on Twitch and the
reconcile pass need the channel's EventSub token carrying
`channel:manage:redemptions`; the Twitch side is covered offline only through
the pure builders and parsers in `tests/twitchauth_test.ts` and
`tests/channelpoints_test.ts`.

## Commit workflow

Commits are GPG-signed via the `gcommit` helper:

```bash
# 1. write the commit message to ./GIT_COMMIT_MSG
# 2. review and sign-commit it:
gcommit
```

`gcommit` prints `GIT_COMMIT_MSG`, prompts for confirmation, then runs
`git commit -S -F GIT_COMMIT_MSG`. `GIT_COMMIT_MSG` and the local `gcommit`
artifact are gitignored.

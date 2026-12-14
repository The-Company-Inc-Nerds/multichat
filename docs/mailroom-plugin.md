# Running as a mailroom plugin

[mailroom](https://github.com/CalamooseLabs/mailroom) is a streaming daemon with
a dashboard. It can run small servers beside itself as **plugins**: an operator
installs one on the dashboard, types its settings and secrets there, starts and
stops it there, and none of that needs a `nixos-rebuild`. multichat is one of
those plugins.

This page is for the operator of such a box. It says where the plugin comes
from, what each field of the install dialog becomes in multichat, and what is
different from running multichat through the [NixOS module](nixos.md). How the
dashboard itself works (install, update, roll back, remove, the states on a
plugin's card) is in mailroom's own `docs/PLUGINS.md`.

Nothing on this page is needed to run multichat by itself. The NixOS module and
a plain `deno task start` work as before.

## Where the plugin comes from

The plugin is not built in this repository. mailroom reads a list of plugins
from [antlers](https://github.com/CalamooseLabs/antlers) (the flake output
`mailroomPlugins`, kept in `flakes/mailroom-plugins/catalogue.nix` there). The
list names the package `mailroom-plugin-multichat`, which mailroom builds on the
box when the plugin is installed. That package holds a small entry point
(`flakes/mailroom-plugins/plugins/multichat.nix` in antlers) and this
repository's package as a pinned flake input.

To install it: open the _Plugins_ view of the dashboard, press _Fetch list_ (or
_Refresh list_), then _Install_ on the multichat card. A newer multichat reaches
the box when antlers moves its pin and the operator presses _Refresh list_ and
then _Update_.

The entry point does not run `bin/multichat`. It runs the same sources
(`share/multichat/main.ts`) with deno flags of its own, because a plugin's state
directory is wherever mailroom puts it and the hosts it talks to are settings
that change at run time. What it does before the server starts:

1. It writes a `settings.json` from the dialog's fields (the tables below).
2. It puts each secret that is set into the environment variable multichat reads
   it from.
3. It runs the [refresh-token seed step](nixos.md#twitch-eventsub-secrets) for
   the EventSub channel.
4. It sets `PORT` and `HOST` to what mailroom assigned and `STATE_DIRECTORY` to
   the plugin's data directory, and starts the server.

## Settings

The first view of the dialog holds the fields a first install needs. The fields
marked "advanced" are folded away under _Advanced_.

| Field in the dialog                           | Key                   | What it becomes in multichat                                                                                                                                   |
| --------------------------------------------- | --------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Twitch channels                               | `twitchChannels`      | `twitch.channels`. Each entry is trimmed, empty entries are dropped.                                                                                           |
| YouTube channels                              | `youtubeChannels`     | `youtube.channels`. An entry that starts with `@` becomes `{ "handle": … }`, any other entry `{ "channelId": … }`.                                             |
| Twitch client id                              | `twitchClientId`      | `twitch.eventsub.clientId`                                                                                                                                     |
| Twitch EventSub channel                       | `twitchLogin`         | `twitch.eventsub.channels[0].login`                                                                                                                            |
| Twitch broadcaster id                         | `twitchBroadcasterId` | `twitch.eventsub.channels[0].broadcasterId`. It also names the file the refresh token is kept in.                                                              |
| Who may press the giveaway buttons (advanced) | `controlAccess`       | `server.controlAccess`: `loopback` (the default), `lan` or `any`. See [Running the draw from another machine](nixos.md#running-the-draw-from-another-machine). |
| More settings (JSON) (advanced)               | `config`              | A JSON object that is merged over the settings the other fields produce. This is where everything else is configured, see below.                               |

`server.host` and `server.port` are not in the dialog. They are what mailroom
assigned: the plugin's port (8081 unless it was changed under _Advanced_), and
`127.0.0.1`, or `0.0.0.0` once _Let other devices on the network open it_ is on.
A `server.host` or `server.port` in `config` is overwritten.

### The `config` field

`config` takes the same structure as `settings.json`
([Configuration](configuration.md)). Use it for `alerts`, `giveaway`,
`integrations`, `channelPoints`, `youtube.dailyQuota`, `youtube.budgetHours` and
anything else the form has no field for. For example:

```json
{
  "giveaway": { "enabled": true, "channel": "yourchannel" },
  "integrations": {
    "subscribers": [
      {
        "name": "chat-cards",
        "adapter": "chat-cards",
        "baseUrl": "http://127.0.0.1:8787",
        "events": ["giveaway.turn.start"],
        "packSize": 5
      }
    ]
  }
}
```

The merge is key by key for objects. Anything that is not an object replaces
what the form produced: a `twitch.channels` list in `config` replaces the
_Twitch channels_ field, and `server.controlAccess` in `config` replaces the
_Who may press the giveaway buttons_ field.

Three kinds of keys are **not** read from `config`:

- **Keys that hold a secret.** `server.controlToken`, `youtube.apiKey`,
  `integrations.callbackToken`, the `token` of every entry in
  `integrations.subscribers`, and `channelPoints.overlayToken` are removed
  before the merge. The dashboard shows settings to everybody who may open it.
  Use the secrets below.
- **`twitch.eventsub`**, the whole block. See
  [EventSub](#eventsub-all-of-it-or-none-of-it).
- **`server.host` and `server.port`**, as said above.

## Secrets

Secrets are typed in the install dialog, or later under _Secrets_ on the
plugin's card. mailroom stores them on the box and hands them to the plugin at
each start. A secret that was saved takes effect at the plugin's next restart.

| Secret in the dialog                       | Key                    | What it becomes in multichat                                                                                                                                    |
| ------------------------------------------ | ---------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| YouTube API key                            | `youtube-api-key`      | `YOUTUBE_API_KEY`                                                                                                                                               |
| Twitch client secret                       | `twitch-client-secret` | `TWITCH_CLIENT_SECRET`                                                                                                                                          |
| Twitch refresh token (seed)                | `twitch-refresh-token` | The seed of the EventSub channel: installed as `twitch-refresh-<broadcaster id>` by the seed step, and handed over as `MULTICHAT_TWITCH_SEED_<broadcaster id>`. |
| Giveaway control token (advanced)          | `control-token`        | `MULTICHAT_CONTROL_TOKEN` (`server.controlToken`)                                                                                                               |
| Pack report token (advanced)               | `callback-token`       | `MULTICHAT_CALLBACK_TOKEN` (`integrations.callbackToken`)                                                                                                       |
| Cobblemon overlay effects token (advanced) | `effects-token`        | `MULTICHAT_EFFECTS_TOKEN` (`channelPoints.overlayToken`)                                                                                                        |
| chat-cards access token (advanced)         | `chat-cards-token`     | `MULTICHAT_INTEGRATION_TOKEN_CHAT_CARDS`: the outbound token of the integration subscriber that is named `chat-cards`.                                          |

A variable is set only when its secret is set. No secret is required: Twitch
chat works without any.

Three limits follow from that table:

- An integration subscriber can be given a token only when its `name` is
  `chat-cards`. A subscriber with another name runs without a token.
- A secret cannot be written inline, as `settings.json` and the NixOS module
  allow. The keys that would hold one are removed from `config`.
- A YouTube key set on the box with `multichat set-youtube-key` is kept in the
  plugin's data and is used before the `youtube-api-key` secret, as under the
  module
  ([Supplying the YouTube key at runtime](nixos.md#supplying-the-youtube-key-at-runtime)).
  Saving another key on the dashboard does not replace it. The one exception is
  described there: when Google refuses the key that was set on the box and the
  secret holds a different one, multichat switches to the secret's key and says
  so in its log.

### The refresh token

The `twitch-refresh-token` secret is the refresh token that `multichat login`
prints. It is only a seed, exactly as `refreshTokenFile` is under the module:
Twitch rotates the token, multichat keeps the current one in the plugin's data,
and an unchanged seed never replaces it. The rules are those of the
[table in the NixOS page](nixos.md#twitch-eventsub-secrets).

For a new scope (`user:write:chat`, `channel:manage:redemptions`): run
`multichat login` again, save the new refresh token as this secret, and restart
the plugin. The seed step sees that the seed changed and installs it.

## What is different from the NixOS module

### The state directory is mailroom's

Under the module the state is in `/var/lib/private/multichat`. A plugin's state
is in the data directory mailroom gives it:
`/var/lib/private/mailroom-plugins/multichat`. The files in it are the same: the
rotated Twitch tokens and their seed hashes, a YouTube key set at run time, the
quota ledger, the giveaway's pool, campaign, winners log, turns and plan, and
the channel-points ledger.

The settings and the secrets are not in that directory. mailroom keeps them
(`/var/lib/mailroom/plugins/multichat` by default), and the `settings.json` the
entry point writes is in a runtime directory that is gone when the plugin stops.
Editing that file changes nothing: it is written again at every start.

### EventSub: all of it, or none of it

Alerts, the follow check, chat replies and channel points need EventSub. The
three fields _Twitch client id_, _Twitch EventSub channel_ and _Twitch
broadcaster id_ belong together, and the secrets `twitch-client-secret` and
`twitch-refresh-token` belong to them. The plugin **refuses to start** when:

- one or two of the three fields are set;
- one or both of the two secrets are saved while the three fields are empty;
- the broadcaster id is not an id (1 to 64 letters, digits, `-` and `_`).

The card then reads _Failed_, with one line that names what is missing. A
multichat that came up with half of the set would answer its health check and
show no alert, with nothing on the dashboard to say why.

All three fields without the two secrets do start. multichat then logs that it
skips EventSub, as it does under the module.

**EventSub listens on one channel, the one the form names.** A `twitch.eventsub`
block in `config` is left out: not its client id, not its channels. A channel
from `config` could never be given a token, because its `refreshToken` is
removed with the other secrets and the one `twitch-refresh-token` secret is the
seed of the form's channel. The plugin's log says once per start that the block
was not used. More than one EventSub channel is not possible as a plugin. The
module has no such limit.

Features that need the channel's token therefore need the form's channel:
`giveaway.requireFollow`, `giveaway.followerStep`, `giveaway.replies` and
`channelPoints` only work for the channel named in _Twitch EventSub channel_.

One thing multichat can do and the plugin cannot: the channel's own sub and bits
badge art from the Twitch application's id and secret alone, with no EventSub
channel. As a plugin the client id is one of the three fields, so badge art
comes with the whole set or not at all.

### No options, no build-time checks

The module's assertions and warnings ([Validation](nixos.md#validation)) do not
run for a plugin. What the plugin checks at its start is the type of each form
field, that `config` is a JSON object, and the EventSub rules above. Everything
else in `config` reaches multichat unchecked, the way a hand-written
`settings.json` does. What multichat makes of it is in the plugin's log.

### Network and restarts

The entry point starts deno with an open `--allow-net`. A subscriber or an
overlay on another host therefore needs no `extraNetHosts`, which the module
derives for the packaged wrapper
([`--allow-net` and subscriber hosts](nixos.md#--allow-net-and-subscriber-hosts)).
mailroom's sandbox is the boundary for a plugin, not deno's host list.

mailroom's unit restarts a plugin that ended, with a back-off. A refusal to
start (the cases above) is not retried. The plugin starts again after a setting
or a secret was saved, or with _Restart_.

### Go-live hints

The plugin's manifest names `/api/live` as a target for mailroom's stream events
(`stream.started`, `stream.stopped`, `stream.state`). mailroom therefore tells
multichat when the stream starts and stops, with nothing to wire up. See
[Go-live hints](configuration.md#go-live-hints).

### The control CLI

The plugin package does not put a `multichat` command on the box. The CLI is
this repository's package (`bin/multichat`), so the host has to install that
package for it. It then talks to the plugin over loopback like to any other
multichat, with the plugin's port:

```bash
multichat status --port 8081
multichat giveaway status --port 8081
multichat rewards status --port 8081
multichat fake follow --port 8081
echo -n "$YT_KEY" | multichat set-youtube-key --port 8081
```

Without `--port` the CLI uses `$PORT`, or 8080.

`multichat login` works as always, on any machine with a browser. Pass the
Twitch application's id and secret as `--client-id` and `--client-secret`, or
let it ask for them: the plugin's `settings.json` is not there for it to read.
It prints an entry for `settings.json`. As a plugin, its `login` goes into
_Twitch EventSub channel_, its `broadcasterId` into _Twitch broadcaster id_, and
its `refreshToken` into the secret `twitch-refresh-token`.

The plugin's own output is in mailroom's journal namespace:

```bash
journalctl --namespace mailroom-plugins -u mailroom-plugin@multichat.service
```

## Overlays and pages

The manifest gives mailroom three OBS browser sources and two links. No token is
needed for any of them.

| Overlay name | Page                      | What it is                                                                 |
| ------------ | ------------------------- | -------------------------------------------------------------------------- |
| `chat`       | `/overlay?direction=down` | The transparent chat column                                                |
| `alerts`     | `/alerts`                 | The alert pop-ups                                                          |
| `giveaway`   | `/giveaway?overlay`       | The giveaway reel. It is added hidden: show it in a scene when it is used. |

The links on the plugin's card are _Chat_ (`/`) and _Giveaway control_
(`/giveaway`). Each overlay's size, position and scenes come from the manifest
in antlers, and an operator changes them in mailroom.

An overlay's name is what mailroom keeps an operator's position, size and
visibility under. The names do not change between versions of the plugin.

The plugin listens on loopback after an install, which is all OBS on the same
box needs. For the `/giveaway` control page on a phone, or the chat viewer on
another computer, turn on _Let other devices on the network open it_, have the
host's firewall open the port, and set _Who may press the giveaway buttons_ to
`lan` (with a `control-token` where the network is shared). mailroom's sign-in
gateway does not serve a plugin's pages, so from outside the LAN there is the
dashboard and nothing of multichat.

## Moving from the static service to the plugin

A host that runs multichat through the NixOS module can move to the plugin. The
move itself is neither in this repository nor in antlers. It is a step of the
host's configuration, which is the one place that holds both the static service
and mailroom.

On The Company's stream box (the `cala-m-os` configuration, whose dashboard is
`https://stream.thecompany.inc/`) the step is the option
`calamoose.mailroom.plugins.replaceStatic = [ "multichat" ]`. It does four
things:

- it switches the static unit off (`services.multichat.enable`, forced), so the
  unit and the plugin never hold the port and the Twitch refresh token at the
  same time;
- it **copies** the data directory `/var/lib/private/multichat` to
  `/var/lib/private/mailroom-plugins/multichat` before the plugin may start, and
  never changes the original, so the way back keeps its data;
- it keeps the host's OBS overlay entries under the same names, so nothing
  changes in OBS;
- it puts this repository's package on the box's `PATH`, so the `multichat`
  command is still there once the module is off.

The copy carries the rotated refresh token and the seed hash with it. When the
same refresh token is then saved as the `twitch-refresh-token` secret, the seed
step sees an unchanged seed and leaves the rotated token alone. The copy also
carries a YouTube key that was set with `multichat set-youtube-key`.

What the copy does not carry is the configuration. The plugin reads neither the
module's options nor its secret files. The settings have to be in the dialog
(`cala-m-os` fills them in from the host configuration, in
`modules/mailroom/plugin-defaults.nix`), and the secrets are typed on the
dashboard. The order to do it in, the checks after each step and the way back
are in the header of `hosts/broadcast/configuration.nix` in `cala-m-os`.

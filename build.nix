# Package derivation for multichat. Standalone-buildable:
#   nix-build build.nix            (uses the <nixpkgs> default below)
#   nix-build build.nix --arg pkgs 'import <nixpkgs> {}'
# Also imported by flake.nix (packages.default) and module.nix (the package default).
#
# What it installs:
#   bin/multichat                      the wrapper: deno with the permission flags below
#   share/multichat/main.ts, src/*.ts  the sources the wrapper runs
#   share/multichat/deno.json
#   share/multichat/twitch-seed.sh     ./twitch-seed.sh, unchanged
#   libexec/multichat/twitch-seed      runs that file with coreutils on PATH
#
# A launcher that is not the wrapper (antlers' mailroom plugin: it has a state
# directory and hosts of its own, so it runs deno on main.ts with its own
# flags) takes what it needs from `passthru` at the end of this file. Do not
# make it read the wrapper's text for that.
#
# `extraNetHosts` widens the wrapper's --allow-net allow-list. The outbound
# integration bus (settings.integrations.subscribers) and the channel-points
# overlay (settings.channelPoints.overlayUrl) fetch configured URLs, and Deno
# denies any host not listed here — so a subscriber or overlay on another machine
# needs its host added (the default loopback overlay is already covered).
# module.nix derives this from the configuration automatically; pass it by hand
# only when building the package yourself.
{ pkgs ? import <nixpkgs> { }, extraNetHosts ? [ ] }:
let
  netHosts = pkgs.lib.unique ([
    "irc-ws.chat.twitch.tv"
    "eventsub.wss.twitch.tv"
    "api.twitch.tv"
    "id.twitch.tv"
    "www.googleapis.com"
    "127.0.0.1"
    "0.0.0.0"
  ] ++ extraNetHosts);

  # Env allow-list. MULTICHAT_INTEGRATION_TOKEN_* is a prefix wildcard (Deno
  # supports a trailing "*"): the names are derived from subscriber names, so
  # they can't be enumerated at build time. See subscriberTokenEnvVar in
  # src/integrations.ts.
  envNames = [
    "YOUTUBE_API_KEY"
    "TWITCH_CLIENT_ID"
    "TWITCH_CLIENT_SECRET"
    "PORT"
    "HOST"
    "STATE_DIRECTORY"
    # State-dir fallback for a binary run outside systemd (see resolveStateDir).
    # Reading an unlisted name *throws* under Deno's allow-list, so these must be
    # here even though the packaged service always has STATE_DIRECTORY set.
    "MULTICHAT_STATE_DIR"
    "XDG_STATE_HOME"
    "HOME"
    "MULTICHAT_CONTROL_ACCESS"
    "MULTICHAT_CONTROL_TOKEN"
    "MULTICHAT_CALLBACK_TOKEN"
    "MULTICHAT_INTEGRATION_TOKEN_*"
    # Bearer for the cobblemon-overlay effect routes (channelPoints.overlayToken).
    "MULTICHAT_EFFECTS_TOKEN"
    # A channel's seed refresh token, one variable per broadcaster id (another
    # prefix wildcard). See twitchSeedEnvVar in src/twitchauth.ts.
    "MULTICHAT_TWITCH_SEED_*"
  ];

  # One version for the package and for GET /api/status: the app's own
  # constant. A miss fails the evaluation rather than letting the two drift.
  # Matched on its own line: builtins.match over the whole file would recurse
  # once per character.
  version =
    let
      line = pkgs.lib.findFirst (pkgs.lib.hasPrefix "export const VERSION = ")
        (throw "build.nix: src/status.ts no longer declares VERSION")
        (pkgs.lib.splitString "\n" (builtins.readFile ./src/status.ts));
    in
    builtins.head (builtins.match ''export const VERSION = "([^"]+)";'' line);
in
pkgs.stdenv.mkDerivation (finalAttrs: {
  pname = "multichat";
  inherit version;
  src = pkgs.lib.cleanSource ./.;
  nativeBuildInputs = [ pkgs.makeWrapper ];
  dontBuild = true;
  installPhase = ''
    runHook preInstall
    mkdir -p $out/share/multichat/src
    cp main.ts deno.json $out/share/multichat/
    # Ship every source module (glob, not an explicit list, so a newly added
    # module can't be silently omitted from the package). Tests live in tests/,
    # so src/*.ts is exactly the runtime set.
    cp src/*.ts $out/share/multichat/src/
    makeWrapper ${pkgs.deno}/bin/deno $out/bin/multichat \
      --add-flags "run --allow-net=${pkgs.lib.concatStringsSep "," netHosts} --allow-read --allow-write=/var/lib/multichat,/var/lib/private/multichat --allow-env=${pkgs.lib.concatStringsSep "," envNames} $out/share/multichat/main.ts"
    # The Twitch refresh-token seed step (./twitch-seed.sh has the rules and
    # the interface). The file is installed as it is, so that what runs here is
    # byte for byte what module.nix runs from the repository, and a launcher
    # beside it puts the programs the file needs (coreutils) on PATH, so that
    # the step also runs where no NixOS unit has set a PATH. It is in libexec,
    # not in bin: nothing an operator types. (Mode 0444 on purpose: the fixup
    # phase rewrites the "#!" line of every executable file, and this one must
    # stay as it is. The launcher names the shell itself.)
    install -Dm0444 twitch-seed.sh $out/share/multichat/twitch-seed.sh
    makeWrapper ${pkgs.runtimeShell} $out/libexec/multichat/twitch-seed \
      --add-flags $out/share/multichat/twitch-seed.sh \
      --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.coreutils ]}
    runHook postInstall
  '';

  # For a launcher that starts multichat without bin/multichat. Each of these
  # is something the wrapper above also holds; here it is an attribute, so
  # nobody has to parse the wrapper. The flake check `package-interface` holds
  # the two together.
  #
  # The wrapper's own text stays as it is all the same: antlers' mailroom
  # plugin, as it is today, reads the --allow-env list out of bin/multichat
  # (`grep -o -- '--allow-env=[^ ]*'`). Keep that flag one word in that form
  # until antlers reads `allowEnv` (CLAUDE.md, "What the mailroom plugin relies
  # on").
  passthru = {
    # The deno the wrapper runs, and the script it runs with it.
    inherit (pkgs) deno;
    mainScript = "${finalAttrs.finalPackage}/share/multichat/main.ts";
    # The wrapper's --allow-env and --allow-net lists, as lists. A name that
    # ends in "*" is deno's prefix wildcard. Deno throws when the app reads a
    # name that is not allowed, so a launcher passes allowEnv on whole.
    allowEnv = envNames;
    allowNet = netHosts;
    # The seed step, ready to run: `${multichat.twitchSeed} apply <seed-file>
    # <state-directory> <broadcaster-id>` prints the line to export, and
    # `env-name <broadcaster-id>` the variable's name.
    twitchSeed = "${finalAttrs.finalPackage}/libexec/multichat/twitch-seed";
  };
})

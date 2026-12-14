{
  description = "Multichat — combined Twitch and YouTube live chat viewer";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  # Thin orchestration only. The real definitions live in:
  #   build.nix   — the package derivation (standalone-buildable)
  #   shell.nix   — the dev shell + helper scripts
  #   module.nix  — the NixOS service module (portable, importable without this flake)
  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      # allowUnfree is scoped to the dev shell — its only unfree dependency is
      # pkgs.claude-code. The package itself needs only deno (MIT), so its build
      # (and downstream consumers of nixosModules.default) stays free of the flag.
      pkgsUnfree = import nixpkgs { inherit system; config.allowUnfree = true; };
    in
    {
      packages.${system}.default = import ./build.nix { inherit pkgs; };
      devShells.${system}.default = import ./shell.nix { pkgs = pkgsUnfree; };
      nixosModules.default = import ./module.nix;

      checks.${system} = {
        # Drives the integration bus end to end against a stand-in for chat-cards,
        # and the channel-points overlay leg against a stand-in for the
        # cobblemon-overlay's effect API. Three things can only break here, not in
        # the unit tests: deno's --allow-net allow-list (an unlisted subscriber or
        # overlay host is denied), its --allow-env allow-list (the token env vars
        # must be readable), and the LoadCredential path that keeps the tokens
        # out of the Nix store. It also exercises the routes the unit tests
        # never start a server for (the loopback-only go-live hint and status
        # report) and the state directory under the unit's real sandbox.
        #
        # It is also the one place where the Twitch refresh-token seed step
        # (twitch-seed.sh) runs where it runs in production: called by the
        # unit's start script, as the DynamicUser, under ProtectSystem=strict
        # and the system-call filter, with the PATH NixOS gives the unit and the
        # seed in a LoadCredential file. The EventSub channel "seeded" is there
        # for that alone; the end of the test script looks at what the step
        # left. (The twitch-seed checks below run every case of the step, but
        # outside a unit.)
        integrations = pkgs.testers.runNixOSTest {
          name = "multichat-integrations";
          nodes.machine = { pkgs, ... }: {
            imports = [ (import ./module.nix) ];

            # Hostnames, not 127.0.0.1: the wrapper's allow-net list is baked at
            # build time, so this passes only if module.nix really did derive the
            # hosts from baseUrl / overlayUrl and hand them to build.nix.
            networking.hosts."127.0.0.1" = [ "packsink" "fxsink" ];

            environment.etc."multichat-callback-token".text = "callback-secret";
            environment.etc."packsink-token".text = "outbound-secret";
            environment.etc."multichat-control-token".text = "control-secret";
            environment.etc."multichat-effects-token".text = "effects-secret";
            environment.etc."multichat-twitch-secret".text = "twitch-secret";
            environment.etc."multichat-refresh-seed".text = "refresh-seed-1\n";

            services.multichat = {
              enable = true;
              port = 8080;
              # Bound to every interface and drawable from the LAN behind a token:
              # the address policy is only observable off-loopback, which a VM with
              # its own eth0 address can actually exercise.
              host = "0.0.0.0";
              controlAccess = "lan";
              controlTokenFile = "/etc/multichat-control-token";
              twitch.channels = [ "demo" ];
              # A channel whose seed refresh token is a file, so that the start
              # script runs the seed step. It is not the giveaway's channel and
              # not the channel-points channel, and Twitch is not reachable from
              # the VM: nothing above the last block of the test script depends
              # on it.
              twitch.eventsub = {
                clientId = "client-id";
                clientSecretFile = "/etc/multichat-twitch-secret";
                channels = [{
                  login = "seeded";
                  broadcasterId = "4242";
                  refreshTokenFile = "/etc/multichat-refresh-seed";
                }];
              };
              giveaway = {
                enable = true;
                channel = "demo";
                requireFollow = false; # no EventSub in the test VM
                replies = false;
                timezone = "America/Denver";
                terms = { enable = true; version = "3"; url = "https://example.test/terms"; };
                disposition.enable = true;
              };
              integrations = {
                callbackTokenFile = "/etc/multichat-callback-token";
                subscribers = [{
                  name = "chat-cards";
                  adapter = "chat-cards";
                  baseUrl = "http://packsink:8787";
                  tokenFile = "/etc/packsink-token";
                  packSize = 5;
                }];
              };
              # No EventSub in the VM, so only `rewards simulate` can drive it —
              # which is exactly the overlay leg under test.
              channelPoints = {
                enable = true;
                channel = "demo";
                overlayUrl = "http://fxsink:8082";
                overlayTokenFile = "/etc/multichat-effects-token";
              };
            };

            # Stands in for the cobblemon-overlay effect API: records every POST
            # (enqueue / cancel), reports every effect it is asked about as
            # applied, and is always accepting.
            systemd.services.fxsink = {
              description = "cobblemon-overlay effects stand-in";
              wantedBy = [ "multi-user.target" ];
              before = [ "multichat.service" ];
              serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 ${
                pkgs.writeText "fxsink.py" ''
                  import http.server, json
                  from urllib.parse import urlparse, parse_qs

                  class Fx(http.server.BaseHTTPRequestHandler):
                      def reply(self, code, obj):
                          body = json.dumps(obj).encode()
                          self.send_response(code)
                          self.send_header("content-type", "application/json")
                          self.send_header("content-length", str(len(body)))
                          self.end_headers()
                          self.wfile.write(body)

                      def do_GET(self):
                          url = urlparse(self.path)
                          if url.path == "/effects/health":
                              return self.reply(200, {"ok": True, "enabled": True,
                                  "accepting": True, "lastPollAgoMs": 0,
                                  "ready": True, "open": 0, "pending": 0})
                          if url.path == "/effects":
                              ids = parse_qs(url.query).get("ids", [""])[0].split(",")
                              return self.reply(200, {"ok": True, "effects": [
                                  {"id": i, "status": "applied", "detail": "stand-in",
                                   "updatedAt": 0} for i in ids if i]})
                          self.reply(404, {"ok": False})

                      def do_POST(self):
                          n = int(self.headers.get("content-length") or 0)
                          body = json.loads(self.rfile.read(n) or b"null")
                          with open("/var/log/effects.jsonl", "a") as fh:
                              fh.write(json.dumps({
                                  "path": self.path,
                                  "auth": self.headers.get("authorization"),
                                  "body": body,
                              }) + "\n")
                          if self.path == "/effects":
                              return self.reply(202, {"ok": True, "status": "pending"})
                          self.reply(200, {"ok": True, "status": "canceled"})

                  http.server.HTTPServer(("0.0.0.0", 8082), Fx).serve_forever()
                ''
              }";
            };

            # Stands in for chat-cards: records every POST /api/pack it receives.
            systemd.services.packsink = {
              description = "chat-cards stand-in recording POST /api/pack";
              wantedBy = [ "multi-user.target" ];
              before = [ "multichat.service" ];
              serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 ${
                pkgs.writeText "packsink.py" ''
                  import http.server, json

                  class Sink(http.server.BaseHTTPRequestHandler):
                      def do_POST(self):
                          body = self.rfile.read(int(self.headers["content-length"]))
                          with open("/var/log/packs.jsonl", "a") as fh:
                              fh.write(json.dumps({
                                  "path": self.path,
                                  "auth": self.headers.get("authorization"),
                                  "body": json.loads(body),
                              }) + "\n")
                          self.send_response(200)
                          self.send_header("content-type", "application/json")
                          self.end_headers()
                          self.wfile.write(b'{"id": "pack-1"}')

                  http.server.HTTPServer(("0.0.0.0", 8787), Sink).serve_forever()
                ''
              }";
            };
          };

          testScript = ''
            import json

            machine.wait_for_unit("packsink.service")
            machine.wait_for_unit("fxsink.service")
            machine.wait_for_unit("multichat.service")
            machine.wait_for_open_port(8080)
            machine.wait_for_open_port(8787)
            machine.wait_for_open_port(8082)

            def giveaway(action):
                return machine.succeed(
                    "curl -sf -X POST http://127.0.0.1:8080/api/giveaway "
                    f"-H 'Content-Type: application/json' -d '{{\"action\": \"{action}\"}}'"
                )

            # No token may appear in the world-readable settings file.
            machine.fail("grep -rq callback-secret /nix/store/*-multichat-settings.json")
            machine.fail("grep -rq outbound-secret /nix/store/*-multichat-settings.json")
            machine.fail("grep -rq control-secret /nix/store/*-multichat-settings.json")
            machine.fail("grep -rq effects-secret /nix/store/*-multichat-settings.json")

            # The control policy, exercised from a non-loopback address (the VM's
            # own eth0). Loopback never needs the token; the LAN always does.
            lan = machine.succeed(
                "ip -4 -o addr show scope global | awk '{print $4}' "
                "| cut -d/ -f1 | head -n1"
            ).strip()
            assert lan and not lan.startswith("127."), lan

            def code(cmd):
                return machine.succeed(cmd + " -s -o /dev/null -w '%{http_code}'").strip()

            draw_body = "-H 'Content-Type: application/json' -d '{\"action\": \"status\"}'"
            assert code(
                f"curl -X POST http://{lan}:8080/api/giveaway {draw_body}"
            ) == "403", "a LAN caller with no token must be refused"
            assert code(
                f"curl -X POST http://{lan}:8080/api/giveaway {draw_body} "
                "-H 'Authorization: Bearer control-secret'"
            ) == "200", "a LAN caller with the token must be allowed"
            assert code(
                f"curl -X POST http://127.0.0.1:8080/api/giveaway {draw_body}"
            ) == "200", "loopback must never be asked for the token"

            # Opening the page with the token mints the cookie the buttons ride on.
            # Headers are checked here rather than piped into `grep -q`, which
            # exits on its first match and can fail curl's write (exit 23).
            def headers(path):
                return machine.succeed(
                    f"curl -s -D- -o /dev/null 'http://{lan}:8080{path}'"
                ).lower()

            assert "set-cookie: mc_control=" in headers(
                "/giveaway?token=control-secret"
            ), "the right ?token= must mint the control cookie"
            assert "set-cookie" not in headers(
                "/giveaway?token=wrong"
            ), "a wrong ?token= must not mint a cookie"

            # The other control endpoints stay loopback-only regardless.
            assert code(
                f"curl -X POST http://{lan}:8080/api/fake -d 'follow'"
            ) == "403", "/api/fake must not follow controlAccess"

            # So do the go-live hint (it spends YouTube quota) and the status
            # report (it describes the deployment); neither is for web pages.
            live_body = "-d '{\"state\": \"live\", \"source\": \"test\"}'"
            assert code(
                f"curl -X POST http://{lan}:8080/api/live {live_body} "
                "-H 'Authorization: Bearer control-secret'"
            ) == "403", "/api/live must stay loopback-only"
            assert code(
                f"curl http://{lan}:8080/api/status "
                "-H 'Authorization: Bearer control-secret'"
            ) == "403", "/api/status must stay loopback-only"
            assert code(
                f"curl -X POST http://127.0.0.1:8080/api/live {live_body} "
                "-H 'Origin: http://evil.test'"
            ) == "403", "/api/live must refuse a web page"
            assert code(
                "curl http://127.0.0.1:8080/api/status "
                "-H 'Origin: http://evil.test'"
            ) == "403", "/api/status must refuse a web page"

            # From loopback both answer, and the packaged CLI reaches them with
            # the wrapper's permission flags as they are. A webhook's
            # {event, ts, data} envelope is understood as it is; one about
            # something else is a 200, never an error to retry.
            status = json.loads(machine.succeed("curl -sf http://127.0.0.1:8080/api/status"))
            assert status["twitch"]["irc"][0]["name"] == "demo", status
            assert status["youtube"]["configured"] == 0, status
            hint = json.loads(machine.succeed(
                "curl -sf -X POST http://127.0.0.1:8080/api/live "
                "-d '{\"event\": \"stream.started\", \"ts\": 0, \"data\": {\"streaming\": true}}'"
            ))
            assert hint["ok"] and hint["state"] == "live", hint
            assert hint["effect"] == "unconfigured", hint  # no YouTube channels here
            other = json.loads(machine.succeed(
                "curl -sf -X POST http://127.0.0.1:8080/api/live "
                "-d '{\"event\": \"scene.changed\", \"ts\": 0, \"data\": {\"scene\": \"a\"}}'"
            ))
            assert other["effect"] == "ignored", other
            assert code(
                "curl -X POST http://127.0.0.1:8080/api/live -d 'not json'"
            ) == "400", "a malformed hint is a bad request"
            assert "unconfigured" in machine.succeed("multichat live on -p 8080")
            assert "Twitch chat" in machine.succeed("multichat status -p 8080")
            # Pointed at the wrong port — the effects stand-in answers any POST
            # with 200 — the CLI must not take that for multichat's answer: a
            # hook would report success for a hint that never arrived.
            assert "does not look like multichat" in machine.fail(
                "multichat live on -p 8082 2>&1"
            )

            # The gates the module emits conditionally: present and switched on,
            # with the operator's own values rather than the app's defaults.
            settings = json.loads(
                machine.succeed("cat /nix/store/*-multichat-settings.json")
            )["giveaway"]
            assert settings["timezone"] == "America/Denver", settings
            assert settings["terms"] == {
                "required": True,
                "command": "terms",
                "version": "3",
                "url": "https://example.test/terms",
            }, settings
            assert settings["disposition"]["enabled"] is True, settings
            assert settings["disposition"]["destroy"] == "destroy", settings

            # Outbound: a draw must open a pack in the subscriber.
            giveaway("open")
            giveaway("demo")
            drawn = json.loads(giveaway("draw"))
            assert drawn["winner"], drawn

            machine.wait_until_succeeds("test -s /var/log/packs.jsonl")
            pack = json.loads(machine.succeed("tail -n1 /var/log/packs.jsonl"))
            assert pack["path"] == "/api/pack", pack
            assert pack["body"]["winner"], pack
            assert pack["body"]["ref"], pack
            assert pack["body"]["size"] == 5, pack
            # The bearer proves tokenFile → LoadCredential → env → outbound header.
            assert pack["auth"] == "Bearer outbound-secret", pack

            # Inbound: /api/turn-report is gated on the callback token, even from
            # loopback, because callbackTokenFile is set.
            report = (
                '{"packId": "pack-1", "ref": "%s", "totalValue": 12.5, '
                '"cards": [{"name": "Pikachu", "value": 12.5}]}' % pack["body"]["ref"]
            )
            machine.succeed(
                "curl -s -o /dev/null -w '%{http_code}' -X POST "
                "http://127.0.0.1:8080/api/turn-report "
                "-H 'Authorization: Bearer wrong' "
                f"-d '{report}' | grep -q 403"
            )
            machine.succeed(
                "curl -sf -X POST http://127.0.0.1:8080/api/turn-report "
                "-H 'Authorization: Bearer callback-secret' "
                f"-d '{report}' | grep -q '\"ok\": *true'"
            )

            # Channel points: the block is emitted (enabled, catalogue left to
            # the built-in default) with the token blanked — it comes from the
            # credential instead.
            cp = json.loads(
                machine.succeed("cat /nix/store/*-multichat-settings.json")
            )["channelPoints"]
            assert cp["enabled"] is True, cp
            assert cp["overlayToken"] == "" and cp["rewards"] is None, cp

            # /api/rewards refunds points and fires effects in the streamer's
            # game: loopback-only, whatever controlAccess and the token say.
            assert code(
                f"curl -X POST http://{lan}:8080/api/rewards "
                "-d '{\"action\": \"status\"}' -H 'Authorization: Bearer control-secret'"
            ) == "403", "/api/rewards must stay loopback-only"

            # A simulated redemption runs the whole overlay leg: the effect is
            # delivered with the credential-staged bearer, and the stand-in's
            # "applied" result resolves the ledger entry.
            sim = json.loads(machine.succeed(
                "curl -sf -X POST http://127.0.0.1:8080/api/rewards "
                "-d '{\"action\": \"simulate\", \"key\": \"butterfingers\", \"user\": \"Nova\"}'"
            ))
            assert sim["ok"] and sim["entry"]["id"].startswith("sim-"), sim
            machine.wait_until_succeeds("grep -q '\"/effects\"' /var/log/effects.jsonl")
            fx = next(
                rec for rec in map(
                    json.loads,
                    machine.succeed("cat /var/log/effects.jsonl").splitlines(),
                )
                if rec["path"] == "/effects"
            )
            assert fx["auth"] == "Bearer effects-secret", fx
            assert fx["body"]["id"] == sim["entry"]["id"], fx
            assert fx["body"]["effect"] == "drop_held_item", fx
            assert fx["body"]["viewer"] == "Nova", fx
            machine.wait_until_succeeds(
                "curl -sf -X POST http://127.0.0.1:8080/api/rewards "
                "-d '{\"action\": \"status\"}' | grep -q '\"resolved\": *1'"
            )

            # State under the unit's sandbox (DynamicUser, ProtectSystem=strict):
            # what the giveaway holds survives a restart, and a pool file torn
            # behind the service's back is moved aside and reported — not read
            # as "empty" and overwritten by the next write.
            state_dir = "/var/lib/private/multichat"
            before = json.loads(giveaway("status"))["state"]["entrants"]
            assert before, "the demo entrants minus the winner"
            machine.succeed("systemctl restart multichat.service")
            machine.wait_for_open_port(8080)
            after = json.loads(giveaway("status"))["state"]["entrants"]
            assert after == before, (before, after)

            # The same goes for a file that is intact but not the service's to
            # read (a restore that got the mode wrong): left in place, the first
            # change would rename an empty ledger over it.
            machine.succeed("systemctl stop multichat.service")
            machine.succeed(
                f"printf '%s' '{{\"open\": true, \"entr' > {state_dir}/giveaway-pool"
            )
            turns = machine.succeed(f"cat {state_dir}/giveaway-turns")
            assert drawn["winner"]["login"] in turns, turns
            machine.succeed(f"chmod 000 {state_dir}/giveaway-turns")
            machine.succeed("systemctl start multichat.service")
            machine.wait_for_open_port(8080)
            assert json.loads(giveaway("status"))["state"]["entrants"] == []
            machine.succeed(f"ls {state_dir}/giveaway-pool.corrupt-*")
            assert machine.succeed(f"cat {state_dir}/giveaway-turns.corrupt-*") == turns
            journal = machine.succeed("journalctl -u multichat.service --no-pager")
            assert "EMPTY entrant pool" in journal
            assert "turn ledger" in journal and "could not be read" in journal
            # Every write went through a temp file; none is left behind.
            leftovers = machine.succeed(f"ls {state_dir}")
            assert ".tmp" not in leftovers, leftovers

            # ---- the seed step under the unit's sandbox ----
            # By now the unit has been started, restarted, stopped and started
            # again, each time through a start script that calls twitch-seed.sh
            # for the channel "seeded". The step ran as the unit's user with
            # the unit's PATH: the seed is installed (0600, the file byte for
            # byte), its hash is beside it, the app read it from there, and the
            # app's process holds the variable the script named.
            token = f"{state_dir}/twitch-refresh-4242"
            seed_hash = machine.succeed(
                "printf refresh-seed-1 | sha256sum | cut -d' ' -f1"
            ).strip()

            def eventsub_channel():
                channels = json.loads(
                    machine.succeed("multichat status --json -p 8080")
                )["twitch"]["eventsub"]["channels"]
                return channels[0] if channels else {}

            def token_source():
                # The app fills this in a moment after it starts to listen.
                for _ in range(30):
                    channel = eventsub_channel()
                    if channel.get("tokenSource"):
                        return channel["tokenSource"]
                    machine.sleep(1)
                raise Exception("the app never reported where its token is from")

            def handed_over():
                pid = machine.succeed(
                    "systemctl show -p MainPID --value multichat.service"
                ).strip()
                return machine.succeed(
                    f"tr '\\0' '\\n' < /proc/{pid}/environ "
                    "| grep '^MULTICHAT_TWITCH_SEED_' || true"
                ).strip()

            assert machine.succeed(f"cat {token}") == "refresh-seed-1\n"
            assert machine.succeed(f"stat -c %a {token} {token}.seed").split() == ["600", "600"]
            assert machine.succeed(f"cat {token}.seed").strip() == seed_hash
            assert eventsub_channel()["broadcasterId"] == "4242"
            assert token_source() == "persisted"
            assert handed_over() == "MULTICHAT_TWITCH_SEED_4242=refresh-seed-1"

            # The app rotated the token: at the next start the unchanged seed
            # leaves it alone.
            machine.succeed(f"echo rotated-1 > {token}")
            machine.succeed("systemctl restart multichat.service")
            machine.wait_for_open_port(8080)
            assert machine.succeed(f"cat {token}") == "rotated-1\n"
            assert token_source() == "persisted"

            # A power cut left the token file empty: seeded again.
            machine.succeed("systemctl stop multichat.service")
            machine.succeed(f": > {token}")
            machine.succeed("systemctl start multichat.service")
            machine.wait_for_open_port(8080)
            assert machine.succeed(f"cat {token}") == "refresh-seed-1\n"
            assert handed_over() == "MULTICHAT_TWITCH_SEED_4242=refresh-seed-1"
            assert ".new" not in machine.succeed(f"ls {state_dir}")
            # The step writes to stderr only when it could not write a file.
            assert "twitch-seed:" not in machine.succeed(
                "journalctl -u multichat.service --no-pager"
            ), "the seed step could not write into the state directory"
          '';
        };

        # When a channel's seed refresh token replaces the persisted one is
        # decided by the unit's start script (module.nix), in shell, where the
        # unit tests can't reach it. This runs the script the module really
        # renders — with a stand-in for the binary it execs — through every
        # case: first start, a rotated token, a state file emptied by a power
        # cut, a replaced seed, the first start of this logic over an existing
        # token, the same token saved again with other whitespace, and a blank
        # seed. No VM, so it also runs without KVM.
        #
        # The shell in question is twitch-seed.sh now, which the start script
        # calls for each channel. The cases below are the ones written for the
        # shell that used to be inline in module.nix, as they were; what was
        # added with the script follows them and is marked. twitch-seed-script,
        # the next check, runs the script by itself.
        twitch-seed =
          let
            # Records what the app would be handed as its seed fallback.
            stub = pkgs.writeShellScriptBin "multichat" ''
              printenv MULTICHAT_TWITCH_SEED_42 > "$STATE_DIRECTORY/exported" || true
            '';
            machine = nixpkgs.lib.nixosSystem {
              inherit system;
              modules = [
                (import ./module.nix)
                {
                  services.multichat = {
                    enable = true;
                    package = stub;
                    twitch.eventsub = {
                      clientId = "client-id";
                      clientSecretFile = "/unused/client-secret";
                      channels = [{
                        login = "demo";
                        broadcasterId = "42";
                        refreshTokenFile = "/unused/refresh-token";
                      }];
                    };
                  };
                }
              ];
            };
            start = machine.config.systemd.services.multichat.serviceConfig.ExecStart;

            # Added with twitch-seed.sh: the same unit for a channel whose id is
            # not all digits (the vector of tests/twitchauth_test.ts), so that
            # the id the module hands to the script, the two file names and the
            # variable's name are seen to agree for more than "42".
            oddStub = pkgs.writeShellScriptBin "multichat" ''
              printenv MULTICHAT_TWITCH_SEED_a_b_c > "$STATE_DIRECTORY/exported-odd" || true
            '';
            oddMachine = nixpkgs.lib.nixosSystem {
              inherit system;
              modules = [
                (import ./module.nix)
                {
                  services.multichat = {
                    enable = true;
                    package = oddStub;
                    twitch.eventsub = {
                      clientId = "client-id";
                      clientSecretFile = "/unused/client-secret";
                      channels = [{
                        login = "demo";
                        broadcasterId = "a-b..c";
                        refreshTokenFile = "/unused/refresh-token";
                      }];
                    };
                  };
                }
              ];
            };
            oddStart = oddMachine.config.systemd.services.multichat.serviceConfig.ExecStart;
          in
          pkgs.runCommand "multichat-twitch-seed" { } ''
            export CREDENTIALS_DIRECTORY=$PWD/credentials STATE_DIRECTORY=$PWD/state
            mkdir -p "$CREDENTIALS_DIRECTORY" "$STATE_DIRECTORY"
            echo client-secret > "$CREDENTIALS_DIRECTORY/twitch-client-secret"
            seed=$CREDENTIALS_DIRECTORY/twitch-refresh-42
            state=$STATE_DIRECTORY/twitch-refresh-42
            holds() {
              if [ "$(cat "$1")" != "$2" ]; then
                echo "FAIL ($3): $1 holds '$(cat "$1")', expected '$2'" >&2
                exit 1
              fi
            }

            # First start: seeded (0600), its hash recorded, the seed exported.
            echo SEED-1 > "$seed"
            ${start}
            holds "$state" SEED-1 "first start"
            [ "$(stat -c %a "$state")" = 600 ]
            [ -s "$state.seed" ]
            holds "$STATE_DIRECTORY/exported" SEED-1 "seed handed to the app"

            # The app rotated the token: an unchanged seed never overwrites it.
            echo ROTATED-1 > "$state"
            ${start}
            holds "$state" ROTATED-1 "unchanged seed"

            # A power cut left the state file empty: seeded again.
            : > "$state"
            ${start}
            holds "$state" SEED-1 "empty state file"

            # The seed was replaced (a re-login): it takes effect by itself —
            # once, not at every start after.
            echo ROTATED-2 > "$state"
            echo SEED-2 > "$seed"
            ${start}
            holds "$state" SEED-2 "replaced seed"
            echo ROTATED-3 > "$state"
            ${start}
            holds "$state" ROTATED-3 "replaced seed, second start"

            # The first start of this logic over an existing token (no hash
            # yet) only records the hash: it can't tell a replaced seed from a
            # rotated token, and must not overwrite one that works.
            rm "$state.seed"
            echo SEED-3 > "$seed"
            ${start}
            holds "$state" ROTATED-3 "existing token, no hash yet"
            [ -s "$state.seed" ]
            echo SEED-4 > "$seed"
            ${start}
            holds "$state" SEED-4 "the next replacement"

            # The same token saved again without its trailing newline, or
            # with more of them, is not a replacement.
            echo ROTATED-4 > "$state"
            printf 'SEED-4' > "$seed"
            ${start}
            holds "$state" ROTATED-4 "same seed, no trailing newline"
            printf 'SEED-4\r\n\n' > "$seed"
            ${start}
            holds "$state" ROTATED-4 "same seed, other whitespace"
            holds "$STATE_DIRECTORY/exported" SEED-4 "seed handed over trimmed"

            # A blank seed — a fetch that wrote an empty file, or a cleared
            # secret written as a lone newline — is ignored: not installed
            # over the working token, not exported, and not remembered as
            # "the seed".
            for blank in "" '\n' ' \n\n'; do
              printf "$blank" > "$seed"
              rm -f "$STATE_DIRECTORY/exported"
              ${start}
              holds "$state" ROTATED-4 "blank seed"
              [ ! -s "$STATE_DIRECTORY/exported" ]
            done
            echo SEED-4 > "$seed"
            ${start}
            holds "$state" ROTATED-4 "the same seed back after a blank one"

            # Nothing half-written is left beside the token.
            [ "$(ls "$STATE_DIRECTORY" | sort | tr '\n' ' ')" = "exported twitch-refresh-42 twitch-refresh-42.seed " ]

            # ---- added with twitch-seed.sh ----

            # The start script holds no copy of the step: it calls the
            # repository's twitch-seed.sh, whatever package it execs.
            grep -q -- '-twitch-seed.sh apply ' ${start}
            if grep -q -e sha256sum -e 'install -m' ${start}; then
              echo "FAIL: the start script carries seed logic of its own" >&2
              exit 1
            fi

            # The hash is the SHA-256 of the token without its white space,
            # and as private as the token whatever the caller's umask is (this
            # build's is 022; the unit's is 077).
            [ "$(cat "$state.seed")" = "$(printf 'SEED-4' | sha256sum | cut -d' ' -f1)" ]
            [ "$(stat -c %a "$state.seed")" = 600 ]

            # A token that is installed is the seed file byte for byte.
            : > "$state"
            printf 'SEED-5\n' > "$seed"
            ${start}
            cmp "$seed" "$state"

            # A channel whose id is not all digits: its files are named by
            # the id as it is, its variable by the id with every run of other
            # characters as one "_", and channel 42 is left alone.
            echo ODD-1 > "$CREDENTIALS_DIRECTORY/twitch-refresh-a-b..c"
            ${oddStart}
            holds "$STATE_DIRECTORY/twitch-refresh-a-b..c" ODD-1 "a second id"
            [ -s "$STATE_DIRECTORY/twitch-refresh-a-b..c.seed" ]
            holds "$STATE_DIRECTORY/exported-odd" ODD-1 "a second id, handed to the app"
            holds "$state" SEED-5 "a second id leaves the first alone"
            [ "$(ls "$STATE_DIRECTORY" | sort | tr '\n' ' ')" = "exported exported-odd twitch-refresh-42 twitch-refresh-42.seed twitch-refresh-a-b..c twitch-refresh-a-b..c.seed " ]
            touch $out
          '';

        # twitch-seed.sh by itself: no unit, no systemd, no multichat beside
        # it. Four things are held here.
        #   - The file the package installs is the repository's file, byte for
        #     byte, and the launcher in libexec runs that copy. So the unit
        #     (which takes the file from the repository) and a launcher outside
        #     the module (which takes it from the package) run the same step.
        #   - shellcheck passes on the script and on its test.
        #   - tests/twitch_seed_test.sh passes twice: against the repository's
        #     file run the way module.nix runs it, and against the installed
        #     launcher with NOTHING on PATH, which is what "runs outside a
        #     NixOS unit" means for a caller that has set no PATH.
        #   - The script and the app name things alike. The variable's name is
        #     derived in two places (twitchSeedEnvVar in src/twitchauth.ts, and
        #     env_name in the script) and the token file's name in two
        #     (twitchTokenStatePath in src/control.ts, and the script). deno
        #     prints what the app's own code gives for each id below, and the
        #     test compares the script with it. If they ever differ, the app
        #     never sees the seed, or never reads the token that was installed.
        twitch-seed-script =
          let
            package = self.packages.${system}.default;
            ids = [
              "42"
              "1477084215"
              "a-b..c"
              "A.b-C"
              "--x--"
              "abc_def"
              "a b"
              "9.9"
              ".."
              "ü"
              "日本"
              ""
              "x/y"
            ];
          in
          pkgs.runCommand "multichat-twitch-seed-script"
            {
              nativeBuildInputs = [ pkgs.deno pkgs.shellcheck-minimal ];
              ids = builtins.toJSON ids;
            } ''
            fail() { echo "FAIL: $*" >&2; exit 1; }
            script=${./twitch-seed.sh}
            cases=${./tests/twitch_seed_test.sh}
            installed=${package}/share/multichat/twitch-seed.sh
            launcher=${package.twitchSeed}

            cmp "$script" "$installed" \
              || fail "the package installs another twitch-seed.sh than the repository's"
            [ "$launcher" = ${package}/libexec/multichat/twitch-seed ] && [ -x "$launcher" ] \
              || fail "passthru.twitchSeed ($launcher) is not the launcher the package installs"
            grep -qF -- "$installed" "$launcher" \
              || fail "the launcher does not run the installed twitch-seed.sh"

            shellcheck --shell=bash "$script" "$cases"

            # What the app's own code gives for each id: the variable, and the
            # token file's name (nothing for an id the app keeps no file for).
            export HOME=$TMPDIR/home DENO_DIR=$TMPDIR/deno DENO_NO_UPDATE_CHECK=1
            mkdir -p "$HOME" "$DENO_DIR"
            (cd ${./src} && deno eval --no-config --no-lock --no-remote '
              import { twitchSeedEnvVar } from "./twitchauth.ts";
              import { twitchTokenStatePath } from "./control.ts";
              for (const id of JSON.parse(Deno.env.get("ids"))) {
                const path = twitchTokenStatePath("/S", id) ?? "/S/";
                console.log([id, twitchSeedEnvVar(id), path.slice(3)].join("\x1f"));
              }
            ') > vectors
            [ "$(wc -l < vectors)" = ${toString (builtins.length ids)} ] \
              || fail "deno did not print a line for every id"

            TWITCH_SEED_VECTORS=$PWD/vectors bash "$cases" ${pkgs.runtimeShell} "$script"
            TWITCH_SEED_VECTORS=$PWD/vectors bash "$cases" --bare-path "$launcher"

            # The file without the launcher, where coreutils is not on PATH:
            # it says what is missing and writes nothing. (This is the case
            # the launcher exists for.)
            mkdir empty-path state
            echo SEED-1 > seed
            status=0
            PATH=$PWD/empty-path ${pkgs.runtimeShell} "$script" apply seed state 42 > out 2> err || status=$?
            [ "$status" = 1 ] || fail "without coreutils the script ended with status $status, not 1"
            grep -q 'is not on PATH (apply needs coreutils)' err \
              || fail "without coreutils the script does not say what is missing: $(cat err)"
            [ ! -s out ] && [ -z "$(ls state)" ] || fail "without coreutils the script printed or wrote something"
            echo "ok   the installed file is the repository's, and without coreutils it says what is missing"
            touch $out
          '';

        # What a launcher that is not bin/multichat relies on (antlers' mailroom
        # plugin is one: CLAUDE.md, "What the mailroom plugin relies on"). Two
        # halves.
        #   - The passthru attributes of build.nix say what the wrapper holds:
        #     the --allow-env and --allow-net lists, the deno, the entry
        #     script. The two greps are how antlers' plugin reads the lists
        #     from the wrapper's text until it has moved to the attributes, so
        #     a wrapper that stops carrying them in that form fails here first.
        #   - multichat started from the attributes alone, the way such a
        #     launcher starts it: deno on mainScript with flags of its own, a
        #     state directory of its own in STATE_DIRECTORY, PORT and HOST over
        #     a settings file that says otherwise, the seed step through
        #     twitchSeed. The app must report the token the script installed as
        #     "persisted" (the script wrote the file the app reads) and, with
        #     that file gone, as "seed" (the script named the variable the app
        #     reads); the pages a plugin's overlays point at must answer; state
        #     must land in the directory it was given.
        # Loopback only. Twitch and YouTube are not reachable from the build:
        # the app retries in the background, and nothing here waits for them.
        package-interface =
          let
            package = self.packages.${system}.default;
          in
          pkgs.runCommand "multichat-package-interface"
            {
              nativeBuildInputs = [ pkgs.curl pkgs.jq ];
              allowEnv = pkgs.lib.concatStringsSep "," package.allowEnv;
              allowNet = pkgs.lib.concatStringsSep "," package.allowNet;
            } ''
            fail() { echo "FAIL: $*" >&2; exit 1; }
            wrapper=${package}/bin/multichat
            deno=${package.deno}/bin/deno
            main=${package.mainScript}
            seed=${package.twitchSeed}

            # ---- the attributes against the wrapper ----
            [ "$(grep -o -- '--allow-env=[^ ]*' "$wrapper" | head -n 1)" = "--allow-env=$allowEnv" ] \
              || fail "passthru.allowEnv is not the wrapper's --allow-env list"
            [ "$(grep -o -- '--allow-net=[^ ]*' "$wrapper" | head -n 1)" = "--allow-net=$allowNet" ] \
              || fail "passthru.allowNet is not the wrapper's --allow-net list"
            for name in PORT HOST STATE_DIRECTORY YOUTUBE_API_KEY TWITCH_CLIENT_SECRET \
              MULTICHAT_CONTROL_TOKEN MULTICHAT_CALLBACK_TOKEN MULTICHAT_EFFECTS_TOKEN \
              'MULTICHAT_INTEGRATION_TOKEN_*' 'MULTICHAT_TWITCH_SEED_*'; do
              case ",$allowEnv," in
                *",$name,"*) ;;
                *) fail "allowEnv no longer holds $name, which a launcher sets" ;;
              esac
            done
            grep -qF -- "$deno" "$wrapper" || fail "passthru.deno is not the deno the wrapper runs"
            [ "$main" = ${package}/share/multichat/main.ts ] && [ -f "$main" ] \
              || fail "passthru.mainScript ($main) is not the installed main.ts"
            grep -qF -- " $main" "$wrapper" || fail "passthru.mainScript is not the script the wrapper runs"
            [ -x "$seed" ] || fail "passthru.twitchSeed ($seed) is not an executable file"
            echo "ok   the passthru attributes are what the wrapper holds"

            # ---- a start from the attributes alone ----
            export HOME=$TMPDIR/home DENO_DIR=$TMPDIR/deno DENO_NO_UPDATE_CHECK=1
            mkdir -p "$HOME" "$DENO_DIR" state
            port="$("$deno" eval 'const l = Deno.listen({ hostname: "127.0.0.1", port: 0 }); console.log(l.addr.port); l.close();')"
            base=http://127.0.0.1:$port
            # Host and port in the file are wrong on purpose: PORT and HOST win.
            jq -n '{
              server: {host: "192.0.2.1", port: 1},
              twitch: {channels: [], eventsub: {clientId: "client-id", channels: [{login: "demo", broadcasterId: "42"}]}},
              youtube: {channels: [{channelId: "UCinterfacecheck"}]}
            }' > settings.json
            echo SEED-1 > seed-file

            pid=
            # start [drop]: the seed step, then the server. With "drop" the
            # token file is removed between the two, so the variable is the
            # only place the app can have the seed from.
            start() {
              local line
              line="$("$seed" apply "$PWD/seed-file" "$PWD/state" 42)"
              [ "$line" = MULTICHAT_TWITCH_SEED_42=SEED-1 ] || fail "the seed step printed something else than the line to export"
              if [ "''${1:-}" = drop ]; then rm state/twitch-refresh-42; fi
              (
                export "$line"
                export PORT="$port" HOST=127.0.0.1 STATE_DIRECTORY="$PWD/state" TWITCH_CLIENT_SECRET=client-secret
                exec "$deno" run --no-remote --no-prompt --no-config --no-lock \
                  --allow-net --allow-read "--allow-write=$PWD/state" "--allow-env=$allowEnv" \
                  "$main" settings.json
              ) > log 2>&1 &
              pid=$!
              for _ in $(seq 1 300); do
                if curl --silent --fail --output status.json "$base/api/status"; then return 0; fi
                kill -0 "$pid" 2>/dev/null || break
                sleep 0.2
              done
              cat log >&2
              fail "the server did not answer $base/api/status"
            }
            stop() {
              kill "$pid"
              wait "$pid" || true
            }
            # status <jq arguments>: what /api/status says, asked again for up to
            # 10 s. The app fills in a channel's token a moment after it starts
            # to listen.
            status() {
              for _ in $(seq 1 50); do
                curl --silent --fail --output status.json "$base/api/status" || true
                if jq -e "$@" status.json > /dev/null 2>&1; then return 0; fi
                sleep 0.2
              done
              cat status.json >&2
              fail "/api/status is not as expected: $*"
            }

            start
            status --arg version ${package.version} '.version == $version'
            status '.twitch.eventsub.state == "on"
              and (.twitch.eventsub.channels[0] | .broadcasterId == "42" and .tokenSource == "persisted")'
            curl --silent --dump-header headers --output /dev/null "$base/api/status"
            grep -qi '^x-multichat:' headers || fail "/api/status carries no X-Multichat header"
            # The pages a plugin's overlays and links point at, with no token.
            for path in / '/overlay?direction=down' /alerts '/giveaway?overlay' /giveaway; do
              code="$(curl --silent --output /dev/null --write-out '%{http_code}' "$base$path")"
              [ "$code" = 200 ] || fail "GET $path answered $code"
            done
            # State lands in the directory the launcher named, private.
            curl --silent --fail --output /dev/null -X POST --data 'interface-check-key' "$base/api/youtube-key" \
              || fail "POST /api/youtube-key failed"
            [ "$(cat state/youtube-api-key)" = interface-check-key ] || fail "the key was not written into STATE_DIRECTORY"
            [ "$(stat -c %a state/youtube-api-key)" = 600 ] || fail "the key file is not 0600"
            stop
            echo "ok   started from the attributes: the token the seed step installed is the one the app reads, the pages answer, state is written"

            start drop
            status '.twitch.eventsub.channels[0].tokenSource == "seed"'
            status '.youtube.key.source == "persisted"'
            stop
            echo "ok   without the token file the app starts from the variable the seed step named"
            touch $out
          '';
      };
    };
}

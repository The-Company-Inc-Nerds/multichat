# Documentation

| Doc                                         | Contents                                                                                                                                          |
| ------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| [Installation & Setup](install.md)          | Dev environment, running, building a binary, installing                                                                                           |
| [Configuration](configuration.md)           | `settings.json` reference, channels, env vars, YouTube API key, go-live hints, `multichat status`, Twitch EventSub alerts, giveaway, integrations |
| [Chat Features](features.md)                | Per-platform rendering: badges, emotes, events, alerts overlay, deletions, the channel panel                                                      |
| [HTTP & SSE API](api.md)                    | The `/`, `/overlay`, `/alerts`, `/giveaway`, `/events` endpoints, `/api/turn-report`, `/api/live`, `/api/status`, and the `ServerEvent` shapes    |
| [NixOS Module](nixos.md)                    | Module options and secrets management                                                                                                             |
| [mailroom plugin](mailroom-plugin.md)       | Running as a plugin of mailroom: the install dialog's settings and secrets, what differs from the NixOS module, the overlays, moving over         |
| [Architecture](development/architecture.md) | Module layout, data flow, design notes                                                                                                            |
| [Testing](development/testing.md)           | Running checks and tests, commit workflow                                                                                                         |

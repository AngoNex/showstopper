# ShowStopper

A script designed to validate players for participation in a Steam group.

## Usage ( Console Variable )

```lua
showstopper_url "https://raw.githubusercontent.com/The-Alium/satellite/refs/heads/main/members.json"
```

If the list cannot be loaded, the request is repeated every 30 seconds and when a player connects.
The last received list is kept in `data/showstopper.json` and is used while the url is not available.
Without any list players are asked to try again in a minute.

The list also loads on an empty hibernating server, but failed requests are repeated there only when a player connects, unless `sv_hibernate_think` is `1`.

## Server Console Commands

- `showstopper_status` prints how many members are loaded, from where, and the last error.
- `showstopper_update` loads the list again.

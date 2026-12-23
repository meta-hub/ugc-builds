# Saved builds

A mod for gta6-ugc-mp servers. A player driving a modded car opens the menu
(`/builds`, or F5), names the car and saves it: its model and every part
(paint, wheels, body and the rest). Everyone on the server can search the
builds, filter them by kind and by whose they are, sort them, page through
them, and spawn a copy with themselves at the wheel.

- Only the player who saved a build can delete it, and staff who hold
  `builds.admin`.
- Builds are kept in the server's storage (`resource-data/builds/`), one record
  each, with an index of ids. A build's code is a hash of who saved it and the
  car's look; it can be searched for.
- `config.lua` has the key, how many builds one player may keep (50) and the
  page size.
- Needs the Vehicles mod (`meta-hub/ugc-vehicles`) for names and kinds.

Trailers, and what rides on them, are not saved yet: `readAttached` and
`spawnAttached` in `client.lua` are empty until attachment sync is done, and a
build's `attached` list stays empty.

`lua tests/server.lua .` runs the server half against a fake host (any Lua 5.4).

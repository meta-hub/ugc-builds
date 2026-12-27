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

**Trailer sets.** A build also keeps what the car tows and what is strapped
on: a trailer (and trailers behind it, 3 deep), bikes on a trailer's slots,
a car on a car trailer, a kayak on the car's roof rack (the Kayaks mod), up to 8 vehicles in all. The save bar has a tick box
for each, so a set can be saved without some of them, or without the car
(the trailer then spawns on its own, ready to hook on). Spawning puts the
trailer straight behind the car and hooks it on, and fixes each vehicle where
it was. Each attached vehicle is a record of its own (`build_<id>_<n>`).

Spawning another build removes the last one, but not what was taken away
from it: a vehicle somebody drives, or one fixed to something outside the
set, such as a kayak on a player's shoulder or loaded on another car.

Spawned sets are shared by gta6-ugc-mp's attachment sync, as hand-made ones
are. A vehicle a resource fixes has no E prompt, so core lets go of it when
someone sits on it, the spawner included: that needs a client with N297
(gta6-ugc-mp #305). A trailer set spawned without its car isn't shared until
a car hooks it on.

`lua tests/server.lua .` runs the server half against a fake host, and
`lua tests/client.lua .` the client half against a fake game (any Lua 5.4).

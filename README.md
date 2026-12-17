# Hunters & Seekers (hns) for Warfork

A round-based hide-and-seek gametype, in the spirit of OpenHNS on CS 1.6, built
on Warfork's AngelScript gametype system. Version 2.0 is rebuilt on the basis of
[jazcash's JCA](https://github.com/jazcash/jca): skill ratings, rating-based
hunter selection, JCA-style scoreboard stats and the surrounding server
systems, with all HNS gameplay kept.

**JAEGERS** hunt, **GEISELN** hide. The seekers get a melee-only gunblade that
kills in one hit; the hiders get nothing and win simply by surviving.

```
HNS/
├── README.md
├── hns.pk3                ← gametype package: drop into basewf/
├── hns_mapvote_v1.pk3     ← end-of-game map vote UI page (pure-listed when present)
├── hns_levelshots_v1.pk3  ← map pictures for the vote page, from JCA's levelshots (~6.5 MB)
├── ui/
│   └── hns_mapvote_v1.rml ← source of the map vote page in hns_mapvote_v1.pk3
└── gametype/              ← the pure gametype source (hns.pk3 unpacked, plus the cfg)
    ├── progs/gametypes/hns.gt
    ├── progs/gametypes/hns.gtd
    ├── progs/gametypes/hns/{main,utils,ratings,stats,player,map-sounds,
    │                        telefrag-revive,handicap-block,tips,welcome,media,
    │                        round,map-vote,gt-callins}.as
    └── configs/server/gametypes/hns.cfg
```

The gametype is **AngelScript, all plain game logic** — rounds, win conditions,
loadouts, damage rules, HUD, callvotes, sounds, ratings, map vote. **Zero engine
modifications.** It runs on a completely stock Warfork server.

## Requirements

**Stock Warfork.** The script only uses the stock AngelScript API, so it loads
and plays on an unpatched server — roles, rounds, one-hit knife, the callvotes,
a working TAB scoreboard and **no weapon/item spawns** all work without
touching the engine.

## Install

```sh
# 1. gametype + map vote assets (paks go into basewf)
cp hns.pk3 hns_mapvote_v1.pk3 hns_levelshots_v1.pk3   <warfork>/basewf/

# 2. server config for the gametype (executed every time hns starts)
mkdir -p                       <warfork>/basewf/configs/server/gametypes
cp gametype/configs/server/gametypes/hns.cfg \
                               <warfork>/basewf/configs/server/gametypes/

# 3. run it
./wf_server.x86_64 +set dedicated 1 +set g_gametype hns \
                   +set g_maplist wfdm1 +map wfdm1
```

On startup the console prints one line that proves the gametype actually
loaded (a failed load leaves the server running as plain deathmatch):

```
Gametype 'Hunters & Seekers' initialized: item spawns disabled, 1 seekers, 150s rounds, auto teams on
```

`gametype/` is the same content as `hns.pk3` in source form — pack it with any
zip tool (`cd gametype && zip -r ../hns.pk3 progs`) if you edit the script.
`hns_mapvote_v1.pk3` is built from `ui/hns_mapvote_v1.rml` (one file at
`ui/porkui/hns_mapvote_v1.rml`); `hns_levelshots_v1.pk3` holds
`gfx/hns_levelshots/<map>.jpg` plus the probe
`gfx/hns_levelshots/hns_levelshots_v1.txt`.

The two map vote asset paks are **optional**: without `hns_mapvote_v1.pk3` the
vote falls back to Warfork's stock custom menu with plain stacked map names,
and without `hns_levelshots_v1.pk3` the custom page shows the "unknown map"
placeholder for maps it has no picture for. With both installed, clients get
the JCA-style picture page and download the paks through the server's pure list
when they connect.

**Maps:** Warfork/qfusion BSP maps only (they need an `info_player_deathmatch`
spawn entity). GoldSrc maps (CS 1.6 `.bsp`) cannot be loaded by this engine.

## How it plays

| | JAEGERS (`TEAM_ALPHA`, seekers) | GEISELN (`TEAM_BETA`, hiders) |
|---|---|---|
| Count | `hns_seekers` (1–4), picked each round | everyone else, at least 1 |
| Loadout | gunblade, **melee only** (0 ammo ⇒ no ranged shot) | nothing |
| Durability | full health (100), overshoot clamped | 50 / 50 health |
| Damage dealt | real | neutralised (knockback kept) |
| How they win | knife **every** hider | survive the round timer |

* One-hit kill: gunblade weak melee is exactly 50 damage, hiders have 50 health.
* Round timer: `hns_match_time` seconds (default **150** = 2:30).
* A round win scores a point; first team to `g_scorelimit` (5) wins the match.
* Suicide/`kill` is denied during rounds.
* Hiders spawn on a random spawn point, hunters on the furthest one. During the
  7 second preround hiders scatter while hunters are held back (very slow, no
  jumping/dashing/walljumping); then "FIGHT!" releases them and the round clock
  starts.
* **GEISELN beacon:** every living hider pings the stock 25-health pickup
  sound at their position every 10 seconds — hunters can track them by ear,
  hiders can't stand still. It's a stock game sound precached by name, so
  every client hears it (nothing custom is packed in the pk3). The first
  pulse lands 10 s after FIGHT, so hiders get a grace period to scatter;
  dead/ghosting hiders stay silent. Toggle it any time with the
  `hns_beacon` callvote. The stock sound API has no volume parameter, so it
  plays at normal volume.
* No weapon, ammo, armour, health or powerup ever spawns (all four item masks
  are 0), and dropped/ground weapons cannot be picked up.

## Auto teams and skill rating (from JCA)

### Auto teams / who hunts

With `hns_auto_teams 1` (default, **auto teams**), every player on a playing
team is re-assigned each round at PREROUND:

* The script picks exactly `hns_seekers` hunters on a **rotation quota**:
  players who have hunted least this match are eligible first and the choice
  among them is random (if fewer than the needed number are in that tier, the
  next tier fills the rest). Everyone else hides. Every regular player
  therefore gets hunter rounds, so the rating measures everyone instead of
  the highest-rated player hunting every round.
* Each player is told their role in chat, and the predicted win chance from
  the ratings is still announced like JCA ("GEISELN is 93% favoured" / "Teams
  are evenly matched") — with 1 hunter vs many hiders the hiders are usually
  heavily favoured. It is informational; it no longer chooses the hunter.
* `join` is handled by the script: spectators type `join` (or `join jaegers` /
  `join geiseln`) and join the player pool; the next PREROUND assigns their
  role. `join spec` (or the stock `spec` command) spectates. Joining mid-round
  spawns you at the start of the next round. During warmup/countdown teams are
  split by rating so warmup fights work.

`callvote hns_auto_teams 0` disables auto teams and **turns off rating
updates with it**:

* Players pick teams themselves: `join jaegers` (hunter), `join geiseln`
  (hider), `join spec`; a plain `join` goes to the smaller side and `join
  <team>` switches sides. The script does not move anyone between teams.
* Rounds played with auto teams off are not rated (end-of-round chat says
  "no change, auto teams off").
* `hns_seekers` only applies while auto teams is on; with it off, whoever is on
  JAEGERS hunts. A round with no hunters or no hiders is a draw ("No
  contest!").

### Skill rating

Ratings are an adaptation of JCA's OpenSkill (Weng-Lin Bradley-Terry) system
to HNS's asymmetric roles:

* **Two ratings per player**, each with its own `mu` and `sigma`:
  * **Hunter** — updated only in rounds the player hunts (on JAEGERS);
  * **Hider** — updated only in rounds the player hides (on GEISELN).
  Team strength is the sum of the players' role ratings: the hunters' Hunter
  ratings against the hiders' Hider ratings (so 1 hunter vs 5 hiders and 2
  hunters vs 3 hiders are compared as two teams, like JCA's uneven rounds).
  Hunter rotation means every player gets both hunter and hider rounds, so
  both ratings get measured.
* Rated rounds need **auto teams on**, **no bots**, both sides present, and **at
  least 3 players in total** (e.g. 1 hunter + 2 hiders). 1v1/1v2 rounds don't
  change ratings. Players without a Steam ID aren't rated and count as average
  players when working out team strength (the scoreboard shows `-` for them).
* **Win/loss is the OpenSkill score** (winner `1.0`, loser `0.0`, draw `0.5`),
  so the predicted win chance stays a real win probability.
* **Dominance margin scales the rating move**: the round's hunters' dominance
  score `d` (fast wipe -> close to `1.0`, last-second knife -> `0.75`; hiders
  surviving in numbers -> close to `0.0`, a lone survivor -> `0.25`) gives a
  multiplier `1 + 0.3 * |2*d - 1|` on the mu change of the rating being
  updated: a dominant win moves ratings more than a narrow one, without
  skewing the prediction.
* **Individual hider survival adjustment**: after the team update, each hider
  gets a small personal correction to their Hider rating:
  * personal score = `1.0` if they survive to the timer, or `0.5 * fraction
    of the round survived` if they are caught;
  * expected score = `sigmoid( 0.6 + (mu_hider - mu_hunter) / 12 )`, where
    `mu_hider` is their own Hider rating and `mu_hunter` is the average of the
    hunters' Hunter ratings;
  * `mu += 0.25 * (personal - expected)`.
  This lets good hiders separate from weak hiders even though the team result
  is shared (with several hunters, `mu_hunter` is their average).
* As in JCA, each round moves ratings at half strength (`RATING_UPDATE_WEIGHT
  = 0.5`), with a little added uncertainty per round (`tau`) so ratings never
  freeze. A heavy favourite winning still rates, just by very little; an
  upset is worth a lot.
* The scoreboard shows both ratings: **Hunt** is Hunter ELO, **Hide** is Hider
  ELO. Each is the conservative estimate `mu - 3*sigma` relative to that
  role's average, shifted so new players show `0` and scaled by 4.
* After each rated round every rated participant sees their role's change in
  the console, e.g. `Hunter: 34 (+0.5)` or `Hider: 12 (+0.2)` (one decimal).
  Unrated rounds explain why instead, e.g. `Hider: 0 (no change, needs 3+
  players)`.
* Ratings persist in `ratings/hns2.txt` in the server's write directory (e.g.
  `~/.local/share/warfork-2.1/basewf/`), one line per player:
  `<steam_id> <muH> <sigmaH> <roundsH> <muD> <sigmaD> <roundsD> <name>`.
  The old single-rating `ratings/hns.txt` from the previous build is no longer
  read; delete it if you want to tidy up.
* Players who leave mid-round still count as having played the round.

### Scoreboard

TAB scoreboard columns: **AVATAR Name Clan K D Surv Hunt Hide Ping R**.

| column | meaning |
|---|---|
| K | kills — hiders knifed while hunting |
| D | deaths during rounds |
| Surv | rounds survived to the timer as a hider when GEISELN win the round |
| Hunt | Hunter ELO rating (`-` if no Steam ID) |
| Hide | Hider ELO rating (`-` if no Steam ID) |
| Ping | player ping |
| R | ready flag |

The stats are tracked by the script, so they survive the engine's stat wipe on
every hunter/hider role change. The team header still shows round wins. The K /
D / Surv columns are kept to single short labels so the table fits without
clipping.

## Map vote (from JCA)

When a match ends (the winning team reaches `g_scorelimit`, or `callvote map`
forces a map change), the screen behaves like JCA's end-of-game map vote:

* After the final scoreboard has been up for `hns_mapvote_delay` seconds (5),
  three random maps from `g_maplist` — never the current map — are offered to
  everyone on the server, spectators included. Entries that aren't installed
  are skipped. If `g_maplist` has fewer than 2 other installed maps (common on
  a local host), every installed map is used as the pool instead. The shipped
  `hns.cfg` rotation is a set of maps covered by `hns_levelshots_v1.pk3`, so
  the default vote shows pictures; point `g_maplist` at your own rotation
  freely.
* With `hns_mapvote_v1.pk3` installed, each voter gets the picture menu: a
  panel with three map cards (levelshot, map name, live vote bar and count).
  Clicking a card casts `mapvote <n>` (click another to change your vote); the
  page stays open until Esc or the map change. Votes are secret — only totals
  are shown, and the page tells only you which map you picked.
* Without the page pak (or with `hns_mapvote_page 0`) the same vote uses the
  stock custom menu (`mecu`) with plain stacked map names.
* You can also type `mapvote 1`, `mapvote 2` or `mapvote 3` in the console;
  `mapvote` alone reopens the menu while the vote is open, and Enter/T/Y work
  for chat from the picture page.
* The vote closes once everyone has voted or `hns_mapvote_time` (15 s) passes.
  The most votes wins; a tie (including no votes) picks one of the tied maps at
  random. The result is announced in chat and centre-print ("Next map: ...")
  and the map loads 2 seconds later.
* `hns_mapvote 0` turns the vote off (the engine's normal rotation/exit runs).
  `callvote map <name>` is handled by the script: it ends the current match if
  one is running, skips the vote for that map change, and loads the chosen map
  after the result message. The engine's other callvotes (`nextmap`, etc.) still
  work; a match ended by them gets the map vote too.

**Seeing it quickly when testing alone:** the vote only appears at the end of a
match, not between rounds (going to spectator doesn't end the match). Use
`g_scorelimit 1` before hosting, or pass `callvote map <map>` / `callvote
nextmap` to reach POSTMATCH immediately.

## Features carried over from JCA

* Skill ratings, rating-based hunter selection, win-chance announcements,
  scoreboard stats.
* End-of-game map vote with its own picture menu, live bars and forced
  `callvote map` handling (asset paks optional; stock-menu fallback).
* Warmup tips (one per game, HNS-specific) and a welcome message on entering
  the game.
* Map-sound removal: `target_speaker` entities and spawn-time looping sounds
  are stripped so the map is quiet for footsteps and the beacon (map music via
  worldspawn is not removable from script).
* Telefrag revive: anyone telefragged within 0.5 s of a PREROUND starting
  (players spawn on team anchors) is respawned next frame, up to 3 times per
  player per round.
* Handicap block: players with `handicap` set (which would break the hunter's
  one-hit knife) are moved to spectator until they set `handicap 0`.

**Not ported from JCA** (not needed for HNS): auto team balancing / auto team
assignment / team caps / join queue, assists, MVP, vamp, anon, country flags,
Hall of Fame, live scoreboard, camera, replay marks, client settings, server
title, console-say, empty-map reset, ping limit, spectator vote filter, the
stats JSON event log and the CA 1v1 timelimit/awards.

## Configuration

Executed from `configs/server/gametypes/hns.cfg`:

| cvar | default | meaning |
|------|---------|---------|
| `hns_match_time` | `150` | seconds the hiders must survive |
| `hns_seekers` | `1` | number of hunters, 1–4 (auto teams only) |
| `hns_auto_teams` | `1` | 1 = hunters picked by rating, rounds rated; 0 = manual teams, unrated |
| `hns_powered_hiders` | `0` | 1 = hiders get a gunblade that only boosts (no damage) |
| `hns_beacon` | `1` | 1 = GEISELN position ping on (25-health pickup sound every 10 s), 0 = silent |
| `hns_clip_teammates` | `0` | reserved: same-team pass-through (no effect on stock) |
| `hns_clip_teams` | `1` | reserved: opposing-team collision (no effect on stock) |
| `hns_mapvote` | `1` | 1 = end-of-game map vote offering 3 random maps, 0 = off |
| `hns_mapvote_time` | `15` | seconds the map vote stays open |
| `hns_mapvote_delay` | `5` | seconds of final scoreboard before the vote page/menu |
| `hns_mapvote_page` | `1` | 1 = custom picture page when its pak is installed, 0 = stock menu forced |

The two `hns_clip_*` cvars and their callvotes are harmless on a stock server:
nothing in the stock engine reads them, so they are accepted and ignored (they
publish `CS_HNS_PLAYERCLIP` for builds that support pair clipping).

The gameplay ones are also **callvotes** (`hns_match_time`, `hns_seekers`,
`hns_auto_teams`, `hns_powered_hiders`, `hns_beacon`, `hns_clip_teammates`,
`hns_clip_teams`), validated in `GT_Command` via `callvotevalidate` /
`callvotepassed`. Illegal values are rejected with a message instead of
applying. The map vote cvars are config/rcon only, except for the script's
`mapvote` client command.

> Voting must come from a connected client — the server console has no
> `callvote` command (`Unknown command "callvote"`), which is normal Warfork
> behaviour, not an HNS limitation.

**Commands:** `join [jaegers|geiseln|spec]` (script-handled), `gametype`
(prints the current settings), `mapvote [1|2|3]` (vote / reopen the map vote
menu), `kill` (denied: "Suicide is disabled in Hunters & Seekers."). The
engine's `callvote map <name>` is taken over by the script (see Map vote).

## The script

| File | Responsibility |
|------|----------------|
| `hns.gt` | module manifest: lists the `.as` sections |
| `hns.gtd` | gametype descriptor (`title`, `message`) |
| `hns/main.as` | cvars and constants |
| `hns/utils.as` | `displayName`, `hnsFormatTime` helpers |
| `hns/ratings.as` | `RatingSystem`: separate Hunter/Hider OpenSkill ratings, binary win/loss score, dominance margin multiplier, individual hider survival adjustment on the Hider rating, persistence to `ratings/hns2.txt`, rated-round rules, win-chance message, scoreboard ELOs (adapted from JCA) |
| `hns/stats.as` | per-match K / D / Surv counters (survive role swaps) |
| `hns/player.as` | loadouts, `hnsSetTeam`, rotation-quota `hnsAssignRoles`, join handling, preround freeze helpers |
| `hns/round.as` | `cHNSRound`: PREROUND → ROUND → ROUNDFINISHED → POSTROUND state machine, win conditions, dominance margin scoring, hider survival tracking, beacon |
| `hns/map-vote.as` | `MapVote`: end-of-game map vote, tally configstrings, vote page/menu, `callvote map` handling and map loading (adapted from JCA) |
| `hns/gt-callins.as` | `GT_*` entry points, commands/callvotes, score events, HUD, scoreboard, spawn selection, init |
| `hns/tips.as` | warmup tips (HNS tips, index in cvar `hns_tip`) |
| `hns/welcome.as` | welcome message on enterGame |
| `hns/media.as` | precached announcer/beacon sounds |
| `hns/map-sounds.as` | strips map ambience/speakers |
| `hns/telefrag-revive.as` | respawns players telefragged at PREROUND start |
| `hns/handicap-block.as` | moves handicap users to spectator |
| `ui/hns_mapvote_v1.rml` | source of the map vote picture page (packed into `hns_mapvote_v1.pk3`) |

Notes for anyone hacking on it:

* **Stock-API only.** The script uses nothing but the stock AngelScript API.
  Players are moved between teams by writing the stock writable properties
  `Client::team` + `Entity::team` (`hnsSetTeam`), followed by a respawn of
  every player — which re-syncs `ent->s.team`, requeues spawns and applies the
  role loadout. Team lists are rebuilt by the engine once per frame, so
  role/joining code that must see a change immediately iterates clients by
  player number and reads `client.team`.
* The gametype never calls `GENERIC_Think` — its own think only calls
  `GENERIC_UpdateMatchScore` / `GENERIC_RequestCheatVars`, which is what keeps
  the JAEGERS/GEISELN team names from being overwritten with clan names every
  frame.
* Ratings and role selection: `RatingSystem` (ratings.as) keeps two OpenSkill
  ratings per Steam ID (`PlayerProfile.hunter` and `.hider`); a round updates
  only the role rating of each participant. `hnsSelectHunters` (player.as)
  picks the round's hunters from the players with the fewest hunts this match
  (rotation quota, random within the lowest tier) so everyone hunts regularly.
  The team BT update scores binary win/loss and scales its mu move by the
  dominance margin (`RATING_MARGIN_WEIGHT`); each hider then gets the
  individual survival adjustment (`RATING_SURVIVAL_*`) on their Hider rating.
* **Map vote assets:** `mapVote.precache()` (called from `GT_InitGametype`,
  while `G_PureFile` still works) pure-lists the pak containing
  `ui/porkui/hns_mapvote_v1.rml` and the levelshots pak containing
  `gfx/hns_levelshots/hns_levelshots_v1.txt`, if present on the server. The
  live tally is configstring `CS_GENERAL + 2` (`"<votes1> <votes2> <votes3>
  <voters>"`, or empty when no vote is on); the page polls it every 200 ms.
  The page is versioned by name (`hns_mapvote_v1`) because clients cache pages
  by name — bump it and the pak name if the RML changes. `GT_MatchStateFinished`
  returns false while the vote is open/done so POSTMATCH is held until
  `think()` runs `gamemap <winner>`.
* **Beacon sound:** a stock asset (`sounds/items/health_25`), indexed by
  name — the engine sends the index through the sound configstrings, so each
  client loads the file from its own game data. Nothing custom ships in the
  pk3, which is exactly why every client hears it; a packed copy would only
  play for clients that have the pk3. The stock API
  (`G_Sound( ent, channel, index, attenuation )`) has no volume parameter, so
  the beacon plays at normal volume.

## Known caveats

* **Ratings need Steam IDs.** Players without a `steam_id` (e.g. on a server
  with Steam auth disabled, or bots) aren't rated; bots also make a round
  unrated. Such players count as average for the win-chance prediction.
* **Hunter rotation:** because hunters rotate on fewest hunts this match
  (random within the tier), with 1 hunter in a 7-hider lobby the hunter is
  usually a big underdog (the fixed-lobby simulation measured ~1% hunter round
  wins with rotation). The predicted win chance in chat is informational only
  and no longer chooses the hunter. Use `callvote hns_auto_teams 0` for manual,
  unrated games.
* **ELO scale:** displayed values are relative to each role's average and
  scaled by a fixed factor, so the absolute numbers are arbitrary; with
  rotation and role-specific ratings they settle differently from the old
  permanent-hunter setup. The scale (`RATING_DISPLAY_SCALE`) can be changed
  independently if a wider visible spread is wanted.
* **Role ratings:** nobody has a Hunter rating until they have hunted a rated
  round and no Hider rating until they have hidden one; until then that
  role's column shows `0`. The separate role baselines are recomputed when the
  script loads on map change.
* **Manual mode** does not enforce `hns_seekers`; teams are whatever players
  picked, and a round without both hunters and hiders is a draw.
* **Hiders' 50 HP/100 HP split** relies on the stock weak gunblade (50 damage,
  64 units range) and hiders being re-equipped to 50 HP on respawn; the
  powered-hider blast's damage is neutralised only during rounds (warmup blasts
  are normal).
* **Warmup vs rounds:** in warmup everyone gets a gunblade with blast ammo and
  100 HP; the real role loadouts apply once the match starts (PLAYTIME).
* **Telefrag revive** only covers the first 0.5 s of PREROUND and at most 3
  revives per player per round; outside that window telefrags stand.
* **No timeouts:** `g_maxtimeouts 0` in the shipped config disables the
  `timeout` command (as in JCA; `callvote timeout` also needs
  `g_disable_vote_timeout 1` in `server.cfg`).
* **Bots** aren't rated; their hunter/hider role selection still uses the
  average rating. Bots don't vote in the map vote (only human clients do).
* **A lone player** is placed on GEISELN (hider) with no hunter; rounds run out
  the timer as a no-contest draw (no score, no rating).
* **Map vote without the asset paks:** if `hns_mapvote_v1.pk3` is missing the
  stock `mecu` stacked-name menu is used; if `hns_levelshots_v1.pk3` is missing
  the picture page shows the unknown-map placeholder. Map pictures exist for
  86 maps; other maps fall back to their own `levelshots/<map>.jpg` if the
  server has one, else the placeholder.
* **`callvote map` forced changes** skip the vote and load the chosen map
  after the 2-second result message; other match ends (`callvote nextmap`,
  scorelimit) show the vote.

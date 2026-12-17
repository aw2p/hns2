// Hunters & Seekers (HNS) - a hide-and-seek gametype for Warfork
//
// Rebuilt on the basis of jazcash's JCA (Jaz's Clan Arena): OpenSkill skill
// ratings, rating-based hunter selection, JCA-style scoreboard stats and the
// general gametype plumbing. All HNS gameplay rules are unchanged:
//   TEAM_ALPHA = JAEGERS (hunters) - gunblade melee only, one-hit kill
//   TEAM_BETA  = GEISELN (hiders)  - unarmed, must survive the round timer
//
// Pure gametype script, no engine modifications.

///*****************************************************************
/// CVARS
///*****************************************************************

// pair-based collision, mirrored to clients via CS_HNS_PLAYERCLIP for prediction
Cvar cvarClipTeammates( "hns_clip_teammates", "0", CVAR_ARCHIVE ); // 0 = same team passes through
Cvar cvarClipTeams(     "hns_clip_teams",     "1", CVAR_ARCHIVE ); // 1 = opposing teams collide

// round length the hiders must survive (seconds); default 2:30
Cvar cvarMatchTime( "hns_match_time", "150", CVAR_ARCHIVE );

// give hiders a boost-only gunblade (no damage)
Cvar cvarPoweredHiders( "hns_powered_hiders", "0", CVAR_ARCHIVE );

// how many players become hunters each round when auto teams is on (1..HNS_MAX_SEEKERS)
Cvar cvarSeekers( "hns_seekers", "1", CVAR_ARCHIVE );

// GEISELN beacon ping: 1 = every living hider emits the 25-health pickup
// sound at their position every HNS_BEACON_INTERVAL seconds (callvotable)
Cvar cvarBeacon( "hns_beacon", "1", CVAR_ARCHIVE );

// auto teams: 1 = hunters are chosen each round by skill rating (closest to
// 50% predicted win chance) and rounds are rated; 0 = players pick teams
// themselves (join jaegers / join geiseln) and rounds are not rated
Cvar cvarAutoTeams( "hns_auto_teams", "1", CVAR_ARCHIVE );

///*****************************************************************
/// CONSTANTS
///*****************************************************************

// fixed team roles
const int HNS_HUNTER_TEAM = TEAM_ALPHA; // JAEGERS
const int HNS_HIDER_TEAM  = TEAM_BETA;  // GEISELN

// hunter has the default 100hp; hider has 50hp so the gunblade's 50dmg weak
// (melee) hit brings them to exactly 0 -> an instant one-hit kill
const int HNS_HUNTER_HEALTH = 100;
const int HNS_HIDER_HEALTH  = 50;

const int HNS_MAX_SEEKERS = 4;

// HUD "alive players" configstring slots (reuse CS_GENERAL, which is free for
// gametype use - bomb does the same)
const uint MSG_ALIVE_HUNTERS = CS_GENERAL;
const uint MSG_ALIVE_HIDERS  = CS_GENERAL + 1;

// CS_HNS_PLAYERCLIP (27 in q_comref.h) is the single source of truth for pair
// clipping: the server (GClip_PlayersPassThrough in g_clip.cpp) and the
// client's own prediction (cg_predict.cpp) both read it, so we publish the
// cvar values here whenever they change. Nothing outside this gametype writes
// the slot, which is what keeps the engine's pair-skipping inert in every
// other gametype.
//
// The slot number is written as a literal: CS_HNS_PLAYERCLIP only exists in
// patched engines, and this gametype must also compile on stock Warfork
// (where the pair-skip code is absent and the slot is simply an unused
// configstring).
const int HNS_PLAYERCLIP_CS = 27; // must match CS_HNS_PLAYERCLIP in q_comref.h

// round states (same flow as JCA's cCARound)
const int HNS_ROUNDSTATE_NONE = 0;
const int HNS_ROUNDSTATE_PREROUND = 1;
const int HNS_ROUNDSTATE_ROUND = 2;
const int HNS_ROUNDSTATE_ROUNDFINISHED = 3;
const int HNS_ROUNDSTATE_POSTROUND = 4;

const uint HNS_PREROUND_TIME = 7000;     // ms hiders get to scatter while hunters are held
const uint HNS_ROUNDFINISHED_TIME = 4000;
const uint HNS_POSTROUND_TIME = 3000;

// GEISELN beacon: living hiders pulse the stock 25-health pickup sound
const int HNS_BEACON_INTERVAL = 10; // seconds

// Personal survival score for a hider caught during the round: 0.5 * fraction
// of the round survived (surviving to the timer scores 1.0). Used by the
// individual hider part of the rating update (ratings.as).
const double HNS_SURVIVAL_CAUGHT_SCALE = 0.5;

// fixed size for script-side per-player arrays (maxClients may not be set yet
// when global objects are constructed, see JCA's trackers)
const int HNS_MAX_CLIENTS = 256;

// last collision values published to CS_HNS_PLAYERCLIP
int lastClipTeams = -1;
int lastClipTeammates = -1;

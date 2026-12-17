// Hunters & Seekers - announcer media
//
// Preloaded announcer sounds. Round-specific countdown sounds are indexed on
// demand (with random variant selection) in round.as, mirroring the bomb gametype.

// countdown
int sndHnsReady;
int sndHnsFight;

// round result
int sndHnsTeamWin01;
int sndHnsTeamWin02;
int sndHnsTeamLose01;
int sndHnsTeamLose02;

// postmatch
int sndHnsGameOver01;
int sndHnsGameOver02;

// GEISELN beacon: the stock 25-health pickup sound (a short "ping"), played
// from every living hider every HNS_BEACON_INTERVAL seconds so hunters can
// track them by ear. It's a stock game asset, so it's precached by name:
// the engine routes the index through the sound configstrings and every
// client resolves it from its own game data - no custom sound file in the
// pk3, everyone hears it (stock sound API: G_Sound( ent, channel, index,
// attenuation ) - no volume parameter exists, so it plays at normal volume).
// Toggle with the hns_beacon cvar / callvote.
int sndHnsBeacon;

void mediaInit()
{
	sndHnsReady      = G_SoundIndex( "sounds/announcer/countdown/ready01", false );
	sndHnsFight      = G_SoundIndex( "sounds/announcer/countdown/fight01", false );

	sndHnsTeamWin01  = G_SoundIndex( "sounds/announcer/ctf/score_team01", false );
	sndHnsTeamWin02  = G_SoundIndex( "sounds/announcer/ctf/score_team02", false );
	sndHnsTeamLose01 = G_SoundIndex( "sounds/announcer/ctf/score_enemy01", false );
	sndHnsTeamLose02 = G_SoundIndex( "sounds/announcer/ctf/score_enemy02", false );

	sndHnsGameOver01 = G_SoundIndex( "sounds/announcer/postmatch/game_over01", false );
	sndHnsGameOver02 = G_SoundIndex( "sounds/announcer/postmatch/game_over02", false );

	sndHnsBeacon     = G_SoundIndex( "sounds/items/health_25", false );
}

// pick one of two preloaded variants at random
int hnsRandomSound( int s1, int s2 )
{
	return ( rand() & 1 ) == 0 ? s1 : s2;
}

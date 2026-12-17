// Hunters & Seekers - player loadouts, team/role assignment and joining.
//
// Team roles are FIXED to teams: TEAM_ALPHA = JAEGERS (hunters),
//                                TEAM_BETA  = GEISELN (hiders).
//
// With hns_auto_teams 1 (default, "auto teams") every player on a playing
// team is put on one side each PREROUND by hnsAssignRoles(): hns_seekers
// hunters are picked from the players who have hunted least this match (the
// rotation quota, random within a count tier) and everyone else hides. This
// gives everyone hunter rounds so the rating measures every player, instead
// of the highest-rated player hunting every round. With hns_auto_teams 0
// players pick their own teams (join / join jaegers / join geiseln) and no
// round is rated.

// rounds each player has hunted this match, used for the rotation quota
int[] hnsHuntCount( HNS_MAX_CLIENTS );

bool hnsAutoTeamsOff()
{
    return cvarAutoTeams.integer == 0;
}

void hnsResetRoleHistory()
{
    for ( uint i = 0; i < hnsHuntCount.length(); i++ )
        hnsHuntCount[i] = 0;
}

void hnsResetPlayerRoleState( int playerNum )
{
    if ( playerNum < 0 || playerNum >= int( hnsHuntCount.length() ) )
        return;
    hnsHuntCount[playerNum] = 0;
}

// Give a player their role-appropriate loadout and health.
// Called from GT_PlayerRespawn after the engine has reset health to defaults.
void hnsGiveLoadout( Entity @ent )
{
    Client @client = @ent.client;

    client.inventoryClear();

    // Outside of a real match (warmup/countdown) everyone gets a friendly
    // gunblade-with-blast kit so they can move and fight freely while waiting.
    if ( match.getState() < MATCH_STATE_PLAYTIME )
    {
        client.inventorySetCount( WEAP_GUNBLADE, 1 );
        client.inventorySetCount( AMMO_GUNBLADE, 1 ); // ranged blast enabled for warmup fun
        ent.health = 100.0f;
        ent.maxHealth = 100;
        client.selectWeapon( WEAP_GUNBLADE );
        return;
    }

    if ( ent.team == HNS_HUNTER_TEAM )
    {
        // Hunter: gunblade with NO ranged ammo -> melee (weak) only.
        // The weak gunblade deals exactly 50 damage, which brings a 50hp
        // hider to 0 -> an instant one-hit kill.
        client.inventorySetCount( WEAP_GUNBLADE, 1 );
        client.inventorySetCount( AMMO_GUNBLADE, 0 ); // no strong shot
        ent.health = float( HNS_HUNTER_HEALTH );
        ent.maxHealth = HNS_HUNTER_HEALTH;
        client.selectWeapon( WEAP_GUNBLADE );
    }
    else if ( ent.team == HNS_HIDER_TEAM )
    {
        // Hider: unarmed by default. Optional powered gunblade is boost-only
        // (its damage is fully neutralized in GT_ScoreEvent "dmg").
        if ( cvarPoweredHiders.boolean )
        {
            client.inventorySetCount( WEAP_GUNBLADE, 1 );
            client.inventorySetCount( AMMO_GUNBLADE, 1 ); // blast available for movement/boost
            client.selectWeapon( WEAP_GUNBLADE );
        }
        // else: no weapon at all

        ent.health = float( HNS_HIDER_HEALTH );
        ent.maxHealth = HNS_HIDER_HEALTH;
    }
}

// Count the players currently on a team (all members, dead or alive).
int hnsCountTeam( int teamNum )
{
    int count = 0;
    Team @team = @G_GetTeam( teamNum );

    for ( int i = 0; @team.ent( i ) != null; i++ )
        count++;

    return count;
}

// Count the players alive and in the game on a team.
int hnsAliveCount( int teamNum )
{
    int count = 0;
    Team @team = @G_GetTeam( teamNum );

    for ( int i = 0; @team.ent( i ) != null; i++ )
    {
        Entity @ent = @team.ent( i );
        if ( !ent.isGhosting() && ent.health > 0 )
            count++;
    }

    return count;
}

// Move a player to a team without any engine-side team API.
//
// G_Teams_SetTeam only exists in patched engines, so we write both team fields
// ourselves: gclient_t.team (the engine's own idea of the team) and
// edict_t.s.team (the replicated one). The engine rebuilds its team member
// lists from s.team every frame (G_Teams_UpdateMembersList in G_RunGametype),
// and every role change is followed by a respawn (G_ClientRespawn), which
// re-reads client.team, re-syncs s.team, requeues the player and fires
// GT_PlayerRespawn (role loadout).
void hnsSetTeam( Client @client, int team )
{
    if ( @client == null )
        return;

    client.team = team;

    Entity @ent = @client.getEnt();
    if ( @ent != null )
        ent.team = team;
}

// How many hunters a round with `total` players should have.
int hnsDesiredHunters( int total )
{
    int want = cvarSeekers.integer;
    if ( want < 1 )
        want = 1;
    if ( want > HNS_MAX_SEEKERS )
        want = HNS_MAX_SEEKERS;
    if ( want > total - 1 )
        want = total - 1; // always leave at least one hider
    return want;
}

// Pick k hunters for this round from the players who have hunted least this
// match (rotation quota). Players on the lowest hunt count are eligible first
// and the choice among them is random; if fewer than k are eligible, the next
// count tier fills the rest. Every player therefore gets hunter rounds, which
// is what lets the rating measure every player rather than just the one who
// would always be picked by rating.
void hnsSelectHunters( array<Client@>@ pool, int k, array<bool>@ isHunter )
{
    int n = int( pool.length() );
    isHunter.resize( n );
    for ( int i = 0; i < n; i++ )
        isHunter[i] = false;

    int chosen = 0;
    int guard = 0;
    while ( chosen < k && guard < 64 )
    {
        guard++;

        // lowest hunt count among the not-yet-chosen players
        int minCount = 0x7FFFFFFF;
        for ( int i = 0; i < n; i++ )
        {
            if ( isHunter[i] )
                continue;
            int p = pool[i].playerNum;
            int count = ( p >= 0 && p < int( hnsHuntCount.length() ) ) ? hnsHuntCount[p] : 0;
            if ( count < minCount )
                minCount = count;
        }

        array<int> eligible;
        for ( int i = 0; i < n; i++ )
        {
            if ( isHunter[i] )
                continue;
            int p = pool[i].playerNum;
            int count = ( p >= 0 && p < int( hnsHuntCount.length() ) ) ? hnsHuntCount[p] : 0;
            if ( count == minCount )
                eligible.insertLast( i );
        }

        while ( chosen < k && eligible.length() > 0 )
        {
            uint pick = uint( rand() ) % eligible.length();
            isHunter[eligible[pick]] = true;
            eligible.removeAt( pick );
            chosen++;
        }
    }
}

// Count playing-team clients by their client.team (not the engine's team lists,
// which only refresh once per frame).
int hnsCountTeamClients( int teamNum )
{
    int count = 0;
    for ( int i = 0; i < maxClients; i++ )
    {
        Client @client = @G_GetClient( i );
        if ( @client != null && client.state() >= CS_SPAWNED && client.team == teamNum )
            count++;
    }
    return count;
}

// Assign hunter/hider roles for the coming round (auto teams only).
void hnsAssignRoles()
{
    if ( cvarAutoTeams.integer == 0 )
        return; // manual teams: players stay where they chose to be

    array<Client@> pool;

    for ( int i = 0; i < maxClients; i++ )
    {
        Client @c = @G_GetClient( i );
        if ( @c == null || c.state() < CS_SPAWNED )
            continue;
        if ( c.team == TEAM_ALPHA || c.team == TEAM_BETA )
            pool.insertLast( c );
    }

    int n = int( pool.length() );
    if ( n == 0 )
        return;

    if ( n == 1 )
    {
        // alone in the server: wander as a hider; rounds without a hunter are draws
        hnsSetTeam( pool[0], HNS_HIDER_TEAM );
        return;
    }

    int k = hnsDesiredHunters( n );
    array<bool> isHunter;
    hnsSelectHunters( pool, k, isHunter );

    for ( int i = 0; i < n; i++ )
    {
        int team = isHunter[i] ? HNS_HUNTER_TEAM : HNS_HIDER_TEAM;
        hnsSetTeam( pool[i], team );

        if ( team == HNS_HUNTER_TEAM )
        {
            int p = pool[i].playerNum;
            if ( p >= 0 && p < int( hnsHuntCount.length() ) )
                hnsHuntCount[p]++;
        }
    }
}

// Tell everyone their role for the coming round (auto teams only).
void hnsAnnounceRoles()
{
    if ( cvarAutoTeams.integer == 0 )
        return;

    for ( int i = 0; i < maxClients; i++ )
    {
        Client @client = @G_GetClient( i );
        if ( @client == null || client.state() < CS_SPAWNED )
            continue;

        if ( client.team == HNS_HUNTER_TEAM )
        {
            client.printMessage( S_COLOR_ORANGE + "You are a JAEGERS (hunter) this round. Knife every GEISELN!" + S_COLOR_WHITE + "\n" );
        }
        else if ( client.team == HNS_HIDER_TEAM )
        {
            client.printMessage( S_COLOR_CYAN + "You are a GEISELN (hider) this round. Survive the timer!" + S_COLOR_WHITE + "\n" );
        }
    }
}

void hnsRespawnAllPlayers()
{
    for ( int i = 0; i < maxClients; i++ )
    {
        Client @client = @G_GetClient( i );
        if ( @client == null || client.state() < CS_SPAWNED )
            continue;
        if ( client.team == HNS_HUNTER_TEAM || client.team == HNS_HIDER_TEAM )
            client.respawn( false );
    }
}

// ---- preround hunter hold -------------------------------------------------

void hnsDisableMovementFor( Client @client )
{
    client.pmoveMaxSpeed = 100;
    client.pmoveDashSpeed = 0;
    client.pmoveFeatures = client.pmoveFeatures & ~( PMFEAT_JUMP | PMFEAT_DASH | PMFEAT_WALLJUMP );
}

void hnsRestoreMovementFor( Client @client )
{
    client.pmoveMaxSpeed = -1;
    client.pmoveDashSpeed = -1;
    client.pmoveFeatures = client.pmoveFeatures | PMFEAT_JUMP | PMFEAT_DASH | PMFEAT_WALLJUMP;
}

// Freeze the hunters, free the hiders to scatter during PREROUND.
// Iterates clients directly because team member lists are rebuilt by the
// engine only once per frame and may still be stale right after role moves.
void hnsApplyPreFreeze()
{
    for ( int i = 0; i < maxClients; i++ )
    {
        Client @client = @G_GetClient( i );
        if ( @client == null || client.state() < CS_SPAWNED )
            continue;

        if ( client.team == HNS_HUNTER_TEAM )
            hnsDisableMovementFor( client );
        else if ( client.team == HNS_HIDER_TEAM )
            hnsRestoreMovementFor( client );
    }
}

// Every PREROUND frame: keep any (re)spawned or newly joined hunter held.
void hnsFreezeHunters()
{
    for ( int i = 0; i < maxClients; i++ )
    {
        Client @client = @G_GetClient( i );
        if ( @client == null || client.state() < CS_SPAWNED )
            continue;
        if ( client.team != HNS_HUNTER_TEAM )
            continue;

        Entity @ent = @client.getEnt();
        if ( @ent == null || ent.isGhosting() )
            continue;

        hnsDisableMovementFor( client );
    }
}

// Release everyone when the round goes live.
void hnsEnableMovement()
{
    for ( int i = 0; i < maxClients; i++ )
    {
        Client @client = @G_GetClient( i );
        if ( @client == null || client.state() < CS_SPAWNED )
            continue;
        if ( client.team == HNS_HUNTER_TEAM || client.team == HNS_HIDER_TEAM )
            hnsRestoreMovementFor( client );
    }
}

// ---- joining --------------------------------------------------------------

void hnsMoveToSpectator( Client @client )
{
    if ( @client == null )
        return;

    if ( client.team == TEAM_SPECTATOR )
    {
        client.printMessage( "You are already a spectator.\n" );
        return;
    }

    hnsSetTeam( client, TEAM_SPECTATOR );
    client.respawn( true );
    G_PrintMsg( null, displayName( client ) + S_COLOR_WHITE + " is now spectating.\n" );
}

// Put a client on a team. During a match (outside PREROUND) they wait as a
// ghost and are spawned at the start of the next round.
void hnsPutClient( Client @client, int team )
{
    bool autoTeams = cvarAutoTeams.integer != 0;
    bool ghost = match.getState() == MATCH_STATE_PLAYTIME && hnsRound.state != HNS_ROUNDSTATE_PREROUND;

    hnsSetTeam( client, team );
    client.respawn( ghost );

    if ( ghost )
    {
        Entity @ent = @client.getEnt();
        if ( @ent != null )
            ent.spawnqueueAdd();
        client.printMessage( "You will be spawned at the start of the next round.\n" );
    }

    if ( autoTeams )
    {
        G_PrintMsg( null, displayName( client ) + S_COLOR_WHITE + " joined the game. Roles are assigned by rating each round.\n" );
    }
    else
    {
        G_PrintMsg( null, displayName( client ) + S_COLOR_WHITE + " joined the " + G_GetTeam( team ).name + S_COLOR_WHITE + " team.\n" );
    }
}

// "join", "join <team>" (takes over the engine's join command, see teams.as in
// JCA for why: registering an existing command name routes it to GT_Command).
void hnsCmdJoin( Client @client, const String &in argsString )
{
    if ( @client == null || client.state() < CS_SPAWNED )
        return;

    String arg = argsString.getToken( 0 );
    String n = arg.tolower();

    if ( !n.empty() )
    {
        if ( n == "spec" || n == "spectator" || n == "spectators" || n == "s" )
        {
            hnsMoveToSpectator( client );
            return;
        }
    }

    if ( match.getState() > MATCH_STATE_PLAYTIME )
    {
        client.printMessage( "Can't join at this moment.\n" );
        return;
    }

    bool autoTeams = cvarAutoTeams.integer != 0;

    // parse a requested team name (-1 = none)
    int requested = -1;
    if ( !n.empty() )
    {
        if ( n == "jaegers" || n == "alpha" || n == "hunter" || n == "hunters" || n == "j" )
            requested = HNS_HUNTER_TEAM;
        else if ( n == "geiseln" || n == "beta" || n == "hider" || n == "hiders" || n == "g" )
            requested = HNS_HIDER_TEAM;
        else
        {
            client.printMessage( "No such team.\n" );
            return;
        }
    }

    if ( client.team == HNS_HUNTER_TEAM || client.team == HNS_HIDER_TEAM )
    {
        // already playing
        if ( requested < 0 || requested == client.team )
        {
            client.printMessage( "You are already in the " + G_GetTeam( client.team ).name + S_COLOR_WHITE + " team.\n" );
            return;
        }

        if ( autoTeams )
        {
            client.printMessage( "Roles are picked automatically by rating each round. Type " + S_COLOR_YELLOW
                + "callvote hns_auto_teams 0" + S_COLOR_WHITE + " to pick teams manually.\n" );
            return;
        }

        hnsPutClient( client, requested );
        return;
    }

    // spectator joining the game
    int team;
    if ( autoTeams )
    {
        // join the hider pool; the next PREROUND assigns roles by rating
        team = HNS_HIDER_TEAM;
        if ( requested >= 0 )
            client.printMessage( "Roles are picked automatically by rating each round.\n" );
    }
    else if ( requested >= 0 )
    {
        team = requested;
    }
    else
    {
        // manual teams, no team named: join the smaller side (like the engine's join)
        int a = hnsCountTeamClients( HNS_HUNTER_TEAM );
        int b = hnsCountTeamClients( HNS_HIDER_TEAM );
        if ( a < b )
            team = HNS_HUNTER_TEAM;
        else if ( b < a )
            team = HNS_HIDER_TEAM;
        else
            team = ( ( rand() & 1 ) == 0 ) ? HNS_HUNTER_TEAM : HNS_HIDER_TEAM;
    }

    hnsPutClient( client, team );

    // before the match proper (warmup/countdown) keep the teams split so warmup
    // fights work; auto teams re-assigns everyone at the first PREROUND anyway
    if ( autoTeams && match.getState() < MATCH_STATE_PLAYTIME )
        hnsAssignRoles();
}

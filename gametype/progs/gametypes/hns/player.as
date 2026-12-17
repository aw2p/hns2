// Hunters & Seekers - player loadouts, team/role assignment and joining.
//
// Team roles are FIXED to teams: TEAM_ALPHA = JAEGERS (hunters),
//                                TEAM_BETA  = GEISELN (hiders).
//
// With hns_auto_teams 1 (default, "auto teams") every player on a playing
// team is put on one side each PREROUND by hnsAssignRoles(): the script picks
// exactly hns_seekers hunters whose combined skill rating makes the predicted
// JAEGERS win chance closest to 50%, and everyone else hides. With
// hns_auto_teams 0 players pick their own teams (join / join jaegers /
// join geiseln) and no round is rated.

// rounds each player has hunted this match, used to rotate hunter duty when
// ratings are tied (all new players start with the same rating)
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

// How many times this player has hunted this match (lower = picked first on ties).
int hnsHuntPriority( Client @client )
{
    if ( @client == null )
        return 0;
    int p = client.playerNum;
    if ( p < 0 || p >= int( hnsHuntCount.length() ) )
        return 0;
    return hnsHuntCount[p];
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

// Pick k of the pool's players as hunters so the predicted JAEGERS win chance
// is as close to 50% as possible. Ties (e.g. every new player has the same
// rating) go to the players who have hunted least this match, then at random,
// so hunter duty rotates instead of sticking to the same players.
void hnsSelectHunters( array<Client@>@ pool, int k, array<bool>@ isHunter )
{
    int n = int( pool.length() );
    isHunter.resize( n );
    for ( int i = 0; i < n; i++ )
        isHunter[i] = false;

    if ( k < 1 || k >= n )
        return;

    array<double> mus( n );
    array<double> sigmaSqs( n );
    double totalMu = 0.0;
    double totalSigmaSq = 0.0;

    for ( int i = 0; i < n; i++ )
    {
        mus[i] = ratings.muOf( pool[i] );
        sigmaSqs[i] = ratings.sigmaSqOf( pool[i] );
        totalMu += mus[i];
        totalSigmaSq += sigmaSqs[i];
    }

    // large pools: start from the k best (mu desc, then least-recently-hunted
    // tie-break, then random) and improve by single swaps until the predicted
    // win chance stops getting closer to 50%. Avoids evaluating C(n, k)
    // combinations on big servers.
    if ( n > 18 )
    {
        array<int> order( n );
        for ( int i = 0; i < n; i++ )
            order[i] = i;

        // selection sort: mu desc, then hunt count asc, then a random key
        array<int> sortKey( n );
        for ( int i = 0; i < n; i++ )
            sortKey[i] = rand();
        for ( int i = 0; i < n; i++ )
        {
            int best = i;
            for ( int j = i + 1; j < n; j++ )
            {
                int a = order[j];
                int b = order[best];
                bool better = false;
                if ( mus[a] > mus[b] + 0.0001 )
                    better = true;
                else if ( mus[a] >= mus[b] - 0.0001 )
                {
                    int pa = hnsHuntPriority( pool[a] );
                    int pb = hnsHuntPriority( pool[b] );
                    if ( pa < pb )
                        better = true;
                    else if ( pa == pb && sortKey[a] < sortKey[b] )
                        better = true;
                }
                if ( better )
                    best = j;
            }
            if ( best != i )
            {
                int tmp = order[i];
                order[i] = order[best];
                order[best] = tmp;
            }
        }

        for ( int i = 0; i < k; i++ )
            isHunter[order[i]] = true;

        double muH = 0.0;
        double sH = 0.0;
        for ( int i = 0; i < n; i++ )
        {
            if ( isHunter[i] )
            {
                muH += mus[i];
                sH += sigmaSqs[i];
            }
        }

        double curGap = abs( ratings.winChance( muH, sH, totalMu - muH, totalSigmaSq - sH ) - 0.5 ) * 200.0;
        for ( int iter = 0; iter < n; iter++ )
        {
            int swapA = -1;
            int swapB = -1;
            double bestGap = curGap;

            for ( int a = 0; a < n; a++ )
            {
                if ( !isHunter[a] )
                    continue;
                for ( int b = 0; b < n; b++ )
                {
                    if ( isHunter[b] )
                        continue;
                    double mu2 = muH - mus[a] + mus[b];
                    double s2 = sH - sigmaSqs[a] + sigmaSqs[b];
                    double gap = abs( ratings.winChance( mu2, s2, totalMu - mu2, totalSigmaSq - s2 ) - 0.5 ) * 200.0;
                    if ( gap < bestGap - 0.05 )
                    {
                        bestGap = gap;
                        swapA = a;
                        swapB = b;
                    }
                }
            }

            if ( swapA < 0 )
                break;

            isHunter[swapA] = false;
            isHunter[swapB] = true;
            muH = muH - mus[swapA] + mus[swapB];
            sH = sH - sigmaSqs[swapA] + sigmaSqs[swapB];
            curGap = bestGap;
        }
        return;
    }

    // iterate all combinations of k indices
    array<int> idx( k );
    for ( int i = 0; i < k; i++ )
        idx[i] = i;

    array<int> bestIdx( k );
    for ( int i = 0; i < k; i++ )
        bestIdx[i] = i;

    double bestGap = -1.0;
    int bestPriority = 0;
    int bestRandom = 0;

    while ( true )
    {
        double muH = 0.0;
        double sH = 0.0;
        int priority = 0;

        for ( int i = 0; i < k; i++ )
        {
            int index = idx[i];
            muH += mus[index];
            sH += sigmaSqs[index];

            int p = pool[index].playerNum;
            if ( p >= 0 && p < int( hnsHuntCount.length() ) )
                priority += hnsHuntCount[p];
        }

        double muD = totalMu - muH;
        double sD = totalSigmaSq - sH;
        double p = ratings.winChance( muH, sH, muD, sD );
        double gap = abs( p - 0.5 ) * 200.0; // percentage points away from 50/50
        int r = rand();

        bool better = false;
        if ( bestGap < 0.0 )
            better = true;
        else if ( gap < bestGap - 0.05 )
            better = true;
        else if ( gap <= bestGap + 0.05 )
        {
            if ( priority < bestPriority )
                better = true;
            else if ( priority == bestPriority && r < bestRandom )
                better = true;
        }

        if ( better )
        {
            bestGap = gap;
            bestPriority = priority;
            bestRandom = r;
            for ( int i = 0; i < k; i++ )
                bestIdx[i] = idx[i];
        }

        // next combination
        int pos = k - 1;
        while ( pos >= 0 && idx[pos] == n - k + pos )
            pos--;
        if ( pos < 0 )
            break;
        idx[pos]++;
        for ( int j = pos + 1; j < k; j++ )
            idx[j] = idx[j - 1] + 1;
    }

    for ( int i = 0; i < k; i++ )
        isHunter[bestIdx[i]] = true;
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

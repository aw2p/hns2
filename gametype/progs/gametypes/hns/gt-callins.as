// GT_* engine callbacks for Hunters & Seekers.

///*****************************************************************
/// HELPERS
///*****************************************************************

// keep the client-side collision prediction in sync with the cvars
void hnsSyncPlayerClip()
{
    int teams = cvarClipTeams.integer != 0 ? 1 : 0;
    int teammates = cvarClipTeammates.integer != 0 ? 1 : 0;

    if ( teams != lastClipTeams || teammates != lastClipTeammates )
    {
        lastClipTeams = teams;
        lastClipTeammates = teammates;
        G_ConfigString( HNS_PLAYERCLIP_CS, "" + teams + " " + teammates );
    }
}

// We never call GENERIC_Think (which would overwrite these with clan names
// every frame), so setting them here persists.
void hnsSetTeamNames()
{
    Team @team = @G_GetTeam( TEAM_ALPHA );
    if ( team.name != "JAEGERS" )
        team.name = "JAEGERS";
    @team = @G_GetTeam( TEAM_BETA );
    if ( team.name != "GEISELN" )
        team.name = "GEISELN";
}

void HNS_SetUpWarmup()
{
    GENERIC_SetUpWarmup();

    // set spawnsystem type to instant while players join
    for ( int team = TEAM_PLAYERS; team < GS_MAX_TEAMS; team++ )
        gametype.setTeamSpawnsystem( team, SPAWNSYSTEM_INSTANT, 0, 0, false );
}

void HNS_SetUpCountdown()
{
    gametype.shootingDisabled = true;
    gametype.readyAnnouncementEnabled = false;
    gametype.scoreAnnouncementEnabled = false;
    gametype.countdownEnabled = false;
    G_RemoveAllProjectiles();

    // Countdowns should be made entirely client side, because we now can
    int soundIndex = G_SoundIndex( "sounds/announcer/countdown/get_ready_to_fight0" + ( 1 + ( rand() & 1 ) ) );
    G_AnnouncerSound( null, soundIndex, GS_MAX_TEAMS, false, null );
}

///*****************************************************************
/// COMMANDS
///*****************************************************************

bool GT_Command( Client @client, const String &cmdString, const String &argsString, int argc )
{
    String cmd = cmdString.tolower();

    if ( cmd == "kill" )
    {
        // suicide is hijacked and denied so hiders can't deny hunters the knife
        if ( @client != null )
            G_PrintMsg( client.getEnt(), "Suicide is disabled in Hunters & Seekers.\n" );
        return true;
    }

    if ( cmd == "gametype" )
    {
        String response = "";
        Cvar fs_game( "fs_game", "", 0 );
        String manifest = gametype.manifest;

        response += "\n";
        response += "Gametype " + gametype.name + " : " + gametype.title + "\n";
        response += "----------------\n";
        response += "Version: " + gametype.version + "\n";
        response += "Author: " + gametype.author + "\n";
        response += "Mod: " + fs_game.string + ( !manifest.empty() ? " (manifest: " + manifest + ")" : "" ) + "\n";
        response += "----------------\n";
        response += "Round time: " + cvarMatchTime.integer + "s\n";
        response += "Seekers: " + cvarSeekers.integer + "\n";
        response += "Auto teams (rating-based roles + rated rounds): " + ( cvarAutoTeams.boolean ? "on" : "off" ) + "\n";
        response += "Beacon ping: " + ( cvarBeacon.boolean ? "on" : "off" ) + "\n";
        response += "Powered hiders: " + ( cvarPoweredHiders.boolean ? "on" : "off" ) + "\n";
        response += "Clip teammates: " + ( cvarClipTeammates.boolean ? "yes" : "no" ) + "\n";
        response += "Clip teams: " + ( cvarClipTeams.boolean ? "yes" : "no" ) + "\n";
        response += "----------------\n";

        if ( @client != null )
            G_PrintMsg( client.getEnt(), response );
        else
            G_Print( response );
        return true;
    }

    if ( cmd == "cvarinfo" )
    {
        GENERIC_CheatVarResponse( client, cmdString, argsString, argc );
        return true;
    }

    if ( cmd == "join" )
    {
        hnsCmdJoin( client, argsString );
        return true;
    }

    if ( cmd == "mapvote" )
    {
        mapVote.cmdVote( client, argsString.getToken( 0 ) );
        return true;
    }

    if ( cmd == "callvotevalidate" )
    {
        String votename = argsString.getToken( 0 );

        if ( votename == "map" )
            return mapVote.validateCallvote( client, argsString.getToken( 1 ) );

        if ( votename == "hns_clip_teammates" || votename == "hns_clip_teams"
                || votename == "hns_powered_hiders" || votename == "hns_beacon"
                || votename == "hns_auto_teams" )
        {
            String voteArg = argsString.getToken( 1 );
            if ( voteArg != "0" && voteArg != "1" )
            {
                if ( @client != null )
                    client.printMessage( "Callvote " + votename + " expects a 1 or a 0\n" );
                return false;
            }
            return true;
        }

        if ( votename == "hns_match_time" )
        {
            int value = argsString.getToken( 1 ).toInt();
            if ( value < 10 || value > 3600 )
            {
                if ( @client != null )
                    client.printMessage( "Callvote " + votename + " expects 10-3600 seconds\n" );
                return false;
            }
            return true;
        }

        if ( votename == "hns_seekers" )
        {
            int value = argsString.getToken( 1 ).toInt();
            if ( value < 1 || value > HNS_MAX_SEEKERS )
            {
                if ( @client != null )
                    client.printMessage( "Callvote " + votename + " expects 1-" + HNS_MAX_SEEKERS + "\n" );
                return false;
            }
            return true;
        }

        if ( @client != null )
            client.printMessage( "Unknown callvote " + votename + "\n" );
        return false;
    }

    if ( cmd == "callvotepassed" )
    {
        String votename = argsString.getToken( 0 );
        int value = argsString.getToken( 1 ).toInt();

        if ( votename == "map" )
        {
            mapVote.callvotePassed( argsString.getToken( 1 ) );
            return true;
        }

        if ( votename == "hns_clip_teammates" )
            cvarClipTeammates.set( value );
        else if ( votename == "hns_clip_teams" )
            cvarClipTeams.set( value );
        else if ( votename == "hns_powered_hiders" )
            cvarPoweredHiders.set( value );
        else if ( votename == "hns_beacon" )
            cvarBeacon.set( value );
        else if ( votename == "hns_match_time" )
            cvarMatchTime.set( value );
        else if ( votename == "hns_seekers" )
            cvarSeekers.set( value );
        else if ( votename == "hns_auto_teams" )
        {
            cvarAutoTeams.set( value );
            if ( value != 0 )
            {
                G_PrintMsg( null, S_COLOR_YELLOW + "Auto teams enabled: hunters are picked by skill rating and rounds are rated.\n" );
            }
            else
            {
                G_PrintMsg( null, S_COLOR_YELLOW + "Auto teams disabled: players choose teams with "
                    + S_COLOR_WHITE + "join jaegers" + S_COLOR_YELLOW + " or " + S_COLOR_WHITE + "join geiseln"
                    + S_COLOR_YELLOW + ", and rounds are not rated.\n" );
            }
        }
        else
        {
            return false;
        }

        // collision cvar changes are mirrored to clients by hnsSyncPlayerClip()
        return true;
    }

    return false;
}

///*****************************************************************
/// SCORE EVENTS
///*****************************************************************

void GT_ScoreEvent( Client @client, const String &score_event, const String &args )
{
    if ( score_event == "dmg" )
    {
        // client is the ATTACKER. Hiders deal no damage: their (powered) blast
        // is boost-only, so we neutralize its damage while the engine still
        // applies the knockback (G_KnockBackPush runs before this event).
        // T_Damage subtracts the applied health right after this event, so
        // adding the same amount back nets zero damage. Only during an actual
        // round: in warmup everyone (hiders included) has a normal blast.
        if ( match.getState() == MATCH_STATE_PLAYTIME && hnsRound.state == HNS_ROUNDSTATE_ROUND
                && @client != null && client.team == HNS_HIDER_TEAM )
        {
            Entity @victim = @G_GetEntity( args.getToken( 0 ).toInt() );
            float damage = args.getToken( 1 ).toFloat();

            if ( @victim != null && !victim.isGhosting() && victim.health > 0 )
                victim.health += damage;
        }
        return;
    }

    if ( score_event == "kill" )
    {
        Entity @attacker = null;
        if ( @client != null )
            @attacker = @client.getEnt();

        Entity @victim = @G_GetEntity( args.getToken( 0 ).toInt() );
        Entity @inflictor = @G_GetEntity( args.getToken( 1 ).toInt() );
        int mod = args.getToken( 3 ).toInt();

        hnsRound.playerKilled( @victim, @attacker, @inflictor, mod );
        hnsTelefragRevive.playerKilled( @victim, mod );
        return;
    }

    if ( score_event == "rebalance" || score_event == "shuffle" )
    {
        // an engine team rebalance/shuffle happened mid-match: cancel the round
        // as a draw and drop its rating; roles are re-assigned at the next PREROUND
        if ( ( @client == null ) && ( match.getState() == MATCH_STATE_PLAYTIME ) )
        {
            ratings.roundCancelled();
            hnsRound.cancelRound();
        }
        return;
    }

    if ( score_event == "enterGame" )
    {
        showWelcome( client );
        return;
    }

    if ( score_event == "connect" || score_event == "disconnect" )
    {
        if ( @client != null )
        {
            hnsStats.resetPlayer( client.playerNum );
            hnsResetPlayerRoleState( client.playerNum );
            hnsTelefragRevive.resetPlayer( client.playerNum );
        }
        return;
    }

    if ( score_event == "userinfochanged" )
    {
        if ( @client != null )
            hnsHandicapBlock.userinfoChanged( client );
        return;
    }
}

///*****************************************************************
/// RESPAWN / LOADOUT
///*****************************************************************

void GT_PlayerRespawn( Entity @ent, int old_team, int new_team )
{
    Client @client = @ent.client;

    hnsHandicapBlock.playerRespawned( ent );

    if ( ent.isGhosting() )
    {
        ent.svflags &= ~SVF_FORCETEAM;
        if ( @client != null )
            GENERIC_ClearQuickMenu( @client );
        return;
    }

    ent.svflags |= SVF_FORCETEAM;

    // the engine has reset health/maxHealth to 100 by now; apply the role kit
    hnsGiveLoadout( @ent );

    ent.respawnEffect();
}

///*****************************************************************
/// SPAWNING
///*****************************************************************

Entity @GT_SelectSpawnPoint( Entity @self )
{
    if ( match.getState() == MATCH_STATE_PLAYTIME && hnsRound.state == HNS_ROUNDSTATE_PREROUND )
    {
        if ( self.team == HNS_HUNTER_TEAM && @hnsRound.hunterSpawn != null )
            return @hnsRound.hunterSpawn;

        if ( self.team == HNS_HIDER_TEAM && @hnsRound.hiderSpawn != null )
            return @hnsRound.hiderSpawn;
    }

    return GENERIC_SelectBestRandomSpawnPoint( self, "info_player_deathmatch" );
}

///*****************************************************************
/// SCOREBOARD
///*****************************************************************

String @GT_ScoreboardMessage( uint maxlen )
{
    String scoreboardMessage = "";
    String entry;
    Team @team;
    Entity @ent;
    int i, t;

    for ( t = TEAM_ALPHA; t < GS_MAX_TEAMS; t++ )
    {
        @team = @G_GetTeam( t );

        // &t = team tab, team tag, team score, team ping
        entry = "&t " + t + " " + team.stats.score + " " + team.ping + " ";
        if ( scoreboardMessage.len() + entry.len() < maxlen )
            scoreboardMessage += entry;

        for ( i = 0; @team.ent( i ) != null; i++ )
        {
            @ent = @team.ent( i );

            int playerID = ( ent.isGhosting() && ( match.getState() == MATCH_STATE_PLAYTIME ) ) ? -( ent.playerNum + 1 ) : ent.playerNum;

            // AVATAR Name Clan K D Surv Hunt Hide Ping R
            // Hunt = ELO as a hunter, Hide = ELO as a hider
            entry = "&p " + playerID + " " + playerID + " "
                    + ent.client.clanName + " "
                    + hnsStats.getKills( ent.playerNum ) + " "
                    + hnsStats.getDeaths( ent.playerNum ) + " "
                    + hnsStats.getSurvived( ent.playerNum ) + " "
                    + ratings.scoreboardValue( ent.client, true ) + " "
                    + ratings.scoreboardValue( ent.client, false ) + " "
                    + ent.client.ping + " "
                    + ( ent.client.isReady() ? "1" : "0" ) + " ";

            if ( scoreboardMessage.len() + entry.len() < maxlen )
                scoreboardMessage += entry;
        }
    }

    return scoreboardMessage;
}

///*****************************************************************
/// THINK
///*****************************************************************

void GT_ThinkRules()
{
    if ( match.scoreLimitHit() || match.timeLimitHit() || match.suddenDeathFinished() )
        match.launchState( match.getState() + 1 );

    // keep the client-side collision prediction in sync with the cvars
    hnsSyncPlayerClip();

    // enforce the custom team names every frame
    hnsSetTeamNames();

    warmupTips.think();

    // end-of-game map vote runs even while POSTMATCH is being held open for it
    mapVote.think();

    // update the match score display (we avoid GENERIC_Think, which would
    // overwrite our team names with clan names)
    GENERIC_UpdateMatchScore();
    GENERIC_RequestCheatVars();

    hnsHandicapBlock.think();

    // HUD: show how many hunters/hiders are still alive
    int aliveHunters = hnsAliveCount( HNS_HUNTER_TEAM );
    int aliveHiders = hnsAliveCount( HNS_HIDER_TEAM );

    G_ConfigString( MSG_ALIVE_HUNTERS, "" + aliveHunters );
    G_ConfigString( MSG_ALIVE_HIDERS, "" + aliveHiders );

    bool playing = ( match.getState() >= MATCH_STATE_PLAYTIME && match.getState() < MATCH_STATE_POSTMATCH );
    for ( int i = 0; i < maxClients; i++ )
    {
        Client @client = @G_GetClient( i );
        if ( @client == null )
            continue;

        if ( playing )
        {
            client.setHUDStat( STAT_MESSAGE_ALPHA, MSG_ALIVE_HUNTERS );
            client.setHUDStat( STAT_MESSAGE_BETA, MSG_ALIVE_HIDERS );
        }
        else
        {
            client.setHUDStat( STAT_MESSAGE_ALPHA, 0 );
            client.setHUDStat( STAT_MESSAGE_BETA, 0 );
        }
        client.setHUDStat( STAT_IMAGE_ALPHA, 0 );
        client.setHUDStat( STAT_IMAGE_BETA, 0 );
    }

    if ( match.getState() >= MATCH_STATE_POSTMATCH )
        return;

    hnsRound.think();
}

///*****************************************************************
/// MATCH STATE HANDLING
///*****************************************************************

bool GT_MatchStateFinished( int incomingMatchState )
{
    if ( match.getState() <= MATCH_STATE_WARMUP && incomingMatchState > MATCH_STATE_WARMUP
            && incomingMatchState < MATCH_STATE_POSTMATCH )
        match.startAutorecord();

    if ( match.getState() == MATCH_STATE_POSTMATCH )
    {
        // a callvote restart passing after the match has ended re-launches POSTMATCH:
        // stay put so endGame doesn't run twice
        if ( incomingMatchState == MATCH_STATE_POSTMATCH )
            return false;
        if ( mapVote.holding() )
            return false; // the map vote loads the next map itself
        match.stopAutorecord();
    }

    return true;
}

void GT_MatchStateStarted()
{
    switch ( match.getState() )
    {
    case MATCH_STATE_WARMUP:
        HNS_SetUpWarmup();
        break;

    case MATCH_STATE_COUNTDOWN:
        HNS_SetUpCountdown();
        warmupTips.countdownStarted();
        break;

    case MATCH_STATE_PLAYTIME:
        hnsRound.newGame();
        break;

    case MATCH_STATE_POSTMATCH:
        hnsRound.endGame();
        mapVote.start();
        break;

    default:
        break;
    }
}

// the gametype is shutting down cause of a match restart or map change
void GT_Shutdown()
{
}

// The map entities have just been spawned. The level is initialized for
// playing, but nothing has yet started.
void GT_SpawnGametype()
{
    HNS_RemoveMapSounds();
}

///*****************************************************************
/// INIT
///*****************************************************************

void GT_InitGametype()
{
    gametype.title = "Hunters & Seekers";
    gametype.version = "2.0";
    gametype.author = "HNS contributors";

    // no items at all: hiders are unarmed and hunters only have the gunblade
    gametype.spawnableItemsMask = 0;
    gametype.respawnableItemsMask = 0;
    gametype.dropableItemsMask = 0;
    gametype.pickableItemsMask = 0;

    gametype.isTeamBased = true;
    gametype.isRace = false;
    gametype.hasChallengersQueue = false;
    gametype.maxPlayersPerTeam = 0; // uneven by design

    gametype.ammoRespawn = 0;
    gametype.armorRespawn = 0;
    gametype.weaponRespawn = 0;
    gametype.healthRespawn = 0;
    gametype.powerupRespawn = 0;
    gametype.megahealthRespawn = 0;
    gametype.ultrahealthRespawn = 0;

    gametype.readyAnnouncementEnabled = false;
    gametype.scoreAnnouncementEnabled = true;
    gametype.countdownEnabled = false;
    gametype.mathAbortDisabled = false;
    gametype.shootingDisabled = false;
    gametype.infiniteAmmo = false;
    gametype.canForceModels = true;
    gametype.canShowMinimap = true;
    gametype.teamOnlyMinimap = true;
    gametype.removeInactivePlayers = false;

    gametype.mmCompatible = false;
    gametype.spawnpointRadius = 256;

    // instant spawns while players join in warmup; HOLD during rounds
    for ( int t = TEAM_PLAYERS; t < GS_MAX_TEAMS; t++ )
        gametype.setTeamSpawnsystem( t, SPAWNSYSTEM_INSTANT, 0, 0, false );

    // scoreboard: AVATAR Name Clan K D Surv Hunt Hide Ping R (Hunt/Hide = role ELOs)
    G_ConfigString( CS_SCB_PLAYERTAB_LAYOUT, "%a l1 %n 104 %s 32 %i 20 %i 20 %i 30 %s 34 %s 34 %l 26 %r l1" );
    G_ConfigString( CS_SCB_PLAYERTAB_TITLES, "AVATAR Name Clan K D Surv Hunt Hide Ping R" );

    // team names (also makes the team menu show JAEGERS / GEISELN)
    hnsSetTeamNames();

    mediaInit();
    ratings.load();
    mapVote.precache(); // the vote page pak and levelshots, put on the pure list while the map loads

    // commands
    G_RegisterCommand( "kill" ); // hijack suicide, denied during rounds
    G_RegisterCommand( "gametype" );
    G_RegisterCommand( "join" ); // our own join/team selection (auto teams aware)
    G_RegisterCommand( "mapvote" );

    // callvotes
    // replaces the engine's map vote so the vote can tell a forced map change from a nextmap/restart
    G_RegisterCallvote( "map", "<name>", "option", "Changes map" );
    G_RegisterCallvote( "hns_clip_teammates", "<1 or 0>", "bool",
        "Collision inside a team: 1 = teammates collide, 0 = teammates pass through each other" );
    G_RegisterCallvote( "hns_clip_teams", "<1 or 0>", "bool",
        "Collision between teams: 1 = hunters and hiders collide, 0 = they pass through each other" );
    G_RegisterCallvote( "hns_match_time", "<seconds>", "integer",
        "Round time the hiders must survive (seconds)" );
    G_RegisterCallvote( "hns_powered_hiders", "<1 or 0>", "bool",
        "Give hiders a gunblade for boosting/movement only (deals no damage)" );
    G_RegisterCallvote( "hns_seekers", "<1-" + HNS_MAX_SEEKERS + ">", "integer",
        "How many players become hunters (seekers) when auto teams is on" );
    G_RegisterCallvote( "hns_beacon", "<1 or 0>", "bool",
        "GEISELN beacon ping: living hiders emit the 25-health pickup sound at their position every 10 seconds (1 = on)" );
    G_RegisterCallvote( "hns_auto_teams", "<1 or 0>", "bool",
        "1 = hunters are picked automatically by skill rating and rounds are rated; 0 = players pick teams manually and rounds are not rated" );

    // generate + exec the default server config for this gametype
    if ( !G_FileExists( "configs/server/gametypes/" + gametype.name + ".cfg" ) )
    {
        String config;
        config = "// '" + gametype.title + "' gametype configuration file\n"
            + "// This config will be executed each time the gametype is started\n"
            + "\n// map rotation (g_maplist is also the map vote pool; entries not installed are skipped)\n"
            + "set g_maplist \"wfca1 pressure return shredder wca3 haduca1 phca2xl sandboxb5 rustgrad cloudninea2 cal_ca1 cwL1 cwM1 ts_ca1 50u1ca1 aow-fragland_b7-1 oxodm14_130 oxodm19_125 oxodm54_125 whatislovea5\"\n"
            + "set g_maprotation \"0\"\n"
            + "\n// game settings\n"
            + "set g_scorelimit \"5\"\n"
            + "set g_timelimit \"0\"\n"
            + "set g_warmup_timelimit \"1\"\n"
            + "set g_match_extendedtime \"0\"\n"
            + "\n// HNS is melee/tag based: no fall, self or team damage, no stun\n"
            + "set g_allow_falldamage \"0\"\n"
            + "set g_allow_selfdamage \"0\"\n"
            + "set g_allow_teamdamage \"0\"\n"
            + "set g_allow_stun \"0\"\n"
            + "\n// teams are uneven by design (few hunters vs many hiders)\n"
            + "set g_teams_maxplayers \"0\"\n"
            + "set g_teams_allow_uneven \"1\"\n"
            + "\nset g_countdown_time \"5\"\n"
            + "set g_maxtimeouts \"0\"\n"
            + "\n// HNS rules - see also the hns_* callvotes\n"
            + "set hns_match_time \"150\"\n"
            + "set hns_seekers \"1\"\n"
            + "set hns_auto_teams \"1\"\n"
            + "set hns_powered_hiders \"0\"\n"
            + "set hns_clip_teammates \"0\"\n"
            + "set hns_clip_teams \"1\"\n"
            + "set hns_beacon \"1\"\n"
            + "set hns_mapvote \"1\"\n"
            + "set hns_mapvote_time \"15\"\n"
            + "set hns_mapvote_delay \"5\"\n"
            + "\necho \"" + gametype.name + ".cfg executed\"\n";

        G_WriteFile( "configs/server/gametypes/" + gametype.name + ".cfg", config );
        G_Print( "Created default config file for '" + gametype.name + "'\n" );
    }

    G_CmdExecute( "exec configs/server/gametypes/" + gametype.name + ".cfg silent" );

    // sync collision rules to clients after the config has been applied so
    // prediction matches the effective cvar values from the very first frame
    hnsSyncPlayerClip();

    // one-line banner so a failed script load is unmistakable in the log
    G_Print( "Gametype '" + gametype.title + "' initialized: item spawns disabled, "
             + cvarSeekers.integer + " seekers, " + cvarMatchTime.integer + "s rounds, auto teams "
             + ( cvarAutoTeams.boolean ? "on" : "off" ) + "\n" );
}

// When this function is called the weights of items have been reset to their default values,
// this means, the weights *are set*, and what this function does is scaling them depending
// on the current bot status.
bool GT_UpdateBotStatus( Entity @ent )
{
    Entity @goal;
    Bot @bot;

    @bot = @ent.client.getBot();
    if ( @bot == null )
        return false;

    float offensiveStatus = GENERIC_OffensiveStatus( ent );

    // loop all the goal entities
    for ( int i = AI::GetNextGoal( AI::GetRootGoal() ); i != AI::GetRootGoal(); i = AI::GetNextGoal( i ) )
    {
        @goal = @AI::GetGoalEntity( i );

        // by now, always full-ignore not solid entities
        if ( goal.solid == SOLID_NOT )
        {
            bot.setGoalWeight( i, 0 );
            continue;
        }

        if ( @goal.client != null )
        {
            bot.setGoalWeight( i, GENERIC_PlayerWeight( ent, goal ) * 2.5 * offensiveStatus );
            continue;
        }

        // ignore it
        bot.setGoalWeight( i, 0 );
    }

    return true; // handled by the script
}

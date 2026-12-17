// Hunters & Seekers - round state machine
//
// Modelled on JCA's cCARound, adapted for hide-and-seek:
//   PREROUND      -> roles are assigned by rating, hiders scatter (free movement),
//                    hunters are held. Short countdown.
//   ROUND         -> hunters released to knife hiders; clock runs for hns_match_time.
//   ROUNDFINISHED -> round winner announced.
//   POSTROUND     -> team score, ratings and round awards, then back to PREROUND.

class cHNSRound
{
    int state;
    int numRounds;
    uint roundStateStartTime;
    uint roundStateEndTime;
    int countDown;
    int roundWinner; // TEAM_ALPHA, TEAM_BETA or -1 for a draw
    Entity @hiderSpawn;
    Entity @hunterSpawn;

    // snapshot of the round for ratings / stats
    uint roundStartTime;       // levelTime at ROUND entry
    uint roundEndTime;         // timer deadline (ROUND entry + hns_match_time)
    uint roundEndLevelTime;    // levelTime when the round was decided
    int hidersAtStart;
    int hidersAliveAtEnd;
    bool huntersPresent;
    bool hidersPresent;
    bool predictionAnnounced;

    uint beaconNextTime;

    // personal survival scores for the current round, by playerNum: -1 when
    // not scored (not a hider / left the game); 0.5 * survived fraction when
    // caught; 1.0 when the hider survives to the end of the round
    array<double> hiderSurvival;

    cHNSRound()
    {
        this.state = HNS_ROUNDSTATE_NONE;
        this.numRounds = 0;
        this.roundStateStartTime = 0;
        this.roundStateEndTime = 0;
        this.countDown = 0;
        this.roundWinner = -1;
        @this.hiderSpawn = null;
        @this.hunterSpawn = null;
        this.roundStartTime = 0;
        this.roundEndTime = 0;
        this.roundEndLevelTime = 0;
        this.hidersAtStart = 0;
        this.hidersAliveAtEnd = 0;
        this.huntersPresent = false;
        this.hidersPresent = false;
        this.predictionAnnounced = false;
        this.beaconNextTime = 0;
        this.hiderSurvival.resize( HNS_MAX_CLIENTS );
        for ( uint i = 0; i < this.hiderSurvival.length(); i++ )
            this.hiderSurvival[i] = -1.0;
    }

    ~cHNSRound()
    {
    }

    // hiders start on a random spawn point, hunters on the furthest one
    void setupSpawnPoints()
    {
        String className( "info_player_deathmatch" );
        Entity @spot1;
        Entity @spawn;
        float dist, bestDistance;

        @spot1 = @GENERIC_SelectBestRandomSpawnPoint( null, className );
        @this.hiderSpawn = @spot1;

        array<Entity@> @spawns = G_FindByClassname( className );
        @this.hunterSpawn = null;
        bestDistance = 0;

        for ( uint i = 0; i < spawns.size(); i++ )
        {
            @spawn = spawns[i];
            if ( @spot1 != null )
                dist = spot1.origin.distance( spawn.origin );
            else
                dist = 0;

            if ( dist > bestDistance || @this.hunterSpawn == null )
            {
                bestDistance = dist;
                @this.hunterSpawn = @spawn;
            }
        }
    }

    // begin a fresh match (clear scores and script stats, then start the first round)
    void newGame()
    {
        gametype.readyAnnouncementEnabled = false;
        gametype.scoreAnnouncementEnabled = true;
        gametype.countdownEnabled = false;

        // set spawnsystem type to not respawn the players when they die
        for ( int team = TEAM_PLAYERS; team < GS_MAX_TEAMS; team++ )
            gametype.setTeamSpawnsystem( team, SPAWNSYSTEM_HOLD, 0, 0, true );

        // clear team and engine player stats
        Team @team;
        Entity @ent;

        for ( int t = TEAM_PLAYERS; t < GS_MAX_TEAMS; t++ )
        {
            @team = @G_GetTeam( t );
            team.stats.clear();

            for ( int j = 0; @team.ent( j ) != null; j++ )
            {
                @ent = @team.ent( j );
                if ( @ent.client != null )
                    ent.client.stats.clear();
            }
        }

        hnsStats.resetAll();
        hnsResetRoleHistory();
        ratings.roundCancelled();

        this.numRounds = 0;
        this.newRound();
    }

    void endGame()
    {
        ratings.roundCancelled();
        this.newRoundState( HNS_ROUNDSTATE_NONE );
        GENERIC_SetUpEndMatch();
    }

    void newRound()
    {
        G_RemoveDeadBodies();
        G_RemoveAllProjectiles();

        this.newRoundState( HNS_ROUNDSTATE_PREROUND );
        this.numRounds++;
    }

    // cancel the current round without scoring it (e.g. an engine team rebalance)
    void cancelRound()
    {
        ratings.roundCancelled();

        if ( this.state == HNS_ROUNDSTATE_ROUND )
        {
            this.roundWinner = -1;
            this.roundEndLevelTime = levelTime;
            this.hidersAliveAtEnd = hnsAliveCount( HNS_HIDER_TEAM );
            G_CenterPrintMsg( null, S_COLOR_YELLOW + "Round cancelled!" );
            this.newRoundState( HNS_ROUNDSTATE_ROUNDFINISHED );
        }
    }

    void newRoundState( int newState )
    {
        if ( newState > HNS_ROUNDSTATE_POSTROUND )
        {
            this.newRound();
            return;
        }

        this.state = newState;
        this.roundStateStartTime = levelTime;

        switch ( this.state )
        {
        case HNS_ROUNDSTATE_NONE:
            this.roundStateEndTime = 0;
            this.roundEndTime = 0;
            this.countDown = 0;
            this.roundWinner = -1;
            match.setClockOverride( 0 );
            break;

        case HNS_ROUNDSTATE_PREROUND:
        {
            this.roundStateEndTime = levelTime + HNS_PREROUND_TIME;
            this.countDown = 5;
            this.roundEndTime = 0;
            this.roundWinner = -1;
            this.predictionAnnounced = false;

            // the hunt has not started yet
            gametype.shootingDisabled = true;
            gametype.removeInactivePlayers = false;
            match.setClockOverride( 0 );

            hnsTelefragRevive.reset();
            ratings.roundCancelled();
            this.setupSpawnPoints();

            // assign hunter/hider roles by rating (no-op with auto teams off),
            // then respawn everyone at their team's spawn point
            hnsAssignRoles();

            hnsRespawnAllPlayers();
            hnsApplyPreFreeze(); // hiders restored, hunters held
            hnsAnnounceRoles();
            break;
        }

        case HNS_ROUNDSTATE_ROUND:
        {
            gametype.shootingDisabled = false;
            gametype.removeInactivePlayers = true;
            this.countDown = 0;
            this.roundStateEndTime = 0;
            this.predictionAnnounced = true;

            // clamp the round timelimit to sane values
            int timelimit = cvarMatchTime.integer;
            if ( timelimit < 15 )
                timelimit = 15;
            if ( timelimit > 900 )
                timelimit = 900;

            this.roundStartTime = levelTime;
            this.roundEndTime = levelTime + uint( timelimit ) * 1000;
            this.roundEndLevelTime = levelTime;

            this.hidersAtStart = hnsAliveCount( HNS_HIDER_TEAM );
            this.huntersPresent = ( hnsAliveCount( HNS_HUNTER_TEAM ) > 0 );
            this.hidersPresent = ( this.hidersAtStart > 0 );
            this.hidersAliveAtEnd = this.hidersAtStart;
            for ( uint i = 0; i < this.hiderSurvival.length(); i++ )
                this.hiderSurvival[i] = -1.0;

            // first beacon pulse lands one interval into the round, so hiders
            // get a grace period after FIGHT before their position leaks
            this.beaconNextTime = levelTime + uint( HNS_BEACON_INTERVAL ) * 1000;

            // release everyone
            hnsEnableMovement();

            ratings.roundStarted();

            G_AnnouncerSound( null, sndHnsFight, GS_MAX_TEAMS, false, null );
            G_CenterPrintMsg( null, S_COLOR_ORANGE + "FIGHT!" );

            // hand out objectives
            Team @hunters = @G_GetTeam( HNS_HUNTER_TEAM );
            for ( int i = 0; @hunters.ent( i ) != null; i++ )
                G_CenterPrintMsg( hunters.ent( i ), S_COLOR_RED + "KNIFE ALL THE HIDERS!" );

            Team @hiders = @G_GetTeam( HNS_HIDER_TEAM );
            for ( int i = 0; @hiders.ent( i ) != null; i++ )
                G_CenterPrintMsg( hiders.ent( i ), S_COLOR_GREEN + "HIDE! SURVIVE THE TIMER!" );
            break;
        }

        case HNS_ROUNDSTATE_ROUNDFINISHED:
            gametype.shootingDisabled = true;
            this.roundStateEndTime = levelTime + HNS_ROUNDFINISHED_TIME;
            this.countDown = 0;
            this.roundEndTime = 0;
            match.setClockOverride( 0 );
            break;

        case HNS_ROUNDSTATE_POSTROUND:
        {
            this.roundStateEndTime = levelTime + HNS_POSTROUND_TIME;
            this.roundEndTime = 0;
            match.setClockOverride( 0 );

            // dominance margin for the rating update (also the basis of the
            // scoreAlpha value the old prominence scoring used); the rating
            // itself scores win/loss and only scales its move by this margin
            double dominance = this.computeScoreAlpha();

            // add the round win to the winning team and announce it
            if ( this.roundWinner == TEAM_ALPHA )
            {
                G_GetTeam( TEAM_ALPHA ).stats.addScore( 1 );
                G_AnnouncerSound( null, hnsRandomSound( sndHnsTeamWin01, sndHnsTeamWin02 ), TEAM_ALPHA, false, null );
                G_AnnouncerSound( null, hnsRandomSound( sndHnsTeamLose01, sndHnsTeamLose02 ), TEAM_BETA, false, null );
            }
            else if ( this.roundWinner == TEAM_BETA )
            {
                G_GetTeam( TEAM_BETA ).stats.addScore( 1 );
                G_AnnouncerSound( null, hnsRandomSound( sndHnsTeamWin01, sndHnsTeamWin02 ), TEAM_BETA, false, null );
                G_AnnouncerSound( null, hnsRandomSound( sndHnsTeamLose01, sndHnsTeamLose02 ), TEAM_ALPHA, false, null );
            }

            // scoreboard: surviving hiders bank a "Survived" for a GEISELN win
            if ( this.roundWinner == TEAM_BETA )
            {
                Team @hiders = @G_GetTeam( TEAM_BETA );
                for ( int i = 0; @hiders.ent( i ) != null; i++ )
                {
                    Entity @ent = @hiders.ent( i );
                    if ( !ent.isGhosting() && ent.health > 0 )
                        hnsStats.addSurvived( ent.playerNum );
                }
            }

            // round win award for the winning side's living players
            if ( this.roundWinner == TEAM_ALPHA || this.roundWinner == TEAM_BETA )
            {
                Team @teamWinner = @G_GetTeam( this.roundWinner );
                for ( int i = 0; @teamWinner.ent( i ) != null; i++ )
                {
                    Entity @ent = @teamWinner.ent( i );
                    if ( !ent.isGhosting() && @ent.client != null )
                        ent.client.addAward( S_COLOR_GREEN + "Round win!" );
                }
            }

            // surviving hiders get the full personal survival score
            Team @hidersEnd = @G_GetTeam( HNS_HIDER_TEAM );
            for ( int i = 0; @hidersEnd.ent( i ) != null; i++ )
            {
                Entity @ent = @hidersEnd.ent( i );
                if ( !ent.isGhosting() && ent.health > 0 )
                {
                    int p = ent.playerNum;
                    if ( p >= 0 && p < int( this.hiderSurvival.length() ) && this.hiderSurvival[p] < 0.0 )
                        this.hiderSurvival[p] = 1.0;
                }
            }

            ratings.roundFinished( this.roundWinner, dominance, this.hiderSurvival );
            break;
        }

        default:
            break;
        }
    }

    // The hunters' rating score for the round, in [0, 1]; hiders get 1 - this.
    // Winner gets 0.75-1.0 and the loser the rest:
    //   hunters win -> 1.0 for an instant wipe, 0.75 if the last hider falls at
    //                  the buzzer (how much of the round timer was left)
    //   hiders win  -> 1.0 for a timer win with every hider alive, 0.75 with
    //                  one survivor (fraction of hiders still alive at the end)
    //   draw        -> 0.5
    double computeScoreAlpha()
    {
        if ( this.roundWinner == TEAM_ALPHA )
        {
            double duration = ( this.roundEndTime > this.roundStartTime ) ? double( this.roundEndTime - this.roundStartTime ) : 1.0;
            double remaining = ( this.roundEndTime > this.roundEndLevelTime ) ? double( this.roundEndTime - this.roundEndLevelTime ) : 0.0;
            double t = remaining / duration;
            if ( t < 0.0 )
                t = 0.0;
            if ( t > 1.0 )
                t = 1.0;
            return 0.75 + 0.25 * t;
        }

        if ( this.roundWinner == TEAM_BETA )
        {
            double frac = ( this.hidersAtStart > 0 ) ? double( this.hidersAliveAtEnd ) / double( this.hidersAtStart ) : 0.0;
            if ( frac < 0.0 )
                frac = 0.0;
            if ( frac > 1.0 )
                frac = 1.0;
            return 1.0 - ( 0.75 + 0.25 * frac );
        }

        return 0.5;
    }

    // Called when the round is decided (all hiders dead, all hunters dead, or timer).
    void hnsRoundWonBy( int winner )
    {
        if ( this.state != HNS_ROUNDSTATE_ROUND )
            return;

        this.roundWinner = winner;
        this.roundEndLevelTime = levelTime;
        this.hidersAliveAtEnd = hnsAliveCount( HNS_HIDER_TEAM );

        if ( winner == TEAM_ALPHA )
            G_CenterPrintMsg( null, S_COLOR_RED + "JAEGERS WIN THE ROUND!" );
        else if ( winner == TEAM_BETA )
            G_CenterPrintMsg( null, S_COLOR_GREEN + "GEISELN WIN THE ROUND!" );
        else
            G_CenterPrintMsg( null, S_COLOR_YELLOW + "No contest!" );

        this.newRoundState( HNS_ROUNDSTATE_ROUNDFINISHED );
    }

    void checkRoundEnd()
    {
        int aliveHunters = hnsAliveCount( HNS_HUNTER_TEAM );
        int aliveHiders = hnsAliveCount( HNS_HIDER_TEAM );

        if ( this.huntersPresent && this.hidersPresent )
        {
            // every hider has been found: the hunters win
            if ( aliveHiders == 0 )
            {
                this.hnsRoundWonBy( TEAM_ALPHA );
                return;
            }

            // no hunters left alive: the hiders win
            if ( aliveHunters == 0 )
            {
                this.hnsRoundWonBy( TEAM_BETA );
                return;
            }
        }

        // round timer hit
        if ( this.roundEndTime != 0 && levelTime > this.roundEndTime )
        {
            if ( this.huntersPresent && this.hidersPresent && aliveHiders > 0 )
            {
                this.hnsRoundWonBy( TEAM_BETA );
            }
            else
            {
                // no hunters or no hiders to start with: no contest
                this.roundWinner = -1;
                this.roundEndLevelTime = levelTime;
                this.hidersAliveAtEnd = aliveHiders;
                G_CenterPrintMsg( null, S_COLOR_YELLOW + "No contest!" );
                this.newRoundState( HNS_ROUNDSTATE_ROUNDFINISHED );
            }
        }
    }

    void think()
    {
        if ( this.state == HNS_ROUNDSTATE_NONE )
            return;

        if ( match.getState() != MATCH_STATE_PLAYTIME )
        {
            this.endGame();
            return;
        }

        if ( this.roundStateEndTime != 0 )
        {
            if ( this.roundStateEndTime < levelTime )
            {
                this.newRoundState( this.state + 1 );
                return;
            }

            if ( this.countDown > 0 )
            {
                // we can't use the automatic countdown announces because they are based on the
                // matchstate timelimit, and prerounds don't use it. So, fire the announces "by hand".
                int remainingSeconds = int( ( this.roundStateEndTime - levelTime ) * 0.001f ) + 1;
                if ( remainingSeconds < 0 )
                    remainingSeconds = 0;

                if ( remainingSeconds < this.countDown )
                {
                    this.countDown = remainingSeconds;

                    if ( this.countDown == 4 )
                    {
                        G_AnnouncerSound( null, sndHnsReady, GS_MAX_TEAMS, false, null );
                    }
                    else if ( this.countDown <= 3 )
                    {
                        int soundIndex = G_SoundIndex( "sounds/announcer/countdown/" + this.countDown + "_0" + ( 1 + ( rand() & 1 ) ) );
                        G_AnnouncerSound( null, soundIndex, GS_MAX_TEAMS, false, null );
                    }
                    G_CenterPrintMsg( null, String( this.countDown ) );
                }
            }
        }

        if ( this.state == HNS_ROUNDSTATE_PREROUND )
        {
            if ( !this.predictionAnnounced )
            {
                this.predictionAnnounced = true;
                ratings.announceWinChance();
            }

            hnsTelefragRevive.think();
            hnsFreezeHunters();
        }
        else if ( this.state == HNS_ROUNDSTATE_ROUND )
        {
            // round clock on the HUD
            if ( this.roundEndTime > levelTime )
                match.setClockOverride( this.roundEndTime - levelTime );
            else
                match.setClockOverride( 0 );

            // GEISELN beacon: every living hider pulses the stock pickup sound
            if ( levelTime >= this.beaconNextTime )
            {
                this.beaconNextTime = levelTime + uint( HNS_BEACON_INTERVAL ) * 1000;
                this.beaconPulse();
            }

            this.checkRoundEnd();
        }
    }

    // GEISELN beacon: every living hider emits the stock 25-health pickup ping
    // at their own position. Dead and ghosting hiders are skipped. Silenced
    // while hns_beacon is 0 (callvotable).
    void beaconPulse()
    {
        if ( !cvarBeacon.boolean )
            return;

        Team @hiders = @G_GetTeam( HNS_HIDER_TEAM );

        for ( int i = 0; @hiders.ent( i ) != null; i++ )
        {
            Entity @ent = @hiders.ent( i );

            if ( ent.isGhosting() || ent.health <= 0 )
                continue;

            G_Sound( @ent, CHAN_MUZZLEFLASH, sndHnsBeacon, ATTN_NORM );
        }
    }

    // a player has been killed; called from the "kill" score event
    void playerKilled( Entity @target, Entity @attacker, Entity @inflictor, int mod )
    {
        if ( @target == null || @target.client == null )
            return;

        if ( match.getState() != MATCH_STATE_PLAYTIME )
            return;

        hnsStats.addDeath( target.playerNum );

        if ( this.state != HNS_ROUNDSTATE_ROUND )
            return;

        bool attackerIsClient = ( @attacker != null && @attacker.client != null && @attacker != @target );
        bool validKill = attackerIsClient && attacker.team == HNS_HUNTER_TEAM && target.team == HNS_HIDER_TEAM;

        if ( validKill )
        {
            hnsStats.addKill( attacker.playerNum );
            attacker.client.addAward( S_COLOR_RED + "Hider knifed!" );
        }

        // personal survival score for the individual hider rating update
        if ( target.team == HNS_HIDER_TEAM )
        {
            int p = target.playerNum;
            if ( p >= 0 && p < int( this.hiderSurvival.length() ) && this.hiderSurvival[p] < 0.0 )
            {
                double frac = 0.0;
                if ( this.roundEndTime > this.roundStartTime )
                    frac = double( levelTime - this.roundStartTime ) / double( this.roundEndTime - this.roundStartTime );
                if ( frac < 0.0 )
                    frac = 0.0;
                if ( frac > 1.0 )
                    frac = 1.0;
                this.hiderSurvival[p] = HNS_SURVIVAL_CAUGHT_SCALE * frac;
            }
        }

        // win check is done every frame in think() (the dying player is still
        // listed as alive during the score event)
    }
}

cHNSRound hnsRound;

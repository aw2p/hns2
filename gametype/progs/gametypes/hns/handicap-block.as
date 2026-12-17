// Handicap block (port of JCA's HandicapBlock).
//
// The engine's "handicap" userinfo setting scales down the damage a player
// deals. HNS relies on the hunter's weak gunblade slash always dealing exactly
// 50 damage to a 50hp hider, i.e. a one-hit kill, so anyone with a handicap
// set is moved to spectator until they set it back to 0.

class HandicapBlock
{
    array<int> pending;

    HandicapBlock()
    {
        this.pending.resize( 0 );
    }

    // Mirrors the engine: values outside [0, 90] are ignored (treated as 0).
    int handicapOf( Client @client )
    {
        int h = client.getUserInfoKey( "handicap" ).toInt();
        return ( h > 0 && h <= 90 ) ? h : 0;
    }

    void check( Client @client )
    {
        if ( @client == null || client.isBot() )
            return;
        if ( client.team != TEAM_ALPHA && client.team != TEAM_BETA )
            return;
        if ( this.handicapOf( client ) == 0 )
            return;

        // Moving the player from inside a callback could re-enter it, so do it in think().
        if ( this.pending.find( client.playerNum ) < 0 )
            this.pending.insertLast( client.playerNum );
    }

    // Called from GT_PlayerRespawn.
    void playerRespawned( Entity @ent )
    {
        this.check( ent.client );
    }

    // Called from GT_ScoreEvent on "userinfochanged" (the handicap command changes userinfo).
    void userinfoChanged( Client @client )
    {
        this.check( client );
    }

    // Called every frame from GT_ThinkRules.
    void think()
    {
        for ( uint i = 0; i < this.pending.length(); i++ )
        {
            Client @client = @G_GetClient( this.pending[i] );
            if ( @client == null || client.state() < CS_SPAWNED )
                continue;
            if ( client.team != TEAM_ALPHA && client.team != TEAM_BETA )
                continue;
            if ( this.handicapOf( client ) == 0 )
                continue;

            client.team = TEAM_SPECTATOR;
            client.respawn( true );
            client.printMessage( S_COLOR_YELLOW + "Handicap is disabled on this server. Type "
                + S_COLOR_WHITE + "handicap 0" + S_COLOR_YELLOW + " in the console to play.\n" );
            G_PrintMsg( null, displayName( client ) + S_COLOR_YELLOW + " was moved to spectator for using a handicap\n" );
        }
        this.pending.resize( 0 );
    }
}

HandicapBlock hnsHandicapBlock;

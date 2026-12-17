// Respawns players telefragged at the start of a round (port of JCA's
// telefrag-revive.as).
//
// At PREROUND both teams respawn on one anchor each (cHNSRound.setupSpawnPoints:
// hiders on a random spawn, hunters on the furthest one). The engine's
// G_OffsetSpawnPoint tries to move everyone clear, but on cramped maps every
// try can fail and then KillBox telefrags whoever is already standing there,
// teammates included. Hiders are especially at risk with many players on one
// spawn point.
//
// So anyone telefragged by anyone within HNS_TELEFRAG_REVIVE_WINDOW_MS of the
// round's PREROUND starting is respawned next frame (not from inside the
// engine's damage code), at most HNS_TELEFRAG_REVIVE_MAX times per player per
// round so a chain of telefrags can't loop.

const uint HNS_TELEFRAG_REVIVE_WINDOW_MS = 500;
const int HNS_TELEFRAG_REVIVE_MAX = 3;

class TelefragRevive
{
    array<bool> revive;
    array<int> revives;

    TelefragRevive()
    {
        this.revive.resize( HNS_MAX_CLIENTS );
        this.revives.resize( HNS_MAX_CLIENTS );
        this.reset();
    }

    // Called on the switch to PREROUND.
    void reset()
    {
        for ( uint i = 0; i < this.revive.length(); i++ )
        {
            this.revive[i] = false;
            this.revives[i] = 0;
        }
    }

    void resetPlayer( int playerNum )
    {
        if ( playerNum < 0 || playerNum >= int( this.revive.length() ) )
            return;
        this.revive[playerNum] = false;
        this.revives[playerNum] = 0;
    }

    bool inWindow()
    {
        return hnsRound.state == HNS_ROUNDSTATE_PREROUND
            && levelTime - hnsRound.roundStateStartTime <= HNS_TELEFRAG_REVIVE_WINDOW_MS;
    }

    // From the "kill" score event.
    void playerKilled( Entity @target, int mod )
    {
        if ( mod != MOD_TELEFRAG || !this.inWindow() )
            return;
        if ( @target == null || @target.client == null )
            return;

        int n = target.playerNum;
        if ( n >= 0 && n < int( this.revive.length() ) && this.revives[n] < HNS_TELEFRAG_REVIVE_MAX )
            this.revive[n] = true; // respawn next frame, not from inside the engine's damage code
    }

    // Called every PREROUND frame.
    void think()
    {
        int limit = int( this.revive.length() );
        if ( maxClients < limit )
            limit = maxClients;

        for ( int i = 0; i < limit; i++ )
        {
            if ( !this.revive[i] )
                continue;

            this.revive[i] = false;
            if ( hnsRound.state != HNS_ROUNDSTATE_PREROUND )
                continue;

            Entity @ent = @G_GetClient( i ).getEnt();
            if ( @ent != null && ent.inuse && ent.team >= TEAM_ALPHA )
            {
                this.revives[i]++;
                ent.client.respawn( false );
            }
        }
    }
}

TelefragRevive hnsTelefragRevive;

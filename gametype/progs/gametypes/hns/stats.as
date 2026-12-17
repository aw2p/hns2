// Per-match HNS stats tracked by the script so they survive the engine's
// stat wipe on every team change (players swap hunter/hider roles between
// rounds when auto teams is on).
//
//   Kills    - hiders knifed while hunting (JAEGERS)
//   Deaths   - times died during a round
//   Survived - rounds survived to the timer as a GEISELN (hider round wins)

class HNSStatsTracker
{
    array<int> kills;
    array<int> deaths;
    array<int> survived;

    HNSStatsTracker()
    {
        this.kills.resize( HNS_MAX_CLIENTS );
        this.deaths.resize( HNS_MAX_CLIENTS );
        this.survived.resize( HNS_MAX_CLIENTS );
        this.resetAll();
    }

    void resetAll()
    {
        for ( uint i = 0; i < this.kills.length(); i++ )
        {
            this.kills[i] = 0;
            this.deaths[i] = 0;
            this.survived[i] = 0;
        }
    }

    // Forget a player's totals (connect/disconnect: the slot may be reused).
    void resetPlayer( int playerNum )
    {
        if ( playerNum < 0 || playerNum >= int( this.kills.length() ) )
            return;
        this.kills[playerNum] = 0;
        this.deaths[playerNum] = 0;
        this.survived[playerNum] = 0;
    }

    void addKill( int playerNum )
    {
        if ( playerNum < 0 || playerNum >= int( this.kills.length() ) )
            return;
        this.kills[playerNum]++;
    }

    void addDeath( int playerNum )
    {
        if ( playerNum < 0 || playerNum >= int( this.deaths.length() ) )
            return;
        this.deaths[playerNum]++;
    }

    void addSurvived( int playerNum )
    {
        if ( playerNum < 0 || playerNum >= int( this.survived.length() ) )
            return;
        this.survived[playerNum]++;
    }

    int getKills( int playerNum )
    {
        if ( playerNum < 0 || playerNum >= int( this.kills.length() ) )
            return 0;
        return this.kills[playerNum];
    }

    int getDeaths( int playerNum )
    {
        if ( playerNum < 0 || playerNum >= int( this.deaths.length() ) )
            return 0;
        return this.deaths[playerNum];
    }

    int getSurvived( int playerNum )
    {
        if ( playerNum < 0 || playerNum >= int( this.survived.length() ) )
            return 0;
        return this.survived[playerNum];
    }
}

HNSStatsTracker hnsStats;

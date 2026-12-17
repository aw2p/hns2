// End-of-game map vote, ported from JCA (jazcash/jca) for HNS.
//
// When a match finishes (POSTMATCH), three random maps from g_maplist (never
// the current one; if the rotation has fewer than 2 other maps, every installed
// map is used instead) are offered to everyone on the server. The most votes
// wins, a tie goes to a random one of the tied maps, and no votes at all to a
// random one of the three. The result is shown for a couple of seconds and
// then the script loads the winning map with "gamemap".
//
// The menu is our own UI page, ui/porkui/hns_mapvote_v1.rml, shipped in
// hns_mapvote_v1.pk3 and opened with the "meop" game command, exactly like
// JCA's page. The pictures are in hns_levelshots_v1.pk3 at
// gfx/hns_levelshots/<map>.jpg (built from JCA's levelshots); a map without
// one falls back to its own levelshots/<map>.jpg if present, else the game's
// "unknown map" picture. Both paks are put on the pure list at map load via
// precache() so clients can download them.
//
// Without the asset paks the vote still works using the stock custom menu
// ("mecu", plain stacked names); `hns_mapvote_page 0` forces that fallback.
//
// The script can't set the engine's next map (level.forcemap), so when the
// vote closes it runs "gamemap <winner>" itself. Until then GT_MatchStateFinished
// holds POSTMATCH (holding()).
//
// `callvote map <name>` is taken over here (G_RegisterCallvote in
// GT_InitGametype replaces the engine's): it ends the match if it's still on,
// skips the vote for that match end, and loads the chosen map after the result
// message, the same way a won vote does.

Cvar hns_mapvote( "hns_mapvote", "1", CVAR_ARCHIVE );              // 0 turns the vote off
Cvar hns_mapvote_time( "hns_mapvote_time", "15", CVAR_ARCHIVE );   // seconds the vote stays open
Cvar hns_mapvote_delay( "hns_mapvote_delay", "5", CVAR_ARCHIVE );  // seconds of final scoreboard before the vote page
Cvar hns_mapvote_page( "hns_mapvote_page", "1", CVAR_ARCHIVE );    // 0 uses the stock menu with plain names

const uint MAPVOTE_CHOICES = 3;
const uint MAPVOTE_RESULT_MS = 2000; // the result is shown this long before the map loads
const String MAPVOTE_PAGE = "hns_mapvote_v1"; // the page in hns_mapvote_v1.pk3
const String LEVELSHOTS_DIR = "gfx/hns_levelshots/"; // DIR in hns_levelshots_v1.pk3, and the page
const String LEVELSHOTS_PROBE = LEVELSHOTS_DIR + "hns_levelshots_v1.txt"; // only in the levelshots pak

// Live tally for the page's vote bars: "<votes 1> <votes 2> <votes 3> <voters>", or "" when no vote
// is on. CS_GENERAL and +1 are the alive counts (GT_ThinkRules). The UI script has no name for
// CS_GENERAL, so showMenu passes the index to the page, which polls it (game.cs).
const int MAPVOTE_CS = CS_GENERAL + 2;
// each choice's title (MAPVOTE_TITLE_CS + i), "" when unknown (HNS has no map titles, the page
// then shows the file name); kept for the page's title polling in hns_mapvote_v1.rml
const int MAPVOTE_TITLE_CS = MAPVOTE_CS + 1;

class MapVote
{
    array<String> choices;
    array<int> votes( maxClients ); // per client: choice index, or -1
    bool open = false;
    bool done = false;    // result announced, waiting to load
    bool forcing = false; // set by callvotePassed only around its own launchState(POSTMATCH): no vote for that one
    bool shown = false;   // the page has been sent (open stays true from the end of the game)
    uint openedAt = 0;
    String published = ""; // last value set on MAPVOTE_CS
    uint doneAt = 0;
    String winner;

    // call from GT_InitGametype: G_PureFile only works while the map is loading
    void precache()
    {
        String probe = "ui/porkui/" + MAPVOTE_PAGE + ".rml"; // any file in the page pak
        if ( G_FileExists( probe ) )
            G_PureFile( probe );
        if ( G_FileExists( LEVELSHOTS_PROBE ) )
            G_PureFile( LEVELSHOTS_PROBE );
    }

    // GT_MatchStateFinished returns false while this is true, so POSTMATCH doesn't end
    bool holding()
    {
        return this.open || this.done;
    }

    bool isVoter( Client @client )
    {
        return @client != null && !client.isBot() && client.state() >= CS_SPAWNED;
    }

    int humans()
    {
        int n = 0;
        for ( int i = 0; i < maxClients; i++ )
        {
            if ( this.isVoter( G_GetClient( i ) ) )
                n++;
        }
        return n;
    }

    // call when POSTMATCH starts
    void start()
    {
        this.open = false;
        this.done = false;
        this.shown = false;
        this.publish( false );
        if ( this.forcing || hns_mapvote.integer == 0 || this.humans() == 0 )
            return;

        String current = Cvar( "mapname", "", 0 ).string.tolower();
        array<String> pool;

        // first the rotation (g_maplist), never the current map; entries that
        // aren't installed on this server are skipped (the engine's spelling wins)
        array<String @> @maps = StringUtils::Split( Cvar( "g_maplist", "", 0 ).string, " " );
        for ( uint i = 0; i < maps.length(); i++ )
        {
            String m = maps[i].trim();
            if ( m.empty() || m.tolower() == current )
                continue;
            String installed = this.findMap( m );
            if ( installed.empty() )
                continue;
            m = installed;
            bool dup = false;
            for ( uint j = 0; j < pool.length(); j++ )
            {
                if ( pool[j].tolower() == m.tolower() )
                    dup = true;
            }
            if ( !dup )
                pool.insertLast( m );
        }

        // local games often have no rotation set: offer all installed maps instead
        if ( pool.length() < 2 )
        {
            for ( int i = 0; ; i++ )
            {
                const String @installed = ML_GetMapByNum( i );
                if ( @installed == null || installed.empty() )
                    break;
                String m = installed;
                if ( m.empty() || m.tolower() == current )
                    continue;
                bool dup = false;
                for ( uint j = 0; j < pool.length(); j++ )
                {
                    if ( pool[j].tolower() == m.tolower() )
                        dup = true;
                }
                if ( !dup )
                    pool.insertLast( m );
            }
        }

        if ( pool.length() < 2 )
            return;

        this.choices.resize( 0 );
        while ( this.choices.length() < MAPVOTE_CHOICES && pool.length() > 0 )
        {
            uint k = uint( rand() ) % pool.length();
            this.choices.insertLast( pool[k] );
            pool.removeAt( k );
        }
        for ( int i = 0; i < maxClients; i++ )
            this.votes[i] = -1;

        this.open = true;
        this.shown = false;
        this.openedAt = levelTime; // think() shows the page after hns_mapvote_delay
    }

    // the page and the chat line, once the final scoreboard has had its hns_mapvote_delay
    void show()
    {
        this.shown = true;
        this.openedAt = levelTime; // hns_mapvote_time counts from here
        this.publish( true ); // before the page goes out, so its first poll has the tally
        for ( uint i = 0; i < MAPVOTE_CHOICES; i++ )
            G_ConfigString( MAPVOTE_TITLE_CS + int( i ), "" );

        String list = "";
        for ( uint i = 0; i < this.choices.length(); i++ )
            list += ( i > 0 ? "^7, " : "" ) + "^3" + ( i + 1 ) + "^7 " + this.choices[i];
        G_PrintMsg( null, "^7Vote for the next map: " + list
            + "^7. Click one, or type ^3mapvote <number>^7 in the console.\n" );

        for ( int i = 0; i < maxClients; i++ )
        {
            Client @client = G_GetClient( i );
            if ( this.isVoter( client ) )
                this.showMenu( client );
        }
    }

    bool hasPage()
    {
        return G_FileExists( "ui/porkui/" + MAPVOTE_PAGE + ".rml" );
    }

    // a levelshot in any pak the server has (ours, or the map's own; the renderer tries tga/jpg/png)
    bool hasLevelshot( const String &in map )
    {
        String base = "levelshots/" + map;
        return G_FileExists( base + ".jpg" ) || G_FileExists( base + ".png" ) || G_FileExists( base + ".tga" );
    }

    // the page's <pics> character for a map: "1" our picture (LEVELSHOTS_DIR), "2" only the
    // map's own levelshot (at levelshots/<map>), "0" none (the game's unknown-map picture).
    String pictureCode( const String &in map )
    {
        if ( G_FileExists( LEVELSHOTS_DIR + map + ".jpg" ) )
            return "1";
        return this.hasLevelshot( map ) ? "2" : "0";
    }

    void showMenu( Client @client )
    {
        String cmd;
        if ( hns_mapvote_page.integer != 0 && this.hasPage() )
        {
            cmd = "meop " + MAPVOTE_PAGE;
            for ( uint i = 0; i < this.choices.length(); i++ )
                cmd += " \"" + this.choices[i] + "\"";
            cmd += " " + MAPVOTE_CS + " ";
            for ( uint i = 0; i < this.choices.length(); i++ )
                cmd += this.pictureCode( this.choices[i] );
        }
        else
        {
            cmd = "mecu \"Vote for the next map\"";
            for ( uint i = 0; i < this.choices.length(); i++ )
                cmd += " \"" + this.choices[i] + "\" \"mapvote " + ( i + 1 ) + "\"";
        }
        client.execGameCommand( cmd );
    }

    int count( int choice )
    {
        int n = 0;
        for ( int i = 0; i < maxClients; i++ )
        {
            if ( this.votes[i] == choice && this.isVoter( G_GetClient( i ) ) )
                n++;
        }
        return n;
    }

    // keeps MAPVOTE_CS up to date; configstrings go to every client, so only set it on a change
    void publish( bool on )
    {
        String value = "";
        if ( on )
        {
            for ( uint i = 0; i < this.choices.length(); i++ )
                value += this.count( int( i ) ) + " ";
            value += this.humans();
        }
        if ( value != this.published )
        {
            this.published = value;
            G_ConfigString( MAPVOTE_CS, value );
        }
    }

    String tally()
    {
        String s = "";
        for ( uint i = 0; i < this.choices.length(); i++ )
            s += ( i > 0 ? "   " : "" ) + "^7" + this.choices[i] + " ^3" + this.count( int( i ) );
        return s;
    }

    // the "mapvote <n>" client command
    void cmdVote( Client @client, const String &in arg )
    {
        if ( @client == null )
            return;

        if ( !this.open )
        {
            client.printMessage( "There's no map vote right now.\n" );
            return;
        }
        if ( arg.empty() )
        {
            if ( this.shown )
                this.showMenu( client ); // reopen the menu
            return;
        }
        int n = arg.toInt();
        if ( n < 1 || n > int( this.choices.length() ) )
        {
            client.printMessage( "Usage: mapvote 1-" + this.choices.length() + "\n" );
            return;
        }
        int prev = this.votes[client.playerNum];
        this.votes[client.playerNum] = n - 1;
        if ( prev != n - 1 )
        {
            // votes are secret: nobody is told who voted for what, only the totals
            client.printMessage( "You voted for ^3" + this.choices[n - 1] + "\n" );
            if ( hns_mapvote_page.integer == 0 || !this.hasPage() )
                G_CenterPrintMsg( null, this.tally() ); // the page shows bars instead
        }
    }

    // the engine's spelling of an installed map, or "" if there's none by that name (any case)
    String findMap( const String &in name )
    {
        String want = name.tolower();
        for ( int i = 0; ; i++ )
        {
            const String @map = ML_GetMapByNum( i );
            if ( @map == null || map.empty() )
                return "";
            if ( map.tolower() == want )
                return map;
        }
        return "";
    }

    // "callvotevalidate map <name>": the engine's checks, minus the map pool.
    // The engine also calls this every frame while the vote runs, so it prints only when the vote is invalid.
    bool validateCallvote( Client @client, const String &in arg )
    {
        String name = arg.trim();
        if ( name.empty() )
        {
            if ( @client != null )
                client.printMessage( "Usage: callvote map <name>\n" );
            return false;
        }
        if ( name.tolower() == Cvar( "mapname", "", 0 ).string.tolower() )
        {
            if ( @client != null )
                client.printMessage( "^1You are already on that map\n" );
            return false;
        }
        if ( this.findMap( name ).empty() )
        {
            if ( @client != null )
                client.printMessage( "^1No such map available on this server\n" );
            return false;
        }
        return true;
    }

    // "callvotepassed map <name>": ends the match if it's still on (no vote for that end), drops a map vote
    // that's running, and loads the map MAPVOTE_RESULT_MS later through think()
    void callvotePassed( const String &in arg )
    {
        String map = this.findMap( arg.trim() );
        if ( map.empty() )
            return;
        this.open = false;
        this.done = false;
        this.publish( false );
        if ( match.getState() < MATCH_STATE_POSTMATCH )
        {
            this.forcing = true;
            match.launchState( MATCH_STATE_POSTMATCH );
            this.forcing = false;
        }
        this.winner = map;
        G_PrintMsg( null, "^7Next map: ^3" + map + "\n" );
        G_CenterPrintMsg( null, "Next map: ^3" + map );
        this.done = true;
        this.doneAt = levelTime;
    }

    // call every frame
    void think()
    {
        if ( this.done )
        {
            if ( levelTime - this.doneAt >= MAPVOTE_RESULT_MS )
            {
                this.done = false;
                match.stopAutorecord(); // GT_MatchStateFinished skipped it while the vote held POSTMATCH
                G_CmdExecute( "gamemap \"" + this.winner + "\"\n" );
            }
            return;
        }
        if ( !this.open )
            return;
        if ( !this.shown )
        {
            if ( levelTime - this.openedAt >= uint( hns_mapvote_delay.integer ) * 1000 )
                this.show();
            return;
        }
        this.publish( true ); // also once more after the last vote, so the bars show the final count

        int voters = this.humans();
        int voted = 0;
        for ( int i = 0; i < maxClients; i++ )
        {
            if ( this.votes[i] >= 0 && this.isVoter( G_GetClient( i ) ) )
                voted++;
        }
        uint limit = uint( hns_mapvote_time.integer ) * 1000;
        if ( voters > 0 && voted < voters && levelTime - this.openedAt < limit )
            return;

        // close: most votes wins, ties (including all zero) go to a random one of the tied maps
        this.open = false;
        int best = -1;
        array<uint> tied;
        for ( uint i = 0; i < this.choices.length(); i++ )
        {
            int c = this.count( int( i ) );
            if ( c > best )
            {
                best = c;
                tied.resize( 0 );
            }
            if ( c == best )
                tied.insertLast( i );
        }
        this.winner = this.choices[tied[uint( rand() ) % tied.length()]];
        String how = best == 0 ? " (no votes, picked at random)"
            : tied.length() > 1 ? " (tie, picked at random)" : "";
        G_PrintMsg( null, "^7Next map: ^3" + this.winner + "^7" + how + "\n" );
        G_CenterPrintMsg( null, "Next map: ^3" + this.winner );
        this.done = true;
        this.doneAt = levelTime;
    }
}

MapVote mapVote;

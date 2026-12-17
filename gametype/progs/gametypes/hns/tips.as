// Warmup tips (ported from JCA's tips.as, with HNS tips).
//
// One tip per game, printed to chat during warmup about TIP_BEFORE_START_MS
// before the game starts (g_warmup_timelimit is 1 minute, so about halfway
// through), or at the countdown if everyone readies up first. Tips go in order
// and loop; the next index is kept in the plain cvar hns_tip so map loads
// (which reload the script) carry on where the last game left off.
//
// Text is cyan; anything in {braces} (commands) is yellow. Never use a double
// quote: the engine strips them from printed messages.

const uint TIP_BEFORE_START_MS = 30000;
const String TIP_COLOR = S_COLOR_CYAN;
const String TIP_HIGHLIGHT = S_COLOR_YELLOW;

const array<String> TIPS = {
    "JAEGERS hunt with a one-hit knife. GEISELN hide and survive until the round timer runs out",
    "Hunters rotate each round among players who have hunted least this match. {callvote hns_auto_teams 0} turns auto teams off (rounds are then not rated)",
    "Hiders: {callvote hns_powered_hiders 1} gives everyone a boost-only gunblade",
    "Change the round length with {callvote hns_match_time 150} (seconds) and the number of hunters with {callvote hns_seekers 2}",
    "Hiders pass through each other by default; {callvote hns_clip_teammates 1} makes them collide. {callvote hns_clip_teams 0} lets hunters pass through hiders too",
    "The GEISELN beacon pings every living hider's position every 10 seconds. Turn it off with {callvote hns_beacon 0}",
    "You have separate Hunter and Hider ELO ratings: you gain or lose Hunter ELO while hunting and Hider ELO while hiding. Only rounds with 3+ human players and auto teams on are rated",
    "As a hunter, listen for the beacon and check every corner. As a hider, keep moving and use the boost blast to reach hiding spots",
    "With the powered gunblade, fire at the floor or a nearby wall to blast-boost yourself",
    "Hiders only have 50 health, so one knife hit is enough. Do not get cornered",
    "Hunters win by knifing every hider; hiders win by surviving the round timer",
    "Available votes: {hns_auto_teams}, {hns_seekers}, {hns_match_time}, {hns_beacon}, {hns_powered_hiders}, {hns_clip_teammates}, {hns_clip_teams}"
};

Cvar hnsTip( "hns_tip", "0", 0 );

class WarmupTips
{
    bool shown = false;     // this game's tip is out
    uint warmupStart = 0;   // levelTime the warmup clock last (re)started

    // Called every frame from GT_ThinkRules.
    void think()
    {
        int state = match.getState();
        if ( state == MATCH_STATE_PLAYTIME )
        {
            this.shown = false; // next game gets a new tip
            return;
        }
        if ( state != MATCH_STATE_WARMUP || this.shown )
            return;

        // The engine restarts the warmup clock every frame while a team is
        // empty (g_frame.cpp), so do the same. match.startTime() is in server
        // time, not levelTime, so it can't be used.
        if ( match.isWaiting() || this.warmupStart == 0 )
        {
            this.warmupStart = levelTime;
            return;
        }

        uint duration = match.duration();
        if ( duration == 0 )
            return; // no warmup time limit: the game starts when everyone is ready

        uint showAt = duration > TIP_BEFORE_START_MS ? duration - TIP_BEFORE_START_MS : 0;
        if ( levelTime - this.warmupStart >= showAt )
            this.show();
    }

    // Called when the countdown starts, so a warmup cut short by everyone
    // readying up still gets its tip.
    void countdownStarted()
    {
        if ( !this.shown )
            this.show();
    }

    void show()
    {
        this.shown = true;
        if ( !this.anyHumans() )
            return; // don't use up tips on an empty server

        uint count = TIPS.length();
        if ( count == 0 )
            return;

        int index = hnsTip.integer;
        if ( index < 0 || uint( index ) >= count )
            index = 0;
        hnsTip.set( ( index + 1 ) % count );

        G_PrintMsg( null, this.format( TIPS[index] ) + "\n" );
    }

    String format( const String &in tip )
    {
        String result = TIP_COLOR;
        for ( uint i = 0; i < tip.len(); i++ )
        {
            String c = tip.substr( i, 1 );
            if ( c == "{" )
                result += TIP_HIGHLIGHT;
            else if ( c == "}" )
                result += TIP_COLOR;
            else
                result += c;
        }
        return result;
    }

    bool anyHumans()
    {
        for ( int i = 0; i < maxClients; i++ )
        {
            Client @client = @G_GetClient( i );
            if ( @client != null && client.state() >= CS_SPAWNED && !client.isBot() )
                return true;
        }
        return false;
    }
}

WarmupTips warmupTips;

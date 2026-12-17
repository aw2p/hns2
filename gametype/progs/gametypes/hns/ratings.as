// Player skill ratings adapted from JCA (jazcash/jca) for HNS's asymmetric
// roles (1-4 hunters vs many hiders).
//
// Uses the Weng-Lin Bayesian approximation (Bradley-Terry full-pairing model,
// as used by OpenSkill). Every player has a skill estimate (mu) and an
// uncertainty (sigma). One rating is kept per player: team strength is the sum
// of the players' mu, so hunters (a small team) and hiders (a big team) are
// compared as two teams, and uneven player counts work exactly like JCA's
// 3v2 rounds.
//
// The BT score is binary win/loss (1 / 0 / draw 0.5), so the predicted win
// chance stays calibrated. The round's dominance margin (computeScoreAlpha)
// only scales the size of the rating move (RATING_MARGIN_WEIGHT), and after
// the team update each hider gets a small individual survival adjustment
// (RATING_SURVIVAL_*) so hiding skill shows up in ratings even when the team
// result is shared. Hunter selection is a rotation quota (see player.as), so
// every player gets hunter rounds to be measured in.
//
// Ratings persist in a flat text file, one player per line:
//   <steam_id> <mu> <sigma> <rounds> <last known name>

const String RATINGS_FILE = "ratings/hns.txt";

const double RATING_MU = 25.0;
const double RATING_SIGMA = RATING_MU / 3.0;
const double RATING_BETA = RATING_MU / 6.0;    // skill gap that gives a ~76% win chance
const double RATING_TAU = RATING_MU / 300.0;   // added uncertainty per round, stops ratings freezing
const double RATING_KAPPA = 0.0001;            // lower bound on sigma shrink factor

// Displayed rating is the conservative estimate (mu - 3 sigma: the player is
// very likely at least this good), shifted so a brand new player shows 0:
//
//   ((mu - 3 sigma) - (baseline - 3 RATING_SIGMA)) * RATING_DISPLAY_SCALE
//
// baseline is the average mu of all rated players. New players start at 0 and
// climb as the system becomes confident in them; an established average player
// sits around 80. Only very weak players go negative.
const double RATING_DISPLAY_SCALE = 4.0;
const double RATING_CONSERVATIVE_SIGMAS = 3.0;

// Scales every update (mu change and sigma shrink). Rounds are short and noisy,
// so each one should move ratings less than a whole match would.
const double RATING_UPDATE_WEIGHT = 0.5;

// Rounds are only rated with at least this many players in total (hunters +
// hiders) and no bots. 1 hunter vs 2 hiders is the smallest rated round.
const int RATING_MIN_PLAYERS = 3;

const double RATING_E = 2.718281828459045; // the script API has pow() but no exp()

// Binary win/loss is the BT score; the dominance margin only scales the update.
const double RATING_MARGIN_WEIGHT = 0.3;

// Individual hider survival contribution (applied after the team update).
// A hider's personal round score is 1.0 for surviving to the timer, or
// 0.5 * fraction of the round survived when caught. The expected personal
// score comes from the logistic of their rating against the hunter's:
//   sigmoid( RATING_SURVIVAL_OFFSET + (mu_hider - mu_hunter) / RATING_SURVIVAL_SCALE )
// A hider doing better than expected gains a little rating, one doing worse
// loses a little, independently of how the team did.
const double RATING_SURVIVAL_WEIGHT = 0.25;
const double RATING_SURVIVAL_SCALE = 12.0;
const double RATING_SURVIVAL_OFFSET = 0.6;

class PlayerRating
{
    String steamId;
    String name;
    double mu;
    double sigma;
    int rounds;

    PlayerRating()
    {
        this.mu = RATING_MU;
        this.sigma = RATING_SIGMA;
        this.rounds = 0;
    }
}

// One participant of the round being played, captured when the round starts.
class RoundParticipant
{
    int team;
    int playerNum;
    String steamId;
    PlayerRating @rating; // null for players without a steam id (unrated)
    double displayBefore;  // displayValue before this round's update
}

class RatingSystem
{
    array<PlayerRating@> players;
    Dictionary index; // steamId -> position in players
    array<RoundParticipant@> participants;
    double baseline;  // average mu, recalculated on load so values stay stable during a map

    // State of the round being played / the last finished round.
    bool rated;           // the current round will update ratings
    String unratedReason; // why not, for the end-of-round console message
    double lastWinChance; // alpha's predicted win chance, -1 if not computed

    RatingSystem()
    {
        this.baseline = RATING_MU;
        this.rated = false;
        this.unratedReason = "";
        this.lastWinChance = -1.0;
    }

    int displayValue( PlayerRating @r )
    {
        return rint( this.exactDisplayValue( r ) );
    }

    // displayValue before rounding, for showing a round's change to one decimal place.
    double exactDisplayValue( PlayerRating @r )
    {
        double conservative = r.mu - RATING_CONSERVATIVE_SIGMAS * r.sigma;
        double newPlayer = this.baseline - RATING_CONSERVATIVE_SIGMAS * RATING_SIGMA;
        return ( conservative - newPlayer ) * RATING_DISPLAY_SCALE;
    }

    // A rating change as "+0.3" / "-1.2" (always signed, one decimal place).
    String formatChange( double change )
    {
        int tenths = rint( change * 10.0 );
        String sign = "+";
        if ( tenths < 0 )
        {
            sign = "-";
            tenths = -tenths;
        }
        return sign + ( tenths / 10 ) + "." + ( tenths % 10 );
    }

    // Best skill estimate for a client; unrated clients count as average.
    double muOf( Client @client )
    {
        if ( @client == null )
            return this.baseline;
        PlayerRating @r = this.find( this.steamIdOf( client ) );
        return ( @r == null ) ? this.baseline : r.mu;
    }

    double sigmaSqOf( Client @client )
    {
        if ( @client == null )
            return RATING_SIGMA * RATING_SIGMA;
        PlayerRating @r = this.find( this.steamIdOf( client ) );
        double sigma = ( @r == null ) ? RATING_SIGMA : r.sigma;
        return sigma * sigma;
    }

    // Chance that a team with the given totals beats the other one.
    double winChance( double muA, double sigmaSqA, double muB, double sigmaSqB )
    {
        double c = sqrt( sigmaSqA + sigmaSqB + 2.0 * RATING_BETA * RATING_BETA );
        return 1.0 / ( 1.0 + pow( RATING_E, ( muB - muA ) / c ) );
    }

    double sigmoid( double x )
    {
        return 1.0 / ( 1.0 + pow( RATING_E, -x ) );
    }

    void updateBaseline()
    {
        double total = 0.0;
        int count = 0;
        for ( uint i = 0; i < this.players.length(); i++ )
        {
            if ( this.players[i].rounds > 0 )
            {
                total += this.players[i].mu;
                count++;
            }
        }

        this.baseline = ( count > 0 ) ? total / count : RATING_MU;
    }

    // Returns the client's steam id, or "" if the client can't be rated.
    String steamIdOf( Client @client )
    {
        if ( @client == null || client.isBot() )
            return "";

        String steamId = client.getUserInfoKey( "steam_id" );
        if ( steamId.empty() || steamId == "0" )
            return "";

        return steamId;
    }

    PlayerRating @find( const String &in steamId )
    {
        int64 i;
        if ( steamId.empty() || !this.index.get( steamId, i ) )
            return null;

        return this.players[uint( i )];
    }

    PlayerRating @findOrCreate( Client @client )
    {
        String steamId = this.steamIdOf( client );
        if ( steamId.empty() )
            return null;

        PlayerRating @rating = this.find( steamId );
        if ( @rating == null )
        {
            @rating = PlayerRating();
            rating.steamId = steamId;
            rating.mu = this.baseline;
            this.index.set( steamId, int64( this.players.length() ) );
            this.players.insertLast( rating );
        }

        rating.name = client.name.removeColorTokens();

        return rating;
    }

    void load()
    {
        this.players.resize( 0 );
        this.index.deleteAll();
        this.baseline = RATING_MU;

        if ( !G_FileExists( RATINGS_FILE ) )
            return;

        String content = G_LoadFile( RATINGS_FILE );
        array<String@> @lines = StringUtils::Split( content, "\n" );

        for ( uint i = 0; i < lines.length(); i++ )
        {
            String line = lines[i].trim();
            if ( line.empty() )
                continue;

            String steamId = line.getToken( 0 );
            if ( steamId.empty() || this.index.exists( steamId ) )
                continue;

            PlayerRating @rating = PlayerRating();
            rating.steamId = steamId;
            rating.mu = line.getToken( 1 ).toFloat();
            rating.sigma = line.getToken( 2 ).toFloat();
            rating.rounds = line.getToken( 3 ).toInt();
            rating.name = "";
            for ( uint t = 4;; t++ )
            {
                String token = line.getToken( t );
                if ( token.empty() )
                    break;
                rating.name += ( t > 4 ? " " : "" ) + token;
            }

            if ( rating.sigma <= 0 )
                continue; // corrupt line

            this.index.set( steamId, int64( this.players.length() ) );
            this.players.insertLast( rating );
        }

        this.updateBaseline();

        G_Print( "Loaded " + this.players.length() + " player ratings from " + RATINGS_FILE + "\n" );
    }

    void save()
    {
        String content = "";
        for ( uint i = 0; i < this.players.length(); i++ )
        {
            PlayerRating @r = this.players[i];
            content += r.steamId + " " + float( r.mu ) + " " + float( r.sigma ) + " " + r.rounds + " " + r.name + "\n";
        }

        if ( !G_WriteFile( RATINGS_FILE, content ) )
            G_Print( "^1Failed to write " + RATINGS_FILE + "\n" );
    }

    // Called when the round goes live: remember who is playing for which team
    // and whether the round counts for rating.
    void roundStarted()
    {
        this.participants.resize( 0 );
        this.rated = false;
        this.unratedReason = "";

        bool hasBot = false;
        int count = 0;
        int countAlpha = 0;
        int countBeta = 0;
        int ratedCount = 0;

        for ( int t = TEAM_ALPHA; t <= TEAM_BETA; t++ )
        {
            Team @team = @G_GetTeam( t );
            for ( int j = 0; @team.ent( j ) != null; j++ )
            {
                Entity @ent = @team.ent( j );
                if ( @ent.client == null || ent.isGhosting() || ent.health <= 0 )
                    continue;

                if ( t == TEAM_ALPHA )
                    countAlpha++;
                else
                    countBeta++;
                count++;

                RoundParticipant @p = RoundParticipant();
                p.team = t;
                p.playerNum = ent.playerNum;
                p.steamId = this.steamIdOf( ent.client );
                @p.rating = null;

                if ( ent.client.isBot() )
                {
                    hasBot = true;
                }
                else
                {
                    @p.rating = this.findOrCreate( ent.client );
                    if ( @p.rating != null )
                        ratedCount++;
                }

                this.participants.insertLast( p );
            }
        }

        if ( hnsAutoTeamsOff() )
            this.unratedReason = "auto teams off";
        else if ( hasBot )
            this.unratedReason = "bots in round";
        else if ( count < RATING_MIN_PLAYERS )
            this.unratedReason = "needs " + RATING_MIN_PLAYERS + "+ players";
        else if ( countAlpha == 0 || countBeta == 0 )
            this.unratedReason = "needs hunters and hiders";
        else if ( ratedCount == 0 )
            this.unratedReason = "no rated players";
        else
            this.rated = true;
    }

    // Discard the current round, e.g. when teams are shuffled mid-round.
    void roundCancelled()
    {
        this.participants.resize( 0 );
        this.rated = false;
        this.unratedReason = "";
    }

    // Called when the round has been decided.
    //   roundWinner: TEAM_ALPHA, TEAM_BETA, or -1 for a draw
    //   dominance:   hunters' dominance score in [0, 1] (computeScoreAlpha);
    //                only scales the rating move, the BT score is binary win/loss
    //   hiderScores: per playerNum personal survival score for hiders (1.0 for
    //                surviving to the timer, 0.5 * round fraction when caught,
    //                negative when not scored)
    void roundFinished( int roundWinner, double dominance, array<double>@ hiderScores )
    {
        this.lastWinChance = -1.0;

        if ( this.participants.length() == 0 )
            return;

        if ( !this.rated )
        {
            for ( uint i = 0; i < this.participants.length(); i++ )
            {
                RoundParticipant @p = this.participants[i];
                if ( @p.rating == null )
                    continue;

                Client @client = @G_GetClient( p.playerNum );
                if ( @client != null && client.state() >= CS_SPAWNED && this.steamIdOf( client ) == p.steamId )
                {
                    G_PrintMsg( client.getEnt(), "Skill: " + this.displayValue( p.rating ) + " (no change, " + this.unratedReason + ")\n" );
                }
            }
            this.participants.resize( 0 );
            return;
        }

        // Win/loss score for the BT update; dominance only scales the move size.
        double scoreAlpha;
        if ( roundWinner == TEAM_ALPHA )
            scoreAlpha = 1.0;
        else if ( roundWinner == TEAM_BETA )
            scoreAlpha = 0.0;
        else
            scoreAlpha = 0.5;

        if ( dominance < 0.0 )
            dominance = 0.0;
        if ( dominance > 1.0 )
            dominance = 1.0;
        double marginMult = 1.0 + RATING_MARGIN_WEIGHT * abs( 2.0 * dominance - 1.0 );

        // team totals; unrated participants (no steam id) count as average players.
        // Rated players get tau added to sigma first so it never collapses to zero.
        array<double> teamMu( GS_MAX_TEAMS );
        array<double> teamSigmaSq( GS_MAX_TEAMS );
        array<int> ratedCount( GS_MAX_TEAMS );
        for ( int t = 0; t < GS_MAX_TEAMS; t++ )
        {
            teamMu[t] = 0.0;
            teamSigmaSq[t] = 0.0;
            ratedCount[t] = 0;
        }

        for ( uint i = 0; i < this.participants.length(); i++ )
        {
            RoundParticipant @p = this.participants[i];
            if ( @p.rating != null )
            {
                teamMu[p.team] += p.rating.mu;
                teamSigmaSq[p.team] += p.rating.sigma * p.rating.sigma + RATING_TAU * RATING_TAU;
                ratedCount[p.team]++;
            }
            else
            {
                teamMu[p.team] += this.baseline;
                teamSigmaSq[p.team] += RATING_SIGMA * RATING_SIGMA;
            }
        }

        // need someone to rate and an opponent on both sides
        if ( teamSigmaSq[TEAM_ALPHA] == 0 || teamSigmaSq[TEAM_BETA] == 0
                || ratedCount[TEAM_ALPHA] + ratedCount[TEAM_BETA] == 0 )
        {
            this.participants.resize( 0 );
            return;
        }

        // Bradley-Terry update for each of the two teams against the other
        array<double> omega( GS_MAX_TEAMS );
        array<double> delta( GS_MAX_TEAMS );

        double c = sqrt( teamSigmaSq[TEAM_ALPHA] + teamSigmaSq[TEAM_BETA] + 2.0 * RATING_BETA * RATING_BETA );
        double pAlpha = this.winChance( teamMu[TEAM_ALPHA], teamSigmaSq[TEAM_ALPHA], teamMu[TEAM_BETA], teamSigmaSq[TEAM_BETA] );
        this.lastWinChance = pAlpha;

        for ( int t = TEAM_ALPHA; t <= TEAM_BETA; t++ )
        {
            double p = ( t == TEAM_ALPHA ) ? pAlpha : 1.0 - pAlpha;
            double score = ( t == TEAM_ALPHA ) ? scoreAlpha : 1.0 - scoreAlpha;

            double gamma = sqrt( teamSigmaSq[t] ) / c;
            omega[t] = teamSigmaSq[t] / c * ( score - p );
            delta[t] = gamma * teamSigmaSq[t] / ( c * c ) * p * ( 1.0 - p );
        }

        double weight = RATING_UPDATE_WEIGHT;

        for ( uint i = 0; i < this.participants.length(); i++ )
        {
            RoundParticipant @p = this.participants[i];
            PlayerRating @r = p.rating;
            if ( @r == null )
                continue;

            p.displayBefore = this.exactDisplayValue( r );
            double sigmaSq = r.sigma * r.sigma + RATING_TAU * RATING_TAU;
            double share = sigmaSq / teamSigmaSq[p.team];

            r.mu += marginMult * weight * share * omega[p.team];
            double shrink = 1.0 - weight * share * delta[p.team];
            if ( shrink < RATING_KAPPA )
                shrink = RATING_KAPPA;
            r.sigma = sqrt( sigmaSq * shrink );
            r.rounds++;
        }

        // Individual hider survival adjustment: reward hiders who survive longer
        // than their rating predicts against the hunter(s), penalise those who
        // are caught early. Only rated participants with a personal score count.
        if ( @hiderScores != null && hiderScores.length() > 0 )
        {
            double hunterMuSum = 0.0;
            int hunterCount = 0;
            for ( uint i = 0; i < this.participants.length(); i++ )
            {
                RoundParticipant @p = this.participants[i];
                if ( p.team == TEAM_ALPHA && @p.rating != null )
                {
                    hunterMuSum += p.rating.mu;
                    hunterCount++;
                }
            }

            if ( hunterCount > 0 )
            {
                double hunterMu = hunterMuSum / double( hunterCount );
                for ( uint i = 0; i < this.participants.length(); i++ )
                {
                    RoundParticipant @p = this.participants[i];
                    if ( p.team != TEAM_BETA || @p.rating == null )
                        continue;
                    if ( p.playerNum < 0 || p.playerNum >= int( hiderScores.length() ) )
                        continue;

                    double personal = hiderScores[p.playerNum];
                    if ( personal < 0.0 )
                        continue;

                    double expected = this.sigmoid( RATING_SURVIVAL_OFFSET
                        + ( p.rating.mu - hunterMu ) / RATING_SURVIVAL_SCALE );
                    p.rating.mu += RATING_SURVIVAL_WEIGHT * ( personal - expected );
                }
            }
        }

        // Report each rated participant's total change (team + individual part).
        for ( uint i = 0; i < this.participants.length(); i++ )
        {
            RoundParticipant @p = this.participants[i];
            PlayerRating @r = p.rating;
            if ( @r == null )
                continue;

            double change = this.exactDisplayValue( r ) - p.displayBefore;
            Client @client = @G_GetClient( p.playerNum );
            if ( @client != null && client.state() >= CS_SPAWNED && this.steamIdOf( client ) == p.steamId )
            {
                G_PrintMsg( client.getEnt(), "Skill: " + this.displayValue( r ) + " (" + this.formatChange( change ) + ")\n" );
            }
        }

        this.participants.resize( 0 );
        this.save();
    }

    // Alpha's predicted chance of beating beta as the teams stand, or -1 if a team is empty.
    // Reads client.team directly (not the engine's team member lists, which only
    // refresh once per frame) so it is right immediately after role assignment.
    double currentWinChance()
    {
        array<double> mu( GS_MAX_TEAMS );
        array<double> sigmaSq( GS_MAX_TEAMS );
        for ( int t = 0; t < GS_MAX_TEAMS; t++ )
        {
            mu[t] = 0.0;
            sigmaSq[t] = 0.0;
        }

        for ( int i = 0; i < maxClients; i++ )
        {
            Client @client = @G_GetClient( i );
            if ( @client == null || client.state() < CS_SPAWNED )
                continue;
            if ( client.team != TEAM_ALPHA && client.team != TEAM_BETA )
                continue;

            int t = client.team;
            mu[t] += this.muOf( client );
            sigmaSq[t] += this.sigmaSqOf( client );
        }

        if ( sigmaSq[TEAM_ALPHA] == 0 || sigmaSq[TEAM_BETA] == 0 )
            return -1.0;

        return this.winChance( mu[TEAM_ALPHA], sigmaSq[TEAM_ALPHA], mu[TEAM_BETA], sigmaSq[TEAM_BETA] );
    }

    // Prints "JAEGERS is 57% favoured" / "Teams are evenly matched" to chat.
    void announceWinChance()
    {
        double pAlpha = this.currentWinChance();
        if ( pAlpha < 0.0 )
            return;

        int favoured = ( pAlpha >= 0.5 ) ? TEAM_ALPHA : TEAM_BETA;
        int percent = rint( 100.0 * ( ( favoured == TEAM_ALPHA ) ? pAlpha : 1.0 - pAlpha ) );
        if ( percent <= 50 )
        {
            G_PrintMsg( null, "Teams are evenly matched\n" );
        }
        else
        {
            G_PrintMsg( null, G_GetTeam( favoured ).name + S_COLOR_WHITE + " is " + S_COLOR_YELLOW + percent + "%"
                + S_COLOR_WHITE + " favoured\n" );
        }
    }

    // Scoreboard text for a player's rating.
    String scoreboardValue( Client @client )
    {
        String steamId = this.steamIdOf( client );
        if ( steamId.empty() )
            return "-";

        PlayerRating @r = this.find( steamId );
        if ( @r == null )
            return S_COLOR_WHITE + "0";

        return S_COLOR_WHITE + this.displayValue( r );
    }
}

RatingSystem ratings;

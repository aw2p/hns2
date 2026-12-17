// Welcome message shown to each player when they enter the game (the
// "enterGame" score event, after the client has loaded in). The script reloads
// on every map change, so players see it again on each new map.

void showWelcome( Client @client )
{
    if ( @client == null || client.isBot() )
        return;

    String msg = "Hunters & Seekers: " + S_COLOR_ORANGE + "JAEGERS" + S_COLOR_WHITE + " hunt, "
        + S_COLOR_CYAN + "GEISELN" + S_COLOR_WHITE + " hide. Type " + S_COLOR_YELLOW + "callvote"
        + S_COLOR_WHITE + " to change settings";

    G_PrintMsg( client.getEnt(), msg + "\n" ); // chat area (and console)
    G_CenterPrintMsg( client.getEnt(), msg );
}

// Small shared helpers.

// The name to show in our own chat messages.
String displayName( Client @client )
{
    if ( @client == null )
        return "";
    return client.name;
}

// "m:ss" from milliseconds (for round-survival messages).
String hnsFormatTime( uint ms )
{
    uint total = ms / 1000;
    uint minutes = total / 60;
    uint seconds = total % 60;
    String secs = "" + int( seconds );
    if ( seconds < 10 )
        secs = "0" + secs;
    return "" + int( minutes ) + ":" + secs;
}

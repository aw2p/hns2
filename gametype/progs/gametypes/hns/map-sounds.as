// No map sounds (port of JCA's map-sounds.as, Jazcash, 2026-12-01): strip
// every sound the map itself adds, server-side, so the map paks stay untouched
// and nobody has to re-download anything. HNS relies on hearing footsteps and
// the GEISELN beacon, so ambient map hums/speakers only get in the way.
//
// Map sounds are all entities spawned by the server from the BSP's entity
// lump; clients never read it. Called from GT_SpawnGametype, which the engine
// runs right after G_SpawnEntities, both at map load and after G_ResetLevel.
//
//   - target_speaker (ambient loops, global speakers, triggered one-shots):
//     freed, so nothing can loop or trigger them.
//   - any other entity with a looping sound at spawn (func_rotating's move hum
//     is set at spawn by G_CallUse): sound cleared. Doors/plats/buttons only
//     set a sound while moving, so they keep their gameplay sounds, as do
//     jumppads.
//
// NOT covered: worldspawn "music" (CS_AUDIOTRACK is write protected).

void HNS_RemoveMapSounds()
{
    array<Entity@> @speakers = G_FindByClassname( "target_speaker" );
    for ( uint i = 0; i < speakers.length(); i++ )
        speakers[i].freeEntity();

    for ( int i = maxClients + 1; i < numEntities; i++ )
    {
        Entity @e = @G_GetEntity( i );
        if ( @e == null || !e.inuse )
            continue;
        e.sound = 0;
    }
}

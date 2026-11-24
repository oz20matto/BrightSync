// BSSolar — calcolo di alba e tramonto (algoritmo "sunrise equation", NOAA-like).
// Tutto locale, nessuna rete.

#import <Foundation/Foundation.h>

// Calcola alba e tramonto come ORE LOCALI frazionarie (0–24) per la data data.
// lat/lon in gradi (lon positivo a Est), tzOffsetHours = offset locale da UTC.
// Ritorna NO nei casi polari (sole sempre sopra/sotto l'orizzonte): in quel caso,
// se polarState != NULL, ci scrive +1 = sole sempre SOPRA (giorno polare),
// -1 = sole sempre SOTTO (notte polare), 0 = normale (return YES).
BOOL BSSunTimes(int year, int month, int day,
                double lat, double lon, double tzOffsetHours,
                double *sunriseHour, double *sunsetHour, int *polarState);

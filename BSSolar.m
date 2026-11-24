#import "BSSolar.h"
#include <math.h>

#define DEG (M_PI / 180.0)

// Giorno giuliano a mezzanotte UTC della data.
static double julianDay(int y, int m, int d) {
    if (m <= 2) { y -= 1; m += 12; }
    int A = y / 100;
    int B = 2 - A + A / 4;
    return floor(365.25 * (y + 4716)) + floor(30.6001 * (m + 1)) + d + B - 1524.5;
}

BOOL BSSunTimes(int year, int month, int day,
                double lat, double lon, double tzOffsetHours,
                double *sunriseHour, double *sunsetHour, int *polarState) {
    if (polarState) *polarState = 0;
    double jd = julianDay(year, month, day);
    // n = numero del giorno (intero) dall'epoca J2000. julianDay() ritorna il JD
    // a MEZZANOTTE UTC (finisce in .5), mentre l'epoca 2451545.0 è a MEZZOGIORNO:
    // va arrotondato a intero, altrimenti il transito cade a mezzanotte (giorno/
    // notte invertiti di ~12h).
    double n = ceil(jd - 2451545.0 + 0.0008);
    // longitudine EST positiva: il transito solare medio in UTC è anticipato di
    // lon/15 ore, quindi la longitudine entra col segno MENO (J* = n - lon/360).
    double Jstar = n - lon / 360.0;              // mean solar time
    double M = fmod(357.5291 + 0.98560028 * Jstar, 360.0); if (M < 0) M += 360;
    double Mr = M * DEG;
    double C = 1.9148 * sin(Mr) + 0.0200 * sin(2 * Mr) + 0.0003 * sin(3 * Mr);
    double lambda = fmod(M + C + 180.0 + 102.9372, 360.0); if (lambda < 0) lambda += 360;
    double lr = lambda * DEG;
    double Jtransit = 2451545.0 + Jstar + 0.0053 * sin(Mr) - 0.0069 * sin(2 * lr);
    double sinDelta = sin(lr) * sin(23.44 * DEG);
    double cosDelta = cos(asin(sinDelta));
    double cosOmega = (sin(-0.83 * DEG) - sin(lat * DEG) * sinDelta) /
                      (cos(lat * DEG) * cosDelta);
    if (cosOmega > 1.0) { if (polarState) *polarState = -1; return NO; }  // notte polare
    if (cosOmega < -1.0) { if (polarState) *polarState = +1; return NO; } // giorno polare
    double omega = acos(cosOmega) / DEG;                // gradi
    double Jrise = Jtransit - omega / 360.0;
    double Jset  = Jtransit + omega / 360.0;

    // Julian -> ora UTC del giorno, poi ora locale.
    double riseUTC = fmod((Jrise + 0.5), 1.0) * 24.0;
    double setUTC  = fmod((Jset  + 0.5), 1.0) * 24.0;
    double rise = fmod(riseUTC + tzOffsetHours + 24.0, 24.0);
    double set  = fmod(setUTC  + tzOffsetHours + 24.0, 24.0);
    if (sunriseHour) *sunriseHour = rise;
    if (sunsetHour)  *sunsetHour  = set;
    return YES;
}

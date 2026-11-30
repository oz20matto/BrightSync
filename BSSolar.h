// BSSolar — sunrise and sunset (a NOAA-like "sunrise equation").
// Entirely on-device. No network.

#import <Foundation/Foundation.h>

// Compute sunrise and sunset as fractional LOCAL hours (0–24) for the given date.
// lat/lon in degrees (lon positive East), tzOffsetHours = local offset from UTC.
// Returns NO in the polar cases (sun always above or below the horizon). Then,
// if polarState != NULL, it writes +1 = sun always UP (polar day),
// -1 = sun always DOWN (polar night), 0 = normal (return YES).
BOOL BSSunTimes(int year, int month, int day,
                double lat, double lon, double tzOffsetHours,
                double *sunriseHour, double *sunsetHour, int *polarState);

import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// Pure motion maths for the live rider tracker (owner 2026-12-22: "the rider
/// map tracker doesn't move when the rider is moving").
///
/// The tracker only ever receives POSITIONS at a cadence (GPS stream ~1-5 s,
/// server ping 10-20 s, viewer poll 12 s). Drawn verbatim, the pin is frozen
/// between fixes and teleports on the next one. These helpers let the map
/// glide between fixes instead, and keep the heading/zoom stable:
///
/// - [lerpLatLng] / [interpolatedRider] - animation between two fixes,
/// - [shouldSnapRider] - when interpolation would be a lie (teleport/jump),
/// - [smoothedHeadingDeg] - circular heading smoothing for the vehicle nose,
/// - [smoothZoomFor] - continuous, speed-aware zoom instead of a hard ladder,
/// - [shouldFollowCamera] - follow the rider unless the user is panning.

/// Linear interpolation between [a] and [b]; [t] is clamped to 0..1.
LatLng lerpLatLng(LatLng a, LatLng b, double t) {
  final tt = t.clamp(0.0, 1.0);
  return LatLng(
    a.latitude + (b.latitude - a.latitude) * tt,
    a.longitude + (b.longitude - a.longitude) * tt,
  );
}

/// The point to draw between two real fixes.
///
/// [elapsedMs] is the time since [next] arrived, [intervalMs] the expected gap
/// between fixes (poll interval / stream cadence). Returns [next] when there is
/// no previous fix, when the two are more than [snapMetres] apart (a teleport
/// from a stale pin must never be animated as if the rider drove there), or
/// once the interval has fully elapsed.
LatLng interpolatedRider(
  LatLng? previous,
  LatLng next, {
  required int elapsedMs,
  required int intervalMs,
  double snapMetres = 500,
}) {
  if (previous == null || intervalMs <= 0) return next;
  if (const Distance().as(LengthUnit.Meter, previous, next) > snapMetres) return next;
  return lerpLatLng(previous, next, elapsedMs / intervalMs);
}

/// True when the jump from [previous] to [next] is too large to animate: the
/// pin should teleport instead of gliding (threshold shared with
/// [interpolatedRider]'s default).
bool shouldSnapRider(LatLng? previous, LatLng next, {double snapMetres = 500}) {
  if (previous == null) return true;
  return const Distance().as(LengthUnit.Meter, previous, next) > snapMetres;
}

/// Circular interpolation of a compass heading (0-360, clockwise from north).
///
/// Naive averaging breaks across north (359 -> 1 averages to 180). This
/// converts to unit vectors, lerps those, and returns the resulting bearing.
/// [t] is clamped to 0..1; a null [previous] returns [next].
double smoothedHeadingDeg(double? previous, double next, {double t = 0.5}) {
  if (previous == null) return _wrapDeg(next);
  final tt = t.clamp(0.0, 1.0);
  final p = previous * math.pi / 180, n = next * math.pi / 180;
  final x = (math.cos(p) * (1 - tt)) + (math.cos(n) * tt);
  final y = (math.sin(p) * (1 - tt)) + (math.sin(n) * tt);
  if (x.abs() < 1e-12 && y.abs() < 1e-12) return _wrapDeg(next);
  return _wrapDeg(math.atan2(y, x) * 180 / math.pi);
}

/// GPS heading is only trusted while really moving (a stationary phone's
/// magnetometer/GPS heading is noise). Below [minSpeedKmh] fall back to
/// [fallback] (last known / route bearing).
double gpsHeadingOrFallback({
  required double? gpsHeadingDeg,
  required double speedKmh,
  required double fallback,
  double minSpeedKmh = 5,
}) {
  final h = gpsHeadingDeg;
  if (speedKmh < minSpeedKmh || h == null || h.isNaN) return fallback;
  return _wrapDeg(h);
}

/// Continuous, speed-aware zoom: closer to the rider at speed (see more road
/// ahead), and matched to the remaining distance so the map scales with the
/// journey. Replaces the 4-step 13.8/15/16/16.5 ladder that snapped visibly.
double smoothZoomFor({required double metresToDest, required double speedKmh}) {
  final byDistance = metresToDest > 1500
      ? 13.6
      : metresToDest > 700
          ? 14.4
          : metresToDest > 300
              ? 15.2
              : metresToDest > 120
                  ? 16.0
                  : 16.5;
  // At speed pull the camera back a little so the next road is readable.
  final bySpeed = speedKmh > 50
      ? -0.7
      : speedKmh > 25
          ? -0.4
          : 0.0;
  return (byDistance + bySpeed).clamp(12.0, 16.5);
}

/// Camera-follow decision: follow the rider unless the user is actively
/// panning the map. A manual pan sets free mode; the recentre button clears it.
bool shouldFollowCamera({required bool following, required bool hasGesture}) =>
    following && !hasGesture;

double _wrapDeg(double deg) {
  var d = deg % 360;
  if (d < 0) d += 360;
  return d;
}

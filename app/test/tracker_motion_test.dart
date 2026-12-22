import 'package:dropoff/data/tracker_motion.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

/// Pure motion maths behind "the tracker doesn't move" (owner 2026-12-22):
/// the pin must glide between fixes, never animate a teleport, keep a stable
/// heading across north, and follow the rider unless the user pans away.
void main() {
  const a = LatLng(-15.4167, 28.2833);
  const b = LatLng(-15.4167, 28.2842); // ~100 m east - one normal fix step
  const farAway = LatLng(-15.4167, 28.3833); // ~10 km east - a teleport

  group('lerpLatLng', () {
    test('t=0 is the start, t=1 the end, t=0.5 the midpoint', () {
      expect(lerpLatLng(a, b, 0).longitude, closeTo(a.longitude, 1e-9));
      expect(lerpLatLng(a, b, 1).longitude, closeTo(b.longitude, 1e-9));
      expect(lerpLatLng(a, b, 0.5).longitude, closeTo((a.longitude + b.longitude) / 2, 1e-9));
    });

    test('t is clamped - oversized progress never overshoots the fix', () {
      expect(lerpLatLng(a, b, 3).longitude, closeTo(b.longitude, 1e-9));
      expect(lerpLatLng(a, b, -2).longitude, closeTo(a.longitude, 1e-9));
    });
  });

  group('interpolatedRider / shouldSnapRider', () {
    test('no previous fix - draw the real one', () {
      expect(interpolatedRider(null, b, elapsedMs: 0, intervalMs: 1000), b);
    });

    test('mid-interval is between the two fixes', () {
      final p = interpolatedRider(a, b, elapsedMs: 500, intervalMs: 1000);
      expect(p.longitude, greaterThan(a.longitude));
      expect(p.longitude, lessThan(b.longitude));
    });

    test('a teleport (> snapMetres) is never animated', () {
      expect(shouldSnapRider(a, farAway), isTrue);
      expect(interpolatedRider(a, farAway, elapsedMs: 100, intervalMs: 1000), farAway);
    });

    test('a normal step is animated, a stale interval snaps to the fix', () {
      expect(shouldSnapRider(a, b), isFalse);
      expect(interpolatedRider(a, b, elapsedMs: 1000, intervalMs: 1000), b);
      expect(interpolatedRider(a, b, elapsedMs: 99999, intervalMs: 1000), b);
    });

    test('a zero interval (unknown cadence) snaps instead of dividing by zero', () {
      expect(interpolatedRider(a, b, elapsedMs: 10, intervalMs: 0), b);
    });
  });

  group('smoothedHeadingDeg', () {
    test('null previous returns the raw heading, normalised', () {
      expect(smoothedHeadingDeg(null, 370), closeTo(10, 1e-6));
    });

    test('crosses north without flipping to south (359 -> 1)', () {
      final h = smoothedHeadingDeg(359, 1);
      // Must stay near north - never near 180.
      final distToNorth = h > 180 ? 360 - h : h;
      expect(distToNorth, lessThan(5));
    });

    test('t=1 arrives exactly at the new heading', () {
      expect(smoothedHeadingDeg(350, 10, t: 1), closeTo(10, 1e-6));
    });

    test('opposite headings at t=0.5 do not produce NaN', () {
      final h = smoothedHeadingDeg(90, 270);
      expect(h.isNaN, isFalse);
      expect(h, inInclusiveRange(0, 360));
    });
  });

  group('gpsHeadingOrFallback', () {
    test('slow or missing GPS heading uses the fallback', () {
      expect(gpsHeadingOrFallback(gpsHeadingDeg: 140, speedKmh: 2, fallback: 90), 90);
      expect(gpsHeadingOrFallback(gpsHeadingDeg: null, speedKmh: 40, fallback: 90), 90);
    });

    test('trusted while moving', () {
      expect(gpsHeadingOrFallback(gpsHeadingDeg: 140, speedKmh: 40, fallback: 90), 140);
    });
  });

  group('smoothZoomFor', () {
    test('closer destination means closer zoom', () {
      final far = smoothZoomFor(metresToDest: 2000, speedKmh: 0);
      final near = smoothZoomFor(metresToDest: 80, speedKmh: 0);
      expect(near, greaterThan(far));
    });

    test('speed pulls the camera back a little, never below the floor', () {
      final slow = smoothZoomFor(metresToDest: 500, speedKmh: 10);
      final fast = smoothZoomFor(metresToDest: 500, speedKmh: 60);
      expect(fast, lessThan(slow));
      expect(smoothZoomFor(metresToDest: 2000, speedKmh: 90), greaterThanOrEqualTo(12.0));
      expect(smoothZoomFor(metresToDest: 10, speedKmh: 0), lessThanOrEqualTo(16.5));
    });
  });

  group('shouldFollowCamera', () {
    test('follows until the user pans, and not while panning', () {
      expect(shouldFollowCamera(following: true, hasGesture: false), isTrue);
      expect(shouldFollowCamera(following: true, hasGesture: true), isFalse);
      expect(shouldFollowCamera(following: false, hasGesture: false), isFalse);
    });
  });
}

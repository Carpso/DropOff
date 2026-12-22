import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:vector_map_tiles/vector_map_tiles.dart';

import '../data/map_assets_cache.dart';
import '../data/map_tile_sources.dart';
import '../data/route_arrows.dart';
import '../data/tracker_motion.dart';
import '../data/dropoff_api.dart';
import '../services/crash_reporting.dart';
import '../ui/app_theme.dart';
import '../ui/app_spinner.dart';
import '../ui/map_credit_stamp.dart';
import '../ui/map_offline_banner.dart';
import '../ui/offline_map_sheet.dart';
import '../ui/saved_place_pin.dart';
import '../ui/map_vehicle_marker.dart';

/// Live in-app map on the DropOff basemap (Protomaps Zambia/Zimbabwe/Malawi/
/// Mozambique archive on our R2 bucket - no Google, no MapTiler, no external
/// navigation app). The map is ours; it grows with the fleet's rider density.
class RiderMap extends StatefulWidget {
  final LatLng? pickup;
  final LatLng? rider;
  final LatLng? depot;

  /// True when [pickup] is actually a DEPOT (rider navigating post-collection):
  /// renders the warehouse badge instead of the storefront one, so the pin
  /// never lies about what the stop is.
  final bool pickupIsDepot;

  /// Optional route to draw as a polyline (e.g. rider ? pickup ? drop-off).
  /// Road-following when the caller resolved one (OSRM); a straight line is
  /// fine for overview but the caller must label it as such.
  final List<LatLng>? route;

  /// True when [route] is a straight line (routing engine unreachable) -
  /// draws it dashed so it never masquerades as a road route.
  final bool routeIsStraightLine;

  /// Alternative routes (thinner, grey) shown alongside the primary route.
  final List<List<LatLng>>? alternativeRoutes;

  /// Extra labelled pins (e.g. batched pickup stops 1..n).
  final List<Map<String, dynamic>>? stops;

  /// Smart saved-place pins: the selected label gets a name bubble, frequently
  /// used places an amber star. Tapping a pin routes to it.
  final String? selectedSavedLabel;
  final Set<String> frequentSavedLabels;
  final ValueChanged<String>? onSavedTap;

  /// Vehicle class for the rider marker: 'motorcycle' (default) or 'car'.
  /// Server decides this for large/over-cap items; the sender, recipient and
  /// rider all see the SAME branded marker.
  final String vehicleClass;

  /// Optional compass heading (0-360) of the rider - the GPS/route direction.
  /// When null the marker keeps deriving it from the road segment.
  final double? riderHeadingDeg;

  /// True when the last rider fix is old: the vehicle fades so a stale pin
  /// never looks as live as a fresh one.
  final bool riderStale;

  /// Current rider speed in km/h when known (navigator) - the follow camera
  /// pulls back slightly at speed. Null when the caller has no speed.
  final double? speedKmh;

  /// Human-readable names shown as labels on map pins.
  final String? senderName;
  final String? depotName;
  final String? recipientName;
  final String? courierName;

  /// Optional search highlight pin (search-only; does NOT change destination).
  final LatLng? searchPin;
  final String? searchPinLabel;

  /// City used to fetch the community POI layer ("growing location"). When
  /// null, no POIs are fetched and none are rendered.
  final String? city;

  const RiderMap({
    super.key,
    required this.pickup,
    required this.rider,
    this.depot,
    this.pickupIsDepot = false,
    this.route,
    this.routeIsStraightLine = false,
    this.alternativeRoutes,
    this.stops,
    this.selectedSavedLabel,
    this.frequentSavedLabels = const {},
    this.onSavedTap,
    this.vehicleClass = 'motorcycle',
    this.riderHeadingDeg,
    this.riderStale = false,
    this.speedKmh,
    this.senderName,
    this.depotName,
    this.recipientName,
    this.courierName,
    this.searchPin,
    this.searchPinLabel,
    this.city,
  });

  static const String tileUrl = kRegionalTileUrl;
  /// High-detail Lusaka archive from the SAME bucket (z0-16, clipped to the
  /// city). Street-level zoom in Lusaka comes from here; the regional file
  /// still covers the rest of Zambia/Zimbabwe/Malawi/Mozambique.
  static const String lusakaTileUrl = kLusakaTileUrl;
  /// Lusaka rectangle read from that archive's own PMTiles header
  /// (south, west, north, east).
  static const MapBounds lusakaBounds = kLusakaBounds;
  /// Map label assets (glyphs + sprites) mirrored into OUR R2 bucket. Nothing
  /// on the map reaches protomaps.github.io or any other external host.
  static const String labelAssetBase =
      'https://pub-d23651cb1a9d491f998c73094d54f379.r2.dev';
  static const LatLng chibolya = LatLng(-15.4255, 28.2805);

  /// All map markers currently on screen (for camera fitting).
  List<LatLng> get _points => [
        if (pickup != null) pickup!,
        if (rider != null) rider!,
        if (depot != null) depot!,
        ...?route,
        // Saved places are deliberately NOT in the camera fit: a city-wide
        // address book would zoom the route and rider down to specks.
        ...?stops?.where((s) => s['kind'] != 'saved').map((s) => LatLng((s['lat'] as num).toDouble(), (s['lng'] as num).toDouble())),
        if (searchPin != null) searchPin!,
      ];

  @override
  State<RiderMap> createState() => _RiderMapState();
}

/// Basemap pieces: the PMTiles provider plus the theme (fonts/sprites/urls)
/// hosted on our own R2 bucket - no external map host at all.
///
/// Both are NULLABLE on purpose (owner onboarding bug 2026-11-23): a mobile
/// network that refuses HTTP Range requests must NOT blank the whole map.
/// Markers, route, compass and turn navigation render on a neutral background
/// even with no basemap, and a Retry control is offered.
class _MapAssets {
  final VectorTileProvider? provider;
  final dynamic theme;
  final String? error;
  const _MapAssets(this.provider, this.theme, this.error);

  bool get hasBasemap => provider != null && theme != null;
}

class _RiderMapState extends State<RiderMap> with SingleTickerProviderStateMixin {
  late Future<_MapAssets> _assets = _loadAssets();

  /// Shared, memoised basemap (owner 2026-11-26): every map on every ride reuses
  /// the SAME opened archives and parsed theme. The heavy open happens at most
  /// once per app process — and is warmed while the splash screen is showing.
  Future<_MapAssets> _loadAssets() => MapAssetsCache.load().then(
        (b) => _MapAssets(b.provider, b.theme, b.error),
      );

  void _retryMap() {
    if (!mounted) return;
    setState(() => _assets = MapAssetsCache.reload().then(
          (b) => _MapAssets(b.provider, b.theme, b.error),
        ));
  }
  final MapController _mapCtl = MapController();

  // GLIDE (owner 2026-12-22 "the tracker doesn't move"): fixes arrive every
  // few seconds, so the pin used to be frozen between them and teleport on the
  // next one. The displayed rider point is now animated from the previous fix
  // to the new one over a short glide, while the camera follows it smoothly.
  late final AnimationController _glide = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..addListener(_onGlideFrame);
  LatLng? _glideFrom;
  LatLng? _glideTo;
  LatLng? _displayRider; // drawn rider point (animated); null = use widget.rider
  DateTime? _lastFixAt;

  /// Follow the rider with the camera until the user pans the map; the
  /// recentre button turns following back on.
  bool _following = true;

  // COMPASS (owner directive 2026-11-17: "I kept turning the phone in order
  // to track my north of the route direction"): a live needle badge that
  // always points at true north, tracking both the device heading and any
  // in-app map rotation.
  StreamSubscription<CompassEvent>? _compassSub;
  double _headingDeg = 0; // 0 = north-up until the magnetometer speaks

  List<Map<String, dynamic>> _pois = const [];

  @override
  void initState() {
    super.initState();
    _compassSub = FlutterCompass.events?.listen((event) {
      final h = event.heading;
      if (h == null || !mounted) return;
      // Sensor noise can stream at 60 Hz; only rebuild the map when the needle
      // visibly moves. Without this the vector layer rebuilds continuously.
      if ((h - _headingDeg).abs() < 1.0) return;
      setState(() => _headingDeg = h);
    });
    _loadCommunityPois();
  }

  Future<void> _loadCommunityPois() async {
    final city = widget.city;
    if (city == null || city.trim().isEmpty) return;
    try {
      final pois = await DropOffApi.communityPois(city.trim());
      if (mounted) setState(() => _pois = pois);
    } catch (_) {
      // POIs are a bonus layer; never fail the map.
    }
  }

  @override
  void dispose() {
    _compassSub?.cancel();
    _glide.dispose();
    super.dispose();
  }

  /// One animation frame: advance the drawn rider point and, while following,
  /// the camera with it (zoom preserved - no more snapping through a ladder).
  void _onGlideFrame() {
    final from = _glideFrom, to = _glideTo;
    if (from == null || to == null) return;
    final point = lerpLatLng(from, to, _glide.value);
    setState(() => _displayRider = point);
    if (!_following) return;
    try {
      _mapCtl.move(point, _mapCtl.camera.zoom);
    } catch (_) {
      /* camera not ready - initialCameraFit takes over */
    }
  }

  /// Needle angle in radians: the device's heading negated (heading 90 deg =
  /// facing east -> north lies 90 deg to the left of "up"), minus the map's own
  /// rotation so the needle stays truthful on a rotated map. Camera not
  /// ready ? rotation contributes nothing.
  double _needleAngle() {
    var deg = -_headingDeg;
    try {
      deg -= _mapCtl.camera.rotationRad * 180 / math.pi;
    } catch (_) {
      /* camera not ready - device heading only */
    }
    return deg * math.pi / 180;
  }

  /// The compass badge: white circle, red needle + N that rotates with the
  /// device so the rider can hold the phone any way and still find north.
  /// TAPPING it snaps the map back to north-up (owner 2026-11-17: the familiar
  /// tap-to-north behaviour) - a two-finger rotate no longer strands the map
  /// sideways.
  Widget _compassBadge() => Tooltip(
        message: 'Tap to switch between heading-up and north-up',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _snapNorth,
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.94),
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.forest, width: 1.3),
              boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4, offset: Offset(0, 1))],
            ),
            child: Transform.rotate(
              angle: _needleAngle(),
              child: const Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(Icons.arrow_upward, size: 15, color: AppColors.danger),
                Text('N', style: TextStyle(fontSize: 8.5, fontWeight: FontWeight.w900, color: AppColors.forest, height: 1)),
              ]),
            ),
          ),
        ),
      );

  /// World bearing from the rider to their current destination. Used only as a
  /// fallback when no road route is available.
  double get _destinationBearing {
    if (widget.rider == null) return 0;
    final target = widget.route?.isNotEmpty == true ? widget.route!.last : (widget.pickup ?? widget.depot);
    if (target == null) return 0;
    return const Distance().bearing(widget.rider!, target);
  }

  /// The direction the rider is ACTUALLY travelling - the bearing of the road
  /// segment they are on, not the straight-line bearing to the final pin. The
  /// bike nose follows every bend instead of pointing at the destination while
  /// the road doubles back (owner 2026-11-19: "icon faces elsewhere").
  double get _routeHeading {
    final me = widget.rider;
    if (me == null) return 0;
    final route = widget.route;
    if (route == null || route.length < 2) return _destinationBearing;
    const d = Distance();
    var bestIdx = 0;
    var bestDist = double.infinity;
    for (var i = 0; i < route.length - 1; i++) {
      final a = route[i];
      final b = route[i + 1];
      final mid = LatLng((a.latitude + b.latitude) / 2, (a.longitude + b.longitude) / 2);
      final metres = d.as(LengthUnit.Meter, me, mid);
      if (metres < bestDist) {
        bestDist = metres;
        bestIdx = i;
      }
    }
    final a = route[bestIdx];
    final b = route[bestIdx + 1];
    if ((a.latitude - b.latitude).abs() < 1e-9 && (a.longitude - b.longitude).abs() < 1e-9) {
      return _destinationBearing;
    }
    return d.bearing(a, b);
  }

  double get _mapRotationDeg {
    try { return _mapCtl.camera.rotationRad * 180 / math.pi; } catch (_) { return 0; }
  }

  /// Remaining distance to the current target, shown as a smart badge under
  /// the destination pin so the rider can read "how far" without leaving the
  /// map (owner 2026-11-26).
  String? get _remainingLabel {
    final me = widget.rider;
    final target = widget.pickup ?? widget.depot;
    if (me == null || target == null) return null;
    final metres = const Distance().as(LengthUnit.Meter, me, target);
    if (metres < 40) return 'Arriving';
    if (metres < 950) return '${(metres / 10).round() * 10} m away';
    return '${(metres / 1000).toStringAsFixed(1)} km away';
  }

  /// A map pin with a readable name label beneath it — so riders and senders
  /// see "where" not just "what icon".
  Widget _labeledPin({
    required IconData icon,
    required Color color,
    required String label,
    bool highlight = false,
    String? badge,
  }) {
    final bg = highlight ? AppColors.amber.withValues(alpha: 0.16) : Colors.white.withValues(alpha: 0.94);
    final border = highlight ? AppColors.amber : color.withValues(alpha: 0.35);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: bg,
          shape: BoxShape.circle,
          border: Border.all(color: border, width: highlight ? 2 : 1.4),
          boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4, offset: Offset(0, 1))],
        ),
        child: Icon(icon, size: 22, color: highlight ? const Color(0xFF7A5200) : color),
      ),
      const SizedBox(height: 2),
      Container(
        constraints: const BoxConstraints(maxWidth: 110),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.95),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: border),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: highlight ? const Color(0xFF7A5200) : AppColors.forest),
        ),
      ),
      if (badge != null) ...[
        const SizedBox(height: 2),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
          decoration: BoxDecoration(color: AppColors.forest, borderRadius: BorderRadius.circular(20)),
          child: Text(
            badge,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 8.5, fontWeight: FontWeight.w900, color: Colors.white, height: 1.15),
          ),
        ),
      ],
    ]);
  }

  /// The rider on the map: the branded vehicle PLUS a heading arrow, so the
  /// map answers "which way is the rider going" at a glance (owner 2026-11-26).
  Widget _riderMarker() {
    final heading = (widget.riderHeadingDeg ?? _routeHeading) - _mapRotationDeg;
    return SizedBox(
      width: 92,
      height: 92,
      child: Stack(alignment: Alignment.center, children: [
        // Mint halo + amber direction cone. The cone rotates with the road
        // segment the rider is on, and is counter-rotated by the map's own
        // rotation so it always points at the real direction of travel.
        Transform.rotate(
          angle: heading * math.pi / 180,
          child: const CustomPaint(size: Size(92, 92), painter: _HeadingConePainter()),
        ),
        MapVehicleMarker(
          heading: heading,
          vehicle: widget.vehicleClass,
          size: 54,
          stale: widget.riderStale,
        ),
      ]),
    );
  }

  /// Direction chevrons along the route: one arrow roughly every 1.2 km (max
  /// six), each rotated to the road segment under it. This is what makes the
  /// green line read as "travelling THIS way" instead of a static stroke.
  List<Marker> _routeArrows() {
    final route = widget.route;
    if (route == null) return const [];
    final specs = routeArrowSpecs(route, straightLine: widget.routeIsStraightLine);
    return [
      for (final spec in specs)
        Marker(
          point: spec.point,
          width: 24,
          height: 24,
          child: IgnorePointer(
            child: Transform.rotate(
              angle: (spec.bearingDeg - _mapRotationDeg) * math.pi / 180,
              child: const _RouteArrow(),
            ),
          ),
        ),
    ];
  }

  /// Smart recentre: pull the camera back onto the rider and pick the zoom
  /// that matches how far they still have to go.
  void _recenterOnRider() {
    final me = widget.rider;
    if (me == null) return;
    _following = true; // re-engage the follow camera (released by a pan)
    HapticFeedback.selectionClick();
    final target = widget.route?.isNotEmpty == true
        ? widget.route!.last
        : (widget.pickup ?? widget.depot);
    final metres = target == null ? 0.0 : const Distance().as(LengthUnit.Meter, me, target);
    final zoom = metres > 1000 ? 14.0 : metres > 400 ? 15.2 : metres > 120 ? 16.0 : 16.5;
    try {
      _mapCtl.move(me, zoom);
      if (_headingUp) _mapCtl.rotate(_headingDeg * math.pi / 180);
    } catch (_) {
      /* camera not ready - the next fix recentres anyway */
    }
    setState(() {});
  }

  /// Compass tap -> north-up. flutter_map's rotate(0) is due-north; guarded -
  /// the camera may not be ready yet, in which case the map is already north.
  bool _headingUp = false; // compass toggles heading-up / north-up

  /// Compass tap ? FACE FORWARD (owner 2026-11-18): rotate the map so the
  /// direction the phone/rider faces is the top of the screen - for riders
  /// with the phone in a holder, "up" must mean where they are going.
  void _snapNorth() {
    HapticFeedback.selectionClick();
    _headingUp = !_headingUp;
    final deg = _headingUp ? _headingDeg : 0.0;
    try {
      _mapCtl.rotate(deg * math.pi / 180);
    } catch (_) {
      /* camera not ready - the map is already north-up */
    }
    setState(() {}); // repaint the rider badge against the new rotation
  }

  LatLngBounds? get _bounds {
    final pts = widget._points;
    if (pts.isEmpty) return null;
    double minLat = pts.first.latitude, maxLat = pts.first.latitude;
    double minLng = pts.first.longitude, maxLng = pts.first.longitude;
    for (final p in pts.skip(1)) {
      if (p.latitude < minLat) minLat = p.latitude;
      if (p.latitude > maxLat) maxLat = p.latitude;
      if (p.longitude < minLng) minLng = p.longitude;
      if (p.longitude > maxLng) maxLng = p.longitude;
    }
    if (minLat == maxLat && minLng == maxLng) {
      minLat -= 0.008; maxLat += 0.008; minLng -= 0.008; maxLng += 0.008;
    } else {
      const pad = 0.012;
      minLat -= pad; maxLat += pad; minLng -= pad; maxLng += pad;
    }
    return LatLngBounds(LatLng(minLat, minLng), LatLng(maxLat, maxLng));
  }

  @override
  void didUpdateWidget(covariant RiderMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.rider;
    if (next == null) {
      // Rider left the map: stop gliding and drop the animated point.
      _glide.stop();
      _glideFrom = _glideTo = _displayRider = null;
      return;
    }
    if (next == oldWidget.rider) return;

    // SMART NAVIGATION (owner 2026-11-18): follow the bike and zoom in nearer
    // the destination. GLIDED now (owner 2026-12-22): a fix animates from the
    // last drawn point instead of teleporting; a teleport-sized jump (stale pin
    // coming back to life, or a re-opened map) snaps honestly.
    final previous = _displayRider ?? oldWidget.rider;
    final now = DateTime.now();
    final gapMs = _lastFixAt == null ? 900 : now.difference(_lastFixAt!).inMilliseconds.clamp(150, 1500);
    _lastFixAt = now;
    if (shouldSnapRider(previous, next)) {
      _glide.stop();
      _glideFrom = _glideTo = null;
      _displayRider = null; // draw the real fix verbatim (build follows anyway)
      _followCamera(next);
      return;
    }
    _glideFrom = previous;
    _glideTo = next;
    _glide
      ..duration = Duration(milliseconds: gapMs)
      ..forward(from: 0);
  }

  /// Move the camera onto [point] with the smooth, speed-aware zoom, but only
  /// while following and only once the basemap is ready.
  void _followCamera(LatLng point) {
    if (!_following) return;
    final target = widget.route?.isNotEmpty == true ? widget.route!.last : (widget.pickup ?? widget.depot);
    final metres = target == null ? 200.0 : const Distance().as(LengthUnit.Meter, point, target);
    final zoom = smoothZoomFor(metresToDest: metres, speedKmh: widget.speedKmh ?? 0);
    try {
      _mapCtl.move(point, zoom);
      if (_headingUp) _mapCtl.rotate(_headingDeg * math.pi / 180);
    } catch (_) {
      /* camera not ready yet - initialCameraFit takes over */
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_MapAssets>(
      future: _assets,
      builder: (context, snap) {
        if (snap.hasError) {
          // Defensive: _loadAssets catches its own failures, but a future
          // regression must never blank the map during onboarding.
          CrashReporting.reportCaught('RiderMap assets future failed', snap.error, snap.stackTrace);
          return _offlineFallback('Basemap could not load - retry below.', onRetry: _retryMap);
        }
        if (!snap.hasData) {
          return const Center(child: AppLogoSpinner(size: 26));
        }
        final assets = snap.data!;
        final firstStop = (widget.stops != null && widget.stops!.isNotEmpty)
            ? LatLng((widget.stops!.first['lat'] as num).toDouble(),
                (widget.stops!.first['lng'] as num).toDouble())
            : null;
        final center = widget.rider ?? widget.pickup ?? widget.depot ?? firstStop ?? RiderMap.chibolya;
        final bounds = _bounds;
        // Route casing: dark outline under the green core - the route reads
        // on any basemap style and on sunny-screen glare.
        final casing = widget.route != null && widget.route!.length > 1
            ? Polyline(points: widget.route!, strokeWidth: 7.5, color: const Color(0xFF0F3B2D))
            : null;
        final core = widget.route != null && widget.route!.length > 1
            ? Polyline(points: widget.route!, strokeWidth: 4.5, color: AppColors.mint)
            : null;
        return Stack(children: [
          FlutterMap(
            mapController: _mapCtl,
            options: MapOptions(
              initialCenter: center,
              initialZoom: 13.5,
              // Zoom discipline (owner 2026-11-18 "why is the rider map
              // different"): a tight fit - rider standing on the stop - used
              // to zoom past the basemap's detail level and render a bare
              // area. Capped, so the rider map always reads like the sender's
              // tracking view.
              initialCameraFit: bounds == null ? null : CameraFit.bounds(bounds: bounds, maxZoom: 16.5),
              // Lusaka's city archive carries z16 detail; allow the camera to
              // reach it. Outside the city the basemap stops at z15.
              maxZoom: 16.5,
              // A manual pan/zoom releases the camera from the rider; the
              // recentre button re-engages it (owner 2026-12-22).
              onPositionChanged: (camera, hasGesture) {
                if (shouldFollowCamera(following: _following, hasGesture: hasGesture)) return;
                if (hasGesture && _following) _following = false;
              },
            ),
            children: [
              if (assets.hasBasemap)
                VectorTileLayer(
                  theme: assets.theme,
                  tileProviders: TileProviders({'protomaps': assets.provider!}),
                  fileCacheTtl: const Duration(days: 30),
                )
              else
                // RASTER FALLBACK (owner 2026-11-24): when the PMTiles basemap
                // cannot load (blocked Range requests, offline outside Lusaka),
                // fall back to OpenStreetMap raster tiles so the rider still
                // sees roads and street names. Online-only; silently no-ops
                // offline (flutter_map shows nothing, markers still render).
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'zm.dropoff.dropoff',
                  maxZoom: 19,
                ),
              // Labels are rendered by the PMTiles/Protomaps theme; avoid third-party
              // label overlays that require external API keys.
              if (widget.alternativeRoutes != null && widget.alternativeRoutes!.isNotEmpty)
                PolylineLayer(polylines: [
                  for (final alt in widget.alternativeRoutes!)
                    Polyline(points: alt, strokeWidth: 3, color: const Color(0x88888888)),
                ]),
              if (casing != null && core != null)
                PolylineLayer(polylines: widget.routeIsStraightLine
                    ? [Polyline(points: widget.route!, strokeWidth: 4, color: AppColors.mint,
                        pattern: StrokePattern.dashed(segments: const [12.0, 9.0]))]
                    : [casing, core]),
              MarkerLayer(markers: [
                if (widget.pickup != null)
                  Marker(
                    point: widget.pickup!,
                    width: 110,
                    height: 96,
                    child: _labeledPin(
                      icon: widget.pickupIsDepot ? Icons.warehouse_outlined : Icons.storefront,
                      color: widget.pickupIsDepot ? AppColors.forest : AppColors.forestLight,
                      label: widget.pickupIsDepot
                          ? (widget.depotName ?? 'Depot')
                          : (widget.senderName ?? 'Pickup'),
                      badge: _remainingLabel,
                    ),
                  ),
                if (widget.stops != null)
                  for (var i = 0; i < widget.stops!.length; i++)
                    Marker(
                      point: LatLng((widget.stops![i]['lat'] as num).toDouble(),
                          (widget.stops![i]['lng'] as num).toDouble()),
                      width: '${widget.stops![i]['kind']}' == 'saved' ? 56 : 34,
                      height: '${widget.stops![i]['kind']}' == 'saved' ? 68 : 34,
                      // Context pins carry a kind ? a small icon badge (the
                      // "other half" of the job the rider isn't heading to
                      // right now); unkinded stops stay numbered (batch stops).
                      child: switch (widget.stops![i]['kind']) {
                        'pickup' => const Icon(Icons.storefront, size: 24, color: AppColors.forestLight),
                        'depot' => const Icon(Icons.warehouse_outlined, size: 24, color: AppColors.forest),
                        'saved' => SavedPlacePin(
                            label: '${widget.stops![i]['label'] ?? 'Saved place'}',
                            selected: '${widget.stops![i]['label'] ?? ''}' == widget.selectedSavedLabel,
                            frequent: widget.frequentSavedLabels.contains('${widget.stops![i]['label'] ?? ''}'),
                            onTap: widget.onSavedTap == null
                                ? null
                                : () => widget.onSavedTap!('${widget.stops![i]['label'] ?? ''}'),
                          ),
                        _ => CircleAvatar(
                            backgroundColor: const Color(0xFFF6B73C),
                            radius: 17,
                            child: Text('${i + 1}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w900, color: AppColors.forest)),
                          ),
                      },
                    ),
                if (widget.depot != null)
                  Marker(
                    point: widget.depot!,
                    width: 110,
                    height: 96,
                    child: _labeledPin(
                      icon: Icons.warehouse_outlined,
                      color: AppColors.forest,
                      label: widget.depotName ?? widget.courierName ?? 'Depot',
                      badge: widget.pickup == null ? _remainingLabel : null,
                    ),
                  ),
                if (widget.searchPin != null)
                  Marker(
                    point: widget.searchPin!,
                    width: 120,
                    height: 72,
                    child: _labeledPin(
                      icon: Icons.place,
                      color: AppColors.amber,
                      label: widget.searchPinLabel ?? 'Search result',
                      highlight: true,
                    ),
                  ),
                // Community POI layer ("growing location"): shared named pins
                // that accumulate as riders file real dropoff points.
                for (final poi in _pois)
                  Marker(
                    point: LatLng((poi['lat'] as num).toDouble(), (poi['lng'] as num).toDouble()),
                    width: 96,
                    height: 60,
                    child: _labeledPin(
                      icon: Icons.place_outlined,
                      color: const Color(0xFF1976D2),
                      label: '${poi['name'] ?? 'Place'}',
                    ),
                  ),
                // Direction chevrons under the pins so the route reads as a
                // direction of travel, never a static line.
                ..._routeArrows(),
                if (widget.rider != null)
                  Marker(
                    // The animated point while a fix glides in, else the fix.
                    point: _displayRider ?? widget.rider!,
                    width: 96,
                    height: 96,
                    child: _riderMarker(),
                  ),
              ]),
            ],
          ),
          // Zoom + re-fit controls - our map, our chrome, our greens.
          Positioned(
            top: 12,
            right: 12,
            child: _compassBadge(),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.only(right: 8, top: 64),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (widget.rider != null) ...[
                  _mapBtn(
                    icon: Icons.my_location,
                    tooltip: 'Centre on the rider',
                    primary: true,
                    onTap: _recenterOnRider,
                  ),
                  const SizedBox(height: 8),
                ],
                _mapBtn(icon: Icons.add, tooltip: 'Zoom in', onTap: () => _zoomBy(1)),
                const SizedBox(height: 8),
                _mapBtn(icon: Icons.remove, tooltip: 'Zoom out', onTap: () => _zoomBy(-1)),
                if (bounds != null) ...[
                  const SizedBox(height: 8),
                  _mapBtn(icon: Icons.fit_screen, tooltip: 'Fit the whole route', onTap: () => _refit(bounds)),
                ],
                const SizedBox(height: 8),
                _mapBtn(icon: Icons.refresh, tooltip: 'Reload the basemap', onTap: _retryMap),
                const SizedBox(height: 8),
                // Offline map manager: riders can save the city before a
                // route with no signal (owner 2026-11-26).
                _mapBtn(
                  icon: Icons.download_for_offline_outlined,
                  tooltip: 'Offline map',
                  onTap: () => showOfflineMapSheet(context),
                ),
              ]),
            ),
          ),
          // Copyright stamp: circled (c) + DropOff, then the map-data credit.
          // Sits under the offline banner when that is showing so the two never
          // overlap.
          Positioned(top: assets.hasBasemap ? 10 : 96, left: 10, child: _mapCredit()),
          if (!assets.hasBasemap)
            Positioned(
              top: 10,
              left: 10,
              right: 60,
              child: MapOfflineBanner(
                onRetry: _retryMap,
                onDownload: () => showOfflineMapSheet(context),
              ),
            ),
          if (widget.routeIsStraightLine)
            const Positioned(
              left: 8,
              bottom: 8,
              child: DecoratedBox(
                decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.all(Radius.circular(6))),
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Text('Direct line - turn-by-turn unavailable', style: TextStyle(color: Colors.white, fontSize: 9.5)),
                ),
              ),
            ),
        ]);
      },
    );
  }

  /// Map chrome button. Greens are the brand: the primary action (recentre)
  /// is solid forest, the rest are white with a forest edge, so the rail reads
  /// as one family instead of a pile of stock grey squares.
  Widget _mapBtn({
    required IconData icon,
    required VoidCallback onTap,
    String? tooltip,
    bool primary = false,
  }) {
    final button = Material(
      color: primary ? AppColors.forest : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: primary ? AppColors.forest : AppColors.forest.withValues(alpha: 0.45),
          width: 1.3,
        ),
      ),
      elevation: 3,
      shadowColor: AppColors.forest.withValues(alpha: 0.35),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Icon(icon, size: 21, color: primary ? Colors.white : AppColors.forest),
        ),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip, child: button);
  }

  /// The map's own copyright stamp: a circled (c) beside the DropOff name,
  /// then the map-data credit. Reads as OUR map, not a stock tile widget.
  Widget _mapCredit() => const MapCreditStamp();

  void _zoomBy(double delta) {
    try {
      _mapCtl.move(_mapCtl.camera.center, (_mapCtl.camera.zoom + delta).clamp(3, 18).toDouble());
    } catch (_) {
      /* camera not ready - ignore */
    }
  }

  void _refit(LatLngBounds bounds) {
    try {
      final fitted = CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(28), maxZoom: 16)
          .fit(_mapCtl.camera);
      _mapCtl.move(fitted.center, fitted.zoom);
    } catch (_) {
      /* camera not ready - ignore */
    }
  }

  Widget _offlineFallback(String message, {required VoidCallback onRetry}) => Container(
        // Neutral canvas, never the old solid-green dead end (owner onboarding
        // report: 'green on maps'). The normal degraded path keeps markers and
        // route; this is only the rare defensive error path.
        color: const Color(0xFFEDF2EC),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.map_outlined, color: AppColors.amber, size: 40),
              const SizedBox(height: 12),
              Text(message, textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.ink, fontWeight: FontWeight.w700, height: 1.5)),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('Retry map'),
              ),
            ]),
          ),
        ),
      );
}

/// Heading cue for the rider marker: a mint halo ring (the rider is live and
/// tracked) plus an amber arrowhead on the rim. The caller rotates the whole
/// painter to the direction of travel, so the arrow always shows where the
/// rider is actually going - even on a rotated map.
class _HeadingConePainter extends CustomPainter {
  const _HeadingConePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    canvas.drawCircle(c, r * 0.62, Paint()..color = AppColors.mint.withValues(alpha: 0.16));
    canvas.drawCircle(
      c,
      r * 0.62,
      Paint()
        ..color = AppColors.mint.withValues(alpha: 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
    );
    final tip = ui.Path()
      ..moveTo(c.dx, c.dy - r + 1)
      ..lineTo(c.dx - r * 0.17, c.dy - r + 15)
      ..lineTo(c.dx + r * 0.17, c.dy - r + 15)
      ..close();
    canvas.drawPath(tip, Paint()..color = AppColors.amber);
    canvas.drawPath(
      tip,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
    );
  }

  @override
  bool shouldRepaint(covariant _HeadingConePainter oldDelegate) => false;
}

/// A single direction chevron sitting on the route line.
class _RouteArrow extends StatelessWidget {
  const _RouteArrow();

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.94),
          shape: BoxShape.circle,
          border: Border.all(color: AppColors.forest, width: 1.2),
          boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 2, offset: Offset(0, 1))],
        ),
        child: const Icon(Icons.navigation, size: 13, color: AppColors.forest),
      );
}

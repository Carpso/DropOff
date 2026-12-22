import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../data/map_services.dart';
import '../data/saved_places.dart';
import '../data/tracker_motion.dart';
import '../ui/app_theme.dart';
import '../widgets/rider_map.dart';
import '../ui/app_spinner.dart';
import '../services/step_sounds.dart';

/// In-app navigator — our own map, our own route. Opens the DropOff map,
/// drops your live GPS as the moving pin, resolves a ROAD-FOLLOWING route
/// (OSRM, turn-by-turn cue sheet in the app) and flies/orbits it fully
/// in-app. When the routing engine is unreachable the line falls back to a
/// labelled straight line — never a fake road.
/// Pure suffix logic (unit-tested in test/navigator_title_test.dart). The
/// arrow always names the CURRENT destination; approach/arrival replace it
/// once the rider is within 120 m / 40 m of that point.
String navigatorTitleSuffix(String rawLabel, LatLng? me, LatLng dest) {
  var label = rawLabel.trim();
  if (label.isEmpty) return '→ your next stop';
  label = label.replaceFirst(RegExp(r'^deliver to ', caseSensitive: false), '').trim();
  if (me != null) {
    final metres = const Distance().as(LengthUnit.Meter, me, dest);
    if (metres <= 40) return '✓ Arrived at $label';
    if (metres <= 120) return '≈ $label ahead';
  }
  return '→ $label';
}

class InAppNavigatorScreen extends StatefulWidget {
  final double destLat;
  final double destLng;
  final String label;

  /// True when the destination is a DEPOT (rider navigating post-collection):
  /// the pin renders the warehouse badge, not the storefront one.
  final bool destIsDepot;

  /// The other half of the job (sender's stop when heading to the depot, depot
  /// when heading to the sender) — drawn as a context pin so the rider sees
  /// the whole job on one map, like the sender's tracking view does.
  final double? otherLat;
  final double? otherLng;
  final bool otherIsDepot;
  final String? otherLabel;

  /// True when the destination could not be geocoded to a street pin and the
  /// navigator is using a city-centre anchor. Shown honestly in the UI.
  final bool approximateLocation;

  /// Server-decided vehicle class so the rider navigator shows the same
  /// branded bike/car the sender sees on the tracking map.
  final String vehicleClass;

  const InAppNavigatorScreen({
    super.key,
    required this.destLat,
    required this.destLng,
    required this.label,
    this.destIsDepot = false,
    this.otherLat,
    this.otherLng,
    this.otherIsDepot = false,
    this.otherLabel,
    this.vehicleClass = 'motorcycle',
    this.approximateLocation = false,
  });

  @override
  State<InAppNavigatorScreen> createState() => _InAppNavigatorScreenState();
}

class _InAppNavigatorScreenState extends State<InAppNavigatorScreen> with WidgetsBindingObserver {
  LatLng? _me;
  double _speedKmh = 0;
  double? _gpsHeadingDeg; // last trusted GPS heading
  double _riderHeading = 0; // smoothed heading for the vehicle nose
  DateTime? _lastFixAt;
  LatLng _destPos = const LatLng(0, 0);
  String _destLabel = '';
  RouteResult? _route;
  int _selectedRouteIndex = 0;
  bool _routeLoading = false;
  bool _searchExpanded = false;
  bool _engineDown = false;
  String _error = '';
  Timer? _timer;
  Timer? _searchDebounce;
  final _search = TextEditingController();
  final FlutterTts _tts = FlutterTts();
  bool _voiceOn = true; // one-tap mute, persisted via StepSounds

  // GPS-DRIVEN VOICE: one cue at a time, triggered by the rider's distance to
  // the NEXT maneuver point — never a timed read of the whole step list.
  int _cueIndex = 0;
  final Set<int> _spokenDistanceBands = {};
  DateTime? _lastSpokeAt;
  String? _spokenSignature; // maneuver identity — survives a re-route
  double _cueDistance = 0; // drives the live visual cue banner
  final _searchFocus = FocusNode();
  bool _searchBusy = false;
  List<MapSearchResult> _results = const [];
  // Search-only highlight: never changes the active destination/route.
  LatLng? _searchPin;
  String? _searchPinLabel;
  List<SavedPlace> _saved = const [];

  StreamSubscription<Position>? _guidanceSub;
  @override
  void initState() {
    super.initState();
    unawaited(_setupTts());
    _destPos = LatLng(widget.destLat, widget.destLng);
    _destLabel = widget.label;
    WidgetsBinding.instance.addObserver(this);
    _fix();
    // Watchdog: a dead or paused GPS stream used to freeze the map forever
    // once the first fix landed (_me != null). Now a fix older than 15 s is
    // re-requested, and the stream is restarted if it stopped delivering.
    _timer = Timer.periodic(const Duration(seconds: 10), (_) {
      final last = _lastFixAt;
      if (last == null || DateTime.now().difference(last).inSeconds >= 15) _fix();
    });
    _startGuidance();
    StepSounds.load().then((_) async {
      if (!mounted) return;
      setState(() => _voiceOn = StepSounds.voiceGuidance);
      try { await _tts.setSpeechRate(StepSounds.voiceRate); } catch (_) {}
    });
    SavedPlaces.load().then((list) { if (mounted) setState(() => _saved = list); });
  }

  /// Screen-off / Doze / a permission granted in Settings while navigating:
  /// restart the stream on resume (the queue screen already does this; the
  /// navigator used to stay frozen at its last fix for the whole session).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final last = _lastFixAt;
    if (last == null || DateTime.now().difference(last).inSeconds >= 15) {
      _startGuidance();
      _fix();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _guidanceSub?.cancel();
    _searchDebounce?.cancel();
    unawaited(_tts.stop());
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _setupTts() async {
    try {
      await StepSounds.load();
      final languages = await _tts.getLanguages;
      final voice = languages.contains('en-GB') ? 'en-GB' : 'en-US';
      await _tts.setLanguage(voice);
      await _tts.setSpeechRate(StepSounds.voiceRate);
      await _tts.setVolume(1.0);
      await _tts.awaitSpeakCompletion(true);
    } catch (_) {/* guidance still works visually */}
  }

  /// 1-second GPS stream. On Android a plain [LocationSettings] silently
  /// falls back to the fused provider's 5 s interval, so the "1 s" stream was
  /// really 5 s (frozen pin, then a jump). [AndroidSettings] with an explicit
  /// interval makes it actually 1 Hz; other platforms keep plain settings.
  void _startGuidance() {
    unawaited(_guidanceSub?.cancel());
    final settings = Platform.isAndroid
        ? AndroidSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 2,
            intervalDuration: const Duration(seconds: 1),
          )
        : const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 5);
    _guidanceSub = Geolocator.getPositionStream(locationSettings: settings).listen((pos) {
      if (!mounted) return;
      _lastFixAt = DateTime.now();
      final me = LatLng(pos.latitude, pos.longitude);
      final kmh = (pos.speed * 3.6);
      final display = kmh < 2.0 ? 0.0 : kmh;
      if (pos.heading >= 0) _gpsHeadingDeg = pos.heading;
      // Trust GPS heading only while moving; otherwise hold the last one.
      _riderHeading = gpsHeadingOrFallback(
        gpsHeadingDeg: _gpsHeadingDeg,
        speedKmh: display,
        fallback: _riderHeading,
      );
      setState(() { _me = me; _speedKmh = display.clamp(0.0, 200.0); _error = ''; });
      final moved = _lastRouteFix == null ||
          const Distance().as(LengthUnit.Meter, _lastRouteFix!, me) > 150;
      if (_route == null || moved) unawaited(_refreshRoute());
      unawaited(_speakNextCue());
    }, onError: (Object e) {
      // Never swallow: say it, and restart the stream so the map recovers.
      if (mounted) setState(() => _error = 'Lost GPS signal — retrying. Keep Location on.');
      Future<void>.delayed(const Duration(seconds: 3), () {
        if (mounted) _startGuidance();
      });
    });
  }

  LatLng get _dest => _destPos;

  Future<void> _fix() async {
    try {
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
        if (mounted) setState(() => _error = 'Location denied — the map still shows the stop, but not you. Enable Location for DropOff.');
        return;
      }
      final service = await Geolocator.isLocationServiceEnabled();
      if (!service) {
        if (mounted) setState(() => _error = 'Location is off on this phone — turn it on to see yourself on the map.');
        return;
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      );
      if (!mounted) return;
      final moved = _lastRouteFix == null || const Distance().as(LengthUnit.Meter, _lastRouteFix!, LatLng(pos.latitude, pos.longitude)) > 150;
      setState(() {
        _me = LatLng(pos.latitude, pos.longitude);
        _error = '';
      });
      if (_route == null || moved) await _refreshRoute();
      // Spoken strictly from where the rider IS now — one instruction, and
      // only when the next turn is close enough to matter.
      await _speakNextCue();
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not get your position — check Location and try again.');
    }
  }

  LatLng? _lastRouteFix;

  /// Re-anchor the spoken cue to the maneuver nearest the rider whenever the
  /// route is (re)built. A re-route every 150 m must not restart the narration.
  void _syncCues(RouteResult? route, LatLng me) {
    final steps = route?.steps ?? const <RouteStep>[];
    final previousSig = _spokenSignature;
    var next = 0;
    var best = double.infinity;
    for (var i = 0; i < steps.length; i++) {
      final loc = steps[i].location;
      if (loc == null) continue;
      final d = const Distance().as(LengthUnit.Meter, me, loc);
      if (d < best) { best = d; next = i; }
    }
    _cueIndex = next;
    final loc = steps.isEmpty ? null : steps[next.clamp(0, steps.length - 1)].location;
    final sig = loc == null ? '' : '${steps[next.clamp(0, steps.length - 1)].instruction}|${loc.latitude}|${loc.longitude}';
    // Only re-arm narration for a genuinely different maneuver; the frequent
    // 150 m re-routes must not re-speak a cue the rider already heard.
    if (sig != previousSig) {
      _spokenDistanceBands.clear();
      _lastSpokeAt = null;
      _spokenSignature = sig;
    }
  }

  /// Speak ONE upcoming turn, driven by live GPS. Steps without a maneuver
  /// point are skipped silently — better quiet than a paragraph read aloud.
  Future<void> _speakNextCue() async {
    if (!_voiceOn) return;
    final me = _me;
    final steps = _route?.steps ?? const <RouteStep>[];
    if (me == null || steps.isEmpty || _cueIndex >= steps.length) return;
    const d = Distance();

    // Skip maneuvers already passed: inside 25 m of the point, or when the
    // following maneuver is now nearer than this one.
    while (_cueIndex < steps.length - 1) {
      final cur = steps[_cueIndex].location;
      final next = steps[_cueIndex + 1].location;
      if (cur == null) { _cueIndex++; _spokenDistanceBands.clear(); continue; }
      final curM = d.as(LengthUnit.Meter, me, cur);
      if (curM <= 25) { _cueIndex++; _spokenDistanceBands.clear(); continue; }
      if (next != null && d.as(LengthUnit.Meter, me, next) < curM) {
        _cueIndex++;
        _spokenDistanceBands.clear();
        continue;
      }
      break;
    }
    if (_cueIndex >= steps.length) return;

    final loc = steps[_cueIndex].location;
    if (loc == null) return;
    final metres = d.as(LengthUnit.Meter, me, loc);
    if (metres > 400) return; // not yet — no long-range "read everything"
    if (mounted) setState(() => _cueDistance = metres);

    // THROTTLE FIRST: a consumed band must never be marked "spoken" when the
    // time guard drops the cue (manual Refresh made cues disappear entirely).
    final now = DateTime.now();
    if (_lastSpokeAt != null && now.difference(_lastSpokeAt!).inSeconds < 6) return;

    final band = metres <= 30 ? 0 : metres <= 100 ? 1 : metres <= 250 ? 2 : 3;
    if (!_spokenDistanceBands.add(band)) return;
    _lastSpokeAt = now;

    final instruction = steps[_cueIndex].instruction.trim();
    final lowering = instruction.isEmpty
        ? instruction
        : '${instruction[0].toLowerCase()}${instruction.substring(1)}';
    final isArrival = lowering.startsWith('arrive') || lowering.contains('destination');
    final distanceM = (metres / 10).round() * 10;
    final distancePhrase = distanceM >= 1000
        ? '${(distanceM / 1000).toStringAsFixed(1)} kilometres'
        : '$distanceM metres';
    final say = band == 0
        ? (isArrival ? "You've arrived at $_destLabel." : 'Now, $lowering.')
        : band == 1
            ? 'In $distancePhrase, $lowering.'
            : 'In $distancePhrase, $lowering.';
    try { await _tts.setSpeechRate(StepSounds.voiceRate); } catch (_) {}
    await _tts.speak(say).catchError((_) => 0);
  }
  Future<void> _refreshRoute() async {
    final me = _me;
    if (me == null || _routeLoading) return;
    setState(() => _routeLoading = true);
    final route = await MapServices.route(me, _dest);
    if (!mounted) return;
    setState(() {
      _route = route; // null → fall back to straight line for the pin-line only
      _engineDown = route == null;
      _routeLoading = false;
      _lastRouteFix = me;
    });
    _syncCues(route, me);
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    if (value.trim().length < 3) {
      setState(() => _results = const []);
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 400), () async {
      setState(() => _searchBusy = true);
      // Saved places answer instantly and offline — never an empty box.
      final q = value.trim().toLowerCase();
      final local = _saved.where((p) => p.label.toLowerCase().contains(q)).map((p) =>
          MapSearchResult(p.label, LatLng(p.lat ?? _destPos.latitude, p.lng ?? _destPos.longitude))).toList();
      final hits = await MapServices.search(value, bias: _me);
      if (!mounted) return;
      final seen = <String>{};
      setState(() {
        _results = [...local, ...hits].where((r) => seen.add(r.label.toLowerCase())).toList();
        _searchBusy = false;
      });
    });
  }

  void _pickResult(MapSearchResult r) {
    // Search is search-only: highlight the place on the map without changing
    // the active destination or route (owner request 2026-11-24).
    unawaited(SavedPlaces.remember(r.label, lat: r.point.latitude, lng: r.point.longitude).then((_) => SavedPlaces.load()).then((list) {
      if (mounted) setState(() => _saved = list);
    }));
    setState(() {
      _searchPin = r.point;
      _searchPinLabel = r.label;
      _results = const [];
      _search.clear();
    });
    _searchFocus.unfocus();
  }

  IconData _stepIcon(String instruction) {
    final t = instruction.toLowerCase();
    if (t.contains('roundabout')) return Icons.roundabout_left;
    if (t.contains('u-turn') || t.contains('uturn')) return Icons.u_turn_left;
    if (t.contains('merge') || t.contains('ramp')) return Icons.merge;
    if (t.startsWith('arrive') || t.contains('destination')) return Icons.flag;
    if (t.contains('left')) return Icons.turn_left;
    if (t.contains('right')) return Icons.turn_right;
    if (t.startsWith('head') || t.startsWith('depart')) return Icons.navigation;
    return Icons.straight;
  }

  void _openCueSheet() {
    final steps = _route?.steps ?? const [];
    if (steps.isEmpty) return;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.55,
        minChildSize: 0.3,
        maxChildSize: 0.92,
        builder: (ctx, controller) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 2, 20, 8),
            child: Row(children: [
              const Icon(Icons.format_list_bulleted, color: AppColors.forest),
              const SizedBox(width: 8),
              Expanded(child: Text('Turn-by-turn · $_destLabel', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15))),
            ]),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.separated(
              controller: controller,
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
              itemCount: steps.length,
              separatorBuilder: (_, __) => const SizedBox(height: 2),
              itemBuilder: (ctx, i) {
                final s = steps[i];
                return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Container(
                    width: 34, height: 34,
                    decoration: BoxDecoration(color: AppColors.forest.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
                    child: Icon(_stepIcon(s.instruction), size: 18, color: AppColors.forest),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(s.instruction, style: const TextStyle(fontSize: 15.5, height: 1.4, fontWeight: FontWeight.w700)),
                  )),
                  if (s.distanceMetres >= 50)
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Text(s.distanceMetres >= 1000 ? '${(s.distanceMetres / 1000).toStringAsFixed(1)} km' : '${s.distanceMetres.round()} m',
                          style: const TextStyle(color: AppColors.muted, fontSize: 12.5, fontWeight: FontWeight.w800)),
                    ),
                ]);
              },
            ),
          ),
        ]),
      ),
    );
  }

  /// The app-bar suffix follows the CURRENT destination, not a frozen caption:
  /// it changes when the rider re-routes to a saved place / search result and
  Widget _routeChip(String label, int index, bool selected) {
    return GestureDetector(
      onTap: () {
        setState(() => _selectedRouteIndex = index);
        if (_route != null) _syncCues(index == 0 ? _route! : _route!.alternatives[index - 1], _me ?? _dest);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? AppColors.forest : Colors.white.withValues(alpha: 0.94),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: selected ? AppColors.forest : AppColors.forest.withValues(alpha: 0.28)),
          boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 3, offset: Offset(0, 1))],
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(selected ? Icons.check_circle : Icons.alt_route,
              size: 14, color: selected ? AppColors.mint : AppColors.forest),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w900, color: selected ? Colors.white : AppColors.forest)),
        ]),
      ),
    );
  }

  /// again as she approaches and arrives. Short, arrow-led and single-line so
  /// it can never collapse into vertical text on a 320 px phone.
  String _destinationSuffix() => navigatorTitleSuffix(_destLabel, _me, _destPos);

  @override
  Widget build(BuildContext context) {
    final me = _me;
    final route = _route;
    final activeRoute = (_selectedRouteIndex == 0 || route == null)
        ? route
        : (route.alternatives.isNotEmpty && _selectedRouteIndex - 1 < route.alternatives.length
            ? route.alternatives[_selectedRouteIndex - 1]
            : route);
    final routePoints = activeRoute?.points;
    final isStraight = routePoints == null || routePoints.length < 3 || _engineDown;
    final displayLine = routePoints ?? (me == null ? null : [me, _dest]);
    final distanceLabel = activeRoute?.distanceLabel ?? (me == null ? null : RouteResult.straightLine(me, _dest).distanceLabel);
    final durationLabel = activeRoute?.durationLabel ?? (me == null ? null : RouteResult.straightLine(me, _dest).durationLabel);
    final altRoutes = route == null
        ? null
        : [
            if (_selectedRouteIndex != 0) route.points,
            for (var i = 0; i < route.alternatives.length; i++)
              if (i + 1 != _selectedRouteIndex) route.alternatives[i].points,
          ];

    return Scaffold(
      appBar: AppBar(
        // Green heading (owner 2026-11-26): the navigation header is DropOff
        // forest with a mint subtitle, so it reads as our product, not a stock
        // white app bar over a map.
        backgroundColor: AppColors.forest,
        surfaceTintColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
        titleSpacing: 16,
        title: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Navigate', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18, color: Colors.white)),
            ConstrainedBox(
              // Bounded width + single line: a long depot/recipient name must
              // ellipsise, never wrap one character per line (owner layout
              // invariant, AGENTS.md).
              constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width - 150),
              child: Text(_destinationSuffix(), maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppColors.mint)),
            ),
          ],
        ),
        actions: [
          IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: () { _fix(); }),
          IconButton(
            tooltip: _voiceOn ? 'Mute voice guidance' : 'Turn on voice guidance',
            icon: Icon(_voiceOn ? Icons.volume_up : Icons.volume_off),
            onPressed: () async {
              await StepSounds.setVoiceGuidance(!_voiceOn);
              if (!mounted) return;
              setState(() => _voiceOn = !_voiceOn);
              await _tts.stop();
              if (_voiceOn && _me != null) {
                _syncCues(_route, _me!);
                _lastSpokeAt = null;
                unawaited(_speakNextCue());
              }
            },
          ),
        ],
      ),
      body: Stack(children: [
        RiderMap(
          pickup: _dest,
          pickupIsDepot: widget.destIsDepot,
          rider: me,
          // Only once a real GPS heading exists - otherwise the marker keeps
          // following the road segment, which is better than pointing north.
          riderHeadingDeg: _gpsHeadingDeg == null ? null : _riderHeading,
          speedKmh: _speedKmh,
          route: displayLine,
          routeIsStraightLine: isStraight,
          alternativeRoutes: altRoutes,
          vehicleClass: widget.vehicleClass,
          // The other half of the job as context: depot gets the full
          // warehouse pin, a sender stop gets the small storefront badge.
          depot: (widget.otherLat != null && widget.otherIsDepot)
              ? LatLng(widget.otherLat!, widget.otherLng!)
              : null,
          depotName: widget.destIsDepot ? _destLabel : (widget.otherIsDepot ? widget.otherLabel : null),
          // Other half of the job + the growing saved-places collection, all
          // as pins on our own map.
          stops: [
            if (widget.otherLat != null && !widget.otherIsDepot)
              {
                'lat': widget.otherLat,
                'lng': widget.otherLng,
                'kind': 'pickup',
                if (widget.otherLabel != null) 'label': widget.otherLabel,
              },
            for (final p in _saved)
              if (p.lat != null && p.lng != null)
                {'lat': p.lat, 'lng': p.lng, 'kind': 'saved', 'label': p.label},
          ],
          selectedSavedLabel: _destLabel,
          frequentSavedLabels: {
            for (final p in _saved.take(6)) p.label,
          },
          onSavedTap: (label) {
            final place = _saved.where((p) => p.label == label).firstOrNull;
            if (place?.lat == null || place?.lng == null) return;
            _pickResult(MapSearchResult(label, LatLng(place!.lat!, place.lng!)));
          },
          searchPin: _searchPin,
          searchPinLabel: _searchPinLabel,
          city: 'Lusaka',
        ),
        // ONE SafeArea-bounded bottom column: the live cue banner can no
        // longer paint over the route chips, and nothing hides under the
        // system gesture bar (owner 2026-11-25).
        Positioned(
          left: 12,
          right: 12,
          bottom: 0,
          child: SafeArea(
            top: false,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              // Location problems (_fix): shown here, full-width, so a denied
              // permission or switched-off GPS is never a silent dead map.
              if (_error.isNotEmpty)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF3C7),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.amber),
                  ),
                  child: Row(children: [
                    const SizedBox(
                      width: 36,
                      child: Icon(Icons.location_off, color: AppColors.amber, size: 20),
                    ),
                    Expanded(
                      child: Text(_error,
                          softWrap: true,
                          style: const TextStyle(color: AppColors.ink, fontSize: 12.5, fontWeight: FontWeight.w700, height: 1.3)),
                    ),
                  ]),
                ),
              // ROUTE CARD - distance, ETA and a way into the step list. This
              // existed in an older build and was dropped, leaving the labels
              // computed but never rendered. Bigger + green-headed now
              // (owner 2026-11-26) so it is readable at a glance in traffic.
              if (activeRoute != null)
                Card(
                  margin: EdgeInsets.zero,
                  clipBehavior: Clip.antiAlias,
                  elevation: 5,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Container(
                      color: AppColors.forest,
                      padding: const EdgeInsets.fromLTRB(12, 6, 10, 6),
                      child: Row(children: [
                        const Icon(Icons.route, color: AppColors.mint, size: 16),
                        const SizedBox(width: 6),
                        const Expanded(
                          child: Text('ROUTE',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w900, letterSpacing: 1.1)),
                        ),
                        if (route != null && route.steps.isNotEmpty)
                          InkWell(
                            onTap: _openCueSheet,
                            borderRadius: BorderRadius.circular(20),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                              decoration: BoxDecoration(color: AppColors.amber, borderRadius: BorderRadius.circular(20)),
                              child: Text('Steps (${route.steps.length})',
                                  style: const TextStyle(color: AppColors.ink, fontWeight: FontWeight.w900, fontSize: 11)),
                            ),
                          ),
                      ]),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Expanded(
                            flex: 3,
                            child: Row(children: [
                              const Icon(Icons.straighten, size: 16, color: AppColors.forestLight),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(distanceLabel ?? 'Route',
                                    maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 17, color: AppColors.forest)),
                              ),
                            ]),
                          ),
                          Container(width: 1, height: 20, color: AppColors.line),
                          const SizedBox(width: 10),
                          Flexible(
                            flex: 2,
                            child: Row(children: [
                              const Icon(Icons.schedule, size: 16, color: AppColors.forestLight),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(durationLabel ?? '',
                                    maxLines: 1, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15, color: AppColors.forestLight)),
                              ),
                            ]),
                          ),
                        ]),
                        const SizedBox(height: 3),
                        Text(_destLabel,
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.muted)),
                      ]),
                    ),
                  ]),
                ),
              if (route != null && route.alternatives.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      _routeChip('Route 1', 0, _selectedRouteIndex == 0),
                      for (var i = 0; i < route.alternatives.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(left: 8),
                          child: _routeChip('Route ${i + 2}', i + 1, _selectedRouteIndex == i + 1),
                        ),
                    ]),
                  ),
                ),
              if (_route != null && _cueIndex < _route!.steps.length)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: IgnorePointer(
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [AppColors.forest, Color(0xFF14523F)],
                        ),
                        borderRadius: BorderRadius.circular(16),
                        boxShadow: [
                          BoxShadow(color: AppColors.forest.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 4)),
                        ],
                      ),
                      padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
                      child: Row(children: [
                        Container(
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            color: AppColors.amber.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(color: AppColors.amber.withValues(alpha: 0.55)),
                          ),
                          child: Icon(_stepIcon(_route!.steps[_cueIndex].instruction), color: AppColors.amber, size: 28),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            _route!.steps[_cueIndex].instruction,
                            maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 15.5, height: 1.25),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(color: AppColors.amber, borderRadius: BorderRadius.circular(12)),
                          child: Text(_cueDistance >= 1000
                              ? '${(_cueDistance / 1000).toStringAsFixed(1)} km'
                              : '${(_cueDistance / 10).round() * 10} m',
                              style: const TextStyle(color: AppColors.ink, fontWeight: FontWeight.w900, fontSize: 15)),
                        ),
                      ]),
                    ),
                  ),
                ),
            ]),
          ),
        ),
        Positioned(
          top: 60,
          right: 12,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text('${_speedKmh.round()} km/h',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 13)),
          ),
        ),
        // Floating search - search-only (never sets destination). Placed below
        // the compass/basemap banner so it does not obstruct map controls.
        if (!_searchExpanded)
          Positioned(
            top: 112, // below the speedometer (which owns top: 60, right: 12)
            right: 12,
            child: Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(24),
              elevation: 4,
              child: InkWell(
                borderRadius: BorderRadius.circular(24),
                onTap: () => setState(() => _searchExpanded = true),
                child: const Padding(
                  padding: EdgeInsets.all(10),
                  child: Icon(Icons.search, color: AppColors.forest, size: 22),
                ),
              ),
            ),
          ),
        if (_searchExpanded)
          Positioned(
            left: 12,
            right: 96, // clear of the speedometer badge at right: 12
            top: 60,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.forest.withValues(alpha: 0.35)),
                boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 8, offset: Offset(0, 2))],
              ),
              child: TextField(
                controller: _search,
                focusNode: _searchFocus,
                onChanged: _onSearchChanged,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: 'Search places — e.g. Kabwata market',
                  prefixIcon: const Icon(Icons.search, color: AppColors.forest),
                  suffixIcon: _searchBusy
                      ? const Padding(padding: EdgeInsets.all(12), child: AppLogoSpinner(size: 18))
                      : (_search.text.isNotEmpty
                          ? IconButton(tooltip: 'Clear search', icon: const Icon(Icons.close), onPressed: () => setState(() { _search.clear(); _results = const []; _searchPin = null; _searchPinLabel = null; }))
                          : null),
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                ),
              ),
            ),
            if (_results.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(top: 6),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.forest.withValues(alpha: 0.3)),
                  boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 10, offset: Offset(0, 4))],
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 260),
                  child: ListView.separated(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    itemCount: (_saved.isEmpty ? 0 : _saved.length + 1) + _results.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (ctx, i) {
                      // Saved places first (growing list), then live results.
                      final savedCount = _saved.isEmpty ? 0 : _saved.length + 1;
                      if (_saved.isNotEmpty && i == 0) {
                        return const ListTile(
                          dense: true,
                          title: Text('SAVED PLACES', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 10.5, letterSpacing: 0.7, color: AppColors.forest)),
                        );
                      }
                      if (i < savedCount) {
                        final p = _saved[i - 1];
                        return ListTile(
                          dense: true,
                          leading: const Icon(Icons.bookmark_border, color: AppColors.forest),
                          title: Text(p.label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                          onTap: p.lat == null || p.lng == null
                              ? null
                              : () => _pickResult(MapSearchResult(p.label, LatLng(p.lat!, p.lng!))),
                          subtitle: p.lat == null ? const Text('No pin — search-only address', style: TextStyle(fontSize: 10.5, color: AppColors.muted)) : null,
                        );
                      }
                      final r = _results[i - savedCount];
                      return ListTile(
                        dense: true,
                        leading: const Icon(Icons.place_outlined, color: AppColors.forest),
                        title: Text(r.label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                        onTap: () => _pickResult(r),
                      );
                    },
                  ),
                ),
              ),
          ]),
        ),
      ],
      ),
      // Destination bar
    );
  }
}

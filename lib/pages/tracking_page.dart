import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../constants/colors.dart';
import '../models/message_model.dart';
import '../models/request_model.dart';
import '../services/request_service.dart';
import '../services/deep_link_navigation_service.dart';
import '../services/map_search_service.dart';
import '../widgets/traffic_status_badge.dart';
import 'chat_page.dart';
import 'driver/intersection_search_page.dart';

class TrackingPage extends StatefulWidget {
  const TrackingPage({
    super.key,
    required this.requestId,
    required this.isDriver,
    this.driverId,
  });

  final String requestId;
  final bool isDriver;
  final String? driverId;

  @override
  State<TrackingPage> createState() => _TrackingPageState();
}

class _TrackingPageState extends State<TrackingPage> {
  AmbulanceRequest? _request;
  StreamSubscription<AmbulanceRequest?>? _sub;
  StreamSubscription<int>? _nearbyDriversSub;
  Timer? _locationRefreshTimer;
  Timer? _pendingTimeoutTimer;
  Timer? _terminalPopTimer;
  GoogleMapController? _mapController;
  final _mapSearchService = MapSearchService();
  Set<Polyline> _routePolylines = const {};
  DrivingRoute? _activeRoute;
  String? _routeLoadedForId;
  int _nearbyDriverCount = 0;
  bool _updatingStatus = false;
  bool _noDriverAvailable = false;
  bool _expiringPendingRequest = false;
  bool _terminalPopScheduled = false;

  static const _defaultCenter = LatLng(22.8996, 89.5023);

  @override
  void initState() {
    super.initState();
    RequestService.expireStalePendingRequests();
    _sub = RequestService.streamRequest(widget.requestId).listen(
      _handleRequestUpdate,
      onError: (Object error) {
        debugPrint('Tracking stream failed: $error');
      },
    );
    _locationRefreshTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      _refreshRequest();
    });
  }

  void _handleRequestUpdate(AmbulanceRequest? req) {
    if (!mounted) return;
    final dispatchChanged =
        req != null &&
        (req.id != _request?.id ||
            req.status != _request?.status ||
            req.driverId != _request?.driverId);
    setState(() => _request = req);
    _syncPendingTimeout(req);

    if (req == null) return;

    if (widget.isDriver &&
        (req.status == RequestStatus.pending ||
            (widget.driverId != null &&
                req.driverId != null &&
                req.driverId != widget.driverId))) {
      _stopLiveTracking();
      _scheduleAutoPop();
      return;
    }

    if (req.status == RequestStatus.completed ||
        req.status == RequestStatus.cancelled) {
      _stopLiveTracking();
      _scheduleAutoPop(delay: const Duration(seconds: 2));
      return;
    }

    if (_routeLoadedForId != req.id) _loadRoute(req);
    if (dispatchChanged) {
      _watchNearbyDrivers(req);
      _animateToRelevantPin();
    }
  }

  void _stopLiveTracking() {
    _locationRefreshTimer?.cancel();
    _locationRefreshTimer = null;
    _pendingTimeoutTimer?.cancel();
    _pendingTimeoutTimer = null;
    _nearbyDriversSub?.cancel();
    _nearbyDriversSub = null;
    _sub?.cancel();
    _sub = null;
  }

  void _scheduleAutoPop({Duration delay = Duration.zero}) {
    if (_terminalPopScheduled) return;
    _terminalPopScheduled = true;
    _terminalPopTimer?.cancel();
    _terminalPopTimer = Timer(delay, () {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    });
  }

  Future<void> _refreshRequest() async {
    // The pending-request sweep runs on open and on stream events; the 3 s
    // tick only re-reads this request (and the driver's live position).
    try {
      final request = await RequestService.getRequest(widget.requestId);
      if (!mounted || request == null) return;
      _handleRequestUpdate(request);
    } catch (error) {
      debugPrint('Tracking refresh failed: $error');
    }
  }

  void _syncPendingTimeout(AmbulanceRequest? request) {
    _pendingTimeoutTimer?.cancel();
    _pendingTimeoutTimer = null;
    if (widget.isDriver ||
        request == null ||
        request.status != RequestStatus.pending) {
      return;
    }

    const searchWindow = Duration(minutes: 10);
    final remaining =
        searchWindow - DateTime.now().difference(request.createdAt);
    if (remaining <= Duration.zero) {
      _expirePendingRequest(request.id);
    } else {
      _pendingTimeoutTimer = Timer(
        remaining,
        () => _expirePendingRequest(request.id),
      );
    }
  }

  Future<void> _expirePendingRequest(String requestId) async {
    if (_expiringPendingRequest) return;
    _expiringPendingRequest = true;
    try {
      final expired = await RequestService.expirePendingRequest(requestId);
      if (expired && mounted) {
        setState(() => _noDriverAvailable = true);
      }
    } catch (error) {
      debugPrint('Pending request expiry failed: $error');
    } finally {
      _expiringPendingRequest = false;
    }
  }

  void _watchNearbyDrivers(AmbulanceRequest request) {
    _nearbyDriversSub?.cancel();
    if (request.status != RequestStatus.pending) {
      setState(() => _nearbyDriverCount = 0);
      return;
    }
    _nearbyDriversSub =
        RequestService.streamNearbyDriverCount(
          pickupLat: request.pickupLat,
          pickupLng: request.pickupLng,
          requestedAt: request.createdAt,
        ).listen(
          (count) {
            if (mounted) setState(() => _nearbyDriverCount = count);
          },
          onError: (Object error) {
            debugPrint('Nearby drivers stream failed: $error');
          },
        );
  }

  Future<void> _loadRoute(AmbulanceRequest request) async {
    _routeLoadedForId = request.id;
    try {
      final route = await _mapSearchService.getDrivingRoute(
        start: LatLng(request.pickupLat, request.pickupLng),
        destination: LatLng(request.destinationLat, request.destinationLng),
      );
      if (!mounted || _request?.id != request.id) return;
      setState(() {
        _activeRoute = route;
        _routePolylines = {
          Polyline(
            polylineId: const PolylineId('active-route'),
            points: route.points,
            color: AppColors.primary,
            width: 6,
          ),
        };
      });
    } on Exception catch (error) {
      if (_routeLoadedForId == request.id) {
        _routeLoadedForId = null;
      }
      debugPrint('Active route loading failed: $error');
    }
  }

  @override
  void dispose() {
    _stopLiveTracking();
    _terminalPopTimer?.cancel();
    _mapController = null;
    _mapSearchService.dispose();
    super.dispose();
  }

  void _animateToRelevantPin() {
    final req = _request;
    if (req == null || _mapController == null) return;
    LatLng? target;
    if (widget.isDriver) {
      target = req.status == RequestStatus.arrived
          ? LatLng(req.destinationLat, req.destinationLng)
          : LatLng(req.pickupLat, req.pickupLng);
    } else if (req.driverLat != null && req.driverLng != null) {
      target = LatLng(req.driverLat!, req.driverLng!);
    }

    if (target != null) {
      _mapController!.animateCamera(CameraUpdate.newLatLng(target));
    }
  }

  Future<void> _cancelTrip() async {
    final request = _request;
    if (request == null || _updatingStatus) return;
    setState(() => _updatingStatus = true);
    try {
      await RequestService.cancelRequest(
        request.id,
        driverId: widget.isDriver ? widget.driverId : null,
      );
      if (widget.isDriver && mounted) {
        _stopLiveTracking();
        _scheduleAutoPop();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not cancel trip: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _updatingStatus = false);
    }
  }

  Set<Marker> _markers() {
    final req = _request;
    if (req == null) return {};
    final markers = <Marker>{};

    markers.add(
      Marker(
        markerId: const MarkerId('pickup'),
        position: LatLng(req.pickupLat, req.pickupLng),
        infoWindow: InfoWindow(title: 'Pickup: ${req.pickupAddress}'),
        icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
      ),
    );

    markers.add(
      Marker(
        markerId: const MarkerId('destination'),
        position: LatLng(req.destinationLat, req.destinationLng),
        infoWindow: InfoWindow(title: 'Destination: ${req.destinationAddress}'),
        icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed),
      ),
    );

    if (!widget.isDriver && req.driverLat != null && req.driverLng != null) {
      markers.add(
        Marker(
          markerId: const MarkerId('driver'),
          position: LatLng(req.driverLat!, req.driverLng!),
          infoWindow: InfoWindow(
            title: 'Driver: ${req.driverName ?? "Driver"}',
          ),
          icon: BitmapDescriptor.defaultMarkerWithHue(
            BitmapDescriptor.hueOrange,
          ),
        ),
      );
    }

    return markers;
  }

  @override
  Widget build(BuildContext context) {
    final req = _request;
    final isCompleted = req?.status == RequestStatus.completed;
    final isCancelled = req?.status == RequestStatus.cancelled;
    final isActive =
        req?.status == RequestStatus.accepted ||
        req?.status == RequestStatus.enRoute ||
        req?.status == RequestStatus.arrived;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text(widget.isDriver ? 'Active Trip' : 'Tracking your driver'),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          if (widget.isDriver)
            TextButton.icon(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => IntersectionSearchPage(
                    dispatchId: isActive ? widget.requestId : null,
                  ),
                ),
              ),
              icon: const Icon(Icons.traffic_rounded),
              label: const Text('Intersections'),
              style: TextButton.styleFrom(foregroundColor: AppColors.primary),
            ),
        ],
      ),
      floatingActionButton: (!widget.isDriver && req != null && isActive)
          ? FloatingActionButton.extended(
              heroTag: 'chat_fab',
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ChatPage(
                    requestId: req.id,
                    senderRole: SenderRole.user,
                    senderName: req.userName,
                    request: req,
                  ),
                ),
              ),
              backgroundColor: AppColors.primary,
              icon: const Icon(
                Icons.chat_bubble_outline_rounded,
                color: Colors.white,
              ),
              label: Text(
                'Chat',
                style: GoogleFonts.poppins(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            )
          : null,
      body: Stack(
        children: [
          GoogleMap(
            initialCameraPosition: CameraPosition(
              target: req != null
                  ? LatLng(req.pickupLat, req.pickupLng)
                  : _defaultCenter,
              zoom: 14.5,
            ),
            onMapCreated: (c) {
              _mapController = c;
              _animateToRelevantPin();
            },
            markers: _markers(),
            polylines: _routePolylines,
            trafficEnabled: true,
            zoomControlsEnabled: false,
            myLocationButtonEnabled: false,
          ),

          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              decoration: const BoxDecoration(
                color: AppColors.white,
                borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                boxShadow: [
                  BoxShadow(color: Color(0x18000000), blurRadius: 20),
                ],
              ),
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
              child: req == null
                  ? const Center(
                      child: CircularProgressIndicator(
                        color: AppColors.primary,
                      ),
                    )
                  : isCompleted
                  ? _CompletedBanner(req: req)
                  : isCancelled
                  ? _CancelledBanner(noDriverAvailable: _noDriverAvailable)
                  : _StatusInfo(
                      req: req,
                      isDriver: widget.isDriver,
                      nearbyDriverCount: _nearbyDriverCount,
                      activeRoute: _activeRoute,
                      updatingStatus: _updatingStatus,
                      onCancel: _cancelTrip,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}


class _StatusInfo extends StatelessWidget {
  const _StatusInfo({
    required this.req,
    required this.isDriver,
    required this.nearbyDriverCount,
    this.activeRoute,
    required this.updatingStatus,
    required this.onCancel,
  });
  final AmbulanceRequest req;
  final bool isDriver;
  final int nearbyDriverCount;
  final DrivingRoute? activeRoute;
  final bool updatingStatus;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: AppColors.primaryLight,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 10,
                height: 10,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppColors.primary,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                req.status.label,
                style: GoogleFonts.poppins(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.primary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        if (activeRoute != null &&
            activeRoute!.trafficLevel != TrafficLevel.unknown) ...[
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TrafficStatusBadge(
                trafficLevel: activeRoute!.trafficLevel,
                delayMinutes: activeRoute!.trafficDelayMinutes,
              ),
              Text(
                '${activeRoute!.distanceKm.toStringAsFixed(1)} km • ${activeRoute!.durationMinutes} min',
                style: GoogleFonts.poppins(
                  fontSize: 12,
                  color: AppColors.textGrey,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],

        if (!isDriver && req.status == RequestStatus.pending) ...[
          Text(
            '$nearbyDriverCount nearby ambulance${nearbyDriverCount == 1 ? '' : 's'} notified',
            style: GoogleFonts.poppins(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppColors.primary,
            ),
          ),
          Text(
            'Searching within ${RequestService.dispatchRadiusKm(req.createdAt).toStringAsFixed(0)} km. '
            'The search expands automatically.',
            style: GoogleFonts.poppins(fontSize: 12, color: AppColors.textGrey),
          ),
          const SizedBox(height: 14),
        ],

        if (!isDriver &&
            (req.status == RequestStatus.pending ||
                req.status == RequestStatus.accepted ||
                req.status == RequestStatus.enRoute ||
                req.status == RequestStatus.arrived)) ...[
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: updatingStatus ? null : onCancel,
              icon: const Icon(Icons.cancel_outlined),
              label: const Text('Cancel trip'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.warning,
                side: const BorderSide(color: AppColors.warning),
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],

        if (!isDriver && req.driverName != null) ...[
          Text(
            'Your driver',
            style: GoogleFonts.poppins(fontSize: 12, color: AppColors.textGrey),
          ),
          Text(
            req.driverName!,
            style: GoogleFonts.poppins(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: AppColors.textDark,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            req.driverPhone ?? '',
            style: GoogleFonts.poppins(fontSize: 13, color: AppColors.textGrey),
          ),
          const SizedBox(height: 16),
        ],

        _TripRow(
          icon: Icons.my_location_rounded,
          label: 'Pickup',
          value: req.pickupAddress,
        ),
        const SizedBox(height: 8),
        _TripRow(
          icon: Icons.flag_rounded,
          label: 'Destination',
          value: req.destinationAddress,
        ),
        const SizedBox(height: 8),
        _TripRow(
          icon: Icons.payments_rounded,
          label: 'Fare',
          value: '৳${req.estimatedFare}',
        ),
        if (isDriver && req.status != RequestStatus.pending) ...[
          const SizedBox(height: 14),
          Builder(
            builder: (context) {
              final navigateToDestination = req.status == RequestStatus.arrived;
              final navLat = navigateToDestination
                  ? req.destinationLat
                  : req.pickupLat;
              final navLng = navigateToDestination
                  ? req.destinationLng
                  : req.pickupLng;
              return SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () async {
                    final opened =
                        await DeepLinkNavigationService.startGoogleNavigation(
                          destinationLatitude: navLat,
                          destinationLongitude: navLng,
                        );
                    if (!opened && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'Google Maps is not available on this device.',
                          ),
                        ),
                      );
                    }
                  },
                  icon: const Icon(Icons.navigation_rounded),
                  label: Text(
                    navigateToDestination
                        ? 'Navigate to destination'
                        : 'Navigate to pickup',
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: updatingStatus ? null : onCancel,
              icon: const Icon(Icons.cancel_outlined),
              label: const Text('Cancel trip'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.warning,
                side: const BorderSide(color: AppColors.warning),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _CompletedBanner extends StatelessWidget {
  const _CompletedBanner({required this.req});
  final AmbulanceRequest req;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Icon(
        Icons.check_circle_rounded,
        color: AppColors.success,
        size: 52,
      ),
      const SizedBox(height: 12),
      Text(
        'Trip Completed!',
        style: GoogleFonts.poppins(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: AppColors.textDark,
        ),
      ),
      const SizedBox(height: 4),
      Text(
        'Total fare: ৳${req.estimatedFare}',
        style: GoogleFonts.poppins(fontSize: 15, color: AppColors.textGrey),
      ),
      const SizedBox(height: 16),
      Text(
        'Returning in a moment…',
        style: GoogleFonts.poppins(fontSize: 12, color: AppColors.textLight),
      ),
    ],
  );
}

class _CancelledBanner extends StatelessWidget {
  const _CancelledBanner({required this.noDriverAvailable});
  final bool noDriverAvailable;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Icon(Icons.cancel_rounded, color: AppColors.warning, size: 52),
      const SizedBox(height: 12),
      Text(
        noDriverAvailable ? 'No Driver Available' : 'Trip Cancelled',
        style: GoogleFonts.poppins(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: AppColors.textDark,
        ),
      ),
      const SizedBox(height: 4),
      Text(
        noDriverAvailable
            ? 'No driver accepted your request within 10 minutes. Please try again later.'
            : 'The request was cancelled.',
        style: GoogleFonts.poppins(fontSize: 14, color: AppColors.textGrey),
      ),
    ],
  );
}

class _TripRow extends StatelessWidget {
  const _TripRow({
    required this.icon,
    required this.label,
    required this.value,
  });
  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(icon, size: 16, color: AppColors.primary),
      const SizedBox(width: 8),
      Text(
        '$label  ',
        style: GoogleFonts.poppins(fontSize: 12, color: AppColors.textGrey),
      ),
      Expanded(
        child: Text(
          value,
          style: GoogleFonts.poppins(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: AppColors.textDark,
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ],
  );
}

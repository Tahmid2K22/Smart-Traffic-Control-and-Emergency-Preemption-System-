import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../constants/colors.dart';
import '../models/models.dart';
import '../services/hospital_service.dart';
import '../services/map_search_service.dart';
import '../services/places_api_service.dart';
import '../services/request_service.dart';
import '../services/user_service.dart';
import '../widgets/traffic_status_badge.dart';
import 'tracking_page.dart';

class AmbulanceBookingScreen extends StatefulWidget {
  const AmbulanceBookingScreen({
    super.key,
    this.initialDestinationName,
    this.initialDestinationLocation,
  });

  final String? initialDestinationName;
  final LatLng? initialDestinationLocation;

  @override
  State<AmbulanceBookingScreen> createState() => _AmbulanceBookingScreenState();
}

enum _BookingMode { planning, pickingDestination, pickingPickup }

class _AmbulanceBookingScreenState extends State<AmbulanceBookingScreen> {
  static const _defaultCenter = LatLng(22.8996, 89.5023);
  static const _quickCities = <String>[
    'Dhaka, Bangladesh',
    'Chattogram, Bangladesh',
    'Khulna, Bangladesh',
    'Rajshahi, Bangladesh',
    'Sylhet, Bangladesh',
    'Barishal, Bangladesh',
    'Rangpur, Bangladesh',
    'Mymensingh, Bangladesh',
  ];

  final _pickupController = TextEditingController(
    text: 'Detecting current location...',
  );
  final _destinationController = TextEditingController();
  final _destinationFocus = FocusNode();
  Geocoding? _geocoder;
  final _hospitalService = HospitalService();
  final _mapSearchService = MapSearchService();
  final _placesApi = PlacesApiService();
  Timer? _autocompleteTimer;
  int _autocompleteRequestId = 0;
  List<PlaceSuggestion> _destinationSuggestions = const [];
  List<String> _recentSearches = const [];
  GoogleMapController? _mapController;
  StreamSubscription<QuerySnapshot>? _hospitalSubscription;
  List<HospitalModel> _approvedHospitals = const [];
  Set<Polyline> _routePolylines = const {};
  LatLng? _pickup;
  LatLng? _destination;
  LatLng _mapCenter = _defaultCenter;
  _BookingMode _mode = _BookingMode.planning;
  bool _locationReady = false;
  bool _pickupEditedByUser = false;
  String _prePickAddress = '';
  bool _isSearching = false;
  bool _isRouting = false;
  double _routeDistanceKm = 0;
  int _routeDurationMinutes = 0;
  TrafficLevel _trafficLevel = TrafficLevel.unknown;
  int _trafficDelayMinutes = 0;
  int _routeRequestId = 0;
  int _selectedAmbulance = 0;

  final _tiers = const [
    _AmbulanceTier(
      'Basic Ambulance',
      'Standard transport',
      'First aid, stretcher',
      400,
      18,
      Icons.local_shipping_rounded,
      Color(0xFF4A90E2),
    ),
    _AmbulanceTier(
      'ICU Ambulance',
      'Critical care equipped',
      'Ventilator, monitor, nurse',
      900,
      28,
      Icons.monitor_heart_rounded,
      AppColors.primary,
    ),
    _AmbulanceTier(
      'Oxygen / Neonatal',
      'Specialized transport',
      'Oxygen, incubator, specialist',
      1100,
      33,
      Icons.air_rounded,
      Color(0xFF009688),
    ),
  ];

  @override
  void initState() {
    super.initState();
    final initialName = widget.initialDestinationName?.trim();
    final initialLoc = widget.initialDestinationLocation;
    if (initialName != null && initialName.isNotEmpty) {
      _destinationController.text = initialName;
    }
    if (initialLoc != null) {
      _destination = initialLoc;
      _mapCenter = initialLoc;
    } else if (initialName != null && initialName.isNotEmpty) {
      unawaited(_geocode(initialName, isPickup: false));
    }
    _loadRecentSearches();
    _loadCurrentLocation();
    _hospitalSubscription = _hospitalService.approvedHospitalsStream().listen(
      (snapshot) {
        if (!mounted) return;
        setState(() {
          _approvedHospitals = snapshot.docs
              .map(HospitalModel.fromDoc)
              .where(
                (hospital) =>
                    hospital.lat.isFinite &&
                    hospital.lon.isFinite &&
                    hospital.lat >= -90 &&
                    hospital.lat <= 90 &&
                    hospital.lon >= -180 &&
                    hospital.lon <= 180 &&
                    (hospital.lat != 0 || hospital.lon != 0),
              )
              .toList();
        });
      },
      onError: (Object error) {
        debugPrint('Approved hospital locations failed to load: $error');
      },
    );
  }

  Future<void> _loadRecentSearches() async {
    final preferences = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _recentSearches =
          preferences.getStringList('recent_destination_searches') ?? const [];
    });
  }

  Future<void> _rememberSearch(String value) async {
    final query = value.trim();
    if (query.isEmpty) return;
    final preferences = await SharedPreferences.getInstance();
    final searches = [
      query,
      ..._recentSearches.where(
        (item) => item.toLowerCase() != query.toLowerCase(),
      ),
    ].take(5).toList();
    await preferences.setStringList('recent_destination_searches', searches);
    if (mounted) setState(() => _recentSearches = searches);
  }

  @override
  void dispose() {
    _pickupController.dispose();
    _destinationController.dispose();
    _destinationFocus.dispose();
    _autocompleteTimer?.cancel();
    _hospitalSubscription?.cancel();
    _mapController = null;
    _placesApi.dispose();
    _mapSearchService.dispose();
    super.dispose();
  }

  Future<void> _loadCurrentLocation() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return;
      if (!mounted) return;
      var permission = await Geolocator.checkPermission();
      if (!mounted) return;
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (!mounted) return;
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return;
      }

      final cachedPosition = await Geolocator.getLastKnownPosition();
      if (!mounted) return;
      if (cachedPosition != null && !_pickupEditedByUser) {
        _applyPickupPosition(cachedPosition);
      }

      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.medium,
          distanceFilter: 50,
          timeLimit: Duration(seconds: 8),
        ),
      );
      if (!mounted || _pickupEditedByUser) return;
      _applyPickupPosition(position);
    } on TimeoutException {
      // Keep using a cached position when a fresh GPS fix is slow.
    } on Exception catch (error) {
      debugPrint('Current booking location failed: $error');
    }
  }

  void _applyPickupPosition(Position position) {
    if (!mounted ||
        _pickupEditedByUser ||
        _mode == _BookingMode.pickingPickup) {
      return;
    }
    final point = LatLng(position.latitude, position.longitude);
    setState(() {
      _pickup = point;
      _mapCenter = _destination ?? point;
      _locationReady = true;
      _pickupController.text = 'Current location';
    });
    final controller = _mapController;
    if (controller != null) {
      unawaited(controller.animateCamera(CameraUpdate.newLatLng(point)));
    }
    unawaited(_updateAddress(point, isPickup: true));
    unawaited(_optimizeRoute());
  }

  Future<void> _applyMapStyle(GoogleMapController controller) async {
    _mapController = controller;
    final style = await rootBundle.loadString('assets/map_style.json');
    if (!mounted || _mapController != controller) return;
    // Keep for older mobile plugin versions.
    // ignore: deprecated_member_use
    await controller.setMapStyle(style);
    if (!mounted || _mapController != controller) return;
    final focusPoint = _destination ?? _pickup;
    if (focusPoint != null) {
      await controller.animateCamera(CameraUpdate.newLatLng(focusPoint));
    }
  }

  Future<void> _updateAddress(LatLng point, {required bool isPickup}) async {
    try {
      _geocoder ??= Geocoding();
      final marks = await _geocoder!.placemarkFromCoordinates(
        point.latitude,
        point.longitude,
      );
      if (!mounted || marks.isEmpty) return;
      final mark = marks.first;
      final address = [
        mark.street,
        mark.locality,
        mark.administrativeArea,
      ].where((part) => part != null && part.trim().isNotEmpty).join(', ');
      if (isPickup) {
        _pickupController.text = address.isEmpty ? 'Current location' : address;
      } else {
        _destinationController.text = address.isEmpty
            ? 'Pin location'
            : address;
      }
      setState(() {});
    } on Exception {
      // Geocoding failure must not block map-based booking.
    }
  }

  Future<void> _geocode(String value, {required bool isPickup}) async {
    if (value.trim().isEmpty) return;
    if (isPickup) _pickupEditedByUser = true;
    setState(() => _isSearching = true);
    try {
      _geocoder ??= Geocoding();
      final locations = await _geocoder!.locationFromAddress(value.trim());
      if (!mounted) return;
      if (locations.isEmpty) {
        _showMessage('Location not found. Try a more specific address.');
        return;
      }
      final point = LatLng(locations.first.latitude, locations.first.longitude);
      setState(() {
        if (isPickup) {
          _pickup = point;
        } else {
          _destination = point;
          _destinationController.text = value.trim();
        }
        _mapCenter = point;
      });
      await _mapController?.animateCamera(CameraUpdate.newLatLng(point));
      if (!isPickup) await _rememberSearch(value);
      await _optimizeRoute();
    } on Exception {
      if (mounted) {
        _showMessage('Location not found. Try a more specific address.');
      }
    } finally {
      if (mounted) setState(() => _isSearching = false);
    }
  }

  void _onDestinationChanged(String value) {
    _autocompleteTimer?.cancel();
    final requestId = ++_autocompleteRequestId;
    final query = value.trim();
    if (query.isEmpty) {
      setState(() => _destinationSuggestions = const []);
      return;
    }
    _autocompleteTimer = Timer(const Duration(milliseconds: 150), () async {
      final requestText = query;
      if (!mounted) return;
      setState(() => _isSearching = true);
      try {
        var suggestions = await _placesApi.autocomplete(
          input: requestText,
          bias: _mapCenter,
        );
        if (suggestions.isEmpty) {
          final fallback = await _mapSearchService.search(requestText);
          suggestions = fallback
              .map(
                (item) => PlaceSuggestion(
                  placeId: '',
                  description: item.displayName,
                ),
              )
              .toList();
        }
        if (mounted &&
            requestId == _autocompleteRequestId &&
            _destinationController.text.trim() == requestText) {
          setState(() => _destinationSuggestions = suggestions);
        }
      } on Exception {
        try {
          final fallback = await _mapSearchService.search(requestText);
          if (mounted &&
              requestId == _autocompleteRequestId &&
              _destinationController.text.trim() == requestText) {
            setState(() {
              _destinationSuggestions = fallback
                  .map(
                    (item) => PlaceSuggestion(
                      placeId: '',
                      description: item.displayName,
                    ),
                  )
                  .toList();
            });
          }
        } on Exception {
          if (mounted &&
              requestId == _autocompleteRequestId &&
              _destinationController.text.trim() == requestText) {
            setState(() => _destinationSuggestions = const []);
          }
        }
      } finally {
        if (mounted && requestId == _autocompleteRequestId) {
          setState(() => _isSearching = false);
        }
      }
    });
  }

  Future<void> _selectDestinationSuggestion(PlaceSuggestion suggestion) async {
    LatLng? location;
    if (suggestion.placeId.isNotEmpty) {
      try {
        final place = await _placesApi.getPlace(suggestion.placeId);
        if (!mounted) return;
        location = place?.location;
      } on Exception {
        location = null;
      }
    }
    if (location == null) {
      await _geocode(suggestion.description, isPickup: false);
      return;
    }
    final selectedLocation = location;
    setState(() {
      _destination = selectedLocation;
      _mapCenter = selectedLocation;
      _destinationController.text = suggestion.description;
      _destinationSuggestions = const [];
    });
    await _rememberSearch(suggestion.description);
    _destinationFocus.unfocus();
    await _mapController?.animateCamera(
      CameraUpdate.newLatLng(selectedLocation),
    );
    await _optimizeRoute();
  }

  void _startMapPicking({required bool pickup}) {
    setState(() {
      _prePickAddress = pickup
          ? _pickupController.text
          : _destinationController.text;
      _mode = pickup
          ? _BookingMode.pickingPickup
          : _BookingMode.pickingDestination;
      _mapCenter = pickup
          ? (_pickup ?? _defaultCenter)
          : (_destination ?? _mapCenter);
    });
    _mapController?.animateCamera(CameraUpdate.newLatLng(_mapCenter));
  }

  Future<void> _onCameraIdle() async {
    if (_mode == _BookingMode.planning) return;
    await _updateAddress(
      _mapCenter,
      isPickup: _mode == _BookingMode.pickingPickup,
    );
  }

  void _confirmMapLocation() {
    setState(() {
      if (_mode == _BookingMode.pickingPickup) {
        _pickupEditedByUser = true;
        _pickup = _mapCenter;
      } else {
        _destination = _mapCenter;
      }
      _mode = _BookingMode.planning;
    });
    _optimizeRoute();
  }

  void _showSavedPlacesSheet() {
    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Saved & recent places',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textDark,
                ),
              ),
              const SizedBox(height: 12),
              if (_recentSearches.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    'No saved destinations yet. Search a location to save it here.',
                    style: TextStyle(color: AppColors.textGrey),
                  ),
                )
              else
                ..._recentSearches.map(
                  (place) => ListTile(
                    leading: const Icon(
                      Icons.star_rounded,
                      color: AppColors.primary,
                    ),
                    title: Text(place),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      unawaited(_geocode(place, isPickup: false));
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showDifferentCitySheet() {
    showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          children: [
            const Text(
              'Select a city',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: AppColors.textDark,
              ),
            ),
            const SizedBox(height: 8),
            ..._quickCities.map(
              (city) => ListTile(
                leading: const Icon(
                  Icons.public_rounded,
                  color: AppColors.primary,
                ),
                title: Text(city.split(',').first),
                subtitle: Text(city),
                onTap: () async {
                  Navigator.pop(sheetCtx);
                  await _geocode(city, isPickup: false);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _optimizeRoute() async {
    final pickup = _pickup;
    final destination = _destination;
    if (pickup == null || destination == null) return;
    final requestId = ++_routeRequestId;
    setState(() {
      _isRouting = true;
      _routeDistanceKm = 0;
      _routeDurationMinutes = 0;
      _trafficLevel = TrafficLevel.unknown;
      _trafficDelayMinutes = 0;
    });
    try {
      final route = await _mapSearchService.getDrivingRoute(
        start: pickup,
        destination: destination,
      );
      if (!mounted || requestId != _routeRequestId) return;
      setState(() {
        _routePolylines = {
          Polyline(
            polylineId: const PolylineId('optimized-route'),
            points: route.points,
            color: AppColors.primary,
            width: 5,
          ),
        };
        _routeDistanceKm = route.distanceKm;
        _routeDurationMinutes = route.durationMinutes;
        _trafficLevel = route.trafficLevel;
        _trafficDelayMinutes = route.trafficDelayMinutes;
      });
    } on Exception {
      if (mounted && requestId == _routeRequestId) {
        setState(() {
          _routePolylines = const {};
          _routeDistanceKm = 0;
          _routeDurationMinutes = 0;
          _trafficLevel = TrafficLevel.unknown;
          _trafficDelayMinutes = 0;
        });
        _showMessage('Unable to calculate the driving route right now.');
      }
    } finally {
      if (mounted && requestId == _routeRequestId) {
        setState(() => _isRouting = false);
      }
    }
  }

  Future<void> _recenter() async {
    final point = _pickup ?? _defaultCenter;
    await _mapController?.animateCamera(
      CameraUpdate.newCameraPosition(CameraPosition(target: point, zoom: 15.5)),
    );
  }

  Future<void> _requestAmbulance() async {
    final pickup = _pickup;
    final destination = _destination;
    if (pickup == null || destination == null) {
      _showMessage('Add a pickup and destination before booking.');
      return;
    }

    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      _showMessage('You must be logged in to book.');
      return;
    }
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        // Back button must not dismiss: the success path pops this dialog,
        // and a premature dismiss would pop the booking screen instead.
        canPop: false,
        child: const Center(
          child: CircularProgressIndicator(color: AppColors.primary),
        ),
      ),
    );

    try {
      final profile = await UserService.instance.fetch(user.uid);
      final userName = profile?.displayName ?? user.displayName ?? 'User';
      final userPhone = profile?.phone ?? '';

      final requestId = await RequestService.createRequest(
        userFirebaseUid: user.uid,
        userName: userName,
        userPhone: userPhone,
        ambulanceType: _tiers[_selectedAmbulance].name,
        pickupLat: pickup.latitude,
        pickupLng: pickup.longitude,
        pickupAddress: _pickupController.text,
        destinationLat: destination.latitude,
        destinationLng: destination.longitude,
        destinationAddress: _destinationController.text,
        estimatedFare: _estimatedFare,
        distanceKm: _distanceKm,
      );

      if (!mounted) return;
      Navigator.of(context).pop();

      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => TrackingPage(requestId: requestId, isDriver: false),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      Navigator.of(context).pop();
      _showMessage(_bookingErrorMessage(error));
    }
  }

  String _bookingErrorMessage(Object error) {
    final message = error.toString().replaceFirst('Exception: ', '').trim();
    if (message.contains('Supabase is not initialised')) {
      return 'Booking is unavailable because the dispatch server is not configured.';
    }
    return message.isEmpty
        ? 'Booking failed. Please try again.'
        : 'Booking failed: $message';
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  double get _distanceKm => _routeDistanceKm;

  int get _estimatedFare {
    final tier = _tiers[_selectedAmbulance];
    return (tier.baseFare + (_distanceKm * tier.perKm)).round();
  }

  Set<Marker> _markers() {
    final markers = <Marker>{};
    for (final hospital in _approvedHospitals) {
      markers.add(
        Marker(
          markerId: MarkerId('hospital-${hospital.id}'),
          position: LatLng(hospital.lat, hospital.lon),
          infoWindow: InfoWindow(
            title: hospital.name,
            snippet: hospital.address,
          ),
          icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRose),
        ),
      );
    }
    if (_pickup != null) {
      markers.add(
        Marker(
          markerId: const MarkerId('pickup'),
          position: _pickup!,
          infoWindow: const InfoWindow(title: 'Pickup location'),
          icon: BitmapDescriptor.defaultMarkerWithHue(
            BitmapDescriptor.hueAzure,
          ),
        ),
      );
    }
    if (_destination != null && _mode == _BookingMode.planning) {
      markers.add(
        Marker(
          markerId: const MarkerId('destination'),
          position: _destination!,
          infoWindow: const InfoWindow(title: 'Destination'),
          icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed),
        ),
      );
    }
    return markers;
  }

  @override
  Widget build(BuildContext context) {
    final picking = _mode != _BookingMode.planning;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Request ambulance'),
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      body: Stack(
        children: [
          GoogleMap(
            initialCameraPosition: const CameraPosition(
              target: _defaultCenter,
              zoom: 14.5,
            ),
            onMapCreated: _applyMapStyle,
            onCameraMove: (position) => _mapCenter = position.target,
            onCameraIdle: _onCameraIdle,
            markers: _markers(),
            polylines: _routePolylines,
            myLocationEnabled: _locationReady,
            myLocationButtonEnabled: false,
            trafficEnabled: true,
            zoomControlsEnabled: false,
            mapToolbarEnabled: false,
          ),
          if (picking) const _CenterPin(),
          if (picking)
            Positioned(
              top: 16,
              left: 16,
              child: _MapActionButton(
                icon: Icons.close_rounded,
                label: 'Close map picker',
                onPressed: () {
                  setState(() {
                    if (_mode == _BookingMode.pickingPickup) {
                      _pickupController.text = _prePickAddress;
                    } else {
                      _destinationController.text = _prePickAddress;
                    }
                    _mode = _BookingMode.planning;
                  });
                },
              ),
            )
          else
            Positioned(
              top: 16,
              right: 16,
              child: _MapActionButton(
                icon: Icons.my_location_rounded,
                label: 'Recenter map',
                onPressed: _recenter,
              ),
            ),
          if (picking)
            _MapPinSheet(
              isPickup: _mode == _BookingMode.pickingPickup,
              address: _mode == _BookingMode.pickingPickup
                  ? _pickupController.text
                  : _destinationController.text,
              onConfirm: _confirmMapLocation,
            )
          else
            DraggableScrollableSheet(
              initialChildSize: .57,
              minChildSize: .40,
              maxChildSize: .88,
              snap: true,
              snapSizes: const [.57, .88],
              builder: (context, scrollController) => _TripPlanningSheet(
                scrollController: scrollController,
                pickupController: _pickupController,
                destinationController: _destinationController,
                destinationFocus: _destinationFocus,
                isSearching: _isSearching || _isRouting,
                destinationSuggestions: _destinationSuggestions,
                recentSearches: _recentSearches,
                tiers: _tiers,
                selectedIndex: _selectedAmbulance,
                distanceKm: _distanceKm,
                durationMinutes: _routeDurationMinutes,
                trafficLevel: _trafficLevel,
                trafficDelayMinutes: _trafficDelayMinutes,
                estimatedFare: _estimatedFare,
                onPickupSubmitted: (value) => _geocode(value, isPickup: true),
                onPickupChanged: (_) => _pickupEditedByUser = true,
                onDestinationSubmitted: (value) =>
                    _geocode(value, isPickup: false),
                onDestinationChanged: _onDestinationChanged,
                onSuggestionSelected: _selectDestinationSuggestion,
                onRecentSelected: (value) async {
                  await _rememberSearch(value);
                  await _geocode(value, isPickup: false);
                },
                onSetPickupOnMap: () => _startMapPicking(pickup: true),
                onSetDestinationOnMap: () => _startMapPicking(pickup: false),
                onSavedPlacesTap: _showSavedPlacesSheet,
                onDifferentCityTap: _showDifferentCitySheet,
                onSelected: (index) =>
                    setState(() => _selectedAmbulance = index),
                onRequest: _requestAmbulance,
              ),
            ),
        ],
      ),
    );
  }
}

class _TripPlanningSheet extends StatelessWidget {
  const _TripPlanningSheet({
    required this.scrollController,
    required this.pickupController,
    required this.destinationController,
    required this.destinationFocus,
    required this.isSearching,
    required this.destinationSuggestions,
    required this.recentSearches,
    required this.tiers,
    required this.selectedIndex,
    required this.distanceKm,
    required this.durationMinutes,
    required this.trafficLevel,
    required this.trafficDelayMinutes,
    required this.estimatedFare,
    required this.onPickupSubmitted,
    required this.onPickupChanged,
    required this.onDestinationSubmitted,
    required this.onDestinationChanged,
    required this.onSuggestionSelected,
    required this.onRecentSelected,
    required this.onSetPickupOnMap,
    required this.onSetDestinationOnMap,
    required this.onSavedPlacesTap,
    required this.onDifferentCityTap,
    required this.onSelected,
    required this.onRequest,
  });

  final ScrollController scrollController;
  final TextEditingController pickupController;
  final TextEditingController destinationController;
  final FocusNode destinationFocus;
  final bool isSearching;
  final List<PlaceSuggestion> destinationSuggestions;
  final List<String> recentSearches;
  final List<_AmbulanceTier> tiers;
  final int selectedIndex;
  final double distanceKm;
  final int durationMinutes;
  final TrafficLevel trafficLevel;
  final int trafficDelayMinutes;
  final int estimatedFare;
  final ValueChanged<String> onPickupSubmitted;
  final ValueChanged<String> onPickupChanged;
  final ValueChanged<String> onDestinationSubmitted;
  final ValueChanged<String> onDestinationChanged;
  final ValueChanged<PlaceSuggestion> onSuggestionSelected;
  final ValueChanged<String> onRecentSelected;
  final VoidCallback onSetPickupOnMap;
  final VoidCallback onSetDestinationOnMap;
  final VoidCallback onSavedPlacesTap;
  final VoidCallback onDifferentCityTap;
  final ValueChanged<int> onSelected;
  final VoidCallback onRequest;

  void _showFareBreakdown(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('How ambulance fares are calculated'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Estimated fare = base fare + (route distance × per-kilometer rate). '
                'The total is rounded to the nearest taka.',
              ),
              const SizedBox(height: 16),
              for (final tier in tiers) ...[
                Text(
                  tier.name,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 3),
                Text(
                  distanceKm > 0
                      ? '৳${tier.baseFare} base + ৳${tier.perKm}/km × '
                            '${distanceKm.toStringAsFixed(1)} km = '
                            '৳${(tier.baseFare + distanceKm * tier.perKm).round()}'
                      : '৳${tier.baseFare} base + ৳${tier.perKm}/km. '
                            'Set a route to calculate the distance fare.',
                ),
                const SizedBox(height: 12),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.white,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      elevation: 12,
      child: ListView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
        children: [
          Center(
            child: Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.cardBorder,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
          const SizedBox(height: 18),
          const Text(
            'Plan your trip',
            style: TextStyle(
              fontSize: 21,
              fontWeight: FontWeight.w700,
              color: AppColors.textDark,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Type a destination to see location suggestions instantly.',
            style: TextStyle(fontSize: 12, color: AppColors.textGrey),
          ),
          const SizedBox(height: 16),
          _AddressField(
            controller: pickupController,
            icon: Icons.my_location_rounded,
            color: AppColors.infoBlue,
            hint: 'Pickup location',
            onChanged: onPickupChanged,
            onSubmitted: onPickupSubmitted,
            onMapTap: onSetPickupOnMap,
          ),
          const SizedBox(height: 8),
          _AddressField(
            controller: destinationController,
            focusNode: destinationFocus,
            icon: Icons.location_on_rounded,
            color: AppColors.primary,
            hint: 'Where to?',
            onChanged: onDestinationChanged,
            onSubmitted: onDestinationSubmitted,
            onMapTap: onSetDestinationOnMap,
          ),
          if (destinationSuggestions.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 4),
              decoration: BoxDecoration(
                color: AppColors.white,
                border: Border.all(color: AppColors.cardBorder),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                children: destinationSuggestions
                    .map(
                      (suggestion) => ListTile(
                        dense: true,
                        leading: const Icon(
                          Icons.location_on_outlined,
                          color: AppColors.primary,
                        ),
                        title: Text(suggestion.description),
                        onTap: () => onSuggestionSelected(suggestion),
                      ),
                    )
                    .toList(),
              ),
            ),
          if (isSearching)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _QuickAction(
                  icon: Icons.push_pin_rounded,
                  label: 'Set on map',
                  onTap: onSetDestinationOnMap,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _QuickAction(
                  icon: Icons.star_rounded,
                  label: 'Saved places',
                  onTap: onSavedPlacesTap,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _QuickAction(
                  icon: Icons.public_rounded,
                  label: 'Different city',
                  onTap: onDifferentCityTap,
                ),
              ),
            ],
          ),
          if (recentSearches.isNotEmpty) ...[
            const SizedBox(height: 16),
            const Text(
              'Recent locations',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: AppColors.textDark,
              ),
            ),
            ...recentSearches.map(
              (search) => _RecentLocation(
                title: search.split(',').first.trim(),
                subtitle: search,
                onTap: () => onRecentSelected(search),
              ),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Choose ambulance type',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textDark,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Explain fare calculation',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                onPressed: () => _showFareBreakdown(context),
                icon: const Icon(
                  Icons.info_outline_rounded,
                  size: 19,
                  color: AppColors.primary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ...List.generate(
            tiers.length,
            (index) => Padding(
              padding: const EdgeInsets.only(bottom: 9),
              child: _TierCard(
                tier: tiers[index],
                selected: index == selectedIndex,
                durationMinutes: durationMinutes,
                onTap: () => onSelected(index),
              ),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                distanceKm > 0
                    ? '${distanceKm.toStringAsFixed(1)} km • $durationMinutes min'
                    : 'Distance after destination',
                style: const TextStyle(color: AppColors.textGrey),
              ),
              Text(
                '৳$estimatedFare estimated',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textDark,
                ),
              ),
            ],
          ),
          if (distanceKm > 0 && trafficLevel != TrafficLevel.unknown) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TrafficStatusBadge(
                trafficLevel: trafficLevel,
                delayMinutes: trafficDelayMinutes,
              ),
            ),
          ],
          const SizedBox(height: 14),
          SizedBox(
            height: 54,
            child: FilledButton.icon(
              onPressed: onRequest,
              icon: const Icon(Icons.emergency_rounded),
              label: const Text(
                'Book Ambulance',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.primary,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MapPinSheet extends StatelessWidget {
  const _MapPinSheet({
    required this.isPickup,
    required this.address,
    required this.onConfirm,
  });
  final bool isPickup;
  final String address;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Material(
        color: AppColors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        elevation: 12,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                isPickup ? 'Set your pickup' : 'Set your destination',
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textDark,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Drag the map to move the pin',
                style: TextStyle(color: AppColors.textGrey),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Icon(
                    Icons.location_on_rounded,
                    color: AppColors.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      address.isEmpty ? 'Pin location' : address,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        color: AppColors.textDark,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                height: 50,
                child: FilledButton(
                  onPressed: onConfirm,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.textDark,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(13),
                    ),
                  ),
                  child: Text(
                    isPickup ? 'Confirm pickup' : 'Confirm destination',
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CenterPin extends StatelessWidget {
  const _CenterPin();
  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Center(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 24),
        child: SvgPicture.asset('assets/map_pin.svg', width: 30, height: 38),
      ),
    ),
  );
}

class _AddressField extends StatelessWidget {
  const _AddressField({
    required this.controller,
    required this.icon,
    required this.color,
    required this.hint,
    required this.onSubmitted,
    required this.onMapTap,
    this.onChanged,
    this.focusNode,
  });
  final TextEditingController controller;
  final FocusNode? focusNode;
  final IconData icon;
  final Color color;
  final String hint;
  final ValueChanged<String> onSubmitted;
  final ValueChanged<String>? onChanged;
  final VoidCallback onMapTap;
  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    focusNode: focusNode,
    textInputAction: TextInputAction.search,
    onChanged: onChanged,
    onSubmitted: onSubmitted,
    decoration: InputDecoration(
      prefixIcon: Icon(icon, color: color, size: 20),
      suffixIcon: IconButton(
        onPressed: onMapTap,
        tooltip: 'Set on map',
        icon: const Icon(Icons.push_pin_outlined),
      ),
      hintText: hint,
      filled: true,
      fillColor: AppColors.background,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      contentPadding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
    ),
  );
}

class _QuickAction extends StatelessWidget {
  const _QuickAction({required this.icon, required this.label, this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(12),
    child: Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.cardBorder),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          Icon(icon, size: 19, color: AppColors.textDark),
          const SizedBox(height: 4),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 10, color: AppColors.textGrey),
          ),
        ],
      ),
    ),
  );
}

class _RecentLocation extends StatelessWidget {
  const _RecentLocation({
    required this.title,
    required this.subtitle,
    required this.onTap,
  });
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => ListTile(
    onTap: onTap,
    contentPadding: EdgeInsets.zero,
    dense: true,
    leading: const Icon(Icons.history_rounded, color: AppColors.textLight),
    title: Text(
      title,
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    ),
    subtitle: Text(
      subtitle,
      style: const TextStyle(fontSize: 11, color: AppColors.textGrey),
    ),
    trailing: const Icon(
      Icons.north_west_rounded,
      size: 17,
      color: AppColors.textLight,
    ),
  );
}

class _TierCard extends StatelessWidget {
  const _TierCard({
    required this.tier,
    required this.selected,
    required this.durationMinutes,
    required this.onTap,
  });
  final _AmbulanceTier tier;
  final bool selected;
  final int durationMinutes;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(14),
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: selected ? tier.color.withValues(alpha: .08) : AppColors.white,
        border: Border.all(
          color: selected ? tier.color : AppColors.cardBorder,
          width: selected ? 1.5 : 1,
        ),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          CircleAvatar(
            backgroundColor: tier.color.withValues(alpha: .12),
            foregroundColor: tier.color,
            child: Icon(tier.icon, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tier.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.textDark,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  tier.equipment,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textGrey,
                  ),
                ),
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                durationMinutes > 0 ? '$durationMinutes min' : 'Set route',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: tier.color,
                ),
              ),
              Text(
                tier.subtitle,
                style: const TextStyle(
                  fontSize: 10,
                  color: AppColors.textLight,
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

class _MapActionButton extends StatelessWidget {
  const _MapActionButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });
  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    child: FloatingActionButton(
      heroTag: label,
      mini: true,
      backgroundColor: AppColors.white,
      foregroundColor: AppColors.textDark,
      onPressed: onPressed,
      child: Icon(icon),
    ),
  );
}

class _AmbulanceTier {
  const _AmbulanceTier(
    this.name,
    this.subtitle,
    this.equipment,
    this.baseFare,
    this.perKm,
    this.icon,
    this.color,
  );
  final String name;
  final String subtitle;
  final String equipment;
  final int baseFare;
  final int perKm;
  final IconData icon;
  final Color color;
}

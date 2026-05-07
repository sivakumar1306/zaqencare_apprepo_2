import 'dart:async';
import 'dart:math';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geocoding/geocoding.dart';
import 'package:intl/intl.dart';
import '../main.dart';
import 'package:nurse_tracking_app/models/employee.dart';
import 'package:nurse_tracking_app/models/shift.dart';
import 'package:nurse_tracking_app/models/client.dart';
import 'package:nurse_tracking_app/models/task_model.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:nurse_tracking_app/services/session.dart';
import 'package:nurse_tracking_app/services/directions_service.dart';
import '../constants/tables.dart';
import 'package:timezone/timezone.dart' as tz;

class TimeTrackingPage extends StatefulWidget {
  final Employee employee;
  final String? scheduleId;

  const TimeTrackingPage({super.key, required this.employee, this.scheduleId});

  @override
  State<TimeTrackingPage> createState() => _TimeTrackingPageState();
}

class _TimeTrackingPageState extends State<TimeTrackingPage> {
  // Location and tracking state
  Position? _currentPosition;
  String? _currentAddress;
  Timer? _locationTimer;
  StreamSubscription<Position>? _positionSubscription;

  // New Multi-Shift state model
  Shift? _activeParentShift;
  Shift? _activeChildShift;
  Shift? _activeStandaloneShift;

  String? _parentLogId;
  String? _childLogId;
  String? _standaloneLogId;

  DateTime? _parentClockInUtc;
  DateTime? _childClockInUtc;
  DateTime? _standaloneClockInUtc;

  // Helper to determine if a shift is active based on authoritative server status
  bool _isShiftActuallyClockedIn(Shift? shift, String? logId) {
    if (shift == null) return false;
    final status = (shift.shiftStatus ?? '').toLowerCase().trim();
    // Authoritative Server Status (Prioritized)
    if (status == 'clocked in' || status == 'clocked_in' || status == 'active' || status == 'in_progress') return true;
    if (status == 'clocked out' || status == 'clocked_out' || status == 'completed' || status == 'scheduled') return false;
    // Supplemental: fallback to log existence
    return logId != null;
  }

  // Helper to identify "closed" shifts that should not be eligible for active selection or tracking
  bool _isShiftClosed(String? status) {
    if (status == null) return false;
    final s = status.toLowerCase().trim();
    return s == 'clocked out' ||
        s == 'clocked_out' ||
        s == 'completed' ||
        s == 'ended';
  }

  // Computed state
  bool get _isParentClockedIn =>
      _isShiftActuallyClockedIn(_activeParentShift, _parentLogId);

  bool get _isChildClockedIn =>
      _isShiftActuallyClockedIn(_activeChildShift, _childLogId);

  bool get _isStandaloneClockedIn =>
      _isShiftActuallyClockedIn(_activeStandaloneShift, _standaloneLogId);

  bool get _isClockedIn =>
      _isParentClockedIn || _isChildClockedIn || _isStandaloneClockedIn;

  // Map state
  GoogleMapController? _mapController;
  final Set<Marker> _markers = {};
  final Set<Circle> _circles = {};
  final Set<Polyline> _polylines = {};
  bool _hasCenteredOnUser = false;

  // Authoritative shift state for the UI components
  Shift? get _activeShift =>
      _activeChildShift ?? _activeStandaloneShift ?? _activeParentShift;
  Client? _activeClient;
  bool _loadingActiveShift = false;
  List<Shift> _todayShifts = []; // New list for today's shifts

  // Client coordinates are now directly in the Client model.
  // No longer using runtime geocoding.

  // Task state
  List<Task> _tasks = [];
  bool _loadingTasks = false;
  StreamSubscription? _tasksRealtimeSubscription;
  StreamSubscription?
      _shiftRealtimeSubscription; // Added to prevent memory leak

  // Manual clock in/out state
  bool _manualClockingIn = false;
  bool _manualClockingOut = false;

  // Route state
  String? _routeDistance;
  String? _routeDuration;
  int? _subscribedShiftId; // NEW: To prevent redundant streams loop
  final TextEditingController _progressNoteController = TextEditingController();
  bool _isSavingNote = false;
  DateTime? _lastManualClockInAt;
  int _outsideGeofenceCount = 0;

  // Assisted-Living locations with 50m geofence
  static const Map<String, LatLng> _locations = {
    'Willow Place': LatLng(43.538165, -80.311467),
    '85 Neeve': LatLng(43.536884, -80.307129),
    '87 Neeve': LatLng(43.536732, -80.307545),
  };

  static const double _geofenceRadius = 50.0; // meters

  @override
  void initState() {
    super.initState();
    _initializeApp();
  }

  Future<void> _initializeApp() async {
    // 1. Check for existing session and restore it (PRIORITY)
    await _checkActiveClockInStatus();

    // 2. If no active session restored, load the next schedule
    if (_activeShift == null) {
      await _loadActiveShift();
    }

    // 3. Request location permission (might show dialog)
    await _requestLocationPermission();

    // 4. Setup map based on whatever client we found
    _setupMapMarkersAndCircles();
  }

  Future<void> _checkActiveClockInStatus() async {
    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) return;

      // Fetch all open time logs for this employee
      final logsResponse = await supabase.from('time_logs').select('''
            *,
            shift:shift(*)
          ''').eq('emp_id', empId).filter('clock_out_time', 'is', null);

      if (logsResponse.isNotEmpty) {
        final List<Map<String, dynamic>> logs =
            List<Map<String, dynamic>>.from(logsResponse);

        for (final log in logs) {
          if (log['shift'] == null) continue;

          final shiftData = Map<String, dynamic>.from(log['shift']);

          // Fetch full client details for the shift if needed
          if (shiftData['client_id'] != null) {
            final clientResponse = await supabase.from('client_final').select('''
                  *,
                  care_plans!care_plans_client_id_fkey(
                    *,
                    care_plan_tasks!care_plan_tasks_care_plan_id_fkey(*)
                  )
                ''').eq('id', shiftData['client_id']).maybeSingle();
            if (clientResponse != null) {
              shiftData['client'] = clientResponse;
            }
          }

          final shift = Shift.fromJson(shiftData);
          final logId = log['id'].toString();
          final clockInUtc = DateTime.parse(log['clock_in_time']);

          setState(() {
            if (shift.isStandalone) {
              _activeStandaloneShift = shift;
              _standaloneLogId = logId;
              _standaloneClockInUtc = clockInUtc;
            } else if (shift.isBlockChild) {
              _activeChildShift = shift;
              _childLogId = logId;
              _childClockInUtc = clockInUtc;
            } else if (shift.isBlock) {
              _activeParentShift = shift;
              _parentLogId = logId;
              _parentClockInUtc = clockInUtc;
            }
          });
        }
      }
      
      // Fallback: If no open logs were found, check the shift table for authoritative statuses
      if (_activeParentShift == null &&
          _activeChildShift == null &&
          _activeStandaloneShift == null) {
        debugPrint(
            '🔍 No active logs found. Falling back to authoritative shift table check...');

        final fallbackResponse = await supabase
            .from('shift')
            .select('*, client:client_final!fk_shift_client(*)')
            .eq('emp_id', empId)
            .inFilter('shift_status',
                ['Clocked in', 'clocked_in', 'active', 'in_progress'])
            .order('shift_start_time', ascending: true);

        if (fallbackResponse.isNotEmpty) {
          final List<Map<String, dynamic>> fallbackShifts =
              List<Map<String, dynamic>>.from(fallbackResponse);

          for (final shiftData in fallbackShifts) {
            final shift = Shift.fromJson(shiftData);
            setState(() {
              if (shift.isStandalone) {
                _activeStandaloneShift = shift;
              } else if (shift.isBlockChild) {
                _activeChildShift = shift;
              } else if (shift.isBlock) {
                _activeParentShift = shift;
              }
            });
          }
        }
      }

      await _loadClientAndTasksForActiveShift();
      debugPrint(
          'Restored active sessions: Parent=${_activeParentShift?.shiftId}, Child=${_activeChildShift?.shiftId}, Standalone=${_activeStandaloneShift?.shiftId}');
    } catch (e) {
      debugPrint('Restore session error: $e');
    }
  }

  @override
  void dispose() {
    _locationTimer?.cancel();
    _positionSubscription?.cancel();
    _tasksRealtimeSubscription?.cancel();
    _shiftRealtimeSubscription?.cancel();
    _mapController?.dispose();
    _progressNoteController.dispose();
    super.dispose();
  }

  Future<List<Shift>> fetchTodayShifts(int empId) async {
    debugPrint('🚨 Fetching shifts for emp_id=$empId');
    try {
      final now = DateTime.now();
      final todayStr = now.toIso8601String().substring(0, 10);

      // Check if we have an active parent block (restored or currently selected)
      final activeParentId = _activeParentShift?.shiftId;
      var query = supabase.from('shift').select('*, client:client_final!fk_shift_client(*)');

      if (activeParentId != null) {
        // OVERNIGHT/ACTIVE SESSION MODE: Fetch by block relationship
        // This ensures visits are returned even if they belong to yesterday's date
        debugPrint('🌙 Active Parent Block found ($activeParentId). Fetching by relationship...');
        query = query.or('shift_id.eq.$activeParentId,parent_block_id.eq.$activeParentId');
      } else {
        // NORMAL MODE: Fetch by today's date
        query = query.eq('emp_id', empId).eq('date', todayStr);
      }

      final response = await query
          .filter('shift_status', 'in',
              '("Scheduled","Assigned","Accepted","Clocked in","Clocked out","active","in_progress","clocked_in","clocked_out")')
          .order('shift_start_time', ascending: true);

      debugPrint("========== RAW TODAY SHIFTS RESPONSE ==========");
      debugPrint(jsonEncode(response));

      print('Today Shifts Response: ${jsonEncode(response)}');

      debugPrint(
          '📅 Found ${response.length} shift(s) for emp $empId today ($todayStr)');

      if (response.isEmpty) {
        return [];
      }

      final todayShifts =
          (response as List).map((s) => Shift.fromJson(s)).toList();

      debugPrint('🚨 --- RUNTIME DIAGNOSTICS: _todayShifts ---');
      for (final s in todayShifts) {
        debugPrint('id=${s.shiftId} parent=${s.parentBlockId} client=${s.clientId} mode=${s.shiftMode} '
            'parent?=${s.isBlock} child?=${s.isBlockChild} standalone?=${s.isStandalone} status=${s.shiftStatus}');
      }
      debugPrint('🚨 ---------------------------------------');

      debugPrint(
          '✅ Loaded ${todayShifts.length} shift(s) for TODAY (emp $empId, date $todayStr)');
      return todayShifts;
    } catch (e) {
      debugPrint('❌ Error fetching shifts in TimeTrackingPage: $e');
      return [];
    }
  }

  Future<void> _loadActiveShift() async {
    if (_loadingActiveShift) return;

    // Ensure our multi-shift state is up-to-date with reality first
    await _checkActiveClockInStatus();

    setState(() {
      _loadingActiveShift = true;
    });

    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) {
        setState(() {
          _loadingActiveShift = false;
        });
        return;
      }

      // 1. Fetch active shift via RPC first (in case clocked in to an older shift).
      Shift? activeRpcShift;
      try {
        final rpcResponse =
            await supabase.rpc('get_active_shift', params: {'p_emp_id': empId});
        if (rpcResponse != null &&
            rpcResponse is List &&
            rpcResponse.isNotEmpty) {
          activeRpcShift = Shift.fromJson(rpcResponse.first);
        } else if (rpcResponse is Map) {
          activeRpcShift = Shift.fromJson(rpcResponse as Map<String, dynamic>);
        }
        
        if (activeRpcShift != null) {
          debugPrint('🔥 RESTORING STATE FROM RPC: shift_id=${activeRpcShift.shiftId}');
          if (!mounted) return;
          setState(() {
            if (activeRpcShift!.isStandalone) {
              _activeStandaloneShift = activeRpcShift;
            } else if (activeRpcShift!.isBlockChild) {
              _activeChildShift = activeRpcShift;
              // Also find/set parent for context if possible
            } else if (activeRpcShift!.isBlock) {
              _activeParentShift = activeRpcShift;
            }
          });
        }
      } catch (rpcErr) {
        debugPrint('⚠️ get_active_shift RPC failed (non-fatal): $rpcErr');
      }

      // 2. Load all shifts for today (always)
      _todayShifts = await fetchTodayShifts(empId);

      // Cleanup: Clear any stale active state if the shift is now closed
      if (_activeChildShift != null &&
          _isShiftClosed(_activeChildShift?.shiftStatus)) {
        debugPrint(
            '🧹 Clearing stale closed child shift: ${_activeChildShift?.shiftId}');
        _activeChildShift = null;
        _childLogId = null;
        _childClockInUtc = null;
      }
      if (_activeParentShift != null &&
          _isShiftClosed(_activeParentShift?.shiftStatus)) {
        debugPrint(
            '🧹 Clearing stale closed parent shift: ${_activeParentShift?.shiftId}');
        _activeParentShift = null;
        _parentLogId = null;
        _parentClockInUtc = null;
      }
      if (_activeStandaloneShift != null &&
          _isShiftClosed(_activeStandaloneShift?.shiftStatus)) {
        debugPrint(
            '🧹 Clearing stale closed standalone shift: ${_activeStandaloneShift?.shiftId}');
        _activeStandaloneShift = null;
        _standaloneLogId = null;
        _standaloneClockInUtc = null;
      }

      // 3. Handle specific schedule selection if passed
      if (widget.scheduleId != null && _activeShift == null) {
        final targetId = int.tryParse(widget.scheduleId!);
        if (targetId != null) {
          Shift? selected;
          for (final s in _todayShifts) {
            if (s.shiftId == targetId) {
              selected = s;
              break;
            }
          }

          if (selected != null && !_isShiftClosed(selected.shiftStatus)) {
            if (selected.isStandalone) {
              _activeStandaloneShift = selected;
            } else if (selected.isBlock && !selected.isBlockChild) {
              _activeParentShift = selected;
            } else if (selected.isBlockChild) {
              _activeChildShift =
                  null; // Do NOT pre-select child; must clock into parent first
              // Also find its parent in the full list
              for (final s in _todayShifts) {
                if (s.shiftId == selected.parentBlockId) {
                  _activeParentShift = s;
                  break;
                }
              }
            }
          }
        }
      }

      debugPrint("🚨 --- RUNTIME DIAGNOSTICS: _todayShifts ---");
      for (final s in _todayShifts) {
        debugPrint("id=${s.shiftId} "
            "parent=${s.parentBlockId} "
            "client=${s.clientId} "
            "mode=${s.shiftMode} "
            "parent?=${s.isBlock} "
            "child?=${s.isBlockChild} "
            "standalone?=${s.isStandalone} "
            "status=${s.shiftStatus}");
      }
      debugPrint("🚨 ---------------------------------------");

      debugPrint("🚨 --- RUNTIME DIAGNOSTICS: ACTIVE STATE ---");
      debugPrint("_activeParentShift?.shiftId: ${_activeParentShift?.shiftId}");
      debugPrint("_activeShift?.shiftId: ${_activeShift?.shiftId}");
      debugPrint("_childLogId: $_childLogId");
      debugPrint("_parentLogId: $_parentLogId");
      debugPrint("🚨 ---------------------------------------");

      // 4. Default top-level selection if none active
      if (_activeShift == null && _todayShifts.isNotEmpty) {
        final topLevelShifts = _todayShifts
            .where((s) => (s.isBlock && !s.isBlockChild) && !_isShiftClosed(s.shiftStatus))
            .toList();

        if (topLevelShifts.isNotEmpty) {
          _activeParentShift = topLevelShifts.first;
        }
      }

      // Update UI immediately while secondary data (clients/tasks) loads
      if (mounted) {
        setState(() {});
      }

      await _loadClientAndTasksForActiveShift();
    } catch (e) {
      debugPrint('❌ Error loading shifts: $e');
      if (mounted) {
        setState(() {
          _loadingActiveShift = false;
        });
      }
    }
  }

  Future<void> _loadClientAndTasksForActiveShift() async {
    final shift = _activeShift;
    if (shift == null) {
      setState(() {
        _activeClient = null;
        _loadingActiveShift = false;
      });
      return;
    }

    try {
      Client? client = shift.client;
      if (client == null && shift.clientId != null) {
        final clientResponse = await supabase
            .from(Tables.client)
            .select('''
*,
care_plans!care_plans_client_id_fkey(
  *,
  care_plan_tasks!care_plan_tasks_care_plan_id_fkey(*)
)
''')
            .eq('id', shift.clientId!) // Match client_final.id
            .maybeSingle();
        if (clientResponse != null) {
          client = Client.fromJson(clientResponse);
        }
      }

      if (client != null &&
          client.latitude != null &&
          client.longitude != null) {
        _setupMapMarkersAndCircles();
      }

      setState(() {
        _activeClient = client;
        _loadingActiveShift = false;

        // Verification Prints
        final List<CarePlan>? plans = _activeClient?.carePlans;
        print("CarePlans: ${plans?.length ?? 0}");
        if (plans != null && plans.isNotEmpty) {
          print("Tasks: ${plans[0].tasks.length}");
        } else {
          print("Tasks: 0");
        }

        // Status is handled by _checkActiveClockInStatus() which is called on refresh/restore
      });
      _setupMapMarkersAndCircles();

      if (_currentPosition != null && client != null) {
        _updateRouteToClient();
        // Handle race condition: check geofence now that client coordinates are available
        _checkGeofenceEntry(_currentPosition!);
      }

      // Initial task load
      _loadTasks();

      // OPTIMIZATION: Only (re)subscribe if the shift has actually changed
      if (_subscribedShiftId != shift.shiftId) {
        debugPrint(
            '🔗 Initializing Realtime Subscriptions for shift ${shift.shiftId}');

        // Listen for task changes in real-time (Dynamic Task Updates)
        _tasksRealtimeSubscription?.cancel();
        _tasksRealtimeSubscription = supabase
            .from('shift_task_log')
            .stream(primaryKey: ['shift_id', 'order_index'])
            .eq('shift_id', shift.shiftId)
            .listen((_) => _loadTasks());

        // REALTIME SHIFT UPDATES
        _shiftRealtimeSubscription?.cancel();
        _shiftRealtimeSubscription = supabase
            .from('shift')
            .stream(primaryKey: ['shift_id'])
            .eq('shift_id', shift.shiftId)
            .listen((data) {
              // If we are already loading, ignore stream updates to prevent recursive loops
              if (_loadingActiveShift) return;

              debugPrint(
                  '🔄 Shift update received from Realtime Stream for ${shift.shiftId}');
              _loadActiveShift();
            });

        _subscribedShiftId = shift.shiftId;
      }
    } catch (e) {
      debugPrint('❌ Error loading active shift specifics: $e');
      setState(() {
        _loadingActiveShift = false;
      });
    }
  }

  Future<void> _requestLocationPermission() async {
    LocationPermission permission = await Geolocator.checkPermission();
    debugPrint('🔐 Current location permission: $permission');

    // If permission is denied, request it
    if (permission == LocationPermission.denied) {
      // Show custom disclosure BEFORE system popup
      final userAcceptedDisclosure = await _showLocationDisclosureDialog();
      if (!userAcceptedDisclosure) {
        debugPrint('❌ User rejected location disclosure');
        _showSnackBar('Location access is required to use this feature.',
            isError: true);
        return;
      }

      permission = await Geolocator.requestPermission();
      debugPrint('🔐 Requested permission result: $permission');
    }

    // Check if still denied or denied forever
    if (permission == LocationPermission.denied) {
      debugPrint('❌ Location permission denied');
      _showSnackBar('Location permission denied', isError: true);
      return;
    }

    if (permission == LocationPermission.deniedForever) {
      debugPrint('❌ Location permission denied forever');
      _showSnackBar(
          'Location permission denied forever. Please enable in settings.',
          isError: true);
      return;
    }

    // Permission is granted (whileInUse or always)
    debugPrint('✅ Location permission granted: $permission');
    _startLocationPolling();
  }

  Future<bool> _showLocationDisclosureDialog() async {
    return await showDialog<bool>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: const Text('Location Access Required'),
            content: const Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'ZaqenCare uses your location while you use the app to:',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 12),
                Text('• verify clock-in / clock-out location'),
                Text('• calculate travel logs between shifts'),
                Text('• ensure shift compliance and geofence validation'),
                SizedBox(height: 16),
                Text(
                  'Your location is collected only while using the app and is not shared with third parties.',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(context, true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Color(0xFF1A73E8),
                  foregroundColor: Colors.white,
                ),
                child: const Text('Continue'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _startLocationPolling() async {
    // 1. Immediate Responsiveness: Try to get last known position first
    try {
      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null && mounted && _currentPosition == null) {
        debugPrint('📍 GPS: Using last known position');
        setState(() {
          _currentPosition = lastKnown;
          _updateMapMarkers(lastKnown);
        });
      }
    } catch (e) {
      debugPrint('❌ Error fetching last known location: $e');
    }

    // 2. Start Live High-Accuracy Stream
    _initLocationStream(LocationAccuracy.high);

    // 3. Fallback: Downgrade to Medium accuracy if no fix arrives within 8s
    Future.delayed(const Duration(seconds: 8), () {
      if (mounted && _currentPosition == null) {
        debugPrint(
            '⏳ GPS: No high-accuracy fix after 8s. Falling back to medium.');
        _initLocationStream(LocationAccuracy.medium);
      }
    });
  }

  void _initLocationStream(LocationAccuracy accuracy) {
    // Cancel existing subscription if we are switching accuracy/restarting
    _positionSubscription?.cancel();

    final locationSettings = AndroidSettings(
      accuracy: accuracy,
      distanceFilter: 5,
      intervalDuration: const Duration(seconds: 5),
    );

    _positionSubscription = Geolocator.getPositionStream(
      locationSettings: locationSettings,
    ).listen(
      (Position position) async {
        if (!mounted) return;

        debugPrint(
            '📍 GPS Update (${accuracy.name}): ${position.latitude}, ${position.longitude}');

        double distanceMoved = 0.0;
        if (_currentPosition != null) {
          distanceMoved = Geolocator.distanceBetween(
            _currentPosition!.latitude,
            _currentPosition!.longitude,
            position.latitude,
            position.longitude,
          );
        }

        // 1. ALWAYS update current position state for business logic
        _currentPosition = position;

        // 2. ONLY throttle UI/Map heavy operations
        bool skipUIUpdate = distanceMoved < 2.0 && _hasCenteredOnUser;
        if (!skipUIUpdate) {
          setState(() {
            _updateMapMarkers(position);
            // Center camera on user location first time
            if (!_hasCenteredOnUser && _mapController != null) {
              _mapController!.animateCamera(
                CameraUpdate.newLatLngZoom(
                  LatLng(position.latitude, position.longitude),
                  16,
                ),
              );
              _hasCenteredOnUser = true;
              debugPrint('🎯 Centered map on user location');
            }
          });
        }

        // 3. ALWAYS execute geofence logic regardless of movement throttle
        await _checkGeofenceEntry(position);

        // Update address in background if not already set — never block the stream
        if (_currentAddress == null) {
          _reverseGeocode(position.latitude, position.longitude)
              .then((addr) => _currentAddress ??= addr);
        }
      },
      onError: (error) {
        debugPrint('❌ Location stream error: $error');
      },
    );
  }

  Future<void> _checkGeofenceEntry(Position position) async {
    debugPrint('🎯 Geofence Check Triggered...');

    // 0) Grace Period Check
    final inGracePeriod = _lastManualClockInAt != null &&
        DateTime.now().difference(_lastManualClockInAt!).inSeconds < 120;

    // 1) Determine the shift we are ACTUALLY clocked into (Priority: Child > Standalone > Parent)
    Shift? clockedInShift;
    if (_isChildClockedIn) {
      clockedInShift = _activeChildShift;
    } else if (_isStandaloneClockedIn) {
      clockedInShift = _activeStandaloneShift;
    } else if (_isParentClockedIn) {
      clockedInShift = _activeParentShift;
    }

    // 2) Use the selected active client for entry detection.
    // If not clocked in, or if clocked into a parent but entering a child, _activeClient is our target.
    final geofenceClient = _activeClient;

    String? detectedPlace;
    double? distToPlace;

    // A. Check Geofence of the determined target shift's client
    if (geofenceClient != null) {
      final clientLat = geofenceClient.latitude;
      final clientLng = geofenceClient.longitude;

      if (clientLat != null && clientLng != null) {
        final dist = _calculateDistance(
            position.latitude, position.longitude, clientLat, clientLng);

        debugPrint(
            '📏 Distance to ${geofenceClient.fullName}: ${dist.toStringAsFixed(1)}m');
        if (dist <= _geofenceRadius) {
          detectedPlace = geofenceClient.fullName;
          distToPlace = dist;
          debugPrint(
              '🎯 Match found: ${geofenceClient.fullName} (Target Client)');
        }
      }
    }

    // B. SECONDARY: Check static assisted living locations (ONLY if not already matched)
    if (detectedPlace == null) {
      for (final entry in _locations.entries) {
        final placeName = entry.key;
        final location = entry.value;

        final distance = _calculateDistance(
          position.latitude,
          position.longitude,
          location.latitude,
          location.longitude,
        );

        if (distance <= _geofenceRadius) {
          detectedPlace = placeName;
          distToPlace = distance;
          debugPrint('🎯 Match found: $placeName (Static Location)');
          break;
        }
      }
    }

    // 3. Logic Control
    if (detectedPlace != null) {
      // ✅ INSIDE A GEOFENCE
      if (!_isClockedIn) {
        // CASE 1: Not clocked in? -> Auto Clock IN (Payroll or Standalone)
        if (inGracePeriod) {
          debugPrint('⏳ Grace period active. Skipping auto clock-in only.');
        } else {
          debugPrint(
              '📍 Entered $detectedPlace ($distToPlace m). Auto Clocking In...');
          await _autoClockIn(detectedPlace, position);
        }
      } else if (_isParentClockedIn &&
          !_isChildClockedIn &&
          _activeChildShift != null) {
        // CASE 2: Payroll active, entering selected child visit geofence -> Auto Clock IN to Child
        if (inGracePeriod) {
          debugPrint(
              '⏳ Grace period active. Skipping child auto clock-in only.');
        } else {
          debugPrint(
              '📍 Entered child visit $detectedPlace. Auto Clocking In...');
          await _autoClockIn(detectedPlace, position);
        }
      } else {
        // Already clocked in.
        _outsideGeofenceCount = 0; // Reset counter when verified inside
        debugPrint('📍 Verified location: $detectedPlace. Reset exit counter.');
      }
    } else {
      // ❌ OUTSIDE ALL GEOFENCES
      if (_isClockedIn) {
        // We are clocked in, but now outside.
        // Apply a small "exit buffer" to prevent jitter (e.g. GPS drift at the edge)
        bool confirmedOutside = true;

        // Use the client of the shift we are ACTUALLY clocked into
        final targetLat = clockedInShift?.client?.latitude;
        final targetLng = clockedInShift?.client?.longitude;

        if (targetLat != null && targetLng != null) {
          final dist = _calculateDistance(
              position.latitude, position.longitude, targetLat, targetLng);

          // Buffer: Geofence Radius + 5 meters.
          if (dist <= _geofenceRadius + 5) {
            confirmedOutside = false;
          }
        }

        if (confirmedOutside && targetLat != null) {
          _outsideGeofenceCount++;
          debugPrint('📍 Outside geofence count: $_outsideGeofenceCount/2');

          if (_outsideGeofenceCount >= 2) {
            debugPrint('📍 Exit confirmed. Auto Clocking Out...');
            _showSnackBar('📍 Exited geofence. Auto Clocking Out...');
            await _autoClockOut(position);
          }
        } else {
          _outsideGeofenceCount = 0;
        }
      }
    }
  }

  Future<void> _updateRouteToClient() async {
    final destinationLat = _activeClient?.latitude;
    final destinationLng = _activeClient?.longitude;

    if (destinationLat == null || destinationLng == null) return;

    try {
      final directionsService = DirectionsService();
      final result = await directionsService.getDirections(
        origin: LatLng(_currentPosition!.latitude, _currentPosition!.longitude),
        destination: LatLng(destinationLat, destinationLng),
      );

      if (result != null) {
        // Decode polyline points
        final points = _decodePolyline(result.polylineEncoded);

        setState(() {
          _routeDistance = result.distance;
          _routeDuration = result.duration;

          _polylines.clear();
          _polylines.add(
            Polyline(
              polylineId: const PolylineId('route_to_client'),
              points: points,
              color: Colors.blue,
              width: 5,
              geodesic: true,
            ),
          );
        });

        // Update camera to show both locations if we have a valid route
        if (_mapController != null && points.isNotEmpty) {
          // Optional: Only move camera if user explicitly requested route or on first load
          // For now, we update the bounds to make sure the route is visible
          await _mapController!.animateCamera(
            CameraUpdate.newLatLngBounds(
              _boundsFromLatLngList([
                LatLng(_currentPosition!.latitude, _currentPosition!.longitude),
                LatLng(destinationLat, destinationLng),
              ]),
              100.0,
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('Error updating route: $e');
    }
  }

  Future<void> _launchExternalMaps() async {
    if (_activeClient == null) return;

    final clientLat = _activeClient?.latitude;
    final clientLng = _activeClient?.longitude;
    String url;

    if (clientLat != null && clientLng != null) {
      // Use coordinates from client
      url =
          'https://www.google.com/maps/dir/?api=1&destination=$clientLat,$clientLng';
    } else if (_activeClient!.fullAddress.isNotEmpty) {
      // Use address
      final encodedAddress = Uri.encodeComponent(_activeClient!.fullAddress);
      url =
          'https://www.google.com/maps/dir/?api=1&destination=$encodedAddress';
    } else {
      _showSnackBar('No location data available for directions.',
          isError: true);
      return;
    }

    if (await canLaunchUrl(Uri.parse(url))) {
      await launchUrl(Uri.parse(url));
    } else {
      _showSnackBar('Could not launch maps.', isError: true);
    }
  }

  List<LatLng> _decodePolyline(String encoded) {
    final List<LatLng> poly = [];
    int index = 0;
    final int len = encoded.length;
    int lat = 0;
    int lng = 0;

    while (index < len) {
      int b, shift = 0, result = 0;
      do {
        b = encoded.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      final dlat = ((result & 1) != 0) ? ~(result >> 1) : (result >> 1);
      lat += dlat;

      shift = 0;
      result = 0;
      do {
        b = encoded.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      final dlng = ((result & 1) != 0) ? ~(result >> 1) : (result >> 1);
      lng += dlng;

      poly.add(LatLng(lat / 1e5, lng / 1e5));
    }

    return poly;
  }

  LatLngBounds _boundsFromLatLngList(List<LatLng> list) {
    double? x0, x1, y0, y1;
    for (final LatLng latLng in list) {
      if (x0 == null) {
        x0 = x1 = latLng.latitude;
        y0 = y1 = latLng.longitude;
      } else {
        if (latLng.latitude > x1!) x1 = latLng.latitude;
        if (latLng.latitude < x0) x0 = latLng.latitude;
        if (latLng.longitude > y1!) y1 = latLng.longitude;
        if (latLng.longitude < y0!) y0 = latLng.longitude;
      }
    }
    return LatLngBounds(
      southwest: LatLng(x0 ?? 0, y0 ?? 0),
      northeast: LatLng(x1 ?? 0, y1 ?? 0),
    );
  }

  final bool _permissionDenied = false;

  Future<void> _autoClockIn(String placeName, Position position) async {
    _outsideGeofenceCount = 0;
    if (_permissionDenied) return;

    if (_activeShift == null || _isShiftClosed(_activeShift?.shiftStatus)) {
      debugPrint('❌ Cannot auto clock-in: active shift is NULL or CLOSED');
      return;
    }

    // Guard: Prevent redundant clock-ins if the target shift is already active
    bool alreadyClockedIn = false;
    if (_activeShift!.isStandalone) {
      alreadyClockedIn = _isStandaloneClockedIn;
    } else if (_activeShift!.isBlockChild) {
      alreadyClockedIn = _isChildClockedIn;
    } else if (_activeShift!.isBlock) {
      alreadyClockedIn = _isParentClockedIn;
    }

    if (alreadyClockedIn) {
      debugPrint('ℹ️ Auto-clock-in ignored: Shift is already active.');
      return;
    }

    // Auto clock-in logic should prioritize standalone or child shifts
    if (_activeShift!.isBlock && !_activeShift!.isBlockChild) {
      // Parent blocks usually require manual start, but if geofenced, they could auto-start.
      // However, if we follow the priority: Child > Parent.
    }

    if (!await SessionManager.isLoggedIn()) return;

    await _manualClockIn();
  }

  void _showPermissionErrorDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('⚠️ Permission Denied'),
        content: const Text(
            'The Supabase Database blocked this request (RLS Policy).\n\n'
            'FASTEST FIX:\n'
            '1. Go to Supabase Dashboard > Table Editor > "time_logs"\n'
            '2. Click "RLS" or "Active" in the toolbar\n'
            '3. Click "Disable RLS"\n\n'
            'Then restart the app.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  /// Persists all current tasks into the `shift_tasks` table on clock-out.
  /// Uses upsert with conflict on (shift_id, task_id) for real tasks,
  /// and insert for temporary/local tasks (which have no task_id FK).
  Future<void> _finalizeShiftTasks(int shiftId, int empId) async {
    if (_tasks.isEmpty) return;

    try {
      final nowUtc = DateTime.now().toUtc().toIso8601String();

      for (final task in _tasks) {
        final finalStatus =
            task.shiftTaskLogStatus ?? (task.status ? 'done' : 'pending');
        final isCompleted = finalStatus == 'done';
        final isTemporary = task.isLocal;
        final taskName = task.details ?? 'Task';

        final row = <String, dynamic>{
          'shift_id': shiftId,
          'task_name': taskName,
          'is_temporary': isTemporary,
          'status': finalStatus,
          'skip_reason': task.skipReason,
          'completed_at': isCompleted ? nowUtc : null,
          'completed_by': isCompleted ? empId : null,
        };

        if (!isTemporary && !task.isFromClient && task.taskId > 0) {
          row['task_id'] = task.taskId;
        }

        try {
          if (row.containsKey('task_id')) {
            await supabase
                .from('shift_tasks')
                .upsert(row, onConflict: 'shift_id, task_id');
          } else {
            // Look for existing by name to prevent duplicates if task_id isn't provided
            final existing = await supabase
                .from('shift_tasks')
                .select('shift_task_id')
                .eq('shift_id', shiftId)
                .eq('task_name', taskName)
                .maybeSingle();
            if (existing != null) {
              await supabase
                  .from('shift_tasks')
                  .update(row)
                  .eq('shift_task_id', existing['shift_task_id']);
            } else {
              await supabase.from('shift_tasks').insert(row);
            }
          }
        } catch (dbErr) {
          // If upsert fails because of care_plan_tasks foreign key violation or other constraint
          row.remove('task_id');
          final existing = await supabase
              .from('shift_tasks')
              .select('shift_task_id')
              .eq('shift_id', shiftId)
              .eq('task_name', taskName)
              .maybeSingle();
          if (existing != null) {
            await supabase
                .from('shift_tasks')
                .update(row)
                .eq('shift_task_id', existing['shift_task_id']);
          } else {
            await supabase.from('shift_tasks').insert(row);
          }
        }
      }

      debugPrint(
          '✅ _finalizeShiftTasks: wrote ${_tasks.length} task(s) to shift_tasks for shift $shiftId');
    } catch (e) {
      // Non-fatal — log and continue so clock-out itself is never blocked
      debugPrint('⚠️ _finalizeShiftTasks error (non-fatal): $e');
    }
  }

  Future<void> _autoClockOut(Position position) async {
    _outsideGeofenceCount = 0;
    if (!_isClockedIn || _permissionDenied) return;

    // Priority for auto-clock-out: Child -> Standalone -> Parent
    if (_isChildClockedIn) {
      if (!_allTasksCompleted) return;
      await _manualClockOut();
      return;
    }

    if (_isStandaloneClockedIn) {
      if (!_allTasksCompleted) return;
      await _manualClockOut();
      return;
    }

    if (_isParentClockedIn) {
      // Auto close parent ONLY if no child is active
      if (_isChildClockedIn) return;
      await _manualClockOut();
    }
  }

  void _setupMapMarkersAndCircles() {
    _markers.clear();
    _circles.clear();

    // Add markers and circles for assisted living locations
    for (final entry in _locations.entries) {
      final placeName = entry.key;
      final location = entry.value;

      // Check if this location matches the client's service type
      // Using loose comparison (ignoring case/trim)
      final clientServiceType = _activeClient?.serviceType?.trim() ?? '';
      final isTargetLocation =
          clientServiceType.toLowerCase() == placeName.toLowerCase();

      // Add marker
      _markers.add(
        Marker(
          markerId: MarkerId(placeName),
          position: location,
          infoWindow: InfoWindow(
              title: placeName,
              snippet: isTargetLocation ? 'Shift Location' : null),
          // Green if it's the target, Red otherwise
          icon: BitmapDescriptor.defaultMarkerWithHue(isTargetLocation
              ? BitmapDescriptor.hueGreen
              : BitmapDescriptor.hueRed),
        ),
      );

      // Add 50m geofence circle
      _circles.add(
        Circle(
          circleId: CircleId(placeName),
          center: location,
          radius: _geofenceRadius,
          strokeWidth: isTargetLocation ? 3 : 2,
          strokeColor: isTargetLocation ? Colors.green : Colors.blue,
          fillColor: isTargetLocation
              ? Colors.green.withValues(alpha: 0.15)
              : Colors.blue.withValues(alpha: 0.1),
        ),
      );
    }

    // Add patient destination marker if we have next client AND it's not already covered by known locations
    if (_activeClient != null) {
      final clientServiceType = _activeClient!.serviceType?.trim() ?? '';
      // Check if service type is one of our known keys (case-insensitive)
      final isKnownLocation = _locations.keys
          .any((k) => k.toLowerCase() == clientServiceType.toLowerCase());

      if (!isKnownLocation) {
        final clientLat = _activeClient?.latitude;
        final clientLng = _activeClient?.longitude;
        if (clientLat != null && clientLng != null) {
          _markers.add(
            Marker(
              markerId: const MarkerId('patient_destination'),
              position: LatLng(clientLat, clientLng),
              infoWindow: InfoWindow(
                title: _activeClient!.fullName,
                snippet: _activeClient!.fullAddress,
              ),
              icon: BitmapDescriptor.defaultMarkerWithHue(
                  BitmapDescriptor.hueGreen),
            ),
          );

          // Add visual Geofence Circle for dynamic client location
          _circles.add(
            Circle(
              circleId: const CircleId('patient_geofence'),
              center: LatLng(clientLat, clientLng),
              radius: _geofenceRadius,
              strokeWidth: 2,
              strokeColor: Colors.green,
              fillColor: Colors.green.withValues(alpha: 0.1),
            ),
          );
        }
      }
    }
  }

  void _updateMapMarkers(Position position) {
    // Optimization: Avoid full set recreation, update only the user marker
    final userMarker = Marker(
      markerId: const MarkerId('user_location'),
      position: LatLng(position.latitude, position.longitude),
      infoWindow: const InfoWindow(title: 'Your Location'),
      icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
    );

    _markers.removeWhere((marker) => marker.markerId.value == 'user_location');
    _markers.add(userMarker);
  }

  Future<void> _moveCameraToUser() async {
    if (_currentPosition != null && _mapController != null) {
      await _mapController!.animateCamera(
        CameraUpdate.newLatLngZoom(
          LatLng(_currentPosition!.latitude, _currentPosition!.longitude),
          16,
        ),
      );
    }
  }

  Future<void> _loadTasks() async {
    if (_activeShift == null || _loadingTasks) {
      if (_activeShift == null) {
        debugPrint('❌ _loadTasks: _activeShift is null');
      }
      return;
    }

    // Parent blocks don't have tasks
    if (_activeShift!.isBlock && !_activeShift!.isBlockChild) {
      setState(() => _tasks = []);
      return;
    }

    debugPrint(
        '🔍 _loadTasks: Fetching tasks for shift_id: ${_activeShift!.shiftId}');

    setState(() {
      _loadingTasks = true;
    });

    try {
      List<Task> initialTasks = [];

      // 1. Fetch expected templated local tasks
      if (_activeShift!.taskId != null && _activeShift!.taskId!.contains(',')) {
        initialTasks = Task.fromCommaSeparated(_activeShift!.taskId,
            shiftId: _activeShift!.shiftId);
      } else if (_activeClient?.carePlans != null &&
          _activeClient!.carePlans!.isNotEmpty) {
        // NEW: Load from care plans
        for (var plan in _activeClient!.carePlans!) {
          for (var t in plan.tasks) {
            initialTasks.add(Task(
              taskId: t.taskId,
              shiftId: _activeShift!.shiftId,
              details: t.taskName,
              status: false,
              isFromClient: true,
            ));
          }
        }
      } else if (_activeClient?.tasks != null) {
        initialTasks = Task.fromClientTasksJson(
          _activeClient!.tasks,
          shiftId: _activeShift!.shiftId,
        );
      } else if (_activeShift!.clientId != null) {
        try {
          final clientResponse = await supabase.from(Tables.client).select('''
*,
care_plans!care_plans_client_id_fkey(
  *,
  care_plan_tasks!care_plan_tasks_care_plan_id_fkey(*)
)
''').eq('id', _activeShift!.clientId!).maybeSingle();

          if (clientResponse != null) {
            final tempClient = Client.fromJson(clientResponse);
            if (tempClient.carePlans != null &&
                tempClient.carePlans!.isNotEmpty) {
              for (var plan in tempClient.carePlans!) {
                for (var t in plan.tasks) {
                  initialTasks.add(Task(
                    taskId: t.taskId,
                    shiftId: _activeShift!.shiftId,
                    details: t.taskName,
                    status: false,
                    isFromClient: true,
                  ));
                }
              }
            } else if (clientResponse['tasks'] != null) {
              initialTasks = Task.fromClientTasksJson(clientResponse['tasks'],
                  shiftId: _activeShift!.shiftId);
            }
          }
        } catch (_) {}
      }

      print("CarePlans: ${_activeClient?.carePlans?.length}");
      print("Tasks loaded: ${initialTasks.length}");

      // 2. Fetch fully committed tasks live from the database
      final liveTasksResponse = await supabase
          .from('tasks')
          .select('*')
          .eq('shift_id', _activeShift!.shiftId);

      final liveTasks =
          liveTasksResponse.map<Task>((e) => Task.fromJson(e)).toList();

      List<Task> finalTasks = [];

      // 3. Merge templates sequentially against database reality
      if (initialTasks.isNotEmpty) {
        for (int i = 0; i < initialTasks.length; i++) {
          final template = initialTasks[i];
          try {
            final match =
                liveTasks.firstWhere((lt) => lt.details == template.details);
            finalTasks.add(match);
          } catch (_) {
            finalTasks.add(template);
          }
        }
      } else if (liveTasks.isNotEmpty) {
        finalTasks = liveTasks;
      } else if (liveTasks.isEmpty && _activeShift!.taskId != null) {
        // Deep Fallback: try shift.task_id as a single standalone task_code from DB
        final fallbackResponse = await supabase
            .from('tasks')
            .select('*')
            .eq('task_code', _activeShift!.taskId!);
        if (fallbackResponse.isNotEmpty) {
          finalTasks =
              fallbackResponse.map<Task>((e) => Task.fromJson(e)).toList();
        }
      }

      // 4. Fetch shift_task_log to integrate 'skipped', 'completed', or 'pending' statuses
      final logsResponse = await supabase
          .from('shift_task_log')
          .select('*')
          .eq('shift_id', _activeShift!.shiftId);
      final logs = logsResponse as List;

      for (int i = 0; i < finalTasks.length; i++) {
        final task = finalTasks[i];
        // Match by task_id if it's already in DB, or by order_index if it's local
        final match = logs
            .where((l) =>
                (l['task_id'] == task.taskId && !task.isLocal) ||
                l['order_index'] == i)
            .firstOrNull;

        if (match != null) {
          finalTasks[i] = task.copyWith(
            shiftTaskLogStatus: match['status'],
            skipReason: match['skip_reason'],
          );
        }
      }

      if (mounted) {
        setState(() {
          _tasks = finalTasks;
          _loadingTasks = false;
        });
      }
    } catch (e) {
      debugPrint('❌ Error loading tasks: $e');
      if (mounted) {
        setState(() {
          _loadingTasks = false;
        });
        if (e.toString().contains('42501') || e.toString().contains('policy')) {
          _showSnackBar('Database Permission Error. Check RLS policies.',
              isError: true);
        }
      }
    }
  }

  Future<void> _upsertShiftTaskLog(int orderIndex, int? taskId, String status,
      {String? skipReason}) async {
    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) return;

      final clientId = _activeShift!.clientId ?? _activeClient?.id ?? 0;
      final nowUtc = DateTime.now().toUtc().toIso8601String();

      // Since the db often has rows pre-created with order_index and null task_id,
      // we must conflict on order_index to correctly update the existing row
      // rather than accidentally trying to insert a new row that violates the unique order_index constraint.
      final response = await supabase.from('shift_task_log').upsert({
        'shift_id': _activeShift!.shiftId,
        'order_index': orderIndex,
        if (taskId != null) 'task_id': taskId,
        'emp_id': empId,
        'client_id': clientId,
        'status': status,
        'skip_reason':
            skipReason, // explicitly pass to ensure it clears when resuming
        'completed_at': status == 'done' ? nowUtc : null,
      }, onConflict: 'shift_id, order_index').select();

      debugPrint('✅ Upserted shift_task_log successfully: $response');

      // -- ALSO sync to the new shift_tasks table (dynamically in real-time) --
      if (_tasks.length > orderIndex) {
        final taskDetails = _tasks[orderIndex].details ?? 'Task';
        final isCompleted = status == 'done';
        final isTemporary = _tasks[orderIndex].isLocal;

        final row = <String, dynamic>{
          'shift_id': _activeShift!.shiftId,
          'task_name': taskDetails,
          'is_temporary': isTemporary,
          'status': status,
          'skip_reason': skipReason,
          'completed_at': isCompleted ? nowUtc : null,
          'completed_by': isCompleted ? empId : null,
        };

        if (taskId != null && taskId > 0 && !isTemporary) {
          row['task_id'] = taskId;
        }

        try {
          if (row.containsKey('task_id')) {
            await supabase
                .from('shift_tasks')
                .upsert(row, onConflict: 'shift_id, task_id');
          } else {
            final existing = await supabase
                .from('shift_tasks')
                .select('shift_task_id')
                .eq('shift_id', _activeShift!.shiftId)
                .eq('task_name', taskDetails)
                .maybeSingle();
            if (existing != null) {
              await supabase
                  .from('shift_tasks')
                  .update(row)
                  .eq('shift_task_id', existing['shift_task_id']);
            } else {
              await supabase.from('shift_tasks').insert(row);
            }
          }
        } catch (fkError) {
          // Fallback if care_plan_tasks FK constraint fails
          row.remove('task_id');
          final existing = await supabase
              .from('shift_tasks')
              .select('shift_task_id')
              .eq('shift_id', _activeShift!.shiftId)
              .eq('task_name', taskDetails)
              .maybeSingle();
          if (existing != null) {
            await supabase
                .from('shift_tasks')
                .update(row)
                .eq('shift_task_id', existing['shift_task_id']);
          } else {
            await supabase.from('shift_tasks').insert(row);
          }
        }
        debugPrint('✅ Synced dynamically to shift_tasks table.');
      }
    } catch (e) {
      debugPrint('❌ Error upserting shift_task_log: $e');
      if (mounted) {
        _showSnackBar('Failed to update task log: $e', isError: true);
      }
    }
  }

  Future<void> _promptSkipTask(Task task) async {
    final index = _tasks.indexWhere(
        (t) => t.taskId == task.taskId && t.details == task.details);
    if (index == -1) return;

    final reasonController = TextEditingController();
    final bool? confirmed = await showDialog<bool>(
        context: context,
        builder: (context) {
          return AlertDialog(
              title: const Text('Skip Task',
                  style: TextStyle(fontWeight: FontWeight.bold)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Please provide a reason for skipping this task:'),
                  const SizedBox(height: 12),
                  TextField(
                    controller: reasonController,
                    decoration: InputDecoration(
                      hintText: 'Reason for skipping',
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8)),
                    ),
                    maxLines: 3,
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.orange,
                      foregroundColor: Colors.white),
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Skip Task'),
                ),
              ]);
        });

    if (confirmed == true && reasonController.text.trim().isNotEmpty) {
      await _skipTaskAndSave(task, index, reasonController.text.trim());
    } else if (confirmed == true && reasonController.text.trim().isEmpty) {
      _showSnackBar('Skip reason is required.', isError: true);
    }
  }

  Future<void> _skipTaskAndSave(Task task, int index, String reason) async {
    // Optimistic update
    Task updatedTask = task.copyWith(
      status: false,
      shiftTaskLogStatus: 'skipped',
      skipReason: reason,
    );
    setState(() {
      _tasks[index] = updatedTask;
    });

    try {
      int? realTaskId;
      if (task.isLocal) {
        final nowUtc = DateTime.now().toUtc().toIso8601String();
        // Task hasn't been instantiated physically on the Supabase task database yet - Create it!
        final response = await supabase
            .from('tasks')
            .insert({
              'shift_id': task.shiftId,
              'details': task.details,
              'status': false,
              'task_created': nowUtc,
              'task_completed': null,
            })
            .select()
            .single();

        final updated = Task.fromJson(response).copyWith(
          shiftTaskLogStatus: 'skipped',
          skipReason: reason,
        );
        realTaskId = updated.taskId;

        setState(() {
          _tasks[index] = updated;
        });
      } else {
        // Shift task already exists natively natively! Overwriting.
        await supabase.from('tasks').update({
          'status': false,
          'task_completed': null,
        }).eq('task_id', task.taskId);
        realTaskId = task.taskId;
      }

      await _upsertShiftTaskLog(index, realTaskId, 'skipped',
          skipReason: reason);
    } catch (e) {
      debugPrint('❌ Error skipping task natively: $e');
      _showSnackBar('Failed to skip. Check connection.', isError: true);
      // Revert optimistic update
      setState(() {
        _tasks[index] = task;
      });
    }
  }

  Future<void> _toggleTask(Task task, bool value) async {
    final index = _tasks.indexWhere(
        (t) => t.taskId == task.taskId && t.details == task.details);
    if (index == -1) return;

    final newStatus = value ? 'done' : 'pending';

    // Optimistically update memory so checks snap instantly
    Task updatedTask = task.copyWith(
      status: value,
      shiftTaskLogStatus: newStatus,
      skipReason: null, // Clear skip reason if re-toggled
    );

    setState(() {
      _tasks[index] = updatedTask;
    });

    try {
      final nowUtc = DateTime.now().toUtc().toIso8601String();
      int? realTaskId;

      if (task.isLocal) {
        // Task hasn't been instantiated physically on the Supabase task database yet - Create it!
        final response = await supabase
            .from('tasks')
            .insert({
              'shift_id': task.shiftId,
              'details': task.details,
              'status': value,
              'task_created': nowUtc,
              'task_completed': value ? nowUtc : null,
            })
            .select()
            .single();

        final updated = Task.fromJson(response).copyWith(
          shiftTaskLogStatus: newStatus,
          skipReason: null,
        );
        realTaskId = updated.taskId;

        // Map native DB object back gracefully to terminate local tracking
        setState(() {
          _tasks[index] = updated;
        });
      } else {
        // Shift task already exists natively natively! Overwriting.
        await supabase.from('tasks').update({
          'status': value,
          'task_completed': value ? nowUtc : null,
        }).eq('task_id', task.taskId);
        realTaskId = task.taskId;
      }

      await _upsertShiftTaskLog(index, realTaskId, newStatus);
    } catch (e) {
      debugPrint('❌ Error syncing task natively: $e');
      _showSnackBar('Values did not sync. Check connection.', isError: true);
      // Revert optimistic update
      setState(() {
        _tasks[index] = task;
      });
    }
  }

  /// Whether all tasks are completed (or skipped)
  bool get _allTasksCompleted =>
      _tasks.every((t) => t.status || t.shiftTaskLogStatus == 'skipped');

  /// Whether a manual clock-in is allowed:
  bool get _canManualClockIn {
    if (_activeShift == null) return false;

    // Standalone logic
    if (_activeShift!.isStandalone) {
      return !_isStandaloneClockedIn && !_isParentClockedIn;
    }

    // Parent Block logic
    if (_activeShift!.isBlock && !_activeShift!.isBlockChild) {
      return !_isParentClockedIn && !_isStandaloneClockedIn;
    }

    // Child Shift logic
    if (_activeShift!.isBlockChild) {
      return _isParentClockedIn && !_isChildClockedIn;
    }

    return false;
  }

  /// Whether a manual clock-out is allowed:
  bool get _canManualClockOut {
    if (_activeShift == null) return false;

    if (_activeShift!.isStandalone) return _isStandaloneClockedIn;
    if (_activeShift!.isBlockChild) return _isChildClockedIn;
    if (_activeShift!.isBlock && !_activeShift!.isBlockChild) {
      // Can only clock out parent if no child is active
      return _isParentClockedIn && !_isChildClockedIn;
    }

    return false;
  }

  Future<void> _manualClockIn() async {
    _outsideGeofenceCount = 0;
    final shiftToClock = _activeShift;
    if (shiftToClock == null || _manualClockingIn) return;

    // Safety Guard: Check if shift is already active on the server
    String? currentLogId;
    if (shiftToClock.isStandalone) {
      currentLogId = _standaloneLogId;
    } else if (shiftToClock.isBlockChild) {
      currentLogId = _childLogId;
    } else if (shiftToClock.isBlock) {
      currentLogId = _parentLogId;
    }

    if (_isShiftActuallyClockedIn(shiftToClock, currentLogId)) {
      debugPrint('Clock-in ignored: shift already active');
      return;
    }

    setState(() => _manualClockingIn = true);

    try {
      final nowUtc = DateTime.now().toUtc();
      final empId = (await SessionManager.getEmpId()) ?? shiftToClock.empId;
      if (empId == null) return;

      // Update employee status
      await supabase
          .from('employee_final')
          .update({'Employee_status': 'Active'}).eq('emp_id', empId);

      // Update shift table
      if (shiftToClock.isBlockChild) {
        debugPrint(
            '🎯 Updating CHILD shift table for ID: ${shiftToClock.shiftId}');
        await supabase.from('shift').update({
          'clock_in': nowUtc.toIso8601String(),
          'shift_status': 'Clocked in',
        }).eq('shift_id', shiftToClock.shiftId);
      } else {
        await supabase.from('shift').update({
          'clock_in': nowUtc.toIso8601String(),
          'shift_status': 'Clocked in',
        }).eq('shift_id', shiftToClock.shiftId);
      }

      double? lat, lng;
      String clockInAddress = 'Manual Clock In';
      if (_currentPosition != null) {
        lat = _currentPosition!.latitude;
        lng = _currentPosition!.longitude;
      }

      final logResponse = await supabase.from('time_logs').insert({
        'emp_id': empId,
        'shift_id': shiftToClock.shiftId,
        'clock_in_time': nowUtc.toIso8601String(),
        if (lat != null) 'clock_in_latitude': lat,
        if (lng != null) 'clock_in_longitude': lng,
        'clock_in_address': clockInAddress,
        'updated_at': nowUtc.toIso8601String(),
      }).select('id');

      final logId = logResponse.first['id'].toString();

      // ADDED: Travel logging (Isolated and Fail-safe)
      if (lat != null && lng != null) {
        await _createTravelLogForCurrentShift(
          shiftToClock.shiftId,
          logId,
          lat,
          lng,
        );
      } else {
        debugPrint('Travel log: Missing current coordinates, skipping');
      }

      final updatedShift = shiftToClock.copyWith(
        shiftStatus: 'Clocked in',
        clockIn: nowUtc,
      );

      setState(() {
        if (shiftToClock.isStandalone) {
          _activeStandaloneShift = updatedShift;
          _standaloneLogId = logId;
          _standaloneClockInUtc = nowUtc;
        } else if (shiftToClock.isBlockChild) {
          _activeChildShift = updatedShift;
          _childLogId = logId;
          _childClockInUtc = nowUtc;
        } else if (shiftToClock.isBlock) {
          _activeParentShift = updatedShift;
          _parentLogId = logId;
          _parentClockInUtc = nowUtc;
        }
        _manualClockingIn = false;
        _lastManualClockInAt = DateTime.now();
      });

      _showSnackBar(
          'Clocked In: ${shiftToClock.isBlock && !shiftToClock.isBlockChild ? "Payroll Block" : "Client Visit"}');
      _loadTasks();
    } catch (e) {
      debugPrint('Manual Clock-in error: $e');
      _showSnackBar('Error clocking in', isError: true);
      setState(() => _manualClockingIn = false);
    }
  }

  /// Manual Clock Out — triggered by the Clock Out button.
  Future<void> _manualClockOut() async {
    _outsideGeofenceCount = 0;
    final shiftToClock = _activeShift;
    if (shiftToClock == null || _manualClockingOut) return;

    // Validation
    if (shiftToClock.isBlockChild || shiftToClock.isStandalone) {
      if (!_allTasksCompleted) {
        _showSnackBar('Please complete all tasks before clocking out.',
            isError: true);
        return;
      }
    }

    if (shiftToClock.isBlock && !shiftToClock.isBlockChild) {
      if (_isChildClockedIn) {
        _showSnackBar('Finish current client shift first', isError: true);
        return;
      }
    }

    setState(() => _manualClockingOut = true);

    try {
      final nowUtc = DateTime.now().toUtc();
      final empId = (await SessionManager.getEmpId()) ?? shiftToClock.empId;

      // 1. Update shift table
      await supabase.from('shift').update({
        'clock_out': nowUtc.toIso8601String(),
        'shift_status': 'Clocked out',
      }).eq('shift_id', shiftToClock.shiftId);

      // 2. Update time_logs
      String? currentLogId;
      DateTime? clockInTime;
      if (shiftToClock.isStandalone) {
        currentLogId = _standaloneLogId;
        clockInTime = _standaloneClockInUtc;
      } else if (shiftToClock.isBlockChild) {
        currentLogId = _childLogId;
        clockInTime = _childClockInUtc;
      } else if (shiftToClock.isBlock) {
        currentLogId = _parentLogId;
        clockInTime = _parentClockInUtc;
      }

      if (currentLogId != null) {
        final totalHours = clockInTime != null
            ? ((nowUtc.difference(clockInTime).inMinutes) / 60.0)
            : 0.0;

        double? lat, lng;
        String clockOutAddress = 'Manual Clock Out';
        if (_currentPosition != null) {
          lat = double.parse(_currentPosition!.latitude.toStringAsFixed(8));
          lng = double.parse(_currentPosition!.longitude.toStringAsFixed(8));
          try {
            clockOutAddress = await _reverseGeocode(
                    _currentPosition!.latitude, _currentPosition!.longitude)
                .timeout(const Duration(seconds: 3));
          } catch (_) {}
        }

        await supabase.from('time_logs').update({
          'clock_out_time': nowUtc.toIso8601String(),
          if (lat != null) 'clock_out_latitude': lat,
          if (lng != null) 'clock_out_longitude': lng,
          'clock_out_address': clockOutAddress,
          'total_hours': double.parse(totalHours.toStringAsFixed(2)),
          'updated_at': nowUtc.toIso8601String(),
        }).eq('id', currentLogId);
      }

      // 3. Finalize tasks
      if (empId != null &&
          (shiftToClock.isStandalone || shiftToClock.isBlockChild)) {
        await _finalizeShiftTasks(shiftToClock.shiftId, empId);
      }

      setState(() {
        if (shiftToClock.isStandalone) {
          _activeStandaloneShift = null;
          _standaloneLogId = null;
          _standaloneClockInUtc = null;
        } else if (shiftToClock.isBlockChild) {
          _activeChildShift = null;
          _childLogId = null;
          _childClockInUtc = null;
        } else if (shiftToClock.isBlock) {
          _activeParentShift = null;
          _parentLogId = null;
          _parentClockInUtc = null;
        }
        _manualClockingOut = false;
      });

      _showSnackBar('✅ Clocked Out successfully');
      _loadActiveShift();
    } catch (e) {
      debugPrint('Manual Clock Out Error: $e');
      _showSnackBar('Error clocking out', isError: true);
      setState(() => _manualClockingOut = false);
    }
  }

  /// Isolated helper to log travel distance between shifts.
  /// Triggered after successful clock-in.
  Future<void> _createTravelLogForCurrentShift(
    int toShiftId,
    String toTimeLogId,
    double endLat,
    double endLng,
  ) async {
    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) return;

      // 1. Build chronological visit sequence from today's shifts
      // (_todayShifts is already sorted by shift_start_time ASC)
      final visitSequence =
          _todayShifts.where((s) => s.clientId != null).toList();

      // 2. Find current shift index in that sequence
      final currentIndex =
          visitSequence.indexWhere((s) => s.shiftId == toShiftId);

      // 3. Logic: First shift of the day has no "previous client" to travel from
      if (currentIndex <= 0) {
        debugPrint(
            'Travel log: First visit of the day or shift not found, skipping.');
        return;
      }

      final previousVisit = visitSequence[currentIndex - 1];
      final currentVisit = visitSequence[currentIndex];

      // 4. Use static client coordinates for origin and destination
      final startLat = previousVisit.client?.latitude;
      final startLng = previousVisit.client?.longitude;
      final destLat = currentVisit.client?.latitude;
      final destLng = currentVisit.client?.longitude;

      if (startLat == null ||
          startLng == null ||
          destLat == null ||
          destLng == null) {
        debugPrint(
            'Travel log: Missing client coordinates for travel calculation.');
        return;
      }

      // 5. Duplicate Protection: check if this shift-to-shift travel is already logged
      final existing = await supabase
          .from('travel_logs')
          .select('id')
          .eq('from_shift_id', previousVisit.shiftId)
          .eq('to_shift_id', currentVisit.shiftId)
          .maybeSingle();

      if (existing != null) {
        debugPrint('Travel log: Sequence already logged, skipping.');
        return;
      }

      // 6. Calculate straight distance (Haversine)
      final straightMeters =
          _calculateDistance(startLat, startLng, destLat, destLng);
      final straightKm = straightMeters / 1000.0;

      // 7. Calculate route distance (Google Directions)
      final directionsService = DirectionsService();
      final result = await directionsService.getDirections(
        origin: LatLng(startLat, startLng),
        destination: LatLng(destLat, destLng),
      );

      double? routeKm;
      double? estimatedMins;

      if (result != null) {
        routeKm = _parseDistanceString(result.distance);
        estimatedMins = _parseDurationString(result.duration);
      }

      // 8. Persist to travel_logs
      await supabase.from('travel_logs').insert({
        'emp_id': empId,
        'from_shift_id': previousVisit.shiftId,
        'to_shift_id': currentVisit.shiftId,
        'from_time_log_id':
            null, // Set to null as this is now a scheduled-based log
        'to_time_log_id': toTimeLogId,
        'start_lat': startLat,
        'start_lng': startLng,
        'end_lat': destLat,
        'end_lng': destLng,
        'straight_distance_km': double.parse(straightKm.toStringAsFixed(2)),
        'route_distance_km': routeKm,
        'estimated_minutes': estimatedMins,
      });

      debugPrint(
          'Travel log saved: ${previousVisit.shiftId} -> ${currentVisit.shiftId}');
    } catch (e) {
      debugPrint('❌ Travel logging failed: $e');
    }
  }

  /// Helper to parse distance strings like "5.2 km" or "800 m" into km double.
  double? _parseDistanceString(String? distance) {
    if (distance == null) return null;
    try {
      final clean = distance.toLowerCase();
      if (clean.contains('km')) {
        return double.tryParse(clean.replaceAll('km', '').trim());
      } else if (clean.contains('m')) {
        final meters = double.tryParse(clean.replaceAll('m', '').trim());
        return meters != null ? meters / 1000.0 : null;
      }
      return double.tryParse(clean.trim());
    } catch (_) {
      return null;
    }
  }

  /// Helper to parse duration strings like "12 mins" or "1 hour 5 mins" into minutes double.
  double? _parseDurationString(String? duration) {
    if (duration == null) return null;
    try {
      final clean = duration.toLowerCase();
      double totalMins = 0;

      final hourMatch = RegExp(r'(\d+)\s*hour').firstMatch(clean);
      if (hourMatch != null) {
        totalMins += double.parse(hourMatch.group(1)!) * 60;
      }

      final minMatch = RegExp(r'(\d+)\s*min').firstMatch(clean);
      if (minMatch != null) {
        totalMins += double.parse(minMatch.group(1)!);
      }

      if (totalMins == 0) {
        final numeric = clean.replaceAll(RegExp(r'[^0-9.]'), '');
        return double.tryParse(numeric);
      }
      return totalMins;
    } catch (_) {
      return null;
    }
  }

  // Inline helper functions
  double _calculateDistance(
      double lat1, double lon1, double lat2, double lon2) {
    const double earthRadius = 6371000; // Earth's radius in meters

    final dLat = _degreesToRadians(lat2 - lat1);
    final dLon = _degreesToRadians(lon2 - lon1);

    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(_degreesToRadians(lat1)) *
            cos(_degreesToRadians(lat2)) *
            sin(dLon / 2) *
            sin(dLon / 2);

    final c = 2 * atan2(sqrt(a), sqrt(1 - a));

    return earthRadius * c;
  }

  double _degreesToRadians(double degrees) {
    return degrees * (pi / 180);
  }

  Future<void> _saveProgressNote() async {
    final noteText = _progressNoteController.text.trim();
    if (noteText.isEmpty) {
      _showSnackBar('Please enter a note before saving.', isError: true);
      return;
    }

    if (_activeClient == null) {
      _showSnackBar('No active client found.', isError: true);
      return;
    }

    setState(() => _isSavingNote = true);
    debugPrint('📝 Saving progress note: $noteText');

    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) {
        _showSnackBar('Session error. Please login again.', isError: true);
        setState(() => _isSavingNote = false);
        return;
      }

      // 1. Fetch existing progress_notes
      final response = await supabase
          .from('client_final')
          .select('progress_notes')
          .eq('id', _activeClient!.id)
          .single();

      final raw = response['progress_notes'];
      List<Map<String, dynamic>> existingNotes = [];

      // Normalize: handle null, List, Map (old format), or JSON String
      if (raw != null) {
        try {
          if (raw is List) {
            for (var item in raw) {
              if (item is Map) existingNotes.add(Map<String, dynamic>.from(item));
            }
          } else if (raw is Map) {
            // Flatten old date-keyed Map format
            for (var val in raw.values) {
              if (val is List) {
                for (var item in val) {
                  if (item is Map) existingNotes.add(Map<String, dynamic>.from(item));
                }
              }
            }
          } else if (raw is String) {
            final decoded = jsonDecode(raw);
            if (decoded is List) {
              for (var item in decoded) {
                if (item is Map) existingNotes.add(Map<String, dynamic>.from(item));
              }
            }
          }
        } catch (e) {
          debugPrint('⚠️ ProgressNotes Normalization error: $e');
        }
      }

      // 2. Prepare new entry (Web Parity Format)
      // America/Toronto timezone automatically handles DST (EST/EDT)
      final toronto = tz.getLocation('America/Toronto');
      final nowToronto = tz.TZDateTime.now(toronto);

      // Format ISO string with correct offset (e.g., 2026-05-06T12:30:45-04:00)
      final offset = nowToronto.timeZoneOffset;
      final hours = offset.inHours.abs().toString().padLeft(2, '0');
      final mins = (offset.inMinutes.abs() % 60).toString().padLeft(2, '0');
      final sign = offset.isNegative ? '-' : '+';
      final isoStr =
          "${nowToronto.toIso8601String().substring(0, 19)}$sign$hours:$mins";

      final authorName = await SessionManager.getFullName();
      final authorDisplayName = (authorName.isEmpty || authorName == 'Nurse')
          ? 'FLW Worker'
          : authorName;

      final newEntry = {
        'id': DateTime.now().millisecondsSinceEpoch,
        'note': noteText,
        'date': isoStr,
        'timestamp': isoStr,
        'author': authorDisplayName,
      };

      // 3. Prepend and Overwrite
      final updatedNotes = [newEntry, ...existingNotes];
      debugPrint('📤 Sending progress_notes array: ${jsonEncode(updatedNotes)}');

      await supabase.from('client_final').update(
          {'progress_notes': updatedNotes}).eq('id', _activeClient!.id);

      debugPrint('✅ Progress note updated successfully');
      _showSnackBar('Progress note saved');
      _progressNoteController.clear();

      // Update local state if necessary (though it will be fetched next time)
      // Since we don't have a local progressNotes list displayed, clearing the text is enough.
    } catch (e) {
      debugPrint('❌ Error saving progress note: $e');
      _showSnackBar('Failed to save note: $e', isError: true);
    } finally {
      if (mounted) {
        setState(() => _isSavingNote = false);
      }
    }
  }

  Future<String> _reverseGeocode(double latitude, double longitude) async {
    try {
      final placemarks = await placemarkFromCoordinates(latitude, longitude);
      if (placemarks.isNotEmpty) {
        final placemark = placemarks.first;
        final parts = <String>[];

        if (placemark.name?.isNotEmpty == true) parts.add(placemark.name!);
        if (placemark.street?.isNotEmpty == true) parts.add(placemark.street!);
        if (placemark.locality?.isNotEmpty == true) {
          parts.add(placemark.locality!);
        }
        if (placemark.administrativeArea?.isNotEmpty == true) {
          parts.add(placemark.administrativeArea!);
        }
        if (placemark.postalCode?.isNotEmpty == true) {
          parts.add(placemark.postalCode!);
        }
        if (placemark.country?.isNotEmpty == true) {
          parts.add(placemark.country!);
        }

        return parts.isNotEmpty ? parts.join(', ') : 'Unknown address';
      }
    } catch (e) {
      // Fall through to return 'Unknown address'
    }
    return 'Unknown address';
  }

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.red : Colors.green,
      ),
    );
  }

  LatLng _getInitialCameraPosition() {
    // If we have client coordinates, center there
    if (_activeClient?.latitude != null && _activeClient?.longitude != null) {
      return LatLng(_activeClient!.latitude!, _activeClient!.longitude!);
    }

    // Average of the three assisted living locations
    double totalLat = 0;
    double totalLng = 0;

    for (final location in _locations.values) {
      totalLat += location.latitude;
      totalLng += location.longitude;
    }

    return LatLng(
      totalLat / _locations.length,
      totalLng / _locations.length,
    );
  }

  Future<void> _moveCameraToClient() async {
    if (_mapController != null &&
        _activeClient?.latitude != null &&
        _activeClient?.longitude != null) {
      await _mapController!.animateCamera(
        CameraUpdate.newLatLngZoom(
          LatLng(_activeClient!.latitude!, _activeClient!.longitude!),
          18, // High zoom for precision
        ),
      );
    }
  }

  // No longer using runtime geocoding service.
  // Coordinates are fetched directly from the database during client load.

  Widget _buildGoogleMap() {
    return GoogleMap(
      initialCameraPosition: CameraPosition(
        target: _getInitialCameraPosition(),
        zoom: 15,
      ),
      markers: _markers,
      circles: _circles,
      polylines: _polylines,
      onMapCreated: (controller) async {
        _mapController = controller;
        // Center on user location if already available
        if (_currentPosition != null && !_hasCenteredOnUser) {
          await controller.animateCamera(
            CameraUpdate.newLatLngZoom(
              LatLng(_currentPosition!.latitude, _currentPosition!.longitude),
              16,
            ),
          );
          _hasCenteredOnUser = true;
        }
      },
      myLocationEnabled: _currentPosition != null,
      myLocationButtonEnabled: false,
      zoomControlsEnabled: false,
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).size.height * 0.35,
        top: MediaQuery.of(context).padding.top + kToolbarHeight,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // RUNTIME DIAGNOSTICS: RENDER FILTER EVALUATION
    final filteredVisits = _todayShifts.where((s) =>
      s.isBlockChild &&
      s.parentBlockId == _activeParentShift?.shiftId
    ).toList();
    
    final clientShifts = _todayShifts.where((s) => s.clientId != null).toList();

    debugPrint('🚨 --- RUNTIME DIAGNOSTICS: RENDER EVAL ---');
    debugPrint('Filtered Visits Count: ${filteredVisits.length}');
    debugPrint('Filtered Visit IDs: ${filteredVisits.map((s) => s.shiftId).toList()}');
    debugPrint('Total Client Shifts Count: ${clientShifts.length}');
    debugPrint('Total Client Shift IDs: ${clientShifts.map((s) => s.shiftId).toList()}');
    debugPrint('🚨 ---------------------------------------');

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: const Text('Clock in/out',
            style: TextStyle(
                color: Color(0xFF1A1A2E),
                fontWeight: FontWeight.w700,
                fontSize: 18,
                letterSpacing: -0.3)),
        backgroundColor: Colors.white.withValues(alpha: 0.92),
        elevation: 0,
        centerTitle: true,
        leading: Container(
          margin: const EdgeInsets.only(left: 8),
          child: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new,
                color: Color(0xFF1A1A2E), size: 18),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ),
        actions: [
          Container(
            margin: const EdgeInsets.only(right: 4),
            child: IconButton(
              icon: const Icon(Icons.refresh_rounded,
                  color: Color(0xFF1A73E8), size: 22),
              onPressed: _loadActiveShift,
              tooltip: 'Refresh Shift',
            ),
          ),
        ],
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(bottom: Radius.circular(20)),
        ),
      ),
      body: Stack(
        children: [
          // 1. Full Screen Map
          _buildGoogleMap(),

          // 2. Map Overlay Controls (Recenter FAB)
          Positioned(
            right: 16,
            top: MediaQuery.of(context).padding.top + kToolbarHeight + 16,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_activeClient?.latitude != null) ...[
                  Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.08),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: FloatingActionButton(
                      heroTag: 'client_loc_fab',
                      onPressed: _moveCameraToClient,
                      backgroundColor: Colors.white,
                      elevation: 0,
                      mini: true,
                      tooltip: 'Show Client Location',
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                      child: const Icon(Icons.person_pin_circle_rounded,
                          color: Color(0xFF43A047), size: 22),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.08),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: FloatingActionButton(
                    heroTag: 'recenter_fab',
                    onPressed: _moveCameraToUser,
                    backgroundColor: Colors.white,
                    elevation: 0,
                    tooltip: 'My Location',
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                    child: const Icon(Icons.my_location_rounded,
                        color: Color(0xFF1A73E8), size: 22),
                  ),
                ),
              ],
            ),
          ),

          // 3. Loading Overlay for GPS
          if (_currentPosition == null)
            Positioned(
              top: MediaQuery.of(context).padding.top + kToolbarHeight + 16,
              left: 20,
              right: 20,
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1A1A2E).withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(30),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.18),
                        blurRadius: 14,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Color(0xFF4FC3F7),
                        ),
                      ),
                      SizedBox(width: 12),
                      Flexible(
                        child: Text(
                          'Acquiring precise location...',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            letterSpacing: 0.2,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // 4. Swipeable Bottom Sheet
          DraggableScrollableSheet(
            initialChildSize: 0.45,
            minChildSize: 0.2, // Collapsed state (shows only header)
            maxChildSize: 0.85, // Expanded state (covers most of map)
            builder: (context, scrollController) {
              return Container(
                decoration: BoxDecoration(
                  color: const Color(0xFFF9FAFB),
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(28)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.12),
                      blurRadius: 24,
                      offset: const Offset(0, -6),
                    ),
                  ],
                ),
                child: SingleChildScrollView(
                  controller: scrollController,
                  child: SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Handle bar for visual affordance
                          Center(
                            child: Container(
                              width: 48,
                              height: 5,
                              margin: const EdgeInsets.symmetric(vertical: 12),
                              decoration: BoxDecoration(
                                color: Colors.grey.shade300,
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                          ),
                          // Status Header
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                color: _isClockedIn
                                    ? const Color(0xFF4CAF50)
                                        .withValues(alpha: 0.15)
                                    : Colors.grey.shade200,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.04),
                                  blurRadius: 10,
                                  offset: const Offset(0, 2),
                                ),
                              ],
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 48,
                                  height: 48,
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: _isClockedIn
                                          ? [
                                              const Color(0xFF4CAF50)
                                                  .withValues(alpha: 0.15),
                                              const Color(0xFF4CAF50)
                                                  .withValues(alpha: 0.05)
                                            ]
                                          : [
                                              const Color(0xFFFF9800)
                                                  .withValues(alpha: 0.15),
                                              const Color(0xFFFF9800)
                                                  .withValues(alpha: 0.05)
                                            ],
                                      begin: Alignment.topLeft,
                                      end: Alignment.bottomRight,
                                    ),
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: Icon(
                                    _isClockedIn
                                        ? Icons.check_circle_rounded
                                        : Icons.timer_outlined,
                                    color: _isClockedIn
                                        ? const Color(0xFF2E7D32)
                                        : const Color(0xFFE65100),
                                    size: 26,
                                  ),
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      if (_isClockedIn)
                                        Text(
                                          _isChildClockedIn
                                              ? 'Working with Client'
                                              : 'Payroll Session Active',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Colors.grey.shade500,
                                            fontWeight: FontWeight.w500,
                                            letterSpacing: 0.1,
                                          ),
                                        )
                                      else
                                        Text(
                                          'Ready to Start',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: Colors.grey.shade500,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      const SizedBox(height: 3),
                                      Text(
                                        _isClockedIn ? 'Active' : 'Clocked Out',
                                        style: TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.w700,
                                          color: _isClockedIn
                                              ? const Color(0xFF2E7D32)
                                              : const Color(0xFF1A1A2E),
                                          letterSpacing: -0.3,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ),
                                ),
                                if (_isChildClockedIn &&
                                    _childClockInUtc != null)
                                  _LiveTimer(startTime: _childClockInUtc!)
                                else if (_isParentClockedIn &&
                                    _parentClockInUtc != null)
                                  _LiveTimer(startTime: _parentClockInUtc!),
                              ],
                            ),
                          ),

                          const SizedBox(height: 16),

                          // Manual Clock In / Out Buttons
                          // Manual Clock In / Out Buttons
                          if (_activeShift == null &&
                              !_loadingActiveShift &&
                              _todayShifts.isEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 12),
                              margin: const EdgeInsets.only(bottom: 14),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFFF3E0),
                                borderRadius: BorderRadius.circular(12),
                                border:
                                    Border.all(color: const Color(0xFFFFE0B2)),
                              ),
                              child: const Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(Icons.event_busy_rounded,
                                      color: Color(0xFFE65100), size: 18),
                                  SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      'No shift scheduled',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: Color(0xFFE65100),
                                        fontWeight: FontWeight.w600,
                                        fontSize: 14,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          const SizedBox(height: 14),
                          // Unified Action Button
                          SizedBox(
                            width: double.infinity,
                            child: (_canManualClockIn &&
                                    _activeShift?.isBlockChild != true)
                                ? ElevatedButton.icon(
                                    onPressed: _manualClockIn,
                                    icon: _manualClockingIn
                                        ? const SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                                color: Colors.white),
                                          )
                                        : const Icon(Icons.play_arrow_rounded),
                                    label: Text(
                                      _activeShift?.isBlock == true
                                          ? 'Start Payroll Day'
                                          : 'Clock In',
                                      style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 16),
                                    ),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: const Color(0xFF1A73E8),
                                      foregroundColor: Colors.white,
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 16),
                                      shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(14)),
                                      elevation: 2,
                                    ),
                                  )
                                : (_isStandaloneClockedIn ||
                                        (_isParentClockedIn &&
                                            !_isChildClockedIn))
                                    ? ElevatedButton.icon(
                                        onPressed: () async {
                                          if (_activeShift?.isBlockChild ==
                                              true) {
                                            setState(() =>
                                                _activeChildShift = null);
                                          }
                                          await _manualClockOut();
                                        },
                                        icon: _manualClockingOut
                                            ? const SizedBox(
                                                width: 18,
                                                height: 18,
                                                child:
                                                    CircularProgressIndicator(
                                                        strokeWidth: 2,
                                                        color: Colors.white),
                                              )
                                            : const Icon(Icons.stop_rounded),
                                        label: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              _isParentClockedIn
                                                  ? 'End Payroll Day'
                                                  : 'Clock Out',
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 16),
                                            ),
                                            if (_isParentClockedIn &&
                                                _parentClockInUtc != null) ...[
                                              const SizedBox(width: 8),
                                              _LiveTimer(
                                                  startTime: _parentClockInUtc!,
                                                  style: const TextStyle(
                                                      fontSize: 14,
                                                      fontWeight:
                                                          FontWeight.normal,
                                                      color: Colors.white70)),
                                            ]
                                          ],
                                        ),
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor:
                                              const Color(0xFFD32F2F),
                                          foregroundColor: Colors.white,
                                          padding: const EdgeInsets.symmetric(
                                              vertical: 16),
                                          shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(14)),
                                          elevation: 2,
                                        ),
                                      )
                                    : Container(
                                        padding: const EdgeInsets.symmetric(
                                            vertical: 16),
                                        decoration: BoxDecoration(
                                          color: Colors.grey.shade200,
                                          borderRadius:
                                              BorderRadius.circular(14),
                                        ),
                                        child: Center(
                                          child: Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: [
                                              Text(
                                                _isChildClockedIn
                                                    ? 'Client Visit Active'
                                                    : (_isParentClockedIn
                                                        ? 'Payroll Session Active'
                                                        : 'Ready to Start'),
                                                style: TextStyle(
                                                    color: Colors.grey.shade600,
                                                    fontWeight:
                                                        FontWeight.bold),
                                              ),
                                              if (_isChildClockedIn &&
                                                  _childClockInUtc !=
                                                      null) ...[
                                                const SizedBox(width: 8),
                                                _LiveTimer(
                                                  startTime: _childClockInUtc!,
                                                  style: TextStyle(
                                                      color:
                                                          Colors.grey.shade600,
                                                      fontWeight:
                                                          FontWeight.normal),
                                                ),
                                              ] else if (_isParentClockedIn &&
                                                  _parentClockInUtc !=
                                                      null) ...[
                                                const SizedBox(width: 8),
                                                _LiveTimer(
                                                  startTime: _parentClockInUtc!,
                                                  style: TextStyle(
                                                      color:
                                                          Colors.grey.shade600,
                                                      fontWeight:
                                                          FontWeight.normal),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                          ),
                          const SizedBox(height: 14),

                          // Child Visits Section (Visible only when Parent Block is active)
                          if (_activeParentShift != null) ...[
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 8),
                              child: Row(
                                children: [
                                  Icon(Icons.people_outline,
                                      size: 20, color: Color(0xFF1A73E8)),
                                  SizedBox(width: 8),
                                  Text(
                                    'Client Visits In This Payroll Block',
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                      color: Color(0xFF1A1A2E),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            ...() {
                              final filtered = _todayShifts.where((s) =>
                                  s.isBlockChild &&
                                  s.parentBlockId ==
                                      _activeParentShift?.shiftId).toList();
                              
                              if (filtered.isEmpty && _todayShifts.isNotEmpty) {
                                debugPrint('⚠️ Payroll block list is empty. '
                                    'Today shifts count: ${_todayShifts.length}. '
                                    'Active Parent: ${_activeParentShift?.shiftId}. '
                                    'Example shift: id=${_todayShifts.first.shiftId} '
                                    'isChild=${_todayShifts.first.isBlockChild} '
                                    'parentId=${_todayShifts.first.parentBlockId}');
                              }
                              
                              return filtered;
                            }()
                                .map((shift) {
                              final isSelected =
                                  _activeChildShift?.shiftId == shift.shiftId &&
                                      !_isShiftClosed(shift.shiftStatus);
                              final liveShift =
                                  isSelected ? _activeChildShift! : shift;
                              final status =
                                  liveShift.shiftStatus ?? 'Scheduled';

                              final isClockedInStatus = status.toLowerCase().contains('clocked in');

                              return Container(
                                margin: const EdgeInsets.only(bottom: 12),
                                decoration: BoxDecoration(
                                  color: isClockedInStatus
                                      ? const Color(0xFFE8F5E9)
                                      : (isSelected
                                          ? const Color(0xFFE3F2FD)
                                          : Colors.white),
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: isClockedInStatus
                                        ? const Color(0xFF4CAF50)
                                        : (isSelected
                                            ? const Color(0xFF1A73E8)
                                            : Colors.grey.shade200),
                                    width: (isSelected || isClockedInStatus)
                                        ? 1.5
                                        : 1,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color:
                                          Colors.black.withValues(alpha: 0.03),
                                      blurRadius: 8,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              shift.client?.fullName ??
                                                  'Unnamed Client',
                                              style: const TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 15,
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              shift.formattedTimeRange,
                                              style: TextStyle(
                                                color: Colors.grey.shade600,
                                                fontSize: 13,
                                              ),
                                            ),
                                            const SizedBox(height: 6),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 4),
                                              decoration: BoxDecoration(
                                                color: isClockedInStatus
                                                    ? const Color(0xFFC8E6C9)
                                                    : Colors.grey.shade100,
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                status,
                                                style: TextStyle(
                                                  color: isClockedInStatus
                                                      ? const Color(0xFF2E7D32)
                                                      : Colors.grey.shade700,
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      ElevatedButton(
                                        onPressed: (isSelected || _isShiftClosed(status))
                                            ? null
                                            : () {
                                                if (!_isParentClockedIn) {
                                                  _showSnackBar(
                                                      'please start the payroll before selecting visits',
                                                      isError: true);
                                                  return;
                                                }
                                                setState(() {
                                                  if (!_isShiftClosed(shift.shiftStatus)) {
                                                    _activeChildShift = shift;
                                                  }
                                                });
                                                _loadClientAndTasksForActiveShift();
                                              },
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor:
                                              const Color(0xFF1A73E8),
                                          foregroundColor: Colors.white,
                                          elevation: 0,
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 16),
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(10),
                                          ),
                                        ),
                                        child: Text(isSelected
                                            ? 'Selected'
                                            : 'Select Visit'),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            }),
                            const SizedBox(height: 8),
                          ],
                          const SizedBox(height: 14),

                          // Active Shift Info Card
                          if (_loadingActiveShift)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 30),
                              child: Center(
                                  child: CircularProgressIndicator(
                                      color: Color(0xFF1A73E8))),
                            )
                          else if (_activeShift != null &&
                              _activeChildShift != null)
                            Column(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(20),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(20),
                                    border:
                                        Border.all(color: Colors.grey.shade100),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black
                                            .withValues(alpha: 0.03),
                                        blurRadius: 15,
                                        offset: const Offset(0, 5),
                                      ),
                                    ],
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.all(10),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFE3F2FD),
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                            ),
                                            child: const Icon(
                                              Icons.person_outline_rounded,
                                              color: Color(0xFF1976D2),
                                              size: 24,
                                            ),
                                          ),
                                          const SizedBox(width: 14),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  _activeClient?.fullName ??
                                                      (_activeShift!
                                                              .clientName ??
                                                          'Shift Details'),
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.bold,
                                                    fontSize: 17,
                                                    color: Color(0xFF1A1A2E),
                                                    letterSpacing: -0.3,
                                                  ),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                                if (_activeClient
                                                            ?.serviceType !=
                                                        null &&
                                                    _activeClient!.serviceType!
                                                        .isNotEmpty)
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.only(
                                                            top: 2),
                                                    child: Text(
                                                      _activeClient!
                                                          .serviceType!,
                                                      style: TextStyle(
                                                        color: Colors
                                                            .blue.shade700,
                                                        fontSize: 13,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                      ),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 8, vertical: 4),
                                            decoration: BoxDecoration(
                                              color: Colors.grey.shade100,
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            child: Text(
                                              '#${_activeShift!.shiftId}',
                                              style: TextStyle(
                                                color: Colors.grey.shade600,
                                                fontSize: 11,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 16),
                                      const Divider(height: 1),
                                      const SizedBox(height: 16),
                                      Row(
                                        children: [
                                          const Icon(
                                            Icons.calendar_today_rounded,
                                            size: 16,
                                            color: Color(0xFF1A73E8),
                                          ),
                                          const SizedBox(width: 8),
                                          Flexible(
                                            child: Text(
                                              _activeShift!.clockFormattedDate,
                                              style: const TextStyle(
                                                fontSize: 13,
                                                color: Color(0xFF1A1A2E),
                                                fontWeight: FontWeight.w500,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          const Spacer(),
                                          const Icon(
                                            Icons.access_time_rounded,
                                            size: 16,
                                            color: Color(0xFF1A73E8),
                                          ),
                                          const SizedBox(width: 8),
                                          Flexible(
                                            child: Text(
                                              _activeShift!
                                                  .clockFormattedTimeRangeWithDuration,
                                              style: const TextStyle(
                                                fontSize: 13,
                                                color: Color(0xFF1A1A2E),
                                                fontWeight: FontWeight.w500,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ),
                                      if (_activeClient != null &&
                                          _activeClient!
                                              .fullAddress.isNotEmpty) ...[
                                        const SizedBox(height: 12),
                                        Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            const Icon(
                                              Icons.location_on_outlined,
                                              size: 16,
                                              color: Color(0xFF1A73E8),
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                _activeClient!.fullAddress,
                                                style: TextStyle(
                                                  color: Colors.grey.shade600,
                                                  fontSize: 13,
                                                  height: 1.4,
                                                ),
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                      const SizedBox(height: 16),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: IntrinsicHeight(
                                              child: Row(
                                                children: [
                                                  if (_currentPosition !=
                                                          null &&
                                                      _activeClient?.latitude !=
                                                          null &&
                                                      _activeClient
                                                              ?.longitude !=
                                                          null) ...[
                                                    const Icon(
                                                        Icons
                                                            .directions_car_rounded,
                                                        size: 16,
                                                        color:
                                                            Color(0xFF1A73E8)),
                                                    const SizedBox(width: 8),
                                                    Flexible(
                                                      child: Text(
                                                        _routeDistance !=
                                                                    null &&
                                                                _routeDuration !=
                                                                    null
                                                            ? '$_routeDistance • $_routeDuration'
                                                            : '${(_calculateDistance(
                                                                  _currentPosition!
                                                                      .latitude,
                                                                  _currentPosition!
                                                                      .longitude,
                                                                  _activeClient!
                                                                      .latitude!,
                                                                  _activeClient!
                                                                      .longitude!,
                                                                ) / 1000).toStringAsFixed(1)} km away',
                                                        style: const TextStyle(
                                                          color:
                                                              Color(0xFF1A1A2E),
                                                          fontSize: 13,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                        ),
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                      ),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                            ),
                                          ),
                                          TextButton.icon(
                                            onPressed: _launchExternalMaps,
                                            icon: const Icon(Icons.directions,
                                                size: 16),
                                            label: const Text('Directions'),
                                            style: TextButton.styleFrom(
                                              foregroundColor:
                                                  const Color(0xFF1A73E8),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 12,
                                                      vertical: 8),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                                side: const BorderSide(
                                                    color: Color(0xFFE3F2FD)),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),

                                // Inline Tasks Section (Visible Always)
                                const Divider(height: 48, thickness: 0.5),
                                Row(
                                  children: [
                                    Container(
                                      width: 4,
                                      height: 18,
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF1A73E8),
                                        borderRadius: BorderRadius.circular(2),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    const Expanded(
                                      child: Text(
                                        'Shift Tasks',
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFF1A1A2E),
                                          letterSpacing: -0.3,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    const Spacer(),
                                    if (!_loadingTasks && _tasks.isNotEmpty)
                                      Text(
                                        '${_tasks.where((t) => t.status || t.shiftTaskLogStatus == 'skipped').length}/${_tasks.length} Done',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.grey.shade600,
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 16),
                                if (_loadingTasks)
                                  const Center(
                                      child: Padding(
                                    padding: EdgeInsets.all(24),
                                    child: CircularProgressIndicator(
                                        color: Color(0xFF1A73E8)),
                                  ))
                                else if (_tasks.isEmpty)
                                  Container(
                                    padding: const EdgeInsets.all(24),
                                    width: double.infinity,
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(20),
                                      border: Border.all(
                                          color: Colors.grey.shade100),
                                    ),
                                    child: Column(
                                      children: [
                                        Icon(Icons.assignment_turned_in_rounded,
                                            size: 32,
                                            color: Colors.grey.shade300),
                                        const SizedBox(height: 12),
                                        Text(
                                          'No tasks assigned for this shift.',
                                          style: TextStyle(
                                              color: Colors.grey.shade500,
                                              fontSize: 14),
                                          textAlign: TextAlign.center,
                                        ),
                                      ],
                                    ),
                                  )
                                else
                                  Column(
                                    children:
                                        List.generate(_tasks.length, (index) {
                                      final task = _tasks[index];
                                      final isSkipped =
                                          task.shiftTaskLogStatus == 'skipped';
                                      return Container(
                                        margin:
                                            const EdgeInsets.only(bottom: 10),
                                        decoration: BoxDecoration(
                                          color: Colors.white,
                                          borderRadius:
                                              BorderRadius.circular(16),
                                          border: Border.all(
                                            color: task.status
                                                ? const Color(0xFFE8F5E9)
                                                : isSkipped
                                                    ? const Color(0xFFFFF3E0)
                                                    : Colors.grey.shade100,
                                          ),
                                        ),
                                        child: Material(
                                          color: Colors.transparent,
                                          child: InkWell(
                                            onTap: _isClockedIn && !isSkipped
                                                ? () => _toggleTask(
                                                    task, !task.status)
                                                : null,
                                            borderRadius:
                                                BorderRadius.circular(16),
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.fromLTRB(
                                                      4, 8, 12, 8),
                                              child: Row(
                                                children: [
                                                  Checkbox(
                                                    value: task.status,
                                                    onChanged: _isClockedIn &&
                                                            !isSkipped
                                                        ? (val) => _toggleTask(
                                                            task, val ?? false)
                                                        : null,
                                                    activeColor:
                                                        const Color(0xFF4CAF50),
                                                    shape:
                                                        RoundedRectangleBorder(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              6),
                                                    ),
                                                  ),
                                                  Expanded(
                                                    child: Text(
                                                      task.details ??
                                                          'Task ${index + 1}',
                                                      style: TextStyle(
                                                        decoration:
                                                            task.status ||
                                                                    isSkipped
                                                                ? TextDecoration
                                                                    .lineThrough
                                                                : null,
                                                        fontSize: 14,
                                                        fontWeight:
                                                            FontWeight.w500,
                                                        color: isSkipped
                                                            ? const Color(
                                                                0xFFE65100)
                                                            : (task.status
                                                                ? Colors.grey
                                                                : const Color(
                                                                    0xFF1A1A2E)),
                                                      ),
                                                    ),
                                                  ),
                                                  if (_isClockedIn &&
                                                      !isSkipped)
                                                    TextButton(
                                                      onPressed: () =>
                                                          _promptSkipTask(task),
                                                      child: const Text('Skip',
                                                          style: TextStyle(
                                                              color: Color(
                                                                  0xFFE65100),
                                                              fontWeight:
                                                                  FontWeight
                                                                      .bold,
                                                              fontSize: 13)),
                                                    )
                                                  else if (isSkipped)
                                                    const Padding(
                                                      padding: EdgeInsets.only(
                                                          right: 8.0),
                                                      child: Text('Skipped',
                                                          style: TextStyle(
                                                              color: Color(
                                                                  0xFFE65100),
                                                              fontWeight:
                                                                  FontWeight
                                                                      .bold,
                                                              fontSize: 13)),
                                                    ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      );
                                    }),
                                  ),

                                // Progress Note Section
                                const Divider(height: 32, thickness: 0.5),
                                Row(
                                  children: [
                                    Container(
                                      width: 4,
                                      height: 18,
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF1A73E8),
                                        borderRadius: BorderRadius.circular(2),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    const Text(
                                      'Progress Note',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                        color: Color(0xFF1A1A2E),
                                        letterSpacing: -0.2,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                TextField(
                                  controller: _progressNoteController,
                                  maxLines: 4,
                                  style: const TextStyle(
                                      fontSize: 14, color: Color(0xFF1A1A2E)),
                                  decoration: InputDecoration(
                                    hintText: 'Enter clinical progress note...',
                                    hintStyle: TextStyle(
                                        fontSize: 14,
                                        color: Colors.grey.shade400),
                                    fillColor: Colors.white,
                                    filled: true,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(14),
                                      borderSide: BorderSide(
                                          color: Colors.grey.shade200),
                                    ),
                                    enabledBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(14),
                                      borderSide: BorderSide(
                                          color: Colors.grey.shade200),
                                    ),
                                    focusedBorder: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(14),
                                      borderSide: const BorderSide(
                                          color: Color(0xFF1A73E8), width: 1.5),
                                    ),
                                    contentPadding: const EdgeInsets.all(14),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                _isSavingNote
                                    ? Container(
                                        height: 52,
                                        decoration: BoxDecoration(
                                          color: Colors.grey.shade100,
                                          borderRadius:
                                              BorderRadius.circular(16),
                                        ),
                                        alignment: Alignment.center,
                                        child: const SizedBox(
                                          width: 24,
                                          height: 24,
                                          child: CircularProgressIndicator(
                                              color: Color(0xFF1A73E8),
                                              strokeWidth: 2.5),
                                        ),
                                      )
                                    : InkWell(
                                        onTap: _saveProgressNote,
                                        borderRadius: BorderRadius.circular(16),
                                        child: Container(
                                          height: 52,
                                          decoration: BoxDecoration(
                                            color: const Color(0xFF1A73E8),
                                            borderRadius:
                                                BorderRadius.circular(16),
                                            boxShadow: [
                                              BoxShadow(
                                                color: const Color(0xFF1A73E8)
                                                    .withValues(alpha: 0.3),
                                                blurRadius: 10,
                                                offset: const Offset(0, 4),
                                              ),
                                            ],
                                          ),
                                          alignment: Alignment.center,
                                          child: const Text(
                                            'Save Progress Note',
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 16,
                                              fontWeight: FontWeight.bold,
                                              letterSpacing: 0.5,
                                            ),
                                          ),
                                        ),
                                      ),
                                const SizedBox(height: 20),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

// Simple widget to show live duration since start time
class _LiveTimer extends StatefulWidget {
  final DateTime startTime;
  final TextStyle? style;
  const _LiveTimer({required this.startTime, this.style});

  @override
  State<_LiveTimer> createState() => _LiveTimerState();
}

class _LiveTimerState extends State<_LiveTimer> {
  late Timer _timer;
  String _formattedDuration = '00:00:00';

  @override
  void initState() {
    super.initState();
    _updateTime();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _updateTime());
  }

  void _updateTime() {
    final now = DateTime.now().toUtc();
    final duration = now.difference(widget.startTime);
    final hours = duration.inHours.toString().padLeft(2, '0');
    final minutes = (duration.inMinutes % 60).toString().padLeft(2, '0');
    final seconds = (duration.inSeconds % 60).toString().padLeft(2, '0');
    if (mounted) {
      setState(() {
        _formattedDuration = '$hours:$minutes:$seconds';
      });
    }
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.style != null) {
      return Text(
        _formattedDuration,
        style: widget.style,
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFFE8F5E9), Color(0xFFC8E6C9)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: const Color(0xFFA5D6A7)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.access_time_rounded,
            size: 13,
            color: Color(0xFF2E7D32),
          ),
          const SizedBox(width: 5),
          Text(
            _formattedDuration,
            style: const TextStyle(
              color: Color(0xFF1B5E20),
              fontWeight: FontWeight.w700,
              fontFamily: 'monospace',
              fontSize: 13,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }
}

import 'dart:async';
import 'dart:math';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geocoding/geocoding.dart';
import '../main.dart';
import 'package:nurse_tracking_app/models/employee.dart';
import 'package:nurse_tracking_app/models/shift.dart';
import 'package:nurse_tracking_app/models/client.dart';
import 'package:nurse_tracking_app/models/task_model.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:nurse_tracking_app/services/session.dart';
import '../services/app_toast_service.dart';
import 'package:nurse_tracking_app/services/directions_service.dart';
import '../constants/tables.dart';
import 'package:timezone/timezone.dart' as tz;

// ---------------------------------------------------------------------------
// Status normalization — single source of truth for shift status strings.
// Replaces scattered string matching that was prone to misspellings.
// ---------------------------------------------------------------------------
const Set<String> _kActiveStatuses = {
  'clocked in',
  'clocked_in',
  'active',
  'in_progress',
};

const Set<String> _kClosedStatuses = {
  'clocked out',
  'clocked_out',
  'completed',
  'ended',
  'cancelled',
  'canceled',
  'deleted',
};

bool _statusIsActive(String? status) {
  if (status == null) return false;
  return _kActiveStatuses.contains(status.toLowerCase().trim());
}

bool _statusIsClosed(String? status) {
  if (status == null) return false;
  return _kClosedStatuses.contains(status.toLowerCase().trim());
}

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
  StreamSubscription<Position>? _positionSubscription;
  Timer? _gpsFallbackTimer;
  Timer? _geofenceTimer;
  bool _gotFirstFix = false;

  // New Multi-Shift state model
  Shift? _activeParentShift;
  Shift? _activeChildShift;
  Shift? _selectedChildShift;
  Shift? _activeStandaloneShift;

  String? _parentLogId;
  String? _childLogId;
  String? _standaloneLogId;

  DateTime? _parentClockInUtc;
  DateTime? _childClockInUtc;
  DateTime? _standaloneClockInUtc;

  // Reentrancy guard for load operations
  bool _loadInFlight = false;

  // UI: collapsible section state (default minimized)
  bool _clientDetailsExpanded = false;
  bool _shiftTasksExpanded = false;
  bool _progressNoteExpanded = false;

  /// Pure state reset (no setState) — caller is responsible for setState.
  void _resetSessionStateData() {
    _activeParentShift = null;
    _activeChildShift = null;
    _activeStandaloneShift = null;
    _selectedChildShift = null;
    _parentLogId = null;
    _childLogId = null;
    _standaloneLogId = null;
    _parentClockInUtc = null;
    _childClockInUtc = null;
    _standaloneClockInUtc = null;
    _sentEndReminder = false;
    _sentGeofenceAlert = false;
    _outsideGeofenceSeconds = 0;
  }

  // Helper to determine if a shift is active based on authoritative server status
  bool _isShiftActuallyClockedIn(Shift? shift, String? logId) {
    if (shift == null) return false;
    if (_statusIsActive(shift.shiftStatus)) return true;
    if (_statusIsClosed(shift.shiftStatus)) return false;
    return false; // Never trust logId alone if status is unknown/unrecognized
  }

  bool _isShiftClosed(String? status) => _statusIsClosed(status);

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

  Shift? get _activeShift {
    if (_isChildClockedIn) return _activeChildShift;
    if (_selectedChildShift != null) return _selectedChildShift;
    return _activeStandaloneShift ?? _activeParentShift;
  }

  Shift? get _workTargetShift {
    if (_selectedChildShift != null) return _selectedChildShift;
    if (_isChildClockedIn && _activeChildShift != null) {
      return _activeChildShift;
    }
    if (_activeStandaloneShift != null) return _activeStandaloneShift;
    return null;
  }

  Shift? get _taskShift {
    if (_isChildClockedIn) return _activeChildShift;
    if (_isStandaloneClockedIn) return _activeStandaloneShift;
    return _selectedChildShift;
  }

  Shift? get _authoritativeTaskShift {
    if (_isChildClockedIn) return _activeChildShift;
    if (_isStandaloneClockedIn) return _activeStandaloneShift;
    return null;
  }

  Client? _activeClient;
  bool _loadingActiveShift = false;
  List<Shift> _todayShifts = [];

  bool _isInsideGeofenceOf(Client? client) {
    if (_currentPosition == null || client == null) return false;
    final lat = client.latitude;
    final lng = client.longitude;
    if (lat == null || lng == null) return false;
    final dist = _calculateDistance(
        _currentPosition!.latitude, _currentPosition!.longitude, lat, lng);
    return dist <= _geofenceRadius;
  }

  bool _isAnotherChildActive(int shiftId) {
    return _isChildClockedIn && _activeChildShift?.shiftId != shiftId;
  }

  // Task state
  List<Task> _tasks = [];
  bool _loadingTasks = false;
  StreamSubscription? _tasksRealtimeSubscription;
  StreamSubscription? _shiftRealtimeSubscription;

  // Guard flags: prevent concurrent clock transitions
  // (Auto clock-in has been removed; only manual + auto-clock-out remain.)
  bool _isManualClockingIn = false;
  bool _isManualClockingOut = false;
  bool _isAutoClockingOut = false;
  bool _sessionRestoreInFlight = false;

  // Route state
  String? _routeDistance;
  String? _routeDuration;
  int? _subscribedShiftId;
  LatLng? _lastRouteOrigin;
  LatLng? _lastRouteDestination;
  DateTime? _lastRouteFetchTime;
  final TextEditingController _progressNoteController = TextEditingController();
  bool _isSavingNote = false;
  int _outsideGeofenceCount = 0;

  // Phase 2A: Notification Tracking
  bool _sentEndReminder = false;
  bool _sentGeofenceAlert = false;
  int _outsideGeofenceSeconds = 0;

  static const double _clockInMaxDistanceM = 200.0;
  static const double _geofenceRadius = 50.0;

  @override
  void initState() {
    super.initState();
    _initializeApp();
  }

  Future<void> _initializeApp() async {
    await _loadActiveShift();
    await _requestLocationPermission();
    _setupMapMarkersAndCircles();
  }

  /// Parse a timestamp coming from Supabase and force UTC.
  /// timestamptz comes back with offset, but some columns may not — always normalize.
  DateTime _parseUtc(dynamic raw) {
    if (raw == null) return DateTime.now().toUtc();
    return DateTime.parse(raw.toString()).toUtc();
  }

  /// Compute the distance in km from the employee's current GPS position to the
  /// given shift's client. Uses Google Routes API for the route distance
  /// (primary value). Falls back to straight-line distance if the Routes call
  /// fails or times out. Returns null when either GPS or client coords are
  /// unavailable. This value is written to time_logs.clock_in_distance_km /
  /// clock_out_distance_km at each clock action.
  Future<double?> _computeDistanceToClientKm(Shift? shift) async {
    if (_currentPosition == null) return null;
    final client = shift?.client ?? _activeClient;
    final clientLat = client?.latitude;
    final clientLng = client?.longitude;
    if (clientLat == null || clientLng == null) return null;

    final origin =
        LatLng(_currentPosition!.latitude, _currentPosition!.longitude);
    final destination = LatLng(clientLat, clientLng);

    // Pre-compute straight-line as a deterministic fallback.
    final straightMeters = _calculateDistance(
        origin.latitude, origin.longitude, clientLat, clientLng);
    final straightKm = straightMeters / 1000.0;

    // Primary: Google Routes API.
    try {
      final result = await DirectionsService()
          .getDirections(origin: origin, destination: destination)
          .timeout(const Duration(seconds: 6));
      if (result != null) {
        final routeKm = _parseDistanceString(result.distance);
        if (routeKm != null) {
          return double.parse(routeKm.toStringAsFixed(2));
        }
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('⚠️ Routes API failed for clock distance — '
            'falling back to straight-line: $e');
      }
    }

    return double.parse(straightKm.toStringAsFixed(2));
  }

  Future<void> _checkActiveClockInStatus() async {
    if (_sessionRestoreInFlight) {
      debugPrint('⏭ _checkActiveClockInStatus skipped — already in flight');
      return;
    }
    _sessionRestoreInFlight = true;
    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) return;

      final logsResponse = await supabase.from('time_logs').select('''
            *,
            shift:shift(*, client:client_final!fk_shift_client(*))
          ''').eq('emp_id', empId).filter('clock_out_time', 'is', null);

      if (logsResponse.isNotEmpty) {
        final List<Map<String, dynamic>> logs =
            List<Map<String, dynamic>>.from(logsResponse);

        for (final log in logs) {
          if (log['shift'] == null) continue;

          final shiftData = Map<String, dynamic>.from(log['shift']);

          // If client wasn't fetched in nested join, fetch separately.
          if (shiftData['client'] == null && shiftData['client_id'] != null) {
            final clientResponse =
                await supabase.from('client_final').select('''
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

          if (_isShiftClosed(shift.shiftStatus)) {
            if (kDebugMode) {
              debugPrint(
                  'Skipping stale closed session restore: ${shift.shiftId}');
            }
            // Close the orphaned time_logs row — shift is closed on server
            // but the app never got to stamp clock_out_time.
            final orphanLogId = log['id'].toString();
            try {
              await supabase
                  .from('time_logs')
                  .update({
                    'clock_out_time': DateTime.now().toUtc().toIso8601String(),
                    'updated_at': DateTime.now().toUtc().toIso8601String(),
                  })
                  .eq('id', orphanLogId)
                  .filter('clock_out_time', 'is', null);
              if (kDebugMode) {
                debugPrint(
                    '🧹 Closed orphaned time_log $orphanLogId for shift ${shift.shiftId}');
              }
            } catch (e) {
              debugPrint('⚠️ Failed to close orphaned time_log: $e');
            }
            continue;
          }
          final logId = log['id'].toString();
          final clockInUtc = _parseUtc(log['clock_in_time']);

          if (!mounted) return;
          setState(() {
            if (shift.isStandalone) {
              _activeStandaloneShift = shift;
              _standaloneLogId = logId;
              _standaloneClockInUtc = clockInUtc;
            } else if (shift.isBlockChild) {
              _activeChildShift = shift;
              _selectedChildShift = shift;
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

      if (kDebugMode) {
        debugPrint(
            'Restored active sessions: Parent=${_activeParentShift?.shiftId}, Child=${_activeChildShift?.shiftId}, Standalone=${_activeStandaloneShift?.shiftId}');
        debugPrint('Final _isClockedIn status: $_isClockedIn');
      }
    } catch (e) {
      debugPrint('Restore session error: $e');
    } finally {
      _sessionRestoreInFlight = false;
    }
  }

  @override
  void dispose() {
    _gpsFallbackTimer?.cancel();
    _geofenceTimer?.cancel();
    _positionSubscription?.cancel();
    _tasksRealtimeSubscription?.cancel();
    _shiftRealtimeSubscription?.cancel();
    _mapController?.dispose();
    _progressNoteController.dispose();
    super.dispose();
  }

  Future<List<Shift>> fetchTodayShifts(int empId) async {
    try {
      // Shifts are scheduled in Canada/Eastern time.
      // Using device local time (e.g. IST when testing from Chennai) causes
      // the wrong date to be used and shifts appear on the wrong day.
      final toronto = tz.getLocation('America/Toronto');
      final nowToronto = tz.TZDateTime.now(toronto);
      final todayStr =
          '${nowToronto.year}-${nowToronto.month.toString().padLeft(2, '0')}-${nowToronto.day.toString().padLeft(2, '0')}';

      debugPrint('🗓 fetchTodayShifts: todayStr (Canada) = $todayStr');

      final activeParentId = _activeParentShift?.shiftId;
      var query = supabase
          .from('shift')
          .select('*, client:client_final!fk_shift_client(*)');

      query = query.eq('emp_id', empId);

      if (activeParentId != null) {
        query = query.or(
            'date.eq.$todayStr,shift_id.eq.$activeParentId,parent_block_id.eq.$activeParentId');
      } else {
        query = query.eq('date', todayStr);
      }

      final response = await query
          .filter('shift_status', 'in',
              '("Scheduled","Assigned","Accepted","Clocked in","Clocked out","active","in_progress","clocked_in","clocked_out","Completed","Ended","completed","ended")')
          .order('shift_start_time', ascending: true);

      if (response.isEmpty) return [];

      return (response as List).map((s) => Shift.fromJson(s)).toList();
    } catch (e) {
      debugPrint('❌ Error fetching shifts in TimeTrackingPage: $e');

      if (e.toString().contains('SocketException') ||
          e.toString().contains('Failed host lookup') ||
          e.toString().contains('ClientException')) {
        if (mounted) {
          _showSnackBar('No internet connection. Please check your network.',
              isError: true);
        }
      }

      return [];
    }
  }

  Future<void> _loadActiveShift() async {
    // Reentrancy guard: don't run multiple loads in parallel
    if (_loadInFlight) {
      if (kDebugMode) {
        debugPrint('⏭ _loadActiveShift skipped — already in flight');
      }
      return;
    }
    _loadInFlight = true;

    if (mounted) {
      setState(() => _loadingActiveShift = true);
    }

    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) return;

      // 1. PRIMARY RESTORE: open time_logs are the authoritative session record.
      await _checkActiveClockInStatus();

      final hasRestoredFromLogs = _activeParentShift != null ||
          _activeChildShift != null ||
          _activeStandaloneShift != null;

      // 2. FALLBACK RESTORE: only call RPC if time_logs didn't restore anything.
      //    This prevents double-write conflicts and missing logId/clockInUtc state.
      if (!hasRestoredFromLogs) {
        try {
          final rpcResponse = await supabase
              .rpc('get_active_shift', params: {'p_emp_id': empId});
          Shift? activeRpcShift;
          if (rpcResponse != null &&
              rpcResponse is List &&
              rpcResponse.isNotEmpty) {
            activeRpcShift = Shift.fromJson(rpcResponse.first);
          } else if (rpcResponse is Map) {
            activeRpcShift =
                Shift.fromJson(rpcResponse as Map<String, dynamic>);
          }

          if (activeRpcShift != null &&
              !_isShiftClosed(activeRpcShift.shiftStatus)) {
            if (kDebugMode) {
              debugPrint(
                  '🔥 Fallback RPC restore: shift_id=${activeRpcShift.shiftId}');
            }
            // RPC says shift is active but we have no time_logs row.
            // This is a data inconsistency — recover the logId from time_logs by shift_id.
            final recoverLog = await supabase
                .from('time_logs')
                .select('id, clock_in_time')
                .eq('emp_id', empId)
                .eq('shift_id', activeRpcShift.shiftId)
                .filter('clock_out_time', 'is', null)
                .maybeSingle();

            if (mounted) {
              setState(() {
                final logId = recoverLog?['id']?.toString();
                final clockInUtc = recoverLog != null
                    ? _parseUtc(recoverLog['clock_in_time'])
                    : null;

                if (activeRpcShift!.isStandalone) {
                  _activeStandaloneShift = activeRpcShift;
                  _standaloneLogId = logId;
                  _standaloneClockInUtc = clockInUtc;
                } else if (activeRpcShift.isBlockChild) {
                  _activeChildShift = activeRpcShift;
                  _selectedChildShift = activeRpcShift;
                  _childLogId = logId;
                  _childClockInUtc = clockInUtc;
                } else if (activeRpcShift.isBlock) {
                  _activeParentShift = activeRpcShift;
                  _parentLogId = logId;
                  _parentClockInUtc = clockInUtc;
                }
              });
            }
          }
        } catch (rpcErr) {
          if (kDebugMode) {
            debugPrint('⚠️ get_active_shift RPC failed (non-fatal): $rpcErr');
          }
        }
      }

      // 3. LOAD: today's full schedule
      _todayShifts = await fetchTodayShifts(empId);

      // 4. RESOLVE: handle selections, defaults, stale state cleanup
      await _resolveActiveSelections();

      // 5. BIND
      await _loadClientAndTasksForActiveShift();
    } catch (e) {
      debugPrint('❌ Error loading shifts: $e');
    } finally {
      _loadInFlight = false;
      if (mounted) {
        setState(() => _loadingActiveShift = false);
      }
    }
  }

  Future<void> _resolveActiveSelections() async {
    // Single cleanup point — clear any stale closed shift slot
    if (_activeChildShift != null &&
        _isShiftClosed(_activeChildShift?.shiftStatus)) {
      _activeChildShift = null;
      _selectedChildShift = null;
      _childLogId = null;
      _childClockInUtc = null;
    }
    if (_activeParentShift != null &&
        _isShiftClosed(_activeParentShift?.shiftStatus)) {
      _activeParentShift = null;
      _parentLogId = null;
      _parentClockInUtc = null;
    }
    if (_activeStandaloneShift != null &&
        _isShiftClosed(_activeStandaloneShift?.shiftStatus)) {
      _activeStandaloneShift = null;
      _standaloneLogId = null;
      _standaloneClockInUtc = null;
    }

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
          } else if (selected.isBlockParent) {
            _activeParentShift = selected;
          } else if (selected.isBlockChild) {
            _selectedChildShift = selected;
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

    if (_activeShift == null && _todayShifts.isNotEmpty) {
      final topLevelShifts = _todayShifts
          .where((s) => s.isBlockParent && !_isShiftClosed(s.shiftStatus))
          .toList();
      if (topLevelShifts.isNotEmpty) {
        _activeParentShift = topLevelShifts.first;
      }
    }
  }

  Future<void> _loadClientAndTasksForActiveShift() async {
    final shift = _workTargetShift;
    if (shift == null) {
      if (mounted) {
        setState(() {
          _activeClient = null;
        });
      }
      return;
    }

    try {
      Client? client = shift.client;
      if (client == null && shift.clientId != null) {
        final clientResponse = await supabase.from(Tables.client).select('''
*,
care_plans!care_plans_client_id_fkey(
  *,
  care_plan_tasks!care_plan_tasks_care_plan_id_fkey(*)
)
''').eq('id', shift.clientId!).maybeSingle();
        if (clientResponse != null) {
          client = Client.fromJson(clientResponse);
        }
      }

      if (client != null &&
          client.latitude != null &&
          client.longitude != null) {
        _setupMapMarkersAndCircles();
      }

      if (!mounted) return;
      setState(() {
        _activeClient = client;
      });
      _setupMapMarkersAndCircles();

      if (_currentPosition != null && client != null) {
        _updateRouteToClient();
        _checkGeofenceEntry(_currentPosition!);
      }

      _loadTasks();

      if (_subscribedShiftId != shift.shiftId) {
        if (kDebugMode) {
          debugPrint(
              '🔗 Initializing Realtime Subscriptions for shift ${shift.shiftId}');
        }

        final tShift = _taskShift;
        if (tShift != null) {
          _tasksRealtimeSubscription?.cancel();
          _tasksRealtimeSubscription = supabase
              .from('shift_task_log')
              .stream(primaryKey: ['shift_id', 'order_index'])
              .eq('shift_id', tShift.shiftId)
              .listen((_) => _loadTasks());
        }

        _shiftRealtimeSubscription?.cancel();
        _shiftRealtimeSubscription = supabase
            .from('shift')
            .stream(primaryKey: ['shift_id'])
            .eq('shift_id', shift.shiftId)
            .skip(1)
            .listen((data) {
              if (!mounted || data.isEmpty) return;

              final updatedShift = Shift.fromJson(data.first);

              setState(() {
                if (updatedShift.isStandalone) {
                  _activeStandaloneShift = updatedShift;
                } else if (updatedShift.isBlockChild) {
                  _activeChildShift = updatedShift;
                  _selectedChildShift = updatedShift;
                } else if (updatedShift.isBlock) {
                  _activeParentShift = updatedShift;
                }
              });
            });

        _subscribedShiftId = shift.shiftId;
      }
    } catch (e) {
      debugPrint('❌ Error loading active shift specifics: $e');
    }
  }

  Future<void> _requestLocationPermission() async {
    LocationPermission permission = await Geolocator.checkPermission();

    if (permission == LocationPermission.denied) {
      final userAcceptedDisclosure = await _showLocationDisclosureDialog();
      if (!userAcceptedDisclosure) {
        _showSnackBar('Location access is required to use this feature.',
            isError: true);
        return;
      }
      permission = await Geolocator.requestPermission();
    }

    if (permission == LocationPermission.denied) {
      _showSnackBar('Location permission denied', isError: true);
      return;
    }

    if (permission == LocationPermission.deniedForever) {
      _showSnackBar(
          'Location permission denied forever. Please enable in settings.',
          isError: true);
      return;
    }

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
                  backgroundColor: const Color(0xFF1A73E8),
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
    try {
      final lastKnown = await Geolocator.getLastKnownPosition();
      if (lastKnown != null && mounted && _currentPosition == null) {
        setState(() {
          _currentPosition = lastKnown;
          _updateMapMarkers(lastKnown);
        });
      }
    } catch (e) {
      debugPrint('❌ Error fetching last known location: $e');
    }

    _initLocationStream(LocationAccuracy.high);

    _geofenceTimer?.cancel();
    _geofenceTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!mounted) return;
      if (_currentPosition != null && _isClockedIn) {
        _checkGeofenceEntry(_currentPosition!);
      }
    });

    // Cancelable fallback timer. Skip entirely if we already have a fix.
    _gpsFallbackTimer?.cancel();
    _gpsFallbackTimer = Timer(const Duration(seconds: 8), () {
      if (!mounted) return;
      if (_gotFirstFix) return;
      if (kDebugMode) {
        debugPrint(
            '⏳ GPS: No high-accuracy fix after 8s. Falling back to medium.');
      }
      _initLocationStream(LocationAccuracy.medium);
    });
  }

  void _initLocationStream(LocationAccuracy accuracy) {
    _positionSubscription?.cancel();

    final locationSettings = AndroidSettings(
      accuracy: accuracy,
      distanceFilter: 0, // fire on interval even when stationary
      intervalDuration: const Duration(seconds: 5),
    );

    _positionSubscription = Geolocator.getPositionStream(
      locationSettings: locationSettings,
    ).listen(
      (Position position) async {
        if (!mounted) return;

        _gotFirstFix = true;

        double distanceMoved = 0.0;
        if (_currentPosition != null) {
          distanceMoved = Geolocator.distanceBetween(
            _currentPosition!.latitude,
            _currentPosition!.longitude,
            position.latitude,
            position.longitude,
          );
        }

        _currentPosition = position;

        bool skipUIUpdate = distanceMoved < 2.0 && _hasCenteredOnUser;
        if (!skipUIUpdate) {
          if (!mounted) return;
          setState(() {
            _updateMapMarkers(position);
            if (!_hasCenteredOnUser && _mapController != null) {
              _mapController!.animateCamera(
                CameraUpdate.newLatLngZoom(
                  LatLng(position.latitude, position.longitude),
                  16,
                ),
              );
              _hasCenteredOnUser = true;
            }
          });

          if (_activeClient != null) {
            _updateRouteToClient();
          }
        }

        await _checkGeofenceEntry(position);
        _checkShiftReminders();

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

  /// Returns the shift in today's schedule whose client matches the geofence
  /// the user is currently standing inside, or null.
  Shift? _resolveShiftForGeofence(Position position) {
    // Priority 1: any clocked-in shift's client — we're verifying we're still inside.
    final activeClockedShift = _isChildClockedIn
        ? _activeChildShift
        : _isStandaloneClockedIn
            ? _activeStandaloneShift
            : _isParentClockedIn
                ? _activeParentShift
                : null;
    if (activeClockedShift?.client != null &&
        _isInsideGeofenceOf(activeClockedShift!.client)) {
      return activeClockedShift;
    }

    // Priority 2: explicitly selected child (when payroll is active)
    if (_selectedChildShift?.client != null &&
        _isInsideGeofenceOf(_selectedChildShift!.client)) {
      return _selectedChildShift;
    }

    // Priority 3: any standalone or child shift in today's schedule whose
    // client geofence we're inside (and which is not closed).
    for (final s in _todayShifts) {
      if (_isShiftClosed(s.shiftStatus)) continue;
      if (!s.isStandalone && !s.isBlockChild) continue;
      if (s.client == null) continue;
      if (_isInsideGeofenceOf(s.client)) return s;
    }
    return null;
  }

  Future<void> _checkGeofenceEntry(Position position) async {
    debugPrint('📍 Geofence check running');
    debugPrint('ACTIVE CHILD CLIENT = ${_activeChildShift?.client?.fullName}');
    // NOTE: Auto clock-in has been removed. This method now only handles
    // geofence-exit detection for auto clock-out and notification timers.
    final matchedShift = _resolveShiftForGeofence(position);
    debugPrint('MATCHED SHIFT = ${matchedShift?.shiftId}');

    if (matchedShift != null) {
      // Inside a known geofence — reset exit counters.
      _outsideGeofenceCount = 0;
      return;
    }

    // Outside all known geofences
    if (!_isClockedIn) return;

    // Use the currently clocked-in shift's client as the reference for exit-buffer
    final clockedInShift = _isChildClockedIn
        ? _activeChildShift
        : _isStandaloneClockedIn
            ? _activeStandaloneShift
            : _activeParentShift;

    final targetLat = clockedInShift?.client?.latitude;
    final targetLng = clockedInShift?.client?.longitude;

    debugPrint('CLIENT LOCATION: $targetLat, $targetLng');
    debugPrint('USER LOCATION: ${position.latitude}, ${position.longitude}');

    // If the clocked-in shift has no client coordinates (e.g. a parent/payroll-block
    // shift), we cannot determine whether the FLW has left a geofence.
    // Reset the counter and return — never auto clock-out a shift whose client
    // location is unknown.
    if (targetLat == null || targetLng == null) {
      debugPrint(
          '⚠️ Clocked-in shift has no client coords — skipping geofence exit check');
      _outsideGeofenceCount = 0;
      return;
    }

    bool confirmedOutside = true;
    final dist = _calculateDistance(
        position.latitude, position.longitude, targetLat, targetLng);
    debugPrint('DISTANCE FROM CLIENT = $dist m');
    if (dist <= _geofenceRadius + 5) confirmedOutside = false;

    debugPrint('OUTSIDE COUNT BEFORE = $_outsideGeofenceCount');

    if (confirmedOutside) {
      _outsideGeofenceCount++;
      debugPrint('OUTSIDE COUNT AFTER = $_outsideGeofenceCount');
      if (_outsideGeofenceCount >= 6) {
        debugPrint('AUTO CLOCK OUT FIRING');
        await _autoClockOut(position);
      }
    } else {
      _outsideGeofenceCount = 0;
    }

    if (confirmedOutside && _isChildClockedIn && !_allTasksCompleted) {
      _outsideGeofenceSeconds += 5;
      if (_outsideGeofenceSeconds >= 30 && !_sentGeofenceAlert) {
        _sentGeofenceAlert = true;
        final clientName = clockedInShift?.client?.fullName ?? 'Client';
        sendLocalNotification(
          id: 1002,
          title: 'Tasks pending – $clientName',
          body: 'Complete or skip all tasks before ending this visit.',
        );
      }
    } else {
      if (!confirmedOutside || _allTasksCompleted) {
        _sentGeofenceAlert = false;
        _outsideGeofenceSeconds = 0;
      }
    }
  }

  void _checkShiftReminders() {
    if (!_isChildClockedIn || _activeChildShift == null || _sentEndReminder) {
      return;
    }
    if (_allTasksCompleted) return;

    final endTimeStr = _activeChildShift!.shiftEndTime;
    if (endTimeStr == null) return;

    final endTime = DateTime.tryParse(endTimeStr);
    if (endTime == null) return;

    final now = DateTime.now();
    final remainingMinutes = endTime.difference(now).inMinutes;

    if (remainingMinutes <= 10 && remainingMinutes > 0) {
      _sentEndReminder = true;
      final clientName = _activeChildShift!.clientName ?? 'Client';
      sendLocalNotification(
        id: 1001,
        title: 'Visit ending soon',
        body:
            'Only $remainingMinutes minutes left for $clientName. Wrap up remaining tasks.',
      );
    }
  }

  Future<void> _updateRouteToClient() async {
    final destinationLat = _activeClient?.latitude;
    final destinationLng = _activeClient?.longitude;

    if (destinationLat == null || destinationLng == null) return;
    if (_currentPosition == null) return;

    final origin =
        LatLng(_currentPosition!.latitude, _currentPosition!.longitude);
    final destination = LatLng(destinationLat, destinationLng);
    final now = DateTime.now();

    if (_lastRouteOrigin != null &&
        _lastRouteDestination != null &&
        _lastRouteFetchTime != null &&
        now.difference(_lastRouteFetchTime!).inSeconds < 60 &&
        _lastRouteOrigin!.latitude == origin.latitude &&
        _lastRouteOrigin!.longitude == origin.longitude &&
        _lastRouteDestination!.latitude == destination.latitude &&
        _lastRouteDestination!.longitude == destination.longitude) {
      return;
    }

    try {
      _lastRouteOrigin = origin;
      _lastRouteDestination = destination;
      _lastRouteFetchTime = now;

      final directionsService = DirectionsService();
      final result = await directionsService.getDirections(
        origin: origin,
        destination: destination,
      );

      if (result != null) {
        final points = _decodePolyline(result.polylineEncoded);

        if (!mounted) return;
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

        if (_mapController != null && points.isNotEmpty) {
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
      debugPrint('❌ ROUTE API ERROR: $e');
    }
  }

  Future<void> _launchExternalMaps() async {
    if (_activeClient == null) return;

    final clientLat = _activeClient?.latitude;
    final clientLng = _activeClient?.longitude;
    String url;

    if (clientLat != null && clientLng != null) {
      url =
          'https://www.google.com/maps/dir/?api=1&destination=$clientLat,$clientLng';
    } else if (_activeClient!.fullAddress.isNotEmpty) {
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

  Future<void> _finalizeShiftTasks(int shiftId, int empId) async {
    // After the dedup refactor, _upsertShiftTaskLog already writes shift_tasks
    // on every toggle. This pass only ensures rows exist for tasks that were
    // never interacted with (still showing default `pending`).
    if (_tasks.isEmpty) return;

    try {
      final nowUtc = DateTime.now().toUtc().toIso8601String();

      for (final task in _tasks) {
        final finalStatus =
            task.shiftTaskLogStatus ?? (task.status ? 'done' : 'pending');

        // If task was already synced via _upsertShiftTaskLog, skip the write
        // unless its status is materially different from what we'd write now.
        if (task.shiftTaskLogStatus != null) continue;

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
    } catch (e) {
      debugPrint('⚠️ _finalizeShiftTasks error (non-fatal): $e');
      _showSnackBar('Some tasks may not have synced. Check connection.',
          isError: true);
    }
  }

  Future<void> _autoClockOut(Position position) async {
    _outsideGeofenceCount = 0;
    if (!_isClockedIn) return;

    if (_isAutoClockingOut || _isManualClockingOut || _isManualClockingIn) {
      return;
    }
    _isAutoClockingOut = true;

    try {
      if (_isChildClockedIn) {
        await _manualClockOut(targetShift: _activeChildShift);
        return;
      }
      if (_isStandaloneClockedIn) {
        await _manualClockOut(targetShift: _activeStandaloneShift);
        return;
      }
      // NOTE: Parent-only (payroll block) shifts are intentionally NOT auto
      // clocked out. The parent shift covers the whole workday and has no
      // single client geofence. Only the FLW can end the payroll day manually.
    } finally {
      _isAutoClockingOut = false;
    }
  }

  void _setupMapMarkersAndCircles() {
    _markers.clear();
    _circles.clear();

    if (_activeClient != null) {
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

        _circles.add(
          Circle(
            circleId: const CircleId('patient_geofence'),
            center: LatLng(clientLat, clientLng),
            radius: _geofenceRadius,
            strokeWidth: 3,
            strokeColor: Colors.green,
            fillColor: Colors.green.withValues(alpha: 0.15),
          ),
        );
      }
    }
  }

  void _updateMapMarkers(Position position) {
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
    final shift = _taskShift;
    if (shift == null) return;

    if (shift.isBlock && !shift.isBlockChild) {
      if (mounted) setState(() => _tasks = []);
      return;
    }

    if (_loadingTasks) return;

    // Clear stale tasks before loading fresh ones
    if (mounted) setState(() => _tasks = []);

    if (mounted) setState(() => _loadingTasks = true);
    try {
      List<Task> initialTasks = [];

      if (shift.taskId != null && shift.taskId!.contains(',')) {
        initialTasks =
            Task.fromCommaSeparated(shift.taskId, shiftId: shift.shiftId);
        // AFTER
      } else if (_activeClient?.carePlans != null &&
          _activeClient!.carePlans!.isNotEmpty &&
          _activeClient!.carePlans!.any((p) => p.tasks.isNotEmpty)) {
        final activePlans = _activeClient!.carePlans!
            .where((p) => p.status?.toLowerCase() == 'active')
            .toList();
        final plansToUse = activePlans.isNotEmpty
            ? activePlans
            : [_activeClient!.carePlans!.first];
        for (var plan in plansToUse) {
          for (var t in plan.tasks) {
            // AFTER
            initialTasks.add(Task(
              taskId: t.taskId,
              shiftId: shift.shiftId,
              details: t.taskName,
              category: t.category,
              instructions: t.instructions,
              status: false,
              isFromClient: true,
            ));
          }
        }
      } else if (shift.clientId != null) {
        try {
          final clientResponse = await supabase.from(Tables.client).select('''
*,
care_plans!care_plans_client_id_fkey(
  *,
  care_plan_tasks!care_plan_tasks_care_plan_id_fkey(*)
)
''').eq('id', shift.clientId!).maybeSingle();

          if (clientResponse != null) {
            final tempClient = Client.fromJson(clientResponse);
            // AFTER
            if (tempClient.carePlans != null &&
                tempClient.carePlans!.isNotEmpty) {
              final activePlans = tempClient.carePlans!
                  .where((p) => p.status?.toLowerCase() == 'active')
                  .toList();
              final plansToUse = activePlans.isNotEmpty
                  ? activePlans
                  : [tempClient.carePlans!.first];
              for (var plan in plansToUse) {
                for (var t in plan.tasks) {
                  initialTasks.add(Task(
                    taskId: t.taskId,
                    shiftId: shift.shiftId,
                    details: t.taskName,
                    category: t.category,
                    instructions: t.instructions,
                    status: false,
                    isFromClient: true,
                  ));
                }
              }
            } else if (clientResponse['tasks'] != null) {
              initialTasks = Task.fromClientTasksJson(clientResponse['tasks'],
                  shiftId: shift.shiftId);
            }
          }
        } catch (_) {}
      }

      final liveTasksResponse = await supabase
          .from('tasks')
          .select('*')
          .eq('shift_id', shift.shiftId);

      final liveTasks =
          liveTasksResponse.map<Task>((e) => Task.fromJson(e)).toList();

      List<Task> finalTasks = [];

      if (initialTasks.isNotEmpty) {
        for (int i = 0; i < initialTasks.length; i++) {
          final template = initialTasks[i];
          try {
            final match =
                liveTasks.firstWhere((lt) => lt.details == template.details);
            // Preserve category and instructions from care plan template
            finalTasks.add(match.copyWith(
              category: template.category,
              instructions: template.instructions,
            ));
          } catch (_) {
            finalTasks.add(template);
          }
        }
      } else if (liveTasks.isNotEmpty) {
        finalTasks = liveTasks;
      } else if (liveTasks.isEmpty && shift.taskId != null) {
        final fallbackResponse = await supabase
            .from('tasks')
            .select('*')
            .eq('task_code', shift.taskId!);
        if (fallbackResponse.isNotEmpty) {
          finalTasks =
              fallbackResponse.map<Task>((e) => Task.fromJson(e)).toList();
        }
      }

      final logsResponse = await supabase
          .from('shift_task_log')
          .select('*')
          .eq('shift_id', shift.shiftId);
      final logs = logsResponse as List;

      for (int i = 0; i < finalTasks.length; i++) {
        final task = finalTasks[i];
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

      final shift = _taskShift;
      if (shift == null) return;

      final clientId = shift.clientId ?? _activeClient?.id ?? 0;
      final nowUtc = DateTime.now().toUtc().toIso8601String();

      await supabase.from('shift_task_log').upsert({
        'shift_id': shift.shiftId,
        'order_index': orderIndex,
        if (taskId != null) 'task_id': taskId,
        'emp_id': empId,
        'client_id': clientId,
        'status': status,
        'skip_reason': skipReason,
        'completed_at': status == 'done' ? nowUtc : null,
      }, onConflict: 'shift_id, order_index').select();

      // Sync to shift_tasks (single writer for this row going forward)
      if (_tasks.length > orderIndex) {
        final taskDetails = _tasks[orderIndex].details ?? 'Task';
        final isCompleted = status == 'done';
        final isTemporary = _tasks[orderIndex].isLocal;

        final row = <String, dynamic>{
          'shift_id': shift.shiftId,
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
                .eq('shift_id', shift.shiftId)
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
          row.remove('task_id');
          final existing = await supabase
              .from('shift_tasks')
              .select('shift_task_id')
              .eq('shift_id', shift.shiftId)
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
      }
    } catch (e) {
      debugPrint('❌ Error upserting shift_task_log: $e');
      if (mounted) {
        _showSnackBar('Failed to update task log. Check connection.',
            isError: true);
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
    Task updatedTask = task.copyWith(
      status: false,
      shiftTaskLogStatus: 'skipped',
      skipReason: reason,
    );
    if (!mounted) return;
    setState(() {
      _tasks[index] = updatedTask;
    });

    try {
      int? realTaskId;
      if (task.isLocal) {
        final nowUtc = DateTime.now().toUtc().toIso8601String();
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

        if (!mounted) return;
        setState(() {
          _tasks[index] = updated;
        });
      } else {
        await supabase.from('tasks').update({
          'status': false,
          'task_completed': null,
        }).eq('task_id', task.taskId);
        realTaskId = task.taskId;
      }

      await _upsertShiftTaskLog(index, realTaskId, 'skipped',
          skipReason: reason);
    } catch (e) {
      debugPrint('❌ Error skipping task: $e');
      _showSnackBar('Failed to skip. Check connection.', isError: true);
      if (!mounted) return;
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

    Task updatedTask = task.copyWith(
      status: value,
      shiftTaskLogStatus: newStatus,
      skipReason: null,
    );

    if (!mounted) return;
    setState(() {
      _tasks[index] = updatedTask;
    });

    try {
      final nowUtc = DateTime.now().toUtc().toIso8601String();
      int? realTaskId;

      if (task.isLocal) {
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

        if (!mounted) return;
        setState(() {
          _tasks[index] = updated;
        });
      } else {
        await supabase.from('tasks').update({
          'status': value,
          'task_completed': value ? nowUtc : null,
        }).eq('task_id', task.taskId);
        realTaskId = task.taskId;
      }

      await _upsertShiftTaskLog(index, realTaskId, newStatus);
    } catch (e) {
      debugPrint('❌ Error syncing task: $e');
      _showSnackBar('Task did not sync. Check connection.', isError: true);
      if (!mounted) return;
      setState(() {
        _tasks[index] = task;
      });
    }
  }

  /// Whether all tasks are completed (or skipped) for the authoritative shift.
  /// Still computed for notification/reminder logic, but no longer gates clock-out.
  bool get _allTasksCompleted {
    final authShift = _authoritativeTaskShift;
    if (authShift == null) return true; // No active work → no gate

    // If _tasks belongs to a different shift than our authoritative work,
    // the data is stale. Block clock-out — the caller should call _loadTasks().
    if (_tasks.isNotEmpty && _tasks.first.shiftId != authShift.shiftId) {
      if (kDebugMode) {
        debugPrint(
            '⚠️ _allTasksCompleted: tasks context mismatch (have ${_tasks.first.shiftId}, need ${authShift.shiftId}).');
      }
      return false;
    }

    if (_tasks.isEmpty) return true;
    return _tasks.every((t) => t.status || t.shiftTaskLogStatus == 'skipped');
  }

  Future<void> _manualClockIn({Shift? targetShift}) async {
    _outsideGeofenceCount = 0;
    final shiftToClock = targetShift ?? _activeShift;
    if (shiftToClock == null) return;

    // Set guard BEFORE any await, so a second tap during the await can't enter.
    if (_isManualClockingIn || _isManualClockingOut || _isAutoClockingOut) {
      if (kDebugMode) {
        debugPrint(
            '🚫 MANUAL CLOCK IN blocked — another transition in progress');
      }
      return;
    }
    _isManualClockingIn = true;
    if (mounted) setState(() {});

    try {
      String? currentLogId;
      if (shiftToClock.isStandalone) {
        currentLogId = _standaloneLogId;
      } else if (shiftToClock.isBlockChild) {
        currentLogId = _childLogId;
      } else if (shiftToClock.isBlock) {
        currentLogId = _parentLogId;
      }

      if (_isShiftActuallyClockedIn(shiftToClock, currentLogId)) {
        if (kDebugMode) debugPrint('🚫 Shift already active, skipping');
        return;
      }

      final nowUtc = DateTime.now().toUtc();
      final empId = (await SessionManager.getEmpId()) ?? shiftToClock.empId;
      if (empId == null) return;

      await supabase.from('shift').update({
        'clock_in': nowUtc.toIso8601String(),
        'shift_status': 'Clocked in',
      }).eq('shift_id', shiftToClock.shiftId);

      double? lat, lng;
      String clockInAddress = 'Manual Clock In';
      if (_currentPosition != null) {
        lat = _currentPosition!.latitude;
        lng = _currentPosition!.longitude;
      }

      // EXTRA FEATURE: distance from employee → client at moment of clock-in.
      // Primary: Google Routes API. Fallback: straight-line. null if no GPS / no client coords.
      final clockInDistanceKm = await _computeDistanceToClientKm(shiftToClock);

      final logResponse = await supabase.from('time_logs').insert({
        'emp_id': empId,
        'shift_id': shiftToClock.shiftId,
        'clock_in_time': nowUtc.toIso8601String(),
        if (lat != null) 'clock_in_latitude': lat,
        if (lng != null) 'clock_in_longitude': lng,
        'clock_in_address': clockInAddress,
        'clock_in_distance_km': clockInDistanceKm,
        'updated_at': nowUtc.toIso8601String(),
      }).select('id');

      final logId = logResponse.first['id'].toString();

      if (lat != null && lng != null) {
        await _createTravelLogForCurrentShift(
            shiftToClock.shiftId, logId, lat, lng);
      }

      final updatedShift = shiftToClock.copyWith(
        shiftStatus: 'Clocked in',
        clockIn: nowUtc,
      );

      if (!mounted) return;
      setState(() {
        if (shiftToClock.isStandalone) {
          _activeStandaloneShift = updatedShift;
          _standaloneLogId = logId;
          _standaloneClockInUtc = nowUtc;
        } else if (shiftToClock.isBlockChild) {
          _activeChildShift = updatedShift;
          _selectedChildShift = updatedShift;
          _childLogId = logId;
          _childClockInUtc = nowUtc;
          _sentEndReminder = false;
          _sentGeofenceAlert = false;
          _outsideGeofenceSeconds = 0;
        } else if (shiftToClock.isBlock) {
          _activeParentShift = updatedShift;
          _parentLogId = logId;
          _parentClockInUtc = nowUtc;
        }
      });

      HapticFeedback.mediumImpact();
      _showSnackBar(
          'Clocked In: ${shiftToClock.isBlock && !shiftToClock.isBlockChild ? "Payroll Block" : "Client Visit"}');
      _loadTasks();
    } catch (e) {
      debugPrint('❌ MANUAL CLOCK IN error: $e');
      _showSnackBar('Error clocking in', isError: true);
    } finally {
      _isManualClockingIn = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _manualClockOut({Shift? targetShift}) async {
    _outsideGeofenceCount = 0;
    final shiftToClock = targetShift ?? _activeShift;
    if (shiftToClock == null) return;

    if (_isManualClockingOut || _isManualClockingIn) {
      if (kDebugMode) {
        debugPrint(
            '🚫 MANUAL CLOCK OUT blocked — another transition in progress');
      }
      return;
    }
    _isManualClockingOut = true;
    if (mounted) setState(() {});

    try {
      // CHANGED: clock-out no longer gated on task completion.
      // Tasks are finalized below in their current state.

      if (shiftToClock.isBlock && !shiftToClock.isBlockChild) {
        if (_isChildClockedIn) {
          _showSnackBar('Finish current client shift first', isError: true);
          return;
        }
      }

      final nowUtc = DateTime.now().toUtc();
      final empId = (await SessionManager.getEmpId()) ?? shiftToClock.empId;

      await supabase.from('shift').update({
        'clock_out': nowUtc.toIso8601String(),
        'shift_status': 'Clocked out',
      }).eq('shift_id', shiftToClock.shiftId);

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
            ? (nowUtc.difference(clockInTime).inMinutes / 60.0)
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

        // EXTRA FEATURE: distance from employee → client at moment of clock-out.
        // Primary: Google Routes API. Fallback: straight-line. null if no GPS / no client coords.
        final clockOutDistanceKm =
            await _computeDistanceToClientKm(shiftToClock);

        await supabase.from('time_logs').update({
          'clock_out_time': nowUtc.toIso8601String(),
          if (lat != null) 'clock_out_latitude': lat,
          if (lng != null) 'clock_out_longitude': lng,
          'clock_out_address': clockOutAddress,
          'clock_out_distance_km': clockOutDistanceKm,
          'total_hours': double.parse(totalHours.toStringAsFixed(2)),
          'updated_at': nowUtc.toIso8601String(),
        }).eq('id', currentLogId);
      }

      if (empId != null &&
          (shiftToClock.isStandalone || shiftToClock.isBlockChild)) {
        await _finalizeShiftTasks(shiftToClock.shiftId, empId);
      }

      // Reset employee status to Inactive when the day is fully done
      // (no other active shifts remain after this clock-out)

      if (!mounted) return;
      setState(() {
        if (shiftToClock.isStandalone) {
          _activeStandaloneShift = null;
          _standaloneLogId = null;
          _standaloneClockInUtc = null;
        } else if (shiftToClock.isBlockChild) {
          _activeChildShift = null;
          _selectedChildShift = null;
          _childLogId = null;
          _childClockInUtc = null;
          _sentEndReminder = false;
          _sentGeofenceAlert = false;
          _outsideGeofenceSeconds = 0;
        } else if (shiftToClock.isBlock) {
          _activeParentShift = null;
          _parentLogId = null;
          _parentClockInUtc = null;
        }
      });

      HapticFeedback.mediumImpact();
      _showSnackBar('✅ Clocked Out successfully');
      _loadActiveShift();
    } catch (e) {
      debugPrint('❌ MANUAL CLOCK OUT error: $e');
      _showSnackBar('Error clocking out', isError: true);
    } finally {
      _isManualClockingOut = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _createTravelLogForCurrentShift(
    int toShiftId,
    String toTimeLogId,
    double endLat,
    double endLng,
  ) async {
    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) return;

      final visitSequence =
          _todayShifts.where((s) => s.clientId != null).toList();

      final currentIndex =
          visitSequence.indexWhere((s) => s.shiftId == toShiftId);

      if (currentIndex <= 0) return;

      final previousVisit = visitSequence[currentIndex - 1];
      final currentVisit = visitSequence[currentIndex];

      final startLat = previousVisit.client?.latitude;
      final startLng = previousVisit.client?.longitude;
      final destLat = currentVisit.client?.latitude;
      final destLng = currentVisit.client?.longitude;

      if (startLat == null ||
          startLng == null ||
          destLat == null ||
          destLng == null) {
        return;
      }

      final existing = await supabase
          .from('travel_logs')
          .select('id')
          .eq('from_shift_id', previousVisit.shiftId)
          .eq('to_shift_id', currentVisit.shiftId)
          .maybeSingle();

      if (existing != null) return;

      final straightMeters =
          _calculateDistance(startLat, startLng, destLat, destLng);
      final straightKm = straightMeters / 1000.0;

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

      await supabase.from('travel_logs').insert({
        'emp_id': empId,
        'from_shift_id': previousVisit.shiftId,
        'to_shift_id': currentVisit.shiftId,
        'from_time_log_id': null,
        'to_time_log_id': toTimeLogId,
        'start_lat': startLat,
        'start_lng': startLng,
        'end_lat': destLat,
        'end_lng': destLng,
        'straight_distance_km': double.parse(straightKm.toStringAsFixed(2)),
        'route_distance_km': routeKm,
        'estimated_minutes':
            estimatedMins != null ? estimatedMins.round() : null,
      });
    } catch (e) {
      debugPrint('❌ Travel logging failed: $e');
    }
  }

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

  double _calculateDistance(
      double lat1, double lon1, double lat2, double lon2) {
    const double earthRadius = 6371000;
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

  double _degreesToRadians(double degrees) => degrees * (pi / 180);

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

    if (mounted) setState(() => _isSavingNote = true);

    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) {
        _showSnackBar('Session error. Please login again.', isError: true);
        return;
      }

      final response = await supabase
          .from('client_final')
          .select('progress_notes')
          .eq('id', _activeClient!.id)
          .single();

      final raw = response['progress_notes'];
      List<Map<String, dynamic>> existingNotes = [];

      if (raw != null) {
        try {
          if (raw is List) {
            for (var item in raw) {
              if (item is Map) {
                existingNotes.add(Map<String, dynamic>.from(item));
              }
            }
          } else if (raw is Map) {
            for (var val in raw.values) {
              if (val is List) {
                for (var item in val) {
                  if (item is Map) {
                    existingNotes.add(Map<String, dynamic>.from(item));
                  }
                }
              }
            }
          } else if (raw is String) {
            final decoded = jsonDecode(raw);
            if (decoded is List) {
              for (var item in decoded) {
                if (item is Map) {
                  existingNotes.add(Map<String, dynamic>.from(item));
                }
              }
            }
          }
        } catch (e) {
          debugPrint('⚠️ ProgressNotes Normalization error: $e');
        }
      }

      final toronto = tz.getLocation('America/Toronto');
      final nowToronto = tz.TZDateTime.now(toronto);

      final offset = nowToronto.timeZoneOffset;
      final hours = offset.inHours.abs().toString().padLeft(2, '0');
      final mins = (offset.inMinutes.abs() % 60).toString().padLeft(2, '0');
      final sign = offset.isNegative ? '-' : '+';
      final isoStr =
          '${nowToronto.year}-${nowToronto.month.toString().padLeft(2, '0')}-${nowToronto.day.toString().padLeft(2, '0')}'
          'T${nowToronto.hour.toString().padLeft(2, '0')}:${nowToronto.minute.toString().padLeft(2, '0')}:${nowToronto.second.toString().padLeft(2, '0')}'
          '$sign$hours:$mins';

      final authorName = await SessionManager.getFullName();
      final authorDisplayName = (authorName.isEmpty || authorName == 'Nurse')
          ? 'FLW Worker'
          : authorName;

      final newEntry = {
        // Use Toronto-time epoch for consistency with date/timestamp fields
        'id': nowToronto.millisecondsSinceEpoch,
        'note': noteText,
        'date': isoStr,
        'timestamp': isoStr,
        'author': authorDisplayName,
      };

      final updatedNotes = [newEntry, ...existingNotes];

      await supabase
          .from('client_final')
          .update({'progress_notes': updatedNotes}).eq('id', _activeClient!.id);

      _showSnackBar('Progress note saved');
      _progressNoteController.clear();
    } catch (e) {
      debugPrint('❌ Error saving progress note: $e');
      _showSnackBar('Failed to save note', isError: true);
    } finally {
      if (mounted) setState(() => _isSavingNote = false);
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
    } catch (e) {/* fall through */}
    return 'Unknown address';
  }

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    AppToast.show(
      context,
      message,
      type: isError ? ToastType.error : ToastType.success,
    );
  }

  LatLng _getInitialCameraPosition() {
    final client = _activeShift?.client;
    if (client?.latitude != null && client?.longitude != null) {
      return LatLng(client!.latitude!, client.longitude!);
    }
    // Toronto fallback (matches the app's operating region and timezone)
    return const LatLng(43.6532, -79.3832);
  }

  Future<void> _moveCameraToClient() async {
    if (_mapController != null &&
        _activeClient?.latitude != null &&
        _activeClient?.longitude != null) {
      await _mapController!.animateCamera(
        CameraUpdate.newLatLngZoom(
          LatLng(_activeClient!.latitude!, _activeClient!.longitude!),
          18,
        ),
      );
    }
  }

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

  // Reusable collapsible section header. UI-only: toggles expanded flag.
  Widget _buildSectionHeader({
    required IconData? icon,
    required String title,
    required bool expanded,
    required VoidCallback onToggle,
    String? trailingText,
  }) {
    return InkWell(
      onTap: onToggle,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        child: Row(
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
            if (icon != null) ...[
              Icon(icon, size: 18, color: const Color(0xFF1A73E8)),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1A1A2E),
                  letterSpacing: -0.3,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (trailingText != null)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Text(
                  trailingText,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Colors.grey.shade600,
                  ),
                ),
              ),
            AnimatedRotation(
              turns: expanded ? 0.5 : 0.0,
              duration: const Duration(milliseconds: 200),
              child: const Icon(Icons.keyboard_arrow_down_rounded,
                  color: Color(0xFF1A73E8), size: 24),
            ),
          ],
        ),
      ),
    );
  }

  /// Returns true if this shift crosses midnight — i.e. the end time is
  /// earlier in the day than the start time (e.g. 23:00 → 03:00).
  /// This is the correct overnight signal regardless of which calendar day
  /// the shift's date field belongs to.
  bool _isOvernightShift(Shift? shift) {
    if (shift == null) return false;
    try {
      final startStr = shift.shiftStartTime;
      final endStr = shift.shiftEndTime;
      if (startStr == null || endStr == null) return false;

      // Extract HH:MM minutes-since-midnight from either format:
      // "HH:MM", "HH:MM:SS", or full ISO "2026-05-31T23:00:00"
      int? toMinutes(String s) {
        String t = s.contains('T') ? s.split('T').last : s;
        t = t.split('+').first.split('-').last; // strip timezone offset
        final parts = t.split(':');
        if (parts.length < 2) return null;
        final h = int.tryParse(parts[0]);
        final m = int.tryParse(parts[1]);
        if (h == null || m == null) return null;
        return h * 60 + m;
      }

      final startMins = toMinutes(startStr);
      final endMins = toMinutes(endStr);
      if (startMins == null || endMins == null) return false;

      // Overnight: end time wraps past midnight (end < start)
      return endMins < startMins;
    } catch (_) {
      return false;
    }
  }

  Widget _buildOvernightBadge() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xFF7B1FA2).withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
        border:
            Border.all(color: const Color(0xFF7B1FA2).withValues(alpha: 0.35)),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('🌙', style: TextStyle(fontSize: 10)),
          SizedBox(width: 3),
          Text(
            'Overnight',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: Color(0xFF6A1B9A),
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildChildShiftControls(
      Shift shift, bool isSelected, bool isClockedInStatus) {
    final shiftId = shift.shiftId;
    final isClosed = _isShiftClosed(shift.shiftStatus);

    if (_isAnotherChildActive(shiftId)) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.orange.shade50,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.orange.shade200),
        ),
        child: Text(
          'Visit in progress\non another client',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.orange.shade800,
            fontSize: 10,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }

    final isActuallyClockedIn =
        _isChildClockedIn && _activeChildShift?.shiftId == shiftId;

    if (isActuallyClockedIn) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFFE8F5E9),
              borderRadius: BorderRadius.circular(6),
            ),
            child: const Text(
              '✓ Clocked In',
              style: TextStyle(
                color: Color(0xFF2E7D32),
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: 120,
            child: ElevatedButton(
              // CHANGED: clock-out allowed even with incomplete tasks
              onPressed: (_isManualClockingOut || _isAutoClockingOut)
                  ? null
                  : () async {
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                          title: const Row(children: [
                            Icon(Icons.logout_rounded,
                                color: Color(0xFFD32F2F)),
                            SizedBox(width: 8),
                            Text('Clock Out'),
                          ]),
                          content: Text(
                              'End visit with ${_activeChildShift?.client?.fullName ?? 'this client'}?${_allTasksCompleted ? '' : '\n\nNote: Some tasks are still incomplete.'}'),
                          actions: [
                            TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('Cancel')),
                            ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFFD32F2F),
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10)),
                              ),
                              onPressed: () => Navigator.pop(ctx, true),
                              child: const Text('Clock Out'),
                            ),
                          ],
                        ),
                      );
                      if (confirmed == true) {
                        _manualClockOut(targetShift: _activeChildShift);
                      }
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFD32F2F),
                foregroundColor: Colors.white,
                elevation: 0,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              child: Text(
                _isManualClockingOut ? 'Clocking Out...' : 'Manual Clock Out',
                style:
                    const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ],
      );
    }

    if (isSelected && !isActuallyClockedIn && !isClosed) {
      // Compute live distance for the gate check and info label.
      double? distanceM;
      if (_currentPosition != null) {
        final lat = shift.client?.latitude ?? _activeClient?.latitude;
        final lng = shift.client?.longitude ?? _activeClient?.longitude;
        if (lat != null && lng != null) {
          distanceM = _calculateDistance(_currentPosition!.latitude,
              _currentPosition!.longitude, lat, lng);
        }
      }

      final insideGeofence = _isInsideGeofenceOf(shift.client ?? _activeClient);

      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 120,
            child: ElevatedButton(
              onPressed: _isManualClockingIn
                  ? null
                  : () async {
                      // 200m hard gate: if GPS is available and the FLW is
                      // farther than _clockInMaxDistanceM, block clock-in.
                      if (distanceM != null &&
                          distanceM > _clockInMaxDistanceM) {
                        _showSnackBar(
                          'You must be within ${_clockInMaxDistanceM.toInt()}m of the client to clock in. '
                          'Currently ${distanceM.toStringAsFixed(0)}m away.',
                          isError: true,
                        );
                        return;
                      }

                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                          title: const Row(children: [
                            Icon(Icons.login_rounded, color: Color(0xFF4CAF50)),
                            SizedBox(width: 8),
                            Text('Clock In'),
                          ]),
                          content: Text(
                              'Clock in for visit with ${shift.client?.fullName ?? 'this client'}?${insideGeofence ? '' : '\n\nNote: You are outside the client\'s geofence zone.'}'),
                          actions: [
                            TextButton(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('Cancel')),
                            ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF4CAF50),
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10))),
                              onPressed: () => Navigator.pop(ctx, true),
                              child: const Text('Clock In'),
                            ),
                          ],
                        ),
                      );
                      if (confirmed == true) {
                        _manualClockIn(targetShift: shift);
                      }
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF4CAF50),
                foregroundColor: Colors.white,
                elevation: 0,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              child: Text(
                _isManualClockingIn ? 'Clocking In...' : 'Manual Clock In',
                style:
                    const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
            ),
          ),
          if (distanceM != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                distanceM <= _geofenceRadius
                    ? 'Inside zone ✓'
                    : '${distanceM.toStringAsFixed(0)}m away',
                style: TextStyle(
                  fontSize: 10,
                  color: distanceM <= _geofenceRadius
                      ? Colors.green.shade700
                      : (distanceM > _clockInMaxDistanceM
                          ? Colors.red.shade600
                          : Colors.grey.shade600),
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
        ],
      );
    }

    return ElevatedButton(
      onPressed: (isSelected || isClosed)
          ? null
          : () {
              if (!_isParentClockedIn) {
                _showSnackBar('Start payroll day first', isError: true);
                return;
              }
              setState(() {
                if (!_isShiftClosed(shift.shiftStatus)) {
                  _selectedChildShift = shift;
                }
              });
              _loadClientAndTasksForActiveShift();
            },
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF1A73E8),
        foregroundColor: Colors.white,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
      ),
      child: Text(isSelected ? 'Selected' : 'Select Visit'),
    );
  }

  @override
  Widget build(BuildContext context) {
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
          _buildGoogleMap(),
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
          DraggableScrollableSheet(
            initialChildSize: _activeParentShift != null ? 0.75 : 0.45,
            minChildSize: 0.2,
            maxChildSize: 0.95,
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
                          // Status Header (unchanged from original visual logic)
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
                                      if (_isOvernightShift(_activeChildShift ??
                                          _activeStandaloneShift)) ...[
                                        const SizedBox(height: 4),
                                        _buildOvernightBadge(),
                                      ],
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
                          if (_activeParentShift != null)
                            Center(
                              child: !_isParentClockedIn
                                  ? ElevatedButton.icon(
                                      onPressed: _isManualClockingIn
                                          ? null
                                          : () async {
                                              final confirmed =
                                                  await showDialog<bool>(
                                                context: context,
                                                builder: (ctx) => AlertDialog(
                                                  shape: RoundedRectangleBorder(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              16)),
                                                  title: const Row(children: [
                                                    Icon(
                                                        Icons
                                                            .play_arrow_rounded,
                                                        color:
                                                            Color(0xFF1A73E8)),
                                                    SizedBox(width: 8),
                                                    Text('Start Payroll Day'),
                                                  ]),
                                                  content: const Text(
                                                      'Are you ready to start your payroll session for today?'),
                                                  actions: [
                                                    TextButton(
                                                        onPressed: () =>
                                                            Navigator.pop(
                                                                ctx, false),
                                                        child: const Text(
                                                            'Cancel')),
                                                    ElevatedButton(
                                                      style: ElevatedButton.styleFrom(
                                                          backgroundColor:
                                                              const Color(
                                                                  0xFF1A73E8),
                                                          foregroundColor:
                                                              Colors.white,
                                                          shape: RoundedRectangleBorder(
                                                              borderRadius:
                                                                  BorderRadius
                                                                      .circular(
                                                                          10))),
                                                      onPressed: () =>
                                                          Navigator.pop(
                                                              ctx, true),
                                                      child:
                                                          const Text('Start'),
                                                    ),
                                                  ],
                                                ),
                                              );
                                              if (confirmed == true) {
                                                _manualClockIn(
                                                    targetShift:
                                                        _activeParentShift);
                                              }
                                            },
                                      icon: _isManualClockingIn
                                          ? const SizedBox(
                                              width: 18,
                                              height: 18,
                                              child: CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                  color: Colors.white),
                                            )
                                          : const Icon(
                                              Icons.play_arrow_rounded),
                                      label: const Text(
                                        'Start Payroll Day',
                                        style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 16),
                                      ),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor:
                                            const Color(0xFF1A73E8),
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 32, vertical: 16),
                                        minimumSize: const Size(280, 56),
                                        shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(14)),
                                        elevation: 2,
                                      ),
                                    )
                                  : Column(
                                      children: [
                                        ElevatedButton.icon(
                                          onPressed: (_isManualClockingOut ||
                                                  _isAutoClockingOut ||
                                                  _isChildClockedIn)
                                              ? null
                                              : () async {
                                                  final confirmed =
                                                      await showDialog<bool>(
                                                    context: context,
                                                    builder: (ctx) =>
                                                        AlertDialog(
                                                      shape:
                                                          RoundedRectangleBorder(
                                                              borderRadius:
                                                                  BorderRadius
                                                                      .circular(
                                                                          16)),
                                                      title:
                                                          const Row(children: [
                                                        Icon(Icons.stop_rounded,
                                                            color: Color(
                                                                0xFFD32F2F)),
                                                        SizedBox(width: 8),
                                                        Text('End Payroll Day'),
                                                      ]),
                                                      content: const Text(
                                                          'Are you sure you want to end your payroll session?'),
                                                      actions: [
                                                        TextButton(
                                                            onPressed: () =>
                                                                Navigator.pop(
                                                                    ctx, false),
                                                            child: const Text(
                                                                'Cancel')),
                                                        ElevatedButton(
                                                          style: ElevatedButton.styleFrom(
                                                              backgroundColor:
                                                                  const Color(
                                                                      0xFFD32F2F),
                                                              foregroundColor:
                                                                  Colors.white,
                                                              shape: RoundedRectangleBorder(
                                                                  borderRadius:
                                                                      BorderRadius
                                                                          .circular(
                                                                              10))),
                                                          onPressed: () =>
                                                              Navigator.pop(
                                                                  ctx, true),
                                                          child: const Text(
                                                              'End Day'),
                                                        ),
                                                      ],
                                                    ),
                                                  );
                                                  if (confirmed == true) {
                                                    _manualClockOut(
                                                        targetShift:
                                                            _activeParentShift);
                                                  }
                                                },
                                          icon: _isManualClockingOut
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
                                              const Text('End Payroll Day',
                                                  style: TextStyle(
                                                      fontWeight:
                                                          FontWeight.bold,
                                                      fontSize: 16)),
                                              if (_parentClockInUtc !=
                                                  null) ...[
                                                const SizedBox(width: 8),
                                                _LiveTimer(
                                                    startTime:
                                                        _parentClockInUtc!,
                                                    style: const TextStyle(
                                                        fontSize: 14,
                                                        fontWeight:
                                                            FontWeight.normal,
                                                        color: Colors.white70)),
                                              ],
                                            ],
                                          ),
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: _isChildClockedIn
                                                ? Colors.grey.shade400
                                                : const Color(0xFFD32F2F),
                                            foregroundColor: Colors.white,
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 32, vertical: 16),
                                            minimumSize: const Size(280, 56),
                                            shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(14)),
                                            elevation: 2,
                                          ),
                                        ),
                                        if (_isChildClockedIn)
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(top: 6),
                                            child: Text(
                                              'Finish current client visit before ending payroll',
                                              style: TextStyle(
                                                  color: Colors.orange.shade700,
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w500),
                                              textAlign: TextAlign.center,
                                            ),
                                          ),
                                      ],
                                    ),
                            ),
                          const SizedBox(height: 14),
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
                            ..._todayShifts
                                .where((s) =>
                                    s.parentBlockId ==
                                        _activeParentShift?.shiftId &&
                                    s.shiftId != _activeParentShift?.shiftId)
                                .map((shift) {
                              final isSelected = _selectedChildShift?.shiftId ==
                                      shift.shiftId &&
                                  !_isShiftClosed(shift.shiftStatus);
                              final liveShift = isSelected
                                  ? (_activeChildShift ?? shift)
                                  : shift;
                              final status =
                                  liveShift.shiftStatus ?? 'Scheduled';

                              final isClockedInStatus =
                                  status.toLowerCase().contains('clocked in');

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
                                            if (_isOvernightShift(shift)) ...[
                                              const SizedBox(height: 4),
                                              _buildOvernightBadge(),
                                            ],
                                            const SizedBox(height: 6),
                                            Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 8,
                                                      vertical: 4),
                                                  decoration: BoxDecoration(
                                                    color: isClockedInStatus
                                                        ? const Color(
                                                            0xFFC8E6C9)
                                                        : Colors.grey.shade100,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            6),
                                                  ),
                                                  child: Text(
                                                    status,
                                                    style: TextStyle(
                                                      color: isClockedInStatus
                                                          ? const Color(
                                                              0xFF2E7D32)
                                                          : Colors
                                                              .grey.shade700,
                                                      fontSize: 11,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 6),
                                                Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 7,
                                                      vertical: 4),
                                                  decoration: BoxDecoration(
                                                    color:
                                                        const Color(0xFF1A73E8)
                                                            .withValues(
                                                                alpha: 0.08),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            6),
                                                  ),
                                                  child: Text(
                                                    '#${shift.shiftId}',
                                                    style: const TextStyle(
                                                      fontSize: 10,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: Color(0xFF1A73E8),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                      _buildChildShiftControls(
                                          shift, isSelected, isClockedInStatus),
                                    ],
                                  ),
                                ),
                              );
                            }),
                            const SizedBox(height: 8),
                          ],
                          _buildActiveClientDetailsCard(),
                          const SizedBox(height: 14),
                          if (_loadingActiveShift)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 30),
                              child: Center(
                                  child: CircularProgressIndicator(
                                      color: Color(0xFF1A73E8))),
                            )
                          else if (_activeShift != null)
                            Column(
                              children: [
                                const Divider(height: 48, thickness: 0.5),
                                // Shift Tasks — collapsible
                                _buildSectionHeader(
                                  icon: null,
                                  title: 'Shift Tasks',
                                  expanded: _shiftTasksExpanded,
                                  onToggle: () => setState(() =>
                                      _shiftTasksExpanded =
                                          !_shiftTasksExpanded),
                                  trailingText: (!_loadingTasks &&
                                          _tasks.isNotEmpty)
                                      ? '${_tasks.where((t) => t.status || t.shiftTaskLogStatus == 'skipped').length}/${_tasks.length} Done'
                                      : null,
                                ),
                                AnimatedCrossFade(
                                  duration: const Duration(milliseconds: 200),
                                  crossFadeState: _shiftTasksExpanded
                                      ? CrossFadeState.showSecond
                                      : CrossFadeState.showFirst,
                                  firstChild: const SizedBox(
                                      width: double.infinity, height: 0),
                                  secondChild: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      const SizedBox(height: 12),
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
                                            borderRadius:
                                                BorderRadius.circular(20),
                                            border: Border.all(
                                                color: Colors.grey.shade100),
                                          ),
                                          child: Column(
                                            children: [
                                              Icon(
                                                  Icons
                                                      .assignment_turned_in_rounded,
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
                                          children: List.generate(_tasks.length,
                                              (index) {
                                            final task = _tasks[index];
                                            final isSkipped =
                                                task.shiftTaskLogStatus ==
                                                    'skipped';
                                            return Container(
                                              margin: const EdgeInsets.only(
                                                  bottom: 10),
                                              decoration: BoxDecoration(
                                                color: Colors.white,
                                                borderRadius:
                                                    BorderRadius.circular(16),
                                                border: Border.all(
                                                  color: task.status
                                                      ? const Color(0xFFE8F5E9)
                                                      : isSkipped
                                                          ? const Color(
                                                              0xFFFFF3E0)
                                                          : Colors
                                                              .grey.shade100,
                                                ),
                                              ),
                                              child: Material(
                                                color: Colors.transparent,
                                                child: InkWell(
                                                  onTap: () {
                                                    if (!(_isChildClockedIn ||
                                                        _isStandaloneClockedIn)) {
                                                      _showSnackBar(
                                                          'Please clock in to start tasks',
                                                          isError: true);
                                                      return;
                                                    }
                                                    if (isSkipped) return;
                                                    _toggleTask(
                                                        task, !task.status);
                                                  },
                                                  borderRadius:
                                                      BorderRadius.circular(16),
                                                  child: Opacity(
                                                    opacity: (_isChildClockedIn ||
                                                            _isStandaloneClockedIn)
                                                        ? 1.0
                                                        : 0.6,
                                                    child: Padding(
                                                      padding: const EdgeInsets
                                                          .fromLTRB(
                                                          4, 8, 12, 8),
                                                      child: Row(
                                                        children: [
                                                          Checkbox(
                                                            value: task.status,
                                                            onChanged: (val) {
                                                              if (!(_isChildClockedIn ||
                                                                  _isStandaloneClockedIn)) {
                                                                _showSnackBar(
                                                                    'Please clock in to start tasks',
                                                                    isError:
                                                                        true);
                                                                return;
                                                              }
                                                              if (isSkipped) {
                                                                return;
                                                              }
                                                              _toggleTask(task,
                                                                  val ?? false);
                                                            },
                                                            activeColor:
                                                                const Color(
                                                                    0xFF4CAF50),
                                                            shape:
                                                                RoundedRectangleBorder(
                                                              borderRadius:
                                                                  BorderRadius
                                                                      .circular(
                                                                          6),
                                                            ),
                                                          ),
                                                          Expanded(
                                                            child: Column(
                                                              crossAxisAlignment:
                                                                  CrossAxisAlignment
                                                                      .start,
                                                              children: [
                                                                Text(
                                                                  task.details ??
                                                                      'Task ${index + 1}',
                                                                  style:
                                                                      TextStyle(
                                                                    decoration: task.status ||
                                                                            isSkipped
                                                                        ? TextDecoration
                                                                            .lineThrough
                                                                        : null,
                                                                    fontSize:
                                                                        14,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .w500,
                                                                    color: isSkipped
                                                                        ? const Color(
                                                                            0xFFE65100)
                                                                        : (task.status
                                                                            ? Colors.grey
                                                                            : const Color(0xFF1A1A2E)),
                                                                  ),
                                                                ),
                                                                if (task.category !=
                                                                        null &&
                                                                    task.category!
                                                                        .isNotEmpty)
                                                                  Text(
                                                                    task.category!,
                                                                    style:
                                                                        TextStyle(
                                                                      fontSize:
                                                                          11,
                                                                      color: Colors
                                                                          .grey
                                                                          .shade500,
                                                                      fontWeight:
                                                                          FontWeight
                                                                              .w500,
                                                                    ),
                                                                  ),
                                                                if (task.instructions !=
                                                                        null &&
                                                                    task.instructions!
                                                                        .isNotEmpty)
                                                                  Text(
                                                                    task.instructions!,
                                                                    style:
                                                                        TextStyle(
                                                                      fontSize:
                                                                          12,
                                                                      color: Colors
                                                                          .grey
                                                                          .shade600,
                                                                    ),
                                                                  ),
                                                              ],
                                                            ),
                                                          ),
                                                          if (!isSkipped)
                                                            TextButton(
                                                              onPressed: () {
                                                                if (!(_isChildClockedIn ||
                                                                    _isStandaloneClockedIn)) {
                                                                  _showSnackBar(
                                                                      'Please clock in to start tasks',
                                                                      isError:
                                                                          true);
                                                                  return;
                                                                }
                                                                _promptSkipTask(
                                                                    task);
                                                              },
                                                              child: const Text(
                                                                  'Skip',
                                                                  style: TextStyle(
                                                                      color: Color(
                                                                          0xFFE65100),
                                                                      fontWeight:
                                                                          FontWeight
                                                                              .bold,
                                                                      fontSize:
                                                                          13)),
                                                            )
                                                          else if (isSkipped)
                                                            const Padding(
                                                              padding: EdgeInsets
                                                                  .only(
                                                                      right:
                                                                          8.0),
                                                              child: Text(
                                                                  'Skipped',
                                                                  style: TextStyle(
                                                                      color: Color(
                                                                          0xFFE65100),
                                                                      fontWeight:
                                                                          FontWeight
                                                                              .bold,
                                                                      fontSize:
                                                                          13)),
                                                            ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            );
                                          }),
                                        ),
                                    ],
                                  ),
                                ),
                                const Divider(height: 32, thickness: 0.5),
                                // Progress Note — collapsible
                                _buildSectionHeader(
                                  icon: null,
                                  title: 'Progress Note',
                                  expanded: _progressNoteExpanded,
                                  onToggle: () => setState(() =>
                                      _progressNoteExpanded =
                                          !_progressNoteExpanded),
                                ),
                                AnimatedCrossFade(
                                  duration: const Duration(milliseconds: 200),
                                  crossFadeState: _progressNoteExpanded
                                      ? CrossFadeState.showSecond
                                      : CrossFadeState.showFirst,
                                  firstChild: const SizedBox(
                                      width: double.infinity, height: 0),
                                  secondChild: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      const SizedBox(height: 12),
                                      TextField(
                                        controller: _progressNoteController,
                                        maxLines: 4,
                                        style: const TextStyle(
                                            fontSize: 14,
                                            color: Color(0xFF1A1A2E)),
                                        decoration: InputDecoration(
                                          hintText:
                                              'Enter clinical progress note...',
                                          hintStyle: TextStyle(
                                              fontSize: 14,
                                              color: Colors.grey.shade400),
                                          fillColor: Colors.white,
                                          filled: true,
                                          border: OutlineInputBorder(
                                            borderRadius:
                                                BorderRadius.circular(14),
                                            borderSide: BorderSide(
                                                color: Colors.grey.shade200),
                                          ),
                                          enabledBorder: OutlineInputBorder(
                                            borderRadius:
                                                BorderRadius.circular(14),
                                            borderSide: BorderSide(
                                                color: Colors.grey.shade200),
                                          ),
                                          focusedBorder: OutlineInputBorder(
                                            borderRadius:
                                                BorderRadius.circular(14),
                                            borderSide: const BorderSide(
                                                color: Color(0xFF1A73E8),
                                                width: 1.5),
                                          ),
                                          contentPadding:
                                              const EdgeInsets.all(14),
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
                                                child:
                                                    CircularProgressIndicator(
                                                        color:
                                                            Color(0xFF1A73E8),
                                                        strokeWidth: 2.5),
                                              ),
                                            )
                                          : InkWell(
                                              onTap: _saveProgressNote,
                                              borderRadius:
                                                  BorderRadius.circular(16),
                                              child: Container(
                                                height: 52,
                                                decoration: BoxDecoration(
                                                  color:
                                                      const Color(0xFF1A73E8),
                                                  borderRadius:
                                                      BorderRadius.circular(16),
                                                  boxShadow: [
                                                    BoxShadow(
                                                      color: const Color(
                                                              0xFF1A73E8)
                                                          .withValues(
                                                              alpha: 0.3),
                                                      blurRadius: 10,
                                                      offset:
                                                          const Offset(0, 4),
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
                                    ],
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

  Widget _buildActiveClientDetailsCard() {
    final shift = _activeShift;
    if (shift == null || (!shift.isBlockChild && !shift.isStandalone)) {
      return const SizedBox.shrink();
    }

    final client = _activeClient ?? shift.client;
    if (client == null) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(top: 8, bottom: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        children: [
          // Always-visible header row with collapse toggle
          InkWell(
            onTap: () => setState(
                () => _clientDetailsExpanded = !_clientDetailsExpanded),
            borderRadius: BorderRadius.circular(24),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    width: 54,
                    height: 54,
                    decoration: BoxDecoration(
                      color: const Color(0xFF1A73E8).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: const Icon(Icons.person_rounded,
                        color: Color(0xFF1A73E8), size: 30),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          client.fullName,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF1A1A2E),
                            letterSpacing: -0.5,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: Colors.grey.shade100,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                client.serviceType ?? 'Home Care',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.grey.shade700,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: const Color(0xFF1A73E8)
                                    .withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                'ID: ${shift.shiftId}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF1A73E8),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  AnimatedRotation(
                    turns: _clientDetailsExpanded ? 0.5 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    child: const Icon(Icons.keyboard_arrow_down_rounded,
                        color: Color(0xFF1A73E8), size: 28),
                  ),
                ],
              ),
            ),
          ),
          // Collapsible body
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 200),
            crossFadeState: _clientDetailsExpanded
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            firstChild: const SizedBox(width: double.infinity, height: 0),
            secondChild: Column(
              children: [
                const Divider(height: 1, thickness: 0.5),
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: [
                      _buildDetailRow(
                        Icons.calendar_today_rounded,
                        'Schedule',
                        shift.formattedTimeRange,
                      ),
                      const SizedBox(height: 16),
                      _buildDetailRow(
                        Icons.location_on_rounded,
                        'Address',
                        client.fullAddress,
                      ),
                      if (shift.notes != null &&
                          shift.notes!.trim().isNotEmpty) ...[
                        const SizedBox(height: 18),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: Colors.amber.shade50,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: Colors.amber.shade200,
                            ),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.notes_rounded,
                                color: Colors.amber.shade800,
                                size: 20,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  shift.notes!,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: Colors.amber.shade900,
                                    fontStyle: FontStyle.italic,
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (_routeDistance != null || _routeDuration != null) ...[
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            if (_routeDistance != null)
                              Expanded(
                                child: _buildMetricTile(
                                  Icons.straighten_rounded,
                                  'Distance',
                                  _routeDistance!,
                                  Colors.blue,
                                ),
                              ),
                            if (_routeDistance != null &&
                                _routeDuration != null)
                              const SizedBox(width: 12),
                            if (_routeDuration != null)
                              Expanded(
                                child: _buildMetricTile(
                                  Icons.access_time_rounded,
                                  'ETA',
                                  _routeDuration!,
                                  Colors.orange,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                  child: ElevatedButton.icon(
                    onPressed: _launchExternalMaps,
                    icon: const Icon(Icons.directions_rounded),
                    label: const Text('Get Directions'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF1A73E8),
                      foregroundColor: Colors.white,
                      minimumSize: const Size(double.infinity, 54),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      elevation: 0,
                      textStyle: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDetailRow(IconData icon, String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: Colors.grey.shade400),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey.shade500,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                value,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: Color(0xFF1A1A2E),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMetricTile(
      IconData icon, String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.1)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: color.withValues(alpha: 0.7),
                  letterSpacing: 0.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: color,
            ),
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

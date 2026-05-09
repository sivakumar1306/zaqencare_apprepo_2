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
import '../services/app_toast_service.dart';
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
  Shift? _selectedChildShift; // NEW: The child shift the user has "selected"
  Shift? _activeStandaloneShift;

  String? _parentLogId;
  String? _childLogId;
  String? _standaloneLogId;

  DateTime? _parentClockInUtc;
  DateTime? _childClockInUtc;
  DateTime? _standaloneClockInUtc;

  /// Surgical fix: Clear all local cached active session state variables.
  void _clearActiveSessionState() {
    if (!mounted) return;
    setState(() {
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
    });
    debugPrint('🧹 Stale Active Session state cleared.');
  }

  // Helper to determine if a shift is active based on authoritative server status
  bool _isShiftActuallyClockedIn(Shift? shift, String? logId) {
    if (shift == null) return false;
    final status = (shift.shiftStatus ?? '').toLowerCase().trim();
    // Authoritative Server Status (Prioritized)
    if (status == 'clocked in' ||
        status == 'clocked_in' ||
        status == 'active' ||
        status == 'in_progress') return true;
    if (status == 'clocked out' ||
        status == 'clocked_out' ||
        status == 'completed' ||
        status == 'scheduled') return false;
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
  // Priority:
  // 1. Authoritative active child (clocked in)
  // 2. Selected child (user tapped card)
  // 3. Active standalone
  // 4. Active parent (payroll)
  Shift? get _activeShift {
    if (_isChildClockedIn) return _activeChildShift;
    if (_selectedChildShift != null) return _selectedChildShift;
    return _activeStandaloneShift ?? _activeParentShift;
  }

  /// Dedicated resolver for client-specific context (Map, Route, Tasks, Care Plans).
  /// Priority:
  /// 1. Explicitly selected child visit (preview or focus)
  /// 2. Authoritative active child visit (clocked in)
  /// 3. Active standalone shift
  /// 4. Otherwise null (e.g. only payroll parent active)
  Shift? get _workTargetShift {
    if (_selectedChildShift != null) return _selectedChildShift;
    if (_isChildClockedIn && _activeChildShift != null) return _activeChildShift;
    if (_activeStandaloneShift != null) return _activeStandaloneShift;
    return null;
  }

  /// Explicit resolver for task context.
  /// Priority:
  /// 1. Authoritative active child (clocked in)
  /// 2. Authoritative active standalone (clocked in)
  /// 3. Selected child visit (preview only)
  Shift? get _taskShift {
    if (_isChildClockedIn) return _activeChildShift;
    if (_isStandaloneClockedIn) return _activeStandaloneShift;
    return _selectedChildShift;
  }

  /// Explicit resolver for authoritative work state.
  /// Returns only if a shift is actually clocked in.
  Shift? get _authoritativeTaskShift {
    if (_isChildClockedIn) return _activeChildShift;
    if (_isStandaloneClockedIn) return _activeStandaloneShift;
    return null;
  }

  Client? _activeClient;
  bool _loadingActiveShift = false;
  List<Shift> _todayShifts = []; // New list for today's shifts

  // Helper: is nurse currently inside the geofence of a given client?
  bool _isInsideGeofenceOf(Client? client) {
    if (_currentPosition == null || client == null) return false;
    final lat = client.latitude;
    final lng = client.longitude;
    if (lat == null || lng == null) return false;
    final dist = _calculateDistance(
        _currentPosition!.latitude, _currentPosition!.longitude, lat, lng);
    return dist <= _geofenceRadius;
  }

  // Helper: is another child visit actively clocked in (not this one)?
  bool _isAnotherChildActive(int shiftId) {
    return _isChildClockedIn && _activeChildShift?.shiftId != shiftId;
  }

  // Client coordinates are now directly in the Client model.
  // No longer using runtime geocoding.

  // Task state
  List<Task> _tasks = [];
  bool _loadingTasks = false;
  StreamSubscription? _tasksRealtimeSubscription;
  StreamSubscription?
      _shiftRealtimeSubscription; // Added to prevent memory leak

  // Guard flags: prevent concurrent clock transitions
  bool _isManualClockingIn = false;
  bool _isManualClockingOut = false;
  bool _isAutoClockingIn = false;
  bool _isAutoClockingOut = false;

  // Track clock-in method for badge display
  bool _wasAutoClockIn = false;

  // Route state
  String? _routeDistance;
  String? _routeDuration;
  int? _subscribedShiftId; // NEW: To prevent redundant streams loop
  // Deduplication state for route fetching
  LatLng? _lastRouteOrigin;
  LatLng? _lastRouteDestination;
  DateTime? _lastRouteFetchTime;
  final TextEditingController _progressNoteController = TextEditingController();
  bool _isSavingNote = false;
  DateTime? _lastManualClockInAt;
  int _outsideGeofenceCount = 0;

  // Phase 2A: Notification Tracking
  bool _sentEndReminder = false;
  bool _sentGeofenceAlert = false;
  int _outsideGeofenceSeconds = 0;

  // Assisted-Living locations with 50m geofence

  static const double _geofenceRadius = 50.0; // meters

  @override
  void initState() {
    super.initState();
    _initializeApp();
  }

  Future<void> _initializeApp() async {
    // UNIFIED INITIALIZATION: Handles both session restoration and schedule loading
    await _loadActiveShift();

    // 2. Request location permission (might show dialog)
    await _requestLocationPermission();

    // 3. Setup map based on whatever client we found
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

          // GUARD: Never restore a session for a shift that is authoritatively closed
          if (_isShiftClosed(shift.shiftStatus)) {
            debugPrint(
                'Skipping stale closed session restore: ${shift.shiftId}');
            continue;
          }
          final logId = log['id'].toString();
          final clockInUtc = DateTime.parse(log['clock_in_time']);

          setState(() {
            if (shift.isStandalone) {
              _activeStandaloneShift = shift;
              _standaloneLogId = logId;
              _standaloneClockInUtc = clockInUtc;
            } else if (shift.isBlockChild) {
              _activeChildShift = shift;
              _selectedChildShift = shift; // Fix 1: Restore selection context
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
            .inFilter('shift_status', [
          'Clocked in',
          'clocked_in',
          'active',
          'in_progress'
        ]).order('shift_start_time', ascending: true);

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
                _selectedChildShift = shift; // Fix 1: Restore selection context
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

      // Authoritative validation: If no shift found with active status, clear stale local state
      if (_activeParentShift == null &&
          _activeChildShift == null &&
          _activeStandaloneShift == null) {
        _clearActiveSessionState();
      }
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
    debugPrint('🚨 [FORENSIC] fetchTodayShifts START: emp_id=$empId, activeParentId=${_activeParentShift?.shiftId}');
    try {
      final now = DateTime.now();
      final todayStr = now.toIso8601String().substring(0, 10);

      // Check if we have an active parent block (restored or currently selected)
      final activeParentId = _activeParentShift?.shiftId;
      var query = supabase
          .from('shift')
          .select('*, client:client_final!fk_shift_client(*)');

      // UNIFIED MODE: Always fetch for this employee.
      query = query.eq('emp_id', empId);

      if (activeParentId != null) {
        debugPrint('🌙 [FORENSIC] Using OR filter for Parent Block $activeParentId');
        query = query.or(
            'date.eq.$todayStr,shift_id.eq.$activeParentId,parent_block_id.eq.$activeParentId');
      } else {
        debugPrint('📅 [FORENSIC] Using DATE filter only: $todayStr');
        query = query.eq('date', todayStr);
      }

      final response = await query
          .filter('shift_status', 'in',
              '("Scheduled","Assigned","Accepted","Clocked in","Clocked out","active","in_progress","clocked_in","clocked_out","Completed","Ended","completed","ended")')
          .order('shift_start_time', ascending: true);

      debugPrint('📊 [FORENSIC] DB RESPONSE: count=${response.length}');
      for (final row in response as List) {
        debugPrint('   -> ROW: id=${row['shift_id']}, parent=${row['parent_block_id']}, client=${row['client_id']}, status=${row['shift_status']}, mode=${row['shift_mode']}, date=${row['date']}');
      }

      if (response.isEmpty) {
        debugPrint('⚠️ [FORENSIC] DB returned ZERO rows.');
        return [];
      }

      final todayShifts =
          (response as List).map((s) => Shift.fromJson(s)).toList();

      debugPrint('✅ [FORENSIC] MAPPED MODELS: count=${todayShifts.length}');
      for (final s in todayShifts) {
        debugPrint('   -> MODEL: id=${s.shiftId}, parent=${s.parentBlockId}, mode=${s.shiftMode}, isBlockParent=${s.isBlockParent}, isBlockChild=${s.isBlockChild}, isStandalone=${s.isStandalone}, clientId=${s.clientId}');
      }

      debugPrint('✅ [FORENSIC] fetchTodayShifts COMPLETE. Returning ${todayShifts.length} models.');
      return todayShifts;
    } catch (e) {
      debugPrint('❌ Error fetching shifts in TimeTrackingPage: $e');
      return [];
    }
  }

  Future<void> _loadActiveShift() async {
    if (_loadingActiveShift) return;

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

      // 1. RESTORE: Check for existing session and restore it (PRIORITY)
      await _checkActiveClockInStatus();

      // 2. RPC RESTORE: Fetch active shift via RPC (secondary validation)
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
          debugPrint(
              '🔥 RESTORING STATE FROM RPC: shift_id=${activeRpcShift.shiftId}');
          if (mounted) {
            setState(() {
              if (activeRpcShift!.isStandalone) {
                _activeStandaloneShift = activeRpcShift;
              } else if (activeRpcShift!.isBlockChild) {
                _activeChildShift = activeRpcShift;
                _selectedChildShift = activeRpcShift;
              } else if (activeRpcShift!.isBlock) {
                _activeParentShift = activeRpcShift;
              }
            });
          }
        }
      } catch (rpcErr) {
        debugPrint('⚠️ get_active_shift RPC failed (non-fatal): $rpcErr');
      }

      // 3. LOAD: Always load today's full schedule (critical for payroll visit rendering)
      _todayShifts = await fetchTodayShifts(empId);

      // 4. RESOLVE: Handle specific selections, defaults, and stale state cleanup
      await _resolveActiveSelections();

      // 5. BIND: Load client/task details and initialize realtime listeners
      await _loadClientAndTasksForActiveShift();

      // VERIFICATION LOGS
      debugPrint('🚨 [LOAD SUMMARY] RESTORED ACTIVE SHIFT: ${_activeShift?.shiftId}');
      debugPrint('🚨 [LOAD SUMMARY] TODAY SHIFTS LOADED: ${_todayShifts.length}');
      debugPrint('🚨 [LOAD SUMMARY] PARENTS: ${_todayShifts.where((s) => s.isBlockParent).length}');
      debugPrint('🚨 [LOAD SUMMARY] CHILDREN: ${_todayShifts.where((s) => s.isBlockChild).length}');

      if (mounted) {
        setState(() {
          _loadingActiveShift = false;
        });
      }
    } catch (e) {
      debugPrint('❌ Error loading shifts: $e');
      if (mounted) {
        setState(() {
          _loadingActiveShift = false;
        });
      }
    }
  }

  /// Helper to handle selection logic and state cleanup after shifts are loaded.
  Future<void> _resolveActiveSelections() async {
    // A. Cleanup: Clear any stale active state if the shift is now closed
    if (_activeChildShift != null &&
        _isShiftClosed(_activeChildShift?.shiftStatus)) {
      debugPrint('🧹 Clearing stale closed child shift: ${_activeChildShift?.shiftId}');
      _activeChildShift = null;
      _selectedChildShift = null;
      _childLogId = null;
      _childClockInUtc = null;
    }
    if (_activeParentShift != null &&
        _isShiftClosed(_activeParentShift?.shiftStatus)) {
      debugPrint('🧹 Clearing CLOSED parent shift: ${_activeParentShift?.shiftId}');
      _activeParentShift = null;
      _parentLogId = null;
      _parentClockInUtc = null;
    }
    if (_activeStandaloneShift != null &&
        _isShiftClosed(_activeStandaloneShift?.shiftStatus)) {
      debugPrint('🧹 Clearing stale closed standalone shift: ${_activeStandaloneShift?.shiftId}');
      _activeStandaloneShift = null;
      _standaloneLogId = null;
      _standaloneClockInUtc = null;
    }

    // B. Handle specific schedule selection if passed via widget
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

    // C. Default top-level selection if none active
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
        final tShift = _taskShift;
        if (tShift != null) {
          _tasksRealtimeSubscription?.cancel();
          _tasksRealtimeSubscription = supabase
              .from('shift_task_log')
              .stream(primaryKey: ['shift_id', 'order_index'])
              .eq('shift_id', tShift.shiftId)
              .listen((_) => _loadTasks());
        }

        // REALTIME SHIFT UPDATES
        _shiftRealtimeSubscription?.cancel();
        _shiftRealtimeSubscription = supabase
            .from('shift')
            .stream(primaryKey: ['shift_id'])
            .eq('shift_id', shift.shiftId)
            .skip(1)
            .listen((data) {
              if (!mounted || data.isEmpty) return;

              debugPrint('🔄 Shift realtime update: ${shift.shiftId}');

              final updatedShift = Shift.fromJson(data.first);

              setState(() {
                if (updatedShift.isStandalone) {
                  _activeStandaloneShift = updatedShift;
                } else if (updatedShift.isBlockChild) {
                  _activeChildShift = updatedShift;

                  // Always sync selected child if this is the authoritative active child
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

          // UPDATE: Refresh route to client when location changes significantly
          if (_activeClient != null) {
            _updateRouteToClient();
          }
        }

        // 3. ALWAYS execute geofence logic regardless of movement throttle
        await _checkGeofenceEntry(position);

        // 4. Phase 2A: Notification Reminders
        _checkShiftReminders();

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
            if (_isChildClockedIn) {
              debugPrint(
                  '📍 Outside geofence for child visit. Auto clock-out suppressed.');
            } else {
              debugPrint('📍 Exit confirmed. Auto Clocking Out...');
              _showSnackBar('📍 Exited geofence. Auto Clocking Out...');
              await _autoClockOut(position);
            }
          }
        } else {
          _outsideGeofenceCount = 0;
        }

        // Phase 2A: Outside Geofence Alert
        if (confirmedOutside && _isChildClockedIn && !_allTasksCompleted) {
          _outsideGeofenceSeconds += 5; // Polling is every 5 seconds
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
          // Reset alert if back inside OR tasks complete
          if (!confirmedOutside || _allTasksCompleted) {
            _sentGeofenceAlert = false;
            _outsideGeofenceSeconds = 0;
          }
        }
      }
    }
  }

  void _checkShiftReminders() {
    if (!_isChildClockedIn || _activeChildShift == null || _sentEndReminder)
      return;

    // Do NOT send if tasks complete
    if (_allTasksCompleted) return;

    final endTimeStr = _activeChildShift!.shiftEndTime;
    if (endTimeStr == null) return;

    final endTime = DateTime.tryParse(endTimeStr);
    if (endTime == null) return;

    final now = DateTime.now();
    final remainingMinutes = endTime.difference(now).inMinutes;

    // Send when 10 minutes left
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
    debugPrint('=== ROUTE DEBUG START ===');
    debugPrint('Active client: ${_activeClient?.name}');
    debugPrint(
        'Current position: ${_currentPosition?.latitude}, ${_currentPosition?.longitude}');
    debugPrint(
        'Destination: ${_activeClient?.latitude}, ${_activeClient?.longitude}');

    final destinationLat = _activeClient?.latitude;
    final destinationLng = _activeClient?.longitude;

    if (destinationLat == null || destinationLng == null) {
      debugPrint('=== ROUTE DEBUG END ===');
      return;
    }
    if (_currentPosition == null) {
      debugPrint('=== ROUTE DEBUG END ===');
      return;
    }

    final origin =
        LatLng(_currentPosition!.latitude, _currentPosition!.longitude);
    final destination = LatLng(destinationLat, destinationLng);
    final now = DateTime.now();

    // Deduplication Logic: skip if same route requested within 60 seconds
    if (_lastRouteOrigin != null &&
        _lastRouteDestination != null &&
        _lastRouteFetchTime != null &&
        now.difference(_lastRouteFetchTime!).inSeconds < 60 &&
        _lastRouteOrigin!.latitude == origin.latitude &&
        _lastRouteOrigin!.longitude == origin.longitude &&
        _lastRouteDestination!.latitude == destination.latitude &&
        _lastRouteDestination!.longitude == destination.longitude) {
      print("⏭ Skipping duplicate route fetch");
      debugPrint('=== ROUTE DEBUG END ===');
      return;
    }

    try {
      _lastRouteOrigin = origin;
      _lastRouteDestination = destination;
      _lastRouteFetchTime = now;

      final directionsService = DirectionsService();
      debugPrint('Calling DirectionsService.getDirections()...');
      final result = await directionsService.getDirections(
        origin: origin,
        destination: destination,
      );

      debugPrint('Route distance: ${result?.distance}');
      debugPrint('Route duration: ${result?.duration}');
      debugPrint('Polyline exists: ${result?.polylineEncoded != null}');

      if (result != null) {
        // Decode polyline points
        final points = _decodePolyline(result.polylineEncoded);
        debugPrint('Decoded polyline points: ${points.length}');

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
      debugPrint('❌ ROUTE API ERROR: $e');
    }
    debugPrint('=== ROUTE DEBUG END ===');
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

    // Guard: prevent concurrent clock transitions
    if (_isAutoClockingIn ||
        _isManualClockingIn ||
        _isAutoClockingOut ||
        _isManualClockingOut) {
      debugPrint(
          '🚫 CLOCK ACTION BLOCKED: AUTO CLOCK IN — another transition in progress');
      return;
    }

    // Fix 2: Explicitly resolve target shift for auto clock-in.
    // Selection != authoritative automation target.
    Shift? targetShift;

    if (_selectedChildShift != null &&
        _isParentClockedIn &&
        !_isChildClockedIn) {
      targetShift = _selectedChildShift;
    } else if (_activeShift?.isStandalone == true && !_isStandaloneClockedIn) {
      targetShift = _activeShift;
    }

    if (targetShift == null) {
      debugPrint(
          'ℹ️ Auto-clock-in ignored: No eligible selection or standalone shift.');
      return;
    }

    if (!await SessionManager.isLoggedIn()) return;

    debugPrint('📋 AUTO CLOCK IN: shift ${targetShift.shiftId} at $placeName');
    _isAutoClockingIn = true;
    _wasAutoClockIn = true;
    try {
      await _manualClockIn(targetShift: targetShift);
    } finally {
      _isAutoClockingIn = false;
    }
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

    // Guard: prevent concurrent clock transitions
    if (_isAutoClockingOut ||
        _isManualClockingOut ||
        _isAutoClockingIn ||
        _isManualClockingIn) {
      debugPrint(
          '🚫 CLOCK ACTION BLOCKED: AUTO CLOCK OUT — another transition in progress');
      return;
    }

    // Priority for auto-clock-out: Child -> Standalone -> Parent
    if (_isChildClockedIn) {
      if (!_allTasksCompleted) {
        debugPrint(
            '🚫 AUTO CLOCK OUT blocked: tasks incomplete for child shift ${_activeChildShift?.shiftId}');
        return;
      }
      debugPrint(
          '📋 AUTO CLOCK OUT: child shift ${_activeChildShift?.shiftId}');
      _isAutoClockingOut = true;
      try {
        await _manualClockOut();
      } finally {
        _isAutoClockingOut = false;
      }
      return;
    }

    if (_isStandaloneClockedIn) {
      if (!_allTasksCompleted) {
        debugPrint(
            '🚫 AUTO CLOCK OUT blocked: tasks incomplete for standalone shift');
        return;
      }
      debugPrint(
          '📋 AUTO CLOCK OUT: standalone shift ${_activeStandaloneShift?.shiftId}');
      _isAutoClockingOut = true;
      try {
        await _manualClockOut();
      } finally {
        _isAutoClockingOut = false;
      }
      return;
    }

    if (_isParentClockedIn) {
      // Auto close parent ONLY if no child is active
      if (_isChildClockedIn) return;
      debugPrint(
          '📋 AUTO CLOCK OUT: parent shift ${_activeParentShift?.shiftId}');
      _isAutoClockingOut = true;
      try {
        await _manualClockOut();
      } finally {
        _isAutoClockingOut = false;
      }
    }
  }

  /// RELAXED: manual clock out allowed anywhere if tasks complete.
  /// (Existing manual clock out doesn't check geofence, but we ensure it remains that way)

  void _setupMapMarkersAndCircles() {
    _markers.clear();
    _circles.clear();

    // Add marker and circle for the currently active / selected client
    if (_activeClient != null) {
      final clientLat = _activeClient?.latitude;
      final clientLng = _activeClient?.longitude;

      if (clientLat != null && clientLng != null) {
        // Add Green marker for the current client destination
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

        // Add visual Geofence Circle for the client location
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
    final shift = _taskShift;
    if (shift == null || _loadingTasks) {
      if (shift == null) {
        debugPrint('❌ _loadTasks: _taskShift is null');
      }
      return;
    }

    // Parent blocks don't have tasks
    if (shift.isBlock && !shift.isBlockChild) {
      setState(() => _tasks = []);
      return;
    }

    debugPrint('🔍 _loadTasks: Fetching tasks for shift_id: ${shift.shiftId}');

    setState(() {
      _loadingTasks = true;
    });

    try {
      List<Task> initialTasks = [];

      // 1. Fetch expected templated local tasks
      if (shift.taskId != null && shift.taskId!.contains(',')) {
        initialTasks =
            Task.fromCommaSeparated(shift.taskId, shiftId: shift.shiftId);
      } else if (_activeClient?.carePlans != null &&
          _activeClient!.carePlans!.isNotEmpty) {
        // NEW: Load from care plans
        for (var plan in _activeClient!.carePlans!) {
          for (var t in plan.tasks) {
            initialTasks.add(Task(
              taskId: t.taskId,
              shiftId: shift.shiftId,
              details: t.taskName,
              status: false,
              isFromClient: true,
            ));
          }
        }
      } else if (_activeClient?.tasks != null) {
        initialTasks = Task.fromClientTasksJson(
          _activeClient!.tasks,
          shiftId: shift.shiftId,
        );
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
            if (tempClient.carePlans != null &&
                tempClient.carePlans!.isNotEmpty) {
              for (var plan in tempClient.carePlans!) {
                for (var t in plan.tasks) {
                  initialTasks.add(Task(
                    taskId: t.taskId,
                    shiftId: shift.shiftId,
                    details: t.taskName,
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

      print("CarePlans: ${_activeClient?.carePlans?.length}");
      print("Tasks loaded: ${initialTasks.length}");

      // 2. Fetch fully committed tasks live from the database
      final liveTasksResponse = await supabase
          .from('tasks')
          .select('*')
          .eq('shift_id', shift.shiftId);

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
      } else if (liveTasks.isEmpty && shift.taskId != null) {
        // Deep Fallback: try shift.task_id as a single standalone task_code from DB
        final fallbackResponse = await supabase
            .from('tasks')
            .select('*')
            .eq('task_code', shift.taskId!);
        if (fallbackResponse.isNotEmpty) {
          finalTasks =
              fallbackResponse.map<Task>((e) => Task.fromJson(e)).toList();
        }
      }

      // 4. Fetch shift_task_log to integrate 'skipped', 'completed', or 'pending' statuses
      final logsResponse = await supabase
          .from('shift_task_log')
          .select('*')
          .eq('shift_id', shift.shiftId);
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

      final shift = _taskShift;
      if (shift == null) return;

      final clientId = shift.clientId ?? _activeClient?.id ?? 0;
      final nowUtc = DateTime.now().toUtc().toIso8601String();

      // Since the db often has rows pre-created with order_index and null task_id,
      // we must conflict on order_index to correctly update the existing row
      // rather than accidentally trying to insert a new row that violates the unique order_index constraint.
      final response = await supabase.from('shift_task_log').upsert({
        'shift_id': shift.shiftId,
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
          // Fallback if care_plan_tasks FK constraint fails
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
  bool get _allTasksCompleted {
    final authShift = _authoritativeTaskShift;
    if (authShift == null) return true; // No active work → no gate

    // If _tasks contains preview data for a DIFFERENT shift than our active work,
    // we must treat it as NOT YET LOADED or IGNORE it to prevent blocking clock-out.
    // In a perfectly synced world, _loadTasks would have updated _tasks for authShift.
    if (_tasks.isNotEmpty && _tasks.first.shiftId != authShift.shiftId) {
      debugPrint(
          '⚠️ _allTasksCompleted: _tasks context mismatch. Preview: ${_tasks.first.shiftId} vs Auth: ${authShift.shiftId}');
      return true; // Ignore preview state to prevent blocking clock-out
    }

    if (_tasks.isEmpty) return true;
    return _tasks.every((t) => t.status || t.shiftTaskLogStatus == 'skipped');
  }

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

  Future<void> _manualClockIn({Shift? targetShift}) async {
    _outsideGeofenceCount = 0;
    final shiftToClock = targetShift ?? _activeShift;
    if (shiftToClock == null || _isManualClockingIn) return;

    // Guard: prevent concurrent clock transitions
    if (_isManualClockingOut || _isAutoClockingOut) {
      debugPrint(
          '🚫 CLOCK ACTION BLOCKED: MANUAL CLOCK IN — clock-out in progress');
      return;
    }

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
      debugPrint(
          '🚫 CLOCK ACTION BLOCKED: MANUAL CLOCK IN — shift already active');
      return;
    }

    final clockLabel = shiftToClock.isBlock && !shiftToClock.isBlockChild
        ? 'PAYROLL BLOCK'
        : 'CLIENT VISIT';
    debugPrint(
        '📋 ${_isAutoClockingIn ? "AUTO" : "MANUAL"} CLOCK IN: $clockLabel shift ${shiftToClock.shiftId}');

    setState(() => _isManualClockingIn = true);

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
          _selectedChildShift =
              updatedShift; // Sync selection with authoritative active
          _childLogId = logId;
          _childClockInUtc = nowUtc;
          // Reset Phase 2A flags for the new child visit
          _sentEndReminder = false;
          _sentGeofenceAlert = false;
          _outsideGeofenceSeconds = 0;
        } else if (shiftToClock.isBlock) {
          _activeParentShift = updatedShift;
          _parentLogId = logId;
          _parentClockInUtc = nowUtc;
        }
        _isManualClockingIn = false;
        _lastManualClockInAt = DateTime.now();
      });

      _showSnackBar(
          'Clocked In: ${shiftToClock.isBlock && !shiftToClock.isBlockChild ? "Payroll Block" : "Client Visit"}');
      _loadTasks();
    } catch (e) {
      debugPrint('❌ MANUAL CLOCK IN error: $e');
      _showSnackBar('Error clocking in', isError: true);
      setState(() => _isManualClockingIn = false);
    }
  }

  /// Manual Clock Out — triggered by the Clock Out button.
  Future<void> _manualClockOut({Shift? targetShift}) async {
    _outsideGeofenceCount = 0;
    final shiftToClock = targetShift ?? _activeShift;
    if (shiftToClock == null || _isManualClockingOut) return;

    // Guard: prevent concurrent clock transitions
    if (_isManualClockingIn || _isAutoClockingIn) {
      debugPrint(
          '🚫 CLOCK ACTION BLOCKED: MANUAL CLOCK OUT — clock-in in progress');
      return;
    }

    final clockLabel = shiftToClock.isBlock && !shiftToClock.isBlockChild
        ? 'PAYROLL BLOCK'
        : 'CLIENT VISIT';
    debugPrint(
        '📋 ${_isAutoClockingOut ? "AUTO" : "MANUAL"} CLOCK OUT: $clockLabel shift ${shiftToClock.shiftId}');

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

    setState(() => _isManualClockingOut = true);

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
          _selectedChildShift = null; // Clear selection on clock out
          _childLogId = null;
          _childClockInUtc = null;
          // Reset Phase 2A flags
          _sentEndReminder = false;
          _sentGeofenceAlert = false;
          _outsideGeofenceSeconds = 0;
        } else if (shiftToClock.isBlock) {
          _activeParentShift = null;
          _parentLogId = null;
          _parentClockInUtc = null;
        }
        _isManualClockingOut = false;
        _wasAutoClockIn = false;
      });

      _showSnackBar('✅ Clocked Out successfully');
      _loadActiveShift();
    } catch (e) {
      debugPrint('❌ MANUAL CLOCK OUT error: $e');
      _showSnackBar('Error clocking out', isError: true);
      setState(() => _isManualClockingOut = false);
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
        print("=== TRAVEL LOG SKIPPED ===");
        print("Reason: First visit of the day or shift not found");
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
        print("=== TRAVEL LOG SKIPPED ===");
        print(
            "Reason: Missing client coordinates (From: $startLat, $startLng | To: $destLat, $destLng)");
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
        print("=== TRAVEL LOG SKIPPED ===");
        print("Reason: Sequence already logged (ID: ${existing['id']})");
        debugPrint('Travel log: Sequence already logged, skipping.');
        return;
      }

      // 6. Calculate straight distance (Haversine)
      final straightMeters =
          _calculateDistance(startLat, startLng, destLat, destLng);
      final straightKm = straightMeters / 1000.0;

      // 7. Calculate route distance (Google Directions)
      print("=== TRAVEL LOG START ===");
      print("Previous client: ${previousVisit.client?.name}");
      print("Current client: ${currentVisit.client?.name}");
      print("From: $startLat, $startLng");
      print("To: $destLat, $destLng");

      final directionsService = DirectionsService();
      final result = await directionsService.getDirections(
        origin: LatLng(startLat, startLng),
        destination: LatLng(destLat, destLng),
      );

      print("=== ROUTE RESULT ===");
      print("Polyline exists: ${result?.polylineEncoded != null}");
      print("Distance: ${result?.distance}");
      print("Duration: ${result?.duration}");

      double? routeKm;
      double? estimatedMins;

      if (result != null) {
        routeKm = _parseDistanceString(result.distance);
        estimatedMins = _parseDurationString(result.duration);
      }

      // 8. Persist to travel_logs
      final insertedRow = await supabase
          .from('travel_logs')
          .insert({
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
          })
          .select()
          .maybeSingle();

      print("=== TRAVEL LOG INSERTED ===");
      print(insertedRow);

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
              if (item is Map)
                existingNotes.add(Map<String, dynamic>.from(item));
            }
          } else if (raw is Map) {
            // Flatten old date-keyed Map format
            for (var val in raw.values) {
              if (val is List) {
                for (var item in val) {
                  if (item is Map)
                    existingNotes.add(Map<String, dynamic>.from(item));
                }
              }
            }
          } else if (raw is String) {
            final decoded = jsonDecode(raw);
            if (decoded is List) {
              for (var item in decoded) {
                if (item is Map)
                  existingNotes.add(Map<String, dynamic>.from(item));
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
      debugPrint(
          '📤 Sending progress_notes array: ${jsonEncode(updatedNotes)}');

      await supabase
          .from('client_final')
          .update({'progress_notes': updatedNotes}).eq('id', _activeClient!.id);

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
    AppToast.show(
      context,
      message,
      type: isError ? ToastType.error : ToastType.success,
    );
  }

  LatLng _getInitialCameraPosition() {
    // Priority:
    // 1. active client coordinates
    // 2. selected client coordinates
    // 3. safe default fallback coordinate
    final client = _activeShift?.client;
    if (client?.latitude != null && client?.longitude != null) {
      return LatLng(client!.latitude!, client!.longitude!);
    }

    // Safe default fallback (Miami center as context default)
    return const LatLng(25.7617, -80.1918);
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

  /// Builds per-client shift controls for the child visit card.
  /// Shows contextual buttons based on shift state, geofence, and task completion.
  Widget _buildChildShiftControls(
      Shift shift, bool isSelected, bool isClockedInStatus) {
    final shiftId = shift.shiftId;
    final isClosed = _isShiftClosed(shift.shiftStatus);

    // ── Case 1: Another child visit is in progress ──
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

    // ── Case 2: This child IS clocked in ──
    // Authoritative check: is this the actual active child shift?
    final isActuallyClockedIn =
        _isChildClockedIn && _activeChildShift?.shiftId == shiftId;

    if (isActuallyClockedIn) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Clock-in method badge
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFFE8F5E9),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              _wasAutoClockIn ? '✓ Auto Clocked In' : '✓ Manually Clocked In',
              style: const TextStyle(
                color: Color(0xFF2E7D32),
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(height: 6),
          // Manual Clock Out button
          SizedBox(
            width: 120,
            child: ElevatedButton(
              onPressed: (_isManualClockingOut || _isAutoClockingOut)
                  ? null
                  : () {
                      if (!_allTasksCompleted) {
                        debugPrint(
                            '🚫 CLOCK ACTION BLOCKED: MANUAL CLOCK OUT — tasks incomplete');
                        _showSnackBar('Complete all tasks before clocking out',
                            isError: true);
                        return;
                      }
                      debugPrint('📋 MANUAL CLOCK OUT: child shift $shiftId');
                      _wasAutoClockIn = false;
                      _manualClockOut(targetShift: _activeChildShift);
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: !_allTasksCompleted
                    ? Colors.grey.shade300
                    : const Color(0xFFD32F2F),
                foregroundColor:
                    !_allTasksCompleted ? Colors.grey.shade600 : Colors.white,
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

    // ── Case 3: Selected but NOT clocked in → show Manual Clock In ──
    if (isSelected && !isActuallyClockedIn && !isClosed) {
      final insideGeofence = _isInsideGeofenceOf(shift.client ?? _activeClient);
      return SizedBox(
        width: 120,
        child: ElevatedButton(
          onPressed: (_isManualClockingIn || _isAutoClockingIn)
              ? null
              : () {
                  if (!insideGeofence) {
                    debugPrint(
                        '🚫 CLOCK ACTION BLOCKED: Outside client geofence for shift $shiftId');
                    _showSnackBar('You are not inside the client geofence',
                        isError: true);
                    return;
                  }
                  debugPrint('📋 MANUAL CLOCK IN: child shift $shiftId');
                  _wasAutoClockIn = false;
                  _manualClockIn(targetShift: shift);
                },
          style: ElevatedButton.styleFrom(
            backgroundColor:
                insideGeofence ? const Color(0xFF4CAF50) : Colors.grey.shade300,
            foregroundColor:
                insideGeofence ? Colors.white : Colors.grey.shade600,
            elevation: 0,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          child: Text(
            _isManualClockingIn ? 'Clocking In...' : 'Manual Clock In',
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    // ── Case 4: Default → Select Visit button ──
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
                  _selectedChildShift =
                      shift; // Correctly set selection context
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
    // RUNTIME DIAGNOSTICS: RENDER FILTER EVALUATION
    final filteredVisits = _todayShifts
        .where((s) =>
            s.isBlockChild && s.parentBlockId == _activeParentShift?.shiftId)
        .toList();

    final clientShifts = _todayShifts.where((s) => s.clientId != null).toList();

    debugPrint('🚨 --- RUNTIME DIAGNOSTICS: RENDER EVAL ---');
    debugPrint('Filtered Visits Count: ${filteredVisits.length}');
    debugPrint(
        'Filtered Visit IDs: ${filteredVisits.map((s) => s.shiftId).toList()}');
    debugPrint('Total Client Shifts Count: ${clientShifts.length}');
    debugPrint(
        'Total Client Shift IDs: ${clientShifts.map((s) => s.shiftId).toList()}');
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
            initialChildSize: _activeParentShift != null ? 0.68 : 0.45,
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
                          // ── Payroll Day Button (Parent Block ONLY) ──
                          if (_activeParentShift != null)
                            Center(
                              child: !_isParentClockedIn
                                  ? ElevatedButton.icon(
                                      onPressed: (_isManualClockingIn ||
                                              _isAutoClockingIn)
                                          ? null
                                          : () {
                                              debugPrint(
                                                  '📋 MANUAL CLOCK IN: Start Payroll Day (parent ${_activeParentShift?.shiftId})');
                                              _wasAutoClockIn = false;
                                              _manualClockIn(
                                                  targetShift:
                                                      _activeParentShift);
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
                                              : () {
                                                  debugPrint(
                                                      '📋 MANUAL CLOCK OUT: End Payroll Day (parent ${_activeParentShift?.shiftId})');
                                                  _manualClockOut(
                                                      targetShift:
                                                          _activeParentShift);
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
                              final filtered = _todayShifts
                                  .where((s) =>
                                      s.parentBlockId ==
                                          _activeParentShift?.shiftId &&
                                      s.shiftId != _activeParentShift?.shiftId)
                                  .toList();

                              if (filtered.isEmpty && _todayShifts.isNotEmpty) {
                                debugPrint('⚠️ Payroll block list is empty. '
                                    'Today shifts count: ${_todayShifts.length}. '
                                    'Active Parent: ${_activeParentShift?.shiftId}.');
                              }

                              return filtered;
                            }()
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
                                      // ── Per-Client Shift Controls ──
                                      _buildChildShiftControls(
                                          shift, isSelected, isClockedInStatus),
                                    ],
                                  ),
                                ),
                              );
                            }),
                            const SizedBox(height: 8),
                          ],

                          // RESTORED: Active Client Details Card (Moved outside spread for stability)
                          _buildActiveClientDetailsCard(),
                          const SizedBox(height: 14),

                          // Active Shift Info Card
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

  /// RESTORED: Premium Client Details Card
  Widget _buildActiveClientDetailsCard() {
    // Only show if we have an active or selected child shift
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
          // Header with Client Name and Badge
          Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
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
              ],
            ),
          ),

          const Divider(height: 1, thickness: 0.5),

          // Details section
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
                      if (_routeDistance != null && _routeDuration != null)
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

          // Actions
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

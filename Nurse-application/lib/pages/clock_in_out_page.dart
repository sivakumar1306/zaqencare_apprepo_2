import 'package:flutter/material.dart';
import 'package:timezone/timezone.dart' as tz;
import '../models/employee.dart';
import '../models/shift.dart';
import '../main.dart';
import 'time_tracking_page.dart';
import '../widgets/custom_loading_screen.dart';
import 'package:intl/intl.dart';
import 'package:geolocator/geolocator.dart';
import '../services/app_toast_service.dart';

// Detect overnight shifts: end time is earlier than start time (e.g. 23:00 → 03:00)
bool _isOvernightBlock(Shift shift) {
  try {
    final startStr = shift.shiftStartTime;
    final endStr = shift.shiftEndTime;
    if (startStr == null || endStr == null) return false;
    int? toMins(String s) {
      String t = s.contains('T') ? s.split('T').last : s;
      t = t.split('+').first.split('-').last;
      final parts = t.split(':');
      if (parts.length < 2) return null;
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      if (h == null || m == null) return null;
      return h * 60 + m;
    }
    final s = toMins(startStr);
    final e = toMins(endStr);
    if (s == null || e == null) return false;
    return e < s;
  } catch (_) {
    return false;
  }
}

class ClockInOutPage extends StatefulWidget {
  final Employee employee;

  const ClockInOutPage({super.key, required this.employee});

  @override
  State<ClockInOutPage> createState() => _ClockInOutPageState();
}

class _ClockInOutPageState extends State<ClockInOutPage> {
  bool _isLoading = true;

  List<Shift> _payrollBlocks = [];
  List<Shift> _completedBlocks = [];
  Map<int, List<Shift>> _blockChildren = {};

  Shift? _clockedInShift;
  bool _showShiftListInsteadOfActiveSession = false;

  // ─── Canada/Eastern today string ─────────────────────────────────────────
  static String _todayStringCanada() {
    final toronto = tz.getLocation('America/Toronto');
    final now = tz.TZDateTime.now(toronto);
    final y = now.year.toString();
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  @override
  void initState() {
    super.initState();
    _loadData();
    _requestLocationPermission();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);

    try {
      final todayStr = _todayStringCanada();
      debugPrint('🗓 ClockInOutPage: todayStr (Canada) = $todayStr');

      // 1. Check for active shift — scoped to TODAY only.
      final activeResponse = await supabase
          .from('shift')
          .select('''
*,
client:client_final!fk_shift_client(
  *,
  care_plans(
    *,
    care_plan_tasks(*)
  )
)
''')
          .eq('emp_id', widget.employee.empId)
          .eq('date', todayStr)
          .inFilter('shift_status',
              ['Clocked in', 'clocked_in', 'active', 'in_progress'])
          .order('shift_start_time', ascending: false)
          .limit(1)
          .maybeSingle();

      _clockedInShift =
          activeResponse != null ? Shift.fromJson(activeResponse) : null;

      // 2. Fetch ALL today's shifts including completed ones.
      //    CarePlanService.getAllShiftsToday() is NOT used here because it
      //    hard-filters out 'Clocked out' / 'completed' statuses.
      final allBlocksRaw = await supabase
          .from('shift')
          .select('*, client:client_final!fk_shift_client(*)')
          .eq('emp_id', widget.employee.empId)
          .eq('date', todayStr)
          .inFilter('shift_status', [
        'Scheduled',
        'Assigned',
        'Accepted',
        'Clocked in',
        'clocked_in',
        'active',
        'in_progress',
        'Clocked out',
        'clocked_out',
        'completed',
        'Completed',
        'ended',
        'Ended',
        'cancelled',
        'Cancelled',
      ]).order('shift_start_time', ascending: true);

      final allShifts = (allBlocksRaw as List)
          .map((s) => Shift.fromJson(s as Map<String, dynamic>))
          .toList();

      for (final s in allShifts) {
        debugPrint('📋 shift ${s.shiftId} date=${s.date} start=${s.shiftStartTime}');
      }

      List<Shift> active = [];
      List<Shift> completed = [];
      Map<int, List<Shift>> children = {};

      for (var s in allShifts) {
        if (s.isBlockChild) {
          children.putIfAbsent(s.parentBlockId!, () => []).add(s);
          continue;
        }
        if (!s.isBlock) continue; // skip standalones

        final status = s.shiftStatus?.toLowerCase().trim() ?? '';
        final isClosed = status == 'clocked out' ||
            status == 'clocked_out' ||
            status == 'completed' ||
            status == 'ended' ||
            status == 'cancelled' ||
            status == 'canceled';

        if (isClosed) {
          completed.add(s);
        } else {
          active.add(s);
        }
      }
      active.removeWhere((s) {
        final d = s.date;
        if (d == null || d.isEmpty) return false;
        return d.compareTo(todayStr) < 0;
      });
      completed.removeWhere((s) {
        final d = s.date;
        if (d == null || d.isEmpty) return false;
        return d.compareTo(todayStr) < 0;
      });

      active.sort((a, b) => _parseTimeMinutes(a.shiftStartTime)
          .compareTo(_parseTimeMinutes(b.shiftStartTime)));
      completed.sort((a, b) => _parseTimeMinutes(a.shiftStartTime)
          .compareTo(_parseTimeMinutes(b.shiftStartTime)));

      setState(() {
        _payrollBlocks = active;
        _completedBlocks = completed;
        _blockChildren = children;
        _isLoading = false;
      });
    } catch (e) {
      final isNoInternet = e.toString().contains('SocketException') ||
          e.toString().contains('Failed host lookup') ||
          e.toString().contains('ClientException');

      if (mounted) {
        setState(() => _isLoading = false);
        context.showSnackBar(
          isNoInternet ? 'No internet connection.' : 'Error: $e',
          isError: true,
        );
      }

      if (!isNoInternet) debugPrint('Error loading clock in data: $e');
    }
  }

  int _parseTimeMinutes(String? timeStr) {
    if (timeStr == null || timeStr.isEmpty) return 9999;
    final formats = ['h:mm a', 'hh:mm a', 'HH:mm:ss', 'HH:mm'];
    for (final f in formats) {
      try {
        final p = DateFormat(f).parse(timeStr);
        return p.hour * 60 + p.minute;
      } catch (_) {}
    }
    try {
      final dt = DateTime.parse(timeStr);
      return dt.hour * 60 + dt.minute;
    } catch (_) {}
    return 9999;
  }

  void _navigateToTracking(Shift shift) {
    Navigator.of(context)
        .push(MaterialPageRoute(
            builder: (context) => TimeTrackingPage(
                employee: widget.employee,
                scheduleId: shift.shiftId.toString())))
        .then((_) => _loadData());
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const CustomLoadingScreen(message: 'Loading your shifts...');
    }

    if (_clockedInShift != null && !_showShiftListInsteadOfActiveSession) {
      return Scaffold(
        backgroundColor: const Color(0xFFF5F7FA),
        appBar: AppBar(
          title: const Text('Active Session',
              style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 20,
                  color: Colors.white,
                  letterSpacing: -0.3)),
          centerTitle: true,
          elevation: 0,
          flexibleSpace: Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [Color(0xFF1A73E8), Color(0xFF0D47A1)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
          ),
          iconTheme: const IconThemeData(color: Colors.white),
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 100,
                  height: 100,
                  decoration: BoxDecoration(
                    color: const Color(0xFF4CAF50).withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: Center(
                    child: Container(
                      width: 70,
                      height: 70,
                      decoration: BoxDecoration(
                        color: const Color(0xFF4CAF50).withValues(alpha: 0.2),
                        shape: BoxShape.circle,
                      ),
                      child: const Center(
                        child: Icon(Icons.timer,
                            size: 40, color: Color(0xFF2E7D32)),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 28),
                Text(
                  'You are clocked in to shift #${_clockedInShift!.shiftId}',
                  style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF1A1A2E),
                      letterSpacing: -0.3),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  'Your session is currently active',
                  style: TextStyle(
                      fontSize: 14,
                      color: Colors.grey.shade500,
                      fontWeight: FontWeight.w400),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 36),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 40, vertical: 16),
                      backgroundColor: const Color(0xFF1A73E8),
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.map_outlined, size: 20),
                        SizedBox(width: 10),
                        Flexible(
                          child: Text('Go to Live Tracking Map',
                              style: TextStyle(
                                  fontSize: 16, fontWeight: FontWeight.w600),
                              overflow: TextOverflow.ellipsis),
                        ),
                      ],
                    ),
                    onPressed: () => _navigateToTracking(_clockedInShift!),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      side: BorderSide(color: Colors.grey.shade300),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    onPressed: () {
                      setState(() {
                        _showShiftListInsteadOfActiveSession = true;
                      });
                    },
                    child: Text(
                      'Back to Shift List',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF5F7FA),
      appBar: AppBar(
        title: const Text('Clock In / Out',
            style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 20,
                color: Colors.white,
                letterSpacing: -0.3)),
        centerTitle: true,
        elevation: 0,
        flexibleSpace: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xFF1A73E8), Color(0xFF0D47A1)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
        ),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: RefreshIndicator(
        color: const Color(0xFF1A73E8),
        onRefresh: _loadData,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 24),
          children: [
            // ── PAYROLL BLOCKS ──────────────────────────────────────────────
            Row(
              children: [
                Container(
                  width: 4,
                  height: 22,
                  decoration: BoxDecoration(
                    color: const Color(0xFF1A73E8),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 10),
                Text('Payroll Blocks',
                    style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: Colors.indigo.shade800,
                        letterSpacing: -0.3)),
              ],
            ),
            const SizedBox(height: 12),
            if (_payrollBlocks.isEmpty)
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline,
                        color: Colors.grey.shade400, size: 20),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'No blocks scheduled from today onwards.',
                        style: TextStyle(
                            color: Colors.grey.shade500,
                            fontSize: 14,
                            fontWeight: FontWeight.w400),
                      ),
                    ),
                  ],
                ),
              )
            else
              ..._payrollBlocks.map((b) => _buildBlockCard(b)),

            // ── TODAY'S HISTORY ─────────────────────────────────────────────
            if (_completedBlocks.isNotEmpty) ...[
              const SizedBox(height: 24),
              Row(
                children: [
                  Container(
                    width: 4,
                    height: 22,
                    decoration: BoxDecoration(
                      color: Colors.grey.shade400,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text("Today's History",
                      style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: Colors.grey.shade700,
                          letterSpacing: -0.3)),
                ],
              ),
              const SizedBox(height: 12),
              ..._completedBlocks.map((b) => _buildCompletedBlockCard(b)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBlockCard(Shift block) {
    final childCount = _blockChildren[block.shiftId]?.length ?? 0;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _navigateToTracking(block),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        const Color(0xFF1A73E8).withValues(alpha: 0.15),
                        const Color(0xFF1A73E8).withValues(alpha: 0.05),
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(Icons.grid_view_rounded,
                      color: Color(0xFF1A73E8), size: 22),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(block.department ?? 'Block Assignment',
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 16,
                                    color: Color(0xFF1A1A2E),
                                    letterSpacing: -0.2),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                            decoration: BoxDecoration(
                              color: const Color(0xFF1A73E8).withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '#${block.shiftId}',
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF1A73E8),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '${block.formattedTimeRange}${childCount > 0 ? ' • $childCount client${childCount == 1 ? '' : 's'}' : ''}',
                        style: const TextStyle(
                            color: Color(0xFF6B7280),
                            fontSize: 13,
                            fontWeight: FontWeight.w500),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (_isOvernightBlock(block)) ...[
                        const SizedBox(height: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            color: const Color(0xFF7B1FA2).withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                                color: const Color(0xFF7B1FA2).withValues(alpha: 0.35)),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text('🌙', style: TextStyle(fontSize: 10)),
                              SizedBox(width: 3),
                              Text('Overnight',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF6A1B9A),
                                  )),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: const Color(0xFFF0F4FF),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.arrow_forward_ios,
                      size: 14, color: Color(0xFF1A73E8)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCompletedBlockCard(Shift block) {
    final childCount = _blockChildren[block.shiftId]?.length ?? 0;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.shade200),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 8,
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
              color: Colors.green.shade50,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(Icons.check_circle_outline_rounded,
                color: Colors.green.shade600, size: 24),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(block.department ?? 'Block Assignment',
                    style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: Color(0xFF1A1A2E),
                        letterSpacing: -0.2),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
                const SizedBox(height: 4),
                Text(
                  '${block.formattedTimeRange}${childCount > 0 ? ' • $childCount client${childCount == 1 ? '' : 's'}' : ''}',
                  style: TextStyle(
                      color: Colors.grey.shade500,
                      fontSize: 13,
                      fontWeight: FontWeight.w400),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: Colors.green.shade50,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.green.shade200),
            ),
            child: Text(
              'Completed',
              style: TextStyle(
                color: Colors.green.shade700,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _requestLocationPermission() async {
    LocationPermission permission = await Geolocator.checkPermission();
    debugPrint('🔐 Current location permission: $permission');

    if (permission == LocationPermission.denied) {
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

    debugPrint('✅ Location permission granted: $permission');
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

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    AppToast.show(
      context,
      message,
      type: isError ? ToastType.error : ToastType.success,
    );
  }
}

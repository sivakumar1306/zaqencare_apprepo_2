import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:timezone/timezone.dart' as tz;
import '../main.dart';
import '../models/employee.dart';
import '../models/shift.dart';
import 'package:nurse_tracking_app/services/session.dart';
import '../widgets/tasks_dialog.dart';
import 'block_slots_screen.dart';
import '../widgets/shift_card_widgets.dart';
import 'client_details_screen.dart';

class ShiftPage extends StatefulWidget {
  final Employee employee;

  const ShiftPage({super.key, required this.employee});

  @override
  State<ShiftPage> createState() => _ShiftPageState();
}

class _ShiftPageState extends State<ShiftPage> {
  List<Shift> _allShifts = [];
  List<Shift> _filteredShifts = [];
  bool _isLoading = true;
  int? _activeShiftId;

  String _selectedDateFilter = 'Today';
  DateTime? _fromDate;
  DateTime? _toDate;

  @override
  void initState() {
    super.initState();
    _loadShifts();
  }

  // ─── Canada/Eastern "today" ───────────────────────────────────────────────
  static DateTime _todayCanada() {
    final toronto = tz.getLocation('America/Toronto');
    final now = tz.TZDateTime.now(toronto);
    return DateTime(now.year, now.month, now.day);
  }

  Future<void> _loadShifts() async {
    try {
      debugPrint('🔍 SHIFT PAGE: Loading shifts...');
      setState(() => _isLoading = true);

      final empId = await SessionManager.getEmpId();
      debugPrint('🧠 SessionManager returned EMP_ID = $empId');

      if (empId == null) {
        debugPrint('❌ ERROR: empId is NULL');
        setState(() => _isLoading = false);
        return;
      }

      final countResponse =
          await supabase.from('shift').select('count').single();
      debugPrint('📊 Total rows in SHIFT table = ${countResponse['count']}');

      debugPrint(
          '📡 Running query: SELECT * FROM shift WHERE emp_id = $empId ORDER BY date, shift_start_time');

      // 1. Fetch Active Shift ID via RPC
      try {
        final activeShiftResponse =
            await supabase.rpc('get_active_shift', params: {'p_emp_id': empId});
        debugPrint('🔥 RPC Active Shift Response: $activeShiftResponse');

        if (activeShiftResponse != null) {
          if (activeShiftResponse is List && activeShiftResponse.isNotEmpty) {
            _activeShiftId = activeShiftResponse[0]['shift_id'];
          } else if (activeShiftResponse is Map) {
            _activeShiftId = activeShiftResponse['shift_id'];
          }
        }
      } catch (e) {
        debugPrint('⚠️ Error fetching active shift RPC in ShiftPage: $e');
      }

      // 2. Fetch All Shifts for this employee
      final response = await supabase
          .from('shift')
          .select('*')
          .eq('emp_id', empId)
          .not('date', 'is', null)
          .order('date')
          .order('shift_start_time')
          .range(0, 5000);

      debugPrint('📥 Raw fetched rows = ${response.length}');

      final List<Map<String, dynamic>> rawShifts =
          List<Map<String, dynamic>>.from(response);

      // 3. Fetch Block Parents if needed
      final Set<int> parentIds = rawShifts
          .where((s) => s['parent_block_id'] != null)
          .map((s) => s['parent_block_id'] as int)
          .toSet();

      if (parentIds.isNotEmpty) {
        try {
          final parentResponse = await supabase
              .from('shift')
              .select('*')
              .inFilter('shift_id', parentIds.toList());

          for (final p in parentResponse) {
            final parentId = p['shift_id'];
            if (!rawShifts.any((s) => s['shift_id'] == parentId)) {
              rawShifts.add(Map<String, dynamic>.from(p));
            }
          }
        } catch (e) {
          debugPrint('⚠️ Error fetching block parents: $e');
        }
      }

      // 4. Collect unique client IDs
      final Set<int> clientIds = {};
      for (final shift in rawShifts) {
        final cidRaw = shift['client_id']?.toString();
        if (cidRaw != null) {
          final pc = int.tryParse(cidRaw) ?? double.tryParse(cidRaw)?.toInt();
          if (pc != null) clientIds.add(pc);
        }
      }

      // 5. Fetch clients from client_final
      Map<int, Map<String, dynamic>> clientsMap = {};
      if (clientIds.isNotEmpty) {
        try {
          final clientResponse = await supabase
              .from('client_final')
              .select(
                  '*, care_plans!care_plans_client_id_fkey(*, care_plan_tasks!care_plan_tasks_care_plan_id_fkey(*))')
              .inFilter('id', clientIds.toList());

          for (final c in clientResponse) {
            final idRaw = c['id']?.toString();
            final id = idRaw != null
                ? (int.tryParse(idRaw) ?? double.tryParse(idRaw)?.toInt())
                : null;
            if (id != null) {
              clientsMap[id] = Map<String, dynamic>.from(c);
            }
          }
        } catch (e) {
          debugPrint('⚠️ Error fetching client details: $e');
        }
      }

      // 6. Attach clients and parse shifts
      final shifts = rawShifts.map((rawJson) {
        final json = Map<String, dynamic>.from(rawJson);
        final cidRaw = json['client_id']?.toString();
        final parsedCid = cidRaw != null
            ? (int.tryParse(cidRaw) ?? double.tryParse(cidRaw)?.toInt())
            : null;

        if (parsedCid != null && clientsMap.containsKey(parsedCid)) {
          json['client'] = clientsMap[parsedCid];
        }
        return Shift.fromJson(json);
      }).toList();

      setState(() {
        _allShifts = shifts;
        _applyFilters();
        _isLoading = false;
      });

      debugPrint('✅ Parsed shifts count = ${_allShifts.length}');
    } catch (error) {
      debugPrint('❌ ERROR loading shifts: $error');

      if (mounted) {
        context.showSnackBar('Error loading shifts: $error', isError: true);
      }

      setState(() => _isLoading = false);
    }
  }

  // ─── Safe date parser ─────────────────────────────────────────────────────
  static DateTime? _parseDateLocal(String? dateStr) {
    if (dateStr == null || dateStr.isEmpty) return null;
    final datePart = dateStr.length >= 10 ? dateStr.substring(0, 10) : dateStr;
    final parts = datePart.split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  // ─── Status normalizer ────────────────────────────────────────────────────
  static String _normalizeStatus(String? raw) {
    if (raw == null || raw.trim().isEmpty) return '';
    final s = raw.toLowerCase().trim().replaceAll(' ', '_');
    if (s == 'clocked_out' || s == 'completed' || s == 'ended_early') {
      return 'clocked_out';
    }
    if (s == 'clocked_in' || s == 'active' || s == 'in_progress') {
      return 'clocked_in';
    }
    if (s == 'scheduled') return 'scheduled';
    if (s == 'offered') return 'offered';
    if (s == 'accepted') return 'accepted';
    if (s == 'assigned') return 'assigned';
    if (s == 'cancelled' || s == 'canceled') return 'cancelled';
    return s;
  }

  // ─── Sort helper ──────────────────────────────────────────────────────────
  int _compareShifts(Shift a, Shift b, {bool descending = false}) {
    final da = _parseDateLocal(a.date) ?? DateTime(9999, 12, 31);
    final db = _parseDateLocal(b.date) ?? DateTime(9999, 12, 31);
    int cmp = da.compareTo(db);
    if (cmp != 0) return descending ? -cmp : cmp;

    final ta = _parseTimeMinutes(a.shiftStartTime);
    final tb = _parseTimeMinutes(b.shiftStartTime);
    cmp = ta.compareTo(tb);
    return descending ? -cmp : cmp;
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

  // ─── Overnight shift detection ────────────────────────────────────────────
  bool _isOvernightShift(Shift shift) {
    final startMin = _parseTimeMinutes(shift.shiftStartTime);
    final endMin = _parseTimeMinutes(shift.shiftEndTime);
    if (startMin == 9999 || endMin == 9999) return false;
    return endMin <= startMin; // end wraps past midnight
  }

  void _applyFilters() {
    final todayLocal = _todayCanada();

    debugPrint(
        '════════════════════════════════════════════════════════════════');
    debugPrint('🔍 APPLY FILTERS: date=$_selectedDateFilter');
    debugPrint('📅 Today Canada: $todayLocal | allShifts=${_allShifts.length}');

    List<Shift> filtered;

    if (_selectedDateFilter == 'Next Scheduled') {
      Shift? activeShift;

      if (_activeShiftId != null) {
        try {
          activeShift =
              _allShifts.firstWhere((s) => s.shiftId == _activeShiftId);
        } catch (_) {}
      }

      final remaining = _allShifts.where((shift) {
        if (shift.shiftId == _activeShiftId) return false;

        if (shift.isBlockChild) return false;
        if (shift.isStandalone) return false;

        final shiftDate = _parseDateLocal(shift.date);
        if (shiftDate == null) return false;

        final startTime = shift.shiftStartTime;
        final endTime = shift.shiftEndTime;

        DateTime start;
        DateTime end;

        try {
          start = DateTime.parse(startTime!);
        } catch (_) {
          start = shiftDate;
        }

        try {
          end = DateTime.parse(endTime!);
        } catch (_) {
          end = shiftDate;
        }

        if (end.isBefore(start)) {
          end = end.add(const Duration(days: 1));
        }

        final status = _normalizeStatus(shift.shiftStatus);

        final todayStart = DateTime(
          todayLocal.year,
          todayLocal.month,
          todayLocal.day,
        );

        final todayEnd = todayStart.add(const Duration(days: 1));

        final matchesDate = end.isAfter(todayStart);

        final matchesStatus = status == 'scheduled' ||
            status == 'assigned' ||
            status == 'accepted';

        return matchesDate && matchesStatus;
      }).toList()
        ..sort((a, b) => _compareShifts(a, b));

      filtered = [
        if (activeShift != null && activeShift.isBlock) activeShift,
        ...remaining
      ];
    } else {
      filtered = _allShifts.where((shift) {
        if (shift.isBlockChild) return false;
        if (shift.isStandalone) return false;

        final shiftDate = _parseDateLocal(shift.date);
        if (shiftDate == null) return false;

        final startTime = shift.shiftStartTime;
        final endTime = shift.shiftEndTime;

        DateTime start;
        DateTime end;

        try {
          start = DateTime.parse(startTime!);
        } catch (_) {
          start = shiftDate;
        }

        try {
          end = DateTime.parse(endTime!);
        } catch (_) {
          end = shiftDate;
        }

        if (end.isBefore(start)) {
          end = end.add(const Duration(days: 1));
        }

        final status = _normalizeStatus(shift.shiftStatus);

        bool matchesDate = false;

        if (_selectedDateFilter == 'Today') {
          final yesterday = todayLocal.subtract(const Duration(days: 1));
          final todayStart =
              DateTime(todayLocal.year, todayLocal.month, todayLocal.day);

          final isToday = shiftDate.year == todayLocal.year &&
              shiftDate.month == todayLocal.month &&
              shiftDate.day == todayLocal.day;

          // Overnight shift that started yesterday but ends sometime today
          final isOvernightFromYesterday = shiftDate.year == yesterday.year &&
              shiftDate.month == yesterday.month &&
              shiftDate.day == yesterday.day &&
              end.isAfter(todayStart);

          matchesDate = isToday || isOvernightFromYesterday;
        } else if (_selectedDateFilter == 'This Week') {
          final startOfWeek =
              todayLocal.subtract(Duration(days: todayLocal.weekday - 1));
          final endOfWeek = startOfWeek.add(const Duration(days: 7));
          matchesDate =
              !shiftDate.isBefore(startOfWeek) && shiftDate.isBefore(endOfWeek);
        } else if (_selectedDateFilter == 'Completed') {
          matchesDate = (status == 'clocked_out' || status == 'cancelled');
        } else if (_selectedDateFilter == 'Find Shifts') {
          if (_fromDate == null || _toDate == null) {
            matchesDate = false;
          } else {
            final from =
                DateTime(_fromDate!.year, _fromDate!.month, _fromDate!.day);
            final to = DateTime(_toDate!.year, _toDate!.month, _toDate!.day);
            final inRange = !shiftDate.isBefore(from) && !shiftDate.isAfter(to);

            // Only scheduled, in-progress, or completed.
            // Exclude cancelled and deleted.
            final allowedStatus = status == 'scheduled' ||
                status == 'clocked_in' ||
                status == 'clocked_out';

            matchesDate = inRange && allowedStatus;
          }
        } else {
          matchesDate = true;
        }

        // Always exclude deleted; for Find Shifts also block cancelled
        final matchesStatus = status != 'deleted' &&
            !(_selectedDateFilter == 'Find Shifts' && status == 'cancelled');

        if (shift.shiftId == 37667) {
          debugPrint('''
TARGET SHIFT

date=${shift.date}
startRaw=${shift.shiftStartTime}
endRaw=${shift.shiftEndTime}

start=$start
end=$end

todayLocal=$todayLocal

matchesDate=$matchesDate
matchesStatus=$matchesStatus
''');
        }

        return matchesDate && matchesStatus;
      }).toList();

      if (_selectedDateFilter == 'Completed') {
        filtered.sort((a, b) => _compareShifts(a, b, descending: true));
      } else {
        filtered.sort((a, b) => _compareShifts(a, b));
      }
    }

    debugPrint("✅ After filtering: ${filtered.length} shift(s)");
    for (var s in filtered) {
      debugPrint(
          "   → Showing shift #${s.shiftId} | ${s.date} | ${s.shiftStatus} | normalized=${_normalizeStatus(s.shiftStatus)}");
    }

    setState(() {
      _filteredShifts = filtered;
    });
  }

  void _onDateFilterChanged(String filter) async {
    if (filter == 'Find Shifts') {
      await _showFindShiftsSheet();
      return;
    }

    setState(() {
      _selectedDateFilter = filter;
    });
    _applyFilters();
  }

  Future<void> _showFindShiftsSheet() async {
    DateTime? tempFrom = _fromDate;
    DateTime? tempTo = _toDate;

    final result = await showModalBottomSheet<Map<String, DateTime>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            void applyPreset(DateTime from, DateTime to) {
              setSheetState(() {
                tempFrom = from;
                tempTo = to;
              });
            }

            Future<void> pickDate(bool isFrom) async {
              final initial = isFrom
                  ? (tempFrom ?? DateTime.now())
                  : (tempTo ?? tempFrom ?? DateTime.now());
              final picked = await showDatePicker(
                context: context,
                initialDate: initial,
                firstDate: DateTime(2020),
                lastDate: DateTime(2100),
                builder: (context, child) {
                  return Theme(
                    data: Theme.of(context).copyWith(
                      colorScheme: const ColorScheme.light(
                        primary: Color(0xFF003D33),
                        onPrimary: Colors.white,
                        onSurface: Color(0xFF1A1A2E),
                      ),
                    ),
                    child: child!,
                  );
                },
              );
              if (picked != null) {
                setSheetState(() {
                  if (isFrom) {
                    tempFrom = picked;
                    if (tempTo != null && tempTo!.isBefore(picked)) {
                      tempTo = picked;
                    }
                  } else {
                    tempTo = picked;
                  }
                });
              }
            }

            final now = DateTime.now();
            final today = DateTime(now.year, now.month, now.day);

            return Container(
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
              ),
              padding: EdgeInsets.only(
                left: 24,
                right: 24,
                top: 20,
                bottom: MediaQuery.of(context).viewInsets.bottom + 24,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.grey.shade300,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    'Find Shifts',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF1A1A2E),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Select a date range to view your shifts',
                    style: TextStyle(
                      fontSize: 13,
                      color: Colors.grey.shade600,
                    ),
                  ),
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      Expanded(
                        child: _buildDateField(
                          label: 'From',
                          value: tempFrom,
                          onTap: () => pickDate(true),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _buildDateField(
                          label: 'To',
                          value: tempTo,
                          onTap: () => pickDate(false),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'Quick select',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.grey.shade600,
                      letterSpacing: 0.5,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _presetChip(
                        'Last 7 days',
                        () => applyPreset(
                            today.subtract(const Duration(days: 6)), today),
                      ),
                      _presetChip(
                        'Last 30 days',
                        () => applyPreset(
                            today.subtract(const Duration(days: 29)), today),
                      ),
                      _presetChip(
                        'This Month',
                        () => applyPreset(
                            DateTime(today.year, today.month, 1), today),
                      ),
                      _presetChip(
                        'Last Month',
                        () {
                          final firstOfThisMonth =
                              DateTime(today.year, today.month, 1);
                          final lastOfLastMonth = firstOfThisMonth
                              .subtract(const Duration(days: 1));
                          final firstOfLastMonth = DateTime(
                              lastOfLastMonth.year, lastOfLastMonth.month, 1);
                          applyPreset(firstOfLastMonth, lastOfLastMonth);
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 28),
                  SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF003D33),
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: Colors.grey.shade300,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: (tempFrom != null && tempTo != null)
                          ? () => Navigator.pop(context, {
                                'from': tempFrom!,
                                'to': tempTo!,
                              })
                          : null,
                      child: const Text(
                        'Search Shifts',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );

    if (result != null) {
      setState(() {
        _selectedDateFilter = 'Find Shifts';
        _fromDate = result['from'];
        _toDate = result['to'];
      });
      _applyFilters();
    }
  }

  Widget _buildDateField({
    required String label,
    required DateTime? value,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        decoration: BoxDecoration(
          color: Colors.grey.shade50,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color:
                value != null ? const Color(0xFF003D33) : Colors.grey.shade200,
            width: 1.5,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: Colors.grey.shade600,
                letterSpacing: 0.5,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.calendar_today_rounded,
                    size: 16,
                    color: value != null
                        ? const Color(0xFF003D33)
                        : Colors.grey.shade400),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    value != null
                        ? DateFormat('MMM d, yyyy').format(value)
                        : 'Select date',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: value != null
                          ? const Color(0xFF1A1A2E)
                          : Colors.grey.shade400,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _presetChip(String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFF003D33).withOpacity(0.08),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: Color(0xFF003D33),
          ),
        ),
      ),
    );
  }

  void _clearFindShiftsRange() {
    setState(() {
      _fromDate = null;
      _toDate = null;
      _selectedDateFilter = 'Today';
    });
    _applyFilters();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFE8F0EE),
      appBar: AppBar(
        title: const Text('My Schedule',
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
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _loadShifts,
        color: const Color(0xFF1A1A2E),
        child: _isLoading
            ? const Center(
                child: CircularProgressIndicator(color: Color(0xFF1A1A2E)))
            : Column(
                children: [
                  // DATE FILTERS
                  Container(
                    width: double.infinity,
                    color: Colors.white,
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _buildDateFilterChip('Today'),
                          const SizedBox(width: 10),
                          _buildDateFilterChip('This Week'),
                          const SizedBox(width: 10),
                          _buildDateFilterChip('Find Shifts'),
                          if (_selectedDateFilter == 'Find Shifts' &&
                              _fromDate != null &&
                              _toDate != null) ...[
                            const SizedBox(width: 10),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 10),
                              decoration: BoxDecoration(
                                color: Colors.blue.shade50,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.blue.shade200),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '${DateFormat('MMM d').format(_fromDate!)} → ${DateFormat('MMM d').format(_toDate!)}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.blue.shade800,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  GestureDetector(
                                    onTap: _clearFindShiftsRange,
                                    child: Icon(
                                      Icons.close_rounded,
                                      size: 16,
                                      color: Colors.blue.shade800,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),

                  // SHIFT LIST
                  Expanded(
                    child: _filteredShifts.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(24),
                                  decoration: const BoxDecoration(
                                    color: Colors.white,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(Icons.calendar_today_rounded,
                                      size: 48, color: Colors.grey.shade300),
                                ),
                                const SizedBox(height: 16),
                                Text(
                                  'No shifts found',
                                  style: TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.grey.shade600,
                                  ),
                                ),
                              ],
                            ),
                          )
                        : ListView(
                            padding: const EdgeInsets.all(24),
                            children: [
                              ..._filteredShifts.map((s) => _buildShiftCard(s)),
                              const SizedBox(height: 40),
                            ],
                          ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildDateFilterChip(String label) {
    final isSelected = _selectedDateFilter == label;
    return GestureDetector(
      onTap: () => _onDateFilterChanged(label),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFF003D33) : Colors.grey.shade100,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? Colors.white : Colors.grey.shade600,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
            fontSize: 14,
          ),
        ),
      ),
    );
  }

  Widget _buildShiftCard(Shift shift) {
    if (shift.isBlock) {
      return _buildBlockParentCard(shift);
    }

    return IndividualShiftCard(
      shift: shift,
      employee: widget.employee,
      onViewTasks: () {
        showDialog(
          context: context,
          builder: (context) => TasksDialog(shift: shift),
        );
      },
      onViewDetails: shift.clientId != null
          ? () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => ClientDetailsScreen(
                    clientId: shift.clientId!,
                    shiftNotes: shift.notes,
                    skills: shift.skills,
                    progressNotes: shift.shiftProgressNote,
                    serviceInstructions: shift.serviceInstructions,
                  ),
                ),
              )
          : null,
    );
  }

  Widget _buildBlockParentCard(Shift shift) {
    final childCount =
        _allShifts.where((s) => s.parentBlockId == shift.shiftId).length;
    final isOvernight = _isOvernightShift(shift);

    return Container(
      margin: const EdgeInsets.only(bottom: 24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Column(
          children: [
            Container(height: 6, color: Colors.purple.shade400),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.purple.shade50,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          'BLOCK',
                          style: TextStyle(
                            color: Colors.purple.shade700,
                            fontWeight: FontWeight.w900,
                            fontSize: 10,
                          ),
                        ),
                      ),
                      if (isOvernight) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.indigo.shade50,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text('🌙',
                                  style: TextStyle(
                                      fontSize: 10,
                                      color: Colors.indigo.shade700)),
                              const SizedBox(width: 4),
                              Text(
                                'OVERNIGHT',
                                style: TextStyle(
                                  color: Colors.indigo.shade700,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 10,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const Spacer(),
                      Text(
                        '#${shift.shiftId}',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: Colors.grey.shade400,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.grey.shade50,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(Icons.grid_view_rounded,
                            color: Colors.purple.shade400, size: 28),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              shift.department ?? 'Block Assignment',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF1A1A2E),
                              ),
                            ),
                            Text(
                              childCount == 1
                                  ? '1 client visit'
                                  : '$childCount client visits',
                              style: TextStyle(
                                  color: Colors.grey.shade600, fontSize: 13),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      Expanded(
                          flex: 2,
                          child: _buildMiniInfo(
                              Icons.calendar_today_rounded,
                              shift.clockFormattedDate,
                              isOvernight ? 'From Date' : 'Date')),
                      const SizedBox(width: 16),
                      Expanded(
                          flex: 3,
                          child: _buildMiniInfo(Icons.access_time_rounded,
                              shift.formattedTimeRange, 'Time')),
                    ],
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF1A1A2E),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      icon: const Icon(Icons.format_list_bulleted_rounded,
                          size: 20),
                      label: const Text(
                        'View Assigned Slots',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (context) => BlockSlotsScreen(
                              blockShift: shift,
                              employee: widget.employee,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMiniInfo(IconData icon, String text, String label) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: Colors.purple.shade400),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(
                    color: Colors.grey.shade500,
                    fontSize: 11,
                    fontWeight: FontWeight.bold)),
          ],
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.only(left: 20),
          child: Text(
            text,
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 14,
              color: Color(0xFF1A1A2E),
            ),
          ),
        ),
      ],
    );
  }
}

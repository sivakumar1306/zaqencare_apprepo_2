import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/employee.dart';
import 'package:nurse_tracking_app/services/session.dart';
import '../main.dart';
import '../widgets/custom_loading_screen.dart';

class ReportsPage extends StatefulWidget {
  final Employee employee;
  const ReportsPage({super.key, required this.employee});

  @override
  State<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends State<ReportsPage> {
  bool _loading = true;
  int _travelTabIndex = 0;

  List<Map<String, dynamic>> _todayTrips = [];
  Map<String, double> _weeklyTravel = {};

  @override
  void initState() {
    super.initState();
    _loadTravel();
  }

  Future<void> _loadTravel() async {
    if (mounted) setState(() => _loading = true);
    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) {
        if (mounted) setState(() => _loading = false);
        return;
      }

      final toronto = DateTime.now().toUtc().subtract(const Duration(hours: 4));
      final todayStr = DateFormat('yyyy-MM-dd').format(toronto);

      final todayRaw = await supabase
          .from('travel_logs')
          .select(
              'id, route_distance_km, created_at, from_shift_id, to_shift_id')
          .eq('emp_id', empId)
          .gte('created_at', '${todayStr}T00:00:00Z')
          .lte('created_at', '${todayStr}T23:59:59Z')
          .not('route_distance_km', 'is', null)
          .order('created_at', ascending: true);

      final List<Map<String, dynamic>> todayTrips = [];

      for (final row in todayRaw as List) {
        final km = (row['route_distance_km'] as num?)?.toDouble() ?? 0.0;
        final fromShiftId = row['from_shift_id'] as int?;
        final toShiftId = row['to_shift_id'] as int?;

        String fromClient = 'Unknown';
        String toClient = 'Unknown';
        String? blockName;
        int? blockId;
        int? fromShiftIdDisplay = fromShiftId;
        int? toShiftIdDisplay = toShiftId;

        // Fetch from-shift: client name + parent block info
        try {
          if (fromShiftId != null) {
            final fromShift = await supabase
                .from('shift')
                .select('client_id, parent_block_id, department')
                .eq('shift_id', fromShiftId)
                .maybeSingle();

            final clientId = fromShift?['client_id'];
            if (clientId != null) {
              final client = await supabase
                  .from('client_final')
                  .select('name')
                  .eq('id', clientId)
                  .maybeSingle();
              fromClient = client?['name'] ?? 'Unknown';
            }

            // Get block info from from-shift's parent
            final parentId = fromShift?['parent_block_id'] as int?;
            if (parentId != null) {
              blockId = parentId;
              final block = await supabase
                  .from('shift')
                  .select('department')
                  .eq('shift_id', parentId)
                  .maybeSingle();
              blockName = block?['department'] as String?;
            }
          }
        } catch (_) {}

        // Fetch to-shift: client name
        try {
          if (toShiftId != null) {
            final toShift = await supabase
                .from('shift')
                .select('client_id')
                .eq('shift_id', toShiftId)
                .maybeSingle();
            final clientId = toShift?['client_id'];
            if (clientId != null) {
              final client = await supabase
                  .from('client_final')
                  .select('name')
                  .eq('id', clientId)
                  .maybeSingle();
              toClient = client?['name'] ?? 'Unknown';
            }
          }
        } catch (_) {}

        todayTrips.add({
          'fromClient': fromClient,
          'toClient': toClient,
          'km': km,
          'blockName': blockName,
          'blockId': blockId,
          'fromShiftId': fromShiftIdDisplay,
          'toShiftId': toShiftIdDisplay,
        });
      }

      // ── THIS WEEK ────────────────────────────────────────────────
      final weekday = toronto.weekday;
      final monday = toronto.subtract(Duration(days: weekday - 1));
      final mondayStr = DateFormat('yyyy-MM-dd').format(monday);
      final sundayStr =
          DateFormat('yyyy-MM-dd').format(monday.add(const Duration(days: 6)));

      final weekRaw = await supabase
          .from('travel_logs')
          .select('route_distance_km, created_at')
          .eq('emp_id', empId)
          .gte('created_at', '${mondayStr}T00:00:00Z')
          .lte('created_at', '${sundayStr}T23:59:59Z')
          .not('route_distance_km', 'is', null);

      final dayNames = [
        'Monday',
        'Tuesday',
        'Wednesday',
        'Thursday',
        'Friday',
        'Saturday',
        'Sunday',
      ];
      final Map<String, double> weekly = {
        for (final d in dayNames) d: 0.0,
        'total': 0.0,
      };

      for (final row in weekRaw as List) {
        final km = (row['route_distance_km'] as num?)?.toDouble() ?? 0.0;
        final dt = DateTime.tryParse(row['created_at'].toString());
        if (dt == null) continue;
        final dayName = dayNames[dt.weekday - 1];
        weekly[dayName] = (weekly[dayName] ?? 0.0) + km;
        weekly['total'] = (weekly['total'] ?? 0.0) + km;
      }

      if (mounted) {
        setState(() {
          _todayTrips = todayTrips;
          _weeklyTravel = weekly;
          _loading = false;
        });
      }
    } catch (e) {
      debugPrint('❌ Travel load error: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F7FA),
      appBar: AppBar(
        title: const Text(
          'Travel KMs',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 20,
            color: Colors.white,
            letterSpacing: -0.3,
          ),
        ),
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
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded, color: Colors.white),
            onPressed: _loadTravel,
          ),
        ],
      ),
      body: _loading
          ? const CustomLoadingScreen(
              message: 'Loading travel data...',
              isOverlay: true,
            )
          : RefreshIndicator(
              color: const Color(0xFF1A73E8),
              onRefresh: _loadTravel,
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildTabRow(),
                    const SizedBox(height: 16),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 250),
                      child: _travelTabIndex == 0
                          ? _buildTodayContent()
                          : _buildWeekContent(),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _buildTabRow() {
    return Row(
      children: [
        _Tab(
          label: 'Today',
          selected: _travelTabIndex == 0,
          onTap: () => setState(() => _travelTabIndex = 0),
        ),
        const SizedBox(width: 12),
        _Tab(
          label: 'This Week',
          selected: _travelTabIndex == 1,
          onTap: () => setState(() => _travelTabIndex = 1),
        ),
      ],
    );
  }

  Widget _buildTodayContent() {
    final totalKm = _todayTrips.fold<double>(
        0.0, (s, t) => s + ((t['km'] as num?)?.toDouble() ?? 0.0));
    return Column(
      key: const ValueKey('today'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SummaryCard(
          km: totalKm,
          subtitle:
              '${_todayTrips.length} ${_todayTrips.length == 1 ? 'trip' : 'trips'} today',
        ),
        const SizedBox(height: 16),
        if (_todayTrips.isEmpty)
          const _EmptyState(
            message:
                'No route distance recorded today.\nTrips appear after clocking in with the Directions API active.',
          )
        else
          ..._todayTrips.map((t) => _TripCard(
                from: t['fromClient'] as String,
                to: t['toClient'] as String,
                km: (t['km'] as num).toDouble(),
                blockName: t['blockName'] as String?,
                blockId: t['blockId'] as int?,
                fromShiftId: t['fromShiftId'] as int?,
                toShiftId: t['toShiftId'] as int?,
              )),
      ],
    );
  }

  Widget _buildWeekContent() {
    final totalKm = _weeklyTravel['total'] ?? 0.0;
    const dayOrder = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ];
    final todayName = DateFormat('EEEE').format(DateTime.now());
    return Column(
      key: const ValueKey('week'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SummaryCard(
          km: totalKm,
          subtitle: "This week's route distance",
        ),
        const SizedBox(height: 16),
        ...dayOrder.map((day) => _DayRow(
              day: day,
              km: _weeklyTravel[day] ?? 0.0,
              isToday: day == todayName,
            )),
      ],
    );
  }
}

// ─── Widgets ─────────────────────────────────────────────────────────────────

class _Tab extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _Tab(
      {required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            gradient: selected
                ? const LinearGradient(
                    colors: [Color(0xFF1A73E8), Color(0xFF0D47A1)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  )
                : null,
            color: selected ? null : Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? Colors.transparent : const Color(0xFFE0E0E0),
            ),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: const Color(0xFF1A73E8).withValues(alpha: 0.3),
                      blurRadius: 8,
                      offset: const Offset(0, 3),
                    )
                  ]
                : null,
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: selected ? Colors.white : Colors.grey.shade600,
            ),
          ),
        ),
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  final double km;
  final String subtitle;
  const _SummaryCard({required this.km, required this.subtitle});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF1A73E8), Color(0xFF0D47A1)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1A73E8).withValues(alpha: 0.25),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(16),
            ),
            child:
                const Icon(Icons.route_rounded, color: Colors.white, size: 28),
          ),
          const SizedBox(width: 20),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    km.toStringAsFixed(1),
                    style: const TextStyle(
                      fontSize: 38,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                      height: 1,
                      letterSpacing: -1,
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.only(bottom: 5, left: 5),
                    child: Text('km',
                        style: TextStyle(
                            fontSize: 16,
                            color: Colors.white70,
                            fontWeight: FontWeight.w500)),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(subtitle,
                  style: const TextStyle(
                      fontSize: 13,
                      color: Colors.white70,
                      fontWeight: FontWeight.w400)),
            ],
          ),
        ],
      ),
    );
  }
}

class _TripCard extends StatelessWidget {
  final String from;
  final String to;
  final double km;
  final String? blockName;
  final int? blockId;
  final int? fromShiftId;
  final int? toShiftId;

  const _TripCard({
    required this.from,
    required this.to,
    required this.km,
    this.blockName,
    this.blockId,
    this.fromShiftId,
    this.toShiftId,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 10,
              offset: const Offset(0, 3)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Block header ──────────────────────────────────────
          if (blockName != null || blockId != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1A73E8).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.grid_view_rounded,
                            size: 12, color: Color(0xFF1A73E8)),
                        const SizedBox(width: 4),
                        Text(
                          blockName ?? 'Payroll Block',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF1A73E8),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (blockId != null) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade100,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '#$blockId',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),

          // ── Route row ─────────────────────────────────────────
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFF1A73E8).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.directions_car_rounded,
                    color: Color(0xFF1A73E8), size: 20),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(from,
                        style: const TextStyle(
                            fontSize: 13,
                            color: Color(0xFF6B7280),
                            fontWeight: FontWeight.w400),
                        overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        const Icon(Icons.arrow_downward_rounded,
                            size: 12, color: Color(0xFF1A73E8)),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(to,
                              style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF1A1A2E)),
                              overflow: TextOverflow.ellipsis),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xFF1A73E8).withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text('${km.toStringAsFixed(1)} km',
                    style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF1A73E8))),
              ),
            ],
          ),

          // ── Shift ID chips ────────────────────────────────────
          if (fromShiftId != null || toShiftId != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                children: [
                  if (fromShiftId != null)
                    _ShiftChip(label: 'From #$fromShiftId'),
                  if (fromShiftId != null && toShiftId != null)
                    const SizedBox(width: 6),
                  if (toShiftId != null) _ShiftChip(label: 'To #$toShiftId'),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ShiftChip extends StatelessWidget {
  final String label;
  const _ShiftChip({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.grey.shade100,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: Colors.grey.shade600,
        ),
      ),
    );
  }
}

class _DayRow extends StatelessWidget {
  final String day;
  final double km;
  final bool isToday;
  const _DayRow({required this.day, required this.km, required this.isToday});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: isToday
            ? const Color(0xFF1A73E8).withValues(alpha: 0.06)
            : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isToday
              ? const Color(0xFF1A73E8).withValues(alpha: 0.25)
              : Colors.transparent,
        ),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.03),
              blurRadius: 8,
              offset: const Offset(0, 2)),
        ],
      ),
      child: Row(
        children: [
          if (isToday)
            Container(
              width: 6,
              height: 6,
              margin: const EdgeInsets.only(right: 10),
              decoration: const BoxDecoration(
                  color: Color(0xFF1A73E8), shape: BoxShape.circle),
            ),
          Expanded(
            child: Text(
              day,
              style: TextStyle(
                fontSize: 15,
                fontWeight: isToday ? FontWeight.w600 : FontWeight.w400,
                color:
                    isToday ? const Color(0xFF1A1A2E) : const Color(0xFF6B7280),
              ),
            ),
          ),
          Text(
            km > 0 ? '${km.toStringAsFixed(1)} km' : '—',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: km > 0 ? const Color(0xFF1A73E8) : const Color(0xFFCBD5E1),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final String message;
  const _EmptyState({required this.message});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.03), blurRadius: 10),
        ],
      ),
      child: Column(
        children: [
          Icon(Icons.route_rounded, size: 48, color: Colors.grey.shade300),
          const SizedBox(height: 16),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 14, color: Colors.grey.shade400, height: 1.5),
          ),
        ],
      ),
    );
  }
}

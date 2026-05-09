import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:fl_chart/fl_chart.dart';
import '../models/employee.dart';
import 'package:nurse_tracking_app/services/session.dart';
import '../main.dart';
import '../services/analytics_service.dart';
import '../services/travel_analytics_service.dart';
import '../widgets/custom_loading_screen.dart';

// Design palette from the Performance Reports Mobile design
class _DesignColors {
  static const Color bg = Color(0xFFF4EFE6);
  static const Color cardBg = Color(0xFFFBF8F1);
  static const Color headerBg = Color(0xFFFBF5EA);
  static const Color headerBorder = Color(0xFFF1DCC5);
  static const Color textDark = Color(0xFF1C1917);
  static const Color textMuted = Color(0xFF7A736A);
  static const Color accent = Color(0xFFC26E3D);
  static const Color accentLight = Color(0xFFF5E6D8);
}

class ReportsPage extends StatefulWidget {
  final Employee employee;
  const ReportsPage({super.key, required this.employee});

  @override
  State<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends State<ReportsPage>
    with SingleTickerProviderStateMixin {
  bool _loading = true;
  int _completed = 0;
  int _inProgress = 0;
  int _cancelled = 0;
  int _tasksCompleted = 0;
  double _totalHours = 0;
  double _overtimeHours = 0;
  double _monthlyHours = 0;
  List<double> _dailyHours = [];
  List<String> _days = [];

  // Travel data
  List<Map<String, dynamic>> _todayTrips = [];
  Map<String, double> _weeklyTravel = {};
  int _travelTabIndex = 0; // 0 = Today, 1 = This Week

  @override
  void initState() {
    super.initState();
    _loadReports();
  }

  Future<void> _loadReports() async {
    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) {
        if (mounted) {
          context.showSnackBar('Session expired. Please login again.',
              isError: true);
        }
        setState(() => _loading = false);
        return;
      }

      // Load all data concurrently
      final results = await Future.wait([
        AnalyticsService.getPerformanceMetrics(empId),
        TravelAnalyticsService.getTodayTravelBreakdown(),
        TravelAnalyticsService.getWeeklyTravelBreakdown(),
      ]);

      final metrics = results[0] as Map<String, dynamic>;
      final todayTrips = results[1] as List<Map<String, dynamic>>;
      final weeklyTravel = results[2] as Map<String, double>;

      // Map days (past 7 days)
      List<double> dailyHours = [];
      List<String> days = [];
      Map<String, double> dayMap = {};

      final now = DateTime.now();
      for (int i = 6; i >= 0; i--) {
        final date = now.subtract(Duration(days: i));
        final dateStr = DateFormat('yyyy-MM-dd').format(date);
        final dayStr = DateFormat('E').format(date);
        days.add(dayStr);
        dayMap[dateStr] = 0.0;
      }

      final weeklyActivity = metrics['weeklyActivity'] as List;
      for (var row in weeklyActivity) {
        if (dayMap.containsKey(row['date'])) {
          dayMap[row['date']] = (row['total_hours'] ?? 0).toDouble();
        }
      }

      dailyHours = [];
      for (int i = 6; i >= 0; i--) {
        final date = now.subtract(Duration(days: i));
        final dateStr = DateFormat('yyyy-MM-dd').format(date);
        dailyHours.add(dayMap[dateStr] ?? 0.0);
      }

      setState(() {
        _completed = metrics['completedShifts'] ?? 0;
        _inProgress = metrics['shiftDistribution']['in_progress'] ?? 0;
        _cancelled = metrics['shiftDistribution']['cancelled'] ?? 0;
        _tasksCompleted = metrics['tasksCompleted'] ?? 0;
        _totalHours = metrics['totalHours'] ?? 0;
        _overtimeHours = metrics['overtimeHours'] ?? 0;
        _monthlyHours = metrics['monthlyHours'] ?? 0;
        _dailyHours = dailyHours;
        _days = days;
        _todayTrips = todayTrips;
        _weeklyTravel = weeklyTravel;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        context.showSnackBar("Error loading reports: $e", isError: true);
      }
      setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _DesignColors.bg,
      appBar: AppBar(
        title: const Text(
          'Performance Reports',
          style: TextStyle(
            color: _DesignColors.textDark,
            fontWeight: FontWeight.w600,
            fontSize: 18,
          ),
        ),
        elevation: 0,
        backgroundColor: _DesignColors.bg,
        iconTheme: const IconThemeData(color: _DesignColors.textDark),
      ),
      body: _loading
          ? const CustomLoadingScreen(
              message: 'Loading reports...',
              isOverlay: true,
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildTravelSection(),
                  const SizedBox(height: 28),
                  _buildKeyMetrics(),
                  const SizedBox(height: 28),
                  _buildWeeklyActivity(),
                  const SizedBox(height: 28),
                  _buildShiftDistribution(),
                  const SizedBox(height: 30),
                ],
              ),
            ),
    );
  }

  // ═══════════════════════════════════════════════════════════
  // TRAVEL BREAKDOWN SECTION (Design-inspired)
  // ═══════════════════════════════════════════════════════════
  Widget _buildTravelSection() {
    return Container(
      decoration: BoxDecoration(
        color: _DesignColors.cardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _DesignColors.headerBorder.withValues(alpha: 0.4)),
        boxShadow: [
          BoxShadow(
            color: Colors.brown.withValues(alpha: 0.06),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        children: [
          // Header with "Travel" title
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            decoration: BoxDecoration(
              color: _DesignColors.headerBg,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
              border: Border(
                bottom: BorderSide(color: _DesignColors.headerBorder.withValues(alpha: 0.5)),
              ),
            ),
            child: const Text(
              'Travel',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w500,
                color: _DesignColors.textDark,
                letterSpacing: 0.3,
              ),
            ),
          ),

          // Tab bar: Today / This Week
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
            child: Row(
              children: [
                _buildTravelTab('Today', 0),
                const SizedBox(width: 10),
                _buildTravelTab('This Week', 1),
              ],
            ),
          ),

          // Content based on selected tab
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 250),
              child: _travelTabIndex == 0
                  ? _buildTodayTravel()
                  : _buildWeeklyTravel(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTravelTab(String label, int index) {
    final isSelected = _travelTabIndex == index;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _travelTabIndex = index),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: isSelected ? _DesignColors.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected
                  ? _DesignColors.accent
                  : _DesignColors.textMuted.withValues(alpha: 0.3),
            ),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: isSelected ? Colors.white : _DesignColors.textMuted,
            ),
          ),
        ),
      ),
    );
  }

  // ── Today's Travel ──
  Widget _buildTodayTravel() {
    final totalKm = _todayTrips.fold<double>(
        0.0, (sum, t) => sum + ((t['km'] as num?)?.toDouble() ?? 0.0));

    return Column(
      key: const ValueKey('today'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        // Total km for today
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              totalKm.toStringAsFixed(1),
              style: const TextStyle(
                fontSize: 36,
                fontWeight: FontWeight.w500,
                color: _DesignColors.textDark,
                height: 1,
              ),
            ),
            const SizedBox(width: 6),
            const Padding(
              padding: EdgeInsets.only(bottom: 4),
              child: Text(
                'km',
                style: TextStyle(
                  fontSize: 16,
                  color: _DesignColors.textMuted,
                  fontWeight: FontWeight.w400,
                ),
              ),
            ),
            const Spacer(),
            Text(
              '${_todayTrips.length} ${_todayTrips.length == 1 ? 'trip' : 'trips'}',
              style: TextStyle(
                fontSize: 13,
                color: _DesignColors.textMuted.withValues(alpha: 0.8),
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),

        // Trip cards
        if (_todayTrips.isEmpty)
          _buildEmptyState('No travel recorded today')
        else
          ..._todayTrips.map((trip) => _buildTripCard(trip)),
      ],
    );
  }

  Widget _buildTripCard(Map<String, dynamic> trip) {
    final from = trip['fromClient'] ?? 'Client';
    final to = trip['toClient'] ?? 'Client';
    final km = (trip['km'] as num?)?.toDouble() ?? 0.0;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _DesignColors.textDark.withValues(alpha: 0.06)),
      ),
      child: Row(
        children: [
          // Route icon
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: _DesignColors.accentLight,
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(
              Icons.route_rounded,
              size: 18,
              color: _DesignColors.accent,
            ),
          ),
          const SizedBox(width: 12),
          // Client A → Client B
          Expanded(
            child: Text(
              '$from → $to',
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: _DesignColors.textDark,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          // Km
          Text(
            '${km.toStringAsFixed(1)} km',
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: _DesignColors.textDark,
            ),
          ),
        ],
      ),
    );
  }

  // ── This Week's Travel ──
  Widget _buildWeeklyTravel() {
    final dayOrder = [
      'Sunday', 'Monday', 'Tuesday', 'Wednesday',
      'Thursday', 'Friday', 'Saturday',
    ];
    final totalKm = _weeklyTravel['total'] ?? 0.0;

    return Column(
      key: const ValueKey('week'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        // Total km for the week
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              totalKm.toStringAsFixed(1),
              style: const TextStyle(
                fontSize: 36,
                fontWeight: FontWeight.w500,
                color: _DesignColors.textDark,
                height: 1,
              ),
            ),
            const SizedBox(width: 6),
            const Padding(
              padding: EdgeInsets.only(bottom: 4),
              child: Text(
                'km total',
                style: TextStyle(
                  fontSize: 16,
                  color: _DesignColors.textMuted,
                  fontWeight: FontWeight.w400,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),

        // Day-wise breakdown
        ...dayOrder.map((day) {
          final km = _weeklyTravel[day] ?? 0.0;
          final isToday = DateFormat('EEEE').format(DateTime.now()) == day;
          return _buildDayRow(day, km, isToday: isToday);
        }),
      ],
    );
  }

  Widget _buildDayRow(String day, double km, {bool isToday = false}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: isToday ? _DesignColors.accentLight.withValues(alpha: 0.6) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isToday
              ? _DesignColors.accent.withValues(alpha: 0.3)
              : _DesignColors.textDark.withValues(alpha: 0.06),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              if (isToday)
                Container(
                  width: 6,
                  height: 6,
                  margin: const EdgeInsets.only(right: 8),
                  decoration: const BoxDecoration(
                    color: _DesignColors.accent,
                    shape: BoxShape.circle,
                  ),
                ),
              Text(
                day,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: isToday ? FontWeight.w600 : FontWeight.w400,
                  color: isToday ? _DesignColors.textDark : _DesignColors.textMuted,
                ),
              ),
            ],
          ),
          Text(
            '${km.toStringAsFixed(1)} km',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: km > 0 ? _DesignColors.textDark : _DesignColors.textMuted.withValues(alpha: 0.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(String message) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 24),
      width: double.infinity,
      child: Column(
        children: [
          Icon(Icons.directions_car_outlined,
              size: 36, color: _DesignColors.textMuted.withValues(alpha: 0.4)),
          const SizedBox(height: 8),
          Text(
            message,
            style: TextStyle(
              fontSize: 13,
              color: _DesignColors.textMuted.withValues(alpha: 0.6),
            ),
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════
  // KEY METRICS SECTION
  // ═══════════════════════════════════════════════════════════
  Widget _buildKeyMetrics() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Key Metrics',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: _DesignColors.textMuted,
          ),
        ),
        const SizedBox(height: 12),
        Row(children: [
          _MetricCard(
              title: "Total Hours",
              value: "${_totalHours.toStringAsFixed(1)}h",
              color: _DesignColors.accent,
              icon: Icons.timer),
          const SizedBox(width: 12),
          _MetricCard(
              title: "Overtime",
              value: "${_overtimeHours.toStringAsFixed(1)}h",
              color: Colors.orange.shade700,
              icon: Icons.access_time_filled),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          _MetricCard(
              title: "This Month",
              value: "${_monthlyHours.toStringAsFixed(1)}h",
              color: Colors.purple.shade600,
              icon: Icons.calendar_month),
          const SizedBox(width: 12),
          _MetricCard(
              title: "Completed",
              value: "$_completed",
              color: Colors.green.shade600,
              icon: Icons.task_alt),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          _MetricCard(
              title: "Tasks Done",
              value: "$_tasksCompleted",
              color: Colors.blue.shade600,
              icon: Icons.assignment_turned_in),
          const Expanded(child: SizedBox()),
        ]),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════
  // WEEKLY ACTIVITY CHART
  // ═══════════════════════════════════════════════════════════
  Widget _buildWeeklyActivity() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('Weekly Activity',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600,
                    color: _DesignColors.textMuted)),
            Row(children: [
              Container(width: 10, height: 10,
                  decoration: const BoxDecoration(
                      color: _DesignColors.accent, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              const Text('Hours', style: TextStyle(fontSize: 12,
                  color: _DesignColors.textMuted, fontWeight: FontWeight.w500)),
            ]),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          height: 220,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: _DesignColors.cardBg,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: _DesignColors.headerBorder.withValues(alpha: 0.4)),
          ),
          child: BarChart(
            BarChartData(
              barGroups: _getBarGroups(),
              gridData: const FlGridData(show: false),
              borderData: FlBorderData(show: false),
              titlesData: FlTitlesData(
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    getTitlesWidget: (value, meta) {
                      if (value.toInt() < _days.length) {
                        return Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(_days[value.toInt()],
                              style: const TextStyle(
                                  color: _DesignColors.textMuted,
                                  fontWeight: FontWeight.w500, fontSize: 11)),
                        );
                      }
                      return const Text('');
                    },
                  ),
                ),
                leftTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false)),
                topTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false)),
                rightTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false)),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ═══════════════════════════════════════════════════════════
  // SHIFT DISTRIBUTION
  // ═══════════════════════════════════════════════════════════
  Widget _buildShiftDistribution() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Shift Distribution',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600,
                color: _DesignColors.textMuted)),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: _DesignColors.cardBg,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: _DesignColors.headerBorder.withValues(alpha: 0.4)),
          ),
          child: Column(children: [
            SizedBox(
              height: 220,
              child: PieChart(PieChartData(
                sections: _getPieSections(),
                sectionsSpace: 4,
                centerSpaceRadius: 45,
                centerSpaceColor: _DesignColors.cardBg,
              )),
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _LegendDot(color: Colors.green.shade400, label: 'Completed'),
                _LegendDot(color: Colors.amber.shade400, label: 'In Progress'),
                _LegendDot(color: Colors.red.shade400, label: 'Cancelled'),
              ],
            ),
          ]),
        ),
      ],
    );
  }

  List<PieChartSectionData> _getPieSections() {
    final total = _completed + _inProgress + _cancelled;
    if (total == 0) return [];
    return [
      PieChartSectionData(value: _completed.toDouble(), title: '$_completed',
          color: Colors.green.shade400, radius: 55,
          titleStyle: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 13)),
      PieChartSectionData(value: _inProgress.toDouble(), title: '$_inProgress',
          color: Colors.amber.shade400, radius: 50,
          titleStyle: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 13)),
      PieChartSectionData(value: _cancelled.toDouble(), title: '$_cancelled',
          color: Colors.red.shade400, radius: 45,
          titleStyle: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 13)),
    ];
  }

  List<BarChartGroupData> _getBarGroups() {
    return List.generate(_dailyHours.length, (index) {
      return BarChartGroupData(x: index, barRods: [
        BarChartRodData(
          toY: _dailyHours[index],
          color: _DesignColors.accent,
          width: 14,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
          backDrawRodData: BackgroundBarChartRodData(
            show: true, toY: 12,
            color: _DesignColors.headerBorder.withValues(alpha: 0.3),
          ),
        ),
      ]);
    });
  }
}

// ═══════════════════════════════════════════════════════════
// REUSABLE WIDGETS
// ═══════════════════════════════════════════════════════════

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;
  const _LegendDot({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      Container(width: 10, height: 10,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
      const SizedBox(width: 6),
      Text(label, style: const TextStyle(fontWeight: FontWeight.w500,
          fontSize: 12, color: _DesignColors.textMuted)),
    ]);
  }
}

class _MetricCard extends StatelessWidget {
  final String title;
  final String value;
  final Color color;
  final IconData icon;
  const _MetricCard({
    required this.title, required this.value,
    required this.color, required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: _DesignColors.cardBg,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: _DesignColors.headerBorder.withValues(alpha: 0.4)),
          boxShadow: [
            BoxShadow(
              color: Colors.brown.withValues(alpha: 0.04),
              blurRadius: 8,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: color, size: 18),
            ),
            const SizedBox(height: 12),
            Text(value, style: const TextStyle(
                fontSize: 20, fontWeight: FontWeight.w600,
                color: _DesignColors.textDark)),
            const SizedBox(height: 4),
            Text(title, style: const TextStyle(
                fontSize: 12, color: _DesignColors.textMuted)),
          ],
        ),
      ),
    );
  }
}

import '../main.dart';
import 'package:intl/intl.dart';
import 'session.dart';

/// Service to fetch travel log analytics for the Performance Reports page.
class TravelAnalyticsService {
  /// Fetches today's travel breakdown: list of trip segments with
  /// from/to client first names + km.
  /// Returns a list of maps: { 'fromClient': 'Margaret', 'toClient': 'Albert', 'km': 12.5 }
  static Future<List<Map<String, dynamic>>> getTodayTravelBreakdown() async {
    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) return [];

      final nowLocal = DateTime.now();
      final startLocal = DateTime(nowLocal.year, nowLocal.month, nowLocal.day);
      final endLocal = startLocal.add(const Duration(days: 1));

      // Query travel_logs for today (timezone-safe range)
      final response = await supabase
          .from('travel_logs')
          .select('''
            id,
            from_shift_id,
            to_shift_id,
            route_distance_km,
            straight_distance_km,
            estimated_minutes,
            created_at
          ''')
          .eq('emp_id', empId)
          .gte('created_at', startLocal.toUtc().toIso8601String())
          .lt('created_at', endLocal.toUtc().toIso8601String())
          .order('created_at', ascending: true);

      if (response.isEmpty) return [];

      // Collect unique shift IDs
      final Set<int> shiftIds = {};
      for (var row in response) {
        if (row['from_shift_id'] != null) shiftIds.add(row['from_shift_id'] as int);
        if (row['to_shift_id'] != null) shiftIds.add(row['to_shift_id'] as int);
      }

      // Fetch shift → client_id mapping
      final shiftsResponse = await supabase
          .from('shift')
          .select('shift_id, client_id')
          .inFilter('shift_id', shiftIds.toList());

      final Map<int, int?> shiftToClient = {};
      final Set<int> clientIds = {};
      for (var s in shiftsResponse) {
        final shiftId = s['shift_id'] as int;
        final clientId = s['client_id'] as int?;
        shiftToClient[shiftId] = clientId;
        if (clientId != null) clientIds.add(clientId);
      }

      // Fetch client names
      final clientsResponse = clientIds.isNotEmpty
          ? await supabase
              .from('client_final')
              .select('id, first_name, last_name, name')
              .inFilter('id', clientIds.toList())
          : [];

      final Map<int, String> clientNames = {};
      for (var c in clientsResponse) {
        final id = c['id'] as int;
        final firstName = c['first_name']?.toString() ?? '';
        final name = c['name']?.toString() ?? '';
        clientNames[id] = firstName.isNotEmpty ? firstName : (name.isNotEmpty ? name : 'Client');
      }

      // Build result
      final List<Map<String, dynamic>> trips = [];
      for (var row in response) {
        final fromShiftId = row['from_shift_id'] as int?;
        final toShiftId = row['to_shift_id'] as int?;

        final fromClientId = fromShiftId != null ? shiftToClient[fromShiftId] : null;
        final toClientId = toShiftId != null ? shiftToClient[toShiftId] : null;

        final fromName = fromClientId != null ? (clientNames[fromClientId] ?? 'Client') : 'Client';
        final toName = toClientId != null ? (clientNames[toClientId] ?? 'Client') : 'Client';

        // Prefer route_distance_km, fallback to straight
        final km = (row['route_distance_km'] as num?)?.toDouble()
            ?? (row['straight_distance_km'] as num?)?.toDouble()
            ?? 0.0;

        trips.add({
          'fromClient': fromName,
          'toClient': toName,
          'km': km,
          'estimatedMinutes': (row['estimated_minutes'] as num?)?.toDouble(),
        });
      }

      return trips;
    } catch (e) {
      print('Error fetching today travel breakdown: $e');
      return [];
    }
  }

  /// Fetches this week's travel breakdown: day-wise total km.
  /// Returns a map: { 'Sunday': 12.5, 'Monday': 8.3, ... 'Saturday': 0.0, 'total': 45.2 }
  static Future<Map<String, double>> getWeeklyTravelBreakdown() async {
    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) return _emptyWeek();

      // Get start of the current week (Sunday) in local time
      final nowLocal = DateTime.now();
      final weekday = nowLocal.weekday; // Monday=1 ... Sunday=7
      final sunday = nowLocal.subtract(Duration(days: weekday % 7));
      final startOfWeekLocal = DateTime(sunday.year, sunday.month, sunday.day);
      final endOfWeekLocal = startOfWeekLocal.add(const Duration(days: 7)); // Next Sunday 00:00

      final response = await supabase
          .from('travel_logs')
          .select('route_distance_km, straight_distance_km, created_at')
          .eq('emp_id', empId)
          .gte('created_at', startOfWeekLocal.toUtc().toIso8601String())
          .lt('created_at', endOfWeekLocal.toUtc().toIso8601String())
          .order('created_at', ascending: true);

      // Initialize day map
      final Map<String, double> dayTotals = {
        'Sunday': 0.0,
        'Monday': 0.0,
        'Tuesday': 0.0,
        'Wednesday': 0.0,
        'Thursday': 0.0,
        'Friday': 0.0,
        'Saturday': 0.0,
      };

      double total = 0.0;

      for (var row in response) {
        final createdAt = row['created_at']?.toString();
        if (createdAt == null) continue;

        final date = DateTime.tryParse(createdAt)?.toLocal();
        if (date == null) continue;

        final dayName = DateFormat('EEEE').format(date);
        final km = (row['route_distance_km'] as num?)?.toDouble()
            ?? (row['straight_distance_km'] as num?)?.toDouble()
            ?? 0.0;

        if (dayTotals.containsKey(dayName)) {
          dayTotals[dayName] = dayTotals[dayName]! + km;
        }
        total += km;
      }

      dayTotals['total'] = total;
      return dayTotals;
    } catch (e) {
      print('Error fetching weekly travel breakdown: $e');
      return _emptyWeek();
    }
  }

  static Map<String, double> _emptyWeek() {
    return {
      'Sunday': 0.0,
      'Monday': 0.0,
      'Tuesday': 0.0,
      'Wednesday': 0.0,
      'Thursday': 0.0,
      'Friday': 0.0,
      'Saturday': 0.0,
      'total': 0.0,
    };
  }
}

import 'package:supabase_flutter/supabase_flutter.dart';
import 'session.dart';

class ReportService {
  static const String _edgeFunctionName = 'submit-report';

  /// Submits a report to the Supabase Edge Function
  /// [type] can be 'injury', 'incident', or 'hazard'
  /// [empId] is the employee ID of the reporter
  /// [data] is the payload matching the table schema
  static Future<bool> submitReport({
    required String type,
    required int empId,
    required Map<String, dynamic> data,
  }) async {
    try {
      final supabase = Supabase.instance.client;
      final token = await SessionManager.getToken();
      
      final response = await supabase.functions.invoke(
        _edgeFunctionName,
        headers: {
          if (token != null) 'X-Flask-Token': token,
        },
        body: {
          'report_type': type,
          'emp_id': empId,
          'data': data,
        },
      );

      if (response.status == 200) {
        final Map<String, dynamic> result = response.data;
        return result['ok'] == true;
      }
      
      return false;
    } catch (e) {
      print('❌ ReportService Error: $e');
      return false;
    }
  }
}

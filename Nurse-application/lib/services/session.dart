import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SessionManager {
  static const String _keyToken = 'auth_token';
  static const String _keyEmpId = 'logged_in_emp_id';
  static const String _keyEmpRole = 'emp_role';
  static const String _keyFirstName = 'first_name';
  static const String _keyLastName = 'last_name';
  static const String _keyEmail = 'email';

  static int? _empId;
  static String? _token;

  /// ✅ Save full user session
  static Future<void> saveSession({
    required String token,
    required int empId,
    required String empRole,
    required String firstName,
    required String lastName,
    required String email,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    
    _token = token;
    _empId = empId;

    await prefs.setString(_keyToken, token);
    await prefs.setInt(_keyEmpId, empId);
    await prefs.setString(_keyEmpRole, empRole);
    await prefs.setString(_keyFirstName, firstName);
    await prefs.setString(_keyLastName, lastName);
    await prefs.setString(_keyEmail, email);

    debugPrint('✅ Session saved for $firstName $lastName (ID: $empId)');
  }

  /// ✅ Clear session on logout
  static Future<void> clearSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear(); // Clear all auth data
    _empId = null;
    _token = null;
    debugPrint('🚪 Session cleared');
  }

  /// ✅ Check if any user is logged in
  static Future<bool> isLoggedIn() async {
    final token = await getToken();
    return token != null && token.isNotEmpty;
  }

  /// ✅ Get JWT Token
  static Future<String?> getToken() async {
    if (_token != null) return _token;
    final prefs = await SharedPreferences.getInstance();
    _token = prefs.getString(_keyToken);
    return _token;
  }

  /// ✅ Get Logged-in Employee ID
  static Future<int?> getEmpId() async {
    if (_empId != null) return _empId;
    final prefs = await SharedPreferences.getInstance();
    _empId = prefs.getInt(_keyEmpId);
    return _empId;
  }

  /// ✅ Get User Data as Map (Alias for getEmployeeData)
  static Future<Map<String, dynamic>?> getCurrentUser() async => getEmployeeData();

  /// ✅ Get User Data as Map (Legacy compatibility)
  static Future<Map<String, dynamic>?> getEmployeeData() async {
    final prefs = await SharedPreferences.getInstance();
    final id = prefs.getInt(_keyEmpId);
    if (id == null) return null;

    return {
      'emp_id': id,
      'emp_role': prefs.getString(_keyEmpRole),
      'first_name': prefs.getString(_keyFirstName),
      'last_name': prefs.getString(_keyLastName),
      'email': prefs.getString(_keyEmail),
    };
  }

  /// ✅ Helper to get full name
  static Future<String> getFullName() async {
    final user = await getCurrentUser();
    if (user == null) return 'Nurse';
    final first = user['first_name'] ?? '';
    final last = user['last_name'] ?? '';
    return '$first $last'.trim();
  }
}

import 'dart:convert';
import 'package:http/http.dart' as http;
import '../constants/config.dart';
import 'session.dart';
import 'api_client.dart';

class LoginResult {
  final bool success;
  final String message;
  final Map<String, dynamic>? user;

  LoginResult({required this.success, required this.message, this.user});
}

class AuthService {
  /// ✅ Performs login via Flask Backend
  static Future<LoginResult> login(String identifier, String password) async {
    try {
      final response = await http.post(
        Uri.parse(Config.loginEndpoint),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'employeeId': identifier,
          'password': password,
        }),
      );

      final data = jsonDecode(response.body);

      if (response.statusCode == 200 && data['success'] == true) {
        final user = data['user'];
        final token = data['token'];

        // Save session data
        await SessionManager.saveSession(
          token: token,
          empId: user['emp_id'],
          empRole: user['emp_role'],
          firstName: user['first_name'],
          lastName: user['last_name'],
          email: user['email'],
        );

        return LoginResult(
          success: true,
          message: data['message'] ?? 'Login successful',
          user: user,
        );
      } else {
        // Flask returns "error" on failures, sometimes "message"
        String errorMsg = data['error'] ?? data['message'] ?? 'Login failed';

        // Friendly fallback messages by status
        if (response.statusCode == 401) {
          errorMsg = data['error'] ?? 'Invalid credentials';
        } else if (response.statusCode == 400) {
          errorMsg = data['error'] ?? 'Invalid request format';
        } else if (response.statusCode == 409) {
          errorMsg = data['error'] ??
              'This email is linked to multiple accounts. Please use Employee ID.';
        }

        return LoginResult(
          success: false,
          message: errorMsg,
        );
      }
    } catch (e) {
      return LoginResult(
        success: false,
        message: 'Connection error: $e',
      );
    }
  }

  /// ✅ Logout
  static Future<void> logout() async {
    await SessionManager.clearSession();
  }

  /// ✅ Check status
  static Future<bool> isLoggedIn() async {
    return await SessionManager.isLoggedIn();
  }

  /// ✅ Get token
  static Future<String?> getToken() async {
    return await SessionManager.getToken();
  }
}

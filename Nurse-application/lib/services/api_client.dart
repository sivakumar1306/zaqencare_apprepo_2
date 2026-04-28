import 'dart:convert';
import 'package:http/http.dart' as http;
import 'session.dart';

class ApiClient {
  static Future<Map<String, String>> _getHeaders() async {
    final token = await SessionManager.getToken();

    return {
      'Content-Type': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
    };
  }

  /// ✅ Authorized GET request
  static Future<http.Response> authorizedGet(String url) async {
    final headers = await _getHeaders();
    return await http.get(Uri.parse(url), headers: headers);
  }

  /// ✅ Authorized POST request
  static Future<http.Response> authorizedPost(
    String url,
    dynamic body,
  ) async {
    final headers = await _getHeaders();

    return await http.post(
      Uri.parse(url),
      headers: headers,
      body: jsonEncode(body),
    );
  }

  /// ✅ Centralized response handling
  static dynamic handleResponse(http.Response response) {
    final body = jsonDecode(response.body);

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return body;
    } else {
      throw ApiException(
        message: body['error'] ?? body['message'] ?? 'An error occurred',
        statusCode: response.statusCode,
      );
    }
  }
}

class ApiException implements Exception {
  final String message;
  final int statusCode;

  ApiException({
    required this.message,
    required this.statusCode,
  });

  @override
  String toString() => 'ApiException: $message (Status: $statusCode)';
}

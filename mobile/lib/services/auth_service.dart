import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../core/config.dart';
import '../models/user_model.dart';

class ForgotPasswordResult {
  final String message;
  final int expiresInMinutes;
  final String? devResetCode;
  final bool requiresOtp;

  const ForgotPasswordResult({
    required this.message,
    required this.expiresInMinutes,
    this.devResetCode,
    this.requiresOtp = true,
  });
}

class AuthService extends ChangeNotifier {
  static const _tokenKey = 'combo_auth_token';
  static const _userKey = 'combo_auth_user';
  static const _localUsersKey = 'combo_local_users';

  String? _token;
  UserModel? _user;

  String? get token => _token;
  UserModel? get currentUser => _user;
  bool get isLoggedIn => _token != null && _user != null;

  Uri _uri(String path) => Uri.parse('${AppConfig.apiBase}$path');

  Map<String, String> _headers({bool auth = false}) => {
        'Content-Type': 'application/json',
        if (auth && _token != null && _token!.isNotEmpty)
          'Authorization': 'Bearer $_token',
      };

  String _hash(String password) =>
      sha256.convert(utf8.encode('combo::$password')).toString();

  Future<void> loadSession() async {
    final p = await SharedPreferences.getInstance();
    final t = p.getString(_tokenKey);
    final rawUser = p.getString(_userKey);
    if (t == null || t.isEmpty || rawUser == null || rawUser.isEmpty) return;
    try {
      _token = t;
      _user = UserModel.fromJson(jsonDecode(rawUser) as Map<String, dynamic>);
      if (_user!.chipId.isNotEmpty) {
        await AppConfig.setChipId(_user!.chipId);
      }
      notifyListeners();
    } catch (_) {
      _token = null;
      _user = null;
    }
  }

  Future<void> _saveSession(String token, UserModel user) async {
    _token = token;
    _user = user;
    final p = await SharedPreferences.getInstance();
    await p.setString(_tokenKey, token);
    await p.setString(_userKey, jsonEncode(user.toJson()));
    if (user.chipId.isNotEmpty) {
      await AppConfig.setChipId(user.chipId);
    }
    notifyListeners();
  }

  Future<List<Map<String, dynamic>>> _readLocalUsers(
      SharedPreferences p) async {
    final raw = p.getString(_localUsersKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      return (jsonDecode(raw) as List<dynamic>).cast<Map<String, dynamic>>();
    } catch (_) {
      return [];
    }
  }

  Future<void> login({
    required String email,
    required String password,
  }) async {
    final id = email.trim();
    // 1. Thử đăng nhập qua backend https://duynguyen.io.vn
    try {
      final res = await http
          .post(
            _uri('/api/auth/login'),
            headers: _headers(),
            body: jsonEncode({'email': id, 'password': password}),
          )
          .timeout(const Duration(seconds: 10));
      final body = _decodeJson(res.body);
      if (res.statusCode == 200 && body['success'] == true) {
        final data = body['data'] as Map<String, dynamic>;
        final user = UserModel.fromJson(data['user'] as Map<String, dynamic>);
        await _saveSession(data['token'].toString(), user);
        return;
      }
      // Nếu lỗi xác thực từ server (401/400), kiểm tra local fallback trước khi báo lỗi
      final localOk = await _tryLocalLogin(id, password);
      if (localOk) return;
      throw Exception(body['message'] ?? 'Email hoặc mật khẩu không đúng');
    } catch (e) {
      if (await _tryLocalLogin(id, password)) return;
      rethrow;
    }
  }

  Future<bool> _tryLocalLogin(String emailOrPhone, String password) async {
    final p = await SharedPreferences.getInstance();
    final users = await _readLocalUsers(p);
    final key = emailOrPhone.trim().toLowerCase();
    final h = _hash(password);
    for (final u in users) {
      final ue = (u['email'] ?? '').toString().toLowerCase();
      final up = (u['phone'] ?? '').toString().toLowerCase();
      if ((ue == key || (up.isNotEmpty && up == key)) && u['password'] == h) {
        final user = UserModel.fromJson(u);
        await _saveSession('local-${user.id}', user);
        return true;
      }
    }
    return false;
  }

  Future<void> register({
    required String name,
    required String email,
    required String phone,
    required String password,
    required String chipId,
  }) async {
    final cleanChip =
        chipId.trim().isEmpty ? AppConfig.defaultChipId : chipId.trim();
    final cleanEmail = email.trim();
    final cleanName = name.trim();
    final cleanPhone = phone.trim();

    // Lưu bản local để luôn đăng nhập được kể cả khi mất mạng tới API
    final p = await SharedPreferences.getInstance();
    final users = await _readLocalUsers(p);
    users.removeWhere(
      (u) => (u['email'] ?? '').toString().toLowerCase() == cleanEmail.toLowerCase(),
    );
    final localUser = UserModel(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      name: cleanName,
      email: cleanEmail,
      phone: cleanPhone,
      chipId: cleanChip,
    );
    users.add({
      ...localUser.toJson(),
      'password': _hash(password),
    });
    await p.setString(_localUsersKey, jsonEncode(users));

    try {
      final res = await http
          .post(
            _uri('/api/auth/register'),
            headers: _headers(),
            body: jsonEncode({
              'name': cleanName,
              'email': cleanEmail,
              'phone': cleanPhone,
              'password': password,
              'chipId': cleanChip,
            }),
          )
          .timeout(const Duration(seconds: 10));

      final body = _decodeJson(res.body);
      if ((res.statusCode == 201 || res.statusCode == 200) &&
          body['success'] == true) {
        final data = body['data'] as Map<String, dynamic>;
        final user = UserModel.fromJson(data['user'] as Map<String, dynamic>);
        await _saveSession(data['token'].toString(), user);
        return;
      }
      if (res.statusCode == 400 || res.statusCode == 409) {
        throw Exception(body['message'] ?? 'Đăng ký thất bại');
      }
    } catch (e) {
      if (e.toString().contains('tồn tại') || e.toString().contains('Email')) {
        rethrow;
      }
      // Fallback sang phiên cục bộ nếu backend offline
    }

    await _saveSession('local-${localUser.id}', localUser);
  }

  Future<void> updateChipId(String chipId) async {
    final cleaned = chipId.trim();
    if (cleaned.isEmpty) {
      throw Exception('Mã thiết bị không được để trống');
    }
    await AppConfig.setChipId(cleaned);
    if (_user != null) {
      _user = _user!.copyWith(chipId: cleaned);
      final p = await SharedPreferences.getInstance();
      await p.setString(_userKey, jsonEncode(_user!.toJson()));
      notifyListeners();
    }
    if (_token == null || _token!.startsWith('local-')) return;
    try {
      final res = await http
          .put(
            _uri('/api/auth/chip-id'),
            headers: _headers(auth: true),
            body: jsonEncode({'chipId': cleaned}),
          )
          .timeout(const Duration(seconds: 10));
      if (res.statusCode == 200) {
        final body = _decodeJson(res.body);
        if (body['success'] == true) {
          final data = body['data'] as Map<String, dynamic>;
          final user =
              UserModel.fromJson(data['user'] as Map<String, dynamic>);
          _user = user;
          final p = await SharedPreferences.getInstance();
          await p.setString(_userKey, jsonEncode(user.toJson()));
          notifyListeners();
        }
      }
    } catch (_) {}
  }

  Future<ForgotPasswordResult> requestPasswordReset(String email) async {
    final res = await http
        .post(
          _uri('/api/auth/forgot-password'),
          headers: _headers(),
          body: jsonEncode({'email': email.trim()}),
        )
        .timeout(const Duration(seconds: 10));

    if (res.statusCode == 404) {
      return const ForgotPasswordResult(
        message: 'Nhập mật khẩu mới cho tài khoản của bạn',
        expiresInMinutes: 15,
        requiresOtp: false,
      );
    }

    final body = _decodeJson(res.body);
    if (res.statusCode != 200 || body['success'] != true) {
      throw Exception(body['message'] ?? 'Không tạo được mã khôi phục');
    }
    final data = (body['data'] as Map<String, dynamic>?) ?? {};
    return ForgotPasswordResult(
      message: body['message']?.toString() ?? 'Đã gửi mã xác nhận',
      expiresInMinutes: (data['expiresInMinutes'] as num?)?.toInt() ?? 15,
      devResetCode: data['devResetCode']?.toString(),
      requiresOtp: true,
    );
  }

  Future<void> resetPassword({
    required String email,
    String code = '',
    required String newPassword,
  }) async {
    final payload = <String, dynamic>{
      'email': email.trim(),
      'newPassword': newPassword,
      if (code.trim().isNotEmpty) 'code': code.trim(),
    };
    final res = await http
        .post(
          _uri('/api/auth/reset-password'),
          headers: _headers(),
          body: jsonEncode(payload),
        )
        .timeout(const Duration(seconds: 10));

    final body = _decodeJson(res.body);
    if (res.statusCode != 200 || body['success'] != true) {
      throw Exception(body['message'] ?? 'Đặt lại mật khẩu thất bại');
    }
  }

  Future<void> logout() async {
    _token = null;
    _user = null;
    final p = await SharedPreferences.getInstance();
    await p.remove(_tokenKey);
    await p.remove(_userKey);
    notifyListeners();
  }

  Map<String, dynamic> _decodeJson(String raw) {
    try {
      final d = jsonDecode(raw);
      if (d is Map<String, dynamic>) return d;
    } catch (_) {}
    return {'success': false, 'message': 'Phản hồi không hợp lệ từ server'};
  }
}

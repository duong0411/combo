import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/theme/app_theme.dart';
import '../core/user_facing.dart';
import '../services/auth_service.dart';
import '../widgets/auth_scaffold.dart';

class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({super.key});

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  final _emailCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();
  final _newPassCtrl = TextEditingController();

  bool _step2 = false;
  bool _requiresOtp = true;
  bool _loading = false;
  String? _info;
  String? _error;

  @override
  void dispose() {
    _emailCtrl.dispose();
    _codeCtrl.dispose();
    _newPassCtrl.dispose();
    super.dispose();
  }

  Future<void> _requestCode() async {
    setState(() {
      _loading = true;
      _error = null;
      _info = null;
    });
    try {
      final res = await context
          .read<AuthService>()
          .requestPasswordReset(_emailCtrl.text);
      setState(() {
        _step2 = true;
        _requiresOtp = res.requiresOtp;
        _info = res.message;
      });
    } catch (e) {
      setState(() => _error = userFacingError(
            e,
            fallback: 'Không gửi được mã xác nhận. Vui lòng thử lại.',
          ));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _reset() async {
    if (_newPassCtrl.text.length < 6) {
      setState(() => _error = 'Mật khẩu mới tối thiểu 6 ký tự');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await context.read<AuthService>().resetPassword(
            email: _emailCtrl.text,
            code: _codeCtrl.text,
            newPassword: _newPassCtrl.text,
          );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Đặt lại mật khẩu thành công')),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      setState(() => _error = userFacingError(
            e,
            fallback: 'Không đặt lại được mật khẩu. Vui lòng thử lại.',
          ));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AuthScaffold(
      title: 'Khôi phục mật khẩu',
      subtitle: 'Nhập email tài khoản để đặt lại mật khẩu mới',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _emailCtrl,
            enabled: !_step2,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(
              labelText: 'Email đã đăng ký',
              prefixIcon: Icon(Icons.email_outlined),
            ),
          ),
          if (_step2) ...[
            if (_requiresOtp) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _codeCtrl,
                decoration: const InputDecoration(
                  labelText: 'Mã xác nhận (OTP)',
                  prefixIcon: Icon(Icons.pin_outlined),
                ),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _newPassCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Mật khẩu mới (tối thiểu 6 ký tự)',
                prefixIcon: Icon(Icons.lock_reset_rounded),
              ),
            ),
          ],
          if (_info != null) ...[
            const SizedBox(height: 12),
            Text(_info!, style: const TextStyle(color: AppTheme.ok, fontSize: 13)),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!,
                style: const TextStyle(color: AppTheme.danger, fontSize: 13)),
          ],
          const SizedBox(height: 18),
          ElevatedButton(
            onPressed: _loading ? null : (_step2 ? _reset : _requestCode),
            child: _loading
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: Colors.white,
                    ),
                  )
                : Text(_step2 ? 'Xác nhận đổi mật khẩu' : 'Tiếp tục'),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Quay lại đăng nhập'),
          ),
        ],
      ),
    );
  }
}

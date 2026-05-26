import 'package:flutter/material.dart';
import 'package:flutter_staggered_animations/flutter_staggered_animations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../main.dart';
import 'login_page.dart';

class ResetPasswordPage extends StatefulWidget {
  const ResetPasswordPage({super.key});

  @override
  State<ResetPasswordPage> createState() => _ResetPasswordPageState();
}

class _ResetPasswordPageState extends State<ResetPasswordPage> {
  bool _isLoading = false;
  bool _isSuccess = false;
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmController = TextEditingController();
  bool _isPasswordVisible = false;
  bool _isConfirmVisible = false;

  Future<void> _updatePassword() async {
    final password = _passwordController.text.trim();
    final confirm = _confirmController.text.trim();

    if (password.isEmpty || confirm.isEmpty) {
      context.showSnackBar('Please fill in both fields', isError: true);
      return;
    }
    if (password.length < 8) {
      context.showSnackBar('Password must be at least 8 characters',
          isError: true);
      return;
    }
    if (password != confirm) {
      context.showSnackBar('Passwords do not match', isError: true);
      return;
    }

    setState(() => _isLoading = true);

    try {
      await Supabase.instance.client.auth.updateUser(
        UserAttributes(password: password),
      );

      if (mounted) {
        setState(() {
          _isLoading = false;
          _isSuccess = true;
        });

        // Wait 2 seconds then navigate to login
        await Future.delayed(const Duration(seconds: 2));
        if (mounted) {
          Navigator.of(context).pushAndRemoveUntil(
            MaterialPageRoute(builder: (_) => const LoginPage()),
            (route) => false,
          );
        }
      }
    } on AuthException catch (e) {
      if (mounted) {
        context.showSnackBar('❌ ${e.message}', isError: true);
        setState(() => _isLoading = false);
      }
    } catch (e) {
      if (mounted) {
        context.showSnackBar('An unexpected error occurred', isError: true);
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final screenHeight = MediaQuery.of(context).size.height;

    const accentTeal = Color(0xFF1D9E75);
    const accentTealLight = Color(0xFF5DCAA5);
    const accentGlow = Color(0x221D9E75);

    final effectiveCard = isDark ? const Color(0xFF111E30) : Colors.white;
    final effectiveTitle = isDark ? Colors.white : const Color(0xFF0B1628);
    const effectiveSubtitle = Color(0xFF8896A8);
    final effectiveInputBg =
        isDark ? const Color(0xFF18273D) : const Color(0xFFF3F7FB);
    final effectiveInputBorder =
        isDark ? const Color(0xFF243350) : const Color(0xFFDDE4EE);
    final effectiveInputText = isDark ? Colors.white : const Color(0xFF0B1628);
    const effectiveLabel = Color(0xFF8896A8);

    InputDecoration field({
      required String label,
      required String hint,
      required Widget prefix,
      Widget? suffix,
    }) =>
        InputDecoration(
          labelText: label,
          labelStyle: const TextStyle(
              fontSize: 13, color: effectiveLabel, fontWeight: FontWeight.w500),
          hintText: hint,
          hintStyle:
              TextStyle(color: effectiveLabel.withOpacity(0.5), fontSize: 14),
          prefixIcon: prefix,
          suffixIcon: suffix,
          filled: true,
          fillColor: effectiveInputBg,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: effectiveInputBorder, width: 1),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: accentTeal, width: 1.5),
          ),
        );

    return Scaffold(
      backgroundColor: const Color(0xFF0B1628),
      body: Stack(
        children: [
          Positioned.fill(child: CustomPaint(painter: _BgPainter())),
          SafeArea(
            child: SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: screenHeight),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 26),
                  child: AnimationLimiter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: AnimationConfiguration.toStaggeredList(
                        duration: const Duration(milliseconds: 520),
                        childAnimationBuilder: (widget) => SlideAnimation(
                          verticalOffset: 30.0,
                          child: FadeInAnimation(child: widget),
                        ),
                        children: [
                          SizedBox(height: screenHeight * 0.06),

                          // Brand pill
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 7),
                            decoration: BoxDecoration(
                              color: accentGlow,
                              borderRadius: BorderRadius.circular(30),
                              border: Border.all(
                                  color: accentTeal.withOpacity(0.25)),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.medical_services_rounded,
                                    size: 16, color: accentTeal),
                                SizedBox(width: 8),
                                Text('ZaqenCare',
                                    style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.bold,
                                        color: accentTealLight)),
                              ],
                            ),
                          ),

                          SizedBox(height: screenHeight * 0.032),

                          // Hero text
                          const Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Set New\nPassword.',
                                  style: TextStyle(
                                      fontSize: 48,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white,
                                      height: 1.0)),
                              SizedBox(height: 12),
                              Text(
                                  'Choose a strong password to secure your account',
                                  style: TextStyle(
                                      color: Colors.white54,
                                      letterSpacing: 0.5)),
                            ],
                          ),

                          SizedBox(height: screenHeight * 0.045),

                          // Card
                          Container(
                            decoration: BoxDecoration(
                              color: effectiveCard,
                              borderRadius: BorderRadius.circular(22),
                              border: Border.all(
                                color: isDark
                                    ? Colors.white.withOpacity(0.05)
                                    : Colors.black.withOpacity(0.04),
                                width: 1,
                              ),
                            ),
                            padding: const EdgeInsets.all(22),
                            child: _isSuccess
                                ? _buildSuccessState(
                                    accentTeal, accentTealLight, effectiveTitle)
                                : Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      // Card header
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text('New password',
                                                    style: TextStyle(
                                                        fontSize: 19,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        color: effectiveTitle)),
                                                const Text(
                                                    'Must be at least 8 characters',
                                                    style: TextStyle(
                                                        fontSize: 13,
                                                        color:
                                                            effectiveSubtitle)),
                                              ],
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.all(8),
                                            decoration: BoxDecoration(
                                              color: accentGlow,
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            child: const Icon(
                                                Icons.lock_reset_rounded,
                                                color: accentTeal,
                                                size: 20),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 22),

                                      // New password field
                                      TextFormField(
                                        controller: _passwordController,
                                        obscureText: !_isPasswordVisible,
                                        style: TextStyle(
                                            fontSize: 14,
                                            color: effectiveInputText),
                                        decoration: field(
                                          label: 'New Password',
                                          hint: '••••••••',
                                          prefix: const Icon(Icons.lock_outline,
                                              size: 18, color: effectiveLabel),
                                          suffix: IconButton(
                                            onPressed: () => setState(() =>
                                                _isPasswordVisible =
                                                    !_isPasswordVisible),
                                            icon: Icon(
                                              _isPasswordVisible
                                                  ? Icons.visibility_outlined
                                                  : Icons
                                                      .visibility_off_outlined,
                                              size: 18,
                                              color: effectiveLabel,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 13),

                                      // Confirm password field
                                      TextFormField(
                                        controller: _confirmController,
                                        obscureText: !_isConfirmVisible,
                                        onFieldSubmitted: (_) =>
                                            _updatePassword(),
                                        style: TextStyle(
                                            fontSize: 14,
                                            color: effectiveInputText),
                                        decoration: field(
                                          label: 'Confirm Password',
                                          hint: '••••••••',
                                          prefix: const Icon(Icons.lock_outline,
                                              size: 18, color: effectiveLabel),
                                          suffix: IconButton(
                                            onPressed: () => setState(() =>
                                                _isConfirmVisible =
                                                    !_isConfirmVisible),
                                            icon: Icon(
                                              _isConfirmVisible
                                                  ? Icons.visibility_outlined
                                                  : Icons
                                                      .visibility_off_outlined,
                                              size: 18,
                                              color: effectiveLabel,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 24),

                                      // Submit button
                                      SizedBox(
                                        height: 50,
                                        child: ElevatedButton(
                                          onPressed: _isLoading
                                              ? null
                                              : _updatePassword,
                                          style: ElevatedButton.styleFrom(
                                            backgroundColor: accentTeal,
                                            foregroundColor: Colors.white,
                                            shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(14)),
                                          ),
                                          child: _isLoading
                                              ? const SizedBox(
                                                  height: 20,
                                                  width: 20,
                                                  child:
                                                      CircularProgressIndicator(
                                                          color: Colors.white,
                                                          strokeWidth: 2))
                                              : const Text('Update Password',
                                                  style: TextStyle(
                                                      fontWeight:
                                                          FontWeight.bold)),
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSuccessState(Color accent, Color accentLight, Color titleCol) {
    return Column(
      children: [
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: const BoxDecoration(
            color: Color(0x221D9E75),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.check_circle_rounded,
              color: Color(0xFF1D9E75), size: 40),
        ),
        const SizedBox(height: 16),
        Text('Password Updated!',
            style: TextStyle(
                fontSize: 18, fontWeight: FontWeight.bold, color: titleCol)),
        const SizedBox(height: 8),
        const Text('Redirecting you to login...',
            style: TextStyle(color: Color(0xFF8896A8), fontSize: 13)),
        const SizedBox(height: 8),
      ],
    );
  }
}

class _BgPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xFF1D9E75).withOpacity(0.1);
    canvas.drawCircle(Offset(size.width, 0), 200, paint);
    canvas.drawCircle(Offset(0, size.height), 150, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

import 'package:flutter/material.dart';
import 'package:flutter_staggered_animations/flutter_staggered_animations.dart';
import 'package:nurse_tracking_app/pages/dashboard_page.dart';
import 'package:nurse_tracking_app/services/auth_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../main.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  bool _isLoading = false;
  final TextEditingController _idController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  bool _isPasswordVisible = false;

  Future<void> _signIn() async {
    final identifier = _idController.text.trim();
    final password = _passwordController.text.trim();

    if (identifier.isEmpty || password.isEmpty) {
      context.showSnackBar('Please enter Employee ID/Email and password',
          isError: true);
      return;
    }

    setState(() => _isLoading = true);

    try {
      final result = await AuthService.login(identifier, password);

      if (mounted) {
        if (result.success) {
          context.showSnackBar('✅ ${result.message}');
          Navigator.of(context).pushReplacement(
            MaterialPageRoute(builder: (_) => const DashboardPage()),
          );
        } else {
          context.showSnackBar('❌ ${result.message}', isError: true);
        }
      }
    } catch (e) {
      if (mounted) {
        context.showSnackBar('An unexpected error occurred: $e', isError: true);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ─── Forgot Password ───────────────────────────────────────────────────────

  void _showForgotPasswordDialog() {
    final emailController = TextEditingController();
    bool isSending = false;
    bool isSent = false;

    const accentTeal = Color(0xFF1D9E75);
    const accentGlow = Color(0x221D9E75);
    const effectiveLabel = Color(0xFF8896A8);

    showDialog(
      context: context,
      barrierDismissible: !isSending,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          return Dialog(
            backgroundColor: const Color(0xFF111E30),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Header
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: accentGlow,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(Icons.lock_reset_rounded,
                            color: accentTeal, size: 20),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Reset Password',
                                style: TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white)),
                            Text('Enter your account email',
                                style: TextStyle(
                                    fontSize: 12, color: Color(0xFF8896A8))),
                          ],
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 24),

                  // Success state
                  if (isSent) ...[
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: accentGlow,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: accentTeal.withOpacity(0.3)),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.mark_email_read_rounded,
                              color: accentTeal, size: 20),
                          SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              'Check your email for a reset link. It expires in 1 hour.',
                              style: TextStyle(
                                  color: Colors.white70,
                                  fontSize: 13,
                                  height: 1.4),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    SizedBox(
                      width: double.infinity,
                      height: 46,
                      child: ElevatedButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: accentTeal,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        child: const Text('Done',
                            style: TextStyle(fontWeight: FontWeight.bold)),
                      ),
                    ),
                  ] else ...[
                    // Email field
                    TextField(
                      controller: emailController,
                      keyboardType: TextInputType.emailAddress,
                      autofocus: true,
                      style: const TextStyle(fontSize: 14, color: Colors.white),
                      decoration: InputDecoration(
                        labelText: 'Email address',
                        labelStyle: const TextStyle(
                            fontSize: 13,
                            color: effectiveLabel,
                            fontWeight: FontWeight.w500),
                        hintText: 'nurse@example.com',
                        hintStyle: TextStyle(
                            color: effectiveLabel.withOpacity(0.5),
                            fontSize: 14),
                        prefixIcon: const Icon(Icons.email_outlined,
                            size: 18, color: effectiveLabel),
                        filled: true,
                        fillColor: const Color(0xFF18273D),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 15),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                              color: Color(0xFF243350), width: 1),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide:
                              const BorderSide(color: accentTeal, width: 1.5),
                        ),
                      ),
                    ),

                    const SizedBox(height: 20),

                    // Buttons row
                    Row(
                      children: [
                        Expanded(
                          child: TextButton(
                            onPressed: isSending
                                ? null
                                : () => Navigator.of(ctx).pop(),
                            style: TextButton.styleFrom(
                              foregroundColor: const Color(0xFF8896A8),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12)),
                              padding: const EdgeInsets.symmetric(vertical: 13),
                            ),
                            child: const Text('Cancel'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: ElevatedButton(
                            onPressed: isSending
                                ? null
                                : () async {
                                    final email = emailController.text.trim();
                                    if (email.isEmpty || !email.contains('@')) {
                                      // Show inline error without closing dialog
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        const SnackBar(
                                            content:
                                                Text('Enter a valid email'),
                                            backgroundColor: Colors.red),
                                      );
                                      return;
                                    }

                                    setDialogState(() => isSending = true);

                                    try {
                                      await Supabase.instance.client.auth
                                          .resetPasswordForEmail(email);
                                      // Always show success — don't reveal if email exists
                                      setDialogState(() {
                                        isSending = false;
                                        isSent = true;
                                      });
                                    } catch (_) {
                                      // Still show success for security (don't leak user existence)
                                      setDialogState(() {
                                        isSending = false;
                                        isSent = true;
                                      });
                                    }
                                  },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: accentTeal,
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12)),
                              padding: const EdgeInsets.symmetric(vertical: 13),
                            ),
                            child: isSending
                                ? const SizedBox(
                                    height: 18,
                                    width: 18,
                                    child: CircularProgressIndicator(
                                        color: Colors.white, strokeWidth: 2))
                                : const Text('Send Link',
                                    style:
                                        TextStyle(fontWeight: FontWeight.bold)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ──────────────────────────────────────────────────────────────────────────

  @override
  void dispose() {
    _idController.dispose();
    _passwordController.dispose();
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
                          _buildBrandPill(
                              accentGlow, accentTeal, accentTealLight),
                          SizedBox(height: screenHeight * 0.032),
                          _buildHeroText(),
                          SizedBox(height: screenHeight * 0.045),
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
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _buildCardHeader(
                                    effectiveTitle,
                                    effectiveSubtitle,
                                    accentTeal,
                                    accentTealLight),
                                const SizedBox(height: 22),
                                TextFormField(
                                  controller: _idController,
                                  style: TextStyle(
                                      fontSize: 14, color: effectiveInputText),
                                  decoration: field(
                                    label: 'Employee ID or Email',
                                    hint: '1001 or nurse@example.com',
                                    prefix: const Icon(Icons.person_outline,
                                        size: 18, color: effectiveLabel),
                                  ),
                                ),
                                const SizedBox(height: 13),
                                TextFormField(
                                  controller: _passwordController,
                                  obscureText: !_isPasswordVisible,
                                  onFieldSubmitted: (_) => _signIn(),
                                  style: TextStyle(
                                      fontSize: 14, color: effectiveInputText),
                                  decoration: field(
                                    label: 'Password',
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
                                            : Icons.visibility_off_outlined,
                                        size: 18,
                                        color: effectiveLabel,
                                      ),
                                    ),
                                  ),
                                ),

                                // ── Forgot Password link ──
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: TextButton(
                                    onPressed: _showForgotPasswordDialog,
                                    style: TextButton.styleFrom(
                                      foregroundColor: accentTeal,
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 4, horizontal: 0),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    child: const Text(
                                      'Forgot password?',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: Color(
                                            0xFF1D9E75), // explicit — works on both light & dark card
                                      ),
                                    ),
                                  ),
                                ),

                                const SizedBox(height: 10),
                                SizedBox(
                                  height: 50,
                                  child: ElevatedButton(
                                    onPressed: _isLoading ? null : _signIn,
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
                                            child: CircularProgressIndicator(
                                                color: Colors.white,
                                                strokeWidth: 2))
                                        : const Text('Sign In',
                                            style: TextStyle(
                                                fontWeight: FontWeight.bold)),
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

  Widget _buildBrandPill(Color bg, Color primary, Color secondary) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(30),
        border: Border.all(color: primary.withOpacity(0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.medical_services_rounded, size: 16, color: primary),
          const SizedBox(width: 8),
          Text('ZaqenCare',
              style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.bold, color: secondary)),
        ],
      ),
    );
  }

  Widget _buildHeroText() {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Staff\nPortal.',
            style: TextStyle(
                fontSize: 54,
                fontWeight: FontWeight.w800,
                color: Colors.white,
                height: 1.0)),
        SizedBox(height: 12),
        Text('Care Management System',
            style: TextStyle(color: Colors.white54, letterSpacing: 0.8)),
      ],
    );
  }

  Widget _buildCardHeader(
      Color titleCol, Color subCol, Color accent1, Color accent2) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Welcome back',
                  style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.bold,
                      color: titleCol)),
              Text('Sign in with your credentials',
                  style: TextStyle(fontSize: 13, color: subCol)),
            ],
          ),
        ),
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

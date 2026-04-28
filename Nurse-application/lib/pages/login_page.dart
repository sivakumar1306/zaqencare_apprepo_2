import 'package:flutter/material.dart';
import 'package:flutter_staggered_animations/flutter_staggered_animations.dart';
import 'package:nurse_tracking_app/pages/dashboard_page.dart';
import 'package:nurse_tracking_app/services/auth_service.dart';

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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter Employee ID/Email and password')),
      );
      return;
    }

    setState(() => _isLoading = true);

    try {
      // ✅ Call backend AuthService instead of Supabase
      final result = await AuthService.login(identifier, password);

      if (mounted) {
        if (result.success) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('✅ ${result.message}')),
          );
          Navigator.of(context).pushReplacement(
            MaterialPageRoute(builder: (_) => const DashboardPage()),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('❌ ${result.message}'),
              backgroundColor: Colors.redAccent,
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('An unexpected error occurred: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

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
    final effectiveInputBg = isDark ? const Color(0xFF18273D) : const Color(0xFFF3F7FB);
    final effectiveInputBorder = isDark ? const Color(0xFF243350) : const Color(0xFFDDE4EE);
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
          labelStyle: const TextStyle(fontSize: 13, color: effectiveLabel, fontWeight: FontWeight.w500),
          hintText: hint,
          hintStyle: TextStyle(color: effectiveLabel.withOpacity(0.5), fontSize: 14),
          prefixIcon: prefix,
          suffixIcon: suffix,
          filled: true,
          fillColor: effectiveInputBg,
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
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
                          _buildBrandPill(accentGlow, accentTeal, accentTealLight),
                          SizedBox(height: screenHeight * 0.032),
                          _buildHeroText(),
                          SizedBox(height: screenHeight * 0.045),
                          Container(
                            decoration: BoxDecoration(
                              color: effectiveCard,
                              borderRadius: BorderRadius.circular(22),
                              border: Border.all(
                                color: isDark ? Colors.white.withOpacity(0.05) : Colors.black.withOpacity(0.04),
                                width: 1,
                              ),
                            ),
                            padding: const EdgeInsets.all(22),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _buildCardHeader(effectiveTitle, effectiveSubtitle, accentTeal, accentTealLight),
                                const SizedBox(height: 22),
                                TextFormField(
                                  controller: _idController,
                                  style: TextStyle(fontSize: 14, color: effectiveInputText),
                                  decoration: field(
                                    label: 'Employee ID or Email',
                                    hint: '1001 or nurse@example.com',
                                    prefix: const Icon(Icons.person_outline, size: 18, color: effectiveLabel),
                                  ),
                                ),
                                const SizedBox(height: 13),
                                TextFormField(
                                  controller: _passwordController,
                                  obscureText: !_isPasswordVisible,
                                  onFieldSubmitted: (_) => _signIn(),
                                  style: TextStyle(fontSize: 14, color: effectiveInputText),
                                  decoration: field(
                                    label: 'Password',
                                    hint: '••••••••',
                                    prefix: const Icon(Icons.lock_outline, size: 18, color: effectiveLabel),
                                    suffix: IconButton(
                                      onPressed: () => setState(() => _isPasswordVisible = !_isPasswordVisible),
                                      icon: Icon(
                                        _isPasswordVisible ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                                        size: 18,
                                        color: effectiveLabel,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 24),
                                SizedBox(
                                  height: 50,
                                  child: ElevatedButton(
                                    onPressed: _isLoading ? null : _signIn,
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: accentTeal,
                                      foregroundColor: Colors.white,
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                                    ),
                                    child: _isLoading
                                        ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                                        : const Text('Sign In', style: TextStyle(fontWeight: FontWeight.bold)),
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
          Text('ZaqenCare', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: secondary)),
        ],
      ),
    );
  }

  Widget _buildHeroText() {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Staff\nPortal.', style: TextStyle(fontSize: 54, fontWeight: FontWeight.w800, color: Colors.white, height: 1.0)),
        SizedBox(height: 12),
        Text('Care Management System', style: TextStyle(color: Colors.white54, letterSpacing: 0.8)),
      ],
    );
  }

  Widget _buildCardHeader(Color titleCol, Color subCol, Color accent1, Color accent2) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Welcome back', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: titleCol)),
              Text('Sign in with your credentials', style: TextStyle(fontSize: 13, color: subCol)),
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

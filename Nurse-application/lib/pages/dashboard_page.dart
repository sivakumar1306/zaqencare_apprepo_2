import 'package:flutter/material.dart';
import 'package:flutter_staggered_animations/flutter_staggered_animations.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../main.dart';
import '../models/employee.dart';
import '../providers/theme_provider.dart';
import 'package:nurse_tracking_app/services/session.dart';
import 'employee_info_page.dart';
import 'shift_page.dart';
import 'clock_in_out_page.dart';
import 'login_page.dart';
import 'reports_page.dart';
import 'unified_reports_form.dart';
import 'clients_page.dart'; // ✅ NEW
import '../widgets/chatbot_button.dart';
import '../services/shift_offer_helper.dart';
import 'shift_offers_page.dart';
import '../widgets/custom_loading_screen.dart';
import '../services/auth_service.dart';

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  Employee? _employee;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadEmployeeData();
  }

  Future<void> _loadEmployeeData() async {
    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) {
        setState(() => _isLoading = false);
        return;
      }

      final employeeData = await SessionManager.getEmployeeData();

      if (employeeData != null) {
        setState(() {
          _employee = Employee.fromJson(employeeData);
          _isLoading = false;
        });

        // Initialize Realtime Shift Offer System
        initializeShiftOfferSystem();
      } else {
        if (mounted) {
          context.showSnackBar('Employee profile not found', isError: true);
        }
        setState(() {
          _isLoading = false;
        });
      }
    } catch (error) {
      if (mounted) {
        context.showSnackBar('Error loading profile: $error', isError: true);
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _signOut() async {
    try {
      await AuthService.logout();
      disposeShiftOfferSystem();
      if (mounted) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (context) => const LoginPage()),
        );
      }
    } catch (error) {
      if (mounted) {
        context.showSnackBar('Error signing out: $error', isError: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const CustomLoadingScreen(message: 'Loading dashboard...');
    }

    if (_employee == null) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Text('Error loading employee data'),
              ElevatedButton(
                onPressed: _loadEmployeeData,
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    final themeProvider = Provider.of<ThemeProvider>(context);

    return Scaffold(
      appBar: AppBar(
        title: Text('Welcome, ${_employee!.firstName}',
            overflow: TextOverflow.ellipsis),
        elevation: 2,
        actions: [
          IconButton(
            icon: Icon(
                themeProvider.isDarkMode ? Icons.light_mode : Icons.dark_mode),
            onPressed: () => themeProvider.toggleTheme(),
            tooltip: 'Toggle Theme',
          ),
          IconButton(
            icon: const Icon(Icons.logout),
            onPressed: _signOut,
            tooltip: 'Sign Out',
          ),
        ],
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Theme.of(context).colorScheme.primary.withOpacity(0.05),
                    Theme.of(context).colorScheme.surface,
                  ],
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: AnimationLimiter(
                  child: AnimationLimiter(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: AnimationConfiguration.toStaggeredList(
                          duration: const Duration(milliseconds: 375),
                          childAnimationBuilder: (widget) => SlideAnimation(
                            verticalOffset: 50.0,
                            child: FadeInAnimation(child: widget),
                          ),
                          children: [
                            // ── My Schedule (featured) ──────────────────────
                            _DashboardCard(
                              title: 'My Schedule',
                              subtitle: 'View upcoming shifts',
                              icon: Icons.calendar_month_rounded,
                              color: Colors.blue.shade700,
                              isFeatured: true,
                              onTap: () {
                                Navigator.of(context).push(MaterialPageRoute(
                                  builder: (context) =>
                                      ShiftPage(employee: _employee!),
                                ));
                              },
                            ),
                            const SizedBox(height: 16),

                            // ── Clock In/Out + Reports ──────────────────────
                            Row(
                              children: [
                                Expanded(
                                  child: _DashboardCard(
                                    title: 'Clock in/out',
                                    icon: Icons.timer_outlined,
                                    color: Colors.orange.shade700,
                                    onTap: () {
                                      Navigator.of(context)
                                          .push(MaterialPageRoute(
                                        builder: (context) => ClockInOutPage(
                                            employee: _employee!),
                                      ));
                                    },
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: _DashboardCard(
                                    title: 'Reports',
                                    icon: Icons.bar_chart_rounded,
                                    color: Colors.purple.shade700,
                                    onTap: () {
                                      Navigator.of(context)
                                          .push(MaterialPageRoute(
                                        builder: (context) =>
                                            ReportsPage(employee: _employee!),
                                      ));
                                    },
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),

                            // ── New Report + Profile ────────────────────────
                            Row(
                              children: [
                                Expanded(
                                  child: _DashboardCard(
                                    title: 'New Report',
                                    icon: Icons.add_task_rounded,
                                    color: Colors.teal.shade700,
                                    onTap: () {
                                      Navigator.of(context)
                                          .push(MaterialPageRoute(
                                        builder: (context) =>
                                            const UnifiedReportsForm(),
                                      ));
                                    },
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Expanded(
                                  child: _DashboardCard(
                                    title: 'Profile',
                                    icon: Icons.person_outline_rounded,
                                    color: Colors.indigo.shade700,
                                    onTap: () {
                                      Navigator.of(context)
                                          .push(MaterialPageRoute(
                                        builder: (context) => EmployeeInfoPage(
                                            employee: _employee!),
                                      ));
                                    },
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),

                            // ── Shift Offers + Clients ──────────────────────
                            Row(
                              children: [
                                Expanded(
                                  child: _DashboardCard(
                                    title: 'Shift Offers',
                                    icon: Icons.local_offer_rounded,
                                    color: Colors.deepPurple.shade700,
                                    onTap: () {
                                      Navigator.of(context)
                                          .push(MaterialPageRoute(
                                        builder: (context) => ShiftOffersPage(
                                            employee: _employee!),
                                      ));
                                    },
                                  ),
                                ),
                                const SizedBox(width: 16),
                                // ── NEW: Clients card ───────────────────────
                                Expanded(
                                  child: _DashboardCard(
                                    title: 'Clients',
                                    icon: Icons.people_outline_rounded,
                                    color: Colors.green.shade700,
                                    onTap: () {
                                      Navigator.of(context)
                                          .push(MaterialPageRoute(
                                        builder: (context) =>
                                            ClientsPage(employee: _employee!),
                                      ));
                                    },
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 100), // Space for FAB
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

          // ── SOS FAB ──────────────────────────────────────────────────────
          Positioned(
            bottom: 24,
            left: 0,
            right: 0,
            child: Center(
              child: FloatingActionButton(
                backgroundColor: Colors.red,
                onPressed: () async {
                  final Uri launchUri = Uri(scheme: 'tel', path: '911');
                  try {
                    await launchUrl(launchUri);
                  } catch (e) {
                    if (context.mounted) {
                      context.showSnackBar('Could not launch phone dialer',
                          isError: true);
                    }
                  }
                },
                child: const Text(
                  'SOS',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 18,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
          const ChatbotButton(),
        ],
      ),
    );
  }
}

class _DashboardCard extends StatelessWidget {
  final String title;
  final String? subtitle;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  final bool isFeatured;

  const _DashboardCard({
    required this.title,
    this.subtitle,
    required this.icon,
    required this.color,
    required this.onTap,
    this.isFeatured = false,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: isFeatured ? 180 : 160,
      child: Card(
        elevation: 4,
        shadowColor: color.withOpacity(0.3),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  color.withOpacity(0.15),
                  color.withOpacity(0.05),
                ],
              ),
            ),
            child: isFeatured
                ? _buildFeaturedLayout(context)
                : _buildStandardLayout(context),
          ),
        ),
      ),
    );
  }

  Widget _buildFeaturedLayout(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                title,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 8),
                Text(
                  subtitle!,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context)
                            .colorScheme
                            .onSurface
                            .withOpacity(0.7),
                      ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              const SizedBox(height: 16),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(30),
                  boxShadow: [
                    BoxShadow(
                      color: color.withOpacity(0.4),
                      blurRadius: 8,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: const Text('View Now',
                    style: TextStyle(
                        color: Colors.white, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface.withOpacity(0.6),
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: color.withOpacity(0.2),
                blurRadius: 12,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Icon(icon, size: 48, color: color),
        ),
      ],
    );
  }

  Widget _buildStandardLayout(BuildContext context) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface.withOpacity(0.6),
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: color.withOpacity(0.2),
                blurRadius: 8,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Icon(icon, size: 32, color: color),
        ),
        const SizedBox(height: 16),
        Text(
          title,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
                color: Theme.of(context).colorScheme.onSurface,
              ),
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }
}

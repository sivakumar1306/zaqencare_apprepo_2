import 'package:flutter/material.dart';
import 'package:timezone/timezone.dart' as tz;
import '../main.dart';
import '../models/employee.dart';
import '../services/app_toast_service.dart';
import 'package:nurse_tracking_app/services/session.dart';

class ClientProfilePage extends StatefulWidget {
  final int clientId;
  final Employee employee;

  const ClientProfilePage({
    super.key,
    required this.clientId,
    required this.employee,
  });

  @override
  State<ClientProfilePage> createState() => _ClientProfilePageState();
}

class _ClientProfilePageState extends State<ClientProfilePage>
    with SingleTickerProviderStateMixin {
  bool _isLoading = true;
  Map<String, dynamic>? _client;
  List<Map<String, dynamic>> _carePlans = [];
  List<Map<String, dynamic>> _schedule = [];
  List<Map<String, dynamic>> _progressNotes = [];

  final TextEditingController _noteController = TextEditingController();
  bool _isSavingNote = false;

  late TabController _tabController;

  final List<_TabItem> _tabs = const [
    _TabItem(Icons.person_outline_rounded, 'Profile'),
    _TabItem(Icons.favorite_border_rounded, 'Care & Plans'),
    _TabItem(Icons.warning_amber_rounded, 'Risk'),
    _TabItem(Icons.calendar_today_rounded, 'Schedule'),
    _TabItem(Icons.notes_rounded, 'Progress Notes'),
  ];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: _tabs.length, vsync: this);
    _loadClient();
  }

  @override
  void dispose() {
    _noteController.dispose();
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadClient() async {
    setState(() => _isLoading = true);
    try {
      // Fetch client with care plans
      final clientResponse = await supabase.from('client_final').select('''
*,
care_plans!care_plans_client_id_fkey(
  *,
  care_plan_tasks!care_plan_tasks_care_plan_id_fkey(*)
)
''').eq('id', widget.clientId).single();

      // Fetch schedule
      final scheduleResponse = await supabase
          .from('client_schedule')
          .select('*')
          .eq('client_id', widget.clientId)
          .eq('is_active', true)
          .order('day_of_week');

      final raw = Map<String, dynamic>.from(clientResponse);
      final carePlansRaw = raw['care_plans'] as List<dynamic>? ?? [];

      // Parse progress notes from jsonb
      List<Map<String, dynamic>> notes = [];
      final rawNotes = raw['progress_notes'];
      if (rawNotes is List) {
        for (final n in rawNotes) {
          if (n is Map) notes.add(Map<String, dynamic>.from(n));
        }
      }

      setState(() {
        _client = raw;
        _carePlans = carePlansRaw
            .map((p) => Map<String, dynamic>.from(p as Map))
            .toList();
        _schedule = List<Map<String, dynamic>>.from(scheduleResponse);
        _progressNotes = notes;
        _isLoading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        AppToast.show(context, 'Failed to load client details.',
            type: ToastType.error);
      }
    }
  }

  String _displayName() {
    if (_client == null) return '';
    final first = (_client!['first_name'] ?? '').toString().trim();
    final last = (_client!['last_name'] ?? '').toString().trim();
    if (first.isNotEmpty || last.isNotEmpty) return '$first $last'.trim();
    return (_client!['name'] ?? 'Client').toString();
  }

  String _initials() {
    final name = _displayName();
    final parts = name.split(' ').where((p) => p.isNotEmpty).toList();
    if (parts.length >= 2) return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    if (parts.isNotEmpty) return parts[0][0].toUpperCase();
    return '?';
  }

  String _val(String? v, {String fallback = 'N/A'}) =>
      (v == null || v.trim().isEmpty) ? fallback : v.trim();

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Scaffold(
        backgroundColor: const Color(0xFFF5F7FA),
        appBar: _buildAppBar(),
        body: const Center(
            child: CircularProgressIndicator(color: Color(0xFF1A73E8))),
      );
    }

    if (_client == null) {
      return Scaffold(
        backgroundColor: const Color(0xFFF5F7FA),
        appBar: _buildAppBar(),
        body: const Center(child: Text('Client not found.')),
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF5F7FA),
      appBar: _buildAppBar(),
      body: Column(
        children: [
          // ── Header card ──────────────────────────────────────────────────
          _buildHeader(),
          // ── Tab bar ──────────────────────────────────────────────────────
          _buildTabBar(),
          // ── Tab content ──────────────────────────────────────────────────
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                _buildProfile(),
                _buildCarePlans(),
                _buildRisk(),
                _buildSchedule(),
                _buildProgressNotes(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  AppBar _buildAppBar() {
    return AppBar(
      title: const Text('Client Details',
          style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 18,
              color: Colors.white,
              letterSpacing: -0.3)),
      centerTitle: true,
      elevation: 0,
      flexibleSpace: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFF1A73E8), Color(0xFF0D47A1)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
      ),
      iconTheme: const IconThemeData(color: Colors.white),
    );
  }

  Widget _buildHeader() {
    final service = _val(_client!['service_type']?.toString(), fallback: '');
    final risk =
        _val(_client!['priority_risk_rating']?.toString(), fallback: '');
    final phone = _val(_client!['phone_main']?.toString(), fallback: '');
    final address = _val(_client!['full_address']?.toString(),
        fallback: _val(_client!['address']?.toString(), fallback: ''));

    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              color: const Color(0xFF1A73E8),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Center(
              child: Text(_initials(),
                  style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 22)),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_displayName(),
                    style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 18,
                        color: Color(0xFF1A1A2E),
                        letterSpacing: -0.4)),
                const SizedBox(height: 6),
                if (phone.isNotEmpty)
                  Row(
                    children: [
                      Icon(Icons.phone_rounded,
                          size: 13, color: Colors.grey.shade400),
                      const SizedBox(width: 4),
                      Text(phone,
                          style: TextStyle(
                              color: Colors.grey.shade600, fontSize: 13)),
                    ],
                  ),
                if (address.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Icon(Icons.location_on_rounded,
                          size: 13, color: Colors.grey.shade400),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(address,
                            style: TextStyle(
                                color: Colors.grey.shade600, fontSize: 13),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    if (service.isNotEmpty)
                      _chip(service, const Color(0xFF1A73E8)),
                    if (risk.isNotEmpty) _chip(risk, _riskColor(risk)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _chip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(label,
          style: TextStyle(
              color: color, fontSize: 11, fontWeight: FontWeight.w700)),
    );
  }

  Color _riskColor(String? risk) {
    if (risk == null) return Colors.grey;
    final r = risk.toLowerCase();
    if (r.contains('high') || r.contains('critical')) {
      return Colors.red.shade600;
    }
    if (r.contains('med')) return Colors.orange.shade600;
    if (r.contains('low')) return Colors.green.shade600;
    return Colors.grey.shade600;
  }

  Widget _buildTabBar() {
    return Container(
      color: Colors.white,
      child: TabBar(
        controller: _tabController,
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        indicatorColor: const Color(0xFF1A73E8),
        indicatorWeight: 3,
        labelColor: const Color(0xFF1A73E8),
        unselectedLabelColor: Colors.grey.shade500,
        labelStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
        unselectedLabelStyle:
            const TextStyle(fontWeight: FontWeight.w500, fontSize: 13),
        tabs: _tabs
            .map((t) => Tab(
                  child: Row(
                    children: [
                      Icon(t.icon, size: 16),
                      const SizedBox(width: 6),
                      Text(t.label),
                    ],
                  ),
                ))
            .toList(),
      ),
    );
  }

  // ── PROFILE TAB ───────────────────────────────────────────────────────────
  Widget _buildProfile() {
    final c = _client!;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _sectionCard('Personal Information', [
          _infoRow('First Name', _val(c['first_name']?.toString())),
          _infoRow('Last Name', _val(c['last_name']?.toString())),
          _infoRow('Preferred Name', _val(c['preferred_name']?.toString())),
          _infoRow('Date of Birth', _val(c['date_of_birth']?.toString())),
          _infoRow('Gender', _val(c['gender']?.toString())),
          _infoRow('Ethnicity', _val(c['ethnicity']?.toString())),
          _infoRow('Language', _val(c['preferred_language']?.toString())),
        ]),
        const SizedBox(height: 12),
        _sectionCard('Contact', [
          _infoRow('Phone (Main)', _val(c['phone_main']?.toString())),
          _infoRow('Phone (Other)', _val(c['phone_other']?.toString())),
          _infoRow('Phone (Personal)', _val(c['phone_personal']?.toString())),
          _infoRow('Email', _val(c['email']?.toString())),
          _infoRow('Preferred Email', _val(c['email_preferred']?.toString())),
          _infoRow(
              'Communication', _val(c['communication_method']?.toString())),
        ]),
        const SizedBox(height: 12),
        _sectionCard('Address', [
          _infoRow('Address', _val(c['address']?.toString())),
          _infoRow('Address Line 2', _val(c['address_line2']?.toString())),
          _infoRow('City', _val(c['city']?.toString())),
          _infoRow('Province', _val(c['province']?.toString())),
          _infoRow('Postal Code', _val(c['zip']?.toString())),
          _infoRow('Country', _val(c['country']?.toString())),
        ]),
        const SizedBox(height: 12),
        _sectionCard('Service', [
          _infoRow('Service Type', _val(c['service_type']?.toString())),
          _infoRow('Care Management', _val(c['care_mgmt']?.toString())),
          _infoRow(
              'Individual Service', _val(c['individual_service']?.toString())),
          _infoRow('Status', _val(c['status']?.toString())),
          _infoRow('Start Date', _val(c['start_on']?.toString())),
          _infoRow('Termination Date', _val(c['termination_date']?.toString())),
          _infoRow(
              'Coordinator', _val(c['client_coordinator_name']?.toString())),
          _infoRow('Doctor', _val(c['doctor']?.toString())),
          _infoRow('Nurse', _val(c['nurse']?.toString())),
        ]),
        const SizedBox(height: 12),
        if (_buildEmergencyContacts() != null) ...[
          _buildEmergencyContacts()!,
          const SizedBox(height: 12),
        ],
      ],
    );
  }

  Widget? _buildEmergencyContacts() {
    final raw = _client!['emergency_contacts'];
    List<Map<String, dynamic>> contacts = [];
    if (raw is List) {
      for (final c in raw) {
        if (c is Map) contacts.add(Map<String, dynamic>.from(c));
      }
    }
    if (contacts.isEmpty) return null;

    return _sectionCard(
      'Emergency Contacts',
      contacts.map((ec) {
        final name = _val(ec['name']?.toString());
        final rel = _val(ec['relationship']?.toString(), fallback: '');
        final phone = _val(ec['phone']?.toString(), fallback: '');
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                rel.isNotEmpty ? '$name ($rel)' : name,
                style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: Color(0xFF1A1A2E)),
              ),
              if (phone.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(phone,
                      style:
                          TextStyle(color: Colors.grey.shade600, fontSize: 13)),
                ),
            ],
          ),
        );
      }).toList(),
    );
  }

  // ── CARE & PLANS TAB ─────────────────────────────────────────────────────
  Widget _buildCarePlans() {
    if (_carePlans.isEmpty) {
      return _emptyState(Icons.favorite_border_rounded, 'No care plans found');
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: _carePlans.map((plan) {
        final tasks = (plan['care_plan_tasks'] as List<dynamic>? ?? [])
            .map((t) => Map<String, dynamic>.from(t as Map))
            .toList();

        return Container(
          margin: const EdgeInsets.only(bottom: 16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            boxShadow: [
              BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 10,
                  offset: const Offset(0, 3))
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Plan header
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFF1A73E8).withValues(alpha: 0.05),
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(16)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.favorite_rounded,
                        color: Color(0xFF1A73E8), size: 18),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _val(plan['name']?.toString(), fallback: 'Care Plan'),
                        style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                            color: Color(0xFF1A1A2E)),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: plan['status'] == 'active'
                            ? Colors.green.shade50
                            : Colors.grey.shade100,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        _val(plan['status']?.toString()),
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: plan['status'] == 'active'
                                ? Colors.green.shade700
                                : Colors.grey.shade600),
                      ),
                    ),
                  ],
                ),
              ),
              // Tasks
              if (tasks.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text('No tasks in this plan.',
                      style:
                          TextStyle(color: Colors.grey.shade500, fontSize: 13)),
                )
              else
                ...tasks.map((task) {
                  final category =
                      _val(task['category']?.toString(), fallback: '');
                  final taskName =
                      _val(task['task_name']?.toString(), fallback: 'Task');
                  final instructions =
                      task['instructions']?.toString().trim() ?? '';
                  final active = task['is_active'] == true;

                  return Container(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                    decoration: BoxDecoration(
                      border:
                          Border(top: BorderSide(color: Colors.grey.shade100)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: active
                                ? Colors.green.shade50
                                : Colors.grey.shade100,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(
                            active
                                ? Icons.check_circle_outline_rounded
                                : Icons.remove_circle_outline_rounded,
                            size: 16,
                            color: active
                                ? Colors.green.shade600
                                : Colors.grey.shade400,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (category.isNotEmpty)
                                Text(category,
                                    style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.grey.shade400,
                                        letterSpacing: 0.5)),
                              Text(taskName,
                                  style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                      color: Color(0xFF1A1A2E))),
                              if (instructions.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text(instructions,
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: Colors.grey.shade500),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                }),
            ],
          ),
        );
      }).toList(),
    );
  }

  // ── RISK TAB ─────────────────────────────────────────────────────────────
  Widget _buildRisk() {
    final c = _client!;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _sectionCard('Risk Assessment', [
          _infoRow('Priority Risk Rating',
              _val(c['priority_risk_rating']?.toString())),
          _infoRow('Emergency Response Level',
              _val(c['emergency_response_level']?.toString())),
          _infoRow('Risks', _val(c['risks']?.toString())),
          _infoRow(
              'Primary Diagnosis', _val(c['primary_diagnosis']?.toString())),
          _infoRow('Ailment Type', _val(c['client_ailment_type']?.toString())),
        ]),
        const SizedBox(height: 12),
        _sectionCard('Medical', [
          _infoRow(
              'Wheelchair User', c['wheelchair_user'] == true ? 'Yes' : 'No'),
          _infoRow('Has Catheter', c['has_catheter'] == true ? 'Yes' : 'No'),
          _infoRow(
              'Requires Oxygen', c['requires_oxygen'] == true ? 'Yes' : 'No'),
          _infoRow('COVID Vaccination',
              _val(c['covid_vaccination_status']?.toString())),
          _infoRow('Health Card', _val(c['health_card']?.toString())),
          _infoRow('Health Card Version',
              _val(c['health_card_version']?.toString())),
        ]),
        const SizedBox(height: 12),
        if (c['medical_notes'] != null)
          _sectionCard('Medical Notes', [
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                c['medical_notes'].toString(),
                style: TextStyle(
                    color: Colors.grey.shade700, fontSize: 14, height: 1.5),
              ),
            ),
          ]),
      ],
    );
  }

  // ── SCHEDULE TAB ─────────────────────────────────────────────────────────
  Widget _buildSchedule() {
    if (_schedule.isEmpty) {
      return _emptyState(
          Icons.calendar_today_rounded, 'No schedule configured');
    }

    const dayOrder = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday'
    ];

    final sorted = List<Map<String, dynamic>>.from(_schedule)
      ..sort((a, b) {
        final ai = dayOrder.indexOf(a['day_of_week'] ?? '');
        final bi = dayOrder.indexOf(b['day_of_week'] ?? '');
        return ai.compareTo(bi);
      });

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _sectionCard(
          'Weekly Schedule',
          sorted.map((s) {
            final day = _val(s['day_of_week']?.toString());
            final start = _val(s['start_time']?.toString(), fallback: '');
            final end = _val(s['end_time']?.toString(), fallback: '');
            final service = _val(s['service_type']?.toString(), fallback: '');
            final notes = _val(s['notes']?.toString(), fallback: '');

            return Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFF),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.grey.shade200),
              ),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: const Color(0xFF1A73E8).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Center(
                      child: Text(
                        day.length >= 3 ? day.substring(0, 3) : day,
                        style: const TextStyle(
                            color: Color(0xFF1A73E8),
                            fontWeight: FontWeight.w800,
                            fontSize: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(day,
                            style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                                color: Color(0xFF1A1A2E))),
                        if (start.isNotEmpty || end.isNotEmpty)
                          Text('$start – $end',
                              style: TextStyle(
                                  color: Colors.grey.shade600, fontSize: 13)),
                        if (service.isNotEmpty)
                          Text(service,
                              style: TextStyle(
                                  color: Colors.grey.shade500, fontSize: 12)),
                        if (notes.isNotEmpty)
                          Text(notes,
                              style: TextStyle(
                                  color: Colors.grey.shade400,
                                  fontSize: 12,
                                  fontStyle: FontStyle.italic)),
                      ],
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 12),
        _sectionCard('Scheduling Preferences', [
          _infoRow('Preferences',
              _val(_client!['scheduling_preferences']?.toString())),
          _infoRow(
              'Shift Start', _val(_client!['shift_start_time']?.toString())),
          _infoRow('Shift End', _val(_client!['shift_end_time']?.toString())),
        ]),
      ],
    );
  }

  // ── ADD NOTE ──────────────────────────────────────────────────────────────
  // Must match the prepend + Toronto-timestamp + session-author shape used by
  // time_tracking_page.dart and the Flask backend's
  // /client/<id>/progress-note endpoint. Otherwise notes added from this
  // page end up at the bottom of the list (the reader at line ~832 renders
  // in raw array order) and timestamp sorts don't line up.
  Future<void> _addNote() async {
    final text = _noteController.text.trim();
    if (text.isEmpty) return;

    setState(() => _isSavingNote = true);

    try {
      // 1. Toronto-local timestamp with explicit ±HH:MM offset (same format
      //    that time_tracking_page.dart writes, so date strings are
      //    comparable across writers).
      final toronto = tz.getLocation('America/Toronto');
      final nowToronto = tz.TZDateTime.now(toronto);
      final offset = nowToronto.timeZoneOffset;
      final hours = offset.inHours.abs().toString().padLeft(2, '0');
      final mins = (offset.inMinutes.abs() % 60).toString().padLeft(2, '0');
      final sign = offset.isNegative ? '-' : '+';
// Format using local Toronto fields directly, not toIso8601String()
      final isoStr =
          '${nowToronto.year}-${nowToronto.month.toString().padLeft(2, '0')}-${nowToronto.day.toString().padLeft(2, '0')}'
          'T${nowToronto.hour.toString().padLeft(2, '0')}:${nowToronto.minute.toString().padLeft(2, '0')}:${nowToronto.second.toString().padLeft(2, '0')}'
          '$sign$hours:$mins';

      // 2. Session-based author (falls back to the widget-supplied employee
      //    name only if the session has no full name set).
      final sessionName = await SessionManager.getFullName();
      final widgetName = [
        widget.employee.firstName,
        widget.employee.lastName,
      ].where((e) => e.isNotEmpty).join(' ');
      final authorDisplayName =
          (sessionName.isNotEmpty && sessionName != 'Nurse')
              ? sessionName
              : (widgetName.isNotEmpty ? widgetName : 'FLW Worker');

      final newNote = {
        'id': nowToronto.millisecondsSinceEpoch,
        'note': text,
        'date': isoStr,
        'timestamp': isoStr,
        'author': authorDisplayName,
      };

      // 3. PREPEND — matches backend (app.py:3802) and time_tracking_page
      //    (line 2213). Previously this page appended, which buried new
      //    notes at the bottom of the reader's list.
      final updatedNotes = [newNote, ..._progressNotes];

      await supabase
          .from('client_final')
          .update({'progress_notes': updatedNotes}).eq('id', widget.clientId);

      setState(() {
        _progressNotes = updatedNotes;
        _noteController.clear();
      });

      AppToast.show(context, 'Note added', type: ToastType.success);
    } catch (e) {
      AppToast.show(context, 'Failed to add note', type: ToastType.error);
    } finally {
      setState(() => _isSavingNote = false);
    }
  }

  // ── PROGRESS NOTES TAB ───────────────────────────────────────────────────
  Widget _buildProgressNotes() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // ✨ INPUT BOX
        Container(
          padding: const EdgeInsets.all(12),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 6,
              )
            ],
          ),
          child: Column(
            children: [
              TextField(
                controller: _noteController,
                maxLines: 3,
                decoration: InputDecoration(
                  hintText: 'Enter progress note...',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _isSavingNote ? null : _addNote,
                  child: _isSavingNote
                      ? const CircularProgressIndicator(color: Colors.white)
                      : const Text('Add Note'),
                ),
              )
            ],
          ),
        ),

        // 🔽 EXISTING NOTES LIST
        ..._progressNotes.map((note) {
          final text = _val(note['note']?.toString(), fallback: '');
          final author = _val(note['author']?.toString(), fallback: 'Unknown');
          final dateRaw =
              note['date']?.toString() ?? note['timestamp']?.toString() ?? '';
          String dateDisplay = dateRaw;
          try {
            final toronto = tz.getLocation('America/Toronto');
            final parsed = DateTime.parse(dateRaw);
            final torontoTime = tz.TZDateTime.from(parsed, toronto);
            dateDisplay =
                '${torontoTime.year}-${torontoTime.month.toString().padLeft(2, '0')}-${torontoTime.day.toString().padLeft(2, '0')}  ${torontoTime.hour.toString().padLeft(2, '0')}:${torontoTime.minute.toString().padLeft(2, '0')}';
          } catch (_) {}

          return Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 8,
                    offset: const Offset(0, 2))
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.person_rounded,
                        size: 14, color: Colors.grey.shade400),
                    const SizedBox(width: 6),
                    Text(author,
                        style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                            color: Color(0xFF1A1A2E))),
                    const Spacer(),
                    Text(dateDisplay,
                        style: TextStyle(
                            color: Colors.grey.shade400, fontSize: 11)),
                  ],
                ),
                if (text.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(text,
                      style: TextStyle(
                          color: Colors.grey.shade700,
                          fontSize: 14,
                          height: 1.5)),
                ],
              ],
            ),
          );
        }),
      ],
    );
  }

  // ── HELPERS ───────────────────────────────────────────────────────────────
  Widget _sectionCard(String title, List<Widget> children) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 10,
              offset: const Offset(0, 3))
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Row(
              children: [
                Container(
                    width: 3,
                    height: 16,
                    decoration: BoxDecoration(
                        color: const Color(0xFF1A73E8),
                        borderRadius: BorderRadius.circular(2))),
                const SizedBox(width: 10),
                Text(title,
                    style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                        color: Color(0xFF1A1A2E),
                        letterSpacing: -0.2)),
              ],
            ),
          ),
          const Divider(height: 1, thickness: 0.5),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: children),
          ),
        ],
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(label,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Colors.grey.shade500,
                    letterSpacing: 0.2)),
          ),
          Expanded(
            child: Text(value,
                style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: Color(0xFF1A1A2E))),
          ),
        ],
      ),
    );
  }

  Widget _emptyState(IconData icon, String message) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 52, color: Colors.grey.shade300),
          const SizedBox(height: 12),
          Text(message,
              style: TextStyle(
                  color: Colors.grey.shade500,
                  fontSize: 15,
                  fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }
}

class _TabItem {
  final IconData icon;
  final String label;
  const _TabItem(this.icon, this.label);
}

import 'package:flutter/material.dart';
import '../main.dart';
import '../models/employee.dart';
import '../services/app_toast_service.dart';
import 'client_profile_page.dart';

class ClientsPage extends StatefulWidget {
  final Employee employee;

  const ClientsPage({super.key, required this.employee});

  @override
  State<ClientsPage> createState() => _ClientsPageState();
}

class _ClientsPageState extends State<ClientsPage> {
  bool _isLoading = true;
  List<Map<String, dynamic>> _allClients = [];
  List<Map<String, dynamic>> _filtered = [];
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadClients();
    _searchController.addListener(_onSearch);
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadClients() async {
    setState(() => _isLoading = true);
    try {
      final response = await supabase
          .from('client_final')
          .select(
              'id, first_name, last_name, name, service_type, address, city, province, phone_main, status, priority_risk_rating, primary_diagnosis')
          .order('first_name', ascending: true);

      final clients = List<Map<String, dynamic>>.from(response);
      setState(() {
        _allClients = clients;
        _filtered = clients;
        _isLoading = false;
      });
    } catch (e) {
      final isNoInternet = e.toString().contains('SocketException') ||
          e.toString().contains('Failed host lookup') ||
          e.toString().contains('ClientException');
      if (mounted) {
        setState(() => _isLoading = false);
        AppToast.show(
          context,
          isNoInternet ? 'No internet connection.' : 'Error loading clients.',
          type: ToastType.error,
        );
      }
    }
  }

  void _onSearch() {
    final q = _searchController.text.toLowerCase().trim();
    setState(() {
      if (q.isEmpty) {
        _filtered = _allClients;
      } else {
        _filtered = _allClients.where((c) {
          final name = _fullName(c).toLowerCase();
          final city = (c['city'] ?? '').toString().toLowerCase();
          final service = (c['service_type'] ?? '').toString().toLowerCase();
          final diagnosis =
              (c['primary_diagnosis'] ?? '').toString().toLowerCase();
          final id = c['id'].toString();
          return name.contains(q) ||
              city.contains(q) ||
              service.contains(q) ||
              diagnosis.contains(q) ||
              id.contains(q);
        }).toList();
      }
    });
  }

  String _fullName(Map<String, dynamic> c) {
    final first = (c['first_name'] ?? '').toString().trim();
    final last = (c['last_name'] ?? '').toString().trim();
    if (first.isNotEmpty || last.isNotEmpty) return '$first $last'.trim();
    return (c['name'] ?? 'Unknown').toString();
  }

  String _initials(Map<String, dynamic> c) {
    final name = _fullName(c);
    final parts = name.split(' ').where((p) => p.isNotEmpty).toList();
    if (parts.length >= 2) {
      return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    } else if (parts.isNotEmpty) {
      return parts[0][0].toUpperCase();
    }
    return '?';
  }

  Color _avatarColor(Map<String, dynamic> c) {
    const colors = [
      Color(0xFF1A73E8),
      Color(0xFF0D47A1),
      Color(0xFF6A1B9A),
      Color(0xFF00796B),
      Color(0xFFE65100),
      Color(0xFF2E7D32),
      Color(0xFF4527A0),
      Color(0xFFC62828),
    ];
    final name = _fullName(c);
    return colors[name.length % colors.length];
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F7FA),
      appBar: AppBar(
        title: const Text('Clients',
            style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 20,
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
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Center(
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  '${_filtered.length}',
                  style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 13),
                ),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // ── Search bar ──────────────────────────────────────────────────
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: 'Search by name, city, service, diagnosis…',
                hintStyle: TextStyle(color: Colors.grey.shade400, fontSize: 14),
                prefixIcon:
                    Icon(Icons.search_rounded, color: Colors.grey.shade400),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: Icon(Icons.clear_rounded,
                            color: Colors.grey.shade400),
                        onPressed: () {
                          _searchController.clear();
                        },
                      )
                    : null,
                filled: true,
                fillColor: Colors.grey.shade50,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: Colors.grey.shade200),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: Colors.grey.shade200),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide:
                      const BorderSide(color: Color(0xFF1A73E8), width: 1.5),
                ),
              ),
            ),
          ),

          // ── List ────────────────────────────────────────────────────────
          Expanded(
            child: _isLoading
                ? const Center(
                    child: CircularProgressIndicator(color: Color(0xFF1A73E8)))
                : _filtered.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.people_outline_rounded,
                                size: 56, color: Colors.grey.shade300),
                            const SizedBox(height: 12),
                            Text('No clients found',
                                style: TextStyle(
                                    color: Colors.grey.shade500,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w500)),
                          ],
                        ),
                      )
                    : RefreshIndicator(
                        color: const Color(0xFF1A73E8),
                        onRefresh: _loadClients,
                        child: Builder(
                          builder: (context) {
                            final items = _getGroupedItems();
                            return ListView.builder(
                              padding:
                                  const EdgeInsets.fromLTRB(16, 12, 16, 24),
                              itemCount: items.length,
                              itemBuilder: (context, index) {
                                final item = items[index];
                                if (item is String) {
                                  return _buildSectionHeader(item);
                                }
                                return _buildClientCard(
                                    item as Map<String, dynamic>);
                              },
                            );
                          },
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  List<dynamic> _getGroupedItems() {
    if (_filtered.isEmpty) return [];

    // 1. Sort clients alphabetically by full name
    final sorted = List<Map<String, dynamic>>.from(_filtered)
      ..sort((a, b) =>
          _fullName(a).toLowerCase().compareTo(_fullName(b).toLowerCase()));

    // 2. Group into Map
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final c in sorted) {
      final name = _fullName(c);
      String char = '#';
      if (name.isNotEmpty) {
        final first = name[0].toUpperCase();
        if (RegExp(r'[A-Z]').hasMatch(first)) {
          char = first;
        }
      }
      grouped.putIfAbsent(char, () => []).add(c);
    }

    // 3. Create flat list with headers
    final List<dynamic> items = [];
    final keys = grouped.keys.toList()
      ..sort((a, b) {
        if (a == '#') return 1;
        if (b == '#') return -1;
        return a.compareTo(b);
      });

    for (final key in keys) {
      items.add(key); // The Header
      items.addAll(grouped[key]!); // The Clients
    }

    return items;
  }

  Widget _buildSectionHeader(String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 0, 8),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w900,
          color: Color(0xFF1A73E8),
          letterSpacing: 0.5,
        ),
      ),
    );
  }

  Widget _buildClientCard(Map<String, dynamic> c) {
    final name = _fullName(c);
    final city = (c['city'] ?? '').toString().trim();
    final province = (c['province'] ?? '').toString().trim();
    final location = [city, province].where((s) => s.isNotEmpty).join(', ');
    final service = (c['service_type'] ?? '').toString().trim();
    final risk = (c['priority_risk_rating'] ?? '').toString().trim();
    final color = _avatarColor(c);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () {
            Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => ClientProfilePage(
                clientId: c['id'] as int,
                employee: widget.employee,
              ),
            ));
          },
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                // Avatar
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Center(
                    child: Text(
                      _initials(c),
                      style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 16),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                // Info
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                              color: Color(0xFF1A1A2E)),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                      const SizedBox(height: 4),
                      if (location.isNotEmpty)
                        Row(
                          children: [
                            Icon(Icons.location_on_rounded,
                                size: 13, color: Colors.grey.shade400),
                            const SizedBox(width: 3),
                            Expanded(
                              child: Text(location,
                                  style: TextStyle(
                                      color: Colors.grey.shade500,
                                      fontSize: 12),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                            ),
                          ],
                        ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          if (service.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: const Color(0xFF1A73E8)
                                    .withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(service,
                                  style: const TextStyle(
                                      color: Color(0xFF1A73E8),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600)),
                            ),
                          if (service.isNotEmpty && risk.isNotEmpty)
                            const SizedBox(width: 6),
                          if (risk.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: _riskColor(risk).withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(risk,
                                  style: TextStyle(
                                      color: _riskColor(risk),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600)),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(Icons.chevron_right_rounded,
                    color: Colors.grey.shade300, size: 22),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

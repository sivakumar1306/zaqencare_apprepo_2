import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/care_plan_service.dart';

/// Revamped "Client Details" screen — mirrors the web profile layout.
///
/// Sections:
///   • Header (avatar initials + name + status badge)
///   • Personal Information
///   • Address
///   • Care Team
///   • Diagnosis & Conditions
///   • Mobility & Equipment
///   • Emergency Contacts
///   • Progress Notes  (from client_final.progress_notes JSONB)
///   • Shift Context   (skills / notes / service instructions from the shift)
///
/// The constructor signature is UNCHANGED so shift_page.dart needs NO edits.
class ClientDetailsScreen extends StatefulWidget {
  final int clientId;
  final String? shiftNotes;
  final String? skills;
  final String? progressNotes; // shift-level progress note (kept for compat)
  final String? serviceInstructions;

  const ClientDetailsScreen({
    super.key,
    required this.clientId,
    this.shiftNotes,
    this.skills,
    this.progressNotes,
    this.serviceInstructions,
  });

  @override
  State<ClientDetailsScreen> createState() => _ClientDetailsScreenState();
}

class _ClientDetailsScreenState extends State<ClientDetailsScreen> {
  // ─── palette (matches rest of app) ───────────────────────────────────────
  static const _navy = Color(0xFF1A1A2E);
  static const _blue = Color(0xFF1A73E8);
  static const _mint = Color(0xFFE8F0EE);
  static const _green = Color(0xFF2E7D32);
  static const _greenBg = Color(0xFFD6EBE0);

  // ─── state ───────────────────────────────────────────────────────────────
  final _service = CarePlanService();
  Map<String, dynamic>? _client;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadClient();
  }

  Future<void> _loadClient() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _service.getClientDetails(widget.clientId);
      if (mounted) {
        setState(() {
          _client = data;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  // ─── helpers ─────────────────────────────────────────────────────────────

  String _v(dynamic raw) {
    if (raw == null) return 'N/A';
    final s = raw.toString().trim();
    return s.isEmpty ? 'N/A' : s;
  }

  String _fullName(Map<String, dynamic> c) {
    final first = (c['first_name'] ?? '').toString().trim();
    final last = (c['last_name'] ?? '').toString().trim();
    final both = [first, last].where((s) => s.isNotEmpty).join(' ');
    if (both.isNotEmpty) return both;
    final name = (c['name'] ?? '').toString().trim();
    return name.isEmpty ? 'Unnamed Client' : name;
  }

  String _initials(String name) {
    final parts = name.trim().split(RegExp(r'\s+'));
    if (parts.length >= 2) {
      return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
    }
    return name.isNotEmpty ? name[0].toUpperCase() : '?';
  }

  String _address(Map<String, dynamic> c) {
    final parts = <String>[];
    for (final key in ['address', 'address_line2', 'city', 'province', 'zip']) {
      final v = c[key]?.toString().trim() ?? '';
      if (v.isNotEmpty) parts.add(v);
    }
    return parts.isEmpty ? 'N/A' : parts.join(', ');
  }

  String _medicalNotesString(dynamic raw) {
    if (raw == null) return 'N/A';
    if (raw is String) return raw.trim().isEmpty ? 'N/A' : raw.trim();
    if (raw is Map) {
      final note = raw['note'] ?? raw['text'] ?? raw['value'];
      if (note != null) return note.toString();
      return raw.entries.map((e) => '${e.key}: ${e.value}').join('\n');
    }
    return raw.toString();
  }

  List<_ProgressNote> _parseProgressNotes(dynamic raw) {
    if (raw == null) return [];
    if (raw is String) {
      final s = raw.trim();
      return s.isEmpty ? [] : [_ProgressNote(text: s)];
    }
    if (raw is List) {
      final notes = <_ProgressNote>[];
      for (final item in raw) {
        if (item == null) continue;
        if (item is String) {
          if (item.trim().isNotEmpty) {
            notes.add(_ProgressNote(text: item.trim()));
          }
        } else if (item is Map) {
          final text = (item['note'] ??
                  item['text'] ??
                  item['content'] ??
                  item['body'] ??
                  '')
              .toString()
              .trim();
          final date =
              (item['date'] ?? item['created_at'] ?? item['timestamp'] ?? '')
                  .toString()
                  .trim();
          final author =
              (item['author'] ?? item['nurse'] ?? item['created_by'] ?? '')
                  .toString()
                  .trim();
          if (text.isNotEmpty) {
            notes.add(_ProgressNote(text: text, date: date, author: author));
          }
        }
      }
      return notes;
    }
    if (raw is Map) {
      final text = (raw['note'] ?? raw['text'] ?? raw['content'] ?? '')
          .toString()
          .trim();
      final date = (raw['date'] ?? raw['created_at'] ?? '').toString().trim();
      final author = (raw['author'] ?? raw['nurse'] ?? '').toString().trim();
      return text.isEmpty
          ? []
          : [_ProgressNote(text: text, date: date, author: author)];
    }
    return [];
  }

  List<_EmergencyContact> _parseEmergencyContacts(dynamic raw) {
    if (raw == null) return [];
    if (raw is List) {
      return raw
          .whereType<Map>()
          .map((m) => _EmergencyContact(
                name: _v(m['name'] ?? m['full_name']),
                relationship: _v(m['relationship'] ?? m['relation']),
                phone: _v(m['phone'] ?? m['phone_number']),
              ))
          .toList();
    }
    return [];
  }

  bool _hasShiftContext() =>
      (widget.skills?.trim() ?? '').isNotEmpty ||
      (widget.shiftNotes?.trim() ?? '').isNotEmpty ||
      (widget.serviceInstructions?.trim() ?? '').isNotEmpty;

  void _copyToClipboard(String text) {
    if (text == 'N/A') return;
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Copied to clipboard'),
        duration: const Duration(seconds: 1),
        backgroundColor: _navy,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  String _formatNoteDate(String raw) {
    if (raw.isEmpty) return '';
    try {
      final dt = DateTime.parse(raw);
      return '${dt.day}/${dt.month}/${dt.year}';
    } catch (_) {
      return raw;
    }
  }

  // ─── root build ───────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _mint,
      appBar: AppBar(
        title: const Text(
          'Client Details',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 20,
            color: Colors.white,
            letterSpacing: -0.3,
          ),
        ),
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
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: _navy));
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.error_outline_rounded,
                  color: Colors.orange, size: 52),
              const SizedBox(height: 16),
              const Text('Something went wrong',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(_error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey.shade600)),
              const SizedBox(height: 24),
              ElevatedButton.icon(
                onPressed: _loadClient,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Retry'),
                style: ElevatedButton.styleFrom(
                    backgroundColor: _blue, foregroundColor: Colors.white),
              ),
            ],
          ),
        ),
      );
    }

    if (_client == null) return const Center(child: Text('Client not found'));

    final c = _client!;
    final name = _fullName(c);
    final status = _v(c['status']);
    final progressNotesDb = _parseProgressNotes(c['progress_notes']);
    final emergencyContacts = _parseEmergencyContacts(c['emergency_contacts']);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── 1. HEADER ────────────────────────────────────────────────────
          _headerCard(
            name: name,
            status: status,
            serviceType: _v(c['service_type']),
          ),
          const SizedBox(height: 20),

          // ── 2. PERSONAL INFORMATION ──────────────────────────────────────
          _sectionCard(
            icon: Icons.person_outline_rounded,
            title: 'Personal Information',
            children: [
              _row2(
                _field('First Name', _v(c['first_name'])),
                _field('Last Name', _v(c['last_name'])),
              ),
              _divider(),
              _row2(
                _field('Phone', _v(c['phone_main']), copyable: true),
                _field('Alt Phone', _v(c['phone_other']), copyable: true),
              ),
              _divider(),
              _row2(
                _field('Email', _v(c['email']), copyable: true),
                _field('Gender', _v(c['gender'])),
              ),
              _divider(),
              _row2(
                _field('Date of Birth', _v(c['date_of_birth'])),
                _field('Preferred Name', _v(c['preferred_name'])),
              ),
              _divider(),
              _row2(
                _field('Language', _v(c['preferred_language'])),
                _field('Ethnicity', _v(c['ethnicity'])),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // ── 3. ADDRESS ───────────────────────────────────────────────────
          _sectionCard(
            icon: Icons.location_on_outlined,
            title: 'Address',
            children: [
              _fieldFull('Address', _v(c['address']), copyable: true),
              _divider(),
              _row2(
                _field('City', _v(c['city'])),
                _field('Province', _v(c['province'])),
              ),
              _divider(),
              _row2(
                _field('Postal Code', _v(c['zip'])),
                _field('Country', _v(c['country'])),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // ── 4. CARE TEAM ─────────────────────────────────────────────────
          _sectionCard(
            icon: Icons.groups_outlined,
            title: 'Care Team',
            children: [
              _row2(
                _field('Assigned Doctor', _v(c['doctor'])),
                _field('Assigned Nurse', _v(c['nurse'])),
              ),
              _divider(),
              _fieldFull('Coordinator', _v(c['client_coordinator_name'])),
            ],
          ),
          const SizedBox(height: 16),

          // ── 5. DIAGNOSIS & CONDITIONS ────────────────────────────────────
          _sectionCard(
            icon: Icons.medical_information_outlined,
            title: 'Diagnosis & Conditions',
            children: [
              _fieldFull('Primary Diagnosis', _v(c['primary_diagnosis'])),
              _divider(),
              _fieldFull(
                  'Medical Notes', _medicalNotesString(c['medical_notes'])),
              _divider(),
              _fieldFull('Risks', _v(c['risks'])),
              _divider(),
              _row2(
                _field('Ailment Type', _v(c['client_ailment_type'])),
                _field('Risk Rating', _v(c['priority_risk_rating'])),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // ── 6. MOBILITY & EQUIPMENT ──────────────────────────────────────
          _sectionCard(
            icon: Icons.accessible_outlined,
            title: 'Mobility & Equipment',
            children: [
              Row(
                children: [
                  Expanded(
                      child:
                          _equipmentChip('Wheelchair', c['wheelchair_user'])),
                  const SizedBox(width: 12),
                  Expanded(
                      child: _equipmentChip('Catheter', c['has_catheter'])),
                  const SizedBox(width: 12),
                  Expanded(
                      child: _equipmentChip('Oxygen', c['requires_oxygen'])),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),

          // ── 7. EMERGENCY CONTACTS ────────────────────────────────────────
          _sectionCard(
            icon: Icons.emergency_outlined,
            title: 'Emergency Contacts',
            children: emergencyContacts.isEmpty
                ? [_emptyNote('No emergency contacts on file')]
                : emergencyContacts
                    .map((ec) => _emergencyContactTile(ec))
                    .toList(),
          ),
          const SizedBox(height: 16),

          // ── 8. PROGRESS NOTES ────────────────────────────────────────────
          _sectionCard(
            icon: Icons.notes_rounded,
            title: 'Progress Notes',
            children: [
              // Shift-level note (from shift.shift_progress_note) shown first
              if ((widget.progressNotes?.trim() ?? '').isNotEmpty) ...[
                _progressNoteTile(_ProgressNote(
                  text: widget.progressNotes!,
                  label: 'This Shift',
                )),
                if (progressNotesDb.isNotEmpty) _divider(),
              ],
              // Historical notes from client_final.progress_notes JSONB
              if (progressNotesDb.isEmpty &&
                  (widget.progressNotes?.trim() ?? '').isEmpty)
                _emptyNote('No progress notes recorded yet')
              else
                ...progressNotesDb.asMap().entries.map((entry) => Column(
                      children: [
                        _progressNoteTile(entry.value),
                        if (entry.key < progressNotesDb.length - 1) _divider(),
                      ],
                    )),
            ],
          ),
          const SizedBox(height: 16),

          // ── 9. SHIFT CONTEXT (skills / notes / instructions) ─────────────
          if (_hasShiftContext())
            _sectionCard(
              icon: Icons.work_outline_rounded,
              title: 'Shift Context',
              children: [
                if ((widget.skills?.trim() ?? '').isNotEmpty) ...[
                  _fieldFull('Skills Required', widget.skills!),
                  _divider(),
                ],
                if ((widget.shiftNotes?.trim() ?? '').isNotEmpty) ...[
                  _fieldFull('Shift Notes', widget.shiftNotes!),
                  _divider(),
                ],
                if ((widget.serviceInstructions?.trim() ?? '').isNotEmpty)
                  _fieldFull(
                      'Service Instructions', widget.serviceInstructions!),
              ],
            ),

          const SizedBox(height: 24),

          // ── CLOSE BUTTON ─────────────────────────────────────────────────
          SizedBox(
            height: 56,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: _blue,
                foregroundColor: Colors.white,
                elevation: 4,
                shadowColor: Colors.black26,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16)),
              ),
              onPressed: () => Navigator.pop(context),
              child: const Text('Close',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            ),
          ),
        ],
      ),
    );
  }

  // ─── HEADER CARD ──────────────────────────────────────────────────────────

  Widget _headerCard({
    required String name,
    required String status,
    required String serviceType,
  }) {
    final initials = _initials(name);
    final isActive = status.toLowerCase() == 'active';

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF1A73E8), Color(0xFF0D47A1)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: _blue.withValues(alpha: 0.3),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        children: [
          // Avatar with initials
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.2),
              shape: BoxShape.circle,
              border: Border.all(
                  color: Colors.white.withValues(alpha: 0.4), width: 2),
            ),
            child: Center(
              child: Text(
                initials,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
          const SizedBox(width: 16),
          // Name + service type
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  serviceType == 'N/A' ? 'Care Service' : serviceType,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.8),
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          // Status badge
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: isActive ? _greenBg : Colors.white.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              status.toUpperCase(),
              style: TextStyle(
                color: isActive ? _green : Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─── SECTION CARD ─────────────────────────────────────────────────────────

  Widget _sectionCard({
    required IconData icon,
    required String title,
    required List<Widget> children,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Section header row
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: _blue.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon, size: 18, color: _blue),
                ),
                const SizedBox(width: 10),
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: _navy,
                    letterSpacing: 0.1,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, thickness: 0.8, color: Color(0xFFEEEEEE)),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: children,
            ),
          ),
        ],
      ),
    );
  }

  // ─── FIELD WIDGETS ────────────────────────────────────────────────────────

  Widget _row2(Widget left, Widget right) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: left),
          const SizedBox(width: 16),
          Expanded(child: right),
        ],
      );

  Widget _fieldFull(String label, String value, {bool copyable = false}) =>
      _field(label, value, copyable: copyable);

  Widget _field(String label, String value, {bool copyable = false}) {
    final isEmpty = value == 'N/A';
    return GestureDetector(
      onTap: copyable && !isEmpty ? () => _copyToClipboard(value) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: Colors.grey.shade500,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.3,
                  ),
                ),
                if (copyable && !isEmpty) ...[
                  const SizedBox(width: 4),
                  Icon(Icons.copy_rounded,
                      size: 11, color: Colors.grey.shade400),
                ],
              ],
            ),
            const SizedBox(height: 4),
            Text(
              value,
              style: TextStyle(
                color: isEmpty ? Colors.grey.shade400 : _navy,
                fontSize: 14,
                fontWeight: isEmpty ? FontWeight.w400 : FontWeight.w600,
                fontStyle: isEmpty ? FontStyle.italic : FontStyle.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _divider() => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Divider(color: Colors.grey.shade100, thickness: 1, height: 1),
      );

  Widget _emptyNote(String msg) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text(
          msg,
          style: TextStyle(
            fontSize: 13,
            color: Colors.grey.shade400,
            fontStyle: FontStyle.italic,
          ),
        ),
      );

  // ─── EQUIPMENT CHIP ───────────────────────────────────────────────────────

  Widget _equipmentChip(String label, dynamic value) {
    final active = value is bool ? value : false;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
      decoration: BoxDecoration(
        color: active ? _green.withValues(alpha: 0.08) : Colors.grey.shade50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: active ? _green.withValues(alpha: 0.3) : Colors.grey.shade200,
        ),
      ),
      child: Column(
        children: [
          Icon(
            _equipmentIcon(label),
            size: 22,
            color: active ? _green : Colors.grey.shade400,
          ),
          const SizedBox(height: 6),
          Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: active ? _green : Colors.grey.shade500,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            active ? 'Yes' : 'No',
            style: TextStyle(
              fontSize: 11,
              color: active ? _green : Colors.grey.shade400,
            ),
          ),
        ],
      ),
    );
  }

  IconData _equipmentIcon(String label) {
    switch (label.toLowerCase()) {
      case 'wheelchair':
        return Icons.accessible_rounded;
      case 'catheter':
        return Icons.water_drop_outlined;
      case 'oxygen':
        return Icons.air_rounded;
      default:
        return Icons.medical_services_outlined;
    }
  }

  // ─── EMERGENCY CONTACT TILE ───────────────────────────────────────────────

  Widget _emergencyContactTile(_EmergencyContact ec) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.red.shade50,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.person_outline_rounded,
                size: 20, color: Colors.red.shade400),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(ec.name,
                    style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        color: _navy)),
                if (ec.relationship != 'N/A')
                  Text(ec.relationship,
                      style:
                          TextStyle(fontSize: 12, color: Colors.grey.shade500)),
              ],
            ),
          ),
          if (ec.phone != 'N/A')
            GestureDetector(
              onTap: () => _copyToClipboard(ec.phone),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: _blue.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.phone_rounded, size: 13, color: _blue),
                    const SizedBox(width: 4),
                    Text(ec.phone,
                        style: const TextStyle(
                            fontSize: 12,
                            color: _blue,
                            fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ─── PROGRESS NOTE TILE ───────────────────────────────────────────────────

  Widget _progressNoteTile(_ProgressNote note) {
    final hasMeta =
        note.date.isNotEmpty || note.author.isNotEmpty || note.label != null;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (hasMeta)
            Row(
              children: [
                if (note.label != null)
                  Container(
                    margin: const EdgeInsets.only(right: 8),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: _blue.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      note.label!,
                      style: const TextStyle(
                          fontSize: 10,
                          color: _blue,
                          fontWeight: FontWeight.w700),
                    ),
                  ),
                if (note.date.isNotEmpty)
                  Text(_formatNoteDate(note.date),
                      style:
                          TextStyle(fontSize: 11, color: Colors.grey.shade500)),
                if (note.date.isNotEmpty && note.author.isNotEmpty)
                  Text(' · ', style: TextStyle(color: Colors.grey.shade400)),
                if (note.author.isNotEmpty)
                  Text(note.author,
                      style: TextStyle(
                          fontSize: 11,
                          color: Colors.grey.shade500,
                          fontStyle: FontStyle.italic)),
              ],
            ),
          if (hasMeta) const SizedBox(height: 6),
          Text(note.text,
              style: const TextStyle(fontSize: 14, color: _navy, height: 1.5)),
        ],
      ),
    );
  }
}

// ─── DATA CLASSES ─────────────────────────────────────────────────────────────

class _ProgressNote {
  final String text;
  final String date;
  final String author;
  final String? label;

  const _ProgressNote({
    required this.text,
    this.date = '',
    this.author = '',
    this.label,
  });
}

class _EmergencyContact {
  final String name;
  final String relationship;
  final String phone;

  const _EmergencyContact({
    required this.name,
    required this.relationship,
    required this.phone,
  });
}

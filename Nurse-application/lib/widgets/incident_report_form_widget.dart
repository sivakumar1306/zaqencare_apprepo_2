import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:signature/signature.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'dart:typed_data';
import '../main.dart';
import '../services/session.dart';
import '../services/report_service.dart';

class IncidentReportFormWidget extends StatefulWidget {
  const IncidentReportFormWidget({super.key});

  @override
  State<IncidentReportFormWidget> createState() =>
      _IncidentReportFormWidgetState();
}

class _IncidentReportFormWidgetState extends State<IncidentReportFormWidget> {
  final _formKey = GlobalKey<FormState>();

  // PART 1: REPORT COMPLETED BY
  final _jobTitleController = TextEditingController();
  final _telephoneController = TextEditingController();
  final _emailController = TextEditingController();
  final _supervisorReportedToController = TextEditingController();
  final _locationController = TextEditingController();

  // Dates/Times
  DateTime? _dateReported;
  TimeOfDay? _timeReported;
  DateTime? _incidentDate;
  TimeOfDay? _incidentTime;

  // PART 2: INDIVIDUALS INVOLVED
  final _workersController = TextEditingController();
  final _clientsController = TextEditingController();
  final _othersController = TextEditingController();

  // Witnesses
  final _witnessNameController = TextEditingController();
  final _witnessTitleController = TextEditingController();
  final _witnessContactController = TextEditingController();

  // PART 3: STATEMENT OF INCIDENT
  final _incidentDescriptionController = TextEditingController();
  final _whoReportedController = TextEditingController();
  final _whatStatedController = TextEditingController();
  final _personalObservationController = TextEditingController();
  final _sequenceController = TextEditingController();

  bool _painExpressed = false;
  final _clientConditionController = TextEditingController();

  final _immediateActionsController = TextEditingController();
  final _whoInformedController = TextEditingController();

  final _injuryDetailsController = TextEditingController();

  bool _environmentalHazards = false;

  // Signature
  final SignatureController _signatureController = SignatureController(
    penStrokeWidth: 3,
    penColor: Colors.black,
    exportBackgroundColor: Colors.white,
  );
  Uint8List? _signatureImage;
  String? _uploadedSignatureUrl;

  bool _medicalAttentionRequired = false;
  bool _isSubmitting = false;

  @override
  void dispose() {
    _jobTitleController.dispose();
    _telephoneController.dispose();
    _emailController.dispose();
    _supervisorReportedToController.dispose();
    _locationController.dispose();
    _workersController.dispose();
    _clientsController.dispose();
    _othersController.dispose();
    _witnessNameController.dispose();
    _witnessTitleController.dispose();
    _witnessContactController.dispose();
    _incidentDescriptionController.dispose();
    _whoReportedController.dispose();
    _whatStatedController.dispose();
    _personalObservationController.dispose();
    _sequenceController.dispose();
    _clientConditionController.dispose();
    _immediateActionsController.dispose();
    _whoInformedController.dispose();
    _injuryDetailsController.dispose();
    _signatureController.dispose();
    super.dispose();
  }

  Future<void> _selectDate(BuildContext context, bool isReported) async {
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );
    if (!mounted) return;
    if (picked != null) {
      setState(() {
        if (isReported) {
          _dateReported = picked;
        } else {
          _incidentDate = picked;
        }
      });
    }
  }

  Future<void> _selectTime(BuildContext context, bool isReported) async {
    final TimeOfDay? picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.now(),
    );
    if (!mounted) return;
    if (picked != null) {
      setState(() {
        if (isReported) {
          _timeReported = picked;
        } else {
          _incidentTime = picked;
        }
      });
    }
  }

  Future<String?> _uploadSignatureToSupabase(Uint8List signatureBytes) async {
    try {
      final supabase = Supabase.instance.client;
      final fileName =
          'incident_sig_${DateTime.now().millisecondsSinceEpoch}.png';

      await supabase.storage
          .from('injury_signatures')
          .uploadBinary(fileName, signatureBytes);

      final publicUrl =
          supabase.storage.from('injury_signatures').getPublicUrl(fileName);
      return publicUrl;
    } catch (e) {
      debugPrint('Error uploading signature: $e');
      return null;
    }
  }

  Future<void> _submitForm() async {
    if (!_formKey.currentState!.validate()) return;

    // FIX: double-submit guard
    if (_isSubmitting) return;

    setState(() => _isSubmitting = true);

    try {
      final empId = await SessionManager.getEmpId();
      if (empId == null) {
        if (mounted) {
          context.showSnackBar('You must be logged in to submit a report.',
              isError: true);
          setState(() => _isSubmitting = false);
        }
        return;
      }

      // Upload signature
      if (_signatureImage != null) {
        final uploadedUrl = await _uploadSignatureToSupabase(_signatureImage!);
        if (uploadedUrl != null) {
          _uploadedSignatureUrl = uploadedUrl;
        }
      }

      String? val(TextEditingController c) {
        final text = c.text.trim();
        if (text.isEmpty ||
            text.toUpperCase() == 'N/A' ||
            text == 'Not Provided') {
          return null;
        }
        return text;
      }

      final fullName = await SessionManager.getFullName();
      final reporterName = fullName.isEmpty ? null : fullName;

      final data = {
        'job_title': val(_jobTitleController),
        'work_location': val(_locationController),
        'supervisor_name': val(_supervisorReportedToController),
        'incident_date': _incidentDate != null
            ? DateFormat('yyyy-MM-dd').format(_incidentDate!)
            : null,
        'incident_time': _incidentTime != null
            ? '${_incidentTime!.hour.toString().padLeft(2, '0')}:${_incidentTime!.minute.toString().padLeft(2, '0')}:00'
            : null,
        'incident_location': val(_locationController),
        'who_reported': val(_whoReportedController),
        'incident_description': val(_incidentDescriptionController),
        'sequence_of_events': val(_sequenceController),
        'client_condition': val(_clientConditionController),
        'pain_expressed': _painExpressed,
        'medical_attention_required': _medicalAttentionRequired,
        'environmental_hazards': _environmentalHazards,
        'immediate_actions': val(_immediateActionsController),
        'who_was_informed': val(_whoInformedController),
        'reporter_name': reporterName,
        // FIX: telephone column is TEXT in DB, not INT — send as string
        'telephone': val(_telephoneController),
        'email': val(_emailController),
        'supervisor_notified': val(_supervisorReportedToController),
        'date_reported': _dateReported != null
            ? DateFormat('yyyy-MM-dd').format(_dateReported!)
            : DateFormat('yyyy-MM-dd').format(DateTime.now()),
        'time_reported': _timeReported != null
            ? '${_timeReported!.hour.toString().padLeft(2, '0')}:${_timeReported!.minute.toString().padLeft(2, '0')}:00'
            : DateFormat('HH:mm:ss').format(DateTime.now()),
        'workers': val(_workersController),
        'clients': val(_clientsController),
        'others': val(_othersController),
        // FIX: DB column is 'withness_name' (with typo) — must match exactly
        'withness_name': val(_witnessNameController),
        'witness_job_title': val(_witnessTitleController),
        'witness_contact': val(_witnessContactController),
        'witness_statement': val(_whatStatedController),
        'personal_observation': val(_personalObservationController),
        'injuries': val(_injuryDetailsController),
        'reporter_signature': _uploadedSignatureUrl != null
            ? {'url': _uploadedSignatureUrl}
            : null,
        'status': 'submitted',
        'created_at': DateTime.now().toIso8601String(),
      };

      debugPrint('📤 Submitting incident report for emp_id=$empId');

      final success = await ReportService.submitReport(
        type: 'incident',
        empId: empId,
        data: data,
      );

      if (mounted) {
        if (success) {
          context.showSnackBar('✅ Incident report submitted successfully');
          _resetForm();
        } else {
          context.showSnackBar('❌ Failed to submit report', isError: true);
        }
      }
    } catch (e) {
      debugPrint('❌ Incident report submit error: $e');
      if (mounted) {
        context.showSnackBar('❌ Failed to submit report: $e', isError: true);
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  void _resetForm() {
    _formKey.currentState!.reset();
    _locationController.clear();
    _jobTitleController.clear();
    _telephoneController.clear();
    _emailController.clear();
    _supervisorReportedToController.clear();
    _workersController.clear();
    _clientsController.clear();
    _othersController.clear();
    _witnessNameController.clear();
    _witnessTitleController.clear();
    _witnessContactController.clear();
    _incidentDescriptionController.clear();
    _whoReportedController.clear();
    _whatStatedController.clear();
    _personalObservationController.clear();
    _sequenceController.clear();
    _clientConditionController.clear();
    _immediateActionsController.clear();
    _whoInformedController.clear();
    _injuryDetailsController.clear();
    _signatureController.clear();
    setState(() {
      _incidentDate = null;
      _incidentTime = null;
      _dateReported = null;
      _timeReported = null;
      _medicalAttentionRequired = false;
      _painExpressed = false;
      _environmentalHazards = false;
      _signatureImage = null;
      _uploadedSignatureUrl = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF1F1),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFFFDADA)),
            ),
            child: Row(
              children: const [
                Icon(Icons.warning_amber_rounded,
                    color: Color(0xFFD32F2F), size: 20),
                SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Please notify the Supervisor/Coordinator prior to the end of the shift',
                    style: TextStyle(
                        color: Color(0xFFD32F2F),
                        fontWeight: FontWeight.bold,
                        fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          _buildSectionHeader('PART 1: REPORT COMPLETED BY'),
          const SizedBox(height: 16),
          _buildTextField(
            controller: _jobTitleController,
            label: 'Job Title',
            icon: Icons.badge_outlined,
          ),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _telephoneController,
              label: 'Telephone #',
              icon: Icons.phone_rounded),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _emailController,
              label: 'Email Address',
              icon: Icons.email_outlined,
              required: false),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _locationController,
              label: 'Work Location / Incident Location',
              icon: Icons.place_rounded),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _supervisorReportedToController,
              label: 'Supervisor/Designate Reported To',
              icon: Icons.person_search_rounded),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                  child: _buildDateTimePicker(
                      context, 'Date Reported', true, true)),
              const SizedBox(width: 16),
              Expanded(
                  child: _buildDateTimePicker(
                      context, 'Time Reported', false, true)),
            ],
          ),
          const SizedBox(height: 32),
          _buildSectionHeader('PART 2: INDIVIDUALS INVOLVED'),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _workersController,
              label: 'Workers Involved',
              required: false,
              icon: Icons.group_rounded),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _clientsController,
              label: 'Clients Involved',
              required: false,
              icon: Icons.person_outline_rounded),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _othersController,
              label: 'Other Individuals',
              required: false,
              icon: Icons.info_outline_rounded),
          const SizedBox(height: 24),
          const Text('Witness Information',
              style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                  color: Color(0xFF1A1A2E))),
          const SizedBox(height: 12),
          _buildTextField(
              controller: _witnessNameController,
              label: 'Witness Name',
              required: false,
              icon: Icons.person_pin_rounded),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _witnessTitleController,
              label: 'Witness Job Title',
              required: false),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _witnessContactController,
              label: 'Witness Contact Number',
              required: false,
              icon: Icons.contact_phone_rounded),
          const SizedBox(height: 32),
          _buildSectionHeader('PART 3: STATEMENT OF INCIDENT'),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                  child: _buildDateTimePicker(
                      context, 'Date of Incident', true, false)),
              const SizedBox(width: 16),
              Expanded(
                  child: _buildDateTimePicker(
                      context, 'Time of Incident', false, false)),
            ],
          ),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _incidentDescriptionController,
              label: 'What was the incident?',
              maxLines: 3),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _whoReportedController,
              label: 'Who reported the incident?'),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _whatStatedController,
              label: 'What exactly did they state?',
              maxLines: 2),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _personalObservationController,
              label: 'Your personal observations',
              maxLines: 2),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _sequenceController,
              label: 'Sequence of events leading up to incident',
              maxLines: 3),
          const SizedBox(height: 24),
          const Divider(),
          const SizedBox(height: 24),
          _buildCheckboxTile(
            title: 'Did the client express pain/discomfort?',
            value: _painExpressed,
            onChanged: (val) => setState(() => _painExpressed = val ?? false),
          ),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _clientConditionController,
              label: 'Client\'s condition (alert, responsive...)',
              maxLines: 2),
          const SizedBox(height: 24),
          _buildCheckboxTile(
            title: 'Did anyone get hurt/require medical attention?',
            value: _medicalAttentionRequired,
            onChanged: (val) =>
                setState(() => _medicalAttentionRequired = val ?? false),
          ),
          if (_medicalAttentionRequired) ...[
            const SizedBox(height: 16),
            _buildTextField(
                controller: _injuryDetailsController,
                label: 'Injury details / Attention required',
                maxLines: 2),
          ],
          const SizedBox(height: 24),
          _buildCheckboxTile(
            title: 'Were environmental hazards present?',
            value: _environmentalHazards,
            onChanged: (val) =>
                setState(() => _environmentalHazards = val ?? false),
          ),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _immediateActionsController,
              label: 'What actions did you take immediately?',
              maxLines: 3),
          const SizedBox(height: 16),
          _buildTextField(
              controller: _whoInformedController, label: 'Who was informed?'),
          const SizedBox(height: 32),
          const Text('Declaration',
              style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                  color: Color(0xFF1A1A2E))),
          const SizedBox(height: 8),
          Text(
              'I confirm that to the best of my knowledge the information contained in this document is true, complete, and correct.',
              style: TextStyle(color: Colors.grey.shade700, height: 1.4)),
          const SizedBox(height: 20),
          Container(
            decoration: BoxDecoration(
              color: const Color(0xFFF8F9FB),
              border: Border.all(color: Colors.grey.shade200),
              borderRadius: BorderRadius.circular(16),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Column(
                children: [
                  Signature(
                    controller: _signatureController,
                    height: 150,
                    backgroundColor: Colors.white,
                  ),
                  Container(
                    color: Colors.grey.shade50,
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        TextButton.icon(
                          icon: const Icon(Icons.clear,
                              size: 20, color: Colors.red),
                          label: const Text('Clear',
                              style: TextStyle(color: Colors.red)),
                          onPressed: () => _signatureController.clear(),
                        ),
                        TextButton.icon(
                          icon: const Icon(Icons.check_circle_outline,
                              size: 20, color: Color(0xFF1A73E8)),
                          label: const Text('Save Signature',
                              style: TextStyle(color: Color(0xFF1A73E8))),
                          onPressed: () async {
                            final signature =
                                await _signatureController.toPngBytes();
                            if (signature != null) {
                              setState(() => _signatureImage = signature);
                              if (context.mounted) {
                                context.showSnackBar('Signature captured!');
                              }
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_signatureImage != null) ...[
            const SizedBox(height: 12),
            const Row(
              children: [
                Icon(Icons.check_circle, color: Color(0xFF4CAF50), size: 16),
                SizedBox(width: 8),
                Text('Signature ready',
                    style: TextStyle(
                        color: Color(0xFF4CAF50), fontWeight: FontWeight.bold)),
              ],
            ),
          ],
          const SizedBox(height: 48),
          SizedBox(
            width: double.infinity,
            height: 56,
            child: ElevatedButton(
              onPressed: _isSubmitting ? null : _submitForm,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1A73E8),
                foregroundColor: Colors.white,
                elevation: 4,
                // FIX: withValues(alpha:) instead of deprecated withOpacity()
                shadowColor: Colors.black.withValues(alpha: 0.2),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16)),
              ),
              child: _isSubmitting
                  ? const CircularProgressIndicator(color: Colors.white)
                  : const Text('Submit Report',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 16),
      decoration: BoxDecoration(
        color: const Color(0xFFF0F4FF),
        border:
            const Border(left: BorderSide(color: Color(0xFF1A73E8), width: 4)),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        title,
        style: const TextStyle(
          color: Color(0xFF1A73E8),
          fontWeight: FontWeight.w900,
          fontSize: 13,
          letterSpacing: 0.5,
        ),
      ),
    );
  }

  Widget _buildDateTimePicker(
      BuildContext context, String label, bool isDate, bool isReported) {
    final valDate = isReported ? _dateReported : _incidentDate;
    final valTime = isReported ? _timeReported : _incidentTime;

    String text = 'Tap to select';
    if (isDate) {
      if (valDate != null) text = DateFormat('yyyy-MM-dd').format(valDate);
    } else {
      if (valTime != null) text = valTime.format(context);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(
                color: Colors.grey.shade700,
                fontWeight: FontWeight.bold,
                fontSize: 13)),
        const SizedBox(height: 8),
        InkWell(
          onTap: () => isDate
              ? _selectDate(context, isReported)
              : _selectTime(context, isReported),
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: const Color(0xFFF8F9FB),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: Row(
              children: [
                Icon(
                    isDate
                        ? Icons.calendar_today_rounded
                        : Icons.access_time_rounded,
                    size: 18,
                    color: const Color(0xFF1A1A2E)),
                const SizedBox(width: 12),
                Expanded(
                    child: Text(text,
                        style: const TextStyle(
                            color: Color(0xFF1A1A2E),
                            fontWeight: FontWeight.w500))),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    int maxLines = 1,
    bool required = true,
    IconData? icon,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(
                color: Colors.grey.shade700,
                fontWeight: FontWeight.bold,
                fontSize: 13)),
        const SizedBox(height: 8),
        TextFormField(
          controller: controller,
          maxLines: maxLines,
          decoration: InputDecoration(
            prefixIcon: icon != null
                ? Icon(icon, size: 20, color: const Color(0xFF1A1A2E))
                : null,
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: Colors.grey.shade200)),
            enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: Colors.grey.shade200)),
            focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide:
                    const BorderSide(color: Color(0xFF1A73E8), width: 1.5)),
            filled: true,
            fillColor: const Color(0xFFF8F9FB),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          ),
        ),
      ],
    );
  }

  Widget _buildCheckboxTile({
    required String title,
    required bool value,
    required Function(bool?) onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade100),
      ),
      child: CheckboxListTile(
        title: Text(title,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
        value: value,
        onChanged: onChanged,
        controlAffinity: ListTileControlAffinity.leading,
        contentPadding: EdgeInsets.zero,
        activeColor: const Color(0xFF1A73E8),
      ),
    );
  }
}

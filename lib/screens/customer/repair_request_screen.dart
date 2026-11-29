import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter, LengthLimitingTextInputFormatter;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:image_picker/image_picker.dart';
import '../../utils/constants.dart';
import '../../utils/colors.dart';
import '../../utils/ui_widgets.dart';
import '../../services/storage_service.dart';
import '../../services/appliance_service.dart';
import '../../widget/shop_closed_notice.dart';
import '../../utils/shop_schedule.dart';
import 'troubleshooting_screen.dart';

class RepairRequestScreen extends StatefulWidget {
  const RepairRequestScreen({super.key});

  @override
  State<RepairRequestScreen> createState() => _RepairRequestScreenState();
}

class _RepairRequestScreenState extends State<RepairRequestScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _contactController = TextEditingController();
  final _addressController = TextEditingController();
  final _problemController = TextEditingController();

  final _brandController = TextEditingController();
  final _modelController = TextEditingController();
  final StorageService _storageService = StorageService();
  String? _selectedAppliance;
  Uint8List? _selectedImage;
  bool _isLoading = false;

  // Everything this customer had repaired (or requested) before: saved
  // appliances plus older requests that have no appliance record yet.
  // Picking one links the new request to the same appliance and QR sticker.
  List<_ApplianceChoice> _choices = [];

  // "Has this appliance been repaired here before?" (default: No)
  bool _repairedBefore = false;
  // Link to an existing appliance record (null = new appliance)
  String? _selectedApplianceId;
  // Old requests that have no appliance record yet (made before appliance
  // IDs). Admin attaches those old repairs to the history when the new one
  // is done.
  List<String> _previousTrackingIds = [];
  String _linkedTitle = '';
  int _linkedRepairs = 0;
  final _oldIdController = TextEditingController();
  bool _lookingUp = false;
  String? _lookupError;

  bool get _isLinked =>
      _selectedApplianceId != null || _previousTrackingIds.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _loadCustomerInfo();
    _loadMyAppliances();
  }

  Future<void> _loadCustomerInfo() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    try {
      final doc = await FirebaseFirestore.instance
          .collection('customers')
          .doc(uid)
          .get()
          .timeout(const Duration(seconds: 10));

      // Use data() so a missing field gives '' instead of throwing.
      final data = doc.data();
      if (data != null && mounted) {
        setState(() {
          _nameController.text = (data['name'] as String?) ?? '';
          _contactController.text = (data['contactNumber'] as String?) ?? '';
          _addressController.text = (data['address'] as String?) ?? '';
        });
      }
    } catch (_) {
      // Prefill is optional; the customer can type the details manually.
    }
  }

  Future<void> _loadMyAppliances() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    final choices = <_ApplianceChoice>[];
    final knownIds = <String>{};

    DateTime? later(DateTime? a, DateTime? b) =>
        a == null ? b : (b == null ? a : (b.isAfter(a) ? b : a));

    // 1) Saved appliance records
    try {
      final docs = await ApplianceService().myAppliances(uid);
      for (final d in docs) {
        final data = d.data();
        DateTime? last;
        final history = data['history'];
        if (history is List) {
          for (final h in history) {
            if (h is Map && h['completedAt'] is Timestamp) {
              last = later(last, (h['completedAt'] as Timestamp).toDate());
            }
          }
        }
        last ??= (data['createdAt'] is Timestamp)
            ? (data['createdAt'] as Timestamp).toDate()
            : null;
        choices.add(_ApplianceChoice(
          applianceId: d.id,
          type: data['applianceType'] as String?,
          brand: data['brand'] as String?,
          model: data['applianceModel'] as String?,
          repairs: (data['repairCount'] as num?)?.toInt() ?? 0,
          last: last,
        ));
        knownIds.add(d.id);
      }
    } catch (_) {
      // Optional: the old tracking ID field still works.
    }

    // 2) The customer's older requests (also those made before appliance
    //    records existed), grouped per appliance.
    try {
      final snap = await FirebaseFirestore.instance
          .collection('repairRequests')
          .where('customerId', isEqualTo: uid)
          .get()
          .timeout(const Duration(seconds: 10));
      final orphans = <String, _ApplianceChoice>{};
      final legacy = <String, _ApplianceChoice>{};
      for (final r in snap.docs) {
        final d = r.data();
        final status = (d['status'] as String?) ?? '';
        if (status == AppConstants.statusDeclined) continue;
        final applianceId = ((d['applianceId'] as String?) ?? '').trim();
        if (applianceId.isNotEmpty && knownIds.contains(applianceId)) continue;

        final created = (d['createdAt'] is Timestamp)
            ? (d['createdAt'] as Timestamp).toDate()
            : null;
        final done = status == AppConstants.statusCompleted ? 1 : 0;
        final type = d['applianceType'] as String?;
        final brand = d['brand'] as String?;
        final model = d['applianceModel'] as String?;

        if (applianceId.isNotEmpty) {
          // Has an appliance ID but the record could not be read
          final c = orphans.putIfAbsent(
              applianceId,
              () => _ApplianceChoice(
                  applianceId: applianceId,
                  type: type,
                  brand: brand,
                  model: model));
          c.repairs += done;
          c.last = later(c.last, created);
        } else {
          final key = '${type ?? ''}|${brand ?? ''}|${model ?? ''}'
              .toLowerCase()
              .trim();
          final c = legacy.putIfAbsent(
              key,
              () => _ApplianceChoice(
                  type: type, brand: brand, model: model));
          c.previousTrackingIds.add(r.id);
          c.repairs += done;
          c.last = later(c.last, created);
        }
      }
      choices.addAll(orphans.values);
      choices.addAll(legacy.values);
    } catch (_) {
      // Optional: the old tracking ID field still works.
    }

    // Newest first
    choices.sort((a, b) => (b.last ?? DateTime(1970))
        .compareTo(a.last ?? DateTime(1970)));
    if (mounted) setState(() => _choices = choices);
  }

  static String _title(String? type, String? brand, String? model) => [
        if (type != null && type.isNotEmpty) type,
        if (brand != null && brand.isNotEmpty) brand,
        if (model != null && model.isNotEmpty) model,
      ].join(' · ');

  // Fills the form from an appliance the customer picked or looked up.
  // Must be called inside setState.
  void _linkTo({
    String? applianceId,
    List<String> previousTrackingIds = const [],
    String? type,
    String? brand,
    String? model,
    int repairs = 0,
  }) {
    _selectedApplianceId = applianceId;
    _previousTrackingIds = List<String>.of(previousTrackingIds);
    _linkedTitle = _title(type, brand, model);
    _linkedRepairs = repairs;
    _selectedAppliance =
        AppConstants.applianceTypes.contains(type) ? type : null;
    _brandController.text = brand ?? '';
    _modelController.text = model ?? '';
    _lookupError = null;
  }

  // Removes the link and the details it filled in. Call inside setState.
  void _clearLink() {
    _selectedApplianceId = null;
    _previousTrackingIds = [];
    _linkedTitle = '';
    _linkedRepairs = 0;
    _selectedAppliance = null;
    _brandController.clear();
    _modelController.clear();
    _lookupError = null;
  }

  void _setRepairedBefore(bool value) {
    if (value == _repairedBefore) return;
    setState(() {
      _repairedBefore = value;
      if (!value) _clearLink();
    });
  }

  // Pick one of the customer's earlier appliances.
  void _chooseAppliance(_ApplianceChoice c) {
    setState(() => _linkTo(
          applianceId: c.applianceId,
          previousTrackingIds: c.previousTrackingIds,
          type: c.type,
          brand: c.brand,
          model: c.model,
          repairs: c.repairs,
        ));
  }

  // Look up an old repair by its tracking ID and link to its appliance.
  Future<void> _findByTrackingId() async {
    final id = _oldIdController.text.trim().toUpperCase();
    if (id.length != 8) {
      setState(() =>
          _lookupError = 'A tracking ID has 8 letters and numbers.');
      return;
    }
    setState(() {
      _lookingUp = true;
      _lookupError = null;
    });
    try {
      final reqSnap = await FirebaseFirestore.instance
          .collection('repairRequests')
          .doc(id)
          .get()
          .timeout(const Duration(seconds: 10));
      final req = reqSnap.data();
      if (req == null) {
        if (mounted) {
          setState(() => _lookupError =
              'No repair found for that ID. Please check it and try again.');
        }
        return;
      }

      var applianceId = (req['applianceId'] as String?)?.trim() ?? '';
      var repairs = req['status'] == AppConstants.statusCompleted ? 1 : 0;
      if (applianceId.isNotEmpty) {
        final app = await ApplianceService()
            .ref(applianceId)
            .get()
            .timeout(const Duration(seconds: 10));
        if (app.exists) {
          repairs = (app.data()?['repairCount'] as num?)?.toInt() ?? 0;
        }
      }
      if (!mounted) return;
      setState(() => _linkTo(
            applianceId: applianceId.isNotEmpty ? applianceId : null,
            // Old request without an appliance record: remember its ID
            previousTrackingIds: applianceId.isEmpty ? [id] : const [],
            type: req['applianceType'] as String?,
            brand: req['brand'] as String?,
            model: req['applianceModel'] as String?,
            repairs: repairs,
          ));
    } catch (_) {
      if (mounted) {
        setState(() => _lookupError =
            'We could not check that ID. Check your internet and try again.');
      }
    } finally {
      if (mounted) setState(() => _lookingUp = false);
    }
  }

  // One big, easy-to-tap answer.
  Widget _choiceTile(String label, bool selected, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? AppColors.dark : const Color(0xFFD1D5DB),
              width: selected ? 2 : 1,
            ),
          ),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                color: selected ? AppColors.dark : const Color(0xFF9CA3AF),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: AppColors.textDark,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // The "repaired here before?" question and what follows a "Yes".
  // "No, first time" is the default, so the form works as before.
  Widget _buildRepairedBefore() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Has this appliance been repaired here before?',
          style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppColors.textDark),
        ),
        const SizedBox(height: 10),
        _choiceTile(
            'No, first time', !_repairedBefore, () => _setRepairedBefore(false)),
        _choiceTile('Yes, repaired here before', _repairedBefore,
            () => _setRepairedBefore(true)),
        if (_repairedBefore) ...[
          const SizedBox(height: 4),
          if (_isLinked) _linkedCard() else ..._findAppliance(),
        ],
      ],
    );
  }

  List<Widget> _findAppliance() {
    return [
      if (_choices.isNotEmpty) ...[
        const Padding(
          padding: EdgeInsets.only(top: 6, bottom: 8),
          child: Text('Pick your appliance',
              style: TextStyle(
                  fontSize: AppColors.fontLabel, color: AppColors.textGray)),
        ),
        for (final c in _choices)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: InkWell(
              onTap: () => _chooseAppliance(c),
              borderRadius: BorderRadius.circular(12),
              child: Container(
                constraints: const BoxConstraints(minHeight: 56),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFD1D5DB)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _title(c.type, c.brand, c.model).isEmpty
                                ? 'Appliance'
                                : _title(c.type, c.brand, c.model),
                            style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textDark),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            c.subtitle,
                            style: const TextStyle(
                                fontSize: AppColors.fontLabel,
                                color: AppColors.textGray),
                          ),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right,
                        color: AppColors.textGray),
                  ],
                ),
              ),
            ),
          ),
      ] else
        const Padding(
          padding: EdgeInsets.only(top: 6, bottom: 4),
          child: Text(
            'We could not find an earlier appliance on your account.',
            style: TextStyle(
                fontSize: AppColors.fontLabel, color: AppColors.textGray),
          ),
        ),
      Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 8),
        child: Text(
          _choices.isNotEmpty
              ? 'Not in the list? Type the tracking ID from your old repair'
              : 'Type the tracking ID from your old repair',
          style: const TextStyle(
              fontSize: AppColors.fontLabel, color: AppColors.textGray),
        ),
      ),
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: _oldIdController,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[a-zA-Z0-9]')),
                LengthLimitingTextInputFormatter(8),
              ],
              style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 4,
                  color: AppColors.textDark),
              decoration: _decoration(hint: 'XXXXXXXX'),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            height: 50,
            child: ElevatedButton(
              onPressed: _lookingUp ? null : _findByTrackingId,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.dark,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
              child: _lookingUp
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Text('Find'),
            ),
          ),
        ],
      ),
      const SizedBox(height: 6),
      Text(
        _lookupError ?? 'You can find it in the text message we sent you.',
        style: TextStyle(
            fontSize: AppColors.fontCaption,
            color: _lookupError != null
                ? AppColors.danger
                : AppColors.textGray),
      ),
    ];
  }

  // Shown after an appliance is picked or found.
  Widget _linkedCard() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.dark, width: 2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.check_circle_outline,
                  size: 26, color: AppColors.dark),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _linkedTitle.isEmpty ? 'Your appliance' : _linkedTitle,
                      style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textDark),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _linkedRepairs <= 0
                          ? 'We will add this repair to its history.'
                          : (_linkedRepairs == 1
                              ? 'Repaired 1 time. We will add this repair to its history.'
                              : 'Repaired $_linkedRepairs times. We will add this repair to its history.'),
                      style: const TextStyle(
                          fontSize: AppColors.fontLabel,
                          height: 1.35,
                          color: AppColors.textGray),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Text(
            'The appliance details are filled in for you. '
            'Tell us the new problem below.',
            style: TextStyle(
                fontSize: AppColors.fontLabel,
                height: 1.35,
                color: AppColors.textGray),
          ),
          const SizedBox(height: 10),
          OutlinedButton(
            onPressed: () => setState(_clearLink),
            child: const Text('Choose a different one'),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _nameController.dispose();
    _contactController.dispose();
    _addressController.dispose();
    _problemController.dispose();
    _brandController.dispose();
    _modelController.dispose();
    _oldIdController.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto() async {
    ImageSource source = ImageSource.gallery;

    if (!kIsWeb) {
      final chosen = await showModalBottomSheet<ImageSource>(
        context: context,
        builder: (context) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.camera_alt_outlined),
                title: const Text('Take a Photo'),
                onTap: () => Navigator.pop(context, ImageSource.camera),
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('Choose from Gallery'),
                onTap: () => Navigator.pop(context, ImageSource.gallery),
              ),
            ],
          ),
        ),
      );
      if (chosen == null) return;
      source = chosen;
    }

    final picked = await ImagePicker().pickImage(
      source: source,
      imageQuality: 70,
    );
    if (picked != null) {
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      setState(() => _selectedImage = bytes);
    }
  }

  Future<void> _proceedToTroubleshooting() async {
    if (!_formKey.currentState!.validate()) return;
    if (_selectedAppliance == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please select an appliance type.'),
          backgroundColor: AppColors.danger,
        ),
      );
      return;
    }
    setState(() => _isLoading = true);

    String? photoUrl;
    if (_selectedImage != null) {
      try {
        photoUrl = await _storageService.uploadPhoto(
          bytes: _selectedImage!,
          trackingId: 'request_${DateTime.now().millisecondsSinceEpoch}',
        );
      } catch (e) {
        if (mounted) {
          setState(() => _isLoading = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(friendlyErrorMessage(e)),
              backgroundColor: AppColors.danger,
            ),
          );
        }
        return;
      }
    }

    if (!mounted) return;
    setState(() => _isLoading = false);

    final applianceType = _selectedAppliance!;

    final confirmed = await _showReviewDialog(applianceType);
    if (confirmed != true) return;

    if (!mounted) return;

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TroubleshootingScreen(
          repairData: {
            'name': _nameController.text.trim(),
            'contactNumber': _contactController.text.trim(),
            'address': _addressController.text.trim(),
            'applianceType': applianceType,
            'brand': _brandController.text.trim(),
            'applianceModel': _modelController.text.trim(),
            // null = brand-new appliance (an ID is created on submit)
            'applianceId': _selectedApplianceId,
            // Old repairs that had no appliance record yet (may be empty)
            'previousTrackingIds': _previousTrackingIds,
            'problemDescription': _problemController.text.trim(),
            'photoUrl': photoUrl,
          },
        ),
      ),
    );
  }

  Future<bool?> _showReviewDialog(String applianceType) {
    return showAppDialog<bool>(
      context: context,
      title: 'Review Your Details',
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Please check if everything is correct before we continue.',
              style: TextStyle(
                  fontSize: AppColors.fontLabel, color: AppColors.textGray),
            ),
            const SizedBox(height: 16),
            _reviewRow('Name', _nameController.text.trim()),
            _reviewRow('Contact Number', _contactController.text.trim()),
            _reviewRow('Address', _addressController.text.trim()),
            _reviewRow('Appliance', applianceType),
            if (_brandController.text.trim().isNotEmpty)
              _reviewRow('Brand', _brandController.text.trim()),
            if (_modelController.text.trim().isNotEmpty)
              _reviewRow('Model', _modelController.text.trim()),
            _reviewRow('Problem', _problemController.text.trim()),
          ],
        ),
      ),
      actions: [
        AppDialogAction(
          label: 'Edit Details',
          onPressed: () => Navigator.pop(context, false),
        ),
        AppDialogAction(
          label: 'Continue',
          isPrimary: true,
          onPressed: () => Navigator.pop(context, true),
        ),
      ],
    );
  }

  Widget _reviewRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
                fontSize: AppColors.fontCaption,
                color: AppColors.textLightGray,
                fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 2),
          Text(
            value.isEmpty ? '—' : value,
            style: const TextStyle(
                fontSize: AppColors.fontLabel, color: AppColors.textDark),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF6F7F9),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Header: dark card with title + subtitle
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        gradient: AppColors.darkGradient,
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: const Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Repair Request',
                            style: TextStyle(
                              fontSize: AppColors.fontTitle,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                          SizedBox(height: 4),
                          Text(
                            'Tell us what needs fixing.',
                            style: TextStyle(
                                fontSize: AppColors.fontSubtitle,
                                color: Colors.white70),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Shop closed today: the customer can still send the
                    // request and will be updated when the shop opens.
                    const ShopClosedNotice(bottomGap: 12),

                    // Info banner: what happens after the form
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0xFFE5E7EB)),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.info_outline,
                              color: Color(0xFF4B5563), size: 20),
                          SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'After this form, we\'ll guide you through a few basic troubleshooting steps.',
                              style: TextStyle(
                                  fontSize: AppColors.fontLabel,
                                  height: 1.35,
                                  color: Color(0xFF374151)),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Section 1: contact details
                    _sectionCard(
                      icon: Icons.person_outline,
                      title: 'Your Details',
                      subtitle: 'Prefilled from your account. Edit if needed.',
                      children: [
                        _buildLabel('Full Name'),
                        _buildField(
                          controller: _nameController,
                          hint: 'e.g. Juan dela Cruz',
                          icon: Icons.person_outline,
                          maxLength: 60,
                          validator: (v) => v == null || v.isEmpty
                              ? 'Please enter your name'
                              : null,
                        ),
                        const SizedBox(height: 16),
                        _buildLabel('Contact Number'),
                        _buildField(
                          controller: _contactController,
                          hint: '09XX XXX XXXX',
                          icon: Icons.phone_outlined,
                          keyboard: TextInputType.phone,
                          maxLength: 11,
                          validator: (v) {
                            if (v == null || v.isEmpty) {
                              return 'Please enter contact number';
                            }
                            final digitsOnly = RegExp(r'^[0-9]+$').hasMatch(v);
                            if (!digitsOnly) {
                              return 'Numbers only, e.g. 09XX XXX XXXX';
                            }
                            if (v.length != 11 || !v.startsWith('09')) {
                              return 'Enter a valid number, e.g. 09XX XXX XXXX';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),
                        _buildLabel('Address'),
                        _buildField(
                          controller: _addressController,
                          hint: 'House/Bldg No., Street, Barangay, City, Province',
                          icon: Icons.location_on_outlined,
                          maxLength: 200,
                          validator: (v) => v == null || v.isEmpty
                              ? 'Please enter address'
                              : null,
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // Section 2: appliance
                    _sectionCard(
                      icon: Icons.kitchen_outlined,
                      title: 'Appliance',
                      subtitle: 'Which appliance needs repair?',
                      children: [
                        // Repaired here before? (default answer: No, first time)
                        _buildRepairedBefore(),
                        const SizedBox(height: 16),
                        _buildLabel('Appliance Type'),
                        DropdownButtonFormField<String>(
                          // New key so the dropdown shows the picked type
                          key: ValueKey(_selectedApplianceId ??
                              (_previousTrackingIds.isEmpty
                                  ? 'new'
                                  : _previousTrackingIds.first)),
                          initialValue: _selectedAppliance,
                          isExpanded: true,
                          icon: const Icon(Icons.keyboard_arrow_down,
                              color: AppColors.textGray),
                          style: const TextStyle(
                              fontSize: 15, color: AppColors.textDark),
                          decoration: _decoration(
                            hint: 'Select an appliance type',
                            prefix: const Icon(Icons.devices_other_outlined,
                                size: 20, color: Color(0xFF6B7280)),
                          ),
                          items: [
                            for (final appliance in AppConstants.applianceTypes)
                              DropdownMenuItem(
                                value: appliance,
                                child: Text(appliance),
                              ),
                          ],
                          // Locked when a saved appliance is picked, so its
                          // history cannot be mixed with a different item.
                          onChanged: _isLinked
                              ? null
                              : (value) =>
                                  setState(() => _selectedAppliance = value),
                          validator: (v) => v == null
                              ? 'Please select an appliance type'
                              : null,
                        ),
                        const SizedBox(height: 16),
                        // Brand and model are optional; they help the shop
                        // prepare parts
                        _buildLabel('Brand (Optional)'),
                        TextFormField(
                          controller: _brandController,
                          readOnly: _isLinked,
                          maxLength: 40,
                          buildCounter: (context,
                                  {required currentLength,
                                  required isFocused,
                                  maxLength}) =>
                              null,
                          textCapitalization: TextCapitalization.words,
                          style: const TextStyle(
                              fontSize: 15, color: AppColors.textDark),
                          decoration: _decoration(
                            hint: 'e.g. Samsung, LG, Panasonic',
                            prefix: const Icon(Icons.sell_outlined,
                                size: 20, color: Color(0xFF6B7280)),
                          ),
                        ),
                        const SizedBox(height: 16),
                        _buildLabel('Model (Optional)'),
                        TextFormField(
                          controller: _modelController,
                          readOnly: _isLinked,
                          maxLength: 40,
                          buildCounter: (context,
                                  {required currentLength,
                                  required isFocused,
                                  maxLength}) =>
                              null,
                          style: const TextStyle(
                              fontSize: 15, color: AppColors.textDark),
                          decoration: _decoration(
                            hint: 'e.g. RT20K, Twin Tub',
                            prefix: const Icon(Icons.label_outline,
                                size: 20, color: Color(0xFF6B7280)),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // Section 3: problem + photo
                    _sectionCard(
                      icon: Icons.build_outlined,
                      title: 'The Problem',
                      subtitle: 'The more detail, the faster we can help.',
                      children: [
                        _buildLabel('Problem Description'),
                        TextFormField(
                          controller: _problemController,
                          maxLines: 4,
                          maxLength: 1000,
                          style: const TextStyle(
                              fontSize: 15, color: AppColors.textDark),
                          decoration: _decoration(
                            hint:
                                'Describe the problem (e.g. not cooling, making noise, not turning on...)',
                          ),
                          validator: (v) => v == null || v.isEmpty
                              ? 'Please describe the problem'
                              : null,
                        ),
                        const SizedBox(height: 16),
                        _buildLabel('Photo (Optional)'),
                        const Padding(
                          padding: EdgeInsets.only(bottom: 8),
                          child: Text(
                            'A photo helps us understand the problem better.',
                            style: TextStyle(
                                fontSize: AppColors.fontCaption,
                                color: AppColors.textGray),
                          ),
                        ),
                        _photoPicker(),
                      ],
                    ),
                    const SizedBox(height: 22),

                    // Next button: goes to troubleshooting guide
                    SizedBox(
                      width: double.infinity,
                      height: 54,
                      child: ElevatedButton(
                        onPressed:
                            _isLoading ? null : _proceedToTroubleshooting,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.dark,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                        child: _isLoading
                            ? const Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  SizedBox(
                                    height: 18,
                                    width: 18,
                                    child: CircularProgressIndicator(
                                      color: Colors.white,
                                      strokeWidth: 2,
                                    ),
                                  ),
                                  SizedBox(width: 10),
                                  Text('Uploading...',
                                      style: TextStyle(
                                          fontSize: AppColors.fontBody,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.white)),
                                ],
                              )
                            : const Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text('Next',
                                      style: TextStyle(
                                          fontSize: AppColors.fontBody,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.white)),
                                  SizedBox(width: 8),
                                  Icon(Icons.arrow_forward, size: 18),
                                ],
                              ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Center(
                      child: Text(
                        'Next: basic troubleshooting steps',
                        style: TextStyle(
                            fontSize: AppColors.fontCaption,
                            color: AppColors.textLightGray),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // Photo picker: shows the selected preview, or a tap-to-add box
  Widget _photoPicker() {
    if (_selectedImage != null) {
      return Stack(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.memory(
              _selectedImage!,
              height: 160,
              width: double.infinity,
              fit: BoxFit.cover,
            ),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: GestureDetector(
              onTap: () => setState(() => _selectedImage = null),
              child: Container(
                padding: const EdgeInsets.all(6),
                decoration: const BoxDecoration(
                  color: Colors.black54,
                  shape: BoxShape.circle,
                ),
                child:
                    const Icon(Icons.close, color: Colors.white, size: 16),
              ),
            ),
          ),
        ],
      );
    }
    return InkWell(
      onTap: _pickPhoto,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 26),
        decoration: BoxDecoration(
          color: const Color(0xFFF9FAFB),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFDDE1E6)),
        ),
        child: const Column(
          children: [
            Icon(Icons.add_photo_alternate_outlined,
                color: Color(0xFF6B7280), size: 30),
            SizedBox(height: 6),
            Text(
              'Tap to add a photo',
              style: TextStyle(
                  fontSize: AppColors.fontLabel, color: Color(0xFF6B7280)),
            ),
          ],
        ),
      ),
    );
  }

  // Section card: icon header + divider + fields (same style as settings)
  Widget _sectionCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required List<Widget> children,
  }) =>
      Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0xFFE5E7EB)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x07000000),
              blurRadius: 16,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: const Color(0xFFF3F4F6),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(icon,
                        size: 20, color: const Color(0xFF374151)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title,
                            style: const TextStyle(
                                fontSize: AppColors.fontBody,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textDark)),
                        const SizedBox(height: 2),
                        Text(subtitle,
                            style: const TextStyle(
                                fontSize: AppColors.fontCaption,
                                color: AppColors.textGray)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: Color(0xFFE5E7EB)),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: children,
              ),
            ),
          ],
        ),
      );

  Widget _buildLabel(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(text,
            style: const TextStyle(
                fontSize: AppColors.fontLabel,
                fontWeight: FontWeight.w600,
                color: Color(0xFF374151))),
      );

  // Shared input look across all fields in this screen
  InputDecoration _decoration({
    required String hint,
    Widget? prefix,
    String? counterText,
  }) =>
      InputDecoration(
        hintText: hint,
        hintStyle:
            const TextStyle(fontSize: 15, color: Color(0xFF9CA3AF)),
        prefixIcon: prefix,
        counterText: counterText,
        filled: true,
        fillColor: Colors.white,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFFDDE1E6)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFFDDE1E6)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.dark, width: 1.4),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.danger),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.danger, width: 1.4),
        ),
      );

  Widget _buildField({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    TextInputType keyboard = TextInputType.text,
    int? maxLength,
    required String? Function(String?) validator,
  }) =>
      TextFormField(
        controller: controller,
        keyboardType: keyboard,
        maxLength: maxLength,
        style: const TextStyle(fontSize: 15, color: AppColors.textDark),
        decoration: _decoration(
          hint: hint,
          prefix: Icon(icon, size: 20, color: const Color(0xFF6B7280)),
          counterText: maxLength != null ? '' : null,
        ),
        validator: validator,
      );
}

/// One earlier appliance the customer can pick in "Yes, repaired here before".
/// Either a saved appliance record ([applianceId]) or a group of older
/// requests that have no appliance record yet ([previousTrackingIds]).
class _ApplianceChoice {
  final String? applianceId;
  final List<String> previousTrackingIds = [];
  final String? type;
  final String? brand;
  final String? model;
  int repairs;
  DateTime? last;

  _ApplianceChoice({
    this.applianceId,
    this.type,
    this.brand,
    this.model,
    this.repairs = 0,
    this.last,
  });

  String get subtitle {
    final when = last != null ? ShopSchedule.shortDate(last!) : null;
    if (repairs > 0) {
      final times = repairs == 1 ? 'Repaired 1 time' : 'Repaired $repairs times';
      return when != null ? '$times · last $when' : times;
    }
    return when != null ? 'Requested on $when' : 'Earlier request';
  }
}

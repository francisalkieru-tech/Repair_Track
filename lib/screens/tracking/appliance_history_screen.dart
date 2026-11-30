import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import '../../services/appliance_service.dart';
import '../../services/firestore_service.dart';
import '../../utils/colors.dart';
import '../../utils/constants.dart';
import '../../utils/privacy.dart';
import '../../utils/ui_widgets.dart';

/// The QR page needs the RepairTrack app to open, so it shows the full
/// service record (customer, contact, address). Set this to false to hide
/// those three from everyone except the customer who owns the request
/// (signed in).
const bool kShowCustomerDetailsOnQr = true;

/// Opened when the QR sticker on an appliance is scanned (or its appliance ID
/// is typed in). The original "Service History" look, now for the whole
/// appliance:
///  - the repair in progress, LIVE: status, technician, parts and the
///    technician's notes update while you look at it,
///  - the repair history: every finished repair (problem, parts, warranty,
///    technician notes). A first-time appliance has an empty history.
class ApplianceHistoryScreen extends StatelessWidget {
  final String applianceId;

  const ApplianceHistoryScreen({super.key, required this.applianceId});

  @override
  Widget build(BuildContext context) {
    final id = applianceId.trim().toUpperCase();
    // Only real appliance IDs reach Firestore (a crafted link such as
    // ".../appliance/a/b" must not break the page).
    final validId = RegExp(r'^APL-[A-Z0-9]{6}$').hasMatch(id);
    return Scaffold(
      backgroundColor: const Color(0xFFF6F7F9),
      appBar: AppBar(
        title: const Text('Service History'),
        backgroundColor: AppColors.dark,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: !validId
          ? _message('No appliance found for this link.')
          : StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
              stream: ApplianceService().streamAppliance(id),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const AppLoadingIndicator(
                      message: 'Loading service record...');
                }
                if (snapshot.hasError) {
                  return _message(
                      'We could not load this appliance. Check your internet '
                      'connection and try again.');
                }
                final data = snapshot.data?.data();
                if (data == null) {
                  return _message('No appliance found for ID $id.');
                }
                return _content(context, id, data);
              },
            ),
    );
  }

  Widget _message(String text) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(
                fontSize: AppColors.fontBody, color: AppColors.textGray),
          ),
        ),
      );

  Widget _content(
      BuildContext context, String id, Map<String, dynamic> data) {
    final current = data['currentRepair'] is Map
        ? Map<String, dynamic>.from(data['currentRepair'] as Map)
        : <String, dynamic>{};
    final ids = <String>{
      if (current['openIds'] is List)
        for (final v in current['openIds'] as List)
          if (v is String && v.trim().isNotEmpty) v.trim(),
      if (((current['trackingId'] as String?) ?? '').trim().isNotEmpty)
        (current['trackingId'] as String).trim(),
    }.toList();

    // The record on the appliance can be out of date (a repair finished or
    // declined after it was written), so each repair is checked live and only
    // the ones that are really still open are shown as "current".
    return _OpenRepairsGate(
      ids: ids,
      builder: (context, openIds) =>
          _page(context, id, data, current, ids, openIds),
    );
  }

  Widget _page(
    BuildContext context,
    String id,
    Map<String, dynamic> data,
    Map<String, dynamic> current,
    List<String> knownIds,
    List<String> openIds,
  ) {
    final type = (data['applianceType'] as String?) ?? 'Appliance';
    final brand = (data['brand'] as String?)?.trim() ?? '';
    final model = (data['applianceModel'] as String?)?.trim() ?? '';
    final title = [type, if (brand.isNotEmpty) brand, if (model.isNotEmpty) model]
        .join(' · ');

    final history = (data['history'] as List?)
            ?.whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList() ??
        <Map<String, dynamic>>[];
    // Newest repair first.
    history.sort((a, b) {
      final at = a['completedAt'];
      final bt = b['completedAt'];
      if (at is Timestamp && bt is Timestamp) return bt.compareTo(at);
      return 0;
    });
    // Open repairs: checked live when the record knows their tracking IDs,
    // otherwise (old records) the flag on the appliance decides.
    final hasActiveRepair = knownIds.isNotEmpty
        ? openIds.isNotEmpty
        : data['hasActiveRepair'] == true;

    // Clean the list: a repair is listed once (the same request can be
    // recorded twice, e.g. by "View QR" and by Complete), and a repair that
    // is still open is shown under "Current Repair", not in the history.
    final seen = <String>{};
    history.removeWhere((h) {
      final t = ((h['trackingId'] as String?) ?? '').trim();
      if (t.isEmpty) return false;
      if (openIds.contains(t)) return true;
      return !seen.add(t);
    });

    final count = history.length;
    final lastDone = count > 0 && history.first['completedAt'] is Timestamp
        ? (history.first['completedAt'] as Timestamp).toDate()
        : null;

    // Header look: green when finished work exists, dark otherwise.
    final done = count > 0 && !hasActiveRepair;
    final headerLabel = hasActiveRepair
        ? 'Repair In Progress'
        : (count > 0 ? 'Service Completed' : 'No Repairs Yet');
    final headerIcon = hasActiveRepair
        ? Icons.build_circle_outlined
        : (count > 0 ? Icons.verified : Icons.history);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header card
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  gradient: done
                      ? const LinearGradient(
                          colors: [Color(0xFF166534), Color(0xFF16A34A)])
                      : AppColors.darkGradient,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(headerIcon, color: Colors.white70, size: 16),
                        const SizedBox(width: 6),
                        Text(headerLabel,
                            style: const TextStyle(
                                color: Colors.white70,
                                fontSize: AppColors.fontCaption)),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      id,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 3,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      title,
                      style: const TextStyle(
                          color: Colors.white, fontSize: AppColors.fontBody),
                    ),
                    if (count > 0) ...[
                      const SizedBox(height: 8),
                      Text(
                        count == 1
                            ? 'Repaired 1 time'
                            : 'Repaired $count times',
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: AppColors.fontBody,
                            fontWeight: FontWeight.w600),
                      ),
                      if (lastDone != null)
                        Text(
                          'Last repaired: ${_formatDate(lastDone)}',
                          style: const TextStyle(
                              color: Colors.white70,
                              fontSize: AppColors.fontCaption),
                        ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 20),

              // Repairs in progress (live). An appliance can have more than
              // one open at the same time; all of them are listed.
              if (hasActiveRepair) ...[
                _section(
                  title: openIds.length > 1
                      ? 'Current Repairs (${openIds.length})'
                      : 'Current Repair',
                  icon: Icons.build_circle_outlined,
                  child: openIds.isEmpty
                      ? _currentSummary(current)
                      : Column(
                          children: [
                            for (var i = 0; i < openIds.length; i++) ...[
                              if (i > 0)
                                const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 8),
                                  child: Divider(color: Color(0xFFE5E7EB)),
                                ),
                              _RequestRecord(
                                trackingId: openIds[i],
                                showStatus: true,
                                showCustomer: i == 0,
                                fallback: i == 0
                                    ? _currentSummary(current)
                                    : _row('Tracking ID', openIds[i]),
                              ),
                            ],
                          ],
                        ),
                ),
                const SizedBox(height: 16),
              ],

              // Repair history (empty for a first repair)
              _section(
                title: 'Repair History',
                icon: Icons.history,
                child: history.isEmpty
                    ? const Text(
                        'No repair history yet.',
                        style: TextStyle(
                            fontSize: AppColors.fontLabel,
                            color: AppColors.textGray),
                      )
                    : Column(
                        children: [
                          // history is sorted newest first; number the
                          // oldest as #1
                          for (var i = 0; i < history.length; i++)
                            _HistoryItem(
                              entry: history[i],
                              number: history.length - i,
                              isLast: i == history.length - 1,
                              initiallyExpanded: false,
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: 28),

              // Footer watermark
              const Center(
                child: Column(
                  children: [
                    Icon(Icons.verified_outlined,
                        color: AppColors.textLightGray, size: 20),
                    SizedBox(height: 4),
                    Text(
                      'This is an official service record from RepairTrack.',
                      style: TextStyle(
                          fontSize: AppColors.fontCaption,
                          color: AppColors.textLightGray),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Shown when the full record cannot be read (older appliance records
  // without a tracking ID, or no connection to the request).
  Widget _currentSummary(Map<String, dynamic> current) {
    final status = (current['status'] as String?) ?? '';
    final problem = (current['problem'] as String?)?.trim() ?? '';
    final updated = (current['updatedAt'] as Timestamp?)?.toDate();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _statusChip(status),
        if (status.isEmpty)
          const Text(
            'This appliance has a repair in progress.',
            style: TextStyle(
                fontSize: AppColors.fontBody,
                fontWeight: FontWeight.w600,
                color: AppColors.textDark),
          ),
        if (problem.isNotEmpty) _row('Problem', problem),
        if (updated != null) _row('Last Update', _formatDateTime(updated)),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Shared building blocks
// ---------------------------------------------------------------------------

Widget _section({
  required String title,
  required IconData icon,
  required Widget child,
}) {
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: const Color(0xFFE5E7EB)),
      boxShadow: const [
        BoxShadow(
          color: Color(0x07000000),
          blurRadius: 12,
          offset: Offset(0, 3),
        ),
      ],
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 18, color: AppColors.dark),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: AppColors.fontBody,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textDark,
                ),
              ),
            ),
          ],
        ),
        const Divider(height: 24, color: Color(0xFFE5E7EB)),
        child,
      ],
    ),
  );
}

// A titled block inside a section (customer info, technician, parts, log...)
Widget _sub(String title, IconData icon, Widget child) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 15, color: AppColors.textGray),
            const SizedBox(width: 6),
            Text(
              title.toUpperCase(),
              style: const TextStyle(
                fontSize: AppColors.fontCaption,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8,
                color: AppColors.textGray,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        child,
      ],
    ),
  );
}

Widget _row(String label, String value) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 110,
          child: Text(
            label,
            style: const TextStyle(
                fontSize: AppColors.fontLabel, color: AppColors.textGray),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(
                fontSize: AppColors.fontLabel,
                fontWeight: FontWeight.w500,
                color: AppColors.textDark),
          ),
        ),
      ],
    ),
  );
}

Widget _statusChip(String status) {
  if (status.isEmpty) return const SizedBox.shrink();
  return Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: status == 'Completed'
              ? const Color(0xFF166534)
              : AppColors.dark,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          AppConstants.displayLabel(status).toUpperCase(),
          style: const TextStyle(
              color: Colors.white,
              fontSize: AppColors.fontCaption,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6),
        ),
      ),
    ),
  );
}

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

// "Nov 24, 2026"
String _formatDate(DateTime dt) =>
    '${_months[dt.month - 1]} ${dt.day}, ${dt.year}';

// "Nov 24, 2026 9:05 AM"
String _formatDateTime(DateTime dt) {
  final hour = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
  final minute = dt.minute.toString().padLeft(2, '0');
  final period = dt.hour >= 12 ? 'PM' : 'AM';
  return '${_formatDate(dt)} $hour:$minute $period';
}

// Warranty block. Works for a request document and for a history entry
// (both use warrantyMonths / warrantyExpiresAt / warrantyTerms).
Widget _warranty(Map<String, dynamic> h) {
  final expires = (h['warrantyExpiresAt'] as Timestamp?)?.toDate();
  final months =
      h['warrantyMonths'] is num ? (h['warrantyMonths'] as num).toInt() : null;
  final terms = (h['warrantyTerms'] as String?)?.trim() ?? '';
  final hasWarranty = expires != null;
  final active = expires != null && expires.isAfter(DateTime.now());

  return Container(
    width: double.infinity,
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: const Color(0xFFF9FAFB),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: const Color(0xFFE5E7EB)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.shield_outlined, size: 16, color: AppColors.dark),
            const SizedBox(width: 6),
            const Expanded(
              child: Text(
                'Warranty',
                style: TextStyle(
                  fontSize: AppColors.fontLabel,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textDark,
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: !hasWarranty
                    ? const Color(0xFFF3F4F6)
                    : (active ? const Color(0xFFDCFCE7) : AppColors.dangerBg),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                !hasWarranty ? 'None' : (active ? 'Active' : 'Expired'),
                style: TextStyle(
                  fontSize: AppColors.fontCaption,
                  fontWeight: FontWeight.w600,
                  color: !hasWarranty
                      ? AppColors.textGray
                      : (active ? const Color(0xFF166534) : AppColors.danger),
                ),
              ),
            ),
          ],
        ),
        if (hasWarranty) ...[
          const SizedBox(height: 8),
          if (months != null)
            _row('Coverage', '$months ${months == 1 ? 'month' : 'months'}'),
          _row('Valid Until', _formatDate(expires)),
          if (terms.isNotEmpty) _row('Covers', terms),
        ],
      ],
    ),
  );
}

// ---------------------------------------------------------------------------
// One finished repair in the history (tap to open / close)
// ---------------------------------------------------------------------------

class _HistoryItem extends StatefulWidget {
  final Map<String, dynamic> entry;
  final int number;
  final bool isLast;
  final bool initiallyExpanded;

  const _HistoryItem({
    required this.entry,
    required this.number,
    required this.isLast,
    required this.initiallyExpanded,
  });

  @override
  State<_HistoryItem> createState() => _HistoryItemState();
}

class _HistoryItemState extends State<_HistoryItem> {
  late bool _open = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final h = widget.entry;
    final problem = (h['problem'] as String?)?.trim() ?? '';
    final started = (h['startedAt'] as Timestamp?)?.toDate();
    final completed = (h['completedAt'] as Timestamp?)?.toDate();
    final trackingId = ((h['trackingId'] as String?) ?? '').trim();

    // Used when the full record is not available (older entries).
    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _row('Problem', problem.isEmpty ? '-' : problem),
        _row('Date Started', started != null ? _formatDate(started) : '-'),
        _row('Date Completed', completed != null ? _formatDate(completed) : '-'),
        _warranty(h),
      ],
    );

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 28,
            child: Column(
              children: [
                Container(
                  width: 28,
                  height: 28,
                  decoration: const BoxDecoration(
                    color: Color(0xFF166534),
                    shape: BoxShape.circle,
                  ),
                  child:
                      const Icon(Icons.check, color: Colors.white, size: 14),
                ),
                if (!widget.isLast)
                  Expanded(
                    child: Center(
                      child: Container(
                        width: 2,
                        color: const Color(0xFFE5E7EB),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(top: 2, bottom: widget.isLast ? 0 : 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  InkWell(
                    onTap: () => setState(() => _open = !_open),
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Repair #${widget.number}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: AppColors.fontLabel,
                                    color: AppColors.textDark,
                                  ),
                                ),
                                if (completed != null)
                                  Text(
                                    _formatDate(completed),
                                    style: const TextStyle(
                                        fontSize: AppColors.fontCaption,
                                        color: AppColors.textLightGray),
                                  ),
                                if (!_open && problem.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      problem,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: AppColors.fontLabel,
                                          color: AppColors.textGray),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Icon(
                            _open ? Icons.expand_less : Icons.expand_more,
                            color: AppColors.textGray,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_open) ...[
                    const SizedBox(height: 10),
                    trackingId.isEmpty
                        ? summary
                        : _RequestRecord(
                            trackingId: trackingId,
                            showStatus: false,
                            showCustomer: false,
                            fallback: summary,
                          ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// The full record of one request (read live, so a repair in progress keeps
// updating while the page is open)
// ---------------------------------------------------------------------------

class _RequestRecord extends StatefulWidget {
  final String trackingId;
  final bool showStatus;

  /// The customer's name, number and address are shown once, in the current
  /// repair, not repeated in every history item.
  final bool showCustomer;

  /// Shown while the record cannot be read.
  final Widget fallback;

  const _RequestRecord({
    required this.trackingId,
    required this.showStatus,
    this.showCustomer = true,
    required this.fallback,
  });

  @override
  State<_RequestRecord> createState() => _RequestRecordState();
}

class _RequestRecordState extends State<_RequestRecord> {
  late final Stream<List<DocumentSnapshot<Map<String, dynamic>>>> _stream =
      FirestoreService.shared(
    'qrRequest:${widget.trackingId}',
    () => FirestoreService().streamRequestByTrackingId(widget.trackingId),
  );

  bool _canSeeCustomer(Map<String, dynamic> data) {
    if (kShowCustomerDetailsOnQr) return true;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    return uid != null && uid == data['customerId'];
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<DocumentSnapshot<Map<String, dynamic>>>>(
      stream: _stream,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Center(
              child: SizedBox(
                height: 20,
                width: 20,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: AppColors.dark),
              ),
            ),
          );
        }
        final docs = snapshot.data;
        final data = (docs == null || docs.isEmpty) ? null : docs.first.data();
        if (snapshot.hasError || data == null) return widget.fallback;
        return _body(data);
      },
    );
  }

  Widget _body(Map<String, dynamic> data) {
    final status = (data['status'] as String?) ?? '';
    final statusHistory = (data['statusHistory'] as List?)
            ?.whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList() ??
        <Map<String, dynamic>>[];
    final createdAt = (data['createdAt'] as Timestamp?)?.toDate();
    DateTime? completedAt;
    for (final e in statusHistory) {
      if (e['status'] == 'Completed' && e['timestamp'] is Timestamp) {
        completedAt = (e['timestamp'] as Timestamp).toDate();
      }
    }
    final lastUpdate = statusHistory.isNotEmpty &&
            statusHistory.last['timestamp'] is Timestamp
        ? (statusHistory.last['timestamp'] as Timestamp).toDate()
        : null;

    final see = _canSeeCustomer(data);
    final name = '${data['name'] ?? ''}';
    final contact = '${data['contactNumber'] ?? ''}';
    final address = '${data['address'] ?? ''}';
    final tech = ((data['assignedTechnician'] as String?) ?? '').trim();
    final photo = ((data['initialPhotoUrl'] as String?) ?? '').trim();

    // Parts: what was needed and who supplied it.
    final partNeeded = ((data['partsDecisionDetails'] as String?) ?? '').trim();
    var partsSource = ((data['partsSource'] as String?) ?? '').trim();
    if (partsSource.isEmpty) {
      for (final e in statusHistory) {
        final s = ((e['partsSource'] as String?) ?? '').trim();
        if (s.isNotEmpty) partsSource = s;
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.showStatus) ...[
          _statusChip(status),
          if (lastUpdate != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                'Last update: ${_formatDateTime(lastUpdate)}',
                style: const TextStyle(
                    fontSize: AppColors.fontCaption,
                    color: AppColors.textLightGray),
              ),
            ),
        ],

        _sub(
          'Customer & Repair Info',
          Icons.person_outline,
          Column(
            children: [
              _row('Tracking ID', widget.trackingId),
              if (widget.showCustomer) ...[
                _row('Customer', see ? name : Privacy.maskName(name)),
                _row('Contact', see ? contact : Privacy.maskPhone(contact)),
                _row('Address', see ? address : Privacy.maskAddress(address)),
              ],
              _row('Appliance', '${data['applianceType'] ?? ''}'),
              _row('Problem', '${data['problemDescription'] ?? ''}'),
              if (createdAt != null) _row('Date Filed', _formatDate(createdAt)),
              if (completedAt != null)
                _row('Date Completed', _formatDate(completedAt)),
            ],
          ),
        ),

        if (data['warrantyMonths'] != null) ...[
          _sub('Warranty', Icons.shield_outlined, _warranty(data)),
        ],

        if (photo.isNotEmpty)
          _sub(
            'Before Photo (Customer Submitted)',
            Icons.photo_camera_outlined,
            _photo(photo, 180),
          ),

        if (tech.isNotEmpty)
          _sub(
            'Assigned Technician',
            Icons.engineering_outlined,
            Row(
              children: [
                const CircleAvatar(
                  radius: 16,
                  backgroundColor: AppColors.dark,
                  child: Icon(Icons.person, color: Colors.white, size: 16),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    tech,
                    style: const TextStyle(
                        fontSize: AppColors.fontBody,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textDark),
                  ),
                ),
              ],
            ),
          ),

        if (partNeeded.isNotEmpty || partsSource.isNotEmpty)
          _sub(
            'Parts',
            Icons.build_outlined,
            Column(
              children: [
                if (partNeeded.isNotEmpty) _row('Part needed', partNeeded),
                if (partsSource.isNotEmpty) _row('Source', partsSource),
              ],
            ),
          ),

        // Every status change with the technician's / admin's notes
        _sub(
          'Service Log & Notes',
          Icons.history,
          statusHistory.isEmpty
              ? const Text(
                  'No history entries yet.',
                  style: TextStyle(
                      fontSize: AppColors.fontLabel,
                      color: AppColors.textGray),
                )
              : _log(statusHistory),
        ),
      ],
    );
  }

  Widget _photo(String url, double height) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image.network(
        url,
        width: double.infinity,
        height: height,
        fit: BoxFit.cover,
        loadingBuilder: (context, child, progress) {
          if (progress == null) return child;
          return Container(
            height: height,
            alignment: Alignment.center,
            child: const CircularProgressIndicator(
                strokeWidth: 2, color: AppColors.dark),
          );
        },
        errorBuilder: (context, error, stackTrace) => Container(
          height: 70,
          alignment: Alignment.center,
          color: const Color(0xFFF3F4F6),
          child: const Text('Failed to load photo',
              style: TextStyle(
                  fontSize: AppColors.fontCaption,
                  color: AppColors.textGray)),
        ),
      ),
    );
  }

  Widget _log(List<Map<String, dynamic>> history) {
    return Column(
      children: [
        for (var i = 0; i < history.length; i++)
          _logItem(history[i], isLast: i == history.length - 1),
      ],
    );
  }

  Widget _logItem(Map<String, dynamic> item, {required bool isLast}) {
    final ts = (item['timestamp'] as Timestamp?)?.toDate();
    final note = ((item['note'] as String?) ?? '').trim();
    final statusLabel = (item['status'] as String?) ?? '';
    final tech = ((item['technician'] as String?) ?? '').trim();
    final photoUrl = ((item['photoUrl'] as String?) ?? '').trim();

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 28,
            child: Column(
              children: [
                Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: statusLabel == 'Completed'
                        ? const Color(0xFF166534)
                        : AppColors.dark,
                    shape: BoxShape.circle,
                  ),
                  child:
                      const Icon(Icons.check, color: Colors.white, size: 13),
                ),
                if (!isLast)
                  Expanded(
                    child: Center(
                      child: Container(
                        width: 2,
                        color: const Color(0xFFE5E7EB),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(top: 2, bottom: isLast ? 0 : 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    AppConstants.displayLabel(statusLabel),
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: AppColors.fontLabel,
                      color: AppColors.textDark,
                    ),
                  ),
                  if (ts != null)
                    Text(
                      _formatDateTime(ts),
                      style: const TextStyle(
                          fontSize: AppColors.fontCaption,
                          color: AppColors.textLightGray),
                    ),
                  if (tech.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Tech: $tech',
                      style: const TextStyle(
                          fontSize: AppColors.fontCaption,
                          color: AppColors.textGray),
                    ),
                  ],
                  if (note.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      note,
                      style: const TextStyle(
                          fontSize: AppColors.fontLabel,
                          color: Color(0xFF374151)),
                    ),
                  ],
                  if (photoUrl.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _photo(photoUrl, 160),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Which of the appliance's repairs are really still open? Each one is read
// live, so a finished repair never stays on the page as "current" (for
// example stuck on On-Site) just because the appliance record is out of date.
// A repair that cannot be read yet or at all counts as open.
// ---------------------------------------------------------------------------

class _OpenRepairsGate extends StatefulWidget {
  final List<String> ids;
  final Widget Function(BuildContext context, List<String> openIds) builder;

  const _OpenRepairsGate({required this.ids, required this.builder});

  @override
  State<_OpenRepairsGate> createState() => _OpenRepairsGateState();
}

class _OpenRepairsGateState extends State<_OpenRepairsGate> {
  final Map<String, StreamSubscription<dynamic>> _subs = {};
  final Map<String, String> _status = {}; // tracking ID -> latest status

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _OpenRepairsGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    // Stop listening to repairs that are no longer on the list
    for (final id in _subs.keys.toList()) {
      if (!widget.ids.contains(id)) {
        _subs.remove(id)?.cancel();
        _status.remove(id);
      }
    }
    // Listen to new ones (the stream is shared with the record below it)
    for (final id in widget.ids) {
      if (_subs.containsKey(id)) continue;
      _subs[id] = FirestoreService.shared(
        'qrRequest:$id',
        () => FirestoreService().streamRequestByTrackingId(id),
      ).listen((docs) {
        final status = docs.isEmpty
            ? ''
            : ((docs.first.data()?['status'] as String?) ?? '');
        if (!mounted || _status[id] == status) return;
        setState(() => _status[id] = status);
      }, onError: (_) {});
    }
  }

  @override
  void dispose() {
    for (final s in _subs.values) {
      s.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final open = [
      for (final id in widget.ids)
        if (_status[id] != 'Completed' && _status[id] != 'Declined') id,
    ];
    return widget.builder(context, open);
  }
}

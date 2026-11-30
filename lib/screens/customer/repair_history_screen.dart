import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../services/firestore_service.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../tracking/tracking_screen.dart';
import '../../utils/colors.dart';
import '../../utils/ui_widgets.dart';
import '../../utils/shop_schedule.dart';

class RepairHistoryScreen extends StatelessWidget {
  const RepairHistoryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [

            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: AppColors.darkGradient,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                children: [
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    icon: const Icon(Icons.arrow_back, color: Colors.white),
                    onPressed: () => Navigator.pop(context),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Repair History',
                          style: TextStyle(
                            fontSize: AppColors.fontTitle,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                        SizedBox(height: 4),
                        Text(
                          'Your completed and declined repairs',
                          style: TextStyle(
                              fontSize: AppColors.fontLabel,
                              color: Colors.white70),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: StreamBuilder<QuerySnapshot>(
        stream: FirestoreService.shared('myRequests:$uid', () => FirebaseFirestore.instance
                    .collection('repairRequests')
                    .where('customerId', isEqualTo: uid)
                    .snapshots()),
        builder: (context, snapshot) {
          // Loading — shared indicator na may label.
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const AppLoadingIndicator(
                message: 'Loading your repair history...');
          }

          // Error — user-friendly message
          if (snapshot.hasError) {
            return AppErrorState(
              message: friendlyErrorMessage(snapshot.error),
            );
          }

          final allDocs = snapshot.data?.docs ?? [];

          // Client-side filter: 'Completed' or 'Declined' 
          final docs = allDocs.where((doc) {
            final data = doc.data() as Map<String, dynamic>;
            final status = data['status'];
            return status == 'Completed' || status == 'Declined';
          }).toList();

          // Client-side sort: newest first based on createdAt
          docs.sort((a, b) {
            final aTime = (a.data() as Map<String, dynamic>)['createdAt'] as Timestamp?;
            final bTime = (b.data() as Map<String, dynamic>)['createdAt'] as Timestamp?;
            if (aTime == null || bTime == null) return 0;
            return bTime.compareTo(aTime);
          });

          if (docs.isEmpty) {
            return RefreshIndicator(
              color: AppColors.dark,
              onRefresh: () async {
                await Future.delayed(const Duration(milliseconds: 600));
              },
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: const [
                  SizedBox(height: 80),
                  AppEmptyState(
                    icon: Icons.history,
                    title: 'No repair history yet.',
                    subtitle:
                        'Your completed and declined repair records will appear here.',
                  ),
                ],
              ),
            );
          }

          return RefreshIndicator(
            color: AppColors.dark,
            onRefresh: () async {
              await Future.delayed(const Duration(milliseconds: 600));
            },
            // One card per appliance, with how many times it was repaired.
            child: ListView(
              padding: const EdgeInsets.all(16),
              physics: const AlwaysScrollableScrollPhysics(),
              children: _buildGroups(context, docs),
            ),
          );
        },
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------- grouped by appliance ----------

  static DateTime _created(Map<String, dynamic> d) {
    final t = d['createdAt'];
    return t is Timestamp ? t.toDate() : DateTime(1970);
  }

  // Same appliance = same appliance ID; older requests without an ID are
  // grouped by type + brand + model.
  static String _groupKey(Map<String, dynamic> d) {
    final id = ((d['applianceId'] as String?) ?? '').trim();
    if (id.isNotEmpty) return 'id:$id';
    return 'x:${d['applianceType'] ?? ''}|${d['brand'] ?? ''}|'
            '${d['applianceModel'] ?? ''}'
        .toLowerCase()
        .trim();
  }

  static String _title(Map<String, dynamic> d) {
    final parts = [
      (d['applianceType'] as String?) ?? 'Appliance',
      (d['brand'] as String?) ?? '',
      (d['applianceModel'] as String?) ?? '',
    ].where((p) => p.trim().isNotEmpty);
    return parts.join(' · ');
  }

  // docs arrive newest first. Completed repairs are grouped per appliance
  // (latest first); declined requests go in one group at the bottom.
  List<Widget> _buildGroups(
      BuildContext context, List<QueryDocumentSnapshot> docs) {
    final completed = <Map<String, dynamic>>[];
    final declined = <Map<String, dynamic>>[];
    for (final doc in docs) {
      final data = doc.data() as Map<String, dynamic>;
      (data['status'] == 'Declined' ? declined : completed).add(data);
    }

    final groups = <String, List<Map<String, dynamic>>>{};
    for (final d in completed) {
      groups.putIfAbsent(_groupKey(d), () => []).add(d);
    }
    final keys = groups.keys.toList()
      ..sort((a, b) =>
          _created(groups[b]!.first).compareTo(_created(groups[a]!.first)));

    return [
      for (final k in keys) _groupCard(context, groups[k]!),
      if (declined.isNotEmpty) _groupCard(context, declined, declined: true),
    ];
  }

  Widget _groupCard(BuildContext context, List<Map<String, dynamic>> repairs,
      {bool declined = false}) {
    final count = repairs.length;
    final title = declined ? 'Declined requests' : _title(repairs.first);
    final chip = declined
        ? (count == 1 ? '1 REQUEST' : '$count REQUESTS')
        : (count == 1 ? '1 REPAIR' : '$count REPAIRS');

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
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
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  declined
                      ? Icons.cancel_outlined
                      : Icons.home_repair_service_outlined,
                  size: 22,
                  color: AppColors.textDark,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: AppColors.fontSubtitle,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textDark),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      declined
                          ? 'Latest ${ShopSchedule.shortDate(_created(repairs.first))}'
                          : 'Last repair ${ShopSchedule.shortDate(_created(repairs.first))}',
                      style: const TextStyle(
                          fontSize: AppColors.fontCaption,
                          color: AppColors.textGray),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  border: Border.all(color: AppColors.textDark),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  chip,
                  style: const TextStyle(
                      fontSize: AppColors.fontCaption,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                      color: AppColors.textDark),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final r in repairs) _repairRow(context, r),
        ],
      ),
    );
  }

  Widget _repairRow(BuildContext context, Map<String, dynamic> data) {
    final status = data['status'] as String? ?? 'Completed';
    final isDeclined = status == 'Declined';
    final problem = (data['problemDescription'] as String?) ?? '';
    final trackingId = (data['trackingId'] as String?) ?? '';
    final expires = data['warrantyExpiresAt'];
    final expiresAt = expires is Timestamp ? expires.toDate() : null;
    final warrantyActive =
        expiresAt != null && expiresAt.isAfter(DateTime.now());

    return InkWell(
      onTap: trackingId.isEmpty
          ? null
          : () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => TrackingScreen(trackingId: trackingId),
                ),
              ),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: Color(0xFFE5E7EB))),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    ShopSchedule.shortDate(_created(data)),
                    style: const TextStyle(
                        fontSize: AppColors.fontBody,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textDark),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: isDeclined
                        ? AppColors.dangerBg
                        : const Color(0xFFDCFCE7),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    status.toUpperCase(),
                    style: TextStyle(
                        color: isDeclined
                            ? AppColors.danger
                            : AppColors.success,
                        fontSize: AppColors.fontCaption,
                        letterSpacing: 0.5,
                        fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            if (isDeclined && _title(data).isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                _title(data),
                style: const TextStyle(
                    fontSize: AppColors.fontLabel,
                    color: AppColors.textGray),
              ),
            ],
            if (problem.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                problem,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: AppColors.fontLabel,
                    height: 1.35,
                    color: AppColors.textGray),
              ),
            ],
            if (!isDeclined && expiresAt != null) ...[
              const SizedBox(height: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: warrantyActive
                      ? const Color(0xFFDCFCE7)
                      : const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  warrantyActive
                      ? 'WARRANTY ACTIVE · UNTIL ${ShopSchedule.shortDate(expiresAt).toUpperCase()}'
                      : 'WARRANTY EXPIRED · ${ShopSchedule.shortDate(expiresAt).toUpperCase()}',
                  style: TextStyle(
                      fontSize: AppColors.fontCaption,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                      color: warrantyActive
                          ? const Color(0xFF166534)
                          : const Color(0xFF4B5563)),
                ),
              ),
            ],
            if (trackingId.isNotEmpty) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  const Icon(Icons.tag, size: 13, color: AppColors.textGray),
                  const SizedBox(width: 4),
                  Text(
                    trackingId,
                    style: const TextStyle(
                        fontSize: AppColors.fontCaption,
                        color: AppColors.textGray),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

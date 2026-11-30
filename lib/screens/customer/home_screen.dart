import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../../services/firestore_service.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../services/auth_service.dart';
import 'repair_request_screen.dart';
import 'repair_history_screen.dart';
import '../../utils/colors.dart';
import '../../utils/constants.dart';
import '../../utils/ui_widgets.dart';
import '../../widget/notification_bell.dart';
import '../../widget/shop_closed_notice.dart';

// Contact options shown in "Need Help?". An empty value hides that option.
class _HelpContacts {
  final String sms;
  final String facebook;
  const _HelpContacts({required this.sms, required this.facebook});

  static const defaults = _HelpContacts(
    sms: AppConstants.defaultSupportSms,
    facebook: AppConstants.defaultFacebookUrl,
  );
}

// Reads the contacts Admin set in Settings. Falls back to the defaults when
// a value was never set (or cannot be read), so the sheet always works.
Future<_HelpContacts> _loadHelpContacts() async {
  try {
    final doc = await FirebaseFirestore.instance
        .collection('shopSettings')
        .doc('config')
        .get()
        .timeout(const Duration(seconds: 8));
    final data = doc.data();
    if (data == null) return _HelpContacts.defaults;
    String pick(String key, String fallback) => data.containsKey(key)
        ? ((data[key] as String?) ?? '').trim()
        : fallback;
    return _HelpContacts(
      sms: pick('supportSmsNumber', AppConstants.defaultSupportSms),
      facebook: pick('facebookUrl', AppConstants.defaultFacebookUrl),
    );
  } catch (_) {
    return _HelpContacts.defaults;
  }
}

class HomeScreen extends StatefulWidget {
  final VoidCallback? onGoToRepairTab;

  const HomeScreen({
    super.key,
    this.onGoToRepairTab,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  @override
  Widget build(BuildContext context) {
    final user = AuthService().currentUser;
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';

    return Scaffold(
      backgroundColor: const Color(0xFFF6F7F9),
      body: SafeArea(
        child: RefreshIndicator(
          color: AppColors.dark,
          onRefresh: () async {
            await Future.delayed(const Duration(milliseconds: 600));
          },
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Greeting header — dark card gaya ng mockup
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  gradient: AppColors.darkGradient,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Hi, ${user?.email ?? 'Customer'}',
                            style: const TextStyle(
                              fontSize: AppColors.fontTitle,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'Welcome to RepairTrack',
                            style: TextStyle(
                              fontSize: AppColors.fontLabel,
                              color: Colors.white70,
                            ),
                          ),
                        ],
                      ),
                    ),
                    NotificationBell(
                      recipientType: 'customer',
                      recipientId: uid,
                      iconColor: Colors.white,
                    ),
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.12),
                        shape: BoxShape.circle,
                        border: Border.all(
                            color: Colors.white54, width: 1.5),
                      ),
                      child: const Icon(Icons.person,
                          color: Colors.white, size: 26),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Shop closed today (weekly day off, closed date or sudden
              // closure set by Admin)
              const ShopClosedNotice(bottomGap: 12),
              const SizedBox(height: 12),

              const _SectionHeader('Your Repair Summary'),
              const SizedBox(height: 12),
              StreamBuilder<QuerySnapshot>(
                stream: FirestoreService.shared('myRequests:$uid', () => FirebaseFirestore.instance
                    .collection('repairRequests')
                    .where('customerId', isEqualTo: uid)
                    .snapshots()),
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const Row(
                      children: [
                        Expanded(child: _SummaryStatCardLoading()),
                        SizedBox(width: 10),
                        Expanded(child: _SummaryStatCardLoading()),
                        SizedBox(width: 10),
                        Expanded(child: _SummaryStatCardLoading()),
                      ],
                    );
                  }

                  // Error state — user-friendly message, hindi raw
                  // Firestore exception.
                  if (snapshot.hasError) {
                    return AppErrorState(
                      message: friendlyErrorMessage(snapshot.error),
                    );
                  }
                  final docs = snapshot.data?.docs ?? [];

                  int inProcess = 0;
                  int complete = 0;

                  for (final doc in docs) {
                    final data = doc.data() as Map<String, dynamic>;
                    final status = data['status'];
                    if (status == 'Completed') {
                      complete++;
                    } else if (status != 'Declined') {
                      inProcess++;
                    }
                  }

                  final total = docs.length;

                  return Row(
                    children: [
                      Expanded(
                        child: _SummaryStatCard(
                          value: inProcess,
                          label: 'In Process',
                          onTap: widget.onGoToRepairTab,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _SummaryStatCard(
                          value: complete,
                          label: 'Complete',
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) =>
                                    const RepairHistoryScreen()),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _SummaryStatCard(
                          value: total,
                          label: 'Total',
                          onTap: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) =>
                                    const RepairHistoryScreen()),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 28),

              const _SectionHeader('What do you need?'),
              const SizedBox(height: 12),

              // Submit Repair Request
              _MenuCard(
                isPrimary: true,
                icon: Icons.build_circle_outlined,
                title: 'Submit Your Repair Request',
                subtitle:
                    'Fill out a short form and we\'ll guide you through basic troubleshooting first.',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const RepairRequestScreen()),
                ),
              ),
              const SizedBox(height: 12),
              StreamBuilder<QuerySnapshot>(
                stream: FirestoreService.shared('myRequests:$uid', () => FirebaseFirestore.instance
                    .collection('repairRequests')
                    .where('customerId', isEqualTo: uid)
                    .snapshots()),
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const _MenuCard(
                      icon: Icons.access_time,
                      title: 'Active Repair (...)',
                      subtitle: 'Loading your repair progress...',
                      onTap: null,
                    );
                  }

                  final docs = snapshot.data?.docs ?? [];
                  final activeCount = docs.where((doc) {
                    final data = doc.data() as Map<String, dynamic>;
                    final status = data['status'];
                    return status != 'Completed' && status != 'Declined';
                  }).length;

                  return _MenuCard(
                    icon: Icons.access_time,
                    title: 'Active Repair ($activeCount)',
                    subtitle: 'Click to view your repair progress',
                    onTap: widget.onGoToRepairTab,
                  );
                },
              ),
              const SizedBox(height: 12),

              // Repair History
              _MenuCard(
                icon: Icons.assignment_turned_in_outlined,
                title: 'Repair History',
                subtitle: 'View your completed repairs and service record.',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const RepairHistoryScreen()),
                ),
              ),
              const SizedBox(height: 20),

              // Need help? — support link/footer
              Center(
                child: GestureDetector(
                  onTap: () => _showHelpSheet(context),
                  child: const Text(
                    'Need Help?',
                    style: TextStyle(
                      fontSize: AppColors.fontLabel,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textDark,
                      decoration: TextDecoration.underline,
                    ),
                  ),
                ),
              ),
            ],
          ),
          ),
        ),
      ),
    );
  }

  void _showHelpSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      barrierColor: Colors.black.withValues(alpha: 0.25),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        return BackdropFilter(
          // Very light backdrop blur for the Need Help sheet (was 4, then 1.5).
          filter: ImageFilter.blur(sigmaX: 0.6, sigmaY: 0.6),
          child: SafeArea(
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 20),
                      decoration: BoxDecoration(
                        color: const Color(0xFFE5E7EB),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const Text(
                    'Need help?',
                    style: TextStyle(
                      fontSize: AppColors.fontTitle,
                      fontWeight: FontWeight.bold,
                      color: AppColors.textDark,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Reach out to us through any of these options.',
                    style: TextStyle(
                      fontSize: AppColors.fontLabel,
                      color: AppColors.textGray,
                    ),
                  ),
                  const SizedBox(height: 20),

                  // Contacts come from Settings (Admin can change them)
                  FutureBuilder<_HelpContacts>(
                    future: _loadHelpContacts(),
                    initialData: _HelpContacts.defaults,
                    builder: (context, snapshot) {
                      final contacts = snapshot.data ?? _HelpContacts.defaults;
                      return Column(
                        children: [
                          // Option 1: Message via SMS
                          if (contacts.sms.isNotEmpty) ...[
                            _HelpOptionTile(
                              icon: Icons.sms_outlined,
                              label: 'Message via SMS',
                              subtitle: contacts.sms,
                              onTap: () async {
                                Navigator.pop(context);
                                await _launchSms(context, contacts.sms);
                              },
                            ),
                            const SizedBox(height: 10),
                          ],

                          // Option 2: Visit Facebook Page
                          if (contacts.facebook.isNotEmpty)
                            _HelpOptionTile(
                              icon: Icons.facebook_outlined,
                              label: 'Visit our Facebook Page',
                              subtitle: 'Message us on Facebook',
                              onTap: () async {
                                Navigator.pop(context);
                                await _launchFacebook(
                                    context, contacts.facebook);
                              },
                            ),

                          // Both cleared by Admin
                          if (contacts.sms.isEmpty && contacts.facebook.isEmpty)
                            const Text(
                              'Please visit the shop for help.',
                              style: TextStyle(
                                fontSize: AppColors.fontLabel,
                                color: AppColors.textGray,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _launchSms(BuildContext context, String number) async {
    final uri = Uri(scheme: 'sms', path: number);
    final launched = await launchUrl(uri);
    if (!launched && context.mounted) {
      _showLaunchError(context, 'Hindi mabuksan ang SMS app.');
    }
  }

  Future<void> _launchFacebook(BuildContext context, String url) async {
    final uri = Uri.parse(
        url.startsWith('http://') || url.startsWith('https://')
            ? url
            : 'https://$url');
    final launched = await launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
    );
    if (!launched && context.mounted) {
      _showLaunchError(context, 'Hindi mabuksan ang Facebook.');
    }
  }

  void _showLaunchError(BuildContext context, String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }
}

class _SummaryStatCard extends StatelessWidget {
  final int value;
  final String label;
  final VoidCallback? onTap;

  const _SummaryStatCard({
    required this.value,
    required this.label,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 16),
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
          children: [
            Text(
              '$value',
              style: const TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.bold,
                color: AppColors.textDark,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              label,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: AppColors.fontCaption,
                fontWeight: FontWeight.w600,
                color: AppColors.textGray,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SummaryStatCardLoading extends StatelessWidget {
  const _SummaryStatCardLoading();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: const SizedBox(
        height: 44,
        child: Center(
          child: SizedBox(
            height: 18,
            width: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      ),
    );
  }
}

/// Section title used above each group on the Home screen.
class _SectionHeader extends StatelessWidget {
  final String text;
  const _SectionHeader(this.text);

  @override
  Widget build(BuildContext context) => Text(
        text,
        style: const TextStyle(
          fontSize: AppColors.fontSubtitle + 3,
          fontWeight: FontWeight.w700,
          color: AppColors.textDark,
        ),
      );
}

/// Home menu card. [isPrimary] = dark filled (main action),
/// otherwise a white card with an icon box (secondary actions).
class _MenuCard extends StatelessWidget {
  final bool isPrimary;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  const _MenuCard({
    this.isPrimary = false,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final titleColor = isPrimary ? Colors.white : AppColors.textDark;
    final subtitleColor = isPrimary ? Colors.white70 : AppColors.textGray;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Ink(
          width: double.infinity,
          padding: EdgeInsets.all(isPrimary ? 20 : 16),
          decoration: BoxDecoration(
            gradient: isPrimary ? AppColors.darkGradient : null,
            color: isPrimary ? null : Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: isPrimary
                ? null
                : Border.all(color: const Color(0xFFE5E7EB)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isPrimary ? 0.12 : 0.04),
                blurRadius: isPrimary ? 14 : 10,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                width: isPrimary ? 52 : 44,
                height: isPrimary ? 52 : 44,
                decoration: BoxDecoration(
                  color: isPrimary
                      ? Colors.white.withValues(alpha: 0.12)
                      : const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  icon,
                  color: isPrimary ? Colors.white : const Color(0xFF374151),
                  size: isPrimary ? 28 : 24,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: TextStyle(
                            color: titleColor,
                            fontSize: AppColors.fontBody,
                            fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    Text(subtitle,
                        style: TextStyle(
                            color: subtitleColor,
                            fontSize: AppColors.fontCaption + 0.5,
                            height: 1.35)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right,
                  color: isPrimary ? Colors.white70 : const Color(0xFF9CA3AF)),
            ],
          ),
        ),
      ),
    );
  }
}

class _HelpOptionTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String subtitle;
  final VoidCallback onTap;

  const _HelpOptionTile({
    required this.icon,
    required this.label,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFE5E7EB)),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: Colors.white, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: AppColors.fontLabel,
                      fontWeight: FontWeight.bold,
                      color: Colors.black,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: AppColors.fontCaption,
                      color: AppColors.textGray,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right, color: Colors.black45),
          ],
        ),
      ),
    );
  }
}
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../utils/colors.dart';
import '../utils/shop_schedule.dart';

/// Yellow notice for customers when the shop is closed today (weekly day off,
/// closed date, or Admin's "Closed today only"). Customers can still send a
/// request; the notice tells them to wait for the next update when the shop
/// opens. Shows nothing when the shop is open, when Admin has not saved a
/// schedule yet, or when the schedule cannot be read.
class ShopClosedNotice extends StatefulWidget {
  /// true = wording for an already-sent request (tracking screen).
  /// false = wording for a customer who has not sent a request yet.
  final bool tracking;

  /// true = Admin already set a bring-in date, so the customer is asked to
  /// bring the appliance on that day instead of waiting for an update.
  final bool scheduled;

  /// Space left below the notice (only when it is visible).
  final double bottomGap;

  const ShopClosedNotice({
    super.key,
    this.tracking = false,
    this.scheduled = false,
    this.bottomGap = 16,
  });

  @override
  State<ShopClosedNotice> createState() => _ShopClosedNoticeState();
}

class _ShopClosedNoticeState extends State<ShopClosedNotice> {
  ShopSchedule? _schedule;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('shopSettings')
          .doc('config')
          .get()
          .timeout(const Duration(seconds: 8));
      if (mounted) {
        setState(() => _schedule = ShopSchedule.fromConfig(doc.data()));
      }
    } catch (_) {
      // Cannot read the schedule: show nothing instead of a wrong notice.
    }
  }

  @override
  Widget build(BuildContext context) {
    final schedule = _schedule;
    if (schedule == null || !schedule.isClosedToday()) {
      return const SizedBox.shrink();
    }

    final now = DateTime.now();
    final holiday = schedule.holidayLabel(now);
    final next = schedule.nextOpenLabel(now);
    final opens = next != null ? ' on $next' : '';

    final lead = holiday != null
        ? 'The shop is closed today ($holiday).'
        : 'The shop is closed today.';
    final tail = widget.scheduled
        ? ' Please bring your appliance on your scheduled day.'
        : widget.tracking
        ? ' Your request is saved. Please wait for the next update when '
            'the shop opens$opens.'
        : ' You can still send a repair request. We will update you when '
            'the shop opens$opens.';

    return Padding(
      padding: EdgeInsets.only(bottom: widget.bottomGap),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFFFEF3C7),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.storefront_outlined,
                color: Color(0xFF92400E), size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '$lead$tail',
                style: const TextStyle(
                    fontSize: AppColors.fontLabel,
                    height: 1.4,
                    color: Color(0xFF92400E)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

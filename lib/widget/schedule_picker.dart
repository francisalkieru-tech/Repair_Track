import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../utils/shop_schedule.dart';

/// Admin picker for the day and time of a schedule (On-Site bring-in or a
/// Tech Visit). Reads the shop schedule from shopSettings/config:
///  - day cards you can swipe sideways (closed days are crossed out and
///    cannot be picked),
///  - time slots split into Morning and Afternoon,
///  - a summary card with the final choice ("Tue, Nov 24 at 9:00 AM").
class SchedulePicker extends StatefulWidget {
  /// Called with the chosen date and time, or null while the choice is
  /// not complete.
  final ValueChanged<DateTime?> onChanged;

  /// Heading above the day cards, e.g. "Bring-in day" or "Visit day".
  final String dayTitle;

  /// How many days ahead Admin can schedule.
  final int daysAhead;

  const SchedulePicker({
    super.key,
    required this.onChanged,
    this.dayTitle = 'Day',
    this.daysAhead = 14,
  });

  @override
  State<SchedulePicker> createState() => _SchedulePickerState();
}

class _SchedulePickerState extends State<SchedulePicker> {
  final ScrollController _scroll = ScrollController();
  ShopSchedule _schedule = ShopSchedule.defaults();
  bool _loading = true;
  DateTime? _date; // date only
  int? _slot; // minutes after midnight

  static const _wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _mon = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('shopSettings')
          .doc('config')
          .get()
          .timeout(const Duration(seconds: 8));
      _schedule = ShopSchedule.fromConfig(doc.data());
    } catch (_) {
      // Falls back to the default schedule so Admin can still pick a day.
    }
    if (mounted) setState(() => _loading = false);
  }

  void _emit() {
    if (_date == null || _slot == null) {
      widget.onChanged(null);
      return;
    }
    widget.onChanged(DateTime(
        _date!.year, _date!.month, _date!.day, _slot! ~/ 60, _slot! % 60));
  }

  // Arrow buttons: mouse users on the web cannot swipe, so they can also
  // scroll the day cards with these.
  void _nudge(double delta) {
    if (!_scroll.hasClients) return;
    final target = (_scroll.offset + delta)
        .clamp(0.0, _scroll.position.maxScrollExtent);
    _scroll.animateTo(target,
        duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: SizedBox(
            height: 18,
            width: 18,
            child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }

    final today = DateTime.now();
    final days = [
      for (var i = 0; i <= widget.daysAhead; i++)
        DateTime(today.year, today.month, today.day + i),
    ];
    final slots = _date == null ? <int>[] : _schedule.slotsFor(_date!);
    final morning = slots.where((m) => m < 12 * 60).toList();
    final afternoon = slots.where((m) => m >= 12 * 60).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 1) Day cards
        Row(
          children: [
            Expanded(
              child: Text(widget.dayTitle,
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF374151))),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Earlier days',
              icon: const Icon(Icons.chevron_left, size: 22),
              onPressed: () => _nudge(-210),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Later days',
              icon: const Icon(Icons.chevron_right, size: 22),
              onPressed: () => _nudge(210),
            ),
          ],
        ),
        SizedBox(
          height: 84,
          // Allow dragging with a mouse too (web admin).
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(context).copyWith(
              dragDevices: {
                PointerDeviceKind.touch,
                PointerDeviceKind.mouse,
                PointerDeviceKind.trackpad,
              },
            ),
            child: ListView.separated(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              itemCount: days.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, i) => _dayCard(days[i], i == 0),
            ),
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          'Swipe to see more days. Closed days are crossed out and cannot '
          'be picked.',
          style: TextStyle(fontSize: 11.5, color: Color(0xFF6B7280)),
        ),

        // 2) Time slots
        const SizedBox(height: 14),
        const Text('Time',
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFF374151))),
        const SizedBox(height: 6),
        if (_date == null)
          const Text('Pick a day first.',
              style: TextStyle(fontSize: 12.5, color: Color(0xFF6B7280)))
        else if (slots.isEmpty)
          const Text('No time left on this day. Pick another day.',
              style: TextStyle(fontSize: 12.5, color: Color(0xFF6B7280)))
        else ...[
          if (morning.isNotEmpty) _slotGroup('Morning', morning),
          if (morning.isNotEmpty && afternoon.isNotEmpty)
            const SizedBox(height: 10),
          if (afternoon.isNotEmpty) _slotGroup('Afternoon', afternoon),
        ],

        // 3) Summary
        const SizedBox(height: 14),
        _summary(),
      ],
    );
  }

  Widget _slotGroup(String title, List<int> slots) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              title == 'Morning'
                  ? Icons.wb_sunny_outlined
                  : Icons.wb_twilight_outlined,
              size: 15,
              color: const Color(0xFF6B7280),
            ),
            const SizedBox(width: 6),
            Text(title,
                style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF6B7280))),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final m in slots)
              ChoiceChip(
                label: Text(ShopSchedule.formatMinutes(m)),
                selected: _slot == m,
                showCheckmark: false,
                selectedColor: Colors.black,
                backgroundColor: Colors.white,
                side: BorderSide(
                    color: _slot == m
                        ? Colors.black
                        : const Color(0xFFD1D5DB)),
                labelStyle: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: _slot == m ? Colors.white : Colors.black,
                ),
                onSelected: (_) {
                  setState(() => _slot = m);
                  _emit();
                },
              ),
          ],
        ),
      ],
    );
  }

  Widget _dayCard(DateTime d, bool isToday) {
    final closed = _schedule.isClosedOn(d);
    final selected = _date != null && ShopSchedule.isSameDay(_date!, d);
    final fg = closed
        ? const Color(0xFF9CA3AF)
        : (selected ? Colors.white : Colors.black);
    final strike = closed ? TextDecoration.lineThrough : null;

    final card = Material(
        color: selected
            ? Colors.black
            : (closed ? const Color(0xFFF3F4F6) : Colors.white),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: closed
              ? null
              : () {
                  setState(() {
                    _date = d;
                    // Keep the hour only if it is still offered that day.
                    if (_slot != null &&
                        !_schedule.slotsFor(d).contains(_slot)) {
                      _slot = null;
                    }
                  });
                  _emit();
                },
          child: Container(
            width: 62,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected ? Colors.black : const Color(0xFFD1D5DB),
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(isToday ? 'Today' : _wd[d.weekday - 1],
                    style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: fg,
                        decoration: strike)),
                const SizedBox(height: 2),
                Text('${d.day}',
                    style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: fg,
                        decoration: strike)),
                Text(_mon[d.month - 1],
                    style: TextStyle(
                        fontSize: 11,
                        color: fg,
                        decoration: strike)),
              ],
            ),
          ),
        ),
      );
    return closed
        ? Tooltip(message: _schedule.closedReason(d) ?? 'Closed', child: card)
        : card;
  }

  Widget _summary() {
    final ready = _date != null && _slot != null;
    final label = ready
        ? ShopSchedule.bringInLabel(DateTime(_date!.year, _date!.month,
            _date!.day, _slot! ~/ 60, _slot! % 60))
        : 'Pick a day and a time';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: ready ? const Color(0xFFECFDF5) : const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
            color: ready ? const Color(0xFF6EE7B7) : const Color(0xFFE5E7EB)),
      ),
      child: Row(
        children: [
          Icon(
            ready ? Icons.event_available : Icons.event_outlined,
            size: 20,
            color: ready ? const Color(0xFF059669) : const Color(0xFF9CA3AF),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color:
                    ready ? const Color(0xFF065F46) : const Color(0xFF6B7280),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

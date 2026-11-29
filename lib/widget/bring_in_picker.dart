import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import '../utils/shop_schedule.dart';

/// Admin picker for the day and hour the customer should bring the appliance
/// to the shop (On-Site). It reads the shop schedule from shopSettings/config:
/// closed days (weekly day off, holidays, "closed today") are crossed out and
/// cannot be picked, and the time options follow the open hours of that day.
class BringInPicker extends StatefulWidget {
  /// Called with the chosen date and time, or null if the choice is cleared.
  final ValueChanged<DateTime?> onChanged;

  /// How many days ahead Admin can schedule.
  final int daysAhead;

  const BringInPicker({super.key, required this.onChanged, this.daysAhead = 14});

  @override
  State<BringInPicker> createState() => _BringInPickerState();
}

class _BringInPickerState extends State<BringInPicker> {
  ShopSchedule _schedule = ShopSchedule.defaults();
  bool _loading = true;
  DateTime? _date; // date only
  int? _slot; // minutes after midnight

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

  static const _wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Bring-in date',
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFF374151))),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final d in days) _dateChip(d),
          ],
        ),
        const SizedBox(height: 4),
        const Text(
          'Closed days are crossed out and cannot be picked.',
          style: TextStyle(fontSize: 11.5, color: Color(0xFF6B7280)),
        ),
        const SizedBox(height: 12),
        const Text('Time',
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFF374151))),
        const SizedBox(height: 6),
        if (_date == null)
          const Text('Pick a date first.',
              style: TextStyle(fontSize: 12.5, color: Color(0xFF6B7280)))
        else if (slots.isEmpty)
          const Text('No time left on this day. Pick another date.',
              style: TextStyle(fontSize: 12.5, color: Color(0xFF6B7280)))
        else
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final m in slots)
                ChoiceChip(
                  label: Text(ShopSchedule.formatMinutes(m)),
                  selected: _slot == m,
                  selectedColor: Colors.black,
                  labelStyle: TextStyle(
                    fontSize: 12.5,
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

  Widget _dateChip(DateTime d) {
    final closed = _schedule.isClosedOn(d);
    final selected = _date != null && ShopSchedule.isSameDay(_date!, d);
    final label = '${_wd[d.weekday - 1]} ${d.day}';
    return Tooltip(
      message: closed ? (_schedule.closedReason(d) ?? 'Closed') : '',
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        selectedColor: Colors.black,
        disabledColor: const Color(0xFFF3F4F6),
        labelStyle: TextStyle(
          fontSize: 12.5,
          color: closed
              ? const Color(0xFF9CA3AF)
              : (selected ? Colors.white : Colors.black),
          decoration: closed ? TextDecoration.lineThrough : null,
        ),
        onSelected: closed
            ? null
            : (_) {
                setState(() {
                  _date = d;
                  // Keep the hour only if it is still offered on the new day.
                  if (_slot != null && !_schedule.slotsFor(d).contains(_slot)) {
                    _slot = null;
                  }
                });
                _emit();
              },
      ),
    );
  }
}

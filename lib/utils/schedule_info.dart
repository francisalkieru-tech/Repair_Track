import 'package:cloud_firestore/cloud_firestore.dart';
import 'constants.dart';

/// When a request is scheduled, and what kind of schedule it is:
///  - a Tech Visit: the technician goes to the customer (`scheduledVisit`),
///  - an On-Site bring-in: the customer brings the appliance (`bringInAt`).
/// Admin sets either one in "Set schedule and technician". The Schedule
/// screens and the dashboard all read it through [scheduleOf], so they always
/// agree (the Schedule screen used to look at Tech Visits only).
class ScheduleInfo {
  final DateTime at;

  /// true = Tech Visit, false = customer brings it to the shop (On-Site)
  final bool isVisit;

  const ScheduleInfo(this.at, this.isVisit);

  String get kindLabel => isVisit ? 'Tech Visit' : 'On-Site';
}

ScheduleInfo? scheduleOf(Map<String, dynamic> data) {
  final visit = data['scheduledVisit'];
  final bring = data['bringInAt'];
  final status = data['status'] as String?;
  final mode = data['serviceMode'];

  // The current status / service mode decides which date counts, so an old
  // date left from an earlier schedule is ignored.
  final preferVisit = AppConstants.isTechVisit(status) || mode == 'home';
  final preferBring = AppConstants.isOnSite(status) || mode == 'shop';

  if (preferVisit && visit is Timestamp) {
    return ScheduleInfo(visit.toDate(), true);
  }
  if (preferBring && bring is Timestamp) {
    return ScheduleInfo(bring.toDate(), false);
  }
  if (visit is Timestamp) return ScheduleInfo(visit.toDate(), true);
  if (bring is Timestamp) return ScheduleInfo(bring.toDate(), false);
  return null;
}

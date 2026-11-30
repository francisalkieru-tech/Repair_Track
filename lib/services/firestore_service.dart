import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import '../utils/constants.dart';
import 'appliance_service.dart';


/// One Firestore listener shared by every widget that asks for the same
/// stream. Without this, a screen that calls `streamX()` inside build() opens
/// a NEW listener on every rebuild (the admin top bar rebuilds every second
/// because of its clock), which made the whole app slow and wasted reads.
/// A new subscriber immediately gets the last value, and the real listener is
/// closed when nobody is listening any more.
class _SharedStream<T> {
  _SharedStream(this._open);

  final Stream<T> Function() _open;
  final List<MultiStreamController<T>> _listeners = [];
  StreamSubscription<T>? _sub;
  T? _last;
  bool _hasLast = false;

  late final Stream<T> stream = Stream<T>.multi((controller) {
    if (_hasLast) controller.add(_last as T);
    _listeners.add(controller);
    _sub ??= _open().listen(
      (value) {
        _last = value;
        _hasLast = true;
        for (final c in List.of(_listeners)) {
          c.add(value);
        }
      },
      onError: (Object error, StackTrace stack) {
        for (final c in List.of(_listeners)) {
          c.addError(error, stack);
        }
      },
      onDone: () {
        // Let the next subscriber open a fresh listener.
        _sub = null;
        _hasLast = false;
        _last = null;
      },
    );
    controller.onCancel = () {
      _listeners.remove(controller);
      if (_listeners.isEmpty) {
        _sub?.cancel();
        _sub = null;
        _hasLast = false;
        _last = null;
      }
    };
  }, isBroadcast: true);
}

final Map<String, _SharedStream<dynamic>> _sharedStreams = {};

class FirestoreService {
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  /// Returns the same stream object for the same [key], so a widget can call
  /// this inside build() without opening a new Firestore listener each time.
  static Stream<T> shared<T>(String key, Stream<T> Function() open) {
    final existing = _sharedStreams[key];
    if (existing is _SharedStream<T>) return existing.stream;
    final created = _SharedStream<T>(open);
    _sharedStreams[key] = created;
    return created.stream;
  }

  // In-app notifications — a simple bell-icon inbox for each of the
  // three roles, separate from the floating chat and from SMS (which
  // stays simulated elsewhere in the app). recipientType is 'admin',
  // 'technician', or 'customer'; recipientId is the technicianDocId
  // or customer auth uid (null/unused for 'admin', since this app has
  // a single-admin-per-shop design — see adminSetup/lock).
  Future<void> createNotification({
    required String recipientType,
    String? recipientId,
    required String title,
    required String body,
    String? trackingId,
  }) async {
    await _db.collection('notifications').add({
      'recipientType': recipientType,
      'recipientId': recipientId,
      'title': title,
      'body': body,
      'trackingId': trackingId,
      'read': false,
      'timestamp': Timestamp.now(),
    });
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> streamNotifications({
    required String recipientType,
    String? recipientId,
  }) {
    Query<Map<String, dynamic>> q = _db
        .collection('notifications')
        .where('recipientType', isEqualTo: recipientType);
    if (recipientId != null) {
      q = q.where('recipientId', isEqualTo: recipientId);
    }
    return shared('notifications:$recipientType:${recipientId ?? ''}',
        () => q.snapshots());
  }

  Future<void> markNotificationRead(String notificationId) async {
    await _db
        .collection('notifications')
        .doc(notificationId)
        .update({'read': true});
  }

  Stream<QuerySnapshot> streamRepairRequests() {
    return shared<QuerySnapshot>(
        'repairRequests:all',
        () => _db
            .collection('repairRequests')
            .orderBy('createdAt', descending: true)
            .snapshots());
  }

  Future<DocumentSnapshot<Map<String, dynamic>>?> getRequestByTrackingId(
      String trackingId) async {
    final id = trackingId.trim().toUpperCase();
    if (id.isEmpty) return null;
    final direct = await _db.collection('repairRequests').doc(id).get();
    if (direct.exists) return direct;
    if (FirebaseAuth.instance.currentUser == null) return null;
    try {
      final legacy = await _db
          .collection('repairRequests')
          .where('trackingId', isEqualTo: id)
          .limit(1)
          .get();
      return legacy.docs.isEmpty ? null : legacy.docs.first;
    } catch (_) {
      return null; // not allowed to list: treat as not found
    }
  }

  // Live version of the lookup above: emits a list with 0 or 1 documents.
  Stream<List<DocumentSnapshot<Map<String, dynamic>>>>
      streamRequestByTrackingId(String trackingId) async* {
    final id = trackingId.trim().toUpperCase();
    if (id.isEmpty) {
      yield [];
      return;
    }
    final ref = _db.collection('repairRequests').doc(id);
    final first = await ref.get();
    if (first.exists) {
      yield* ref
          .snapshots()
          .map<List<DocumentSnapshot<Map<String, dynamic>>>>(
              (s) => s.exists ? [s] : []);
      return;
    }
    if (FirebaseAuth.instance.currentUser != null) {
      // Older request with a random document ID (owner / staff only).
      yield* _db
          .collection('repairRequests')
          .where('trackingId', isEqualTo: id)
          .limit(1)
          .snapshots()
          .map<List<DocumentSnapshot<Map<String, dynamic>>>>((q) => q.docs)
          .handleError((_) {});
      return;
    }
    yield [];
  }

  Future<void> updateRepairStatus({
    required String docId,
    required String trackingId,
    required String newStatus,
    required String note,
    String? partsSource,
    String? assignedTechnician,
    String? assignedTechnicianUid,
    DateTime? scheduledDate,
    DateTime? bringInDate, // On-Site: day/time the customer brings it in
    String? photoUrl,
    int? warrantyMonths,
    String? warrantyTerms,
    String? serviceMode, // 'shop' = On-Site (customer drops off), 'home' = Tech Visit
    String? reassignedFrom, // previous technician, when Admin reassigns
    bool assignedManually = false, // Admin overrode the queue's pick
  }) async {
    final historyEntry = <String, dynamic>{
      'status': newStatus,
      'note': note.trim(),
      'timestamp': Timestamp.now(),
    };
    if (partsSource != null) {
      historyEntry['partsSource'] = partsSource;
    }
    // Keeps the ticket transparent when a new technician takes over
    if (reassignedFrom != null) {
      historyEntry['reassignedFrom'] = reassignedFrom;
    }
    if (assignedTechnician != null) {
      historyEntry['technician'] = assignedTechnician;
    }
    // Audit flag: technician was chosen by Admin instead of the queue
    if (assignedManually) {
      historyEntry['assignedManually'] = true;
    }
    if (scheduledDate != null) {
      historyEntry['scheduledDate'] = Timestamp.fromDate(scheduledDate);
    }
    if (bringInDate != null) {
      historyEntry['bringInDate'] = Timestamp.fromDate(bringInDate);
    }
    if (photoUrl != null) {
      historyEntry['photoUrl'] = photoUrl;
    }

    final updateData = <String, dynamic>{
      'status': newStatus,
      'statusHistory': FieldValue.arrayUnion([historyEntry]),
      'updatedAt': FieldValue.serverTimestamp(),
    };
    if (serviceMode != null) {
      updateData['serviceMode'] = serviceMode;
    }
    if (assignedTechnician != null) {
      updateData['assignedTechnician'] = assignedTechnician;
    }
    if (assignedTechnicianUid != null) {
      updateData['assignedTechnicianUid'] = assignedTechnicianUid;
    }
    if (scheduledDate != null) {
      updateData['scheduledVisit'] = Timestamp.fromDate(scheduledDate);
    }
    // Separate from scheduledVisit so On-Site drop-offs do not show up in
    // the Tech Visit schedule screens.
    if (bringInDate != null) {
      updateData['bringInAt'] = Timestamp.fromDate(bringInDate);
    }

    DateTime? warrantyExpiresAt;
    if (newStatus == 'Completed') {
      updateData['qrData'] = 'repairtrack://track/$trackingId';
      updateData['qrGeneratedAt'] = FieldValue.serverTimestamp();

      if (warrantyMonths != null && warrantyMonths > 0) {
        final now = DateTime.now();
        // Clamp the day to the target month (Jan 31 + 1 month = Feb 28/29,
        // not Mar 2/3).
        final targetMonth = now.month + warrantyMonths;
        final lastDay = DateTime(now.year, targetMonth + 1, 0).day;
        final expiresAt = DateTime(
          now.year,
          targetMonth,
          now.day > lastDay ? lastDay : now.day,
        );
        warrantyExpiresAt = expiresAt;
        updateData['warrantyMonths'] = warrantyMonths;
        updateData['warrantyTerms'] = (warrantyTerms ?? '').trim();
        updateData['warrantyStartAt'] = Timestamp.now();
        updateData['warrantyExpiresAt'] = Timestamp.fromDate(expiresAt);
      }
    }

    await _db
        .collection('repairRequests')
        .doc(docId)
        .update(updateData)
        .timeout(const Duration(seconds: 15));

    // A finished repair is added to the appliance's repair history (the one
    // the QR sticker shows). Failures here never block completing the ticket.
    if (newStatus == 'Completed') {
      await ApplianceService().recordCompletedRepair(
        requestDocId: docId,
        warrantyExpiresAt: warrantyExpiresAt,
        warrantyMonths: warrantyMonths,
        warrantyTerms: warrantyTerms,
      );
    }

    // Any other status change: update the "current repair" shown on the QR page
    // (best-effort, never blocks the status change).
    if (newStatus != 'Completed' && newStatus != 'Declined') {
      await ApplianceService().syncCurrent(docId);
    }

    // A declined request is no longer the appliance's open repair.
    if (newStatus == 'Declined') {
      await ApplianceService().refreshActiveFor(docId);
    }
  }

  Stream<QuerySnapshot> streamTechnicians() {
    return shared<QuerySnapshot>('technicians:all',
        () => _db.collection('technicians').orderBy('name').snapshots());
  }

  // CLOCK IN / CLOCK OUT (technician's own duty button)
  // Sets the duty state on the technician doc and appends a row to
  // technicians/{id}/dutyLogs so Admin can monitor attendance.
  Future<void> clockInTechnician(String technicianDocId,
      {String method = 'button'}) async {
    final now = Timestamp.now();
    await _db.collection('technicians').doc(technicianDocId).set({
      'dutyStatus': AppConstants.dutyOnDuty,
      'dutySince': now,
    }, SetOptions(merge: true));
    await _addDutyLog(technicianDocId, 'clock_in', now, method);
  }

  Future<void> clockOutTechnician(String technicianDocId,
      {String method = 'button'}) async {
    final now = Timestamp.now();
    await _db.collection('technicians').doc(technicianDocId).set({
      'dutyStatus': AppConstants.dutyOffDuty,
      'dutyEndedAt': now,
    }, SetOptions(merge: true));
    await _addDutyLog(technicianDocId, 'clock_out', now, method);
  }

  Future<void> _addDutyLog(
      String technicianDocId, String type, Timestamp at, String method) async {
    try {
      await _db
          .collection('technicians')
          .doc(technicianDocId)
          .collection('dutyLogs')
          .add({'type': type, 'timestamp': at, 'method': method});
    } catch (_) {
      // Non-fatal: the duty state itself already saved.
    }
  }

  Stream<QuerySnapshot> streamDutyLogs(String technicianDocId,
      {int limit = 20}) {
    return shared<QuerySnapshot>(
        'dutyLogs:$technicianDocId:$limit',
        () => _db
            .collection('technicians')
            .doc(technicianDocId)
            .collection('dutyLogs')
            .orderBy('timestamp', descending: true)
            .limit(limit)
            .snapshots());
  }

  Future<void> moveTechniciansToQueueEnd({
    required List<String> currentOrderIds,
    required List<String> moveToEnd,
  }) async {
    final moving = <String>[];
    for (final id in moveToEnd) {
      if (!currentOrderIds.contains(id)) continue;
      moving.remove(id);
      moving.add(id);
    }
    if (moving.isEmpty) return;

    final newOrder = [
      ...currentOrderIds.where((id) => !moving.contains(id)),
      ...moving,
    ];

    final batch = _db.batch();
    for (var i = 0; i < newOrder.length; i++) {
      batch.set(
        _db.collection('technicians').doc(newOrder[i]),
        {'queuePosition': i},
        SetOptions(merge: true),
      );
    }
    await batch.commit();
  }

  Stream<QuerySnapshot> streamMyJobs(String technicianUid) {
    return shared<QuerySnapshot>(
        'myJobs:$technicianUid',
        () => _db
            .collection('repairRequests')
            .where('assignedTechnicianUid', isEqualTo: technicianUid)
            .snapshots());
  }

  Stream<DocumentSnapshot<Map<String, dynamic>>> streamChat(
      String technicianDocId) {
    return shared<DocumentSnapshot<Map<String, dynamic>>>(
        'chat:$technicianDocId',
        () => _db
            .collection('technicianChats')
            .doc(technicianDocId)
            .snapshots());
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> streamAllChats() {
    return shared<QuerySnapshot<Map<String, dynamic>>>(
        'chats:all', () => _db.collection('technicianChats').snapshots());
  }

  Future<void> markChatRead({
    required String technicianDocId,
    required String reader, // 'admin' or 'technician'
  }) async {
    await _db.collection('technicianChats').doc(technicianDocId).set({
      reader == 'admin' ? 'adminLastRead' : 'technicianLastRead':
          Timestamp.now(),
    }, SetOptions(merge: true));
  }

  Future<void> sendChatMessage({
    required String technicianDocId,
    required String author, // 'admin' or 'technician'
    required String authorName,
    required String text,
  }) async {
    await _db.collection('technicianChats').doc(technicianDocId).set({
      'messages': FieldValue.arrayUnion([
        {
          'author': author,
          'authorName': authorName,
          'text': text,
          'timestamp': Timestamp.now(),
        }
      ]),
    }, SetOptions(merge: true));
  }


  Future<void> updateTechnicianPresence(String technicianDocId) async {
    await _db.collection('technicians').doc(technicianDocId).set({
      'lastSeen': Timestamp.now(),
    }, SetOptions(merge: true));
  }

  Future<void> openPartsDecision({
    required String docId,
    required String partDetails,
  }) async {
    final deadline = DateTime.now().add(AppConstants.partsDecisionWindow);
    await _db.collection('repairRequests').doc(docId).update({
      'partsDecisionStatus': AppConstants.partsDecisionAwaitingCustomer,
      'partsDecisionDeadline': Timestamp.fromDate(deadline),
      'partsDecisionDetails': partDetails.trim(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> submitPartsDecision({
    required String docId,
    required String partsSource,
  }) async {
    await _db.collection('repairRequests').doc(docId).update({
      'partsSource': partsSource,
      'partsDecisionStatus': AppConstants.partsDecisionDecided,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> applyExpiredPartsDecisionDefaults() async {
   try {
    final now = DateTime.now();
    // One equality filter only (no composite index needed); the deadline is
    // compared here instead of in the query.
    final waiting = await _db
        .collection('repairRequests')
        .where('partsDecisionStatus',
            isEqualTo: AppConstants.partsDecisionAwaitingCustomer)
        .get();
    final expiredDocs = waiting.docs.where((d) {
      final deadline = d.data()['partsDecisionDeadline'];
      return deadline is Timestamp && deadline.toDate().isBefore(now);
    }).toList();

    if (expiredDocs.isEmpty) return;

    final batch = _db.batch();
    for (final doc in expiredDocs) {
      batch.update(doc.reference, {
        'partsSource': AppConstants.partsSourceShop,
        'partsDecisionStatus': AppConstants.partsDecisionDecided,
        'partsDecisionDefaulted': true,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
   } catch (e) {
    // Runs in the background when Admin opens Requests; never crash the screen.
    debugPrint('applyExpiredPartsDecisionDefaults failed: $e');
   }
  }
}
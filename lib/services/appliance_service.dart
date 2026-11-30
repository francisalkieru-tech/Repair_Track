import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show debugPrint;

/// Permanent identity of a physical appliance.
///
/// The tracking ID stays per request. The appliance ID (APL-XXXXXX) stays the
/// same for the life of the appliance, so one QR sticker can show every repair
/// done on it.
///
/// appliances/{applianceId}:
///   customerId, applianceType, brand, applianceModel, createdAt,
///   repairCount, hasActiveRepair (true while a repair is open),
///   history: [{entryId, problem, startedAt, completedAt,
///              warrantyMonths, warrantyExpiresAt}]
///
/// The history is embedded in the document (like statusHistory on requests)
/// so the QR page can read it with a single get.
///
/// The QR page needs the app to open, and shows the full service record of
/// each repair (customer, technician, parts, notes). So the appliance keeps
/// the `trackingId` of its open repair (inside `currentRepair`) and of each
/// history entry; the page uses it to read the request live, so progress
/// and technician notes are always current.
class ApplianceService {
  /// Why the last history/sync write failed (null when it worked). Admin
  /// screens show it, so a problem here is never silent.
  static String? lastError;

  final FirebaseFirestore _db = FirebaseFirestore.instance;

  static const String idPrefix = 'APL-';
  // No 0/O/1/I so the ID is easy to read and type.
  static const String _chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  // QR sticker link. Uses the app's own repairtrack:// scheme (same idea as
  // the old repairtrack://track/<id> sticker), so scanning it opens the
  // installed RepairTrack app directly instead of a website.
  // Make sure AndroidManifest.xml has an intent-filter for scheme
  // "repairtrack" WITHOUT a restrictive android:host (or with host
  // "appliance" added next to "track").
  static const String _appScheme = 'repairtrack';

  // Web fallback (only for a person without the app). Not used in the QR.
  static const String _webBase = 'https://repair-track-6dfw.onrender.com';

  static String qrLink(String applianceId) =>
      '$_appScheme://appliance/$applianceId';

  static String webLink(String applianceId) =>
      '$_webBase/appliance/$applianceId';

  static bool looksLikeApplianceId(String input) =>
      input.trim().toUpperCase().startsWith(idPrefix);

  static String randomId() {
    final rnd = Random.secure();
    final code =
        List.generate(6, (_) => _chars[rnd.nextInt(_chars.length)]).join();
    return '$idPrefix$code';
  }

  // Random id for one history entry (not derived from the tracking ID).
  static String newEntryId() {
    final rnd = Random.secure();
    return List.generate(12, (_) => _chars[rnd.nextInt(_chars.length)]).join();
  }

  /// Random ID that is not used yet (checked against Firestore).
  Future<String> newUniqueId() async {
    for (var i = 0; i < 6; i++) {
      final id = randomId();
      final snap = await _db
          .collection('appliances')
          .doc(id)
          .get()
          .timeout(const Duration(seconds: 10));
      if (!snap.exists) return id;
    }
    throw StateError('Could not create a unique appliance ID.');
  }

  DocumentReference<Map<String, dynamic>> ref(String applianceId) =>
      _db.collection('appliances').doc(applianceId);

  Stream<DocumentSnapshot<Map<String, dynamic>>> streamAppliance(
          String applianceId) =>
      ref(applianceId.trim().toUpperCase()).snapshots();

  /// The signed-in customer's appliances, newest first.
  Future<List<QueryDocumentSnapshot<Map<String, dynamic>>>> myAppliances(
      String customerId) async {
    final snap = await _db
        .collection('appliances')
        .where('customerId', isEqualTo: customerId)
        .get()
        .timeout(const Duration(seconds: 10));
    final docs = snap.docs.toList()
      ..sort((a, b) {
        final at = a.data()['createdAt'];
        final bt = b.data()['createdAt'];
        if (at is Timestamp && bt is Timestamp) return bt.compareTo(at);
        return 0;
      });
    return docs;
  }

  /// Summary of the repair in progress, shown on the QR page: status, the
  /// problem, when it last changed and the tracking ID (the page uses it to
  /// show the full, live record of that repair).
  static Map<String, dynamic> currentFor({
    required String status,
    required String problem,
    String? trackingId,
    List<String>? openIds,
  }) {
    final p = problem.trim();
    final t = (trackingId ?? '').trim();
    return {
      'status': status,
      'problem': p.length > 300 ? p.substring(0, 300) : p,
      'updatedAt': Timestamp.now(),
      if (t.isNotEmpty) 'trackingId': t,
      // Every repair of this appliance that is still open. An appliance can
      // have more than one at the same time, and the QR page shows them all.
      if (openIds != null && openIds.isNotEmpty) 'openIds': openIds,
    };
  }

  // Open (not Completed / Declined) requests, newest first.
  static List<QueryDocumentSnapshot<Map<String, dynamic>>> _openSorted(
      Iterable<QueryDocumentSnapshot<Map<String, dynamic>>> docs) {
    final open = docs.where((d) {
      final s = d.data()['status'];
      return s != 'Completed' && s != 'Declined';
    }).toList()
      ..sort((a, b) {
        final at = a.data()['createdAt'];
        final bt = b.data()['createdAt'];
        if (at is Timestamp && bt is Timestamp) return bt.compareTo(at);
        return 0;
      });
    return open;
  }

  // The `currentRepair` map for a list of open requests (newest first).
  static Map<String, dynamic> _currentFromOpen(
      List<QueryDocumentSnapshot<Map<String, dynamic>>> open) {
    final d = open.first.data();
    return currentFor(
      status: (d['status'] as String?) ?? '',
      problem: (d['problemDescription'] as String?) ?? '',
      trackingId: trackingOf(open.first.id, d),
      openIds: [for (final o in open) trackingOf(o.id, o.data())],
    );
  }

  // The tracking ID of a request document (new requests use it as the
  // document ID; older ones keep it in a field).
  static String trackingOf(String docId, Map<String, dynamic>? data) {
    final t = ((data?['trackingId'] as String?) ?? '').trim();
    return t.isNotEmpty ? t : docId;
  }

  /// Data for a brand-new appliance document.
  static Map<String, dynamic> newApplianceData({
    required String customerId,
    required String applianceType,
    String? brand,
    String? model,
    bool hasActiveRepair = false,
    Map<String, dynamic>? currentRepair,
  }) {
    return {
      'customerId': customerId,
      'applianceType': applianceType,
      if (brand != null && brand.trim().isNotEmpty) 'brand': brand.trim(),
      if (model != null && model.trim().isNotEmpty)
        'applianceModel': model.trim(),
      'createdAt': FieldValue.serverTimestamp(),
      'repairCount': 0,
      'history': <Map<String, dynamic>>[],
      'hasActiveRepair': hasActiveRepair,
      if (currentRepair != null) 'currentRepair': currentRepair,
    };
  }

  /// Returns the appliance ID of a request. Older requests (made before
  /// appliance IDs existed) get a new appliance created from their own
  /// details, and the request is linked to it. Used when Admin opens the QR
  /// sticker or completes a repair.
  Future<String> ensureForRequest(String requestDocId) async {
    final reqRef = _db.collection('repairRequests').doc(requestDocId);
    final reqSnap = await reqRef.get().timeout(const Duration(seconds: 10));
    final data = reqSnap.data();
    if (data == null) throw StateError('Request not found.');

    final existing = (data['applianceId'] as String?)?.trim() ?? '';
    if (existing.isNotEmpty) {
      // Make sure the appliance document exists too.
      final appSnap = await ref(existing).get();
      if (appSnap.exists) return existing;
    }

    final id = existing.isNotEmpty ? existing : await newUniqueId();
    final status = (data['status'] as String?) ?? '';
    await ref(id).set(newApplianceData(
      customerId: (data['customerId'] as String?) ?? '',
      applianceType: (data['applianceType'] as String?) ?? 'Appliance',
      brand: data['brand'] as String?,
      model: data['applianceModel'] as String?,
      hasActiveRepair: !(status == 'Completed' || status == 'Declined'),
      currentRepair: (status == 'Completed' || status == 'Declined')
          ? null
          : currentFor(
              status: status,
              problem: (data['problemDescription'] as String?) ?? '',
              trackingId: trackingOf(requestDocId, data)),
    ));
    await reqRef.update({'applianceId': id});
    return id;
  }

  /// Used when Admin opens the QR. Makes sure the appliance exists and, if the
  /// request is already Completed (for example it was finished before
  /// appliance history existed), that its repair is in the history, so the QR
  /// page is never empty for a repair that is done. Safe to repeat.
  Future<String> syncHistoryForRequest(String requestDocId) async {
    final applianceId = await ensureForRequest(requestDocId);
    final reqSnap =
        await _db.collection('repairRequests').doc(requestDocId).get();
    final data = reqSnap.data();
    if (data != null &&
        data['status'] != 'Completed' &&
        data['status'] != 'Declined') {
      // Open repair: refresh what the QR page shows (and the tracking ID it
      // needs to show the live record).
      await _refreshActive(applianceId);
    }
    if (data != null && data['status'] == 'Completed') {
      final expires = data['warrantyExpiresAt'];
      final months = data['warrantyMonths'];
      await recordCompletedRepair(
        requestDocId: requestDocId,
        completedAt: _completedAt(data),
        warrantyExpiresAt: expires is Timestamp ? expires.toDate() : null,
        warrantyMonths: months is num ? months.toInt() : null,
        warrantyTerms: data['warrantyTerms'] as String?,
      );
    }
    return applianceId;
  }

  /// Copies the request's current status to the appliance so the QR page can
  /// show the latest update (Pending, Accepted, In Process...). Called after
  /// every status change. Completed/Declined are handled by [_refreshActive].
  /// Best-effort: never blocks the status change.
  Future<void> syncCurrent(String requestDocId) async {
    try {
      final reqSnap =
          await _db.collection('repairRequests').doc(requestDocId).get();
      final data = reqSnap.data();
      if (data == null) return;
      final id = ((data['applianceId'] as String?) ?? '').trim();
      final status = (data['status'] as String?) ?? '';
      if (id.isEmpty || status == 'Completed' || status == 'Declined') return;

      // Rebuilt from ALL open repairs of this appliance, so changing one
      // request no longer hides the others (or shows the wrong one).
      final snap = await _db
          .collection('repairRequests')
          .where('applianceId', isEqualTo: id)
          .get();
      final open = _openSorted(snap.docs);
      if (open.isEmpty) return;
      await ref(id).update({'currentRepair': _currentFromOpen(open)});
    } catch (e) {
      debugPrint('syncCurrent failed: $e');
    }
  }

  Future<void> refreshActiveFor(String requestDocId) async {
    try {
      final reqSnap =
          await _db.collection('repairRequests').doc(requestDocId).get();
      final id = ((reqSnap.data()?['applianceId'] as String?) ?? '').trim();
      if (id.isNotEmpty) await _refreshActive(id);
    } catch (e) {
      debugPrint('refreshActiveFor failed: $e');
    }
  }

  Future<void> _refreshActive(String applianceId) async {
    final snap = await _db
        .collection('repairRequests')
        .where('applianceId', isEqualTo: applianceId)
        .get();
    final open = _openSorted(snap.docs);

    final update = <String, dynamic>{
      'hasActiveRepair': open.isNotEmpty,
      // Older records stored the open tracking ID here; remove it.
      'activeTrackingId': FieldValue.delete(),
    };
    if (open.isNotEmpty) {
      update['currentRepair'] = _currentFromOpen(open);
    } else {
      update['currentRepair'] = FieldValue.delete();
    }
    await ref(applianceId).update(update);
  }

  /// Adds a finished repair to the appliance history. Called by Admin when a
  /// ticket becomes Completed. Safe to call twice: the same request keeps the
  /// same entry id, so it replaces its own entry instead of being added again.
  ///
  /// If the customer linked older repairs that were made before appliance
  /// IDs existed (`previousTrackingIds` on the request), those old completed
  /// repairs are added to the same history and linked to this appliance.
  Future<bool> recordCompletedRepair({
    required String requestDocId,
    DateTime? warrantyExpiresAt,
    int? warrantyMonths,
    String? warrantyTerms,
    DateTime? completedAt, // defaults to now (the moment Admin completes it)
  }) async {
    lastError = null;
    try {
      final applianceId = await ensureForRequest(requestDocId);
      final reqRef = _db.collection('repairRequests').doc(requestDocId);
      final reqSnap = await reqRef.get();
      final data = reqSnap.data() ?? <String, dynamic>{};

      // The request remembers its (random) history entry id.
      var entryId = ((data['historyEntryId'] as String?) ?? '').trim();
      if (entryId.isEmpty) {
        entryId = newEntryId();
        await reqRef.update({'historyEntryId': entryId});
      }

      final entries = <Map<String, dynamic>>[
        _entry(entryId, data, completedAt ?? DateTime.now(), warrantyExpiresAt,
            warrantyMonths,
            warrantyTerms: warrantyTerms,
            trackingId: trackingOf(requestDocId, data)),
      ];
      // Tracking IDs that older (pre-privacy) entries may still carry.
      final legacyIds = <String>{requestDocId};

      // Older repairs of the same appliance (no appliance record back then).
      // `previousTrackingIds` is the list the request form saves;
      // `previousTrackingId` is the older single-value field.
      final prevIds = <String>{
        ...((data['previousTrackingIds'] as List?)?.whereType<String>() ??
            const <String>[]),
        if (((data['previousTrackingId'] as String?) ?? '').trim().isNotEmpty)
          (data['previousTrackingId'] as String).trim(),
      }..remove(requestDocId);
      for (final prevId in prevIds) {
        final prevSnap =
            await _db.collection('repairRequests').doc(prevId).get();
        final prev = prevSnap.data();
        if (prev != null &&
            prev['status'] == 'Completed' &&
            ((prev['applianceId'] as String?) ?? '').trim().isEmpty) {
          var prevEntryId = ((prev['historyEntryId'] as String?) ?? '').trim();
          if (prevEntryId.isEmpty) prevEntryId = newEntryId();
          final expires = prev['warrantyExpiresAt'];
          final months = prev['warrantyMonths'];
          entries.add(_entry(
            prevEntryId,
            prev,
            _completedAt(prev),
            expires is Timestamp ? expires.toDate() : null,
            months is num ? months.toInt() : null,
            warrantyTerms: prev['warrantyTerms'] as String?,
            trackingId: trackingOf(prevId, prev),
          ));
          legacyIds.add(prevId);
          await prevSnap.reference.update({
            'applianceId': applianceId,
            'historyEntryId': prevEntryId,
          });
        }
      }

      final appRef = ref(applianceId);
      await _db.runTransaction((tx) async {
        final snap = await tx.get(appRef);
        final current = (snap.data()?['history'] as List?)
                ?.whereType<Map>()
                .map((m) => Map<String, dynamic>.from(m))
                .toList() ??
            <Map<String, dynamic>>[];

        // Drop the entries that are being re-added (same request) so a
        // repair is never listed twice.
        current.removeWhere((h) =>
            legacyIds.contains(h['trackingId']) ||
            entries.any((e) => e['entryId'] == h['entryId']));
        for (final h in current) {
          if (((h['entryId'] as String?) ?? '').isEmpty) {
            h['entryId'] = newEntryId();
          }
        }
        current.addAll(entries);

        tx.update(appRef, {
          'history': current,
          'repairCount': current.length,
          'updatedAt': FieldValue.serverTimestamp(),
          'activeTrackingId': FieldValue.delete(), // older builds stored it
        });
      });

      await _refreshActive(applianceId);
      return true;
    } catch (e) {
      // Never block completing a repair because the history write failed, but
      // remember why so Admin is told (see lastError).
      debugPrint('recordCompletedRepair failed: $e');
      lastError = e.toString();
      return false;
    }
  }

  // One history entry (problem, started, completed, warranty). It carries a
  // random entry id and NOT the tracking ID (the appliance record is public).
  Map<String, dynamic> _entry(
    String entryId,
    Map<String, dynamic> data,
    DateTime completedAt,
    DateTime? warrantyExpiresAt,
    int? warrantyMonths, {
    String? warrantyTerms,
    String? trackingId,
  }) {
    // What the warranty covers (the shop's policy text). No customer details.
    final terms = (warrantyTerms ?? '').trim();
    return {
      'entryId': entryId,
      // Lets the QR page open the full record of this repair.
      if ((trackingId ?? '').trim().isNotEmpty) 'trackingId': trackingId!.trim(),
      if (terms.isNotEmpty)
        'warrantyTerms': terms.length > 500 ? terms.substring(0, 500) : terms,
      'problem': (data['problemDescription'] as String?) ?? '',
      'startedAt': Timestamp.fromDate(_startedAt(data)),
      'completedAt': Timestamp.fromDate(completedAt),
      if (warrantyMonths != null && warrantyMonths > 0)
        'warrantyMonths': warrantyMonths,
      if (warrantyExpiresAt != null)
        'warrantyExpiresAt': Timestamp.fromDate(warrantyExpiresAt),
    };
  }

  /// When a finished request was completed: its "Completed" history entry,
  /// else its last update, else now.
  DateTime _completedAt(Map<String, dynamic> data) {
    DateTime? best;
    final history = data['statusHistory'];
    if (history is List) {
      for (final h in history) {
        if (h is Map && h['status'] == 'Completed' && h['timestamp'] is Timestamp) {
          final t = (h['timestamp'] as Timestamp).toDate();
          if (best == null || t.isAfter(best)) best = t;
        }
      }
    }
    if (best != null) return best;
    final updated = data['updatedAt'];
    return updated is Timestamp ? updated.toDate() : DateTime.now();
  }

  /// When the repair started: first "In Process" in the status history,
  /// else the first Tech Visit / On-Site step, else when it was requested.
  DateTime _startedAt(Map<String, dynamic> data) {
    DateTime? firstOf(Set<String> statuses) {
      final history = data['statusHistory'];
      if (history is! List) return null;
      DateTime? best;
      for (final h in history) {
        if (h is! Map) continue;
        final status = h['status'];
        final ts = h['timestamp'];
        if (status is String && statuses.contains(status) && ts is Timestamp) {
          final t = ts.toDate();
          if (best == null || t.isBefore(best)) best = t;
        }
      }
      return best;
    }

    return firstOf({'In Process'}) ??
        firstOf({'Tech Visit', 'On-Site', 'In Home', 'In Shop'}) ??
        (data['createdAt'] is Timestamp
            ? (data['createdAt'] as Timestamp).toDate()
            : DateTime.now());
  }
}
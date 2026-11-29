import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import '../utils/constants.dart';
import '../utils/shop_schedule.dart';
import 'firestore_service.dart';

const String _kTrackBaseUrl = 'https://repair-tracker-app-e9ace.web.app/track';
String _trackLink(String trackingId) => '$_kTrackBaseUrl/$trackingId';

class SmsService {
  /// Short, human-readable reason the LAST SMS was not sent (null when it was
  /// sent, or when SMS is not configured). Admin screens show it so a failed
  /// SMS is never silent (e.g. when the SMS credits run out).
  static String? lastFailure;

  // reason -> when the Admin was last alerted (one alert per reason / 30 min)
  static final Map<String, DateTime> _lastAlert = {};

  static const String _workerUrl = String.fromEnvironment(
    'SMS_WORKER_URL',
    defaultValue: 'https://sms-proxy.francisalkieru.workers.dev/',
  );

  bool get _isConfigured =>
      _workerUrl.startsWith('https://') && !_workerUrl.contains('PASTE_');

  // 09171234567 / +639171234567 / 639171234567 -> 639171234567
  String _normalizePh(String raw) {
    var n = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (n.startsWith('09') && n.length == 11) n = '63${n.substring(1)}';
    if (n.startsWith('9') && n.length == 10) n = '63$n';
    return n;
  }

  /// Sends one SMS via PhilSMS. Never throws: SMS is best-effort and
  /// must not block saving a status. Returns true if PhilSMS accepted it.
  /// When it fails, [lastFailure] says why.
  Future<bool> _send({
    required String to,
    required String message,
    required String label,
  }) async {
    lastFailure = null;
    final number = _normalizePh(to);
    if (number.isEmpty) {
      debugPrint('[SMS SKIPPED] $label: no phone number');
      lastFailure = 'The customer\'s phone number is missing or invalid.';
      return false;
    }
    if (!_isConfigured) {
      debugPrint('[SMS SIMULATED] $label');
      return false;
    }
    try {
      // The Worker only accepts logged-in users, so send the Firebase token.
      // Timeout so a bad network can't hang here before the HTTP call.
      final idToken = await FirebaseAuth.instance.currentUser
          ?.getIdToken()
          .timeout(const Duration(seconds: 8));
      if (idToken == null) {
        debugPrint('[SMS SKIPPED] $label: not logged in');
        lastFailure = 'You are signed out. Please sign in again.';
        return false;
      }
      final res = await http
          .post(
            Uri.parse(_workerUrl),
            headers: {
              'Authorization': 'Bearer $idToken',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'recipient': number,
              'message': message,
            }),
          )
          .timeout(const Duration(seconds: 15));
      final text = utf8.decode(res.bodyBytes);
      final ok = res.statusCode >= 200 &&
          res.statusCode < 300 &&
          !text.contains('"status":"error"');
      debugPrint('[SMS ${ok ? 'SENT' : 'FAILED ${res.statusCode}'}] $label '
          '${ok ? '' : text}');
      if (!ok) {
        final reason = _reasonFor(res.statusCode, text);
        lastFailure = reason;
        // A problem the shop can fix (credits, login): tell the Admin.
        unawaited(_alertAdmin(reason, label));
      }
      return ok;
    } on TimeoutException {
      // Weak or no internet: not the shop's fault, so no Admin alert.
      debugPrint('[SMS TIMEOUT] $label');
      lastFailure = 'No internet, or the SMS service did not answer in time.';
      return false;
    } catch (e) {
      debugPrint('[SMS ERROR] $label: $e');
      lastFailure = 'No internet, or the SMS service could not be reached.';
      return false;
    }
  }

  // Turns the Worker / PhilSMS answer into a plain-language reason.
  static String _reasonFor(int status, String body) {
    final t = body.toLowerCase();
    if (status == 402 ||
        t.contains('balance') ||
        t.contains('credit') ||
        t.contains('insufficient') ||
        t.contains('funds') ||
        t.contains('quota')) {
      return 'Out of SMS credits. Please top up your SMS account.';
    }
    if (status == 401 || status == 403) {
      return 'The SMS service refused the request (login or permission problem).';
    }
    if (status == 429) {
      return 'Too many SMS were sent in a short time. Please try again later.';
    }
    return 'The SMS service returned an error ($status).';
  }

  // In-app alert for the Admin (bell icon). At most one per reason every
  // 30 minutes on this device, so a long outage does not flood the inbox.
  Future<void> _alertAdmin(String reason, String label) async {
    final last = _lastAlert[reason];
    if (last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 30)) {
      return;
    }
    _lastAlert[reason] = DateTime.now();
    try {
      await FirestoreService()
          .createNotification(
            recipientType: 'admin',
            title: 'SMS not sent',
            body: '$reason ($label)',
          )
          .timeout(const Duration(seconds: 10));
    } catch (_) {
      // Best-effort only.
    }
  }

  // Sent to the CUSTOMER right after they submit a new repair request,
  // with their tracking ID.
  Future<bool> sendRequestReceivedSms({
    required String shopName,
    required String contactNumber,
    required String trackingId,
    required String applianceType,
  }) async {
    return _send(
      to: contactNumber,
      message: 'Hello $shopName! We have received your repair request for your '
          '$applianceType. Your tracking ID is $trackingId. '
          'You can track it here: ${_trackLink(trackingId)}',
      label: 'Request Received (to customer)',
    );
  }

  Future<bool> sendStatusUpdateSms({
    required String shopName, 
    required String contactNumber,
    required String trackingId,
    required String applianceType,
    required String newStatus,
    String? note,
    String? technician,
    DateTime? scheduledDate,
    DateTime? bringInDate, // On-Site: when the customer should bring it in
    String? serviceMode, // 'shop' = On-Site, 'home' = Tech Visit (Accepted text)
  }) async {
    final message = _buildMessage(
      shopName: shopName,
      trackingId: trackingId,
      applianceType: applianceType,
      newStatus: newStatus,
      note: note,
      technician: technician,
      scheduledDate: scheduledDate,
      bringInDate: bringInDate,
      serviceMode: serviceMode,
    );

    return _send(
      to: contactNumber,
      message: message,
      label: 'Status Update Notification',
    );
  }

  // Notifies the SHOP (not the customer) that a customer has just
  // resolved a pending parts-sourcing decision. Sent to the shop's
  // own contactNumber from shopSettings/config — there is currently
  // no separate "admin phone" field, so the shop's listed contact
  // number doubles as the notification target. Simulated the same
  // way as sendStatusUpdateSms above (no real SMS provider wired up
  // yet — API key is still a placeholder).
  Future<bool> sendPartsDecisionAlertToShop({
    required String shopContactNumber,
    required String trackingId,
    required String applianceType,
    required String partsSource,
    String? customerName,
  }) async {
    final who = (customerName != null && customerName.trim().isNotEmpty)
        ? customerName.trim()
        : 'A customer';
    final message = partsSource == 'Customer Supplied'
        ? '$who will supply their own part for $applianceType '
            '(ID: $trackingId). Follow up on when they will bring it in, '
            'then move the job to "In Process" once it arrives.'
        : '$who agreed that the shop will supply the part for '
            '$applianceType (ID: $trackingId). Source the part and move '
            'the job to "In Process" once it is ready.';

    return _send(
      to: shopContactNumber,
      message: message,
      label: 'Parts Decision Notification (to shop)',
    );
  }

  // Notifies the TECHNICIAN that a job has just been assigned to
  // them — sent right after Admin accepts a request and picks a
  // technician in the same step (_ReviewRequestSheet._decide()).
  // Simulated the same way as the other methods here — no real SMS
  // provider wired up yet (API key is still a placeholder), and there
  // is no push-notification infrastructure (no FCM setup) in this
  // app, so this is the closest equivalent available: a message the
  // technician would see if Semaphore were actually connected.
  Future<bool> sendJobAssignedSms({
    required String technicianPhoneNumber,
    required String technicianName,
    required String trackingId,
    required String applianceType,
    String? scheduledNote,
  }) async {
    if (technicianPhoneNumber.trim().isEmpty) {
      // No phone number on file for this technician (e.g. added via
      // the quick "Add New Technician" dialog, which doesn't collect
      // one) — nothing to send to, so skip rather than fail.
      debugPrint('[SMS SKIPPED] Job Assigned: no phone number on file '
          'for $technicianName');
      lastFailure = null; // not a failure worth warning about
      return false;
    }

    final buffer = StringBuffer(
      'Hi $technicianName, you have a new job: '
      '$applianceType (ID: $trackingId).',
    );
    if (scheduledNote != null && scheduledNote.isNotEmpty) {
      buffer.write(' $scheduledNote');
    }
    buffer.write(' Open the app for the details.');

    return _send(
      to: technicianPhoneNumber,
      message: buffer.toString(),
      label: 'Job Assigned Notification (to technician)',
    );
  }

  // Notifies the CUSTOMER that Admin opened the 24-hour "who supplies
  // the part" window. This is the one that matters most: without it
  // the customer only finds out by opening the app.
  Future<bool> sendPartsDecisionRequestSms({
    required String shopName,
    required String contactNumber,
    required String trackingId,
    required String applianceType,
    required String partDetails,
  }) async {
    return _send(
      to: contactNumber,
      message: '$shopName: Your $applianceType (ID: $trackingId) needs '
          '${partDetails.trim()}. Please open the app within 24 hours and '
          'choose who will supply the part: the shop or you. If we do not '
          'hear from you, the shop will supply it. '
          'Track: ${_trackLink(trackingId)}',
      label: 'Parts Decision Request (to customer)',
    );
  }

  String _buildMessage({
    required String shopName,
    required String trackingId,
    required String applianceType,
    required String newStatus,
    String? note,
    String? technician,
    DateTime? scheduledDate,
    DateTime? bringInDate,
    String? serviceMode,
  }) {
    final buffer = StringBuffer();
    final hasTechnician = technician != null && technician.trim().isNotEmpty;
    final cleanNote = (note ?? '').trim();
    var noteUsed = false; // true when the note is already part of the text

    // Old 'In Home' / 'In Shop' values are treated as the new statuses.
    switch (AppConstants.normalizeStatus(newStatus)) {
      case 'Accepted':
        // Step 1 only: the request is accepted. The schedule (On-Site or
        // Tech Visit, day, time, technician) is texted in a second message.
        buffer.write(
          '$shopName: Good day! Your repair request (ID: $trackingId) for '
          'your $applianceType has been accepted. We will text you the '
          'schedule soon.',
        );
        break;

      case 'Tech Visit':
        buffer.write('$shopName: Good day! ');
        buffer.write(hasTechnician
            ? 'Technician $technician '
            : 'Our technician ');
        if (scheduledDate != null) {
          buffer.write(
            'will make a Tech Visit to your address on ${_formatSchedule(scheduledDate)} to '
            'repair your $applianceType. Please make sure someone is '
            'available at that time.',
          );
        } else {
          buffer.write('will make a Tech Visit to your address to repair your $applianceType.');
        }
        buffer.write(' (ID: $trackingId)');
        break;

      case 'On-Site':
        // On-Site now means "scheduled to bring the appliance to the shop".
        if (bringInDate != null) {
          buffer.write(
            '$shopName: Please bring your $applianceType (ID: $trackingId) '
            'to the shop on ${ShopSchedule.bringInLabel(bringInDate)} '
            '(On-Site).',
          );
          if (hasTechnician) {
            buffer.write(' Technician $technician will assist you.');
          }
        } else {
          buffer.write(
            '$shopName: Your $applianceType (ID: $trackingId) will be '
            'repaired on-site at the shop.',
          );
          if (hasTechnician) {
            buffer.write(' Technician $technician will assist you.');
          }
        }
        break;

      case 'In Process':
        buffer.write(
          '$shopName: We have started repairing your $applianceType '
          '(ID: $trackingId).',
        );
        break;

      case 'Queued':
        buffer.write(
          '$shopName: Your $applianceType (ID: $trackingId) is in the '
          'queue. We will start on it as soon as possible.',
        );
        break;

      case 'Waiting for Parts':
        // The note is the part that is needed.
        final part = cleanNote.isNotEmpty ? cleanNote : 'a replacement part';
        buffer.write(
          '$shopName: Your $applianceType (ID: $trackingId) needs $part to '
          'continue the repair. Please open the app within 24 hours and '
          'choose who will supply the part: the shop or you. If we do not '
          'hear from you, the shop will supply it.',
        );
        noteUsed = true;
        break;

      case 'Completed':
        buffer.write(
          '$shopName: Good news! The repair of your $applianceType '
          '(ID: $trackingId) is complete and ready for pickup. '
          'Thank you for trusting $shopName!',
        );
        break;

      case 'Declined':
        buffer.write(
          '$shopName: We\'re sorry, we are unable to accept your repair '
          'request (ID: $trackingId) for your $applianceType.',
        );
        break;

      default:
        buffer.write(
          '$shopName: Update on your $applianceType (ID: $trackingId): '
          '"$newStatus".',
        );
    }

    if (!noteUsed && cleanNote.isNotEmpty) {
      buffer.write(' Note: $cleanNote.');
    }

    buffer.write(' Track: ${_trackLink(trackingId)}');
    return buffer.toString();
  }

  String _formatSchedule(DateTime dt) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final hour = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final minute = dt.minute.toString().padLeft(2, '0');
    final period = dt.hour >= 12 ? 'PM' : 'AM';
    return '${months[dt.month - 1]} ${dt.day} at $hour:$minute $period';
  }
}
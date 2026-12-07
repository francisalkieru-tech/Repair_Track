import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:app_links/app_links.dart';
import 'firebase_options.dart';
import 'screens/auth/auth_gate.dart';
import 'screens/tracking/tracking_screen.dart';
import 'screens/tracking/service_history_screen.dart';
import 'screens/tracking/appliance_history_screen.dart';
import 'services/firestore_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  // Let Firebase finish loading the saved login first, so the app does not
  // open the login page for someone who is still signed in. It waits at most
  // a few seconds and never blocks the app from starting.
  try {
    await FirebaseAuth.instance
        .authStateChanges()
        .first
        .timeout(const Duration(seconds: 4));
  } catch (_) {}

  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  late final AppLinks _appLinks;

  @override
  void initState() {
    super.initState();
    _initDeepLinks();
  }

  void _initDeepLinks() async {
    _appLinks = AppLinks();

    _appLinks.uriLinkStream.listen((uri) {
      _handleLink(uri);
    });

    final initialUri = await _appLinks.getInitialLink();
    if (initialUri != null) {
      _handleLink(initialUri);
    }
  }

  Future<void> _handleLink(Uri uri) async {
    // Appliance QR sticker: repairtrack://appliance/APL-XXXXXX
    // (or https://repairtrack.app/appliance/APL-XXXXXX). Opens the
    // appliance's repair history instead of a single request.
    String? applianceId;
    if (uri.scheme == 'repairtrack' && uri.host == 'appliance') {
      applianceId = uri.path.replaceAll('/', '').toUpperCase();
    } else if (uri.pathSegments.length >= 2 &&
        uri.pathSegments[0] == 'appliance') {
      applianceId = uri.pathSegments[1].toUpperCase();
    }
    if (applianceId != null && applianceId.isNotEmpty) {
      _pushScreen(ApplianceHistoryScreen(applianceId: applianceId));
      return;
    }

    String? trackingId;

    // Format A: repairtrack://track/TRACKINGID
    if (uri.scheme == 'repairtrack' && uri.host == 'track') {
      trackingId = uri.path.replaceAll('/', '').toUpperCase();
    }
    // Format B: https://repairtrack.app/track/TRACKINGID
    else {
      final segments = uri.pathSegments;
      if (segments.length >= 2 && segments[0] == 'track') {
        trackingId = segments[1].toUpperCase();
      }
    }

    if (trackingId == null || trackingId.isEmpty) return;

    try {
      final doc = await FirestoreService().getRequestByTrackingId(trackingId);

      if (doc == null) {
        _pushScreen(TrackingScreen(trackingId: trackingId));
        return;
      }

      final data = doc.data() ?? <String, dynamic>{};
      final status = data['status'] as String? ?? '';

      if (status == 'Completed') {
        _pushScreen(ServiceHistoryScreen(trackingId: trackingId));
      } else {
        _pushScreen(TrackingScreen(trackingId: trackingId));
      }
    } catch (_) {
      _pushScreen(TrackingScreen(trackingId: trackingId));
    }
  }

  void _pushScreen(Widget screen) {
    _navigatorKey.currentState?.push(
      MaterialPageRoute(builder: (_) => screen),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigatorKey,
      title: 'RepairTrack',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        primaryColor: const Color(0xFF2563EB),
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2563EB)),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF2563EB),
            foregroundColor: Colors.white,
            minimumSize: const Size(0, 50),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide:
                const BorderSide(color: Color(0xFF2563EB), width: 2),
          ),
        ),
      ),
      home: const AuthGateScreen(),
    );
  }
}
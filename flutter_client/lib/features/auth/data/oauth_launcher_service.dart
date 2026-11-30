import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

/// Service coordinating Chrome Custom Tab Google OAuth launch and incoming
/// deep-link / App Link session token capture.
class OAuthLauncherService {
  static const String appLinkHost = 'media.anisparvez.in';
  static const String appLinkPath = '/auth/app-callback';
  static final RegExp _sessionTokenPattern = RegExp(
    r'^[A-Za-z0-9._~-]{8,512}$',
  );

  final AppLinks _appLinks;

  OAuthLauncherService({AppLinks? appLinks})
    : _appLinks = appLinks ?? AppLinks();

  /// Returns true when [uri] matches an authorized OAuth callback endpoint
  /// (either the `ahms://auth/callback` custom scheme, the verified HTTPS
  /// App Link `https://media.anisparvez.in/auth/app-callback`, or an internal
  /// relative callback path when [allowRelativeInternal] is true).
  static bool isAuthCallbackUri(Uri uri, {bool allowRelativeInternal = false}) {
    final isCustomScheme =
        uri.scheme == 'ahms' && uri.host == 'auth' && uri.path == '/callback';
    final isAppLink =
        uri.scheme == 'https' &&
        uri.host == appLinkHost &&
        uri.path == appLinkPath;
    final isInternalPath =
        allowRelativeInternal &&
        uri.scheme.isEmpty &&
        uri.host.isEmpty &&
        (uri.path == '/auth/callback' ||
            uri.path == '/callback' ||
            uri.path == appLinkPath);
    return isCustomScheme || isAppLink || isInternalPath;
  }

  /// Extracts and validates `session_token` from an authorized callback [uri].
  /// Returns `null` if the URI is not an authorized callback or the token fails
  /// character/length validation.
  static String? extractValidatedSessionToken(
    Uri uri, {
    bool allowRelativeInternal = false,
  }) {
    if (!isAuthCallbackUri(uri, allowRelativeInternal: allowRelativeInternal)) {
      return null;
    }
    final token = uri.queryParameters['session_token'];
    if (token == null || !_sessionTokenPattern.hasMatch(token)) {
      return null;
    }
    return token;
  }

  /// Launches Google OAuth sign-in flow in a Chrome Custom Tab.
  Future<bool> launchGoogleSignIn(String serverBaseUrl) async {
    final cleanBase = serverBaseUrl.endsWith('/')
        ? serverBaseUrl.substring(0, serverBaseUrl.length - 1)
        : serverBaseUrl;

    final targetUrl = '$cleanBase/auth/google?next=/auth/callback/mobile';

    try {
      final uri = Uri.parse(targetUrl);
      final launched = await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
      if (!launched) {
        // Fallback to external application
        return await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
      return true;
    } catch (e) {
      debugPrint('[OAuthLauncherService] Failed to launch Google OAuth: $e');
      return false;
    }
  }

  /// Listens for incoming `ahms://auth/callback?session_token=...` and
  /// `https://media.anisparvez.in/auth/app-callback?session_token=...` links,
  /// across both cold app launches and background/resumed intent deliveries.
  StreamSubscription<Uri> listenForAuthCallbacks(
    void Function(String sessionToken) onTokenReceived,
  ) {
    // 1. Check initial cold-boot link
    _appLinks
        .getInitialLink()
        .then((uri) {
          if (uri != null) {
            _handleIncomingUri(uri, onTokenReceived);
          }
        })
        .catchError((e) {
          debugPrint(
            '[OAuthLauncherService] Error checking initial deep link: $e',
          );
        });

    // 2. Listen to subsequent link stream while app is alive
    return _appLinks.uriLinkStream.listen(
      (uri) {
        _handleIncomingUri(uri, onTokenReceived);
      },
      onError: (e) {
        debugPrint('[OAuthLauncherService] Error in deep link stream: $e');
      },
    );
  }

  void _handleIncomingUri(
    Uri uri,
    void Function(String sessionToken) onTokenReceived,
  ) {
    final token = extractValidatedSessionToken(uri);
    if (token != null) {
      debugPrint(
        '[OAuthLauncherService] Captured session token from deep link!',
      );
      onTokenReceived(token);
    }
  }
}

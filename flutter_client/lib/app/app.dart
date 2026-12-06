import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/navigation/tv_spatial_focus_traversal_policy.dart';
import '../features/auth/presentation/providers/auth_providers.dart';
import 'routes.dart';
import 'theme/app_theme.dart';

class MediaServerApp extends ConsumerWidget {
  final String? initialRoute;
  final RouterConfig<Object>? routerConfig;

  const MediaServerApp({super.key, this.initialRoute, this.routerConfig});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp.router(
      title: "Anis' Home Media Server",
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      routerConfig:
          routerConfig ??
          (initialRoute != null
              ? AppRoutes.createRouter(
                  initialLocation: initialRoute!,
                  onTokenReceived: (token) {
                    ref
                        .read(authNotifierProvider.notifier)
                        .setSessionToken(token);
                  },
                )
              : ref.watch(routerProvider)),
      builder: (context, child) {
        return FocusTraversalGroup(
          policy: TvSpatialFocusTraversalPolicy(),
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
  }
}

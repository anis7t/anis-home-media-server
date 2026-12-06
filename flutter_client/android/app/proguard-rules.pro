# Flutter wrapper & embedding
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.embedding.** { *; }
-keepclassmembers class * {
    @io.flutter.embedding.engine.plugins.lifecycle.HiddenLifecycleReference *;
}

# App entry point & native MethodChannel host
-keep class in.anisparvez.media_server_client.MainActivity { *; }

# Native JNI & media_kit / libmpv bridges
-keep class com.alexmercerind.mediakitandroidhelper.** { *; }
-keep class com.github.dart_lang.jni.** { *; }

# Flutter plugins using reflection / native callbacks
-keep class xyz.luan.audioplayers.** { *; }
-keep class com.llfbandit.app_links.** { *; }
-keep class com.it_nomads.fluttersecurestorage.** { *; }

# Keep annotated classes/members
-keep @androidx.annotation.Keep class * { *; }
-keepclassmembers class * {
    @androidx.annotation.Keep *;
}

# Suppress R8 warnings for Play Core split-install classes referenced optionally by Flutter embedding
-dontwarn com.google.android.play.core.splitcompat.**
-dontwarn com.google.android.play.core.splitinstall.**
-dontwarn com.google.android.play.core.tasks.**

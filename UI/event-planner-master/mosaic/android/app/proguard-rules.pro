# R8 rules for the release build. Keep this file minimal.
#
# The Flutter Gradle plugin already adds the keep rules for the Flutter embedding,
# and each plugin (supabase/app_links, path_provider, url_launcher, powersync,
# sqlite3_flutter_libs) ships its own consumer rules in its AAR. PowerSync and
# sqlite3 run as native .so libraries loaded through dart:ffi; R8 does not touch
# native code, so they need no rules here.

# The Flutter embedding references Play Core (deferred components / split install)
# classes that this app does not include. Without this line R8 fails with
# "Missing class com.google.android.play.core..." errors.
-dontwarn com.google.android.play.core.**

# Keep line numbers so Play Console / crash reports can be deobfuscated with
# the mapping.txt R8 writes to build/app/outputs/mapping/release/.
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile

# Flutter's own classes are kept by the Flutter Gradle plugin's default rules.
# Nothing extra is needed today; this file exists so release minification has a
# place to record any keep rules a future platform channel requires.

# JGit loads its message bundles by reflecting over field names, so R8 must not
# rename or strip it.
-keep class org.eclipse.jgit.** { *; }
# Referenced by JGit code paths this app never enables (JMX, Kerberos) and by
# slf4j's optional binding. None of them exist on Android.
-dontwarn java.lang.management.**
-dontwarn javax.management.**
-dontwarn org.ietf.jgss.**
-dontwarn org.slf4j.**

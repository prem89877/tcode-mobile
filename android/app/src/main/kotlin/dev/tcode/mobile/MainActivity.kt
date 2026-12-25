package dev.tcode.mobile

import android.content.Intent
import android.content.pm.ApplicationInfo
import dev.tcode.mobile.git.GitPlugin
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Host activity for the Flutter engine.
 *
 * Registers the app's two native channels: the Storage Access Framework and the
 * local Git engine. Everything else reaches the platform through Flutter plugins.
 */
class MainActivity : FlutterActivity() {

    private var saf: SafPlugin? = null
    private var git: GitPlugin? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val plugin = SafPlugin(this)
        saf = plugin
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SafPlugin.CHANNEL,
        ).setMethodCallHandler(plugin)
        // The plugin keeps its channel to send progress back to Dart.
        val gitChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            GitPlugin.CHANNEL,
        )
        val debuggable =
            applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
        val gitPlugin = GitPlugin(gitChannel, debuggable)
        git = gitPlugin
        gitChannel.setMethodCallHandler(gitPlugin)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        git?.dispose()
        git = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        // The plugin reports whether it owned this result; anything else still
        // has to reach the Flutter plugins that registered for it.
        if (saf?.onActivityResult(requestCode, resultCode, data) == true) {
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }
}

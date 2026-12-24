package io.github.lnikitin.runleo

import android.app.Activity
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "runleo/sso").setMethodCallHandler { call, result ->
            if (call.method == "takeResult") {
                result.success(SsoResultActivity.link)
                SsoResultActivity.link = null
            } else {
                result.notImplemented()
            }
        }
    }
}

/** Receives the runleo://auth link from the browser and brings the app back to the front. */
class SsoResultActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        link = intent?.dataString
        startActivity(packageManager.getLaunchIntentForPackage(packageName))
        finish()
    }

    companion object {
        var link: String? = null
    }
}

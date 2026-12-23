package us.adavidson.checklist

import android.webkit.CookieManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // The login cookie is HttpOnly, and webview_flutter's own getCookies cuts values at "=".
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "us.adavidson.checklist/cookies")
            .setMethodCallHandler { call, result ->
                if (call.method == "get") {
                    val cookies = CookieManager.getInstance()
                    // written out now, so a login survives the app being killed
                    cookies.flush()
                    result.success(cookies.getCookie(call.arguments as String))
                } else {
                    result.notImplemented()
                }
            }
    }
}

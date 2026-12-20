package com.monekin.app

import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Intent
import android.os.Build
import android.os.TransactionTooLargeException
import android.provider.Settings
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.IOException

class MainActivity : FlutterFragmentActivity() {
    @Volatile
    private var focused = false

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        focused = hasFocus
    }

    private val diagnostics by lazy { NotificationDiagnostics.get(this) }
    private var diagnosticsChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.ferux.monekin/notification_diagnostics",
        )
        diagnosticsChannel = channel
        diagnostics.onChanged = { channel.invokeMethod("changed", null) }

        channel.setMethodCallHandler { call, result ->
            if (call.method == "openSettings") {
                try {
                    openListenerSettings()
                    result.success(null)
                } catch (_: ActivityNotFoundException) {
                    result.error("settings_unavailable", null, null)
                } catch (_: SecurityException) {
                    result.error("settings_unavailable", null, null)
                }
                return@setMethodCallHandler
            }

            diagnostics.worker.post {
                try {
                    when (call.method) {
                        "snapshot" -> result.success(diagnostics.snapshot())
                        "checkClipboard" -> result.success(if (focused) diagnostics.checkClipboard() else null)
                        "setClipboardEnabled" -> {
                            diagnostics.setClipboardEnabled(call.arguments as Boolean)
                            result.success(null)
                        }
                        "textRules" -> result.success(diagnostics.textRules())
                        "setTextRules" -> {
                            diagnostics.setTextRules(call.arguments as List<*>)
                            result.success(null)
                        }
                        "testTextRule" -> {
                            val expression = call.argument<String>("expression") ?: throw IllegalArgumentException()
                            val text = call.argument<String>("text") ?: throw IllegalArgumentException()
                            result.success(TextImportRules(listOf(expression)).testRule(text)?.toChannel())
                        }
                        "parseText" -> result.success(diagnostics.parseText(call.arguments as String))
                        "apps" -> result.success(diagnostics.apps())
                        "setEnabled" -> {
                            diagnostics.setEnabled(call.arguments as? Boolean ?: throw IllegalArgumentException())
                            result.success(null)
                        }
                        "setSelected" -> {
                            diagnostics.setSelected(call.arguments as? List<*> ?: throw IllegalArgumentException())
                            result.success(null)
                        }
                        "clear" -> {
                            diagnostics.clear()
                            result.success(null)
                        }
                        "reset" -> {
                            diagnostics.reset()
                            result.success(null)
                        }
                        "original" -> {
                            val id = call.arguments as? String ?: throw IllegalArgumentException()
                            result.success(diagnostics.original(id))
                        }
                        "copy" -> {
                            val id = call.arguments as? String ?: throw IllegalArgumentException()
                            if (diagnostics.copy(id)) {
                                result.success(null)
                            } else {
                                result.error("sample_unavailable", null, null)
                            }
                        }
                        "copyAll" -> result.success(diagnostics.copyAll())
                        else -> result.notImplemented()
                    }
                } catch (_: TransactionTooLargeException) {
                    result.error("clipboard_too_large", null, null)
                } catch (_: IOException) {
                    result.error("storage_unavailable", null, null)
                } catch (_: IllegalArgumentException) {
                    val rule = call.method == "setTextRules" || call.method == "testTextRule"
                    result.error(if (rule) "invalid_rule" else "invalid_arguments", null, null)
                } catch (_: SecurityException) {
                    result.error("unavailable", null, null)
                } catch (_: ClassCastException) {
                    result.error("invalid_arguments", null, null)
                }
            }
        }
    }

    private fun openListenerSettings() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val component = ComponentName(this, NotificationDiagnosticListener::class.java)
            val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS)
                .putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME, component.flattenToString())
            try {
                startActivity(intent)
                return
            } catch (_: ActivityNotFoundException) {
                // Some Android variants only provide the list of listeners.
            }
        }
        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        diagnostics.onChanged = null
        diagnosticsChannel?.setMethodCallHandler(null)
        diagnosticsChannel = null

        super.cleanUpFlutterEngine(flutterEngine)
    }
}

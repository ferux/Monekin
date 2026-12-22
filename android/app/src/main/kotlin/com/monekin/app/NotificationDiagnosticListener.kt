package com.monekin.app

import android.os.Process
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import java.io.IOException

class NotificationDiagnosticListener : NotificationListenerService() {
    private val diagnostics by lazy { NotificationDiagnostics.get(this) }

    override fun onListenerConnected() {
        diagnostics.accessChanged()
    }

    override fun onListenerDisconnected() {
        diagnostics.accessChanged()
    }

    override fun onNotificationPosted(posted: StatusBarNotification) {
        if (posted.packageName == packageName || posted.user != Process.myUserHandle()) return
        if (!diagnostics.mayCapture(posted.packageName)) return

        diagnostics.worker.post {
            try {
                diagnostics.capture(posted)
            } catch (_: IOException) {
                // Discard the sample when its masked representation cannot be saved.
            }
        }
    }

    override fun onNotificationRemoved(posted: StatusBarNotification) {
        if (posted.user != Process.myUserHandle() || !diagnostics.mayCapture(posted.packageName)) return

        diagnostics.worker.post { diagnostics.notificationRemoved(posted.key) }
    }
}

package com.monekin.app

import android.app.Notification
import android.app.NotificationManager
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.PersistableBundle
import android.os.TransactionTooLargeException
import android.provider.Settings
import android.service.notification.StatusBarNotification
import android.util.AtomicFile
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.text.Collator
import java.util.UUID

internal class NotificationDiagnostics private constructor(private val context: Context) {
    val worker = Handler(HandlerThread("NotificationDiagnostics").apply { start() }.looper)
    var onChanged: (() -> Unit)? = null

    private val main = Handler(Looper.getMainLooper())
    private val file = AtomicFile(File(context.noBackupFilesDir, "notification_diagnostics.json"))
    private val originals = mutableMapOf<String, Original>()
    private var legacyClipHash: Int? = null
    private val expiry = Runnable(::expireSamples)

    @Volatile
    private var loadedArchive: Archive? = null

    private val archive: Archive
        get() = loadedArchive ?: readArchive().also { loadedArchive = it }

    init {
        // Repair the archive on startup even if clipboard checks are disabled.
        worker.post(expiry)
    }

    fun snapshot(): Map<String, Any> {
        pruneExpired()
        val access = checkAccess()

        return mapOf(
            "access" to access,
            "enabled" to archive.enabled,
            "clipboardEnabled" to archive.clipboardEnabled,
            "selected" to archive.selected.toList(),
            "samples" to archive.samples.map { sample ->
                mapOf(
                    "id" to sample.id,
                    "package" to sample.packageName,
                    "time" to sample.time,
                    "fields" to sample.fields,
                    "kind" to sample.kind,
                    "pairedWith" to sample.pairedWith,
                    "hasOriginal" to originals.containsKey(sample.id),
                )
            },
        )
    }

    fun apps(): List<Map<String, String>> {
        val packageManager = context.packageManager
        val launcher = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val collator = Collator.getInstance()

        @Suppress("DEPRECATION")
        return packageManager.queryIntentActivities(launcher, 0)
            .map { it.activityInfo.applicationInfo }
            .filter { it.packageName != context.packageName }
            .distinctBy { it.packageName }
            .map { app ->
                mapOf("package" to app.packageName, "label" to app.loadLabel(packageManager).toString())
            }
            .sortedWith { first, second ->
                val byLabel = collator.compare(first.getValue("label"), second.getValue("label"))
                if (byLabel != 0) byLabel else first.getValue("package").compareTo(second.getValue("package"))
            }
    }

    fun setEnabled(requested: Boolean) {
        pruneExpired()
        val enabled = requested && archive.selected.isNotEmpty() && hasAccess()
        if (!enabled) originals.clear()
        if (archive.enabled != enabled) save(archive.copy(enabled = enabled))
    }

    fun setSelected(requested: List<*>) {
        val available = apps().map { it.getValue("package") }.toSet()
        val selected = requested.filterIsInstance<String>().filter { it in available }.toSet()

        pruneExpired()
        val updated = archive.copy(enabled = archive.enabled && selected.isNotEmpty(), selected = selected)
        if (archive != updated) save(updated)
        val retainedIds = archive.samples.filter { it.packageName in selected }.map { it.id }.toSet()
        originals.keys.retainAll(retainedIds)
    }

    fun clear() {
        originals.clear()
        save(archive.copy(samples = emptyList()))
    }

    fun reset() {
        legacyClipHash = null
        originals.clear()
        save(Archive())
        notifyChanged()
    }

    fun textRules() = archive.textImport.filters.map { it.toMap() }

    fun setTextRules(raw: List<*>) {
        val filters = raw.map {
            val filter = it as Map<*, *>
            TextFilter(
                (filter["name"] as String).trim(),
                filter["expression"] as String,
                filter["enabled"] as Boolean,
            )
        }
        save(archive.copy(textImport = TextImportOptions(filters)))
    }

    fun setClipboardEnabled(enabled: Boolean) {
        save(archive.copy(clipboardEnabled = enabled))
    }

    fun parseText(text: String) = archive.textImport.rules.parse(text)?.toChannel()

    fun checkClipboard(): Map<String, Any?>? {
        if (!archive.clipboardEnabled) return null

        val manager = context.getSystemService(ClipboardManager::class.java)
        val description = manager.primaryClipDescription ?: return null
        if (!description.hasMimeType("text/*") || description.isSensitiveClip()) return null
        val timestamp = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) description.timestamp else 0L
        if (timestamp > 0 && timestamp == archive.lastClipTime) return null

        val clip = manager.primaryClip ?: return null
        if (clip.itemCount != 1 || clip.description.isSensitiveClip()) return null
        val text = clip.getItemAt(0).text ?: return null
        if (text.length !in 1..2048) return null

        val value = text.toString()
        if (timestamp == 0L && legacyClipHash == value.hashCode()) return null
        val result = parseText(value) ?: return null

        // Keep only the Android copy timestamp. API 24–25 have no timestamp.
        if (timestamp > 0) save(archive.copy(lastClipTime = timestamp))
        else legacyClipHash = value.hashCode()
        return result
    }

    private fun ClipDescription.isSensitiveClip(): Boolean =
        extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false) == true

    fun original(id: String): Map<String, Any?>? {
        pruneExpired()
        if (!checkAccess()) return null
        val original = originals[id] ?: return null
        return mapOf(
            "fields" to original.fields,
            "amountMinor" to (original.payment?.amountMinor ?: original.purchase?.amountMinor),
            "cardLastFour" to (original.payment?.cardLastFour ?: original.purchase?.cardLastFour),
            "merchant" to original.purchase?.merchant,
            "currency" to (original.purchase?.currency ?: "RUB"),
            "savingsName" to original.payment?.savingsName,
        )
    }

    fun copy(id: String): Boolean {
        pruneExpired()
        val sample = archive.samples.firstOrNull { it.id == id } ?: return false

        copyMaskedJson(sample.maskedJson().toString(2))
        return true
    }

    fun copyAll(): Int {
        pruneExpired()
        val samples = archive.samples
        if (samples.isEmpty()) return 0

        val data = JSONArray(samples.map { it.maskedJson() })
        copyMaskedJson(data.toString(2))
        return samples.size
    }

    private fun copyMaskedJson(json: String) {
        if (json.length > MAX_CLIPBOARD_JSON_LENGTH) throw TransactionTooLargeException()

        val clip = ClipData.newPlainText("", json)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            clip.description.extras = PersistableBundle().apply {
                putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
            }
        }

        try {
            context.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
        } catch (error: RuntimeException) {
            val cause = error.cause
            if (cause is TransactionTooLargeException) throw cause
            throw error
        }
    }

    fun accessChanged() {
        worker.post {
            try {
                checkAccess()
                pruneExpired()
            } catch (_: IOException) {
                // Surface the storage failure on the next snapshot request.
            }
            notifyChanged()
        }
    }

    fun mayCapture(packageName: String): Boolean =
        loadedArchive?.allows(packageName) ?: true

    fun capture(posted: StatusBarNotification) {
        if (!archive.allows(posted.packageName) || !checkAccess()) return

        val notification = posted.notification
        if (notification.flags and Notification.FLAG_GROUP_SUMMARY != 0) return

        val fields = extractFields(notification) ?: return
        val maskedFields = NotificationRedactor.redact(fields, posted.packageName) ?: return

        pruneExpired()
        val lastUpdate = archive.samples.firstOrNull { originals[it.id]?.notificationKey == posted.key }
        if (lastUpdate != null && originals[lastUpdate.id]?.fields == fields) return

        // Parse the real fields only after the security and promotion filters.
        // Amounts, card endings and savings names share the original's in-memory lifetime.
        val payment = YandexPayParser.parse(posted.packageName, fields)
        val body = fields["android.bigText"] ?: fields["android.text"]
        val purchase = if (payment == null && body != null) {
            archive.textImport.rules.parseNotification(body)
        } else null
        val time = now()
        val sample = Sample(
            UUID.randomUUID().toString(), posted.packageName, time, maskedFields,
            kind = payment?.kind?.name ?: purchase?.let { "TEXT_PURCHASE" },
            pairedWith = payment?.let { matchingTransfer(it, time) },
        )
        save(archive.copy(samples = (listOf(sample) + archive.samples).take(MAX_SAMPLES)))
        originals[sample.id] = Original(posted.key, fields, payment, purchase)
        notifyChanged()
    }

    private fun matchingTransfer(payment: YandexPayParser.Payment, time: Long): String? {
        if (payment.savingsName == null) return null

        val paired = archive.samples.mapNotNull { it.pairedWith }.toSet()
        return archive.samples.singleOrNull { sample ->
            sample.pairedWith == null && sample.id !in paired &&
                payment.matchesTransfer(originals[sample.id]?.payment, time - sample.time)
        }?.id
    }

    fun notificationRemoved(key: String) {
        for (entry in originals.entries) {
            val original = entry.value
            if (original.notificationKey == key) entry.setValue(original.copy(notificationKey = null))
        }
    }

    private fun extractFields(notification: Notification): Map<String, String>? {
        val extras = notification.extras ?: return null
        val fields = mutableMapOf<String, String>()

        try {
            for (key in textFields) {
                val value = extras.getCharSequence(key)?.toString() ?: continue
                if (value.length > MAX_FIELD_LENGTH) return null
                if (value.isNotBlank()) fields[key] = value
            }
        } catch (_: RuntimeException) {
            // A malformed parcel from another app can surface when unpacking the extras.
            return null
        }

        return fields.takeIf { it.isNotEmpty() }
    }

    private fun hasAccess(): Boolean {
        val component = ComponentName(context, NotificationDiagnosticListener::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            return context.getSystemService(NotificationManager::class.java)
                .isNotificationListenerAccessGranted(component)
        }

        return Settings.Secure.getString(context.contentResolver, "enabled_notification_listeners")
            ?.split(':')
            ?.any { ComponentName.unflattenFromString(it) == component } == true
    }

    private fun checkAccess(): Boolean {
        if (hasAccess()) return true

        originals.clear()
        if (archive.enabled) save(archive.copy(enabled = false))
        return false
    }

    private fun pruneExpired(): Boolean {
        val cutoff = now() - RETENTION_MS
        val retained = archive.samples.filter { it.time > cutoff }
        if (retained.size == archive.samples.size) {
            scheduleExpiry()
            return false
        }

        val next = archive.copy(samples = retained)
        retainOriginals(next)
        save(next)
        return true
    }

    private fun expireSamples() {
        try {
            if (pruneExpired()) notifyChanged()
        } catch (_: IOException) {
            worker.postDelayed(expiry, EXPIRY_RETRY_MS)
        }
    }

    private fun scheduleExpiry() {
        worker.removeCallbacks(expiry)
        val oldest = archive.samples.minOfOrNull { it.time } ?: return
        worker.postDelayed(expiry, (oldest + RETENTION_MS - now()).coerceAtLeast(0))
    }

    private fun notifyChanged() {
        main.post { onChanged?.invoke() }
    }

    private fun readArchive(): Archive {
        val state = try {
            JSONObject(file.readFully().toString(Charsets.UTF_8))
        } catch (_: FileNotFoundException) {
            return Archive()
        } catch (_: JSONException) {
            return Archive().also { writeArchive(it, verify = true) }
        }

        val repair = state.optInt("maskingVersion") != MASKING_VERSION
        val selected = state.optJSONArray("selected")?.let { packages ->
            (0 until packages.length()).mapNotNull { packages.opt(it) as? String }.toSet()
        }.orEmpty()
        val samples = state.optJSONArray("samples")?.let { stored ->
            (0 until minOf(stored.length(), MAX_SAMPLES)).mapNotNull { index ->
                stored.optJSONObject(index)?.let { readSample(it, repair) }
            }
        }.orEmpty()
        val next = Archive(
            state.optBoolean("enabled"), selected, samples,
            clipboardEnabled = state.optBoolean("clipboardEnabled"),
            lastClipTime = state.optLong("lastClipTime"),
            textImport = TextImportOptions.read(state.optJSONArray("textFilters")),
        )
        if (repair) writeArchive(next, verify = true)
        return next
    }

    private fun readSample(stored: JSONObject, repair: Boolean): Sample? {
        val id = stored.opt("id") as? String ?: return null
        val packageName = stored.opt("package") as? String ?: return null
        val time = stored.opt("time") as? Number ?: return null
        val storedFields = stored.optJSONObject("fields") ?: return null

        val fields = mutableMapOf<String, String>()
        for (key in textFields) {
            if (!storedFields.has(key)) continue
            fields[key] = storedFields.opt(key) as? String ?: return null
        }
        if (fields.isEmpty()) return null

        val maskedFields = if (repair) {
            NotificationRedactor.redact(fields, packageName) ?: return null
        } else fields
        return Sample(
            id, packageName, time.toLong(), maskedFields,
            kind = stored.opt("kind") as? String,
            pairedWith = stored.opt("pairedWith") as? String,
        )
    }

    private fun save(next: Archive) {
        writeArchive(next)
        loadedArchive = next
        retainOriginals(next)
        scheduleExpiry()
    }

    private fun writeArchive(next: Archive, verify: Boolean = false) {
        val samples = JSONArray()
        for (sample in next.samples) {
            samples.put(
                JSONObject()
                    .put("id", sample.id)
                    .put("package", sample.packageName)
                    .put("time", sample.time)
                    .put("kind", sample.kind)
                    .put("pairedWith", sample.pairedWith)
                    .put("fields", JSONObject(sample.fields)),
            )
        }
        val data = JSONObject()
            .put("maskingVersion", MASKING_VERSION)
            .put("enabled", next.enabled)
            .put("clipboardEnabled", next.clipboardEnabled)
            .put("lastClipTime", next.lastClipTime)
            .put("textFilters", JSONArray(next.textImport.filters.map { JSONObject(it.toMap()) }))
            .put("selected", JSONArray(next.selected))
            .put("samples", samples)
            .toString()
            .toByteArray(Charsets.UTF_8)

        val stream = file.startWrite()
        try {
            stream.write(data)
            if (verify) stream.fd.sync()
            file.finishWrite(stream)
        } catch (error: IOException) {
            file.failWrite(stream)
            throw error
        }

        // AtomicFile.finishWrite can report rename failures only through Android's log.
        if (verify && !file.readFully().contentEquals(data)) {
            throw IOException("Could not verify notification diagnostics archive")
        }
    }

    private fun retainOriginals(next: Archive) {
        originals.keys.retainAll(next.samples.map { it.id }.toSet())
    }

    private fun now(): Long = System.currentTimeMillis()

    private data class Archive(
        val enabled: Boolean = false,
        val selected: Set<String> = emptySet(),
        val samples: List<Sample> = emptyList(),
        val clipboardEnabled: Boolean = false,
        val lastClipTime: Long = 0,
        val textImport: TextImportOptions = TextImportOptions(),
    ) {
        fun allows(packageName: String): Boolean = enabled && packageName in selected
    }

    private data class Sample(
        val id: String,
        val packageName: String,
        val time: Long,
        val fields: Map<String, String>,
        val kind: String?,
        val pairedWith: String?,
    ) {
        fun maskedJson(): JSONObject = JSONObject()
            .put("package", packageName)
            .put("fields", JSONObject(fields))
    }

    private data class Original(
        val notificationKey: String?,
        val fields: Map<String, String>,
        val payment: YandexPayParser.Payment?,
        val purchase: PurchaseMessageParser.Result?,
    )

    companion object {
        private const val MASKING_VERSION = 1
        private const val MAX_SAMPLES = 50
        private const val MAX_FIELD_LENGTH = 2_048
        // Leave headroom for ClipboardManager's metadata and other Binder transactions.
        private const val MAX_CLIPBOARD_JSON_LENGTH = 128 * 1_024
        private const val RETENTION_MS = 24 * 60 * 60 * 1_000L
        private const val EXPIRY_RETRY_MS = 60 * 1_000L
        private val textFields = listOf(
            Notification.EXTRA_TITLE,
            Notification.EXTRA_TEXT,
            Notification.EXTRA_BIG_TEXT,
            Notification.EXTRA_TITLE_BIG,
            Notification.EXTRA_SUB_TEXT,
            Notification.EXTRA_SUMMARY_TEXT,
        )

        private var instance: NotificationDiagnostics? = null

        @Synchronized
        fun get(context: Context): NotificationDiagnostics {
            return instance ?: NotificationDiagnostics(context.applicationContext)
                .also { instance = it }
        }
    }
}

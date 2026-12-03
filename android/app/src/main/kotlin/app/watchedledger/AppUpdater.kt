package app.watchedledger

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
import java.security.MessageDigest

/**
 * In-app updates. Dart downloads the new APK into the app's own cache
 * folder ("updates") and checks it against the release's SHA256SUMS.txt;
 * this file then:
 *  - checks the APK is signed with the same key as this installed app and
 *    with the known WatchedLedger certificate, and
 *  - hands it to Android's own installer, which asks the person to confirm.
 * Android also refuses any update signed with a different key.
 */
object AppUpdater {
    private const val AUTHORITY_SUFFIX = ".updates"

    /** Only files inside cache/updates may be installed. */
    private fun updateFile(context: Context, path: String): File? {
        val dir = File(context.cacheDir, "updates").canonicalFile
        val file = File(path).canonicalFile
        if (file.parentFile != dir || !file.name.endsWith(".apk") || !file.isFile) return null
        return file
    }

    private fun digests(info: PackageInfo?): Set<String>? {
        if (info == null) return null
        val signatures = if (Build.VERSION.SDK_INT >= 28) {
            val signing = info.signingInfo ?: return null
            if (signing.hasMultipleSigners()) signing.apkContentsSigners else signing.signingCertificateHistory
        } else {
            @Suppress("DEPRECATION")
            info.signatures
        } ?: return null
        if (signatures.isEmpty()) return null
        val sha = MessageDigest.getInstance("SHA-256")
        return signatures.map { sig ->
            sha.digest(sig.toByteArray()).joinToString("") { "%02x".format(it) }
        }.toSet()
    }

    @Suppress("DEPRECATION")
    private val signatureFlag: Int
        get() = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES
        else PackageManager.GET_SIGNATURES

    /**
     * "ok" when the APK is this app, signed with the installed app's key and
     * with [expectedCert]; "mismatch" when it isn't; "unreadable" when the
     * APK or its signature can't be read.
     */
    fun checkSignature(context: Context, path: String, expectedCert: String): String {
        val file = updateFile(context, path) ?: return "unreadable"
        val pm = context.packageManager
        val archive = pm.getPackageArchiveInfo(file.path, signatureFlag) ?: return "unreadable"
        if (archive.packageName != context.packageName) return "mismatch"
        val apk = digests(archive) ?: return "unreadable"
        val installed = digests(pm.getPackageInfo(context.packageName, signatureFlag))
            ?: return "unreadable"
        if (expectedCert.lowercase() !in apk) return "mismatch"
        if (apk.intersect(installed).isEmpty()) return "mismatch"
        return "ok"
    }

    /**
     * Opens Android's installer for the APK. If WatchedLedger isn't allowed
     * to install apps yet, opens that switch instead ("needsPermission").
     */
    fun install(activity: Activity, path: String): String {
        val file = updateFile(activity, path) ?: return "unreadable"
        if (Build.VERSION.SDK_INT >= 26 && !activity.packageManager.canRequestPackageInstalls()) {
            activity.startActivity(
                Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${activity.packageName}")
                )
            )
            return "needsPermission"
        }
        val uri = FileProvider.getUriForFile(activity, activity.packageName + AUTHORITY_SUFFIX, file)
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        activity.startActivity(intent)
        return "started"
    }
}

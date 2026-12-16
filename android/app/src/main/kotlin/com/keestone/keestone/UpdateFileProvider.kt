package com.keestone.keestone

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File

class UpdateFileProvider : FileProvider()

@Suppress("DEPRECATION")
internal fun openUpdateInstaller(activity: Activity, path: String?): Boolean {
    require(path != null)
    val directory = File(activity.cacheDir, "keestone-update").canonicalFile
    val apk = File(path).canonicalFile
    require(apk.parentFile == directory && apk.extension == "apk" && apk.isFile)
    val packageInfo = activity.packageManager.getPackageArchiveInfo(apk.path, 0)
    require(packageInfo?.packageName == activity.packageName) { "Invalid update package" }

    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
        !activity.packageManager.canRequestPackageInstalls()
    ) {
        activity.startActivity(
            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${activity.packageName}")),
        )
        return false
    }

    val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.update", apk)
    activity.startActivity(Intent(Intent.ACTION_VIEW).apply {
        setDataAndType(uri, "application/vnd.android.package-archive")
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    })
    return true
}

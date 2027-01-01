package com.skka.ai_chat.phone.android

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.net.Uri
import android.os.Build
import android.provider.AlarmClock
import android.provider.CalendarContract
import android.provider.Settings
import com.skka.ai_chat.phone.InstalledApp
import com.skka.ai_chat.phone.PhoneErrorCodes
import com.skka.ai_chat.phone.PhonePolicies
import com.skka.ai_chat.phone.PhoneSafetyBlockException
import com.skka.ai_chat.phone.PhoneSafetyGate
import com.skka.ai_chat.phone.SafetyVerdict
import java.net.URLEncoder
import java.util.Locale

/**
 * L0 Android app discovery, launching, URL opening, and structured intent routing.
 */
internal class LabsIntentLauncher(
    private val appContext: Context,
    private val safetyGate: PhoneSafetyGate = PhoneSafetyGate(),
    private val policiesProvider: () -> PhonePolicies = { LabsPhoneHost.policies() },
    private val ownPackageProvider: () -> String = { appContext.packageName },
) {

    fun listInstalledApps(query: String?): List<InstalledApp> {
        val pm = appContext.packageManager
        val mainIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val resolved = queryActivities(pm, mainIntent)

        val byPackage = LinkedHashMap<String, InstalledApp>()
        for (info in resolved) {
            val pkg = info.activityInfo?.packageName?.trim().orEmpty()
            if (pkg.isEmpty() || byPackage.containsKey(pkg)) continue
            val label = info.loadLabel(pm)?.toString()?.trim().orEmpty().ifEmpty { pkg }
            byPackage[pkg] = InstalledApp(label = label, packageName = pkg)
        }

        val allApps = byPackage.values.toList()
        val trimmedQuery = query?.trim()?.takeIf { it.isNotEmpty() }
            ?: return allApps.sortedBy { it.label.lowercase(Locale.ROOT) }

        val needle = trimmedQuery.lowercase(Locale.ROOT)
        val aliasTargetPackages = resolveAliasPackages(needle)

        val scored = allApps.mapNotNull { app ->
            val score = matchScore(app, needle, aliasTargetPackages)
            if (score > 0) score to app else null
        }
        return scored
            .sortedWith(compareByDescending<Pair<Int, InstalledApp>> { it.first }.thenBy { it.second.label.lowercase(Locale.ROOT) })
            .map { it.second }
    }

    fun launchApp(appQuery: String): Result<String> {
        val trimmed = appQuery.trim()
        if (trimmed.isEmpty()) {
            return Result.failure(IllegalArgumentException("App name or package cannot be empty."))
        }
        val pm = appContext.packageManager

        // 1. Direct exact package match.
        pm.getLaunchIntentForPackage(trimmed)?.let { directIntent ->
            checkPackageSafety(trimmed).onFailure { return Result.failure(it) }
            return startActivityNewTask(directIntent).map { trimmed }
        }

        // 2. Alias / label / package search among launchable apps.
        val matches = listInstalledApps(trimmed)
        if (matches.isEmpty()) {
            return Result.failure(IllegalStateException("No installed launchable app matched '$trimmed'."))
        }
        val chosen = matches.first()
        checkPackageSafety(chosen.packageName).onFailure { return Result.failure(it) }
        val launchIntent = pm.getLaunchIntentForPackage(chosen.packageName)
            ?: return Result.failure(
                IllegalStateException("App '${chosen.label}' (${chosen.packageName}) has no launchable activity."),
            )
        return startActivityNewTask(launchIntent).map { chosen.packageName }
    }

    fun openUrl(url: String): Result<Unit> {
        val trimmed = url.trim()
        if (trimmed.isEmpty()) {
            return Result.failure(IllegalArgumentException("URL cannot be empty."))
        }
        val uri = try {
            Uri.parse(trimmed)
        } catch (error: Exception) {
            return Result.failure(IllegalArgumentException("Invalid URL: ${error.message}"))
        }
        val scheme = uri.scheme?.lowercase(Locale.ROOT).orEmpty()
        if (scheme.isEmpty() || scheme in BLOCKED_URI_SCHEMES) {
            return Result.failure(SecurityException("URI scheme '$scheme' is blocked."))
        }
        val intent = Intent(Intent.ACTION_VIEW, uri)
        checkResolvedIntentSafety(intent).onFailure { return Result.failure(it) }
        return startActivityNewTask(intent)
    }

    fun launchIntent(kind: String, args: Map<String, Any?>): Result<String> {
        val normalizedKind = kind.trim().lowercase(Locale.ROOT)
        return when (normalizedKind) {
            "uri", "view", "deep_link", "deeplink" -> launchUriIntent(args)
            "alarm" -> launchAlarmIntent(args)
            "timer" -> launchTimerIntent(args)
            "calendar" -> launchCalendarIntent(args)
            "dial", "call" -> launchDialIntent(args)
            "sms_draft", "sms" -> launchSmsDraftIntent(args)
            "share" -> launchShareIntent(args)
            "navigate", "map", "navigation" -> launchNavigateIntent(args)
            "settings" -> launchSettingsIntent(args)
            else -> Result.failure(IllegalArgumentException("Unsupported intent kind '$kind'."))
        }
    }

    private fun launchUriIntent(args: Map<String, Any?>): Result<String> {
        val rawUri = (args["uri"] ?: args["url"])?.toString()?.trim().orEmpty()
        if (rawUri.isEmpty()) {
            return Result.failure(IllegalArgumentException("URI intent requires non-empty 'uri'."))
        }
        val uri = try {
            Uri.parse(rawUri)
        } catch (error: Exception) {
            return Result.failure(IllegalArgumentException("Invalid URI: ${error.message}"))
        }
        val scheme = uri.scheme?.lowercase(Locale.ROOT).orEmpty()
        if (scheme.isEmpty() || scheme in BLOCKED_URI_SCHEMES) {
            return Result.failure(SecurityException("URI scheme '$scheme' is blocked."))
        }
        val requestedAction = args["action"]?.toString()?.trim()?.takeIf { it.isNotEmpty() }
            ?: Intent.ACTION_VIEW
        if (requestedAction !in ALLOWED_GENERIC_ACTIONS) {
            return Result.failure(SecurityException("Intent action '$requestedAction' is not permitted."))
        }
        val targetPackage = ((args["packageName"] ?: args["package"]) as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val intent = Intent(requestedAction, uri).apply {
            if (targetPackage != null) setPackage(targetPackage)
        }
        checkResolvedIntentSafety(intent, explicitPackage = targetPackage)
            .onFailure { return Result.failure(it) }
        return startActivityNewTask(intent).map { rawUri }
    }

    private fun launchAlarmIntent(args: Map<String, Any?>): Result<String> {
        val hour = asInt(args["hour"])
            ?: return Result.failure(IllegalArgumentException("alarm intent requires integer 'hour' (0-23)."))
        val minutes = asInt(args["minutes"] ?: args["minute"]) ?: 0
        if (hour !in 0..23 || minutes !in 0..59) {
            return Result.failure(IllegalArgumentException("alarm time $hour:$minutes out of range."))
        }
        val message = (args["message"] ?: args["label"])?.toString()?.trim()
        val skipUi = args["skipUi"] as? Boolean ?: args["skip_ui"] as? Boolean ?: false
        val intent = Intent(AlarmClock.ACTION_SET_ALARM).apply {
            putExtra(AlarmClock.EXTRA_HOUR, hour)
            putExtra(AlarmClock.EXTRA_MINUTES, minutes)
            putExtra(AlarmClock.EXTRA_SKIP_UI, skipUi)
            if (!message.isNullOrEmpty()) putExtra(AlarmClock.EXTRA_MESSAGE, message)
        }
        return startActivityNewTask(intent).map {
            String.format(Locale.ROOT, "alarm %02d:%02d", hour, minutes)
        }
    }

    private fun launchTimerIntent(args: Map<String, Any?>): Result<String> {
        val seconds = asInt(args["seconds"] ?: args["length"])
            ?: return Result.failure(IllegalArgumentException("timer intent requires positive integer 'seconds'."))
        if (seconds <= 0) {
            return Result.failure(IllegalArgumentException("timer 'seconds' must be > 0."))
        }
        val message = (args["message"] ?: args["label"])?.toString()?.trim()
        val skipUi = args["skipUi"] as? Boolean ?: args["skip_ui"] as? Boolean ?: false
        val intent = Intent(AlarmClock.ACTION_SET_TIMER).apply {
            putExtra(AlarmClock.EXTRA_LENGTH, seconds)
            putExtra(AlarmClock.EXTRA_SKIP_UI, skipUi)
            if (!message.isNullOrEmpty()) putExtra(AlarmClock.EXTRA_MESSAGE, message)
        }
        return startActivityNewTask(intent).map { "timer ${seconds}s" }
    }

    private fun launchCalendarIntent(args: Map<String, Any?>): Result<String> {
        val title = args["title"]?.toString()?.trim().orEmpty()
        val description = args["description"]?.toString()?.trim()
        val location = args["location"]?.toString()?.trim()
        val beginTime = asLong(args["beginTime"] ?: args["begin_time"] ?: args["startMs"])
        val endTime = asLong(args["endTime"] ?: args["end_time"] ?: args["endMs"])
        val intent = Intent(Intent.ACTION_INSERT).apply {
            data = CalendarContract.Events.CONTENT_URI
            if (title.isNotEmpty()) putExtra(CalendarContract.Events.TITLE, title)
            if (!description.isNullOrEmpty()) putExtra(CalendarContract.Events.DESCRIPTION, description)
            if (!location.isNullOrEmpty()) putExtra(CalendarContract.Events.EVENT_LOCATION, location)
            if (beginTime != null) putExtra(CalendarContract.EXTRA_EVENT_BEGIN_TIME, beginTime)
            if (endTime != null) putExtra(CalendarContract.EXTRA_EVENT_END_TIME, endTime)
        }
        return startActivityNewTask(intent).map { title.ifEmpty { "calendar_event" } }
    }

    private fun launchDialIntent(args: Map<String, Any?>): Result<String> {
        val phone = (args["number"] ?: args["phone"] ?: args["tel"])?.toString()?.trim().orEmpty()
        if (phone.isEmpty()) {
            return Result.failure(IllegalArgumentException("dial intent requires 'number'."))
        }
        // Always open the dialer (ACTION_DIAL), never place an unconfirmed direct call.
        val intent = Intent(Intent.ACTION_DIAL, Uri.parse("tel:${Uri.encode(phone)}"))
        return startActivityNewTask(intent).map { "dialer:$phone" }
    }

    private fun launchSmsDraftIntent(args: Map<String, Any?>): Result<String> {
        val recipient = (args["number"] ?: args["phone"] ?: args["to"])?.toString()?.trim().orEmpty()
        val body = (args["body"] ?: args["text"] ?: args["message"])?.toString().orEmpty()
        val uri = if (recipient.isNotEmpty()) {
            Uri.parse("smsto:${Uri.encode(recipient)}")
        } else {
            Uri.parse("smsto:")
        }
        val intent = Intent(Intent.ACTION_SENDTO, uri).apply {
            if (body.isNotEmpty()) putExtra("sms_body", body)
        }
        return startActivityNewTask(intent).map { "sms_draft" }
    }

    private fun launchShareIntent(args: Map<String, Any?>): Result<String> {
        val text = (args["text"] ?: args["content"] ?: args["message"])?.toString()?.trim().orEmpty()
        if (text.isEmpty()) {
            return Result.failure(IllegalArgumentException("share intent requires 'text'."))
        }
        val subject = args["subject"]?.toString()?.trim()
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
            if (!subject.isNullOrEmpty()) putExtra(Intent.EXTRA_SUBJECT, subject)
        }
        val chooser = Intent.createChooser(send, args["title"]?.toString()?.trim() ?: "分享")
        return startActivityNewTask(chooser).map { "share_chooser" }
    }

    private fun launchNavigateIntent(args: Map<String, Any?>): Result<String> {
        val destination = (args["destination"] ?: args["query"] ?: args["address"] ?: args["name"])
            ?.toString()?.trim().orEmpty()
        val lat = asDouble(args["lat"] ?: args["latitude"])
        val lng = asDouble(args["lng"] ?: args["lon"] ?: args["longitude"])
        if (destination.isEmpty() && (lat == null || lng == null)) {
            return Result.failure(IllegalArgumentException("navigate intent requires 'destination' or lat/lng."))
        }

        val encodedDest = URLEncoder.encode(destination, "UTF-8")

        // Prefer Amap (高德地图) when installed.
        if (isPackageInstalled(PKG_AMAP)) {
            val amapUri = if (lat != null && lng != null) {
                "amapuri://route/plan/?dlat=$lat&dlon=$lng&dname=$encodedDest&dev=0&t=0"
            } else {
                "androidamap://poi?sourceApplication=ai_chat_labs&keywords=$encodedDest&dev=0"
            }
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(amapUri)).apply {
                setPackage(PKG_AMAP)
            }
            if (startActivityNewTask(intent).isSuccess) {
                return Result.success("navigate:amap:$destination")
            }
        }

        // Fallback to Baidu Map (百度地图) when installed.
        if (isPackageInstalled(PKG_BAIDU_MAP)) {
            val baiduUri = if (lat != null && lng != null) {
                "baidumap://map/direction?destination=name:$encodedDest|latlng:$lat,$lng&mode=driving&src=ai_chat_labs"
            } else {
                "baidumap://map/geocoder?address=$encodedDest&src=ai_chat_labs"
            }
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(baiduUri)).apply {
                setPackage(PKG_BAIDU_MAP)
            }
            if (startActivityNewTask(intent).isSuccess) {
                return Result.success("navigate:baidu:$destination")
            }
        }

        // Standard geo: URI fallback.
        val geoUri = if (lat != null && lng != null) {
            if (destination.isNotEmpty()) {
                "geo:$lat,$lng?q=$lat,$lng($encodedDest)"
            } else {
                "geo:$lat,$lng?q=$lat,$lng"
            }
        } else {
            "geo:0,0?q=$encodedDest"
        }
        return startActivityNewTask(Intent(Intent.ACTION_VIEW, Uri.parse(geoUri)))
            .map { "navigate:geo:$destination" }
    }

    private fun launchSettingsIntent(args: Map<String, Any?>): Result<String> {
        val policies = currentPolicies()
        if (!policies.unlocks.systemPages) {
            return Result.failure(
                PhoneSafetyBlockException(
                    code = PhoneErrorCodes.SYSTEM_PAGE_BLOCKED,
                    message = "System settings intent is blocked unless systemPages unlock is enabled.",
                ),
            )
        }
        val page = ((args["page"] ?: args["target"] ?: args["section"]) as? String)
            ?.trim()
            ?.lowercase(Locale.ROOT)
            .orEmpty()
            .ifEmpty { "home" }

        val intent = when (page) {
            "home", "main" -> Intent(Settings.ACTION_SETTINGS)
            "wifi", "wi-fi" -> Intent(Settings.ACTION_WIFI_SETTINGS)
            "bluetooth", "bt" -> Intent(Settings.ACTION_BLUETOOTH_SETTINGS)
            "display", "screen" -> Intent(Settings.ACTION_DISPLAY_SETTINGS)
            "sound", "audio", "volume" -> Intent(Settings.ACTION_SOUND_SETTINGS)
            "battery" -> Intent(Settings.ACTION_BATTERY_SAVER_SETTINGS)
            "battery_optimization", "battery_whitelist" ->
                Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
            "location", "gps" -> Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)
            "storage" -> Intent(Settings.ACTION_INTERNAL_STORAGE_SETTINGS)
            "accessibility" -> Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
            "overlay" -> Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:${appContext.packageName}"),
            )
            "app_notifications", "notifications" -> {
                val pkg = ((args["packageName"] ?: args["package"]) as? String)
                    ?.trim()
                    ?.takeIf { it.isNotEmpty() }
                    ?: appContext.packageName
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                        putExtra(Settings.EXTRA_APP_PACKAGE, pkg)
                    }
                } else {
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$pkg"))
                }
            }
            else -> return Result.failure(IllegalArgumentException("Unsupported settings target '$page'."))
        }
        return startActivityNewTask(intent).map { "settings:$page" }
    }

    private fun currentPolicies(): PhonePolicies = try {
        policiesProvider()
    } catch (_: RuntimeException) {
        PhonePolicies.default()
    }

    private fun currentOwnPackage(): String = try {
        ownPackageProvider()
    } catch (_: RuntimeException) {
        ""
    }

    private fun checkPackageSafety(packageName: String): Result<Unit> {
        val verdict = safetyGate.checkPackageAccess(packageName, currentPolicies(), currentOwnPackage())
        return if (verdict is SafetyVerdict.DENY) {
            Result.failure(PhoneSafetyBlockException(verdict.code, verdict.message))
        } else {
            Result.success(Unit)
        }
    }

    private fun checkResolvedIntentSafety(
        intent: Intent,
        explicitPackage: String? = null,
    ): Result<Unit> {
        val pm = appContext.packageManager
        val resolvedPkg = resolveActivityPackage(pm, intent)
        val candidates = if (resolvedPkg == null || resolvedPkg in RESOLVER_PACKAGES) {
            queryActivities(pm, intent)
                .mapNotNull { it.activityInfo?.packageName?.trim()?.takeIf { pkg -> pkg.isNotEmpty() } }
                .distinct()
        } else {
            emptyList()
        }
        val verdict = checkCandidatePackagesSafety(
            resolvedPackage = resolvedPkg,
            candidatePackages = candidates,
            explicitPackage = explicitPackage,
            safetyGate = safetyGate,
            policies = currentPolicies(),
            ownPackage = currentOwnPackage(),
        )
        return if (verdict is SafetyVerdict.DENY) {
            Result.failure(PhoneSafetyBlockException(verdict.code, verdict.message))
        } else {
            Result.success(Unit)
        }
    }

    private fun resolveActivityPackage(pm: PackageManager, intent: Intent): String? {
        return try {
            val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.resolveActivity(
                    intent,
                    PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong()),
                )
            } else {
                @Suppress("DEPRECATION")
                pm.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)
            }
            info?.activityInfo?.packageName?.trim()?.takeIf { it.isNotEmpty() }
        } catch (_: Exception) {
            null
        }
    }

    private fun startActivityNewTask(intent: Intent): Result<Unit> = try {
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        appContext.startActivity(intent)
        Result.success(Unit)
    } catch (error: Exception) {
        Result.failure(error)
    }

    private fun isPackageInstalled(packageName: String): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                appContext.packageManager.getPackageInfo(
                    packageName,
                    PackageManager.PackageInfoFlags.of(0),
                )
            } else {
                @Suppress("DEPRECATION")
                appContext.packageManager.getPackageInfo(packageName, 0)
            }
            true
        } catch (_: PackageManager.NameNotFoundException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun queryActivities(pm: PackageManager, intent: Intent): List<ResolveInfo> {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.queryIntentActivities(intent, PackageManager.ResolveInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                pm.queryIntentActivities(intent, 0)
            }
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun resolveAliasPackages(needle: String): Set<String> {
        val result = LinkedHashSet<String>()
        for (entry in APP_ALIASES) {
            if (entry.aliases.any { it.equals(needle, ignoreCase = true) || needle.contains(it, ignoreCase = true) || it.contains(needle, ignoreCase = true) }) {
                result.addAll(entry.packages)
            }
        }
        return result
    }

    private fun matchScore(
        app: InstalledApp,
        needle: String,
        aliasPackages: Set<String>,
    ): Int {
        val labelLower = app.label.lowercase(Locale.ROOT)
        val pkgLower = app.packageName.lowercase(Locale.ROOT)
        return when {
            pkgLower == needle -> 100
            labelLower == needle -> 95
            app.packageName in aliasPackages -> 85
            labelLower.startsWith(needle) -> 75
            labelLower.contains(needle) -> 60
            pkgLower.contains(needle) -> 50
            matchesCategoryAlias(app, needle) -> 45
            else -> 0
        }
    }

    private fun matchesCategoryAlias(app: InstalledApp, needle: String): Boolean {
        val label = app.label.lowercase(Locale.ROOT)
        val pkg = app.packageName.lowercase(Locale.ROOT)
        return when {
            needle in BROWSER_ALIASES ->
                pkg in KNOWN_BROWSERS || label.contains("browser") || label.contains("浏览器") || label.contains("chrome")
            needle in CALENDAR_ALIASES ->
                pkg.contains("calendar") || label.contains("calendar") || label.contains("日历")
            needle in CLOCK_ALIASES ->
                pkg.contains("deskclock") || pkg.contains(".clock") || label.contains("clock") || label.contains("时钟") || label.contains("闹钟")
            needle in SETTINGS_ALIASES ->
                pkg == "com.android.settings" || label == "设置" || label == "settings"
            else -> false
        }
    }

    private fun asInt(raw: Any?): Int? = when (raw) {
        is Int -> raw
        is Long -> raw.toInt()
        is Number -> raw.toInt()
        is String -> raw.trim().toIntOrNull()
        else -> null
    }

    private fun asLong(raw: Any?): Long? = when (raw) {
        is Long -> raw
        is Int -> raw.toLong()
        is Number -> raw.toLong()
        is String -> raw.trim().toLongOrNull()
        else -> null
    }

    private fun asDouble(raw: Any?): Double? = when (raw) {
        is Double -> raw
        is Number -> raw.toDouble()
        is String -> raw.trim().toDoubleOrNull()
        else -> null
    }

    private data class AppAlias(
        val packages: List<String>,
        val aliases: List<String>,
    )

    companion object {
        private const val PKG_AMAP = "com.autonavi.minimap"
        private const val PKG_BAIDU_MAP = "com.baidu.BaiduMap"

        private val BLOCKED_URI_SCHEMES = setOf("file", "content", "javascript", "data", "android_asset")
        private val RESOLVER_PACKAGES = setOf("android", "com.android.intentresolver")

        internal fun checkCandidatePackagesSafety(
            resolvedPackage: String?,
            candidatePackages: List<String>,
            explicitPackage: String?,
            safetyGate: PhoneSafetyGate,
            policies: PhonePolicies,
            ownPackage: String,
        ): SafetyVerdict {
            if (!explicitPackage.isNullOrBlank()) {
                val explicitVerdict = safetyGate.checkPackageAccess(explicitPackage, policies, ownPackage)
                if (explicitVerdict is SafetyVerdict.DENY) return explicitVerdict
            }
            val resolved = resolvedPackage?.trim().orEmpty()
            if (resolved.isNotEmpty() && resolved !in RESOLVER_PACKAGES) {
                return safetyGate.checkPackageAccess(resolved, policies, ownPackage)
            }
            val normalizedCandidates = candidatePackages
                .map { it.trim() }
                .filter { it.isNotEmpty() && it !in RESOLVER_PACKAGES }
                .distinct()
            if (normalizedCandidates.isNotEmpty()) {
                val denials = normalizedCandidates.mapNotNull { pkg ->
                    safetyGate.checkPackageAccess(pkg, policies, ownPackage) as? SafetyVerdict.DENY
                }
                if (denials.size == normalizedCandidates.size) {
                    return denials.first()
                }
            }
            return SafetyVerdict.ALLOW
        }

        private val ALLOWED_GENERIC_ACTIONS = setOf(
            Intent.ACTION_VIEW,
            Intent.ACTION_DIAL,
            Intent.ACTION_SENDTO,
            Intent.ACTION_SEARCH,
        )

        private val BROWSER_ALIASES = setOf("浏览器", "browser", "chrome", "edge")
        private val CALENDAR_ALIASES = setOf("日历", "calendar")
        private val CLOCK_ALIASES = setOf("时钟", "闹钟", "clock", "alarm")
        private val SETTINGS_ALIASES = setOf("设置", "系统设置", "settings")

        private val KNOWN_BROWSERS = setOf(
            "com.android.chrome",
            "com.microsoft.emmx",
            "org.mozilla.firefox",
            "com.sec.android.app.sbrowser",
            "com.android.browser",
            "com.heytap.browser",
            "com.vivo.browser",
            "com.huawei.browser",
            "com.quark.browser",
            "com.UCMobile",
            "mark.via",
        )

        private val APP_ALIASES = listOf(
            AppAlias(listOf("com.tencent.mm"), listOf("微信", "wechat", "weixin", "wx")),
            AppAlias(listOf("com.sankuai.meituan"), listOf("美团", "meituan")),
            AppAlias(listOf("com.taobao.taobao"), listOf("淘宝", "taobao", "tb")),
            AppAlias(listOf("com.eg.android.AlipayGphone"), listOf("支付宝", "alipay", "zfb")),
            AppAlias(listOf(PKG_AMAP), listOf("高德地图", "高德", "amap", "gaode")),
            AppAlias(listOf(PKG_BAIDU_MAP), listOf("百度地图", "baidumap")),
            AppAlias(listOf("com.xingin.xhs"), listOf("小红书", "xhs", "xiaohongshu", "rednote")),
            AppAlias(listOf("com.ss.android.ugc.aweme"), listOf("抖音", "douyin")),
            AppAlias(listOf("tv.danmaku.bili"), listOf("b站", "哔哩哔哩", "bilibili", "bili")),
            AppAlias(listOf("com.jingdong.app.mall"), listOf("京东", "jd", "jingdong")),
            AppAlias(listOf("com.xunmeng.pinduoduo"), listOf("拼多多", "pdd", "pinduoduo")),
            AppAlias(listOf("com.sdu.didi.psnger"), listOf("滴滴", "滴滴出行", "didi")),
            AppAlias(listOf("ctrip.android.view"), listOf("携程", "携程旅行", "ctrip")),
            AppAlias(listOf("com.douban.frodo"), listOf("豆瓣", "douban")),
            AppAlias(listOf("me.ele"), listOf("饿了么", "eleme")),
            AppAlias(listOf("com.netease.cloudmusic"), listOf("网易云音乐", "网易云", "cloudmusic")),
            AppAlias(listOf("com.tencent.qqmusic"), listOf("qq音乐", "qqmusic")),
            AppAlias(listOf("com.ss.android.lark"), listOf("飞书", "feishu", "lark")),
            AppAlias(listOf("com.alibaba.android.rimet"), listOf("钉钉", "dingtalk")),
            AppAlias(listOf("com.tencent.mobileqq"), listOf("qq", "手机qq")),
            AppAlias(listOf("com.android.settings"), listOf("设置", "系统设置", "settings")),
        )
    }
}

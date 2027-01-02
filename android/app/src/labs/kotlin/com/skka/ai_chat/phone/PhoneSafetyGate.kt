package com.skka.ai_chat.phone

import java.util.Locale
import java.util.concurrent.atomic.AtomicLong

data class PhoneUnlocks(
    val systemPages: Boolean = false,
    val secretFields: Boolean = false,
    val ownApp: Boolean = false,
) {
    fun lifts(before: PhoneUnlocks): Boolean =
        (systemPages && !before.systemPages) ||
            (secretFields && !before.secretFields) ||
            (ownApp && !before.ownApp)

    fun toMap(): Map<String, Any> = mapOf(
        "systemPages" to systemPages,
        "secretFields" to secretFields,
        "ownApp" to ownApp,
    )

    companion object {
        fun fromMap(map: Map<*, *>?): PhoneUnlocks {
            if (map == null) return PhoneUnlocks()
            return PhoneUnlocks(
                systemPages = map["systemPages"] as? Boolean ?: false,
                secretFields = map["secretFields"] as? Boolean ?: false,
                ownApp = map["ownApp"] as? Boolean ?: false,
            )
        }
    }
}

data class PhonePolicies(
    val denyPackages: List<String> = PhoneSafetyGate.DEFAULT_DENY_PACKAGES,
    val confirmEveryWritePackages: List<String> = PhoneSafetyGate.DEFAULT_CONFIRM_EVERY_WRITE,
    val alwaysAllowEnabled: Boolean = false,
    val alwaysAllowPackages: List<String> = emptyList(),
    val autoDismissEnabled: Boolean = true,
    val unlocks: PhoneUnlocks = PhoneUnlocks(),
    val autoReturnAfterQuery: Boolean = false,
    val autoDegradeOnHighRisk: Boolean = false,
) {
    fun toMap(): Map<String, Any> = mapOf(
        "denyPackages" to denyPackages,
        "confirmEveryWritePackages" to confirmEveryWritePackages,
        "alwaysAllowEnabled" to alwaysAllowEnabled,
        "alwaysAllowPackages" to alwaysAllowPackages,
        "autoDismissEnabled" to autoDismissEnabled,
        "unlocks" to unlocks.toMap(),
        "autoReturnAfterQuery" to autoReturnAfterQuery,
        "autoDegradeOnHighRisk" to autoDegradeOnHighRisk,
    )

    companion object {
        fun default(): PhonePolicies = PhonePolicies()

        fun fromMap(map: Map<*, *>?): PhonePolicies {
            if (map == null) return default()
            return PhonePolicies(
                denyPackages = parsePackageList(map["denyPackages"])
                    ?: PhoneSafetyGate.DEFAULT_DENY_PACKAGES,
                confirmEveryWritePackages = parsePackageList(map["confirmEveryWritePackages"])
                    ?: PhoneSafetyGate.DEFAULT_CONFIRM_EVERY_WRITE,
                alwaysAllowEnabled = map["alwaysAllowEnabled"] as? Boolean ?: false,
                alwaysAllowPackages = parsePackageList(map["alwaysAllowPackages"]) ?: emptyList(),
                autoDismissEnabled = map["autoDismissEnabled"] as? Boolean ?: true,
                unlocks = PhoneUnlocks.fromMap(map["unlocks"] as? Map<*, *>),
                autoReturnAfterQuery = map["autoReturnAfterQuery"] as? Boolean ?: false,
                autoDegradeOnHighRisk = map["autoDegradeOnHighRisk"] as? Boolean ?: false,
            )
        }

        /**
         * Overlays fields from [map] onto [base].
         * Returns `null` if [isBusy] is true and the update attempts to lift any [PhoneUnlocks] flag.
         */
        fun update(map: Map<*, *>, base: PhonePolicies, isBusy: Boolean): PhonePolicies? {
            val unlocksMap = map["unlocks"] as? Map<*, *>
            val nextUnlocks = if (unlocksMap != null) {
                PhoneUnlocks(
                    systemPages = (unlocksMap["systemPages"] as? Boolean) ?: base.unlocks.systemPages,
                    secretFields = (unlocksMap["secretFields"] as? Boolean) ?: base.unlocks.secretFields,
                    ownApp = (unlocksMap["ownApp"] as? Boolean) ?: base.unlocks.ownApp,
                )
            } else {
                base.unlocks
            }

            if (isBusy && nextUnlocks.lifts(base.unlocks)) {
                return null
            }

            val nextDenyPackages = if (map.containsKey("denyPackages")) {
                parsePackageList(map["denyPackages"]) ?: base.denyPackages
            } else {
                base.denyPackages
            }
            if (isBusy && base.denyPackages.any { it !in nextDenyPackages }) {
                return null
            }

            return PhonePolicies(
                denyPackages = nextDenyPackages,
                confirmEveryWritePackages = if (map.containsKey("confirmEveryWritePackages")) {
                    parsePackageList(map["confirmEveryWritePackages"]) ?: base.confirmEveryWritePackages
                } else {
                    base.confirmEveryWritePackages
                },
                alwaysAllowEnabled = if (map.containsKey("alwaysAllowEnabled")) {
                    (map["alwaysAllowEnabled"] as? Boolean) ?: base.alwaysAllowEnabled
                } else {
                    base.alwaysAllowEnabled
                },
                alwaysAllowPackages = if (map.containsKey("alwaysAllowPackages")) {
                    parsePackageList(map["alwaysAllowPackages"]) ?: base.alwaysAllowPackages
                } else {
                    base.alwaysAllowPackages
                },
                autoDismissEnabled = if (map.containsKey("autoDismissEnabled")) {
                    (map["autoDismissEnabled"] as? Boolean) ?: base.autoDismissEnabled
                } else {
                    base.autoDismissEnabled
                },
                unlocks = nextUnlocks,
                autoReturnAfterQuery = if (map.containsKey("autoReturnAfterQuery")) {
                    (map["autoReturnAfterQuery"] as? Boolean) ?: base.autoReturnAfterQuery
                } else {
                    base.autoReturnAfterQuery
                },
                autoDegradeOnHighRisk = if (map.containsKey("autoDegradeOnHighRisk")) {
                    (map["autoDegradeOnHighRisk"] as? Boolean) ?: base.autoDegradeOnHighRisk
                } else {
                    base.autoDegradeOnHighRisk
                },
            )
        }

        private fun parsePackageList(raw: Any?): List<String>? {
            val list = raw as? List<*> ?: return null
            return list.mapNotNull { (it as? String)?.trim()?.takeIf { pkg -> pkg.isNotEmpty() } }
                .distinct()
        }
    }
}

sealed class SafetyVerdict {
    data object ALLOW : SafetyVerdict()
    data class NEED_CONFIRMATION(val reason: String) : SafetyVerdict()
    data class DENY(val code: String, val message: String) : SafetyVerdict()
    data class HANDOFF_REQUIRED(val code: String, val message: String) : SafetyVerdict()
}

internal class PhoneSafetyBlockException(
    val code: String,
    override val message: String,
) : SecurityException(message)

enum class TicketConsumeStatus {
    VALID,
    NOT_FOUND,
    EXPIRED,
    ALREADY_USED,
}

data class ActionTicket(
    val ticketId: String,
    val screenId: String,
    val elementId: Int? = null,
    val x: Int? = null,
    val y: Int? = null,
    val issuedAtMs: Long,
)

class ActionTicketCache(
    private val ttlMs: Long = PhoneSafetyGate.DEFAULT_TICKET_TTL_MS,
) {
    private data class Entry(
        val ticket: ActionTicket,
        var used: Boolean = false,
    )

    private val sequence = AtomicLong(0L)
    private val entries = LinkedHashMap<String, Entry>()

    @Synchronized
    fun issue(
        screenId: String,
        nowMs: Long,
        elementId: Int? = null,
        x: Int? = null,
        y: Int? = null,
    ): ActionTicket {
        pruneExpired(nowMs)
        val id = "t${sequence.incrementAndGet()}"
        val ticket = ActionTicket(
            ticketId = id,
            screenId = screenId,
            elementId = elementId,
            x = x,
            y = y,
            issuedAtMs = nowMs,
        )
        entries[id] = Entry(ticket)
        return ticket
    }

    @Synchronized
    fun consume(ticketId: String, nowMs: Long): TicketConsumeStatus {
        val entry = entries[ticketId] ?: return TicketConsumeStatus.NOT_FOUND
        if (entry.used) return TicketConsumeStatus.ALREADY_USED
        if (nowMs - entry.ticket.issuedAtMs > ttlMs || nowMs < entry.ticket.issuedAtMs) {
            return TicketConsumeStatus.EXPIRED
        }
        entry.used = true
        return TicketConsumeStatus.VALID
    }

    @Synchronized
    fun clear() {
        entries.clear()
    }

    private fun pruneExpired(nowMs: Long) {
        if (entries.size < 128) return
        val iterator = entries.entries.iterator()
        while (iterator.hasNext()) {
            val entry = iterator.next().value
            if (nowMs - entry.ticket.issuedAtMs > ttlMs * 4) {
                iterator.remove()
            }
        }
    }
}

sealed class ScreenTicketResult {
    data class Valid(val frame: ScreenFrame) : ScreenTicketResult()
    data class Invalid(val status: TicketConsumeStatus, val message: String) : ScreenTicketResult()
}

/**
 * Tracks captured screen frames and enforces single-use + TTL expiry for screen-referenced
 * element and coordinate actions.
 */
class ScreenTicketCache(
    private val ttlMs: Long = PhoneSafetyGate.DEFAULT_TICKET_TTL_MS,
    private val maxFrames: Int = 32,
) {
    private data class ScreenEntry(
        val frame: ScreenFrame,
        val issuedAtMs: Long,
        var consumed: Boolean = false,
    )

    private val entries = LinkedHashMap<String, ScreenEntry>()

    @Synchronized
    fun register(frame: ScreenFrame, nowMs: Long) {
        entries[frame.screenId] = ScreenEntry(frame = frame, issuedAtMs = nowMs)
        while (entries.size > maxFrames) {
            val oldestKey = entries.keys.firstOrNull() ?: break
            entries.remove(oldestKey)
        }
    }

    @Synchronized
    fun validate(screenId: String, nowMs: Long): ScreenTicketResult {
        val entry = entries[screenId]
            ?: return ScreenTicketResult.Invalid(
                TicketConsumeStatus.NOT_FOUND,
                "Unknown or stale screenId '$screenId'. Call phone_screen first.",
            )
        if (entry.consumed) {
            return ScreenTicketResult.Invalid(
                TicketConsumeStatus.ALREADY_USED,
                "Screen '$screenId' was already consumed by a prior action. Capture a fresh screen first.",
            )
        }
        if (nowMs - entry.issuedAtMs > ttlMs || nowMs < entry.issuedAtMs) {
            return ScreenTicketResult.Invalid(
                TicketConsumeStatus.EXPIRED,
                "Screen '$screenId' expired (TTL ${ttlMs}ms). Capture a fresh screen first.",
            )
        }
        return ScreenTicketResult.Valid(entry.frame)
    }

    @Synchronized
    fun consume(screenId: String, nowMs: Long, enforceTtl: Boolean = true): ScreenTicketResult {
        val entry = entries[screenId]
            ?: return ScreenTicketResult.Invalid(
                TicketConsumeStatus.NOT_FOUND,
                "Unknown or stale screenId '$screenId'. Call phone_screen first.",
            )
        if (entry.consumed) {
            return ScreenTicketResult.Invalid(
                TicketConsumeStatus.ALREADY_USED,
                "Screen '$screenId' was already consumed by a prior action. Capture a fresh screen first.",
            )
        }
        if (enforceTtl && (nowMs - entry.issuedAtMs > ttlMs || nowMs < entry.issuedAtMs)) {
            return ScreenTicketResult.Invalid(
                TicketConsumeStatus.EXPIRED,
                "Screen '$screenId' expired (TTL ${ttlMs}ms). Capture a fresh screen first.",
            )
        }
        entry.consumed = true
        return ScreenTicketResult.Valid(entry.frame)
    }

    @Synchronized
    fun invalidateAll() {
        entries.clear()
    }
}

class PhoneSafetyGate {
    fun isSystemPackage(packageName: String): Boolean {
        val normalized = packageName.trim()
        return normalized.isNotEmpty() && normalized in SYSTEM_PROTECTED_PACKAGES
    }

    fun isSecretElement(element: ScreenElement): Boolean {
        if (element.password) return true
        return matchesSecretPattern(element.text) ||
            matchesSecretPattern(element.contentDesc) ||
            matchesSecretPattern(element.viewId)
    }

    fun matchedSensitiveKeyword(element: ScreenElement): String? {
        return findSensitiveKeyword(element.text)
            ?: findSensitiveKeyword(element.contentDesc)
    }

    fun isSensitiveActionElement(element: ScreenElement): Boolean =
        matchedSensitiveKeyword(element) != null

    fun isBenignDismissElement(element: ScreenElement): Boolean {
        if (isSecretElement(element) || isSensitiveActionElement(element)) return false
        val candidates = listOf(element.text, element.contentDesc)
            .map { it.trim() }
            .filter { it.isNotEmpty() }
        if (candidates.isEmpty()) return false
        return candidates.any { candidate ->
            BENIGN_DISMISS_LABELS.any { label ->
                candidate.equals(label, ignoreCase = true)
            }
        }
    }

    fun checkPackageAccess(
        packageName: String,
        policies: PhonePolicies,
        ownPackage: String,
    ): SafetyVerdict {
        val pkg = packageName.trim()
        if (pkg.isEmpty()) {
            return SafetyVerdict.DENY(
                code = PhoneErrorCodes.DENIED_PACKAGE,
                message = "Target package is unknown or empty; access is blocked by safety policy.",
            )
        }

        if (pkg in policies.denyPackages) {
            return SafetyVerdict.DENY(
                code = PhoneErrorCodes.DENIED_PACKAGE,
                message = "Access to package '$pkg' is blocked by safety policy.",
            )
        }
        if (ownPackage.isNotBlank() && pkg == ownPackage && !policies.unlocks.ownApp) {
            return SafetyVerdict.DENY(
                code = PhoneErrorCodes.OWN_APP_BLOCKED,
                message = "Automating own app '$pkg' is blocked unless ownApp unlock is enabled.",
            )
        }
        if (isSystemPackage(pkg) && !policies.unlocks.systemPages) {
            return SafetyVerdict.DENY(
                code = PhoneErrorCodes.SYSTEM_PAGE_BLOCKED,
                message = "System/security page '$pkg' is blocked unless systemPages unlock is enabled.",
            )
        }
        return SafetyVerdict.ALLOW
    }

    fun checkRead(
        frame: ScreenFrame,
        policies: PhonePolicies,
        ownPackage: String,
    ): SafetyVerdict {
        val pkgVerdict = checkPackageAccess(frame.packageName, policies, ownPackage)
        if (pkgVerdict !is SafetyVerdict.ALLOW) return pkgVerdict

        if (frame.secureWindow) {
            return SafetyVerdict.HANDOFF_REQUIRED(
                code = PhoneErrorCodes.SECURE_WINDOW_HANDOFF,
                message = "Foreground window in '${frame.packageName}' is protected (FLAG_SECURE). User handoff required.",
            )
        }
        return SafetyVerdict.ALLOW
    }

    fun checkWrite(
        frame: ScreenFrame,
        targetElement: ScreenElement?,
        textToType: String?,
        policies: PhonePolicies,
        ownPackage: String,
        approvedAppsInRun: Set<String>,
    ): SafetyVerdict {
        val readVerdict = checkRead(frame, policies, ownPackage)
        if (readVerdict !is SafetyVerdict.ALLOW) return readVerdict

        // Hard rule: secret fields (passwords, OTP, payment PINs) unless explicitly unlocked.
        if (!policies.unlocks.secretFields) {
            if (targetElement != null && isSecretElement(targetElement)) {
                return SafetyVerdict.DENY(
                    code = PhoneErrorCodes.SECRET_FIELD_BLOCKED,
                    message = "Interaction with protected secret/password/OTP field is blocked unless secretFields unlock is enabled.",
                )
            }
            if (targetElement == null && textToType != null) {
                val hasSecretFieldOnScreen = frame.elements.any { el ->
                    el.password || (el.editable && isSecretElement(el))
                }
                if (hasSecretFieldOnScreen) {
                    return SafetyVerdict.DENY(
                        code = PhoneErrorCodes.SECRET_FIELD_BLOCKED,
                        message = "Screen contains a protected secret/password/OTP field; specify an explicit non-secret target or enable secretFields unlock.",
                    )
                }
            }
        }

        // Sensitive actions ALWAYS require confirmation, regardless of alwaysAllow or prior app approval.
        if (targetElement != null) {
            val sensitiveKeyword = matchedSensitiveKeyword(targetElement)
            if (sensitiveKeyword != null) {
                return SafetyVerdict.NEED_CONFIRMATION(
                    reason = "检测到高风险操作「$sensitiveKeyword」，请确认是否继续执行。",
                )
            }
        }

        val isAlwaysAllowed = policies.alwaysAllowEnabled &&
            frame.packageName in policies.alwaysAllowPackages

        // High-stakes banking/wallet/payment/system apps require confirmation on every write unless explicitly always-allowed.
        if (frame.packageName in policies.confirmEveryWritePackages && !isAlwaysAllowed) {
            return SafetyVerdict.NEED_CONFIRMATION(
                reason = "当前处于高敏感金融或系统应用中，此次操作需要你确认后才能继续。",
            )
        }

        return SafetyVerdict.ALLOW
    }

    fun isHighRiskForDelegation(
        frame: ScreenFrame,
        targetElement: ScreenElement?,
        policies: PhonePolicies,
        ownPackage: String,
    ): Boolean {
        val pkg = frame.packageName.trim()
        if (pkg.isEmpty()) return true
        if (frame.secureWindow) return true
        if (pkg in policies.denyPackages) return true
        if (isSystemPackage(pkg)) return true
        if (ownPackage.isNotBlank() && pkg == ownPackage && !policies.unlocks.ownApp) return true
        if (pkg in policies.confirmEveryWritePackages) return true
        if (targetElement != null && (isSecretElement(targetElement) || isSensitiveActionElement(targetElement))) {
            return true
        }
        if (targetElement == null && frame.elements.any { it.password || (it.editable && isSecretElement(it)) }) {
            return true
        }
        return false
    }

    fun findElementAtCoordinate(frame: ScreenFrame, x: Int, y: Int): ScreenElement? {
        val matching = frame.elements.filter { it.bounds.contains(x, y) }
        if (matching.isEmpty()) return null
        // Prefer secret or sensitive elements if overlapping, then smallest bounding box.
        return matching.minWith(
            compareBy<ScreenElement>(
                { !isSecretElement(it) },
                { !isSensitiveActionElement(it) },
                { it.bounds.area() },
            ),
        )
    }

    companion object {
        const val DEFAULT_TICKET_TTL_MS = 15_000L

        val SYSTEM_PROTECTED_PACKAGES: Set<String> = setOf(
            "com.android.settings",
            "com.android.permissioncontroller",
            "com.google.android.permissioncontroller",
            "com.android.packageinstaller",
            "com.google.android.packageinstaller",
            "com.miui.securitycenter",
            "com.huawei.systemmanager",
            "com.coloros.safecenter",
            "com.vivo.permissionmanager",
            "com.android.systemui",
        )

        val DEFAULT_DENY_PACKAGES: List<String> = listOf(
            "com.agilebits.onepassword",
            "com.x8bit.bitwarden",
            "com.lastpass.lpandroid",
            "keepass2android.keepass2android",
            "com.google.android.apps.authenticator2",
            "com.azure.authenticator",
        )

        val DEFAULT_CONFIRM_EVERY_WRITE: List<String> = listOf(
            "com.eg.android.AlipayGphone",
            "com.unionpay",
            "com.google.android.apps.walletnfcrel",
            "com.icbc",
            "com.chinamworld.main",
            "com.chinamworld.bocmbci",
            "com.android.bankabc",
            "cmb.pb",
            "com.bankcomm.Bankcomm",
            "com.pingan.paces.ccms",
            "com.android.settings",
        )

        val SENSITIVE_ACTION_KEYWORDS: List<String> = listOf(
            "支付",
            "付款",
            "确认支付",
            "确认付款",
            "立即支付",
            "下单",
            "提交订单",
            "确认下单",
            "转账",
            "确认转账",
            "发红包",
            "发送",
            "确认发送",
            "删除",
            "确认删除",
            "清空",
            "注销",
            "卸载",
            "授权",
            "确认授权",
            "Pay",
            "Place order",
            "Submit order",
            "Confirm payment",
            "Confirm order",
            "Confirm delete",
            "Purchase",
            "Transfer",
            "Send",
            "Delete",
            "Uninstall",
        )

        val SECRET_FIELD_KEYWORDS: List<String> = listOf(
            "密码",
            "支付密码",
            "验证码",
            "短信验证码",
            "动态码",
            "password",
            "passcode",
            "otp",
            "verification code",
            "cvv",
            "pin",
        )

        val BENIGN_DISMISS_LABELS: List<String> = listOf(
            "跳过",
            "跳过广告",
            "以后再说",
            "暂不更新",
            "稍后再说",
            "关闭广告",
            "知道了",
            "不用了",
            "暂不登录",
            "Skip",
            "Not now",
            "No thanks",
            "Got it",
            "Dismiss",
        )

        private val CAMEL_SPLIT_REGEX = Regex("([a-z])([A-Z])")
        private val NON_ALNUM_REGEX = Regex("[^a-z0-9]+")

        private fun isAsciiPhrase(keyword: String): Boolean =
            keyword.all { it.code < 128 }

        private fun tokenizeIdentifier(raw: String): String {
            val splitCamel = CAMEL_SPLIT_REGEX.replace(raw, "$1 $2")
            return NON_ALNUM_REGEX.replace(splitCamel.lowercase(Locale.ROOT), " ").trim()
        }

        private fun matchesAsciiPhrase(normalizedTokens: String, phrase: String): Boolean {
            val target = phrase.lowercase(Locale.ROOT).trim()
            if (normalizedTokens.isEmpty() || target.isEmpty()) return false
            return " $normalizedTokens ".contains(" $target ")
        }

        fun matchesSecretPattern(value: String): Boolean {
            val trimmed = value.trim()
            if (trimmed.isEmpty()) return false
            val tokens = tokenizeIdentifier(trimmed)
            for (keyword in SECRET_FIELD_KEYWORDS) {
                if (isAsciiPhrase(keyword)) {
                    if (matchesAsciiPhrase(tokens, keyword)) return true
                } else {
                    if (trimmed.contains(keyword)) return true
                }
            }
            return false
        }

        fun findSensitiveKeyword(value: String): String? {
            val trimmed = value.trim()
            if (trimmed.isEmpty()) return null
            val tokens = tokenizeIdentifier(trimmed)
            // Prefer longer/more specific keywords first when matching.
            for (keyword in SENSITIVE_ACTION_KEYWORDS.sortedByDescending { it.length }) {
                if (isAsciiPhrase(keyword)) {
                    if (matchesAsciiPhrase(tokens, keyword)) return keyword
                } else {
                    if (trimmed.contains(keyword)) return keyword
                }
            }
            return null
        }
    }
}

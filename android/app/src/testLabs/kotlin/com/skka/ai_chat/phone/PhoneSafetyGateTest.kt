package com.skka.ai_chat.phone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PhoneSafetyGateTest {
    private val gate = PhoneSafetyGate()
    private val ownPackage = "com.skka.ai_chat.labs"

    @Test
    fun hardRulesBlockSystemPagesOwnAppDenyPackagesAndSecureWindow() {
        val policies = PhonePolicies.default()

        // System pages blocked by default.
        for (sysPkg in listOf(
            "com.android.settings",
            "com.android.permissioncontroller",
            "com.google.android.permissioncontroller",
            "com.android.packageinstaller",
            "com.miui.securitycenter",
            "com.android.systemui",
        )) {
            val verdict = gate.checkRead(FakePhoneDriver.sampleFrame(packageName = sysPkg), policies, ownPackage)
            assertTrue("Expected DENY for $sysPkg", verdict is SafetyVerdict.DENY)
            assertEquals(PhoneErrorCodes.SYSTEM_PAGE_BLOCKED, (verdict as SafetyVerdict.DENY).code)
        }

        // Own app blocked by default.
        val ownVerdict = gate.checkRead(FakePhoneDriver.sampleFrame(packageName = ownPackage), policies, ownPackage)
        assertTrue(ownVerdict is SafetyVerdict.DENY)
        assertEquals(PhoneErrorCodes.OWN_APP_BLOCKED, (ownVerdict as SafetyVerdict.DENY).code)

        // Deny package blocked even with all unlocks enabled.
        val allUnlocked = policies.copy(
            denyPackages = listOf("com.bank.secret"),
            unlocks = PhoneUnlocks(systemPages = true, secretFields = true, ownApp = true),
        )
        val denyVerdict = gate.checkRead(FakePhoneDriver.sampleFrame(packageName = "com.bank.secret"), allUnlocked, ownPackage)
        assertTrue(denyVerdict is SafetyVerdict.DENY)
        assertEquals(PhoneErrorCodes.DENIED_PACKAGE, (denyVerdict as SafetyVerdict.DENY).code)

        // System and own app allowed when explicitly unlocked.
        val sysUnlocked = gate.checkRead(FakePhoneDriver.sampleFrame(packageName = "com.android.settings"), allUnlocked, ownPackage)
        assertEquals(SafetyVerdict.ALLOW, sysUnlocked)
        val ownUnlocked = gate.checkRead(FakePhoneDriver.sampleFrame(packageName = ownPackage), allUnlocked, ownPackage)
        assertEquals(SafetyVerdict.ALLOW, ownUnlocked)

        // FLAG_SECURE triggers HANDOFF_REQUIRED on both read and write.
        val secureFrame = FakePhoneDriver.sampleFrame(packageName = "com.example.shop", secureWindow = true)
        val secureRead = gate.checkRead(secureFrame, policies, ownPackage)
        assertTrue(secureRead is SafetyVerdict.HANDOFF_REQUIRED)
        assertEquals(PhoneErrorCodes.SECURE_WINDOW_HANDOFF, (secureRead as SafetyVerdict.HANDOFF_REQUIRED).code)

        val secureWrite = gate.checkWrite(secureFrame, secureFrame.elements.first(), null, policies, ownPackage, setOf("com.example.shop"))
        assertTrue(secureWrite is SafetyVerdict.HANDOFF_REQUIRED)
    }

    @Test
    fun secretFieldsBlockedUnlessUnlocked() {
        val policies = PhonePolicies.default()
        val secretElements = listOf(
            FakePhoneDriver.elem(1, text = "123456", password = true, editable = true),
            FakePhoneDriver.elem(2, text = "请输入支付密码", editable = true),
            FakePhoneDriver.elem(3, contentDesc = "短信验证码", editable = true),
            FakePhoneDriver.elem(4, viewId = "com.example:id/input_otp_code", editable = true),
            FakePhoneDriver.elem(5, viewId = "com.example:id/userPin", editable = true),
            FakePhoneDriver.elem(6, text = "Enter CVV", editable = true),
        )
        for (el in secretElements) {
            val frame = FakePhoneDriver.sampleFrame(elements = listOf(el))
            val verdict = gate.checkWrite(frame, el, "999999", policies, ownPackage, setOf("com.example.shop"))
            assertTrue("Expected DENY for secret element $el", verdict is SafetyVerdict.DENY)
            assertEquals(PhoneErrorCodes.SECRET_FIELD_BLOCKED, (verdict as SafetyVerdict.DENY).code)
        }

        // Non-secret word containing 'pin' substring ("shopping") must NOT falsely match secret field.
        val benignEl = FakePhoneDriver.elem(7, text = "shopping list", viewId = "com.example:id/shopping_box", editable = true)
        assertFalse(gate.isSecretElement(benignEl))

        // Typing without targetElement when only editable field on screen is secret is still blocked.
        val singleSecretFrame = FakePhoneDriver.sampleFrame(elements = listOf(secretElements.first()))
        val blindTypeVerdict = gate.checkWrite(singleSecretFrame, null, "123456", policies, ownPackage, setOf("com.example.shop"))
        assertTrue(blindTypeVerdict is SafetyVerdict.DENY)
        assertEquals(PhoneErrorCodes.SECRET_FIELD_BLOCKED, (blindTypeVerdict as SafetyVerdict.DENY).code)

        // Allowed when secretFields unlock is enabled and app is approved.
        val unlockedPolicies = policies.copy(unlocks = PhoneUnlocks(secretFields = true))
        val unlockedVerdict = gate.checkWrite(
            singleSecretFrame,
            secretElements.first(),
            "123456",
            unlockedPolicies,
            ownPackage,
            setOf("com.example.shop"),
        )
        assertEquals(SafetyVerdict.ALLOW, unlockedVerdict)
    }

    @Test
    fun policyUnlocksCannotLiftWhileBusy() {
        val base = PhonePolicies.default()
        val liftAttempt = mapOf(
            "unlocks" to mapOf("systemPages" to true),
        )

        // Rejected while busy.
        assertNull(PhonePolicies.update(liftAttempt, base, isBusy = true))

        // Allowed when idle.
        val lifted = PhonePolicies.update(liftAttempt, base, isBusy = false)
        assertNotNull(lifted)
        assertTrue(lifted!!.unlocks.systemPages)
        assertTrue(lifted.unlocks.lifts(base.unlocks))

        // Tightening (disabling an unlock) IS allowed while busy.
        val tightenAttempt = mapOf(
            "unlocks" to mapOf("systemPages" to false),
        )
        val tightened = PhonePolicies.update(tightenAttempt, lifted, isBusy = true)
        assertNotNull(tightened)
        assertFalse(tightened!!.unlocks.systemPages)

        // Round-trip serialization preserves fields.
        val roundTripped = PhonePolicies.fromMap(lifted.toMap())
        assertEquals(lifted, roundTripped)
    }

    @Test
    fun denyPackagesCannotBeWeakenedWhileBusy() {
        val base = PhonePolicies.default()
        val removedOne = base.denyPackages.drop(1)
        assertTrue(removedOne.size < base.denyPackages.size)

        // Removing a denied package while busy is rejected.
        assertNull(PhonePolicies.update(mapOf("denyPackages" to removedOne), base, isBusy = true))

        // Adding a denied package while busy (tightening) IS allowed.
        val addedOne = base.denyPackages + "com.extra.vault"
        val tightened = PhonePolicies.update(mapOf("denyPackages" to addedOne), base, isBusy = true)
        assertNotNull(tightened)
        assertTrue("com.extra.vault" in tightened!!.denyPackages)

        // Removing a denied package when idle IS allowed.
        val relaxed = PhonePolicies.update(mapOf("denyPackages" to removedOne), base, isBusy = false)
        assertNotNull(relaxed)
        assertEquals(removedOne, relaxed!!.denyPackages)
    }

    @Test
    fun emptyPackageNameFailsClosedAndMultiFieldSecretBlocksBlindTyping() {
        val policies = PhonePolicies.default()

        // Empty or blank package name must fail closed (never ALLOW).
        val emptyPkgVerdict = gate.checkPackageAccess("", policies, ownPackage)
        assertTrue(emptyPkgVerdict is SafetyVerdict.DENY)
        assertEquals(PhoneErrorCodes.DENIED_PACKAGE, (emptyPkgVerdict as SafetyVerdict.DENY).code)

        val blankReadVerdict = gate.checkRead(FakePhoneDriver.sampleFrame(packageName = "   "), policies, ownPackage)
        assertTrue(blankReadVerdict is SafetyVerdict.DENY)
        assertEquals(PhoneErrorCodes.DENIED_PACKAGE, (blankReadVerdict as SafetyVerdict.DENY).code)

        // Multi-field login screen (username + password): blind typing (targetElement == null) must be blocked.
        val userField = FakePhoneDriver.elem(1, text = "Username", viewId = "com.example.shop:id/username", editable = true)
        val passField = FakePhoneDriver.elem(2, text = "Password", viewId = "com.example.shop:id/password", password = true, editable = true)
        val loginFrame = FakePhoneDriver.sampleFrame(elements = listOf(userField, passField))

        val blindMultiField = gate.checkWrite(loginFrame, null, "alice", policies, ownPackage, setOf("com.example.shop"))
        assertTrue(blindMultiField is SafetyVerdict.DENY)
        assertEquals(PhoneErrorCodes.SECRET_FIELD_BLOCKED, (blindMultiField as SafetyVerdict.DENY).code)

        // Explicitly targeting the non-secret username field remains allowed!
        val targetedUser = gate.checkWrite(loginFrame, userField, "alice", policies, ownPackage, setOf("com.example.shop"))
        assertEquals(SafetyVerdict.ALLOW, targetedUser)
    }

    @Test
    fun tieredConfirmationEliminatesEverydayFatigueWhileProtectingPaymentsAndIrreversibleActions() {
        val shopPkg = "com.example.shop"
        val meituanPkg = "com.sankuai.meituan"
        val wechatPkg = "com.tencent.mm"
        val alipayPkg = "com.eg.android.AlipayGphone"
        val unionPayPkg = "com.unionpay"
        val walletPkg = "com.google.android.apps.walletnfcrel"

        val searchBtn = FakePhoneDriver.elem(1, text = "搜索附近咖啡")
        val payBtn = FakePhoneDriver.elem(2, text = "立即支付 ¥88")
        val sendBtn = FakePhoneDriver.elem(3, text = "Send Message")
        val deleteBtn = FakePhoneDriver.elem(4, text = "删除记录")
        val displayBtn = FakePhoneDriver.elem(5, text = "Display Settings")

        val basePolicies = PhonePolicies.default()

        // Everyday browse/content/shopping/social apps must NOT be in confirmEveryWritePackages.
        for (everydayPkg in listOf(
            "com.sankuai.meituan",
            "com.taobao.taobao",
            "com.tencent.mm",
            "com.ss.android.ugc.aweme",
            "com.jingdong.app.mall",
            "com.xunmeng.pinduoduo",
        )) {
            assertFalse(
                "Everyday app $everydayPkg should not be in DEFAULT_CONFIRM_EVERY_WRITE",
                everydayPkg in basePolicies.confirmEveryWritePackages,
            )
        }

        // Genuine payment/wallet/system-security packages stay in confirmEveryWritePackages.
        assertTrue(alipayPkg in basePolicies.confirmEveryWritePackages)
        assertTrue(unionPayPkg in basePolicies.confirmEveryWritePackages)
        assertTrue(walletPkg in basePolicies.confirmEveryWritePackages)
        assertTrue("com.android.settings" in basePolicies.confirmEveryWritePackages)

        // Normal search/browse taps in Meituan, WeChat, and Shop Demo execute WITHOUT confirmation fatigue.
        val meituanFrame = FakePhoneDriver.sampleFrame(packageName = meituanPkg, elements = listOf(searchBtn, payBtn, deleteBtn))
        val wechatFrame = FakePhoneDriver.sampleFrame(packageName = wechatPkg, elements = listOf(searchBtn, sendBtn, deleteBtn))
        val shopFrame = FakePhoneDriver.sampleFrame(packageName = shopPkg, elements = listOf(searchBtn, payBtn, sendBtn, displayBtn))

        assertEquals(SafetyVerdict.ALLOW, gate.checkWrite(meituanFrame, searchBtn, null, basePolicies, ownPackage, emptySet()))
        assertEquals(SafetyVerdict.ALLOW, gate.checkWrite(wechatFrame, searchBtn, null, basePolicies, ownPackage, emptySet()))
        assertEquals(SafetyVerdict.ALLOW, gate.checkWrite(shopFrame, searchBtn, null, basePolicies, ownPackage, emptySet()))

        // "Display", "Confirm filter", "Submit draft", and cart preview "去结算" must not interrupt normal flow.
        assertNull(gate.matchedSensitiveKeyword(displayBtn))
        assertEquals(SafetyVerdict.ALLOW, gate.checkWrite(shopFrame, displayBtn, null, basePolicies, ownPackage, emptySet()))
        for (benignLabel in listOf("Confirm filter", "Submit draft", "去结算", "允许使用位置筛选")) {
            val btn = FakePhoneDriver.elem(9, text = benignLabel)
            assertNull("Expected '$benignLabel' not to trigger confirmation", gate.matchedSensitiveKeyword(btn))
        }
        assertTrue(gate.isBenignDismissElement(FakePhoneDriver.elem(10, text = "No thanks")))
        assertTrue(gate.isBenignDismissElement(FakePhoneDriver.elem(11, text = "知道了")))

        // Irreversible/sensitive keywords ALWAYS require confirmation across ALL apps, even with alwaysAllow!
        val alwaysAllowPolicies = basePolicies.copy(
            alwaysAllowEnabled = true,
            alwaysAllowPackages = listOf(shopPkg, meituanPkg, wechatPkg, alipayPkg),
        )
        assertTrue(
            gate.checkWrite(meituanFrame, payBtn, null, alwaysAllowPolicies, ownPackage, setOf(meituanPkg))
                is SafetyVerdict.NEED_CONFIRMATION,
        )
        assertTrue(
            gate.checkWrite(wechatFrame, deleteBtn, null, alwaysAllowPolicies, ownPackage, setOf(wechatPkg))
                is SafetyVerdict.NEED_CONFIRMATION,
        )
        assertTrue(
            gate.checkWrite(shopFrame, sendBtn, null, alwaysAllowPolicies, ownPackage, setOf(shopPkg))
                is SafetyVerdict.NEED_CONFIRMATION,
        )

        // Genuine payment/wallet apps (Alipay) require confirmation on every write unless explicitly always-allowed.
        val alipayFrame = FakePhoneDriver.sampleFrame(packageName = alipayPkg, elements = listOf(searchBtn, payBtn))
        val alipayWrite = gate.checkWrite(alipayFrame, searchBtn, null, basePolicies, ownPackage, setOf(alipayPkg))
        assertTrue(alipayWrite is SafetyVerdict.NEED_CONFIRMATION)

        // When user explicitly configures alwaysAllowEnabled + includes Alipay, non-sensitive writes are allowed,
        // while sensitive keywords STILL require confirmation.
        assertEquals(
            SafetyVerdict.ALLOW,
            gate.checkWrite(alipayFrame, searchBtn, null, alwaysAllowPolicies, ownPackage, emptySet()),
        )
        assertTrue(
            gate.checkWrite(alipayFrame, payBtn, null, alwaysAllowPolicies, ownPackage, setOf(alipayPkg))
                is SafetyVerdict.NEED_CONFIRMATION,
        )
    }

    @Test
    fun policiesSerializeAutoReturnAfterQueryAndAutoDegradeOnHighRisk() {
        val base = PhonePolicies.default()
        assertFalse(base.autoReturnAfterQuery)
        assertFalse(base.autoDegradeOnHighRisk)

        val updated = PhonePolicies.update(
            mapOf(
                "autoReturnAfterQuery" to true,
                "autoDegradeOnHighRisk" to true,
            ),
            base = base,
            isBusy = false,
        )
        assertNotNull(updated)
        assertTrue(updated!!.autoReturnAfterQuery)
        assertTrue(updated.autoDegradeOnHighRisk)

        val roundTripped = PhonePolicies.fromMap(updated.toMap())
        assertEquals(updated, roundTripped)
        assertTrue(roundTripped.autoReturnAfterQuery)
        assertTrue(roundTripped.autoDegradeOnHighRisk)
    }

    @Test
    fun actionTicketAndScreenTicketEnforceSingleUseAndTtl() {
        val actionCache = ActionTicketCache(ttlMs = 15_000L)
        val t1 = actionCache.issue(screenId = "s1", nowMs = 1_000L, x = 100, y = 200)
        assertEquals(TicketConsumeStatus.VALID, actionCache.consume(t1.ticketId, nowMs = 5_000L))
        // Replay rejected.
        assertEquals(TicketConsumeStatus.ALREADY_USED, actionCache.consume(t1.ticketId, nowMs = 5_001L))

        val t2 = actionCache.issue(screenId = "s2", nowMs = 1_000L, elementId = 3)
        // Expired after 15_000ms TTL.
        assertEquals(TicketConsumeStatus.EXPIRED, actionCache.consume(t2.ticketId, nowMs = 16_001L))
        assertEquals(TicketConsumeStatus.NOT_FOUND, actionCache.consume("missing", nowMs = 2_000L))

        val screenCache = ScreenTicketCache(ttlMs = 15_000L)
        val frame = FakePhoneDriver.sampleFrame().copy(screenId = "s10")
        screenCache.register(frame, nowMs = 1_000L)
        assertTrue(screenCache.validate("s10", nowMs = 16_000L) is ScreenTicketResult.Valid)
        assertTrue(screenCache.consume("s10", nowMs = 16_000L) is ScreenTicketResult.Valid)
        val replay = screenCache.validate("s10", nowMs = 16_000L)
        assertTrue(replay is ScreenTicketResult.Invalid)
        assertEquals(TicketConsumeStatus.ALREADY_USED, (replay as ScreenTicketResult.Invalid).status)
    }
}

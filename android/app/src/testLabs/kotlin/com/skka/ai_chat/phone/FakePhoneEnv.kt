package com.skka.ai_chat.phone

internal class FakePhoneDriver : PhoneDriver {
    var currentFrame: ScreenFrame = sampleFrame()
    var ocrFrameProvider: ((ScreenFrame) -> ScreenFrame)? = null
    var onCapture: ((allowOcr: Boolean, includeDetails: Boolean) -> ScreenFrame?)? = null
    var installedApps: List<InstalledApp> = listOf(
        InstalledApp("Shop Demo", "com.example.shop"),
        InstalledApp("WeChat", "com.tencent.mm"),
        InstalledApp("Settings", "com.android.settings"),
    )

    var onLaunchApp: ((String) -> Result<String>)? = null
    var onOpenUrl: ((String) -> Result<Unit>)? = null
    var onLaunchIntent: ((String, Map<String, Any?>) -> Result<String>)? = null
    var onTapNode: ((ScreenElement, Boolean) -> Result<Unit>)? = null
    var onTapCoordinate: ((Int, Int, Boolean) -> Result<Unit>)? = null
    var onTypeText: ((ScreenElement?, String, Boolean) -> Result<String>)? = null
    var onScroll: ((ScreenElement?, String) -> Result<Boolean>)? = null
    var onPressKey: ((String) -> Result<Unit>)? = null
    var visualScreenshotProvider: ((List<ScreenElement>, Boolean) -> ScreenshotImage?)? = null

    val recordedCalls = mutableListOf<String>()
    val captureOcrFlags = mutableListOf<Boolean>()

    override fun captureScreen(allowOcr: Boolean, includeDetails: Boolean): ScreenFrame? {
        recordedCalls.add("captureScreen(ocr=$allowOcr,detail=$includeDetails)")
        captureOcrFlags.add(allowOcr)
        onCapture?.let { return it(allowOcr, includeDetails) }
        val base = currentFrame
        if (allowOcr && ocrFrameProvider != null) {
            return ocrFrameProvider!!.invoke(base)
        }
        return base
    }

    override fun captureVisualScreenshot(
        elements: List<ScreenElement>,
        drawSomLabels: Boolean,
    ): ScreenshotImage? {
        recordedCalls.add("captureVisualScreenshot(count=${elements.size},som=$drawSomLabels)")
        return visualScreenshotProvider?.invoke(elements, drawSomLabels)
    }

    override fun listInstalledApps(query: String?): List<InstalledApp> {
        recordedCalls.add("listInstalledApps(query=$query)")
        if (query.isNullOrBlank()) return installedApps
        return installedApps.filter {
            it.label.contains(query, ignoreCase = true) ||
                it.packageName.contains(query, ignoreCase = true)
        }
    }

    override fun launchApp(appQuery: String): Result<String> {
        recordedCalls.add("launchApp($appQuery)")
        onLaunchApp?.let { return it(appQuery) }
        val match = installedApps.firstOrNull {
            it.packageName.equals(appQuery, ignoreCase = true) ||
                it.label.equals(appQuery, ignoreCase = true)
        }
        val pkg = match?.packageName ?: appQuery
        currentFrame = currentFrame.copy(packageName = pkg)
        return Result.success(pkg)
    }

    override fun openUrl(url: String): Result<Unit> {
        recordedCalls.add("openUrl($url)")
        onOpenUrl?.let { return it(url) }
        return Result.success(Unit)
    }

    override fun launchIntent(kind: String, args: Map<String, Any?>): Result<String> {
        recordedCalls.add("launchIntent($kind)")
        onLaunchIntent?.let { return it(kind, args) }
        return Result.success("launched:$kind")
    }

    override fun tapNode(element: ScreenElement, longPress: Boolean): Result<Unit> {
        recordedCalls.add("tapNode(id=${element.id},text=${element.text},long=$longPress)")
        onTapNode?.let { return it(element, longPress) }
        return Result.success(Unit)
    }

    override fun tapCoordinate(x: Int, y: Int, longPress: Boolean): Result<Unit> {
        recordedCalls.add("tapCoordinate($x,$y,long=$longPress)")
        onTapCoordinate?.let { return it(x, y, longPress) }
        return Result.success(Unit)
    }

    override fun typeText(element: ScreenElement?, text: String, submit: Boolean): Result<String> {
        recordedCalls.add("typeText(id=${element?.id},text=$text,submit=$submit)")
        onTypeText?.let { return it(element, text, submit) }
        return Result.success("typed:${text.length}")
    }

    override fun scroll(element: ScreenElement?, direction: String): Result<Boolean> {
        recordedCalls.add("scroll(id=${element?.id},dir=$direction)")
        onScroll?.let { return it(element, direction) }
        return Result.success(true)
    }

    override fun pressKey(key: String): Result<Unit> {
        recordedCalls.add("pressKey($key)")
        onPressKey?.let { return it(key) }
        return Result.success(Unit)
    }

    companion object {
        fun elem(
            id: Int,
            text: String = "",
            contentDesc: String = "",
            viewId: String = "",
            role: String = "Button",
            clickable: Boolean = true,
            editable: Boolean = false,
            scrollable: Boolean = false,
            checkable: Boolean = false,
            checked: Boolean = false,
            password: Boolean = false,
            bounds: RectBounds = RectBounds(10, id * 100, 300, id * 100 + 80),
            source: ElementSource = ElementSource.A11Y,
        ): ScreenElement = ScreenElement(
            id = id,
            text = text,
            contentDesc = contentDesc,
            viewId = viewId,
            role = role,
            clickable = clickable,
            editable = editable,
            scrollable = scrollable,
            checkable = checkable,
            checked = checked,
            password = password,
            bounds = bounds,
            source = source,
        )

        fun sampleFrame(
            packageName: String = "com.example.shop",
            elements: List<ScreenElement> = listOf(
                elem(1, text = "Search", viewId = "com.example.shop:id/search_input", role = "EditText", editable = true),
                elem(2, text = "Go", viewId = "com.example.shop:id/btn_go", role = "Button"),
                elem(3, text = "Coffee Beans", role = "TextView"),
                elem(4, text = "Add to Cart", role = "Button"),
            ),
            secureWindow: Boolean = false,
            ocrApplied: Boolean = false,
        ): ScreenFrame = ScreenFrame(
            screenId = "raw",
            packageName = packageName,
            elements = elements,
            capturedAtMs = 1_000L,
            secureWindow = secureWindow,
            ocrApplied = ocrApplied,
        )
    }
}

internal class FakePhoneEnv(
    override val ownPackageName: String = "com.skka.ai_chat.labs",
    val fakeDriver: FakePhoneDriver = FakePhoneDriver(),
) : PhoneEnv {
    var enabled: Boolean = true
    var currentPolicies: PhonePolicies = PhonePolicies.default()
    var screenLocked: Boolean = false
    var currentA11yState: A11yState = A11yState.CONNECTED
    var driverAvailable: Boolean = true
    var clockMs: Long = 10_000L
    var currentOperationMode: PhoneOperationMode = PhoneOperationMode.AUTO
    var currentGuideStyle: GuideStyle = GuideStyle.HIGHLIGHT
    var currentTtsEnabled: Boolean = false

    var confirmationHandler: (ConfirmationRequest, Long) -> ConfirmationDecision = { _, _ ->
        ConfirmationDecision.ALLOWED
    }
    var handoffHandler: (String, String?) -> HandoffResult = { reason, _ ->
        HandoffResult(resumed = true, reason = "completed: $reason")
    }
    var guideHandler: (GuideStepSpec, ScreenFrame?) -> GuideWaitResult = { _, _ ->
        GuideWaitResult(GuideWaitStatus.NON_BLOCKING)
    }

    val confirmationRequests = mutableListOf<ConfirmationRequest>()
    val handoffRequests = mutableListOf<Pair<String, String?>>()
    val guideRequests = mutableListOf<Pair<GuideStepSpec, ScreenFrame?>>()
    var clearGuideOverlayCount: Int = 0
    val islandUpdates = mutableListOf<String>()
    val pendingInterjections = ArrayDeque<String>()

    data class ActionIndicatorEvent(
        val x: Int,
        val y: Int,
        val endX: Int? = null,
        val endY: Int? = null,
        val label: String? = null,
    )

    val actionIndicators = mutableListOf<ActionIndicatorEvent>()
    val thinkingStatuses = mutableListOf<String>()
    val runCompletions = mutableListOf<PhoneRunCompletion>()
    val confirmHighlights = mutableListOf<Pair<RectBounds?, String?>>()
    val appDisplayNames = mutableMapOf<String, String>()

    override fun isEnabled(): Boolean = enabled
    override fun policies(): PhonePolicies = currentPolicies
    override fun isScreenLocked(): Boolean = screenLocked
    override fun a11yState(): A11yState = currentA11yState
    override fun driver(): PhoneDriver? = if (driverAvailable) fakeDriver else null
    override fun operationMode(): PhoneOperationMode = currentOperationMode
    override fun guideStyle(): GuideStyle = currentGuideStyle
    override fun ttsEnabled(): Boolean = currentTtsEnabled

    override fun showGuideStep(spec: GuideStepSpec, frame: ScreenFrame?): GuideWaitResult {
        guideRequests.add(spec to frame)
        return guideHandler(spec, frame)
    }

    override fun clearGuideOverlay() {
        clearGuideOverlayCount += 1
    }

    override fun showAiActionIndicator(
        x: Int,
        y: Int,
        endX: Int?,
        endY: Int?,
        label: String?,
    ) {
        actionIndicators.add(ActionIndicatorEvent(x, y, endX, endY, label))
    }

    override fun showThinkingStatus(statusText: String) {
        thinkingStatuses.add(statusText)
    }

    override fun showRunCompletion(completion: PhoneRunCompletion) {
        runCompletions.add(completion)
    }

    override fun resolveAppDisplayName(packageName: String): String? = appDisplayNames[packageName]

    override fun highlightConfirmTarget(bounds: RectBounds?, label: String?) {
        confirmHighlights.add(bounds to label)
    }

    override fun requestConfirmation(request: ConfirmationRequest, timeoutMs: Long): ConfirmationDecision {
        confirmationRequests.add(request)
        return confirmationHandler(request, timeoutMs)
    }

    override fun requestHandoff(reason: String, packageName: String?): HandoffResult {
        handoffRequests.add(reason to packageName)
        return handoffHandler(reason, packageName)
    }

    override fun updateIslandStatus(
        appPackage: String?,
        headline: String,
        detail: String,
        stepSummary: String?,
    ) {
        islandUpdates.add("${appPackage.orEmpty()}|$headline|$detail|${stepSummary.orEmpty()}")
    }

    override fun consumeInterjections(): List<String> {
        if (pendingInterjections.isEmpty()) return emptyList()
        val items = mutableListOf<String>()
        while (pendingInterjections.isNotEmpty()) {
            items.add(pendingInterjections.removeFirst())
        }
        return items
    }

    override fun nowMs(): Long = clockMs

    override fun sleepMs(ms: Long) {
        clockMs += ms.coerceAtLeast(0L)
    }
}

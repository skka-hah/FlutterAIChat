package com.skka.ai_chat

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Address
import android.location.Geocoder
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max

/**
 * On-demand single-shot Android location bridge built on native [LocationManager].
 *
 * Works without Google Play Services (GMS), never requests background location,
 * enforces timeout/cancellation cleanup, avoids repeated fine-permission prompt
 * loops when only coarse permission was granted, and truncates coarse fixes to
 * 2 decimal places as an extra privacy safeguard.
 */
class LocationBridge(private val activity: MainActivity) {
    private data class ActiveRequest(
        val requestId: String,
        val requestedPrecise: Boolean,
        val timeoutMillis: Long,
        val includeAdminArea: Boolean,
        val result: MethodChannel.Result,
        val completed: AtomicBoolean = AtomicBoolean(false),
        val cancellationSignals: MutableList<CancellationSignal> = mutableListOf(),
        val listeners: MutableList<LocationListener> = mutableListOf(),
        var timeoutRunnable: Runnable? = null,
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val activeRequests = LinkedHashMap<String, ActiveRequest>()
    private var pendingPermissionRequest: ActiveRequest? = null
    private var promptedFineUpgradeThisSession = false
    private var disposed = false

    fun getLocationPermissionState(result: MethodChannel.Result) {
        if (disposed) {
            result.success(mapOf("status" to "unsupported"))
            return
        }
        val lm = locationManager()
        if (lm == null) {
            result.success(mapOf("status" to "unsupported"))
            return
        }
        if (!isLocationEnabled(lm)) {
            result.success(mapOf("status" to "service_disabled"))
            return
        }
        val hasFine = hasPermission(Manifest.permission.ACCESS_FINE_LOCATION)
        val hasCoarse = hasPermission(Manifest.permission.ACCESS_COARSE_LOCATION)
        val status = when {
            hasFine -> "granted_precise"
            hasCoarse -> "granted_coarse"
            wasPermissionAsked() &&
                !ActivityCompat.shouldShowRequestPermissionRationale(
                    activity,
                    Manifest.permission.ACCESS_COARSE_LOCATION,
                ) &&
                !ActivityCompat.shouldShowRequestPermissionRationale(
                    activity,
                    Manifest.permission.ACCESS_FINE_LOCATION,
                ) -> "permanently_denied"
            else -> "denied"
        }
        result.success(mapOf("status" to status))
    }

    fun getCurrentLocation(arguments: Map<*, *>?, result: MethodChannel.Result) {
        if (disposed) {
            result.success(mapOf("status" to "failed", "message" to "detached"))
            return
        }
        val lm = locationManager()
        if (lm == null) {
            result.success(mapOf("status" to "unavailable", "message" to "location_manager_unavailable"))
            return
        }

        val requestId = (arguments?.get("requestId") as? String)?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: "loc_${System.nanoTime()}"
        val precision = (arguments?.get("precision") as? String)?.trim()?.lowercase(Locale.ROOT)
        val requestedPrecise = precision == "precise"
        val timeoutMillis = ((arguments?.get("timeoutMillis") as? Number)?.toLong() ?: DEFAULT_TIMEOUT_MILLIS)
            .coerceIn(MIN_TIMEOUT_MILLIS, MAX_TIMEOUT_MILLIS)
        val allowPermissionPrompt = arguments?.get("allowPermissionPrompt") != false
        val includeAdminArea = arguments?.get("includeAdminArea") != false

        val request = ActiveRequest(
            requestId = requestId,
            requestedPrecise = requestedPrecise,
            timeoutMillis = timeoutMillis,
            includeAdminArea = includeAdminArea,
            result = result,
        )

        val hasFine = hasPermission(Manifest.permission.ACCESS_FINE_LOCATION)
        val hasCoarse = hasPermission(Manifest.permission.ACCESS_COARSE_LOCATION)

        // Already authorized at sufficient or non-looping coarse level.
        if (hasFine) {
            startLocationAcquisition(lm, request, effectivePrecise = requestedPrecise)
            return
        }
        if (hasCoarse) {
            if (!requestedPrecise || !allowPermissionPrompt || promptedFineUpgradeThisSession) {
                // Never loop prompting for fine permission when user granted approximate location.
                startLocationAcquisition(lm, request, effectivePrecise = false)
                return
            }
            if (pendingPermissionRequest != null) {
                result.success(mapOf("status" to "busy", "message" to "location_permission_in_progress"))
                return
            }
            promptedFineUpgradeThisSession = true
            pendingPermissionRequest = request
            activeRequests[requestId] = request
            markPermissionAsked()
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(
                    Manifest.permission.ACCESS_FINE_LOCATION,
                    Manifest.permission.ACCESS_COARSE_LOCATION,
                ),
                REQUEST,
            )
            return
        }

        // No location permission yet.
        if (!allowPermissionPrompt) {
            result.success(
                mapOf(
                    "status" to "permission_denied",
                    "message" to "location_permission_denied",
                )
            )
            return
        }
        if (pendingPermissionRequest != null) {
            result.success(mapOf("status" to "busy", "message" to "location_permission_in_progress"))
            return
        }

        pendingPermissionRequest = request
        activeRequests[requestId] = request
        markPermissionAsked()
        val requestedPermissions = if (requestedPrecise) {
            promptedFineUpgradeThisSession = true
            arrayOf(
                Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.ACCESS_COARSE_LOCATION,
            )
        } else {
            arrayOf(Manifest.permission.ACCESS_COARSE_LOCATION)
        }
        ActivityCompat.requestPermissions(activity, requestedPermissions, REQUEST)
    }

    fun cancelLocationRequest(arguments: Map<*, *>?, result: MethodChannel.Result) {
        val requestId = (arguments?.get("requestId") as? String)?.trim()
        if (requestId.isNullOrEmpty()) {
            result.success(mapOf("cancelled" to false))
            return
        }
        val request = activeRequests.remove(requestId)
        if (pendingPermissionRequest?.requestId == requestId) {
            pendingPermissionRequest = null
        }
        if (request == null) {
            result.success(mapOf("cancelled" to false))
            return
        }
        cleanupRequestResources(request)
        finishRequest(
            request,
            mapOf(
                "status" to "cancelled",
                "requestId" to requestId,
                "message" to "location_request_cancelled",
            ),
        )
        result.success(mapOf("cancelled" to true))
    }

    fun onRequestPermissionsResult(permissions: Array<out String>, grantResults: IntArray) {
        val request = pendingPermissionRequest ?: return
        pendingPermissionRequest = null
        if (disposed || request.completed.get()) {
            activeRequests.remove(request.requestId)
            return
        }

        val hasFine = hasPermission(Manifest.permission.ACCESS_FINE_LOCATION)
        val hasCoarse = hasPermission(Manifest.permission.ACCESS_COARSE_LOCATION)
        if (hasFine || hasCoarse) {
            val lm = locationManager()
            if (lm == null) {
                finishRequest(
                    request,
                    mapOf("status" to "unavailable", "message" to "location_manager_unavailable"),
                )
                return
            }
            val effectivePrecise = request.requestedPrecise && hasFine
            startLocationAcquisition(lm, request, effectivePrecise = effectivePrecise)
            return
        }

        val shouldShowRationale = permissions.any { permission ->
            ActivityCompat.shouldShowRequestPermissionRationale(activity, permission)
        }
        val status = if (shouldShowRationale) {
            "permission_denied"
        } else {
            "permission_permanently_denied"
        }
        finishRequest(
            request,
            mapOf(
                "status" to status,
                "requestId" to request.requestId,
                "message" to status,
            ),
        )
    }

    fun dispose() {
        disposed = true
        pendingPermissionRequest = null
        val snapshot = activeRequests.values.toList()
        activeRequests.clear()
        for (request in snapshot) {
            cleanupRequestResources(request)
            finishRequest(
                request,
                mapOf("status" to "failed", "message" to "detached"),
            )
        }
        worker.shutdownNow()
    }

    @SuppressLint("MissingPermission")
    private fun startLocationAcquisition(
        lm: LocationManager,
        request: ActiveRequest,
        effectivePrecise: Boolean,
    ) {
        if (disposed || request.completed.get()) {
            activeRequests.remove(request.requestId)
            return
        }
        if (!isLocationEnabled(lm)) {
            finishRequest(
                request,
                mapOf(
                    "status" to "location_services_disabled",
                    "requestId" to request.requestId,
                    "message" to "location_services_disabled",
                ),
            )
            return
        }

        activeRequests[request.requestId] = request

        // Use a fresh cached fix when suitable to respond immediately and save battery.
        val cached = findBestCachedLocation(lm, effectivePrecise)
        if (cached != null) {
            deliverLocation(request, cached, effectivePrecise = effectivePrecise, stale = false)
            return
        }

        val providers = selectProviders(lm, effectivePrecise)
        if (providers.isEmpty()) {
            // Fall back to any available last known fix if providers are temporarily off.
            val fallback = findAnyLastKnownLocation(lm)
            if (fallback != null) {
                deliverLocation(request, fallback, effectivePrecise = effectivePrecise, stale = true)
            } else {
                finishRequest(
                    request,
                    mapOf(
                        "status" to "location_services_disabled",
                        "requestId" to request.requestId,
                        "message" to "no_location_provider_enabled",
                    ),
                )
            }
            return
        }

        val timeoutRunnable = Runnable {
            if (request.completed.get()) return@Runnable
            cleanupRequestResources(request)
            val fallback = findAnyLastKnownLocation(lm)
            if (fallback != null && !effectivePrecise) {
                deliverLocation(request, fallback, effectivePrecise = false, stale = true)
            } else {
                finishRequest(
                    request,
                    mapOf(
                        "status" to "timeout",
                        "requestId" to request.requestId,
                        "message" to "location_timeout",
                    ),
                )
            }
        }
        request.timeoutRunnable = timeoutRunnable
        mainHandler.postDelayed(timeoutRunnable, request.timeoutMillis)

        var startedAny = false
        for (provider in providers) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    val signal = CancellationSignal()
                    request.cancellationSignals.add(signal)
                    lm.getCurrentLocation(provider, signal, activity.mainExecutor) { location ->
                        if (location != null && !request.completed.get() && !disposed) {
                            deliverLocation(
                                request,
                                location,
                                effectivePrecise = effectivePrecise,
                                stale = false,
                            )
                        }
                    }
                    startedAny = true
                } else {
                    val listener = object : LocationListener {
                        override fun onLocationChanged(location: Location) {
                            if (!request.completed.get() && !disposed) {
                                deliverLocation(
                                    request,
                                    location,
                                    effectivePrecise = effectivePrecise,
                                    stale = false,
                                )
                            }
                        }

                        @Deprecated("Deprecated in Java")
                        override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
                        override fun onProviderEnabled(provider: String) {}
                        override fun onProviderDisabled(provider: String) {}
                    }
                    request.listeners.add(listener)
                    @Suppress("DEPRECATION")
                    lm.requestSingleUpdate(provider, listener, Looper.getMainLooper())
                    startedAny = true
                }
            } catch (error: SecurityException) {
                Log.w(TAG, "Location provider $provider rejected by permission", error)
                cleanupRequestResources(request)
                finishRequest(
                    request,
                    mapOf(
                        "status" to "permission_denied",
                        "requestId" to request.requestId,
                        "message" to "location_permission_denied",
                    ),
                )
                return
            } catch (error: Exception) {
                Log.w(TAG, "Failed to request location from provider=$provider", error)
            }
        }

        if (!startedAny) {
            cleanupRequestResources(request)
            finishRequest(
                request,
                mapOf(
                    "status" to "failed",
                    "requestId" to request.requestId,
                    "message" to "location_provider_request_failed",
                ),
            )
        }
    }

    private fun deliverLocation(
        request: ActiveRequest,
        location: Location,
        effectivePrecise: Boolean,
        stale: Boolean,
    ) {
        if (!request.completed.compareAndSet(false, true)) {
            return
        }
        activeRequests.remove(request.requestId)
        cleanupRequestResources(request)

        val rawLat = location.latitude
        val rawLng = location.longitude
        val outLat = if (effectivePrecise) rawLat else truncateCoordinate(rawLat, 2)
        val outLng = if (effectivePrecise) rawLng else truncateCoordinate(rawLng, 2)
        val rawAccuracy = if (location.hasAccuracy()) location.accuracy.toDouble() else null
        val outAccuracy = if (effectivePrecise) {
            rawAccuracy
        } else {
            max(rawAccuracy ?: MIN_COARSE_ACCURACY_METERS, MIN_COARSE_ACCURACY_METERS)
        }
        val capturedAtMillis = if (location.time > 0L) location.time else System.currentTimeMillis()
        val effectivePrecisionWire = if (effectivePrecise) "precise" else "coarse"

        fun sendPayload(adminArea: Map<String, String>?) {
            val payload = mutableMapOf<String, Any>(
                "status" to "ok",
                "requestId" to request.requestId,
                "latitude" to outLat,
                "longitude" to outLng,
                "coordSystem" to "wgs84",
                "effectivePrecision" to effectivePrecisionWire,
                "capturedAt" to formatUtcIso(capturedAtMillis),
                "stale" to stale,
            )
            if (outAccuracy != null && outAccuracy.isFinite()) {
                payload["accuracyMeters"] = outAccuracy
            }
            if (adminArea != null && adminArea.isNotEmpty()) {
                payload["adminArea"] = adminArea
            }
            mainHandler.post {
                if (!disposed) {
                    request.result.success(payload)
                }
            }
        }

        if (!request.includeAdminArea || !Geocoder.isPresent()) {
            sendPayload(null)
            return
        }

        worker.execute {
            val adminArea = try {
                reverseGeocode(rawLat, rawLng)
            } catch (error: Exception) {
                Log.w(TAG, "Reverse geocoding skipped: ${error.javaClass.simpleName}")
                null
            }
            sendPayload(adminArea)
        }
    }

    private fun reverseGeocode(lat: Double, lng: Double): Map<String, String>? {
        val geocoder = Geocoder(activity.applicationContext, Locale.getDefault())
        val address: Address? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val latch = CountDownLatch(1)
            var resolved: Address? = null
            geocoder.getFromLocation(lat, lng, 1, object : Geocoder.GeocodeListener {
                override fun onGeocode(addresses: MutableList<Address>) {
                    resolved = addresses.firstOrNull()
                    latch.countDown()
                }

                override fun onError(errorMessage: String?) {
                    latch.countDown()
                }
            })
            latch.await(GEOCODE_TIMEOUT_SECONDS, TimeUnit.SECONDS)
            resolved
        } else {
            @Suppress("DEPRECATION")
            geocoder.getFromLocation(lat, lng, 1)?.firstOrNull()
        }
        if (address == null) return null
        val map = mutableMapOf<String, String>()
        address.countryCode?.trim()?.takeIf { it.isNotEmpty() }?.let { map["countryCode"] = it }
        address.countryName?.trim()?.takeIf { it.isNotEmpty() }?.let { map["country"] = it }
        address.adminArea?.trim()?.takeIf { it.isNotEmpty() }?.let { map["province"] = it }
        val city = (address.locality ?: address.subAdminArea ?: address.adminArea)?.trim()
        city?.takeIf { it.isNotEmpty() }?.let { map["city"] = it }
        val district = (address.subLocality ?: address.subAdminArea)?.trim()
        district?.takeIf { it.isNotEmpty() && it != city }?.let { map["district"] = it }
        return map.takeIf { it.isNotEmpty() }
    }

    private fun finishRequest(request: ActiveRequest, payload: Map<String, Any>) {
        if (!request.completed.compareAndSet(false, true)) {
            return
        }
        activeRequests.remove(request.requestId)
        cleanupRequestResources(request)
        mainHandler.post {
            if (!disposed) {
                request.result.success(payload)
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun cleanupRequestResources(request: ActiveRequest) {
        request.timeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        request.timeoutRunnable = null
        val signals = request.cancellationSignals.toList()
        request.cancellationSignals.clear()
        for (signal in signals) {
            try {
                signal.cancel()
            } catch (_: Exception) {
            }
        }
        val listeners = request.listeners.toList()
        request.listeners.clear()
        if (listeners.isNotEmpty()) {
            val lm = locationManager()
            if (lm != null) {
                for (listener in listeners) {
                    try {
                        lm.removeUpdates(listener)
                    } catch (_: Exception) {
                    }
                }
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun findBestCachedLocation(
        lm: LocationManager,
        effectivePrecise: Boolean,
    ): Location? {
        val maxAgeMillis = if (effectivePrecise) {
            PRECISE_CACHE_MAX_AGE_MILLIS
        } else {
            COARSE_CACHE_MAX_AGE_MILLIS
        }
        val now = System.currentTimeMillis()
        val candidates = candidateProviders(lm, includePassive = !effectivePrecise)
        var best: Location? = null
        for (provider in candidates) {
            val loc = try {
                lm.getLastKnownLocation(provider)
            } catch (_: Exception) {
                null
            } ?: continue
            val age = now - loc.time
            if (age < 0 || age > maxAgeMillis) continue
            if (effectivePrecise && loc.hasAccuracy() && loc.accuracy > PRECISE_CACHE_MAX_ACCURACY_METERS) {
                continue
            }
            if (best == null || loc.accuracy < best.accuracy || loc.time > best.time) {
                best = loc
            }
        }
        return best
    }

    @SuppressLint("MissingPermission")
    private fun findAnyLastKnownLocation(lm: LocationManager): Location? {
        val now = System.currentTimeMillis()
        var newest: Location? = null
        for (provider in candidateProviders(lm, includePassive = true)) {
            val loc = try {
                lm.getLastKnownLocation(provider)
            } catch (_: Exception) {
                null
            } ?: continue
            if (now - loc.time > STALE_FALLBACK_MAX_AGE_MILLIS) continue
            if (newest == null || loc.time > newest.time) {
                newest = loc
            }
        }
        return newest
    }

    private fun selectProviders(lm: LocationManager, effectivePrecise: Boolean): List<String> {
        val ordered = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            isProviderAvailable(lm, LocationManager.FUSED_PROVIDER)
        ) {
            ordered.add(LocationManager.FUSED_PROVIDER)
            return ordered
        }
        if (effectivePrecise) {
            if (isProviderAvailable(lm, LocationManager.GPS_PROVIDER)) {
                ordered.add(LocationManager.GPS_PROVIDER)
            }
            if (isProviderAvailable(lm, LocationManager.NETWORK_PROVIDER)) {
                ordered.add(LocationManager.NETWORK_PROVIDER)
            }
        } else {
            if (isProviderAvailable(lm, LocationManager.NETWORK_PROVIDER)) {
                ordered.add(LocationManager.NETWORK_PROVIDER)
            }
            if (isProviderAvailable(lm, LocationManager.GPS_PROVIDER)) {
                ordered.add(LocationManager.GPS_PROVIDER)
            }
        }
        return ordered
    }

    private fun candidateProviders(lm: LocationManager, includePassive: Boolean): List<String> {
        val list = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            list.add(LocationManager.FUSED_PROVIDER)
        }
        list.add(LocationManager.NETWORK_PROVIDER)
        list.add(LocationManager.GPS_PROVIDER)
        if (includePassive) {
            list.add(LocationManager.PASSIVE_PROVIDER)
        }
        return list.filter { provider ->
            try {
                lm.allProviders.contains(provider)
            } catch (_: Exception) {
                false
            }
        }
    }

    private fun isProviderAvailable(lm: LocationManager, provider: String): Boolean {
        return try {
            lm.allProviders.contains(provider) && lm.isProviderEnabled(provider)
        } catch (_: Exception) {
            false
        }
    }

    private fun isLocationEnabled(lm: LocationManager): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            lm.isLocationEnabled
        } else {
            isProviderAvailable(lm, LocationManager.GPS_PROVIDER) ||
                isProviderAvailable(lm, LocationManager.NETWORK_PROVIDER)
        }
    }

    private fun locationManager(): LocationManager? {
        return activity.applicationContext.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
    }

    private fun hasPermission(permission: String): Boolean {
        return ContextCompat.checkSelfPermission(activity, permission) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun wasPermissionAsked(): Boolean {
        return activity.applicationContext
            .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getBoolean(KEY_PERMISSION_ASKED, false)
    }

    private fun markPermissionAsked() {
        activity.applicationContext
            .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_PERMISSION_ASKED, true)
            .apply()
    }

    companion object {
        const val REQUEST = 47523
        private const val TAG = "AIChatLocationBridge"
        private const val PREFS_NAME = "ai_chat_location_prefs"
        private const val KEY_PERMISSION_ASKED = "location_permission_asked"
        private const val MIN_TIMEOUT_MILLIS = 3_000L
        private const val DEFAULT_TIMEOUT_MILLIS = 10_000L
        private const val MAX_TIMEOUT_MILLIS = 15_000L
        private const val COARSE_CACHE_MAX_AGE_MILLIS = 5 * 60 * 1000L
        private const val PRECISE_CACHE_MAX_AGE_MILLIS = 30 * 1000L
        private const val PRECISE_CACHE_MAX_ACCURACY_METERS = 50.0f
        private const val STALE_FALLBACK_MAX_AGE_MILLIS = 30 * 60 * 1000L
        private const val MIN_COARSE_ACCURACY_METERS = 1000.0
        private const val GEOCODE_TIMEOUT_SECONDS = 3L
    }
}

private fun truncateCoordinate(value: Double, fractionDigits: Int): Double {
    val factor = Math.pow(10.0, fractionDigits.toDouble())
    val scaled = value * factor
    val truncated = if (scaled >= 0.0) {
        floor(scaled + 1e-9)
    } else {
        ceil(scaled - 1e-9)
    }
    val result = truncated / factor
    return if (result == 0.0) 0.0 else result
}

private fun formatUtcIso(millis: Long): String {
    val formatter = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
    formatter.timeZone = TimeZone.getTimeZone("UTC")
    return formatter.format(Date(millis))
}

package com.skka.ai_chat.phone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * L2 Wire Contract tests verifying that every shared fixture case in
 * `test/labs/phone/fixtures/phone_wire_contract.json` dispatches through
 * Kotlin [PhoneCore] with exact expected `ok` status, including both
 * canonical `expectedWireArgs` and defensive `inputArgs` (such as Map
 * geometry objects for `phone_guide`).
 */
class PhoneWireContractTest {

    @Test
    fun allSharedWireContractCasesMatchExpectedKotlinOutcomes() {
        val fixtureFile = locateFixtureFile()
        val parsedRoot = SimpleJsonParser(fixtureFile.readText(Charsets.UTF_8)).parse() as Map<*, *>
        @Suppress("UNCHECKED_CAST")
        val cases = parsedRoot["cases"] as List<Map<String, Any?>>
        assertTrue("Expected non-empty contract cases in ${fixtureFile.path}", cases.isNotEmpty())

        var mapGeometryInputSpec: GuideStepSpec? = null
        var mapGeometryWireSpec: GuideStepSpec? = null

        for (caseMap in cases) {
            val id = caseMap["id"] as String
            val tool = caseMap["tool"] as String
            val mode = PhoneOperationMode.fromWire(caseMap["mode"] as? String)
            val expectKotlinOk = caseMap["expectKotlinOk"] as Boolean

            @Suppress("UNCHECKED_CAST")
            val expectedWireArgs = caseMap["expectedWireArgs"] as Map<String, Any?>
            @Suppress("UNCHECKED_CAST")
            val inputArgs = caseMap["inputArgs"] as Map<String, Any?>

            // 1. Dispatch canonical expectedWireArgs.
            val wireEnv = createContractEnv(mode)
            val wireCore = PhoneCore(env = wireEnv, planPollIntervalMs = 20L, launchWaitTimeoutMs = 0L)
            val wireCaller = PhoneCaller(sessionId = "wire-s", runId = "wire-$id", callId = "c-wire")
            val wireOut = wireCore.dispatch(tool, expectedWireArgs, wireCaller)
            assertEquals(
                "Case '$id' (expectedWireArgs) tool=$tool mode=$mode failed: code=${wireOut.errorCode}, text=${wireOut.text}",
                expectKotlinOk,
                wireOut.ok,
            )

            // 2. Also dispatch raw inputArgs to verify defensive Kotlin parsing (e.g. Map geometry).
            val inputEnv = createContractEnv(mode)
            val inputCore = PhoneCore(env = inputEnv, planPollIntervalMs = 20L, launchWaitTimeoutMs = 0L)
            val inputCaller = PhoneCaller(sessionId = "input-s", runId = "input-$id", callId = "c-input")
            val inputOut = inputCore.dispatch(tool, inputArgs, inputCaller)
            assertEquals(
                "Case '$id' (inputArgs) tool=$tool mode=$mode failed: code=${inputOut.errorCode}, text=${inputOut.text}",
                expectKotlinOk,
                inputOut.ok,
            )

            if (id == "phone_guide_map_geometry_normalized_to_lists") {
                mapGeometryWireSpec = wireEnv.guideRequests.single().first
                mapGeometryInputSpec = inputEnv.guideRequests.single().first
            }
        }

        // Verify map geometry and list geometry produce identical parsed GuideAnnotation objects.
        assertNotNull(mapGeometryWireSpec)
        assertNotNull(mapGeometryInputSpec)
        assertEquals(mapGeometryWireSpec!!.annotations, mapGeometryInputSpec!!.annotations)
        val rect = mapGeometryInputSpec!!.annotations[0] as GuideAnnotation.Rect
        assertEquals(listOf(100f, 180f, 900f, 340f), rect.normBounds)
        val circle = mapGeometryInputSpec!!.annotations[1] as GuideAnnotation.Circle
        assertEquals(NormPoint(500f, 500f), circle.normCenter)
        assertEquals(60f, circle.normRadius)
        val arrow = mapGeometryInputSpec!!.annotations[2] as GuideAnnotation.Arrow
        assertEquals(NormPoint(300f, 650f), arrow.from)
        assertEquals(NormPoint(500f, 500f), arrow.to)
        val label = mapGeometryInputSpec!!.annotations[3] as GuideAnnotation.Label
        assertEquals(NormPoint(500f, 240f), label.anchor)
    }

    private fun createContractEnv(mode: PhoneOperationMode): FakePhoneEnv {
        val env = FakePhoneEnv()
        env.currentOperationMode = mode
        env.currentPolicies = PhonePolicies.default().copy(
            alwaysAllowEnabled = true,
            alwaysAllowPackages = listOf("com.example.shop"),
        )
        env.fakeDriver.visualScreenshotProvider = { elements, drawSom ->
            ScreenshotImage(
                base64Jpeg = "CONTRACT_JPEG_${elements.size}",
                mimeType = "image/jpeg",
                width = 720,
                height = 1600,
                somAnnotated = drawSom,
            )
        }
        return env
    }

    private fun locateFixtureFile(): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").canonicalFile
        repeat(8) {
            val current = dir ?: return@repeat
            val candidate = File(current, "test/labs/phone/fixtures/phone_wire_contract.json")
            if (candidate.isFile) return candidate
            dir = current.parentFile
        }
        throw IllegalStateException(
            "Could not locate test/labs/phone/fixtures/phone_wire_contract.json from user.dir=${System.getProperty("user.dir")}",
        )
    }

    /**
     * Minimal dependency-free RFC 8259 JSON parser for Android JVM unit tests
     * where `org.json` is stubbed out in `android.jar`.
     */
    private class SimpleJsonParser(private val src: String) {
        private var pos = 0

        fun parse(): Any? {
            skipWhitespace()
            val value = parseValue()
            skipWhitespace()
            return value
        }

        private fun parseValue(): Any? {
            skipWhitespace()
            if (pos >= src.length) throw IllegalArgumentException("Unexpected end of JSON")
            return when (val ch = src[pos]) {
                '{' -> parseObject()
                '[' -> parseArray()
                '"' -> parseString()
                't' -> parseLiteral("true", true)
                'f' -> parseLiteral("false", false)
                'n' -> parseLiteral("null", null)
                '-', in '0'..'9' -> parseNumber()
                else -> throw IllegalArgumentException("Unexpected char '$ch' at $pos")
            }
        }

        private fun parseObject(): Map<String, Any?> {
            expect('{')
            skipWhitespace()
            val result = LinkedHashMap<String, Any?>()
            if (peek('}')) {
                pos++
                return result
            }
            while (true) {
                skipWhitespace()
                val key = parseString()
                skipWhitespace()
                expect(':')
                val value = parseValue()
                result[key] = value
                skipWhitespace()
                when {
                    peek(',') -> pos++
                    peek('}') -> {
                        pos++
                        return result
                    }
                    else -> throw IllegalArgumentException("Expected ',' or '}' at $pos")
                }
            }
        }

        private fun parseArray(): List<Any?> {
            expect('[')
            skipWhitespace()
            val result = ArrayList<Any?>()
            if (peek(']')) {
                pos++
                return result
            }
            while (true) {
                result.add(parseValue())
                skipWhitespace()
                when {
                    peek(',') -> pos++
                    peek(']') -> {
                        pos++
                        return result
                    }
                    else -> throw IllegalArgumentException("Expected ',' or ']' at $pos")
                }
            }
        }

        private fun parseString(): String {
            expect('"')
            val sb = StringBuilder()
            while (pos < src.length) {
                val ch = src[pos++]
                when (ch) {
                    '"' -> return sb.toString()
                    '\\' -> {
                        if (pos >= src.length) throw IllegalArgumentException("Unterminated escape")
                        when (val esc = src[pos++]) {
                            '"' -> sb.append('"')
                            '\\' -> sb.append('\\')
                            '/' -> sb.append('/')
                            'b' -> sb.append('\b')
                            'f' -> sb.append('\u000C')
                            'n' -> sb.append('\n')
                            'r' -> sb.append('\r')
                            't' -> sb.append('\t')
                            'u' -> {
                                val hex = src.substring(pos, pos + 4)
                                pos += 4
                                sb.append(hex.toInt(16).toChar())
                            }
                            else -> throw IllegalArgumentException("Unknown escape '\\$esc'")
                        }
                    }
                    else -> sb.append(ch)
                }
            }
            throw IllegalArgumentException("Unterminated string")
        }

        private fun parseNumber(): Number {
            val start = pos
            if (peek('-')) pos++
            while (pos < src.length && src[pos].isDigit()) pos++
            var isFloat = false
            if (peek('.')) {
                isFloat = true
                pos++
                while (pos < src.length && src[pos].isDigit()) pos++
            }
            if (pos < src.length && (src[pos] == 'e' || src[pos] == 'E')) {
                isFloat = true
                pos++
                if (pos < src.length && (src[pos] == '+' || src[pos] == '-')) pos++
                while (pos < src.length && src[pos].isDigit()) pos++
            }
            val token = src.substring(start, pos)
            return if (isFloat) {
                token.toDouble()
            } else {
                token.toIntOrNull() ?: token.toLong()
            }
        }

        private fun <T> parseLiteral(literal: String, value: T): T {
            if (!src.startsWith(literal, pos)) {
                throw IllegalArgumentException("Expected '$literal' at $pos")
            }
            pos += literal.length
            return value
        }

        private fun expect(ch: Char) {
            if (pos >= src.length || src[pos] != ch) {
                throw IllegalArgumentException("Expected '$ch' at $pos")
            }
            pos++
        }

        private fun peek(ch: Char): Boolean = pos < src.length && src[pos] == ch

        private fun skipWhitespace() {
            while (pos < src.length && src[pos].isWhitespace()) pos++
        }
    }
}

package io.diogel.symudol

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.Signature
import android.content.pm.SigningInfo
import android.database.Cursor
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import java.nio.ByteBuffer
import java.security.MessageDigest

/**
 * The real NIP-55 ContentProvider on Robolectric (#68): what it answers in the background, with no
 * screen, for which caller and which remembered decision.
 */
@RunWith(RobolectricTestRunner::class)
class Nip55ContentProviderTest {
    // The well-known secp256k1 test keypair (also used by Nip55NativeCryptoTest).
    private val privKey = ByteArray(32).also { it[31] = 1 }
    private val pubKey = "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"
    private val client = "com.example.client"
    private val clientSignature = Signature("cafebabe")
    private val appId = BuildConfig.APPLICATION_ID

    private lateinit var context: Context
    private lateinit var provider: Nip55ContentProvider

    @Before
    fun setUp() {
        context = ApplicationProvider.getApplicationContext()
        // API 28+ reads signingInfo (GET_SIGNING_CERTIFICATES); older APIs read signatures.
        val signing = SigningInfo().also { shadowOf(it).setSignatures(arrayOf(clientSignature)) }
        val info = PackageInfo().apply {
            packageName = client
            signingInfo = signing
            @Suppress("DEPRECATION")
            signatures = arrayOf(clientSignature)
        }
        shadowOf(context.packageManager).installPackage(info)
        provider = Robolectric.setupContentProvider(Nip55ContentProvider::class.java, "$appId.SIGN_EVENT")
        shadowOf(provider).setCallingPackage(client)
        Nip55PermissionMirror(context).setActiveIdentityPubkey(pubKey)
        Nip55CryptoBridge.clock = { now }
        Nip55CryptoBridge.setActiveKey(privKey, pubKey, "local-1")
        grants()
    }

    private var now = 1_000_000L

    @After
    fun tearDown() {
        Nip55ProviderBridge.detach(flutterChannel)
        Nip55ProviderBridge.detach(answeringFlutter)
        Nip55ContentProvider.nativeCryptoSound = { Nip55NativeCrypto.selfTestPassed }
        Nip55CryptoBridge.clearActiveKey()
        Nip55CryptoBridge.clock = { android.os.SystemClock.elapsedRealtime() }
        Nip55PermissionMirror(context).clearAll()
    }

    private fun cert(signature: Signature = clientSignature) =
        MessageDigest.getInstance("SHA-256").digest(signature.toByteArray())
            .joinToString(":") { "%02X".format(it) }

    /** Remembered decisions, as the Dart side syncs them. */
    private fun grants(vararg grants: JSONObject) {
        Nip55PermissionMirror(context).syncGrants(JSONArray(grants.toList()).toString())
    }

    private fun grant(
        type: String,
        kind: Int? = null,
        decision: String = "allow",
        certificate: String? = cert(),
        packageName: String = client,
        nullScopeKeys: List<String> = emptyList(),
    ) = JSONObject().apply {
        put("id", "g-$type-$kind-$decision-$packageName")
        put("identityPubkey", pubKey)
        put("packageName", packageName)
        put("certificateSha256", certificate ?: JSONObject.NULL)
        put("scope", JSONObject().apply {
            put("type", type)
            if (kind != null) put("kind", kind)
            // Dart writes an unset scope field as JSON null, not by leaving the key out.
            nullScopeKeys.forEach { put(it, JSONObject.NULL) }
        })
        put("decision", decision)
        put("expiresAt", JSONObject.NULL)
    }

    private fun event(kind: Int) = """{"kind":$kind,"content":"hi","tags":[],"created_at":1700000000}"""

    private fun signEvent(eventJson: String): Cursor? = provider.query(
        Uri.parse("content://$appId.SIGN_EVENT"), arrayOf(eventJson, "", pubKey), null, null, null,
    )

    private fun signMessage(message: String): Cursor? = provider.query(
        Uri.parse("content://$appId.SIGN_MESSAGE"), arrayOf(message, "", pubKey), null, null, null,
    )

    private fun Cursor.only(column: String): String? {
        assertTrue(moveToFirst())
        return getString(getColumnIndexOrThrow(column))
    }

    @Test
    fun pingAnswersPong() {
        val cursor = provider.query(Uri.parse("content://$appId.PING"), null, null, null, null)
        assertEquals("pong", cursor!!.only("result"))
    }

    @Test
    fun withNoRememberedDecisionTheClientIsSentToTheApp() {
        // null: the client falls back to the intent, and the user sees the request.
        assertNull(signEvent(event(1)))
    }

    // ── Signing goes to Dart, never native (#12) ───────────────────────────

    /** What the Flutter side was asked, by request type. */
    private val askedFlutter = mutableListOf<String>()

    /** Stands in for the engine: answers each provider query as the Dart vault service would. */
    private val answeringFlutter = MethodChannel(object : BinaryMessenger {
        override fun send(channel: String, message: ByteBuffer?) {}
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            // The codec leaves an encoded buffer positioned at its end; the engine reads from 0.
            val call = StandardMethodCodec.INSTANCE.decodeMethodCall(message!!.rewind() as ByteBuffer)
            val type = call.argument<String>("type")!!
            askedFlutter += type
            val answer = when (type) {
                "sign_event" -> mapOf("result" to DART_SIGNATURE, "signature" to DART_SIGNATURE, "event" to DART_EVENT)
                else -> mapOf("result" to "dart-$type")
            }
            callback?.reply(StandardMethodCodec.INSTANCE.encodeSuccessEnvelope(answer).rewind() as ByteBuffer)
        }
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {}
    }, "io.diogel.symudol/nip55")

    /**
     * Runs [query] as a client's Binder thread would, off the main thread, while the main looper
     * delivers the bridge's call to Flutter; the bridge blocks until Flutter answers.
     */
    private fun <T> viaFlutter(query: () -> T): T {
        Nip55ProviderBridge.attach(answeringFlutter)
        var result: Result<T>? = null
        val worker = Thread { result = runCatching(query) }
        worker.start()
        val mainLooper = shadowOf(android.os.Looper.getMainLooper())
        while (worker.isAlive) {
            mainLooper.idle()
            worker.join(5)
        }
        return result!!.getOrThrow()
    }

    @Test
    fun aRememberedKindIsSignedByDartAndOnlyThatKind() {
        grants(grant("sign_event", kind = 1))

        val cursor = viaFlutter { signEvent(event(1)) }!!

        assertEquals(DART_SIGNATURE, cursor.only("signature"))
        assertEquals(DART_EVENT, cursor.getString(cursor.getColumnIndexOrThrow("event")))
        assertEquals(listOf("sign_event"), askedFlutter)

        assertNull("kind 0 was not remembered", viaFlutter { signEvent(event(0)) })
        assertEquals("nothing more was asked", listOf("sign_event"), askedFlutter)
    }

    @Test
    fun nothingIsSignedNativelyWhenFlutterCannotAnswer() {
        // The key is held and the grants match, but with no engine to verify a signature there is
        // no signature: the client falls back to the intent.
        grants(grant("sign_event", kind = 1), grant("sign_message"))
        assertTrue(Nip55CryptoBridge.hasActiveKey)

        assertNull(signEvent(event(1)))
        assertNull(signMessage("hello"))
    }

    @Test
    fun theSelfTestPassesOnThisCurveCode() {
        assertTrue(Nip55NativeCrypto.selfTest())
    }

    @Test
    fun aFailedSelfTestStopsNativeEncryption() {
        grants(grant("nip44_encrypt"))
        Nip55ContentProvider.nativeCryptoSound = { false }

        assertNull("no native answer", query("NIP44_ENCRYPT", "hello", otherPubKey, pubKey))
        assertEquals(
            "Dart answers instead",
            "dart-nip44_encrypt",
            viaFlutter { query("NIP44_ENCRYPT", "hello", otherPubKey, pubKey) }!!.only("result"),
        )
    }

    @Test
    fun aPassingSelfTestKeepsNativeEncryption() {
        grants(grant("nip44_encrypt"))
        Nip55ContentProvider.nativeCryptoSound = { true }

        val ciphertext = query("NIP44_ENCRYPT", "hello", otherPubKey, pubKey)!!.only("result")!!

        assertTrue(ciphertext.isNotBlank())
        assertTrue("answered natively", askedFlutter.isEmpty())
    }

    @Test
    fun aBroadAllowSignsNothing() {
        // #5: an "any kind" allow must never sign in the background.
        grants(grant("sign_event", kind = null))

        for (kind in listOf(0, 1, 3, 5)) assertNull("kind $kind", signEvent(event(kind)))
    }

    @Test
    fun aRememberedRejectionIsReturnedAsRejected() {
        grants(grant("sign_event", kind = 1, decision = "reject"))

        // NIP-55: a "rejected" column, true when there is no reason.
        assertEquals("true", signEvent(event(1))!!.only("rejected"))
    }

    @Test
    fun nothingIsSignedWhileLocked() {
        grants(grant("sign_event", kind = 1))
        Nip55CryptoBridge.clearActiveKey()

        assertNull(signEvent(event(1)))
    }

    @Test
    fun aGrantForAnotherCertificateDoesNotMatch() {
        // The same package name, signed by someone else: a different app.
        grants(grant("sign_event", kind = 1, certificate = cert(Signature("deadbeef"))))

        assertNull(signEvent(event(1)))
    }

    @Test
    fun aDifferentCallerDoesNotGetTheClientsDecisions() {
        grants(grant("sign_event", kind = 1))
        shadowOf(provider).setCallingPackage("com.example.other")

        assertNull(signEvent(event(1)))
    }

    @Test
    fun aRememberedSignMessageNeverSignsAnEventsHash() {
        // #8: an event serialisation passed to sign_message would yield a valid event signature.
        grants(grant("sign_message"))

        val cursor = signMessage("""[0,"$pubKey",1700000000,1,[],"hi"]""")

        assertEquals("refused", cursor!!.only("rejected"))
    }

    @Test
    fun aRememberedSignMessageOfAnOrdinaryMessageIsSignedByDart() {
        grants(grant("sign_message"))

        assertEquals("dart-sign_message", viaFlutter { signMessage("hello") }!!.only("result"))
        assertEquals(listOf("sign_message"), askedFlutter)
    }

    // ── Result columns (#19) ───────────────────────────────────────────────

    private fun Cursor.row(): Map<String, String?> {
        assertTrue(moveToFirst())
        return columnNames.associateWith { getString(getColumnIndexOrThrow(it)) }
    }

    @Test
    fun aRememberedGetPublicKeyCarriesEveryResultColumnAndThePackage() {
        grants(grant("get_public_key"))

        val row = query("GET_PUBLIC_KEY", "login")!!.row()

        assertEquals(mapOf("signature" to npub, "result" to pubKey, "event" to pubKey, "package" to appId), row)
    }

    @Test
    fun aRememberedGetPublicKeyPutsTheNpubInSignatureForFountain() {
        // Fountain decodes `signature` as an npub; NIP-55 clients read the hex `result` (#165).
        grants(grant("get_public_key"))

        val row = query("GET_PUBLIC_KEY", "login")!!.row()

        assertEquals(npub, row["signature"])
        assertEquals(pubKey, Nip55RequestCodec.normalizeHexOrNpub(row["signature"]))
    }

    @Test
    fun aRememberedGetPublicKeyIsAnsweredWithoutTheKey() {
        // The pubkey is persisted; no private key and no Flutter round trip is needed.
        grants(grant("get_public_key"))
        Nip55CryptoBridge.clearActiveKey()

        assertEquals(pubKey, query("GET_PUBLIC_KEY", "login")!!.row()["result"])
        assertTrue(askedFlutter.isEmpty())
    }

    @Test
    fun encryptionCarriesSignatureResultAndEventColumns() {
        grants(grant("nip44_encrypt"))
        Nip55ContentProvider.nativeCryptoSound = { true }

        val row = query("NIP44_ENCRYPT", "hello", otherPubKey, pubKey)!!.row()

        assertEquals(setOf("signature", "result", "event"), row.keys)
        assertEquals(1, row.values.toSet().size)
    }

    @Test
    fun pingCarriesEveryResultColumn() {
        val row = provider.query(Uri.parse("content://$appId.PING"), null, null, null, null)!!.row()

        assertEquals(mapOf("signature" to "pong", "result" to "pong", "event" to "pong"), row)
    }

    @Test
    fun aSignedEventCarriesSignatureResultAndEvent() {
        grants(grant("sign_event", kind = 1))

        val row = viaFlutter { signEvent(event(1)) }!!.row()

        assertEquals(mapOf("signature" to DART_SIGNATURE, "result" to DART_SIGNATURE, "event" to DART_EVENT), row)
    }

    @Test
    fun nip04CarriesSignatureResultAndEventColumns() {
        grants(grant("nip04_encrypt"), grant("nip04_decrypt"))
        Nip55ContentProvider.nativeCryptoSound = { true }

        val encrypted = query("NIP04_ENCRYPT", "hello", otherPubKey, pubKey)!!.row()
        val decrypted = query("NIP04_DECRYPT", encrypted.getValue("result")!!, otherPubKey, pubKey)!!.row()

        assertEquals(setOf("signature", "result", "event"), encrypted.keys)
        assertEquals(1, encrypted.values.toSet().size)
        assertEquals(mapOf("signature" to "hello", "result" to "hello", "event" to "hello"), decrypted)
    }

    @Test
    fun nip44DecryptCarriesSignatureResultAndEventColumns() {
        grants(grant("nip44_encrypt"), grant("nip44_decrypt"))
        Nip55ContentProvider.nativeCryptoSound = { true }

        val ciphertext = query("NIP44_ENCRYPT", "hello", otherPubKey, pubKey)!!.row().getValue("result")!!
        val row = query("NIP44_DECRYPT", ciphertext, otherPubKey, pubKey)!!.row()

        assertEquals(mapOf("signature" to "hello", "result" to "hello", "event" to "hello"), row)
    }

    /** A zap event from [otherPubKey] to the account, with [content] and an `anon` tag if given. */
    private fun receivedZap(content: String, vararg anon: String) = JSONObject()
        .put("kind", 9734)
        .put("pubkey", otherPubKey)
        .put("content", content)
        .put("tags", JSONArray().put(JSONArray().put("p").put(pubKey)).apply {
            if (anon.isNotEmpty()) put(JSONArray(anon.toList()))
        })
        .toString()

    @Test
    fun aPrivateZapIsDecryptedByDart() {
        // Its ciphertext is in the `anon` tag, which only Dart reads; native once answered "".
        Nip55ContentProvider.nativeCryptoSound = { true }
        grants(grant("nip04_encrypt"), grant("decrypt_zap_event"))
        val ciphertext = query("NIP04_ENCRYPT", "zap note", otherPubKey, pubKey)!!.row().getValue("result")!!

        for (zap in listOf(receivedZap("", "anon", ciphertext), receivedZap(ciphertext, "anon", ciphertext))) {
            askedFlutter.clear()
            val row = viaFlutter { query("DECRYPT_ZAP_EVENT", zap, "", pubKey) }!!.row()

            assertEquals(listOf("decrypt_zap_event"), askedFlutter)
            val dart = "dart-decrypt_zap_event"
            assertEquals(mapOf("signature" to dart, "result" to dart, "event" to dart), row)
        }
    }

    @Test
    fun aZapNativeCryptoCannotReadIsNotAnsweredWithoutDart() {
        // No engine attached: null, so the client falls back to the intent, never an empty answer.
        Nip55ContentProvider.nativeCryptoSound = { true }
        grants(grant("decrypt_zap_event"))

        for (zap in listOf(receivedZap("", "anon", "AAAA?iv=AAAA"), receivedZap("", "anon"), receivedZap(""))) {
            assertNull(zap, query("DECRYPT_ZAP_EVENT", zap, "", pubKey))
        }
    }

    @Test
    fun decryptZapEventCarriesSignatureResultAndEventColumns() {
        grants(grant("nip04_encrypt"), grant("decrypt_zap_event"))
        Nip55ContentProvider.nativeCryptoSound = { true }
        val content = query("NIP04_ENCRYPT", "zap note", otherPubKey, pubKey)!!.row().getValue("result")
        val zap = JSONObject()
            .put("kind", 9734)
            .put("content", content)
            .put("tags", JSONArray().put(JSONArray().put("p").put(otherPubKey)))
            .toString()

        val row = query("DECRYPT_ZAP_EVENT", zap, "", pubKey)!!.row()

        assertEquals(mapOf("signature" to "zap note", "result" to "zap note", "event" to "zap note"), row)
    }

    @Test
    fun aZapNeverReadsDataTheAccountEncryptedToItself() {
        // GHSA-m88f-hm7g-65wr: the caller builds the zap event, so its `p` tag or `pubkey` could
        // name the account and its content be any self-encrypted data.
        Nip55ContentProvider.nativeCryptoSound = { true }
        grants(grant("nip04_encrypt"))
        val content = query("NIP04_ENCRYPT", "own secret", pubKey, pubKey)!!.row().getValue("result")
        fun zap(pubkey: String, vararg p: String) = JSONObject()
            .put("kind", 9734)
            .put("pubkey", pubkey)
            .put("content", content)
            .put("tags", JSONArray().apply { p.forEach { put(JSONArray().put("p").put(it)) } })
            .toString()

        for (scope in listOf("nip04_decrypt", "nip44_decrypt", "decrypt_zap_event")) {
            grants(grant(scope))
            for (event in listOf(
                zap(pubKey),
                zap(pubKey.uppercase()),
                zap(otherPubKey, pubKey),
                zap(otherPubKey, pubKey.uppercase()),
                zap(pubKey, pubKey, otherPubKey),
            )) {
                assertNull("$scope: $event", query("DECRYPT_ZAP_EVENT", event, "", pubKey))
            }
        }
    }

    @Test
    fun aBridgedAnswerCarriesSignatureResultAndEvent() {
        // sign_message is never native, and a failed self-test sends encryption to Dart too.
        grants(grant("sign_message"), grant("nip44_encrypt"))
        Nip55ContentProvider.nativeCryptoSound = { false }

        val message = viaFlutter { signMessage("hello") }!!.row()
        val encrypted = viaFlutter { query("NIP44_ENCRYPT", "hello", otherPubKey, pubKey) }!!.row()

        val sign = "dart-sign_message"
        val nip44 = "dart-nip44_encrypt"
        assertEquals(mapOf("signature" to sign, "result" to sign, "event" to sign), message)
        assertEquals(mapOf("signature" to nip44, "result" to nip44, "event" to nip44), encrypted)
    }

    // ── Grants as Dart writes them (#19) ───────────────────────────────────

    @Test
    fun aRememberedKindWithANullRelayIsAnswered() {
        // Android's org.json reads a JSON null as the string "null"; that once made every
        // remembered sign_event miss, so no client was ever answered in the background.
        grants(grant("sign_event", kind = 1, nullScopeKeys = listOf("relayUrl")))

        assertEquals(DART_SIGNATURE, viaFlutter { signEvent(event(1)) }!!.only("signature"))
    }

    @Test
    fun aDecryptGrantForAnyPeerIsAnswered() {
        grants(
            grant("nip44_encrypt", nullScopeKeys = listOf("peerPubkey")),
            grant("nip44_decrypt", nullScopeKeys = listOf("peerPubkey")),
        )
        Nip55ContentProvider.nativeCryptoSound = { true }

        val ciphertext = query("NIP44_ENCRYPT", "hello", otherPubKey, pubKey)!!.row().getValue("result")!!

        assertEquals("hello", query("NIP44_DECRYPT", ciphertext, otherPubKey, pubKey)!!.only("result"))
    }

    @Test
    fun aGrantSavedWithoutTheCallersCertificateMatchesNoCaller() {
        // Dart writes "certificateSha256": null when it could not read the caller's certificate.
        // That grant must not match every certificate, or another app with the same package
        // name could use it (REQ-NIP55-010).
        grants(grant("get_public_key", certificate = null))

        assertNull(query("GET_PUBLIC_KEY", "login"))
    }

    @Test
    fun aGrantFromBeforeCertificatesWereRecordedMatchesNoCaller() {
        // No certificateSha256 key at all: a reinstall signed by someone else must not inherit
        // the old app's remembered decisions (#84).
        grants(
            grant("get_public_key").apply { remove("certificateSha256") },
            grant("sign_event", kind = 1).apply { remove("certificateSha256") },
        )

        assertNull(query("GET_PUBLIC_KEY", "login"))
        assertNull(signEvent(event(1)))
    }

    // ── The provider bound (#18) ───────────────────────────────────────────

    @Test
    fun aQueryDartNeverAnswersReturnsNullWithinTheBound() {
        // flutterChannel records the call but never replies, as a busy or stuck engine would.
        grants(grant("sign_event", kind = 1))
        Nip55ProviderBridge.attach(flutterChannel)

        val started = System.nanoTime()
        var cursor: Cursor? = null
        val worker = Thread { cursor = signEvent(event(1)) }
        worker.start()
        val mainLooper = shadowOf(android.os.Looper.getMainLooper())
        while (worker.isAlive) {
            mainLooper.idle()
            worker.join(5)
        }
        val elapsedMs = (System.nanoTime() - started) / 1_000_000

        assertNull("the client falls back to the intent", cursor)
        assertTrue("Dart was asked", sentToFlutter.isNotEmpty())
        assertTrue("returned after ${elapsedMs} ms", elapsedMs < Nip55ProviderBridge.QUERY_TIMEOUT_MS + 250)
        assertEquals(500L, Nip55ProviderBridge.QUERY_TIMEOUT_MS)
    }

    // ── Never Symudol itself (#11) ─────────────────────────────────────────

    @Test
    fun aGrantForSymudolItselfIsNeverKeptOrMatched() {
        grants(grant("sign_event", kind = 1, packageName = appId), grant("sign_event", kind = 1))
        val mirror = Nip55PermissionMirror(context)

        assertEquals(listOf(client), mirror.listGrants().map { it.packageName })
        assertNull(
            mirror.rememberedDecision(
                appId, "sign_event", pubKey, Nip55PermissionMirror.ScopeInputs(1, null, null), cert(),
            ),
        )
    }

    @Test
    fun symudolAsItsOwnCallerIsNotAnsweredFromGrants() {
        grants(grant("sign_event", kind = 1, packageName = appId, certificate = null))
        shadowOf(provider).setCallingPackage(appId)

        assertNull(signEvent(event(1)))
    }

    // ── How long the key lives (#9) ────────────────────────────────────────

    /** Records what is sent to Flutter, standing in for the engine's channel. */
    private val sentToFlutter = mutableListOf<String>()
    private val flutterChannel = MethodChannel(object : BinaryMessenger {
        override fun send(channel: String, message: ByteBuffer?) { sentToFlutter += channel }
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
            sentToFlutter += channel
        }
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {}
    }, "io.diogel.symudol/nip55")

    @Test
    fun aRememberedKindIsNotSignedOnceTheKeyIsCleared() {
        grants(grant("sign_event", kind = 1))
        Nip55ProviderBridge.attach(flutterChannel)
        Nip55CryptoBridge.clearActiveKey()

        assertNull(signEvent(event(1)))
        shadowOf(android.os.Looper.getMainLooper()).idle()
        assertTrue("nothing is passed on to Flutter to sign", sentToFlutter.isEmpty())
    }

    @Test
    fun aRememberedKindIsSignedBeforeTheLockDeadline() {
        grants(grant("sign_event", kind = 1))
        Nip55CryptoBridge.setLockDeadline(60_000)

        now += 59_999

        assertEquals(DART_SIGNATURE, viaFlutter { signEvent(event(1)) }!!.only("signature"))
    }

    @Test
    fun nothingIsSignedOnceTheLockDeadlineHasPassed() {
        grants(grant("sign_event", kind = 1), grant("sign_message"))
        Nip55ProviderBridge.attach(flutterChannel)
        Nip55CryptoBridge.setLockDeadline(60_000)

        now += 60_000

        assertNull(signEvent(event(1)))
        assertNull(signMessage("hello"))
        assertFalse("the key is gone", Nip55CryptoBridge.hasActiveKey)
        shadowOf(android.os.Looper.getMainLooper()).idle()
        assertTrue("nothing is passed on to Flutter to sign", sentToFlutter.isEmpty())
    }

    @Test
    fun returningToTheForegroundRemovesTheDeadline() {
        grants(grant("sign_event", kind = 1))
        Nip55CryptoBridge.setLockDeadline(60_000)
        Nip55CryptoBridge.clearLockDeadline()

        now += 120_000

        assertNotNull(viaFlutter { signEvent(event(1)) })
    }

    // ── The request's account and kind (#10) ───────────────────────────────

    private val otherPubKey = "c6047f9441ed7d6d3045406e95c07cd85c778e4b8cef3ca7abac09b95c709ee5"
    private val npub = "npub10xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqpkge6d"
    private val otherNpub = "npub1ccz8l9zpa47k6vz9gphftsrumpw80rjt3nhnefat4symjhrsnmjs38mnyd"

    private fun query(authority: String, vararg projection: String): Cursor? = provider.query(
        Uri.parse("content://$appId.$authority"), arrayOf(*projection), null, null, null,
    )

    @Test
    fun aRequestForAnotherAccountIsNotAnswered() {
        grants(grant("sign_event", kind = 1))

        assertNull("current_user at index 2", query("SIGN_EVENT", event(1), "", otherPubKey))
        assertNull("legacy current_user at index 1", query("SIGN_EVENT", event(1), otherPubKey))
        assertNull("as an npub", query("SIGN_EVENT", event(1), "", otherNpub))
    }

    @Test
    fun anUnreadableCurrentUserIsNotAnswered() {
        grants(grant("sign_event", kind = 1))

        assertNull(query("SIGN_EVENT", event(1), "", "not-a-pubkey"))
        assertNull(query("SIGN_EVENT", event(1), "", "nprofile1qqsrhuxx8l9ex335q7he0f09aej04zpazpl0ne2cgukyawd24mayt8g"))
    }

    @Test
    fun theActiveAccountOrNoneIsAnswered() {
        grants(grant("sign_event", kind = 1))

        assertNotNull("hex", viaFlutter { query("SIGN_EVENT", event(1), "", pubKey) })
        assertNotNull("upper-case hex", viaFlutter { query("SIGN_EVENT", event(1), "", pubKey.uppercase()) })
        assertNotNull("npub", viaFlutter { query("SIGN_EVENT", event(1), "", npub) })
        assertNotNull("no current_user", viaFlutter { query("SIGN_EVENT", event(1)) })
        assertNotNull("blank current_user", viaFlutter { query("SIGN_EVENT", event(1), "", "") })
    }

    @Test
    fun otherMethodsCheckTheAccountToo() {
        grants(grant("sign_message"), grant("nip44_encrypt"))

        assertNull(query("SIGN_MESSAGE", "hello", "", otherPubKey))
        assertNull(query("NIP44_ENCRYPT", "hello", otherPubKey, otherPubKey))
        assertNotNull(viaFlutter { query("SIGN_MESSAGE", "hello", "", pubKey) })
        assertNotNull(query("NIP44_ENCRYPT", "hello", otherPubKey, pubKey))
    }

    @Test
    fun anEventWithoutAnIntegerKindIsNotSigned() {
        // A remembered kind-0 grant must not sign an event with no kind as kind 0.
        grants(grant("sign_event", kind = 0), grant("sign_event", kind = 1))

        assertNull("no kind", signEvent("""{"content":"hi","tags":[],"created_at":1700000000}"""))
        assertNull("string kind", signEvent("""{"kind":"1","content":"hi","tags":[],"created_at":1700000000}"""))
        assertNull("float kind", signEvent("""{"kind":1.5,"content":"hi","tags":[],"created_at":1700000000}"""))
        assertNull("null kind", signEvent("""{"kind":null,"content":"hi","tags":[],"created_at":1700000000}"""))
        assertNotNull("kind 0 itself still signs", viaFlutter { signEvent(event(0)) })
    }

    private companion object {
        const val DART_SIGNATURE = "dart-signature"
        const val DART_EVENT = """{"kind":1,"sig":"dart-signature"}"""
    }
}

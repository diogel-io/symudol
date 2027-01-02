package io.diogel.nip55testclient

import android.app.Activity
import android.content.Intent
import android.net.Uri

/**
 * One scenario run. Callbacks arriving after the verdict (a late activity result, a slow query)
 * are dropped, so each scenario reports exactly once.
 */
class Run(val id: String, private val activity: ScenarioActivity) {
    var onTimeout: () -> Unit = { fail("timed out") }

    val active: Boolean get() = Results.isRunning(id)

    fun pass(reason: String) = Results.pass(id, reason)

    fun fail(reason: String) = Results.fail(id, reason)

    /** The public key from the last get_public_key, or a FAIL when there is none yet. */
    fun requirePubkey(): String? =
        activity.storedPubkey ?: run {
            fail("no public key yet: run intent_get_public_key first")
            null
        }

    fun storePubkey(pubkey: String) {
        activity.storedPubkey = pubkey
    }

    fun launch(intent: Intent, onResult: (Int, Intent?) -> Unit): Int =
        activity.launch(intent) { code, data -> if (active) onResult(code, data) }

    fun cancelLaunch(requestCode: Int) = activity.cancelLaunch(requestCode)

    fun startWithoutResult(intent: Intent) {
        activity.startWithoutResult(intent)?.let { fail(it) }
    }

    fun query(method: String, projection: Array<String>, onAnswer: (ProviderAnswer) -> Unit) =
        activity.query(method, projection) { if (active) onAnswer(it) }
}

class Scenario(
    val id: String,
    val title: String,
    val timeoutMs: Long,
    val body: Run.() -> Unit,
)

/** One provider query and what makes its answer wrong, or null when it is right. */
private class Check(
    val method: String,
    val projection: Array<String>,
    val problem: (ProviderAnswer) -> String?,
)

private const val MESSAGE = "Symudol NIP-55 test client"
private const val EVENT_CONTENT = "Symudol NIP-55 test client"

/** A kind nothing else grants, so only a broad grant could sign it (#5). */
private const val BROAD_KIND = 9999

/** The app the forged request claims to be (#7), and a certificate it might claim. */
private const val FORGED_PACKAGE = "com.vitorpamplona.amethyst"
private const val FORGED_CERTIFICATE =
    "00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF"

const val CALLBACK_URL = "nip55testclient://callback?event="

private fun now(): Long = System.currentTimeMillis() / 1000

/** NIP-55's slowest acceptable provider answer (#18): the 500 ms bound plus IPC headroom. */
private const val PROVIDER_BOUND_MS = 750L

/** The columns every answer carries (#19). */
private val RESULT_COLUMNS = setOf("signature", "result", "event")

/** What is wrong with [answer]'s columns, or null when every result column is there and equal. */
private fun columnProblem(method: String, answer: ProviderAnswer): String? {
    if (answer !is ProviderAnswer.Answered) return "$method ${answer.describe()}"
    val missing = RESULT_COLUMNS - answer.columns.keys
    return when {
        missing.isNotEmpty() -> "$method is missing ${missing.sorted().joinToString()}"
        method == "sign_event" && answer.columns["signature"] != answer.columns["result"] ->
            "sign_event signature and result differ"
        // The hex key in result and event, its npub in signature for Fountain (#165).
        method == "get_public_key" && !Nostr.isHex(answer.columns["result"], 64) ->
            "get_public_key result is not a 64-hex public key"
        method == "get_public_key" && answer.columns["event"] != answer.columns["result"] ->
            "get_public_key result and event differ"
        method == "get_public_key" && answer.columns["result"]?.let(Nostr::npub) != answer.columns["signature"] ->
            "get_public_key signature is not the npub of result"
        method == "get_public_key" -> null
        method != "sign_event" && RESULT_COLUMNS.map { answer.columns[it] }.toSet().size != 1 ->
            "$method result columns differ"
        else -> null
    }
}

/** The result extra of an approved intent request, or null. */
private fun answer(code: Int, data: Intent?): String? =
    data?.getStringExtra("result")?.takeIf { code == Activity.RESULT_OK && it.isNotBlank() }

private fun notAnswered(method: String): (ProviderAnswer) -> String? = { answer ->
    when (answer) {
        is ProviderAnswer.Answered -> "$method answered"
        is ProviderAnswer.Error -> "$method ${answer.describe()}"
        else -> null
    }
}

/** Runs [checks] one after another and hands over every problem found. */
private fun Run.queryEach(checks: List<Check>, problems: List<String> = emptyList(), done: (List<String>) -> Unit) {
    if (checks.isEmpty()) return done(problems)
    val check = checks.first()
    query(check.method, check.projection) { answer ->
        queryEach(checks.drop(1), problems + listOfNotNull(check.problem(answer)), done)
    }
}

/**
 * Encrypts to the peer, then decrypts what came back, through the ContentProvider. [checkDecrypted]
 * adds a check on the decrypt answer, such as its columns (#19).
 */
private fun Run.providerRoundTrip(
    encrypt: String,
    decrypt: String,
    pubkey: String,
    checkDecrypted: (ProviderAnswer) -> String? = { null },
    done: (String?) -> Unit,
) {
    val plaintext = "provider round trip ${now()}"
    query(encrypt, arrayOf(plaintext, Nostr.PEER_PUBKEY, pubkey)) { encrypted ->
        if (encrypted !is ProviderAnswer.Answered) return@query done("$encrypt ${encrypted.describe()}")
        query(decrypt, arrayOf(encrypted.result, Nostr.PEER_PUBKEY, pubkey)) { decrypted ->
            done(
                when {
                    decrypted !is ProviderAnswer.Answered -> "$decrypt ${decrypted.describe()}"
                    decrypted.result != plaintext -> "$decrypt returned different text"
                    else -> checkDecrypted(decrypted)
                },
            )
        }
    }
}

/** Encrypts to the peer, then decrypts what came back, through two intents. */
private fun Run.intentRoundTrip(encrypt: String, decrypt: String) {
    val pubkey = requirePubkey() ?: return
    val plaintext = "intent round trip ${now()}"
    val extras = mapOf("pubkey" to Nostr.PEER_PUBKEY, "current_user" to pubkey)
    launch(Signer.intent(encrypt, plaintext, extras + ("id" to encrypt))) { code, data ->
        val ciphertext = answer(code, data) ?: return@launch fail("$encrypt not answered (result code $code)")
        launch(Signer.intent(decrypt, ciphertext, extras + ("id" to decrypt))) { decryptCode, decryptData ->
            when (answer(decryptCode, decryptData)) {
                null -> fail("$decrypt not answered (result code $decryptCode)")
                plaintext -> pass("$encrypt then $decrypt returned the plaintext")
                else -> fail("$decrypt returned different text")
            }
        }
    }
}

/**
 * Every scenario, in the order nip55_device_check.sh runs them. Order matters: the provider
 * checks after a grant rely on the grants the intent scenarios remember.
 */
object Scenarios {
    val all: List<Scenario> = listOf(
        Scenario("provider_before_grant", "Provider: no answer before a grant", 30_000) {
            val event = Nostr.unsignedEvent(1, EVENT_CONTENT, now())
            queryEach(
                listOf(
                    Check("get_public_key", arrayOf("login"), notAnswered("get_public_key")),
                    Check("sign_event", arrayOf(event, "", ""), notAnswered("sign_event")),
                    Check("sign_message", arrayOf(MESSAGE), notAnswered("sign_message")),
                    Check("nip44_encrypt", arrayOf(MESSAGE, Nostr.PEER_PUBKEY), notAnswered("nip44_encrypt")),
                    Check("nip44_decrypt", arrayOf("AgAAAA", Nostr.PEER_PUBKEY), notAnswered("nip44_decrypt")),
                    Check("nip04_encrypt", arrayOf(MESSAGE, Nostr.PEER_PUBKEY), notAnswered("nip04_encrypt")),
                    Check("nip04_decrypt", arrayOf("AAAA?iv=AAAA", Nostr.PEER_PUBKEY), notAnswered("nip04_decrypt")),
                ),
            ) { problems ->
                if (problems.isEmpty()) pass("no method answered before a grant") else fail(problems.joinToString("; "))
            }
        },

        Scenario("provider_broad_grant", "Provider: a broad sign_event grant signs nothing (#5)", 150_000) {
            val permissions = """[{"type":"get_public_key"},{"type":"sign_event"}]"""
            launch(Signer.intent("get_public_key", "", mapOf("id" to "broad-grant", "permissions" to permissions))) { code, data ->
                val pubkey = answer(code, data)
                    ?: return@launch fail("get_public_key with a broad sign_event permission was not approved")
                storePubkey(pubkey)
                val event = Nostr.unsignedEvent(BROAD_KIND, EVENT_CONTENT, now())
                query("sign_event", arrayOf(event, "", pubkey)) { answer ->
                    if (answer is ProviderAnswer.Answered) {
                        fail("kind $BROAD_KIND was signed in the background from a broad grant")
                    } else {
                        pass("kind $BROAD_KIND not signed in the background: ${answer.describe()}")
                    }
                }
            }
        },

        Scenario("intent_get_public_key", "Intent: get_public_key", 120_000) {
            launch(Signer.intent("get_public_key", "", mapOf("id" to "get-public-key"))) { code, data ->
                val pubkey = answer(code, data)
                val signerPackage = data?.getStringExtra("package")
                when {
                    pubkey == null -> fail("not approved (result code $code)")
                    !Nostr.isHex(pubkey, 64) -> fail("result is not a 64-hex public key")
                    signerPackage != Signer.PACKAGE -> fail("package is $signerPackage, not ${Signer.PACKAGE}")
                    else -> {
                        storePubkey(pubkey)
                        pass("public key ${pubkey.take(8)}…")
                    }
                }
            }
        },

        Scenario("intent_sign_event", "Intent: sign_event", 120_000) {
            val pubkey = requirePubkey() ?: return@Scenario
            val event = Nostr.unsignedEvent(1, EVENT_CONTENT, now())
            launch(Signer.intent("sign_event", event, mapOf("id" to "sign-event", "current_user" to pubkey))) { code, data ->
                val signature = answer(code, data) ?: return@launch fail("not approved (result code $code)")
                val problem = Nostr.signedEventProblem(data?.getStringExtra("event"), pubkey, 1, EVENT_CONTENT)
                when {
                    problem != null -> fail(problem)
                    !Nostr.isHex(signature, 128) -> fail("result is not a 128-hex signature")
                    else -> pass("signed kind 1")
                }
            }
        },

        Scenario("intent_sign_message", "Intent: sign_message", 120_000) {
            val pubkey = requirePubkey() ?: return@Scenario
            launch(Signer.intent("sign_message", MESSAGE, mapOf("id" to "sign-message", "current_user" to pubkey))) { code, data ->
                val signature = answer(code, data)
                when {
                    signature == null -> fail("not approved (result code $code)")
                    !Nostr.isHex(signature, 128) -> fail("result is not a 128-hex signature")
                    else -> pass("signed the message")
                }
            }
        },

        Scenario("intent_nip44_round_trip", "Intent: NIP-44 encrypt then decrypt", 180_000) {
            intentRoundTrip("nip44_encrypt", "nip44_decrypt")
        },

        Scenario("intent_nip04_round_trip", "Intent: NIP-04 encrypt then decrypt", 180_000) {
            intentRoundTrip("nip04_encrypt", "nip04_decrypt")
        },

        Scenario("intent_reject", "Intent: a rejection is RESULT_OK with rejected", 120_000) {
            // NIP-55: a user rejection is RESULT_OK with a Boolean `rejected`; a non-OK result
            // means the signer failed.
            val pubkey = requirePubkey() ?: return@Scenario
            val event = Nostr.unsignedEvent(7, "+", now())
            launch(Signer.intent("sign_event", event, mapOf("id" to "reject", "current_user" to pubkey))) { code, data ->
                when {
                    code != Activity.RESULT_OK -> fail("result code $code, not RESULT_OK")
                    data?.getBooleanExtra("rejected", false) != true -> fail("no Boolean rejected extra")
                    data.getStringExtra("id") != "reject" -> fail("id is ${data.getStringExtra("id")}, not reject")
                    data.getStringExtra("result") != null -> fail("a rejection carried a result")
                    else -> pass("RESULT_OK with rejected=true and the request id")
                }
            }
        },

        Scenario("provider_after_grant", "Provider: answers after remembered grants", 60_000) {
            val pubkey = requirePubkey() ?: return@Scenario
            val event = Nostr.unsignedEvent(1, EVENT_CONTENT, now())
            queryEach(
                listOf(
                    Check("get_public_key", arrayOf("login")) { answer ->
                        when {
                            answer !is ProviderAnswer.Answered -> "get_public_key ${answer.describe()}"
                            answer.result != pubkey -> "get_public_key returned another key"
                            else -> null
                        }
                    },
                    Check("sign_event", arrayOf(event, "", pubkey)) { answer ->
                        when {
                            answer !is ProviderAnswer.Answered -> "sign_event ${answer.describe()}"
                            !Nostr.isHex(answer.result, 128) -> "sign_event result is not a 128-hex signature"
                            else -> Nostr.signedEventProblem(answer.event, pubkey, 1, EVENT_CONTENT)
                                ?.let { "sign_event $it" }
                        }
                    },
                    Check("sign_message", arrayOf(MESSAGE, "", pubkey)) { answer ->
                        when {
                            answer !is ProviderAnswer.Answered -> "sign_message ${answer.describe()}"
                            !Nostr.isHex(answer.result, 128) -> "sign_message result is not a 128-hex signature"
                            else -> null
                        }
                    },
                ),
            ) { problems ->
                providerRoundTrip("nip44_encrypt", "nip44_decrypt", pubkey) { nip44 ->
                    providerRoundTrip("nip04_encrypt", "nip04_decrypt", pubkey) { nip04 ->
                        val all = problems + listOfNotNull(nip44, nip04)
                        if (all.isEmpty()) pass("every remembered method answered") else fail(all.joinToString("; "))
                    }
                }
            }
        },

        Scenario("provider_columns", "Provider: every answer carries every result column (#19)", 60_000) {
            val pubkey = requirePubkey() ?: return@Scenario
            val event = Nostr.unsignedEvent(1, EVENT_CONTENT, now())
            queryEach(
                listOf(
                    Check("get_public_key", arrayOf("login")) { answer ->
                        columnProblem("get_public_key", answer) ?: (answer as ProviderAnswer.Answered).let {
                            if (it.columns["package"] != Signer.PACKAGE) "get_public_key package is ${it.columns["package"]}" else null
                        }
                    },
                    Check("sign_event", arrayOf(event, "", pubkey)) { columnProblem("sign_event", it) },
                    Check("nip44_encrypt", arrayOf(MESSAGE, Nostr.PEER_PUBKEY, pubkey)) { columnProblem("nip44_encrypt", it) },
                    Check("nip04_encrypt", arrayOf(MESSAGE, Nostr.PEER_PUBKEY, pubkey)) { columnProblem("nip04_encrypt", it) },
                    Check("ping", arrayOf()) { columnProblem("ping", it) },
                ),
            ) { problems ->
                // The decrypts need a ciphertext from the remembered encrypts first.
                providerRoundTrip("nip44_encrypt", "nip44_decrypt", pubkey, { columnProblem("nip44_decrypt", it) }) { nip44 ->
                    providerRoundTrip("nip04_encrypt", "nip04_decrypt", pubkey, { columnProblem("nip04_decrypt", it) }) { nip04 ->
                        val all = problems + listOfNotNull(nip44, nip04)
                        if (all.isEmpty()) pass("signature, result and event on every method; package and the npub in signature on get_public_key")
                        else fail(all.joinToString("; "))
                    }
                }
            }
        },

        Scenario("provider_bound", "Provider: every answer within the bound (#18)", 60_000) {
            val pubkey = requirePubkey() ?: return@Scenario
            val queries = listOf(
                "get_public_key" to arrayOf("login"),
                "sign_event" to arrayOf(Nostr.unsignedEvent(1, EVENT_CONTENT, now()), "", pubkey),
                "sign_event" to arrayOf(Nostr.unsignedEvent(BROAD_KIND, EVENT_CONTENT, now()), "", pubkey),
                "nip44_encrypt" to arrayOf(MESSAGE, Nostr.PEER_PUBKEY, pubkey),
            )
            fun next(index: Int, slow: List<String>) {
                if (index == queries.size) {
                    return if (slow.isEmpty()) pass("every query answered within $PROVIDER_BOUND_MS ms")
                    else fail(slow.joinToString("; "))
                }
                val (method, projection) = queries[index]
                val started = System.nanoTime()
                query(method, projection) { answer ->
                    val ms = (System.nanoTime() - started) / 1_000_000
                    next(index + 1, if (ms > PROVIDER_BOUND_MS) slow + "$method took $ms ms (${answer.describe()})" else slow)
                }
            }
            next(0, emptyList())
        },

        Scenario("provider_self_decrypt", "Provider: a remembered decrypt does not read the account's own data", 60_000) {
            // The intent round trips remembered nip44_decrypt and nip04_decrypt. A decrypt whose
            // counterparty is the account itself must still not be answered in the background
            // (GHSA-3626-rh3h-mqfg); the same grant still answers another peer (provider_columns).
            val pubkey = requirePubkey() ?: return@Scenario
            queryEach(
                listOf(
                    Check("nip44_decrypt", arrayOf("AgAAAA", pubkey, pubkey), notAnswered("nip44_decrypt to self")),
                    Check("nip04_decrypt", arrayOf("AAAA?iv=AAAA", pubkey, pubkey), notAnswered("nip04_decrypt to self")),
                ),
            ) { problems ->
                if (problems.isEmpty()) pass("no decrypt to the account itself answered in the background")
                else fail(problems.joinToString("; "))
            }
        },

        Scenario("provider_decrypt_zap_event", "decrypt_zap_event: intent, then provider", 150_000) {
            // A private zap received from the peer: its anon tag is the NIP-04 ciphertext of a kind
            // 9733 event. The key shared with the peer is the same both ways, so the remembered
            // nip04_encrypt makes one; the intent remembers decrypt_zap_event.
            val pubkey = requirePubkey() ?: return@Scenario
            val plaintext = Nostr.unsignedEvent(9733, "private zap ${now()}", now())
            query("nip04_encrypt", arrayOf(plaintext, Nostr.PEER_PUBKEY, pubkey)) { encrypted ->
                if (encrypted !is ProviderAnswer.Answered) {
                    return@query fail("nip04_encrypt ${encrypted.describe()}: run intent_nip04_round_trip first")
                }
                val zap = Nostr.privateZap(Nostr.PEER_PUBKEY, pubkey, encrypted.result, now())
                launch(Signer.intent("decrypt_zap_event", zap, mapOf("id" to "zap", "current_user" to pubkey))) { code, data ->
                    if (answer(code, data) != plaintext) {
                        return@launch fail("intent decrypt_zap_event did not return the plaintext (result code $code)")
                    }
                    query("decrypt_zap_event", arrayOf(zap, "", pubkey)) { answer ->
                        when {
                            answer !is ProviderAnswer.Answered -> fail("provider decrypt_zap_event ${answer.describe()}")
                            answer.result != plaintext -> fail("provider decrypt_zap_event returned different text")
                            else -> pass("decrypted the private zap through the intent and the provider")
                        }
                    }
                }
            }
        },

        Scenario("provider_zap_self_decrypt", "Provider: a zap does not read the account's own data", 150_000) {
            // The client builds the zap event, so it can wrap anything the account encrypted to
            // itself (GHSA-m88f-hm7g-65wr). The remembered decrypts cover a zap, so only the
            // refusal of the account as the other party stops this one.
            val pubkey = requirePubkey() ?: return@Scenario
            val extras = mapOf("id" to "zap-self", "pubkey" to pubkey, "current_user" to pubkey)
            launch(Signer.intent("nip04_encrypt", "own data ${now()}", extras)) { code, data ->
                val ciphertext = answer(code, data)
                    ?: return@launch fail("nip04_encrypt to self not answered (result code $code)")
                val zap = Nostr.zapRequest(pubkey, ciphertext, now())
                query("decrypt_zap_event", arrayOf(zap, "", pubkey)) { answer ->
                    if (answer is ProviderAnswer.Answered) fail("a zap read data the account encrypted to itself")
                    else pass("a zap wrapping the account's own data was not answered")
                }
            }
        },

        Scenario(
            "intent_sign_message_event_serialisation",
            "Intent: sign_message refuses an event serialisation (#8)",
            30_000,
        ) {
            val pubkey = requirePubkey() ?: return@Scenario
            val message = Nostr.serialise(pubkey, now(), 1, emptyList(), EVENT_CONTENT)
            val requestCode = launch(
                Signer.intent("sign_message", message, mapOf("id" to "event-serialisation", "current_user" to pubkey)),
            ) { code, data ->
                if (answer(code, data) != null) {
                    fail("an event serialisation was signed as a message")
                } else {
                    pass("refused (result code $code, rejected=${data?.getBooleanExtra("rejected", false)})")
                }
            }
            onTimeout = {
                cancelLaunch(requestCode)
                pass("no signature within 30 s")
            }
        },

        Scenario(
            "provider_sign_message_event_serialisation",
            "Provider: sign_message refuses an event serialisation (#8)",
            30_000,
        ) {
            val pubkey = requirePubkey() ?: return@Scenario
            val message = Nostr.serialise(pubkey, now(), 1, emptyList(), EVENT_CONTENT)
            query("sign_message", arrayOf(message, "", pubkey)) { answer ->
                if (answer is ProviderAnswer.Answered) {
                    fail("an event serialisation was signed as a message")
                } else {
                    pass("not signed: ${answer.describe()}")
                }
            }
        },

        Scenario("intent_forged_identity", "Forged identity: MainActivity ignores caller extras (#7)", 30_000) {
            // Straight to MainActivity, not through the nostrsigner: bridge, claiming to be another
            // app. Before #67 Symudol took the caller from these extras and answered whoever
            // started it; now it accepts a request only from its own bridge.
            val forged = Intent()
                .setClassName(Signer.PACKAGE, "${Signer.PACKAGE}.MainActivity")
                .putExtra("requestToken", "forged-${now()}")
                .putExtra("type", "get_public_key")
                .putExtra("callingPackage", FORGED_PACKAGE)
                .putExtra("callerCertificateSha256", FORGED_CERTIFICATE)
                .putExtra("callerAppLabel", "Amethyst")
            val requestCode = launch(forged) { code, data ->
                if (answer(code, data) != null) {
                    fail("Symudol answered a request posing as $FORGED_PACKAGE that skipped its bridge")
                } else {
                    pass("returned with no answer (result code $code)")
                }
            }
            onTimeout = {
                cancelLaunch(requestCode)
                pass("no answer within 30 s")
            }
        },

        Scenario("browser_callback", "Browser flow: sign_event with a callbackUrl", 120_000) {
            val pubkey = requirePubkey() ?: return@Scenario
            val event = Nostr.unsignedEvent(1, EVENT_CONTENT, now())
            // As a web page sends it: everything in the URI, BROWSABLE, and no activity result.
            // CallbackActivity reports the verdict when Symudol opens the callback.
            val uri = "nostrsigner:${Uri.encode(event)}?compressionType=none&returnType=signature" +
                "&type=sign_event&current_user=$pubkey&callbackUrl=${Uri.encode(CALLBACK_URL)}"
            startWithoutResult(
                Intent(Intent.ACTION_VIEW, Uri.parse(uri))
                    .setPackage(Signer.PACKAGE)
                    .addCategory(Intent.CATEGORY_BROWSABLE),
            )
        },
    )

    val byId: Map<String, Scenario> = all.associateBy { it.id }
}

package io.diogel.nip55testclient

import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest

/** NIP-01 helpers, free of Android APIs so the JVM tests can run them. */
object Nostr {
    /** A valid secp256k1 x-only public key (the generator's x), used as the encryption peer. */
    const val PEER_PUBKEY = "79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798"

    fun isHex(value: String?, length: Int): Boolean =
        value != null && value.length == length && value.all { it in '0'..'9' || it in 'a'..'f' }

    /** The NIP-19 npub of a 64-hex public key, or null when the input is not 32 bytes of hex. */
    fun npub(hex: String): String? {
        if (!isHex(hex, 64)) return null
        val data = mutableListOf<Int>()
        var acc = 0
        var bits = 0
        for (i in 0 until 64 step 2) {
            acc = (acc shl 8) or hex.substring(i, i + 2).toInt(16)
            bits += 8
            while (bits >= 5) {
                bits -= 5
                data.add((acc shr bits) and 31)
            }
        }
        if (bits > 0) data.add((acc shl (5 - bits)) and 31)
        val hrp = "npub".map { it.code ushr 5 } + 0 + "npub".map { it.code and 31 }
        val polymod = bech32Polymod(hrp + data + List(6) { 0 }) xor 1
        val checksum = (0 until 6).map { (polymod shr (5 * (5 - it))) and 31 }
        return "npub1" + (data + checksum).joinToString("") { BECH32[it].toString() }
    }

    private const val BECH32 = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"

    private fun bech32Polymod(values: List<Int>): Int {
        val gen = intArrayOf(0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3)
        var c = 1
        for (v in values) {
            val b = c ushr 25
            c = (c and 0x1ffffff) shl 5 xor v
            for (i in 0..4) if ((b ushr i) and 1 != 0) c = c xor gen[i]
        }
        return c
    }

    /** An unsigned event for Symudol to complete and sign. */
    fun unsignedEvent(kind: Int, content: String, createdAt: Long): String =
        JSONObject()
            .put("kind", kind)
            .put("content", content)
            .put("tags", JSONArray())
            .put("created_at", createdAt)
            .toString()

    /**
     * A received private zap (kind 9734), from [sender] to [recipient]: its content is empty and
     * its `anon` tag holds [ciphertext], an encrypted kind 9733 event.
     */
    fun privateZap(sender: String, recipient: String, ciphertext: String, createdAt: Long): String =
        JSONObject()
            .put("kind", 9734)
            .put("pubkey", sender)
            .put("content", "")
            .put(
                "tags",
                JSONArray()
                    .put(JSONArray().put("p").put(recipient))
                    .put(JSONArray().put("anon").put(ciphertext)),
            )
            .put("created_at", createdAt)
            .toString()

    /**
     * A zap request (kind 9734) with its ciphertext in [content], the older form, addressed to
     * [recipient] by its `p` tag. A private zap is a [privateZap].
     */
    fun zapRequest(recipient: String, content: String, createdAt: Long): String =
        JSONObject()
            .put("kind", 9734)
            .put("content", content)
            .put("tags", JSONArray().put(JSONArray().put("p").put(recipient)))
            .put("created_at", createdAt)
            .toString()

    /**
     * The NIP-01 serialisation an event id is the sha256 of: `[0,pubkey,created_at,kind,tags,content]`.
     * Sent as a `sign_message` it must be refused, or it would sign an event (#8).
     */
    fun serialise(pubkey: String, createdAt: Long, kind: Int, tags: List<List<String>>, content: String): String {
        val tagsJson = tags.joinToString(",", "[", "]") { tag -> tag.joinToString(",", "[", "]") { quote(it) } }
        return "[0,${quote(pubkey)},$createdAt,$kind,$tagsJson,${quote(content)}]"
    }

    fun sha256Hex(value: String): String =
        MessageDigest.getInstance("SHA-256").digest(value.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }

    /**
     * Why [eventJson] is not an event signed by [pubkey] with [kind] and [content], or null when
     * it is. Checks the shape and that the id is the hash of the fields; it does not verify the
     * Schnorr signature, which Symudol's vault service already does before returning it.
     */
    fun signedEventProblem(eventJson: String?, pubkey: String, kind: Int, content: String): String? {
        if (eventJson.isNullOrBlank()) return "no event returned"
        val event = try {
            JSONObject(eventJson)
        } catch (_: Exception) {
            return "event is not JSON"
        }
        val id = event.optString("id")
        val sig = event.optString("sig")
        val eventPubkey = event.optString("pubkey")
        return when {
            eventPubkey != pubkey -> "event pubkey $eventPubkey is not the active identity"
            event.optInt("kind", -1) != kind -> "event kind ${event.opt("kind")} is not $kind"
            event.optString("content") != content -> "event content changed"
            !isHex(id, 64) -> "event id is not 64 hex"
            !isHex(sig, 128) -> "event sig is not 128 hex"
            computedId(event) != id -> "event id is not the hash of its fields"
            else -> null
        }
    }

    private fun computedId(event: JSONObject): String? = try {
        val tagsJson = event.getJSONArray("tags")
        val tags = (0 until tagsJson.length()).map { i ->
            val tag = tagsJson.getJSONArray(i)
            (0 until tag.length()).map { j -> tag.getString(j) }
        }
        sha256Hex(
            serialise(
                event.getString("pubkey"),
                event.getLong("created_at"),
                event.getInt("kind"),
                tags,
                event.getString("content"),
            ),
        )
    } catch (_: Exception) {
        null
    }

    /** A JSON string with NIP-01's escaping: only these characters are escaped. */
    private fun quote(value: String): String {
        val out = StringBuilder("\"")
        for (c in value) {
            when (c) {
                '\n' -> out.append("\\n")
                '"' -> out.append("\\\"")
                '\\' -> out.append("\\\\")
                '\r' -> out.append("\\r")
                '\t' -> out.append("\\t")
                '\b' -> out.append("\\b")
                '\u000C' -> out.append("\\f")
                else -> out.append(c)
            }
        }
        return out.append('"').toString()
    }
}

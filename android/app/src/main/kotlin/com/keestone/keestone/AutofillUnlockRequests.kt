package com.keestone.keestone

internal data class AutofillSelection(
    val targetLabel: String,
    val username: Boolean,
    val password: Boolean,
    val associationPackage: String? = null,
)

internal fun autofillAssociationPackage(packageName: String, domain: String?, trustedBrowser: Boolean): String? =
    packageName.takeIf { domain == null && !trustedBrowser }

internal object AutofillUnlockRequests {
    private data class Request(val selection: AutofillSelection?, val callback: (Boolean, String?) -> Unit)
    private val requests = mutableMapOf<String, Request>()

    fun register(token: String, callback: (Boolean) -> Unit) {
        requests[token] = Request(null) { ready, _ -> callback(ready) }
    }

    fun registerSelection(token: String, selection: AutofillSelection, callback: (String?) -> Unit) {
        requests[token] = Request(selection) { _, uuid -> callback(uuid) }
    }

    fun contains(token: String?) = token != null && requests.containsKey(token)

    fun selection(token: String) = requests[token]?.selection

    fun complete(token: String, ready: Boolean, uuid: String? = null): Boolean {
        val request = requests[token] ?: return false
        if (ready && (request.selection != null) != !uuid.isNullOrEmpty()) return false
        requests.remove(token)
        request.callback(ready, uuid?.takeIf { ready })
        return true
    }

    fun remove(token: String) {
        requests.remove(token)
    }
}

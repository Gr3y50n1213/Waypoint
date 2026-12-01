package org.waypoint.core

import android.app.Activity
import android.os.Build
import android.os.CancellationSignal
import androidx.credentials.CreateCredentialResponse
import androidx.credentials.CreatePublicKeyCredentialRequest
import androidx.credentials.CreatePublicKeyCredentialResponse
import androidx.credentials.CredentialManager
import androidx.credentials.CredentialManagerCallback
import androidx.credentials.GetCredentialRequest
import androidx.credentials.GetCredentialResponse
import androidx.credentials.GetPublicKeyCredentialOption
import androidx.credentials.PublicKeyCredential
import androidx.credentials.exceptions.CreateCredentialCancellationException
import androidx.credentials.exceptions.CreateCredentialException
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.exceptions.NoCredentialException
import java.util.concurrent.Executors

/**
 * Passkeys through Android's Credential Manager (docs/adr/0012-passkeys.md). The app hands over
 * the WebAuthn options the server made (as JSON) and gets the phone's answer back as JSON. The
 * passkey's PRF secret is in that answer; the Dart side takes it out before anything is sent to
 * the server.
 *
 * Errors come back as one short code: "cancelled" (the person closed the sheet), "none" (no
 * passkey for this server on the phone), "unsupported" (Android too old) or "failed: <reason>".
 */
object WaypointPasskeys {
    private val executor = Executors.newSingleThreadExecutor()

    /** Passkeys need Android 9 or later. */
    fun supported(): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P

    fun create(activity: Activity, requestJson: String, done: (String?, String?) -> Unit) {
        if (!supported()) return done(null, "unsupported")
        val request = CreatePublicKeyCredentialRequest(requestJson)
        CredentialManager.create(activity).createCredentialAsync(
            activity,
            request,
            CancellationSignal(),
            executor,
            object : CredentialManagerCallback<CreateCredentialResponse, CreateCredentialException> {
                override fun onResult(result: CreateCredentialResponse) {
                    val r = result as? CreatePublicKeyCredentialResponse
                    if (r == null) done(null, "failed: not a passkey") else done(r.registrationResponseJson, null)
                }

                override fun onError(e: CreateCredentialException) {
                    done(null, if (e is CreateCredentialCancellationException) "cancelled" else "failed: ${e.type}")
                }
            },
        )
    }

    fun get(activity: Activity, requestJson: String, done: (String?, String?) -> Unit) {
        if (!supported()) return done(null, "unsupported")
        val request = GetCredentialRequest(listOf(GetPublicKeyCredentialOption(requestJson)))
        CredentialManager.create(activity).getCredentialAsync(
            activity,
            request,
            CancellationSignal(),
            executor,
            object : CredentialManagerCallback<GetCredentialResponse, GetCredentialException> {
                override fun onResult(result: GetCredentialResponse) {
                    val c = result.credential as? PublicKeyCredential
                    if (c == null) done(null, "failed: not a passkey") else done(c.authenticationResponseJson, null)
                }

                override fun onError(e: GetCredentialException) {
                    done(
                        null,
                        when (e) {
                            is GetCredentialCancellationException -> "cancelled"
                            is NoCredentialException -> "none"
                            else -> "failed: ${e.type}"
                        },
                    )
                }
            },
        )
    }
}

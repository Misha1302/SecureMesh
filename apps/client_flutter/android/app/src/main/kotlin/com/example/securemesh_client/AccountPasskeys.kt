package com.example.securemesh_client

import android.app.Activity
import android.content.pm.PackageManager
import android.os.Build
import android.os.CancellationSignal
import android.util.Base64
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
import androidx.credentials.exceptions.CreateCredentialNoCreateOptionException
import androidx.credentials.exceptions.CreateCredentialProviderConfigurationException
import androidx.credentials.exceptions.CreateCredentialUnsupportedException
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.exceptions.GetCredentialProviderConfigurationException
import androidx.credentials.exceptions.GetCredentialUnsupportedException
import androidx.credentials.exceptions.NoCredentialException
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest
import java.util.concurrent.Executor
import org.json.JSONObject

internal class AccountPasskeys(private val activity: Activity) {
    private val rp get() = activity.getString(R.string.passkey_rp_id)
    private val manager by lazy { CredentialManager.create(activity) }
    private val executor = Executor { activity.runOnUiThread(it) }
    private class Operation(val result: MethodChannel.Result, val signal: CancellationSignal = CancellationSignal())
    private var active: Operation? = null

    private fun origin(): String? {
        if (Build.VERSION.SDK_INT < 28 || rp.isEmpty()) return null
        val signer = activity.packageManager.getPackageInfo(activity.packageName, PackageManager.GET_SIGNING_CERTIFICATES)
            .signingInfo?.apkContentsSigners?.singleOrNull() ?: return null
        val hash = MessageDigest.getInstance("SHA-256").digest(signer.toByteArray())
        return "android:apk-key-hash:" + Base64.encodeToString(hash, Base64.NO_WRAP or Base64.NO_PADDING or Base64.URL_SAFE)
    }

    private fun finish(op: Operation, json: String? = null, code: String = "PASSKEY_FAILED") {
        if (active !== op) return
        active = null
        if (json == null) op.result.error(code, null, null) else op.result.success(json)
    }

    fun cancel() {
        active?.let { op ->
            finish(op, code = "PASSKEY_CANCELLED")
            op.signal.cancel()
        }
    }

    private fun errorCode(e: Exception) = when (e) {
        is CreateCredentialCancellationException, is GetCredentialCancellationException -> "PASSKEY_CANCELLED"
        is CreateCredentialNoCreateOptionException, is NoCredentialException,
        is CreateCredentialProviderConfigurationException, is GetCredentialProviderConfigurationException,
        is CreateCredentialUnsupportedException, is GetCredentialUnsupportedException -> "PASSKEY_UNAVAILABLE"
        else -> "PASSKEY_FAILED"
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "origin") { result.success(origin()); return }
        if (call.method !in setOf("create", "get")) { result.notImplemented(); return }
        if (origin() == null) { result.error("PASSKEY_UNAVAILABLE", null, null); return }
        if (active != null) { result.error("PASSKEY_BUSY", null, null); return }
        val op = Operation(result)
        active = op
        try {
            val json = requireNotNull(call.argument<String>("requestJson"))
            require(json.length in 2..65536)
            val options = JSONObject(json)
            if (call.method == "create") {
                require(options.getJSONObject("rp").getString("id") == rp)
                manager.createCredentialAsync(activity, CreatePublicKeyCredentialRequest(json), op.signal, executor,
                    object : CredentialManagerCallback<CreateCredentialResponse, CreateCredentialException> {
                        override fun onResult(result: CreateCredentialResponse) =
                            finish(op, (result as? CreatePublicKeyCredentialResponse)?.registrationResponseJson)
                        override fun onError(e: CreateCredentialException) = finish(op, code = errorCode(e))
                    })
            } else {
                require(options.getString("rpId") == rp)
                val request = GetCredentialRequest(listOf(GetPublicKeyCredentialOption(json)))
                manager.getCredentialAsync(activity, request, op.signal, executor,
                    object : CredentialManagerCallback<GetCredentialResponse, GetCredentialException> {
                        override fun onResult(result: GetCredentialResponse) =
                            finish(op, (result.credential as? PublicKeyCredential)?.authenticationResponseJson)
                        override fun onError(e: GetCredentialException) = finish(op, code = errorCode(e))
                    })
            }
        } catch (e: Exception) {
            finish(op, code = errorCode(e))
        }
    }
}

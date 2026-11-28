package app.flightday

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** No token, IV or ciphertext enters logs or external storage. Backups are disabled in the public manifest. */
class CredentialVault(private val context: Context) {
    private val alias = "flightday.connection.v1"
    private val prefs = context.getSharedPreferences("encrypted_connection", Context.MODE_PRIVATE)
    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true).build())
        }.generateKey()
    }
    @Synchronized fun save(value: JSONObject) {
        require(value.getString("token").isNotBlank())
        HaUrlPolicy.validate(value.getString("url"))
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()); updateAAD(context.packageName.toByteArray()) }
        val blob = JSONObject().put("iv", Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .put("data", Base64.encodeToString(cipher.doFinal(value.toString().toByteArray(Charsets.UTF_8)), Base64.NO_WRAP))
        check(prefs.edit().putString("v1", blob.toString()).commit())
        HaUrlPolicy.configured=value.getString("url")
    }
    @Synchronized fun clear() {
        check(prefs.edit().remove("v1").commit())
        HaUrlPolicy.configured = null
    }
    @Synchronized fun load(): JSONObject? {
        val stored = prefs.getString("v1", null) ?: return null
        val blob = JSONObject(stored)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, Base64.decode(blob.getString("iv"), Base64.NO_WRAP)))
            updateAAD(context.packageName.toByteArray())
        }
        // Corrupt or invalidated credentials fail closed; never silently overwrite them.
        return JSONObject(String(cipher.doFinal(Base64.decode(blob.getString("data"), Base64.NO_WRAP)), Charsets.UTF_8)).also { HaUrlPolicy.validate(it.getString("url")); HaUrlPolicy.configured=it.getString("url") }
    }
}

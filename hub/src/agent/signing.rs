//! Independent device and result keys; never register public keys automatically.
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use ed25519_dalek::{Signer, SigningKey, pkcs8::DecodePrivateKey};
use serde_json::{Value, json};
use std::path::Path;
pub fn load(path: &Path) -> anyhow::Result<SigningKey> {
    let resolved = std::fs::canonicalize(path)?;
    let path = resolved.as_path();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        anyhow::ensure!(
            std::fs::metadata(path)?.permissions().mode() & 0o777 == 0o600,
            "key permissions"
        );
        anyhow::ensure!(
            std::fs::metadata(
                path.parent()
                    .ok_or_else(|| anyhow::anyhow!("key directory"))?
            )?
            .permissions()
            .mode()
                & 0o777
                == 0o700,
            "key directory permissions"
        );
    }
    for parent in path.ancestors().skip(1) {
        anyhow::ensure!(
            !parent.join("Cargo.toml").exists() && !parent.join(".git").exists(),
            "key must be outside repositories"
        );
    }
    SigningKey::from_pkcs8_pem(std::str::from_utf8(&super::private_bytes(path)?)?)
        .map_err(|_| anyhow::anyhow!("invalid PKCS8 key"))
}
pub fn sign(result: &mut Value, kid: &str, key: &SigningKey) -> anyhow::Result<()> {
    anyhow::ensure!(
        super::contract::matches(r"^[a-z0-9][a-z0-9-]{2,39}$", kid),
        "invalid kid"
    );
    result
        .as_object_mut()
        .ok_or_else(|| anyhow::anyhow!("invalid result"))?
        .remove("sig");
    result["kid"] = json!(kid);
    result["sig"] = json!(URL_SAFE_NO_PAD.encode(key.sign(&serde_jcs::to_vec(result)?).to_bytes()));
    Ok(())
}
pub fn public(kid: &str, key: &SigningKey) -> Value {
    json!({"kid":kid,"alg":"Ed25519","publicKey":URL_SAFE_NO_PAD.encode(key.verifying_key().to_bytes())})
}
#[cfg(test)]
mod tests {
    use super::*;
    use ed25519_dalek::{Signature, Verifier};
    #[test]
    fn signed_jcs() {
        let k = SigningKey::from_bytes(&[9; 32]);
        let mut v = json!({"seq":2,"requestId":"test"});
        sign(&mut v, "fd-test-key", &k).unwrap();
        let s = Signature::from_slice(&URL_SAFE_NO_PAD.decode(v["sig"].as_str().unwrap()).unwrap())
            .unwrap();
        v.as_object_mut().unwrap().remove("sig");
        k.verifying_key()
            .verify(&serde_jcs::to_vec(&v).unwrap(), &s)
            .unwrap();
        assert_eq!(public("fd-test-key", &k)["alg"], "Ed25519");
    }
}

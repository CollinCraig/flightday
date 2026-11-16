//! Usage: agent-relay-double PUBLIC_KEY_BASE64URL [ENVELOPE_FILE]
use base64::Engine;
#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let args: Vec<_> = std::env::args().collect();
    let raw = base64::engine::general_purpose::URL_SAFE_NO_PAD.decode(
        args.get(1)
            .ok_or_else(|| anyhow::anyhow!("public key required"))?,
    )?;
    let bytes: [u8; 32] = raw
        .try_into()
        .map_err(|_| anyhow::anyhow!("invalid public key"))?;
    let double = omarchy_wall::agent::relay_double::Double::new(
        "local-flightday".into(),
        ed25519_dalek::VerifyingKey::from_bytes(&bytes)?,
    );
    if let Some(path) = args.get(2) {
        double
            .store
            .lock()
            .await
            .items
            .push(serde_json::from_slice(&std::fs::read(path)?)?)
    }
    let (url, task) = double.listen().await?;
    println!("Local relay double: {url}");
    task.await?;
    Ok(())
}

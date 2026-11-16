use clap::Parser;
#[derive(Parser)]
#[command(version, about = "Flight Day Hub")]
struct Args {
    #[arg(long, env = "WALLHUB_CONFIG")]
    config: Option<std::path::PathBuf>,
}
#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let c = omarchy_wall::hub::Config::load(Args::parse().config)?;
    let listener = tokio::net::TcpListener::bind(&c.bind).await?;
    omarchy_wall::hub::ensure_prefs_token(&c.data_dir)?;
    let mut a = omarchy_wall::hub::App::new(c).await?;
    a.agent = omarchy_wall::agent::start(
        a.config.agent.clone(),
        a.config.ha_url.clone(),
        a.config.data_dir.clone(),
        a.tx.clone(),
    )?;
    a.start()?;
    eprintln!(
        "Flight Day Hub ready on {} — Home Assistant → Flight Day → Hub",
        listener.local_addr()?
    );
    axum::serve(
        listener,
        omarchy_wall::hub::router(a)?.into_make_service_with_connect_info::<std::net::SocketAddr>(),
    )
    .with_graceful_shutdown(async {
        #[cfg(unix)]
        {
            if let Ok(mut term) =
                tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
            {
                tokio::select! {_=tokio::signal::ctrl_c()=>{},_=term.recv()=>{}}
            } else {
                let _ = tokio::signal::ctrl_c().await;
            }
        }
        #[cfg(not(unix))]
        {
            let _ = tokio::signal::ctrl_c().await;
        }
    })
    .await?;
    Ok(())
}

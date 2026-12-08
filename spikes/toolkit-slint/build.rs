use slint_build::{CompilerConfiguration, EmbedResourcesKind};

fn main() {
    // Style is picked at build time: `RB_STYLE=cupertino cargo build --release`.
    println!("cargo:rerun-if-env-changed=RB_STYLE");
    let style = std::env::var("RB_STYLE").unwrap_or_else(|_| "fluent".into());
    let cfg = CompilerConfiguration::new()
        .with_style(style)
        // fonts and images are embedded: the binary is self-contained
        .embed_resources(EmbedResourcesKind::EmbedFiles);
    slint_build::compile_with_config("ui/app.slint", cfg).unwrap();
}

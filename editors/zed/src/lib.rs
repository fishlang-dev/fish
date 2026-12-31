use zed_extension_api::{self as zed, settings::LspSettings, LanguageServerId, Result, Worktree};

struct FishExtension;

impl zed::Extension for FishExtension {
    fn new() -> Self {
        Self
    }

    fn language_server_command(
        &mut self,
        language_server_id: &LanguageServerId,
        worktree: &Worktree,
    ) -> Result<zed::Command> {
        let settings = LspSettings::for_worktree(language_server_id.as_ref(), worktree).ok();
        let binary_settings = settings.and_then(|s| s.binary);

        let command = binary_settings
            .as_ref()
            .and_then(|b| b.path.clone())
            .or_else(|| worktree.which("fishc"))
            .ok_or_else(|| {
                "fishc not found on PATH; install fishc or set lsp.fishc.binary.path in Zed settings".to_string()
            })?;

        let args = binary_settings
            .as_ref()
            .and_then(|b| b.arguments.clone())
            .unwrap_or_else(|| vec!["lsp".to_string()]);

        let env = binary_settings
            .and_then(|b| b.env)
            .map(|e| e.into_iter().collect())
            .unwrap_or_else(|| worktree.shell_env());

        Ok(zed::Command { command, args, env })
    }
}

zed::register_extension!(FishExtension);

fn main() {
    tauri_build::try_build(
        tauri_build::Attributes::new().app_manifest(
            tauri_build::AppManifest::new().commands(&[
                "settings_get",
                "settings_save",
                "account_login",
                "account_register",
                "device_register",
                "device_unbind",
                "account_logout",
                "config_get",
                "config_set",
                "agent_detect",
                "agent_model_save",
                "agent_start",
                "agent_stop",
                "agent_req",
                "open_dialog",
                "focus_device",
                "engine_status",
                "window_prefs_save",
            ]),
        ),
    )
    .expect("failed to run tauri build script");
}

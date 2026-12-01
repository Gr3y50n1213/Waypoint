//! Native entry points for platform glue. See `api` for the actual behaviour.

pub mod account_api;
pub mod api;
mod archive;
pub mod content_api;
mod follows_api;
mod ledger_api;
mod places_api;
mod sensors_api;
pub mod sync_api;

#[cfg(target_os = "android")]
mod android {
    use jni::errors::ThrowRuntimeExAndDefault;
    use jni::objects::{JClass, JString};
    use jni::{jni_mangle, EnvUnowned};

    /// `org.waypoint.core.NativeCore.call(method, argsJson): String`
    #[jni_mangle("org.waypoint.core.NativeCore")]
    pub fn call<'local>(
        mut env: EnvUnowned<'local>,
        _class: JClass<'local>,
        method: JString<'local>,
        args: JString<'local>,
    ) -> JString<'local> {
        env.with_env(|env| -> Result<_, jni::errors::Error> {
            let m = method.to_string();
            let a = args.to_string();
            JString::from_str(env, crate::api::dispatch(&m, &a))
        })
        .resolve::<ThrowRuntimeExAndDefault>()
    }
}

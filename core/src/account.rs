//! Account login with OPAQUE (RFC 9807): the password never leaves the device, not even as a
//! hash the server could attack. Both sides live here so there is exactly one implementation of
//! the security-critical code (PLAN.md 14, docs/api/account-protocol.md).
//!
//! What a successful login gives the client besides proof of identity is an **export key**,
//! derived from the password and unknown to the server. The client uses it to unlock its
//! encrypted key bundle (see `keys.rs`); the server only ever stores ciphertext.
//!
//! Library: `opaque-ke` 4.0.1 (stable; ADR 0006), cipher suite ristretto255 + 3DH + SHA-512 and
//! Argon2id for the password stretching.

use argon2::{Algorithm, Argon2, Params, Version};
use opaque_ke::{
    CipherSuite, ClientLogin, ClientLoginFinishParameters, ClientRegistration,
    ClientRegistrationFinishParameters, CredentialFinalization, CredentialRequest,
    CredentialResponse, Identifiers, RegistrationRequest, RegistrationResponse, RegistrationUpload,
    Ristretto255, ServerLogin, ServerLoginParameters, ServerRegistration, ServerSetup, TripleDh,
};
use rand_core::OsRng;
use zeroize::Zeroizing;

/// Password stretching cost, fixed for every account created with this version: Argon2id,
/// 64 MiB, 3 passes, 1 lane. It cannot change for an existing account without re-registering, so
/// the account records `KDF_VERSION` and a later version can raise it at the next password
/// entry.
pub const KDF_VERSION: u8 = 1;
const ARGON_MEMORY_KIB: u32 = 64 * 1024;
const ARGON_PASSES: u32 = 3;
const ARGON_LANES: u32 = 1;

pub struct Suite;

impl CipherSuite for Suite {
    type OprfCs = Ristretto255;
    type KeyExchange = TripleDh<Ristretto255, sha2::Sha512>;
    type Ksf = Argon2<'static>;
}

fn stretcher() -> Result<Argon2<'static>, AccountError> {
    let params = Params::new(ARGON_MEMORY_KIB, ARGON_PASSES, ARGON_LANES, None)
        .map_err(|_| AccountError::Config)?;
    Ok(Argon2::new(Algorithm::Argon2id, Version::V0x13, params))
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum AccountError {
    /// A message was malformed or from a different protocol version.
    #[error("malformed message")]
    Malformed,
    /// Wrong password, or the server's answer did not check out. The two are not told apart.
    #[error("login failed")]
    LoginFailed,
    #[error("account configuration error")]
    Config,
    #[error("random number generator failed")]
    Random,
}

/// The one rule for account names, used by the app and the server so both bind the identical
/// name into the login: lower-case, 3 to 32 characters of a-z, 0-9, dot, underscore or hyphen.
/// Returns None for a name that is not allowed. Callers pass the result (not what the person
/// typed) to every function in this module.
pub fn normalize_username(username: &str) -> Option<String> {
    let u = username.trim().to_lowercase();
    let ok = (3..=32).contains(&u.len())
        && u.bytes().all(|b| {
            b.is_ascii_lowercase() || b.is_ascii_digit() || matches!(b, b'.' | b'_' | b'-')
        });
    ok.then_some(u)
}

fn ids(username: &[u8]) -> Identifiers<'_> {
    Identifiers {
        client: Some(username),
        server: None,
    }
}

// ---------------------------------------------------------------------------------------------
// Client side (runs on the phone)
// ---------------------------------------------------------------------------------------------

pub mod client {
    use super::*;

    /// Step 1 of creating an account.
    pub struct RegisterStart {
        state: ClientRegistration<Suite>,
        /// Send this to the server.
        pub message: Vec<u8>,
    }

    pub fn register_start(password: &[u8]) -> Result<RegisterStart, AccountError> {
        let r = ClientRegistration::<Suite>::start(&mut OsRng, password)
            .map_err(|_| AccountError::Malformed)?;
        Ok(RegisterStart {
            state: r.state,
            message: r.message.serialize().to_vec(),
        })
    }

    pub struct RegisterFinish {
        /// Send this to the server to finish creating the account.
        pub message: Vec<u8>,
        /// Derived from the password; the server never has it. Unlocks the key bundle.
        pub export_key: Zeroizing<Vec<u8>>,
    }

    impl RegisterStart {
        pub fn finish(
            self,
            password: &[u8],
            username: &[u8],
            server_message: &[u8],
        ) -> Result<RegisterFinish, AccountError> {
            let response = RegistrationResponse::<Suite>::deserialize(server_message)
                .map_err(|_| AccountError::Malformed)?;
            let ksf = stretcher()?;
            let params = ClientRegistrationFinishParameters::new(ids(username), Some(&ksf));
            let r = self
                .state
                .finish(&mut OsRng, password, response, params)
                .map_err(|_| AccountError::Malformed)?;
            Ok(RegisterFinish {
                message: r.message.serialize().to_vec(),
                export_key: Zeroizing::new(r.export_key.to_vec()),
            })
        }
    }

    /// Step 1 of logging in.
    pub struct LoginStart {
        state: ClientLogin<Suite>,
        pub message: Vec<u8>,
    }

    pub fn login_start(password: &[u8]) -> Result<LoginStart, AccountError> {
        let r = ClientLogin::<Suite>::start(&mut OsRng, password)
            .map_err(|_| AccountError::Malformed)?;
        Ok(LoginStart {
            state: r.state,
            message: r.message.serialize().to_vec(),
        })
    }

    pub struct LoginFinish {
        /// Send this to the server to prove the password is right.
        pub message: Vec<u8>,
        /// Shared with the server for this login only.
        pub session_key: Zeroizing<Vec<u8>>,
        /// The same key as at registration (see [`RegisterFinish::export_key`]).
        pub export_key: Zeroizing<Vec<u8>>,
    }

    impl LoginStart {
        pub fn finish(
            self,
            password: &[u8],
            username: &[u8],
            server_message: &[u8],
        ) -> Result<LoginFinish, AccountError> {
            let response = CredentialResponse::<Suite>::deserialize(server_message)
                .map_err(|_| AccountError::Malformed)?;
            let ksf = stretcher()?;
            let params = ClientLoginFinishParameters::new(None, ids(username), Some(&ksf));
            // A wrong password and a forged server answer both land here and are not told apart.
            let r = self
                .state
                .finish(&mut OsRng, password, response, params)
                .map_err(|_| AccountError::LoginFailed)?;
            Ok(LoginFinish {
                message: r.message.serialize().to_vec(),
                session_key: Zeroizing::new(r.session_key.to_vec()),
                export_key: Zeroizing::new(r.export_key.to_vec()),
            })
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Server side (runs on the entry node)
// ---------------------------------------------------------------------------------------------

pub mod server {
    use super::*;

    /// The server's long-term OPAQUE secret and keys. Created once, kept in the data directory,
    /// never leaves the server. Losing it makes every password file useless.
    pub struct Setup(ServerSetup<Suite>);

    impl Setup {
        pub fn generate() -> Self {
            Setup(ServerSetup::<Suite>::new(&mut OsRng))
        }

        pub fn to_bytes(&self) -> Zeroizing<Vec<u8>> {
            Zeroizing::new(self.0.serialize().to_vec())
        }

        pub fn from_bytes(bytes: &[u8]) -> Result<Self, AccountError> {
            ServerSetup::<Suite>::deserialize(bytes)
                .map(Setup)
                .map_err(|_| AccountError::Config)
        }
    }

    /// Answers the first registration message.
    pub fn register_start(
        setup: &Setup,
        username: &[u8],
        client_message: &[u8],
    ) -> Result<Vec<u8>, AccountError> {
        let request = RegistrationRequest::<Suite>::deserialize(client_message)
            .map_err(|_| AccountError::Malformed)?;
        let r = ServerRegistration::<Suite>::start(&setup.0, request, username)
            .map_err(|_| AccountError::Malformed)?;
        Ok(r.message.serialize().to_vec())
    }

    /// Turns the client's final registration message into the password file to store.
    pub fn register_finish(client_message: &[u8]) -> Result<Vec<u8>, AccountError> {
        let upload = RegistrationUpload::<Suite>::deserialize(client_message)
            .map_err(|_| AccountError::Malformed)?;
        Ok(ServerRegistration::<Suite>::finish(upload)
            .serialize()
            .to_vec())
    }

    /// A login in progress. Held in memory between the two messages, never stored.
    pub struct LoginState {
        login: ServerLogin<Suite>,
        username: Vec<u8>,
    }

    /// Both sides must name the same client identity or the login cannot succeed; it is bound
    /// into the credentials when the account is created.
    fn login_params(username: &[u8]) -> ServerLoginParameters<'_, '_> {
        ServerLoginParameters {
            context: None,
            identifiers: ids(username),
        }
    }

    /// Answers the first login message. With `password_file` of `None` (no such account) the
    /// answer still looks real, so the reply does not reveal whether a username exists; the login
    /// then fails at the second step.
    pub fn login_start(
        setup: &Setup,
        username: &[u8],
        password_file: Option<&[u8]>,
        client_message: &[u8],
    ) -> Result<(LoginState, Vec<u8>), AccountError> {
        let request = CredentialRequest::<Suite>::deserialize(client_message)
            .map_err(|_| AccountError::Malformed)?;
        let file = match password_file {
            Some(bytes) => Some(
                ServerRegistration::<Suite>::deserialize(bytes)
                    .map_err(|_| AccountError::Config)?,
            ),
            None => None,
        };
        let r = ServerLogin::start(
            &mut OsRng,
            &setup.0,
            file,
            request,
            username,
            login_params(username),
        )
        .map_err(|_| AccountError::Malformed)?;
        Ok((
            LoginState {
                login: r.state,
                username: username.to_vec(),
            },
            r.message.serialize().to_vec(),
        ))
    }

    /// Checks the client's proof. `Ok` means the password was right; the returned session key
    /// matches the one the client derived.
    pub fn login_finish(
        state: LoginState,
        client_message: &[u8],
    ) -> Result<Zeroizing<Vec<u8>>, AccountError> {
        let finalization = CredentialFinalization::<Suite>::deserialize(client_message)
            .map_err(|_| AccountError::Malformed)?;
        let r = state
            .login
            .finish(finalization, login_params(&state.username))
            .map_err(|_| AccountError::LoginFailed)?;
        Ok(Zeroizing::new(r.session_key.to_vec()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const USER: &[u8] = b"alice";
    const PW: &[u8] = b"correct horse battery staple";

    fn register(setup: &server::Setup, pw: &[u8]) -> (Vec<u8>, Zeroizing<Vec<u8>>) {
        let c1 = client::register_start(pw).unwrap();
        let s1 = server::register_start(setup, USER, &c1.message).unwrap();
        let c2 = c1.finish(pw, USER, &s1).unwrap();
        (server::register_finish(&c2.message).unwrap(), c2.export_key)
    }

    #[test]
    fn right_password_logs_in_and_both_sides_share_a_session_key() {
        let setup = server::Setup::generate();
        let (file, export) = register(&setup, PW);
        let c1 = client::login_start(PW).unwrap();
        let (state, s1) = server::login_start(&setup, USER, Some(&file), &c1.message).unwrap();
        let c2 = c1.finish(PW, USER, &s1).unwrap();
        let session = server::login_finish(state, &c2.message).unwrap();
        assert_eq!(*session, *c2.session_key);
        // The key that unlocks the key bundle is the same at registration and login.
        assert_eq!(*export, *c2.export_key);
        assert_eq!(export.len(), 64);
    }

    #[test]
    fn wrong_password_fails_on_the_client_and_gives_no_key() {
        let setup = server::Setup::generate();
        let (file, _) = register(&setup, PW);
        let c1 = client::login_start(b"wrong").unwrap();
        let (_state, s1) = server::login_start(&setup, USER, Some(&file), &c1.message).unwrap();
        assert_eq!(
            c1.finish(b"wrong", USER, &s1).err(),
            Some(AccountError::LoginFailed)
        );
    }

    #[test]
    fn a_stolen_password_file_does_not_contain_the_password_or_the_export_key() {
        let setup = server::Setup::generate();
        let (file, export) = register(&setup, PW);
        let hay = |needle: &[u8]| file.windows(needle.len()).any(|w| w == needle);
        assert!(!hay(PW));
        assert!(!hay(&export));
    }

    #[test]
    fn an_unknown_user_gets_a_normal_looking_answer_and_then_fails() {
        let setup = server::Setup::generate();
        let (file, _) = register(&setup, PW);
        let c_known = client::login_start(PW).unwrap();
        let (_s, known) = server::login_start(&setup, USER, Some(&file), &c_known.message).unwrap();
        let c = client::login_start(PW).unwrap();
        let (state, fake) = server::login_start(&setup, b"nobody", None, &c.message).unwrap();
        assert_eq!(
            known.len(),
            fake.len(),
            "same shape, so no username probing"
        );
        // Whatever the client does with the fake answer, the server never accepts it.
        let outcome = c.finish(PW, b"nobody", &fake);
        if let Ok(done) = outcome {
            assert!(server::login_finish(state, &done.message).is_err());
        }
    }

    #[test]
    fn the_server_secret_survives_a_restart() {
        let setup = server::Setup::generate();
        let (file, _) = register(&setup, PW);
        let again = server::Setup::from_bytes(&setup.to_bytes()).unwrap();
        let c1 = client::login_start(PW).unwrap();
        let (state, s1) = server::login_start(&again, USER, Some(&file), &c1.message).unwrap();
        let c2 = c1.finish(PW, USER, &s1).unwrap();
        assert!(server::login_finish(state, &c2.message).is_ok());
        assert!(server::Setup::from_bytes(b"not a setup").is_err());
    }

    #[test]
    fn garbage_messages_are_rejected_not_trusted() {
        let setup = server::Setup::generate();
        assert!(server::register_start(&setup, USER, b"junk").is_err());
        assert!(server::register_finish(b"junk").is_err());
        assert!(server::login_start(&setup, USER, None, b"junk").is_err());
    }

    #[test]
    fn names_are_normalised_one_way_for_everyone() {
        assert_eq!(normalize_username(" Alice ").as_deref(), Some("alice"));
        assert_eq!(normalize_username("a.b_c-9").as_deref(), Some("a.b_c-9"));
        for bad in [
            "ab",
            "",
            "has space",
            "semi;colon",
            "caf\u{e9}",
            &"x".repeat(33),
        ] {
            assert_eq!(normalize_username(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn two_registrations_of_the_same_password_look_different() {
        let setup = server::Setup::generate();
        let (a, _) = register(&setup, PW);
        let (b, _) = register(&setup, PW);
        assert_ne!(a, b);
    }
}

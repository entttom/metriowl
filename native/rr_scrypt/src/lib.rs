//! scrypt key derivation for ReviewRelay (`ReviewRelay.Auth.Scrypt.NIF`).
//!
//! Only used to verify password hashes imported from the Node.js version (`scrypt2$…` / legacy `scrypt$…`).
//! Runs on a dirty CPU scheduler; the Elixir side bounds the parallelism and validates the parameters,
//! the bounds are checked here again so a crafted hash can never make the VM allocate gigabytes.

use rustler::{Binary, Env, Error, NewBinary, NifResult};

const MIN_LOG_N: u8 = 14;
const MAX_LOG_N: u8 = 20;
const MAX_R: u32 = 16;
const MAX_P: u32 = 4;
const MAX_LEN: usize = 128;

#[rustler::nif(schedule = "DirtyCpu")]
fn derive<'a>(
    env: Env<'a>,
    password: Binary<'a>,
    salt: Binary<'a>,
    log_n: u8,
    r: u32,
    p: u32,
    len: usize,
) -> NifResult<Binary<'a>> {
    if !(MIN_LOG_N..=MAX_LOG_N).contains(&log_n)
        || !(1..=MAX_R).contains(&r)
        || !(1..=MAX_P).contains(&p)
        || !(1..=MAX_LEN).contains(&len)
    {
        return Err(Error::BadArg);
    }

    let params = scrypt::Params::new(log_n, r, p, len).map_err(|_| Error::BadArg)?;
    let mut out = NewBinary::new(env, len);
    scrypt::scrypt(password.as_slice(), salt.as_slice(), &params, out.as_mut_slice()).map_err(|_| Error::BadArg)?;
    Ok(out.into())
}

rustler::init!("Elixir.ReviewRelay.Auth.Scrypt.NIF");

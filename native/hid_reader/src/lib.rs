//! HID reader NIF: `start/3` spawns a Rust thread that owns the USB HID device
//! and sends messages to the calling process:
//!
//!   {:clauch_hid, id, {:report, binary}}
//!   {:clauch_hid, id, {:status, :waiting | :connected | :disconnected}}
//!   {:clauch_hid, id, :stopped}
//!
//! The caller-chosen `id` is echoed in every message so a restarted reader
//! can't be confused with a stale one. The thread polls for the device every
//! 500ms while absent and auto-recovers on unplug/replug without exiting;
//! `:stopped` is only sent when the thread itself gives up (after `stop/1`,
//! when the owner dies, or if the HID backend fails to initialize).

use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::Duration;

use hidapi::{HidApi, HidDevice};
use rustler::env::SendError;
use rustler::{
    Atom, Encoder, Env, LocalPid, Monitor, NifResult, OwnedBinary, OwnedEnv, Resource, ResourceArc,
};

mod atoms {
    rustler::atoms! {
        ok,
        clauch_hid,
        report,
        status,
        waiting,
        connected,
        disconnected,
        stopped,
    }
}

const POLL_INTERVAL_MS: u64 = 500;
const READ_TIMEOUT_MS: i32 = 100;

struct Reader {
    stop: AtomicBool,
}

impl Reader {
    fn stopped(&self) -> bool {
        self.stop.load(Ordering::Relaxed)
    }
}

#[rustler::resource_impl]
impl Resource for Reader {
    const IMPLEMENTS_DOWN: bool = true;

    // Owner died without calling stop/1 (e.g. the GenServer crashed) — don't
    // leave the reader thread running against a dead pid.
    fn down<'a>(&'a self, _env: Env<'a>, _pid: LocalPid, _monitor: Monitor) {
        self.stop.store(true, Ordering::Relaxed);
    }
}

#[rustler::nif]
fn start(env: Env, vid: u16, pid: u16, id: u64) -> NifResult<ResourceArc<Reader>> {
    let owner = env.pid();

    let reader = ResourceArc::new(Reader {
        stop: AtomicBool::new(false),
    });
    reader.monitor(Some(env), &owner);

    let thread_reader = reader.clone();
    thread::spawn(move || {
        run(&thread_reader, &owner, vid, pid, id);

        let mut msg_env = OwnedEnv::new();
        let _ = msg_env.send_and_clear(&owner, |env| {
            (atoms::clauch_hid(), id, atoms::stopped()).encode(env)
        });
    });

    Ok(reader)
}

#[rustler::nif]
fn stop(reader: ResourceArc<Reader>) -> Atom {
    reader.stop.store(true, Ordering::Relaxed);
    atoms::ok()
}

fn run(reader: &Reader, owner: &LocalPid, vid: u16, pid: u16, id: u64) {
    let mut msg_env = OwnedEnv::new();

    let mut api = match HidApi::new() {
        Ok(api) => api,
        Err(_) => return,
    };

    while !reader.stopped() {
        let device = match wait_for_device(reader, &mut api, &mut msg_env, owner, vid, pid, id) {
            Some(device) => device,
            None => return,
        };

        if send_status(&mut msg_env, owner, id, atoms::connected()).is_err() {
            return;
        }

        let mut buf = [0u8; 64];
        let disconnected = loop {
            if reader.stopped() {
                return;
            }

            match device.read_timeout(&mut buf, READ_TIMEOUT_MS) {
                Ok(0) => continue, // timeout, no data
                Ok(n) => {
                    if send_report(&mut msg_env, owner, id, &buf[..n]).is_err() {
                        return;
                    }
                }
                Err(_) => break true, // device unplugged mid-read
            }
        };

        if disconnected && send_status(&mut msg_env, owner, id, atoms::disconnected()).is_err() {
            return;
        }
    }
}

/// Polls for the device every 500ms until it opens or we're told to stop.
/// Only announces "waiting" if the device isn't already there on the first
/// try, so the happy path stays quiet.
fn wait_for_device(
    reader: &Reader,
    api: &mut HidApi,
    msg_env: &mut OwnedEnv,
    owner: &LocalPid,
    vid: u16,
    pid: u16,
    id: u64,
) -> Option<HidDevice> {
    if let Ok(device) = api.open(vid, pid) {
        return Some(device);
    }

    if send_status(msg_env, owner, id, atoms::waiting()).is_err() {
        return None;
    }

    loop {
        if reader.stopped() {
            return None;
        }

        thread::sleep(Duration::from_millis(POLL_INTERVAL_MS));

        let _ = api.refresh_devices();
        if let Ok(device) = api.open(vid, pid) {
            return Some(device);
        }
    }
}

fn send_status(
    msg_env: &mut OwnedEnv,
    owner: &LocalPid,
    id: u64,
    status: Atom,
) -> Result<(), SendError> {
    msg_env.send_and_clear(owner, |env| {
        (atoms::clauch_hid(), id, (atoms::status(), status)).encode(env)
    })
}

fn send_report(
    msg_env: &mut OwnedEnv,
    owner: &LocalPid,
    id: u64,
    data: &[u8],
) -> Result<(), SendError> {
    let mut bin = OwnedBinary::new(data.len()).expect("binary allocation failed");
    bin.as_mut_slice().copy_from_slice(data);

    msg_env.send_and_clear(owner, |env| {
        (atoms::clauch_hid(), id, (atoms::report(), bin.release(env))).encode(env)
    })
}

rustler::init!("Elixir.Clauch.HidReader");

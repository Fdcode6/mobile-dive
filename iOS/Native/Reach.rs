//! Opens one verified link to this phone, a step at a time.
//!
//! rr_device_open gives the whole connection a single deadline, so a service
//! that accepts a connection and then says nothing looks the same as every other
//! failure. Here each step has its own limit and reports where it stopped. The
//! result is numeric. Nothing the other side wrote is kept or passed on.
use super::{watch_idle_stream, Held, Link, RRDevice, Stop, LABEL, OPEN, STACK};
use idevice::{
    remote_pairing::{
        connect_tls_psk_tunnel_native, errors::RemotePairingError, RemotePairingClient, RpPairingFile,
        RpPairingSocket,
    },
    rsd::RsdHandshake,
    tcp::adapter::Adapter,
    IdeviceError,
};
use std::{
    collections::VecDeque,
    future::Future,
    io::ErrorKind,
    net::Ipv4Addr,
    ptr, slice,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};
use tokio::{net::TcpStream, task::JoinSet};

/// The local route's only peer, which is always this phone.
const PEER: Ipv4Addr = Ipv4Addr::new(10, 7, 0, 1);
const LOWEST: u16 = 49152;
const LOCKDOWN: u16 = 62078;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct FlightReach {
    stage: i32,
    cause: i32,
    stage_ms: u32,
    total_ms: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct FlightSweep {
    tried: u32,
    silent: u32,
    unanswered: u32,
    total_ms: u32,
}

mod stage {
    pub const PAIRING: i32 = 1;
    pub const DIAL: i32 = 2;
    pub const GREETING: i32 = 3;
    pub const VERIFY: i32 = 4;
    pub const LISTENER: i32 = 5;
    pub const TUNNEL_DIAL: i32 = 6;
    pub const TUNNEL: i32 = 7;
    pub const SERVICES: i32 = 8;
}
mod cause {
    pub const REFUSED: i32 = 1;
    pub const TIMEOUT: i32 = 2;
    pub const UNREACHABLE: i32 = 3;
    pub const CLOSED: i32 = 4;
    pub const REJECTED: i32 = 5;
    pub const IDENTITY: i32 = 6;
    pub const UNEXPECTED: i32 = 7;
    pub const CANCELLED: i32 = 8;
    pub const INTERNAL: i32 = 9;
    pub const DENIED: i32 = 10;
    pub const LOCKED: i32 = 11;
    pub const DEVELOPER_MODE: i32 = 12;
    pub const SOCKETS: i32 = 13;
}

/// Generous for a phone talking to itself, where a whole open takes about 0.2 s.
#[derive(Clone, Copy)]
struct Limits {
    dial: Duration,
    greeting: Duration,
    verify: Duration,
    listener: Duration,
    tunnel: Duration,
    services: Duration,
}
const LIMITS: Limits = Limits {
    dial: Duration::from_millis(2500),
    greeting: Duration::from_millis(4000),
    verify: Duration::from_millis(6000),
    listener: Duration::from_millis(5000),
    tunnel: Duration::from_millis(6000),
    services: Duration::from_millis(6000),
};

fn socket_cause(e: &std::io::Error) -> i32 {
    match e.kind() {
        ErrorKind::ConnectionRefused => cause::REFUSED,
        ErrorKind::TimedOut => cause::TIMEOUT,
        ErrorKind::ConnectionReset
        | ErrorKind::ConnectionAborted
        | ErrorKind::BrokenPipe
        | ErrorKind::NotConnected
        | ErrorKind::UnexpectedEof => cause::CLOSED,
        ErrorKind::NetworkUnreachable
        | ErrorKind::HostUnreachable
        | ErrorKind::NetworkDown
        | ErrorKind::AddrNotAvailable => cause::UNREACHABLE,
        ErrorKind::PermissionDenied => cause::DENIED,
        _ => match e.raw_os_error() {
            Some(23 | 24 | 55) => cause::SOCKETS, // ENFILE, EMFILE, ENOBUFS
            _ => cause::UNEXPECTED,
        },
    }
}
fn service_cause(e: &IdeviceError) -> i32 {
    match e {
        IdeviceError::Socket(e) => socket_cause(e),
        IdeviceError::Timeout => cause::TIMEOUT,
        IdeviceError::NoEstablishedConnection => cause::CLOSED,
        IdeviceError::InvalidHostID | IdeviceError::RemotePairing(RemotePairingError::PairVerifyFailed) => {
            cause::REJECTED
        }
        IdeviceError::RemotePairing(RemotePairingError::PeerNotVerified(_)) => cause::IDENTITY,
        IdeviceError::DeviceLocked => cause::LOCKED,
        IdeviceError::DeveloperModeNotEnabled => cause::DEVELOPER_MODE,
        _ => cause::UNEXPECTED,
    }
}

/// The caller's cancellation byte. It outlives the call that uses it.
#[derive(Clone, Copy)]
struct Flag(usize);
impl Flag {
    fn raised(self) -> bool {
        self.0 != 0 && unsafe { &*(self.0 as *const AtomicBool) }.load(Ordering::Relaxed)
    }
    async fn wait(self) {
        while !self.raised() {
            tokio::time::sleep(Duration::from_millis(30)).await;
        }
    }
}

struct Walk {
    flag: Flag,
    began: Instant,
    since: Instant,
}
impl Walk {
    fn new(flag: Flag) -> Self {
        let now = Instant::now();
        Self { flag, began: now, since: now }
    }
    fn stopped(&self, stage: i32, cause: i32) -> FlightReach {
        FlightReach {
            stage,
            cause,
            stage_ms: self.since.elapsed().as_millis() as u32,
            total_ms: self.began.elapsed().as_millis() as u32,
        }
    }
    async fn step<T>(
        &mut self,
        stage: i32,
        limit: Duration,
        work: impl Future<Output = Result<T, i32>>,
    ) -> Result<T, FlightReach> {
        self.since = Instant::now();
        let flag = self.flag;
        futures_lite::future::or(
            async {
                flag.wait().await;
                Err(cause::CANCELLED)
            },
            async { tokio::time::timeout(limit, work).await.unwrap_or(Err(cause::TIMEOUT)) },
        )
        .await
        .map_err(|why| self.stopped(stage, why))
    }
}

async fn dial(ip: Ipv4Addr, port: u16) -> Result<TcpStream, i32> {
    TcpStream::connect((ip, port)).await.map_err(|e| socket_cause(&e))
}

async fn open(ip: Ipv4Addr, port: u16, file: &[u8], flag: Flag, limits: Limits) -> Result<Link, FlightReach> {
    let mut walk = Walk::new(flag);
    let mut pairing = RpPairingFile::from_bytes(file)
        .ok()
        .filter(|p| p.peer_public_key.is_some())
        .ok_or_else(|| walk.stopped(stage::PAIRING, cause::REJECTED))?;
    let control = walk.step(stage::DIAL, limits.dial, dial(ip, port)).await?;
    let mut client = RemotePairingClient::new(RpPairingSocket::new(control), LABEL);
    // Only the pairing service answers this. Another listener that happens to
    // hold the port accepts the connection and stays silent.
    walk.step(stage::GREETING, limits.greeting, async {
        client.attempt_pair_verify().await.map(drop).map_err(|e| service_cause(&e))
    })
    .await?;
    // Verify only. An unknown pairing must fail here, not begin another one.
    walk.step(stage::VERIFY, limits.verify, async {
        client.validate_pairing(&mut pairing).await.map_err(|e| service_cause(&e))
    })
    .await?;
    let verified_ms = walk.began.elapsed().as_millis();
    let follow = walk
        .step(stage::LISTENER, limits.listener, async {
            client.create_tcp_listener().await.map_err(|e| service_cause(&e))
        })
        .await?;
    let stream = walk.step(stage::TUNNEL_DIAL, limits.dial, dial(ip, follow)).await?;
    let tunnel = walk
        .step(stage::TUNNEL, limits.tunnel, async {
            connect_tls_psk_tunnel_native(stream, client.encryption_key()).await.map_err(|e| service_cause(&e))
        })
        .await?;
    let info = tunnel.info.clone();
    let (Ok(ours), Ok(theirs)) = (info.client_address.parse(), info.server_address.parse()) else {
        return Err(walk.stopped(stage::TUNNEL, cause::UNEXPECTED));
    };
    let mut adapter = Adapter::new(Box::new(tunnel.into_inner()), ours, theirs);
    adapter.set_mss((info.mtu as usize).saturating_sub(60));
    let mut handle = adapter.to_async_handle();
    let tunnel_ms = walk.began.elapsed().as_millis();
    let handshake = walk
        .step(stage::SERVICES, limits.services, async {
            let stream = handle.connect(info.server_rsd_port).await.map_err(|e| socket_cause(&e))?;
            RsdHandshake::new(stream).await.map_err(|e| service_cause(&e))
        })
        .await?;
    Ok(Link {
        handle,
        handshake,
        hid: None,
        keys: None,
        stream: None,
        stream_used: Instant::now(),
        stream_stopped: None,
        stream_starts: 0,
        keyframes_asked: 0,
        keyframes_answered: 0,
        resent: 0,
        bare_inputs: false,
        stop: Stop(ptr::null()),
        held: None,
        fingers: Vec::new(),
        shown: None,
        shown_id: None,
        shown_size: None,
        touchscreen: None,
        watched: false,
        verified_ms,
        tunnel_ms,
        rsd_ms: walk.began.elapsed().as_millis(),
    })
}

/// The tunnel's network stack needs more room than a caller's own thread has.
fn on_thread<T: Send>(work: impl FnOnce() -> Option<T> + Send) -> Option<T> {
    std::thread::scope(|scope| {
        std::thread::Builder::new().stack_size(STACK).spawn_scoped(scope, work).ok()?.join().ok().flatten()
    })
}

/// # Safety
/// `pairing` is `len` readable bytes. `stop` is null or one byte that stays put
/// until return. `out` is null or writable.
#[no_mangle]
pub unsafe extern "C" fn flight_reach_open(
    port: u16,
    pairing: *const u8,
    len: usize,
    stop: *const u8,
    out: *mut FlightReach,
) -> *mut RRDevice {
    let mut report = FlightReach { cause: cause::INTERNAL, ..Default::default() };
    let mut device = ptr::null_mut();
    if !pairing.is_null() && len > 0 && port >= LOWEST {
        let file = unsafe { slice::from_raw_parts(pairing, len) };
        let flag = Flag(stop as usize);
        let opened = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(1)
            .thread_stack_size(STACK)
            .enable_all()
            .build()
            .ok()
            .and_then(|runtime| {
                on_thread(|| Some(runtime.block_on(open(PEER, port, file, flag, LIMITS)))).map(|r| (runtime, r))
            });
        match opened {
            Some((runtime, Ok(link))) => {
                report = FlightReach { total_ms: link.rsd_ms as u32, ..Default::default() };
                let held = Arc::new(Held { runtime, link: Mutex::new(link) });
                watch_idle_stream(&held);
                let mut open = OPEN.lock().unwrap_or_else(|e| e.into_inner());
                open.retain(|held| held.strong_count() > 0);
                open.push(Arc::downgrade(&held));
                device = Box::into_raw(Box::new(RRDevice { held }));
            }
            Some((_, Err(why))) => report = why,
            None => {}
        }
    }
    if !out.is_null() {
        unsafe { *out = report };
    }
    device
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum Answer {
    Service,
    Refused,
    /// Took the connection without answering as the pairing service.
    Silent,
    /// Neither took nor refused it.
    Nothing,
    Starved,
}
async fn knock(ip: Ipv4Addr, port: u16, patience: (Duration, Duration)) -> (u16, Answer) {
    let stream = match tokio::time::timeout(patience.0, TcpStream::connect((ip, port))).await {
        Ok(Ok(stream)) => stream,
        Ok(Err(e)) => {
            return (port, match socket_cause(&e) {
                cause::SOCKETS | cause::UNREACHABLE => Answer::Starved,
                cause::TIMEOUT => Answer::Nothing,
                _ => Answer::Refused,
            })
        }
        Err(_) => return (port, Answer::Nothing),
    };
    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), LABEL);
    match tokio::time::timeout(patience.1, client.attempt_pair_verify()).await {
        Ok(Ok(_)) => (port, Answer::Service),
        _ => (port, Answer::Silent),
    }
}

/// iOS gives out ports in order from the lowest, so the service is usually near
/// the start. Stop early when the route has gone or something answers for all.
async fn sweep(
    ip: Ipv4Addr,
    ports: impl Iterator<Item = u16>,
    flag: Flag,
    limit: Duration,
    patience: (Duration, Duration),
) -> (Option<u16>, FlightSweep) {
    const QUIET: u32 = 64;
    const SILENT: u32 = 48;
    let began = Instant::now();
    let mut stats = FlightSweep::default();
    let mut waiting: VecDeque<u16> = ports.collect();
    let (mut width, mut quiet, mut starved) = (32usize, 0u32, 0u32);
    let mut knocks = JoinSet::new();
    let mut found = None;
    loop {
        while knocks.len() < width {
            let Some(port) = waiting.pop_front() else { break };
            knocks.spawn(knock(ip, port, patience));
        }
        if flag.raised() || began.elapsed() >= limit {
            break;
        }
        let Some(done) = knocks.join_next().await else { break };
        let Ok((port, answer)) = done else { continue };
        if answer == Answer::Starved {
            starved += 1;
            if starved > 256 {
                break;
            }
            width = (width / 2).max(4);
            waiting.push_back(port);
            tokio::time::sleep(Duration::from_millis(20)).await;
            continue;
        }
        stats.tried += 1;
        quiet = if answer == Answer::Nothing { quiet + 1 } else { 0 };
        match answer {
            Answer::Service => {
                found = Some(port);
                break;
            }
            Answer::Silent => stats.silent += 1,
            Answer::Nothing => stats.unanswered += 1,
            _ => {}
        }
        if quiet >= QUIET || stats.silent > SILENT {
            break;
        }
    }
    knocks.abort_all();
    stats.total_ms = began.elapsed().as_millis() as u32;
    (found, stats)
}

/// # Safety
/// `skip` is `skip_len` readable ports or null. `stop` as in flight_reach_open.
/// `out` is null or writable.
#[no_mangle]
pub unsafe extern "C" fn flight_reach_sweep(
    skip: *const u16,
    skip_len: usize,
    limit_ms: u32,
    stop: *const u8,
    out: *mut FlightSweep,
) -> u16 {
    let skip: Vec<u16> = if skip.is_null() || skip_len > 64 {
        Vec::new()
    } else {
        unsafe { slice::from_raw_parts(skip, skip_len) }.to_vec()
    };
    let flag = Flag(stop as usize);
    let limit = Duration::from_millis(u64::from(limit_ms.min(60_000)));
    let result = on_thread(move || {
        let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().ok()?;
        let ports = (LOWEST..=u16::MAX).filter(|p| *p != LOCKDOWN && !skip.contains(p));
        let patience = (Duration::from_millis(1200), Duration::from_millis(2500));
        Some(runtime.block_on(sweep(PEER, ports, flag, limit, patience)))
    });
    let (found, stats) = result.unwrap_or_default();
    if !out.is_null() {
        unsafe { *out = stats };
    }
    found.unwrap_or(0)
}

//! Flight's one-shot, owner-authorized DDI setup. All device calls share the
//! already verified RRDevice. No sockets to other hosts, credentials, raw error
//! strings, arbitrary image paths from manifests, replacement or unmount APIs.
//! Uses idevice 0.1.68 (MIT, Jackson Coxson). See RoamRunDevice/licenses/idevice.txt.
use super::{with_room, Link, RRDevice};
use idevice::{
    cryptexd::{Cryptex1Assets, CryptexInstallRequest, CryptexdClient, CLIENT_VERSION},
    mobile_image_mounter::ImageMounter,
    provider::RsdProvider,
    tss::{select_cryptex_build_identity, TSSRequest},
    xpc::{Dictionary as XpcDict, XPCObject as Xpc},
    ReadWrite, RemoteXpcClient, RsdService,
};
use plist::{Dictionary, Value};
use sha2::{Digest, Sha256, Sha384};
use std::{
    ffi::{c_char, CStr},
    fs,
    io::Read,
    path::{Path, PathBuf},
    ptr, slice,
    time::Duration,
};

const HID: &str = "com.apple.coredevice.hid.universalhidservice";
const APPS: &str = "com.apple.coredevice.appservice";
const DDI: &str = "com.apple.MobileAsset.DDI";
// Must match the Swift manifest pin. Validate the same bytes we parse here.
const MANIFEST_SHA256: &str = "82dfaea6380c3c4e4c9f2d367b0f8524d3ccf3669ad5ce7d4a4f84b9daed61cb";
const MAX_TICKET: usize = 1024 * 1024;
const COMPONENTS: [(&str, &str); 4] = [
    ("Cryptex1,GenericDmg", "Image.dmg"),
    ("Cryptex1,GenericTrustCache", "Image.dmg.trustcache"),
    ("Cryptex1,CryptexInfoPlist", "Image.dmg.cryptex_info"),
    ("Cryptex1,GenericVolume", "Image.dmg.root_hash"),
];

#[derive(Copy, Clone, Debug, Eq, PartialEq)]
#[repr(i32)]
enum Readiness {
    Ready = 1,
    Absent = 2,
    Present = 3,
    CryptexUnavailable = 4,
    NoMounter = 5,
    MounterUnavailable = 6,
    PartialServices = 7,
    DeveloperModeDisabled = 8,
    DeveloperModeUnknown = 9,
}

#[derive(Copy, Clone, Debug, Eq, PartialEq)]
enum InstallDecision {
    Proceed,
    AlreadyPresent,
}

impl Readiness {
    /// Only `Absent` may lead to personalization or a write. A peer with
    /// advertised capabilities alone isn't proof of an installed image.
    fn installation(self) -> Option<InstallDecision> {
        match self {
            Self::Absent => Some(InstallDecision::Proceed),
            Self::Present => Some(InstallDecision::AlreadyPresent),
            _ => None,
        }
    }
}

fn ready(mut has: impl FnMut(&str) -> bool) -> bool {
    [HID, APPS, ictl_ax::SERVICE].iter().all(|name| has(name))
}

// The upstream copy_installed() treats some malformed replies as empty.
// Only explicit, well-formed negative evidence permits a new installation.
fn installed(reply: &Value) -> Option<bool> {
    let list = reply
        .as_dictionary()?
        .get("remote-cryptex-array")?
        .as_array()?;
    let mut found = false;
    for item in list {
        let id = item
            .as_dictionary()?
            .get("remote-cryptex-identifier")?
            .as_string()?;
        if id.is_empty() || id.trim() != id {
            return None;
        }
        found |= id == DDI;
    }
    Some(found)
}

fn mounted(devices: &[Value]) -> Option<bool> {
    let mut found = false;
    for item in devices {
        let d = item.as_dictionary()?;
        let kind = d.get("DiskImageType")?.as_string()?;
        if kind.is_empty() || kind.trim() != kind {
            return None;
        }
        found |= matches!(kind, "Personalized" | "Developer");
        if let Some(path) = d.get("MountPath") {
            found |= matches!(
                path.as_string()?.trim_end_matches('/'),
                "/System/Developer" | "/Developer"
            );
        }
    }
    Some(found)
}

type Client = CryptexdClient<Box<dyn ReadWrite>>;
async fn client(link: &mut Link) -> Option<Client> {
    if link.stop.raised() {
        return None;
    }
    Client::connect_rsd(&mut link.handle, &mut link.handshake)
        .await
        .ok()
}
async fn has_ddi(link: &mut Link) -> Option<bool> {
    let reply = client(link)
        .await?
        .invoke("copy-installed", XpcDict::new())
        .await
        .ok()??;
    installed(&reply)
}
// A separate deadline at each read preserves the failure stage for the UI.
// Timeout, an unreadable result, and an explicit empty result are distinct
// from a positive inventory. None of the raw service responses are retained.
const READ_LIMIT: Duration = Duration::from_secs(3);

async fn legacy_probe(link: &mut Link) -> Option<(ImageMounter, bool)> {
    let mut mounter = ImageMounter::connect_rsd(&mut link.handle, &mut link.handshake)
        .await
        .ok()?;
    // CopyDevices is authoritative here, even on phones where LookupImage
    // returns an empty signature for an existing personalized image.
    let found = mounted(&mounter.copy_devices().await.ok()?)?;
    Some((mounter, found))
}

async fn readiness(link: &mut Link) -> Option<Readiness> {
    if link.stop.raised() {
        return None;
    }
    if ready(|name| link.handshake.services.contains_key(name)) {
        return Some(Readiness::Ready);
    }
    match tokio::time::timeout(READ_LIMIT, has_ddi(link)).await {
        Ok(Some(true)) => return Some(Readiness::Present),
        Ok(Some(false)) => {}
        _ => return Some(Readiness::CryptexUnavailable),
    }
    // The legacy mounter can already own /System/Developer even when
    // cryptexd has no DDI. Never disturb a working or partial installation.
    if !link
        .handshake
        .services
        .contains_key(ImageMounter::rsd_service_name().as_ref())
    {
        return Some(Readiness::NoMounter);
    }
    let mut mounter = match tokio::time::timeout(READ_LIMIT, legacy_probe(link)).await {
        Ok(Some((_, true))) => return Some(Readiness::Present),
        Ok(Some((mounter, false))) => mounter,
        _ => return Some(Readiness::MounterUnavailable),
    };
    if link.handshake.services.contains_key(HID) || link.handshake.services.contains_key(APPS) {
        return Some(Readiness::PartialServices);
    }
    if link.stop.raised() {
        return None;
    }
    Some(match tokio::time::timeout(READ_LIMIT, mounter.query_developer_mode_status()).await {
        Ok(Ok(true)) => Readiness::Absent,
        Ok(Ok(false)) => Readiness::DeveloperModeDisabled,
        _ => Readiness::DeveloperModeUnknown,
    })
}

fn read_file(base: &Path, name: &str, limit: u64) -> Option<Vec<u8>> {
    let path = base.join(name);
    let m = fs::symlink_metadata(&path).ok()?;
    if !m.is_file() || m.len() == 0 || m.len() > limit || fs::canonicalize(&path).ok()? != path {
        return None;
    }
    let mut buf = Vec::with_capacity(m.len() as usize);
    fs::File::open(path)
        .ok()?
        .take(limit + 1)
        .read_to_end(&mut buf)
        .ok()?;
    (buf.len() as u64 == m.len()).then_some(buf)
}

fn assets(directory: &Path) -> Option<Cryptex1Assets> {
    if !directory.is_absolute() || !fs::symlink_metadata(directory).ok()?.is_dir() {
        return None;
    }
    let root = fs::canonicalize(directory).ok()?;
    let manifest = read_file(&root, "BuildManifest.plist", 8 << 20)?;
    if format!("{:x}", Sha256::digest(&manifest)) != MANIFEST_SHA256 {
        return None;
    }
    let manifest: Dictionary = plist::from_bytes(&manifest).ok()?;
    let id = select_cryptex_build_identity(&manifest).ok()?;
    let entries = id.get("Manifest")?.as_dictionary()?;
    let mut files = Vec::with_capacity(4);
    for (key, name) in COMPONENTS {
        let expected = entries
            .get(key)?
            .as_dictionary()?
            .get("Digest")?
            .as_data()?;
        let limit = if files.is_empty() { 128 << 20 } else { 4 << 20 };
        let bytes = read_file(&root, name, limit)?;
        if &Sha384::digest(&bytes)[..] != expected {
            return None;
        }
        files.push(bytes);
    }
    let [image, trust, info, hash]: [Vec<u8>; 4] = files.try_into().ok()?;
    let a = Cryptex1Assets::from_parts(image, trust, info, hash, id.clone());
    a.cryptex1_properties().ok()?;
    Some(a)
}

// Use idevice's typed request builder. Its send() uses HTTP. Instead return
// only the pinned Cryptex1 request fields for Flight's HTTPS-only Apple client.
fn request_xml(identity: &Dictionary, chip: &Dictionary, nonce: &[u8]) -> Option<Vec<u8>> {
    if nonce.is_empty() || nonce.len() > 4096 {
        return None;
    }
    let mut req = TSSRequest::new();
    req.add_cryptex1_tags(identity, chip, nonce).ok()?;
    let mut out = Dictionary::new();
    for key in [
        "@HostPlatformInfo",
        "@VersionInfo",
        "@UUID",
        "@Cryptex1,Ticket",
        "Cryptex1,ChipID",
        "Cryptex1,ProductClass",
        "Cryptex1,Type",
        "Cryptex1,SubType",
        "Cryptex1,UseProductClass",
        "Cryptex1,NonceDomain",
        "Cryptex1,Version",
        "Cryptex1,PreauthorizationVersion",
        "Cryptex1,Nonce",
        "Cryptex1,ProductionMode",
        "Cryptex1,UDID",
        "Cryptex1,UniqueTagList",
    ] {
        out.insert(key.to_string(), req.remove(key)?);
    }
    for (key, val) in identity.get("Manifest")?.as_dictionary()? {
        if !key.starts_with("Cryptex1,") {
            continue;
        }
        let info = val.as_dictionary()?.get("Info")?.as_dictionary()?;
        if info.get("Personalize").and_then(Value::as_boolean) == Some(true) {
            if !COMPONENTS.iter().any(|c| c.0 == key) {
                return None;
            }
            out.insert(key.clone(), req.remove(key)?);
        }
    }
    let mut body = Vec::new();
    Value::Dictionary(out).to_writer_xml(&mut body).ok()?;
    (body.len() <= MAX_TICKET).then_some(body)
}
async fn prepare(link: &mut Link, directory: &Path) -> Option<Vec<u8>> {
    if readiness(link).await?.installation()? != InstallDecision::Proceed {
        return None;
    }
    let a = assets(directory)?;
    let chip = client(link)
        .await?
        .read_personalization_identifiers()
        .await
        .ok()?;
    let nonce = client(link)
        .await?
        .cryptex_nonce(a.nonce_domain().ok()?)
        .await
        .ok()?;
    if link.stop.raised() {
        return None;
    }
    request_xml(&a.build_identity, &chip, &nonce)
}

// Version 0.1.68's high-level install() mistakenly serializes nonce_persistence
// for *both* fields. Use its typed DDI defaults and RemoteXpcClient directly,
// preserving Apple's two distinct persistence values.
fn install_header(r: &CryptexInstallRequest) -> XpcDict {
    let mut args = XpcDict::new();
    args.insert("auth".into(), Xpc::UInt64(r.auth));
    args.insert("client-version".into(), Xpc::UInt64(CLIENT_VERSION));
    args.insert(
        "cryptex1-properties".into(),
        Xpc::Dictionary(r.cryptex1_properties.clone()),
    );
    args.insert("image-type-index".into(), Xpc::Int64(r.image_type_index));
    args.insert("nonce-persistence".into(), Xpc::UInt64(r.nonce_persistence));
    args.insert("persistence".into(), Xpc::UInt64(r.persistence));
    for (i, (name, bytes)) in transfers(r).into_iter().enumerate() {
        let mut size = XpcDict::new();
        size.insert("s".into(), Xpc::UInt64(bytes.len() as u64));
        args.insert(
            name.into(),
            Xpc::FileTransfer {
                msg_id: i as u64 + 1,
                data: Box::new(Xpc::Dictionary(size)),
            },
        );
    }
    let mut request = XpcDict::new();
    request.insert("routine".into(), Xpc::String("install".into()));
    request.insert("argv".into(), Xpc::Dictionary(args));
    request
}
fn transfers(r: &CryptexInstallRequest) -> [(&'static str, &[u8]); 5] {
    [
        ("image", &r.image),
        ("trustcache", &r.trustcache),
        ("im4m", &r.im4m),
        ("info", &r.info),
        ("volumehash", &r.volumehash),
    ]
}
fn succeeded(reply: &Value) -> bool {
    reply.as_dictionary().is_some_and(|d| {
        !d.contains_key("cferr") && d.get("error").and_then(Value::as_signed_integer) == Some(0)
    })
}
async fn install(link: &mut Link, directory: &Path, ticket: &[u8]) -> Option<i32> {
    let Some(a)=assets(directory) else {return Some(-1)};
    let Ok(properties)=a.cryptex1_properties() else {return Some(-1)};
    let r = CryptexInstallRequest::new(
        a.image,
        a.trustcache,
        ticket.to_vec(),
        a.info,
        a.volumehash,
        properties,
    );
    // The app may have waited while Apple signed. Query again on this same
    // verified connection before submitting anything to the phone.
    let Some(decision)=readiness(link).await.and_then(Readiness::installation) else {return Some(-1)};
    match decision {
        InstallDecision::Proceed => {}
        InstallDecision::AlreadyPresent => return Some(2),
    }
    let name = Client::rsd_service_name();
    let Some(service)=link.handshake.services.get(name.as_ref()) else {return Some(-2)};
    let Ok(stream)=link.handle.connect_to_service_port(service.port).await else {return Some(-2)};
    let Ok(mut rpc)=RemoteXpcClient::new(stream).await else {return Some(-2)};
    if rpc.do_handshake().await.is_err() || link.stop.raised() {return Some(-2);}
    if rpc.send_object(install_header(&r), true).await.is_err() {return Some(-3);}
    for (n, (_, part)) in transfers(&r).into_iter().enumerate() {
        if link.stop.raised() || rpc.send_file_transfer(n as u64 + 1, part).await.is_err() {return Some(-4);}
    }
    let Ok(reply)=rpc.recv().await else {return Some(-5)};
    if !succeeded(&reply) {return Some(-6);}
    drop(rpc);
    Some(if has_ddi(link).await==Some(true){1}else{-7})
}

fn perform<T: Send>(
    device: &RRDevice,
    seconds: u64,
    job: impl AsyncFnOnce(&mut Link) -> Option<T> + Send,
) -> Option<T> {
    with_room(|| {
        // The transport's independent idle watcher can hold the mutex for
        // an instant. Wait only before the operation, never replay one.
        let start = std::time::Instant::now();
        let mut link = loop {
            match device.link.try_lock() {
                Ok(link) => break link,
                Err(std::sync::TryLockError::WouldBlock)
                    if start.elapsed() < Duration::from_millis(120) => {
                    std::thread::sleep(Duration::from_millis(5))
                }
                _ => return Err("busy".to_owned()),
            }
        };
        if link.stop.raised() {
            return Err("stopped".into());
        }
        let result = device.runtime.block_on(async {
            tokio::time::timeout(Duration::from_secs(seconds), job(&mut link))
                .await
                .ok()
                .flatten()
        });
        if link.stop.raised() {
            return Err("stopped".into());
        }
        result.ok_or_else(|| "unavailable".into())
    })
    .ok()
}

unsafe fn dir(path: *const c_char) -> Option<PathBuf> {
    if path.is_null() {
        return None;
    }
    let path = unsafe { CStr::from_ptr(path) }.to_str().ok()?;
    (path.len() <= 4096).then(|| PathBuf::from(path))
}
/// # Safety
/// The caller keeps the paired device live, serialized, and exclusively held until return.
#[no_mangle]
pub unsafe extern "C" fn flight_image_probe(device: *mut RRDevice) -> i32 {
    let Some(device) = (unsafe { device.as_ref() }) else {
        return 0;
    };
    perform(device, 10, readiness).map_or(0, |r| r as i32)
}
/// Only for a voluntary read-only diagnostic on a known working phone.
/// A missing cryptex alone does not establish that installation is safe.
/// # Safety
/// Same lifetime and serialization requirements as flight_image_probe.
#[no_mangle]
pub unsafe extern "C" fn flight_image_installed(device: *mut RRDevice) -> i32 {
    let Some(device) = (unsafe { device.as_ref() }) else {
        return 0;
    };
    match perform(device, 6, has_ddi) {
        Some(true) => 1,
        Some(false) => 2,
        None => 0,
    }
}
/// # Safety
/// The device and directory stay live for this call. The caller provides
/// distinct writable out slots and owns any returned bytes.
#[no_mangle]
pub unsafe extern "C" fn flight_image_request(
    device: *mut RRDevice,
    path: *const c_char,
    out: *mut *mut u8,
    len: *mut usize,
) -> i32 {
    if out.is_null() || len.is_null() {
        return 0;
    }
    unsafe {
        *out = ptr::null_mut();
        *len = 0
    }
    let (Some(device), Some(path)) = (unsafe { device.as_ref() }, unsafe { dir(path) }) else {
        return 0;
    };
    let Some(body) = perform(device, 20, async |link: &mut Link| {
        prepare(link, &path).await
    }) else {
        return 0;
    };
    unsafe {
        *len = body.len();
        *out = Box::into_raw(body.into_boxed_slice()) as *mut u8;
    }
    1
}
/// # Safety
/// Free a successful request buffer once, using its original length.
#[no_mangle]
pub unsafe extern "C" fn flight_image_free(bytes: *mut u8, len: usize) {
    if !bytes.is_null() {
        let mut owned = unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(bytes, len)) };
        owned.fill(0);
    }
}
/// # Safety
/// The paired device, directory and Apple ticket are valid until return. The
/// caller has verified the assets and obtained the owner's setup consent.
#[no_mangle]
pub unsafe extern "C" fn flight_image_install(
    device: *mut RRDevice,
    path: *const c_char,
    ticket: *const u8,
    len: usize,
) -> i32 {
    if ticket.is_null() || len == 0 || len > MAX_TICKET {
        return 0;
    }
    let (Some(device), Some(path)) = (unsafe { device.as_ref() }, unsafe { dir(path) }) else {
        return 0;
    };
    let ticket = unsafe { slice::from_raw_parts(ticket, len) };
    perform(device, 90, async |link: &mut Link| {
        install(link, &path, ticket).await
    })
    .unwrap_or(0)
}

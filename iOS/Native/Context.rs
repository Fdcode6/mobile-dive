//! Keep the PID binding local to this connection. No page content,
//! app catalog, labels, or field values are needed to detect app switches.
//! Lookups never hold the device while they wait, so a slow app in front can't
//! delay a tap. Inputs and lookups run side by side.
use super::{ask_shown, c_string, find_touchscreen, quoted, with_room, AdapterHandle, Link, RRDevice, Stop};
use ictl_ax::Session;
use idevice::{core_device::{AppServiceClient, CoreDeviceServiceClient, IndigoHidClient, PasteboardServiceClient, UniversalHidServiceClient, GENERAL_PASTEBOARD}, ReadWrite, RsdService as _};
use std::{ffi::{c_char, CStr}, sync::Mutex, time::{Duration, Instant}};

type Ax = Session<Box<dyn ReadWrite>>;
type Status<T> = Result<T, &'static str>;

/// What a lookup needs of the device, taken once.
struct Way {
    device: usize,
    handle: AdapterHandle,
    port: u16,
    stop: Stop,
}
#[derive(Default)]
struct State {
    way: Option<Way>,
    ax: Option<Ax>,
}
pub struct FlightContext(Mutex<State>);

fn way(link: &Link, device: usize) -> Status<Way> {
    let port = link.handshake.services.get(ictl_ax::SERVICE).ok_or("ax-unavailable")?.port;
    Ok(Way { device, handle: link.handle.clone(), port, stop: Stop(link.stop.0) })
}
async fn read(state:&mut State,budget:Duration)->Status<String> {
    let way=state.way.as_mut().ok_or("ax-unavailable")?;
    if way.stop.raised() {return Err("stopped")}
    // A channel that already failed answers at once. Open another in the same
    // lookup, and never keep one that didn't answer for the next.
    let mut kept=state.ax.take().filter(|ax|!ax.is_closed());
    let front=loop {
        let reused=kept.is_some();
        let ax=match kept.take() {
            Some(ax)=>ax,
            None=>{
                let stream:Box<dyn ReadWrite>=Box::new(way.handle.connect(way.port).await.map_err(|_|"ax-connect")?);
                Ax::connect(stream,budget).await.map_err(|_|"ax-handshake")?
            }
        };
        match ax.frontmost_app_within(budget).await {
            Ok(front)=>{state.ax=Some(ax);break front}
            Err(_) if reused && ax.is_closed()=>{}
            Err(_)=>{
                ax.close_within(Duration::from_millis(150)).await;
                return Err("foreground");
            }
        }
    };
    let pid=front.pid;
    if pid<=0 {return Err("invalid-pid")}
    if way.stop.raised() {return Err("stopped")}
    Ok(format!(r#"{{"ok":true,"pid":{pid}}}"#))
}
fn error(reason:&str)->*mut c_char {
    c_string(format!(r#"{{"ok":false,"reason":{}}}"#,quoted(reason)))
}
unsafe fn fetch(ctx:*mut FlightContext,dev:*mut RRDevice,timeout_ms:u32)->*mut c_char {
    let (Some(ctx),Some(device))=(unsafe{ctx.as_ref()},unsafe{dev.as_ref()}) else{return error("invalid")};
    let budget=Duration::from_millis(u64::from(timeout_ms.min(6000)));
    let start=Instant::now();
    let answer=with_room(|| {
        let mut state=ctx.0.try_lock().map_err(|_|"busy".to_owned())?;
        let key=std::ptr::from_ref(device) as usize;
        if state.way.as_ref().is_some_and(|way|way.device!=key) {return Err("connection-changed".into())}
        if state.way.is_none() {
            // Held only to copy the address. An input under way ends first.
            state.way=Some(way(&device.link.lock().unwrap_or_else(|e|e.into_inner()),key)?);
        }
        let rem=budget.checked_sub(start.elapsed()).ok_or("timeout")?;
        device.runtime.block_on(async {
            tokio::time::timeout(rem,read(&mut state,rem)).await.map_err(|_|"timeout")?.map_err(str::to_owned)
        })
    });
    match answer {Ok(s)=>c_string(s),Err(reason)=>error(&reason)}
}
#[no_mangle]
pub extern "C" fn flight_context_new()->*mut FlightContext {Box::into_raw(Box::new(FlightContext(Mutex::default())))}
/// Notifies iOS `axAuditDaemon` (`clientNeedsAccessibility: false`) before the
/// paired device or local tunnel is torn down, preventing system-wide UI tree
/// hooks from lingering after Stop.
/// # Safety
/// `ctx` and `dev` are live handles for the same paired session, or null.
#[no_mangle]
pub unsafe extern "C" fn flight_context_close(ctx:*mut FlightContext,dev:*mut RRDevice,timeout_ms:u32){
    let (Some(ctx),Some(device))=(unsafe{ctx.as_ref()},unsafe{dev.as_ref()}) else {return};
    let budget=Duration::from_millis(u64::from(timeout_ms.clamp(1,1000)));
    let _=with_room(||{
        let ax=ctx.0.lock().unwrap_or_else(|e|e.into_inner()).ax.take();
        if let Some(ax)=ax.filter(|s|!s.is_closed()) {
            device.runtime.block_on(ax.close_within(budget));
        }
        Ok(())
    });
}
/// # Safety
/// Single owner, called only once, before disposing of the paired device.
#[no_mangle]
pub unsafe extern "C" fn flight_context_free(ctx:*mut FlightContext){
    if !ctx.is_null(){drop(unsafe{Box::from_raw(ctx)});}
}
/// # Safety
/// Both handles are live and for the same connection. One read at a time.
/// Inputs may run on another thread meanwhile.
#[no_mangle]
pub unsafe extern "C" fn flight_context_read(ctx:*mut FlightContext,dev:*mut RRDevice,ms:u32)->*mut c_char{
    unsafe{fetch(ctx,dev,ms)}
}

/// Opens the touch and key channels before the first action needs them. Sends
/// no input. An action opens whatever is still missing itself.
/// # Safety
/// The device is live.
#[no_mangle]
pub unsafe extern "C" fn flight_warm(dev:*mut RRDevice)->bool {
    let Some(device)=(unsafe{dev.as_ref()}) else {return false};
    with_room(|| {
        let mut link=device.link.lock().unwrap_or_else(|e|e.into_inner());
        if link.stop.raised() {return Err("stopped".into())}
        let link=&mut *link;
        let warmed = device.runtime.block_on(async {
            tokio::time::timeout(Duration::from_millis(2200),async {
                if link.hid.is_none() {link.hid=UniversalHidServiceClient::connect_rsd(&mut link.handle,&mut link.handshake).await.ok();}
                if link.hid.is_some() && link.touchscreen.is_none() {link.touchscreen=find_touchscreen(link).await;}
                if link.keys.is_none() {link.keys=IndigoHidClient::connect_rsd(&mut link.handle,&mut link.handshake).await.ok();}
                link.hid.is_some() && link.touchscreen.is_some() && link.keys.is_some()
            }).await
        });
        match warmed {
            Ok(ok) => Ok(ok),
            Err(_) => {
                // Outer timeout cancelled an in-flight RPC; discard `link.hid` so a half-read XPC stream isn't reused.
                if link.touchscreen.is_none() { link.hid = None; }
                Err("timeout".to_owned())
            }
        }
    }).unwrap_or(false)
}

/// Drops any cached `UniversalHidServiceClient` and touchscreen surface handle,
/// re-queries the active display, and opens a fresh HID touch channel so a
/// silently stalled XPC HID stream or stale display surface self-heals in ~50 ms.
/// # Safety
/// `dev` is a live `RRDevice` or null.
#[no_mangle]
pub unsafe extern "C" fn flight_refresh_touch(dev: *mut RRDevice) -> bool {
    let Some(device) = (unsafe { dev.as_ref() }) else { return false };
    with_room(|| {
        let mut link = device.link.lock().unwrap_or_else(|e| e.into_inner());
        if link.stop.raised() { return Err("stopped".into()) }
        let link = &mut *link;
        link.hid = None;
        link.touchscreen = None;
        link.fingers.clear();
        let refreshed = device.runtime.block_on(async {
            tokio::time::timeout(Duration::from_millis(2200), async {
                ask_shown(link).await;
                link.hid = UniversalHidServiceClient::connect_rsd(&mut link.handle, &mut link.handshake).await.ok();
                if link.hid.is_some() {
                    link.touchscreen = find_touchscreen(link).await;
                }
                link.hid.is_some() && link.touchscreen.is_some()
            }).await
        });
        match refreshed {
            Ok(ok) => Ok(ok),
            Err(_) => {
                link.hid = None;
                link.touchscreen = None;
                Err("timeout".to_owned())
            }
        }
    }).unwrap_or(false)
}

/// Writes UTF-8 text to the device's general pasteboard without pressing Command-V.
/// Returned buffer must be freed with rr_string_free.
/// # Safety
/// `dev` is a live RRDevice or null; `text` is a NUL-terminated C string or null.
#[no_mangle]
pub unsafe extern "C" fn flight_clipboard_copy(dev: *mut RRDevice, text: *const c_char) -> *mut c_char {
    let Some(device) = (unsafe { dev.as_ref() }) else { return std::ptr::null_mut() };
    let Some(value) = (!text.is_null()).then(|| unsafe { CStr::from_ptr(text) }.to_str().ok()).flatten() else {
        return c_string(r#"{"ok":false,"invalid":true}"#.into());
    };
    if value.is_empty() || value.len() > 16_000 {
        return c_string(r#"{"ok":false,"invalid":true}"#.into());
    }
    let copied = value.to_owned();
    let result = with_room(|| {
        let mut link = device.link.lock().unwrap_or_else(|e| e.into_inner());
        if link.stop.raised() { return Err("stopped".to_owned()) }
        let link = &mut *link;
        device.runtime.block_on(async {
            tokio::time::timeout(Duration::from_millis(4000), async {
                let mut board = PasteboardServiceClient::connect_rsd(&mut link.handle, &mut link.handshake)
                    .await.map_err(|_| "pasteboard-connect".to_owned())?;
                board.set_text(&copied, GENERAL_PASTEBOARD)
                    .await.map_err(|_| "pasteboard-write".to_owned())
            }).await.map_err(|_| "timeout".to_owned())?
        })
    });
    match result {
        Ok(()) => c_string(r#"{"ok":true}"#.into()),
        Err(_) => c_string(r#"{"ok":false}"#.into()),
    }
}

fn fallback_bundle_for_url(url: &str) -> Option<&'static str> {
    let lower = url.to_ascii_lowercase();
    if lower.starts_with("https://") || lower.starts_with("http://") {
        Some("com.apple.mobilesafari")
    } else if lower.starts_with("shortcuts://") {
        Some("com.apple.shortcuts")
    } else if lower.starts_with("maps://") {
        Some("com.apple.Maps")
    } else if lower.starts_with("mailto:") {
        Some("com.apple.mobilemail")
    } else {
        None
    }
}

fn make_open_url_plist(url: &str, bundle_id: Option<&str>) -> plist::Dictionary {
    let mut empty_platform = Vec::new();
    let _ = plist::Value::Dictionary(plist::Dictionary::new()).to_writer_xml(&mut empty_platform);

    let mut payload_url = plist::Dictionary::new();
    payload_url.insert("relative".into(), plist::Value::String(url.to_owned()));

    let mut user = plist::Dictionary::new();
    user.insert("active".into(), plist::Value::Boolean(true));

    let mut options = plist::Dictionary::new();
    options.insert("arguments".into(), plist::Value::Array(Vec::new()));
    options.insert("environmentVariables".into(), plist::Value::Dictionary(plist::Dictionary::new()));
    options.insert("payloadURL".into(), plist::Value::Dictionary(payload_url));
    options.insert("platformSpecificOptions".into(), plist::Value::Data(empty_platform));
    options.insert("standardIOUsesPseudoterminals".into(), plist::Value::Boolean(true));
    options.insert("startStopped".into(), plist::Value::Boolean(false));
    options.insert("terminateExisting".into(), plist::Value::Boolean(false));
    options.insert("user".into(), plist::Value::Dictionary(user));

    let mut req = plist::Dictionary::new();
    if let Some(bundle) = bundle_id {
        let mut inner = plist::Dictionary::new();
        inner.insert("_0".into(), plist::Value::String(bundle.to_owned()));
        let mut spec = plist::Dictionary::new();
        spec.insert("bundleIdentifier".into(), plist::Value::Dictionary(inner));
        req.insert("applicationSpecifier".into(), plist::Value::Dictionary(spec));
    }
    req.insert("options".into(), plist::Value::Dictionary(options));
    req.insert("standardIOIdentifiers".into(), plist::Value::Dictionary(plist::Dictionary::new()));
    req
}

async fn invoke_open_url(link: &mut Link, url: &str, bundle_id: Option<&str>) -> Result<Option<u64>, String> {
    let service_name = AppServiceClient::<Box<dyn ReadWrite>>::rsd_service_name();
    let port = link.handshake.services.get(service_name.as_ref()).ok_or_else(|| "appservice-unavailable".to_owned())?.port;
    let stream: Box<dyn ReadWrite> = Box::new(link.handle.connect(port).await.map_err(|_| "appservice-connect".to_owned())?);
    let mut client = CoreDeviceServiceClient::new(stream).await.map_err(|_| "appservice-handshake".to_owned())?;
    let res = client
        .invoke_with_plist("com.apple.coredevice.feature.launchapplication", make_open_url_plist(url, bundle_id))
        .await
        .map_err(|_| "open-url-invoke".to_owned())?;
    let pid = res
        .as_dictionary()
        .and_then(|d| d.get("processToken"))
        .and_then(|t| t.as_dictionary())
        .and_then(|t| t.get("processIdentifier"))
        .and_then(|p| p.as_unsigned_integer().or_else(|| p.as_signed_integer().and_then(|v| u64::try_from(v).ok())));
    Ok(pid)
}

/// Opens a validated URL (`https://`, `http://`, `shortcuts://`, `maps://`, `mailto:`) via CoreDevice.
/// Returned buffer must be freed with rr_string_free.
/// # Safety
/// `dev` is a live RRDevice or null; `url` is a NUL-terminated ASCII URL string or null.
#[no_mangle]
pub unsafe extern "C" fn flight_open_url(dev: *mut RRDevice, url: *const c_char) -> *mut c_char {
    let Some(device) = (unsafe { dev.as_ref() }) else { return std::ptr::null_mut() };
    let Some(raw) = (!url.is_null()).then(|| unsafe { CStr::from_ptr(url) }.to_str().ok()).flatten() else {
        return c_string(r#"{"ok":false,"invalid":true}"#.into());
    };
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > 2048 || trimmed.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return c_string(r#"{"ok":false,"invalid":true}"#.into());
    }
    let Some(fallback_bundle) = fallback_bundle_for_url(trimmed) else {
        return c_string(r#"{"ok":false,"invalid":true}"#.into());
    };
    let target_url = trimmed.to_owned();
    let result = with_room(|| {
        let mut link = device.link.lock().unwrap_or_else(|e| e.into_inner());
        if link.stop.raised() { return Err("stopped".to_owned()) }
        let link = &mut *link;
        device.runtime.block_on(async {
            tokio::time::timeout(Duration::from_millis(4200), async {
                match invoke_open_url(link, &target_url, None).await {
                    Ok(pid) => Ok(pid),
                    Err(_) => invoke_open_url(link, &target_url, Some(fallback_bundle)).await,
                }
            }).await.map_err(|_| "timeout".to_owned())?
        })
    });
    match result {
        Ok(Some(pid)) => c_string(format!(r#"{{"ok":true,"pid":{pid}}}"#)),
        Ok(None) => c_string(r#"{"ok":true}"#.into()),
        Err(_) => c_string(r#"{"ok":false}"#.into()),
    }
}

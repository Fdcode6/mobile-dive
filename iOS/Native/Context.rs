//! Keep the PID binding local to this connection. No page content,
//! app catalog, labels, or field values are needed to detect app switches.
//! Lookups never hold the device while they wait, so a slow app in front can't
//! delay a tap. Inputs and lookups run side by side.
use super::{c_string, find_touchscreen, quoted, with_room, AdapterHandle, Link, RRDevice, Stop};
use ictl_ax::Session;
use idevice::{core_device::{IndigoHidClient, PasteboardServiceClient, UniversalHidServiceClient, GENERAL_PASTEBOARD}, ReadWrite, RsdService as _};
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
            Err(_)=>return Err("foreground"),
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
        device.runtime.block_on(async {
            tokio::time::timeout(Duration::from_millis(1500),async {
                if link.hid.is_none() {link.hid=UniversalHidServiceClient::connect_rsd(&mut link.handle,&mut link.handshake).await.ok();}
                if link.hid.is_some() && link.touchscreen.is_none() {link.touchscreen=find_touchscreen(link).await;}
                if link.keys.is_none() {link.keys=IndigoHidClient::connect_rsd(&mut link.handle,&mut link.handshake).await.ok();}
                link.hid.is_some() && link.touchscreen.is_some() && link.keys.is_some()
            }).await.map_err(|_|"timeout".to_owned())
        })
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

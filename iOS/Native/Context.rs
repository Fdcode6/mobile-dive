//! Keep the PID binding local to this connection. No page content,
//! app catalog, labels, or field values are needed to detect app switches.
use super::{c_string, quoted, with_room, Link, RRDevice};
use ictl_ax::Session;
use idevice::ReadWrite;
use std::{ffi::c_char, sync::Mutex, time::{Duration, Instant}};

type Ax = Session<Box<dyn ReadWrite>>;
type Status<T> = Result<T, &'static str>;

#[derive(Default)]
struct State {
    device: Option<usize>,
    ax: Option<Ax>,
}
pub struct FlightContext(Mutex<State>);

async fn read(state:&mut State,link:&mut Link,budget:Duration)->Status<String> {
    if link.stop.raised() {return Err("stopped")}
    if state.ax.as_ref().is_none_or(Ax::is_closed) {
        let port=link.handshake.services.get(ictl_ax::SERVICE).ok_or("ax-unavailable")?.port;
        let stream:Box<dyn ReadWrite>=Box::new(link.handle.connect(port).await.map_err(|_|"ax-connect")?);
        state.ax=Some(Ax::connect(stream,budget).await.map_err(|_|"ax-handshake")?);
    }
    let ax=state.ax.as_ref().ok_or("ax-closed")?;
    let front=ax.frontmost_app_within(budget).await.map_err(|_|"foreground")?;
    let pid=front.pid;
    if pid<=0 {return Err("invalid-pid")}
    if link.stop.raised() {return Err("stopped")}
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
        if *state.device.get_or_insert(key)!=key {return Err("connection-changed".into())}
        let mut link=device.link.try_lock().map_err(|_|"busy".to_owned())?;
        let rem=budget.checked_sub(start.elapsed()).ok_or("timeout")?;
        device.runtime.block_on(async {
            tokio::time::timeout(rem,read(&mut state,&mut link,rem)).await.map_err(|_|"timeout")?.map_err(str::to_owned)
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
/// Both handles are live, for the same connection, and serially accessed.
#[no_mangle]
pub unsafe extern "C" fn flight_context_read(ctx:*mut FlightContext,dev:*mut RRDevice,ms:u32)->*mut c_char{
    unsafe{fetch(ctx,dev,ms)}
}

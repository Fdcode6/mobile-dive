//! Read-only guard on the existing owner-approved connection. No settings,
//! control calls, screenshots, arbitrary queries, persistent logs or UI strings
//! cross the ABI. The AX session and last PID binding are scoped to this link.
use super::{c_string, file_path, quoted, with_room, Link, RRDevice};
use ictl_ax::{tree::trait_bit as bits, Element, Session};
use idevice::{core_device::AppServiceClient, installation_proxy::InstallationProxyClient, ReadWrite, RsdService};
use std::{ffi::c_char, sync::Mutex, time::{Duration, Instant}};

type Ax = Session<Box<dyn ReadWrite>>;
type Status<T> = Result<T, &'static str>;
const SB: &str = "com.apple.springboard";
const SB_PATH: &str = "/System/Library/CoreServices/SpringBoard.app/SpringBoard";

#[derive(Default)]
struct State {
    device: Option<usize>,
    ax: Option<Ax>,
    binding: Option<(i64,String,i64,Instant)>,
}
pub struct FlightContext(Mutex<State>);

fn normalize(p:&str)->&str {
    let path=if p.starts_with("/private/"){&p["/private".len()..]} else {p};
    path.trim_end_matches('/')
}

fn known(exe:&str) -> Option<&'static str> {
    match normalize(exe) {
        SB_PATH => Some(SB),
        "/Applications/Calculator.app/Calculator" => Some("com.apple.calculator"),
        "/Applications/MobileTimer.app/MobileTimer" => Some("com.apple.mobiletimer"),
        "/Applications/Preferences.app/Preferences" => Some("com.apple.Preferences"),
        "/Applications/MobileSafari.app/MobileSafari" => Some("com.apple.mobilesafari"),
        "/Applications/Spotlight.app/Spotlight" | "/System/Library/CoreServices/Spotlight.app/Spotlight" => Some("com.apple.spotlight"),
        _ => None,
    }
}

// Resolve only a foreground process. No list or user data is cached or returned.
async fn identify(link:&mut Link,pid:i64) -> Status<(String,i64)> {
    let mut service=AppServiceClient::connect_rsd(&mut link.handle,&mut link.handshake).await.map_err(|_|"app-connect")?;
    let procs=service.list_processes().await.map_err(|_|"processes")?;
    let (mut spring,mut front)=(None,None);
    for p in procs {
        if let Some(raw)=p.executable_url {
            let Some(path)=file_path(&raw.relative).or_else(||raw.relative.starts_with('/').then_some(raw.relative)) else {continue};
            if normalize(&path)==SB_PATH {spring=Some(i64::from(p.pid));}
            if i64::from(p.pid)==pid {front=Some(path);}
        }
    }
    let spring=spring.ok_or("no-springboard")?;
    let exe=front.ok_or("no-process")?;
    if let Some(id)=known(&exe) {return Ok((id.into(),spring))}
    let folder=normalize(&exe).rsplit_once('/').ok_or("no-app")?.0;
    if !folder.ends_with(".app") {return Err("not-an-app")}
    let mut lookup=InstallationProxyClient::connect_rsd(&mut link.handle,&mut link.handshake).await.map_err(|_|"app-lookup")?;
    let mut opts=plist::Dictionary::new();
    // Apple apps like Calculator live under /var/containers and still report System.
    let kind="Any";
    opts.insert("ApplicationType".into(),plist::Value::String(kind.into()));
    opts.insert("ReturnAttributes".into(),plist::Value::Array(["Path","CFBundleIdentifier"].iter().map(|k|plist::Value::String(k.to_string())).collect()));
    let rows=lookup.browse(Some(plist::Value::Dictionary(opts))).await.map_err(|_|"catalog")?;
    let mut found=None;
    for item in &rows {
        let Some(app)=item.as_dictionary() else {continue};
        let Some(path)=app.get("Path").and_then(|v|v.as_string()) else {continue};
        if normalize(path)!=folder {continue}
        let Some(id)=app.get("CFBundleIdentifier").and_then(|v|v.as_string()) else {continue};
        if id.is_empty() || id.len()>255 || !id.bytes().all(|c|c.is_ascii_alphanumeric() || b"._-".contains(&c)) || found.is_some(){return Err("invalid-bundle")}
        found=Some(id.to_owned());
    }
    found.map(|id|(id,spring)).ok_or("unknown-app")
}
fn excluded(id:&str)->bool {
    matches!(id.to_ascii_lowercase().as_str(),"com.apple.passwords"|"com.apple.passbook"|"com.apple.authkitui.authkituiservice"|
    "com.apple.springboard.authui"|"com.apple.securityuiviewservice"|"com.apple.incallservice"|
    "com.apple.coreauthui"|"com.apple.paymentservices"|"com.apple.passbookuiservice"|"local.divelab.diveflight"|"io.github.pallavag.skydive.live")
}
#[derive(Default)]
struct Guard { alert:bool, secure:bool, keyboard:bool, editable:bool, protected:bool }
type Point=(f64,f64);
fn sensitive(label:&str)->bool {
    matches!(label.trim().to_lowercase().as_str(),"send"|"send message"|"pay"|"buy now"|"place order"|"confirm purchase"|"delete"|"delete all"|"erase"|"remove account"|"approve"|"always allow"|"allow"|"authorize"|"share password"|"install profile"|"transfer"|"send money"|"submit payment"|"subscribe")
}
fn guard(els:&[Element],home:bool,point:Option<Point>)->Guard {
    let mut g=Guard::default();
    let (mut buttons,mut text,mut icons)=(0,0,0);
    let app_pid=els.first().map(Element::pid);
    for e in els {
        if e.traits & bits::STATUS_BAR!=0 {continue}
        let k=e.xc_type;
        g.alert |= matches!(k,7|8);
        g.keyboard |= matches!(k,19|20) || e.traits & bits::KEYBOARD_KEY!=0;
        let field=matches!(k,45|49|52) || e.traits & (bits::TEXT_FIELD|bits::SEARCH_FIELD)!=0;
        g.editable |= field && e.focused;
        let search=k==45 || e.traits & bits::SEARCH_FIELD!=0;
        g.secure |= k==50 || (field && ((home && !search) || [&e.label,&e.identifier].iter().any(|s|{
            let l=s.to_ascii_lowercase();
            ["passcode","password","one-time code","verification code"].iter().any(|word|l.contains(word))
        })));
        if k==44 {icons+=1;}
        if k==48 || e.traits & bits::STATIC_TEXT!=0 {text+=1;}
        if matches!(k,9|20|42|54) || e.traits & (bits::BUTTON|bits::LINK)!=0 {
            buttons+=1;
            if let Some((x,y))=point {
                if sensitive(&e.label) {
                    // A remote view's coordinates may be relative to its host.
                    // Check both coordinate spaces if a host was advertised.
                    let mut frame=e.frame;
                    if Some(e.pid())!=app_pid {
                        let mut ancestor=e.parent;
                        let mut seen_host=false;
                        while let Some(a)=ancestor.and_then(|i|els.get(i)) {
                            if a.traits & bits::REMOTE_HOST != 0 {
                                if let (Some((l,t,w,h)),Some((hx,hy,_,_)))=(e.frame,a.frame) {
                                    frame=Some((l+hx,t+hy,w,h));
                                    seen_host=true;
                                }
                                break;
                            }
                            ancestor=a.parent;
                        }
                        // Never assume the position of a sensitive unplaced button.
                        if !seen_host {g.protected=true;}
                        if let Some((l,t,w,h))=e.frame {g.protected |= x>=l&&x<=l+w&&y>=t&&y<=t+h;}
                    }
                    g.protected |= frame.is_none_or(|(l,t,w,h)| w<=0.0 || h<=0.0 ||
                        ![l,t,w,h].iter().all(|a|a.is_finite()) || (x>=l&&x<=l+w&&y>=t&&y<=t+h));
                }
            }
        }
    }
    g.alert |= home && icons==0 && buttons>=2 && text>0;
    g.protected |= g.alert || g.secure;
    g
}
async fn read(state:&mut State,link:&mut Link,inspect:bool,point:Option<Point>,budget:Duration)->Status<String> {
    if link.stop.raised() {return Err("stopped")}
    if state.ax.as_ref().is_none_or(Ax::is_closed) {
        state.binding=None;
        let port=link.handshake.services.get(ictl_ax::SERVICE).ok_or("ax-unavailable")?.port;
        let stream:Box<dyn ReadWrite>=Box::new(link.handle.connect(port).await.map_err(|_|"ax-connect")?);
        state.ax=Some(Ax::connect(stream,budget).await.map_err(|_|"ax-handshake")?);
    }
    let ax=state.ax.as_ref().ok_or("ax-closed")?;
    let front=ax.frontmost_app_within(budget).await.map_err(|_|"foreground")?;
    let pid=front.pid;
    if pid<=0 {return Err("invalid-pid")}
    let mut rebound=false;
    let (id,spring)=match state.binding.as_ref() {
        Some((p,b,s,t)) if *p==pid && t.elapsed()<Duration::from_secs(20)=>(b.clone(),*s),
        _=>{
            let (b,s)=identify(link,pid).await?;
            state.binding=Some((pid,b.clone(),s,Instant::now()));
            rebound=true;(b,s)
        }
    };
    let mut g=Guard{protected:excluded(&id),..Guard::default()};
    if inspect && !g.protected {
        let (els,cutoff)=ax.walk_report(front,512,budget,bits::STATUS_BAR).await.map_err(|_|"walk")?;
        if cutoff.is_some() || els.len()<2 {return Err("incomplete-tree")}
        g=guard(&els,pid==spring,point);
        if spring!=pid {
            let root=ax.app_object_within(spring,budget).await.map_err(|_|"springboard")?;
            let (overlays,cut)=ax.walk_children_report(root,64,budget,bits::STATUS_BAR).await.map_err(|_|"overlay")?;
            if cut.is_some() {return Err("incomplete-overlay")}
            if overlays.iter().any(|el|el.traits & bits::STATUS_BAR==0) {g.alert=true;g.protected=true;}
        }
    }
    if inspect || rebound {
        let newest=ax.frontmost_app_within(budget).await.map_err(|_|"recheck")?;
        if newest.pid!=pid {return Err("changed")}
    }
    if link.stop.raised() {return Err("stopped")}
    Ok(format!(r#"{{"ok":true,"pid":{pid},"bundle":{},"inspected":{inspect},"alert":{},"secure":{},"keyboard":{},"editable":{},"protected":{}}}"#,
        quoted(&id),g.alert,g.secure,g.keyboard,g.editable,g.protected))
}
fn error(reason:&str)->*mut c_char {
    c_string(format!(r#"{{"ok":false,"reason":{}}}"#,quoted(reason)))
}
unsafe fn fetch(ctx:*mut FlightContext,dev:*mut RRDevice,inspect:bool,point:Option<Point>,timeout_ms:u32)->*mut c_char {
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
            tokio::time::timeout(rem,read(&mut state,&mut link,inspect,point,rem)).await.map_err(|_|"timeout")?.map_err(str::to_owned)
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
pub unsafe extern "C" fn flight_context_read(ctx:*mut FlightContext,dev:*mut RRDevice,inspect:bool,ms:u32)->*mut c_char{
    unsafe{fetch(ctx,dev,inspect,None,ms)}
}
/// # Safety
/// As flight_context_read. x and y are normalized to the upright screen.
#[no_mangle]
pub unsafe extern "C" fn flight_context_tap_read(ctx:*mut FlightContext,dev:*mut RRDevice,x:f64,y:f64,width:f64,height:f64,ms:u32)->*mut c_char{
    if !(0.0..=1.0).contains(&x)||!(0.0..=1.0).contains(&y)||!(1.0..=8192.).contains(&width)||!(1.0..=8192.).contains(&height) {return error("geometry")}
    unsafe{fetch(ctx,dev,true,Some((x*width,y*height)),ms)}
}

#[cfg(test)]
mod tests {
    use super::*;
    fn element(xc_type:i64,label:&str)->Element{
        Element{xc_type,label:label.to_string(),frame:Some((10.,40.,80.,38.)),visible:true,enabled:true,..Default::default()}
    }
    #[test]
    fn button_protection_is_targeted(){
        let nodes=[element(2,"App"),element(9," Send ")];
        assert!(!guard(&nodes,false,None).protected);
        assert!(guard(&nodes,false,Some((25.,60.))).protected);
        assert!(!guard(&nodes,false,Some((25.,80.))).protected);
        assert!(!guard(&[element(9,"Sender")],false,Some((25.,60.))).protected);
    }
    #[test]
    fn secure_and_alerts_block_even_off_target(){
        for node in [element(7,""),element(8,""),element(50,""),element(49,"Enter passcode")] {
            assert!(guard(&[node],false,Some((400.,400.))).protected);
        }
        let permission=[element(48,"Permission"),element(9,"No"),element(9,"Yes")];
        assert!(guard(&permission,true,None).alert);
        assert!(!guard(&permission,false,None).alert);
    }
    #[test]
    fn home_search_and_focus_are_distinct(){
        let mut field=element(45,"Search");
        assert!(!guard(&[field.clone()],true,None).protected);
        assert!(!guard(&[field.clone()],true,None).editable);
        field.focused=true;
        let scene=guard(&[field,element(20,"A")],true,None);
        assert!(scene.editable && scene.keyboard && !scene.protected);
        assert!(guard(&[element(49,"")],true,None).secure);
    }
    #[test]
    fn protected_apps_match_only_known_identity(){
        assert_eq!(known(&format!("/private{SB_PATH}")),Some(SB));
        assert_eq!(known("/tmp/Applications/Calculator.app/Calculator"),None);
        assert!(excluded("com.apple.Passwords"));
        assert!(excluded("io.github.pallavag.skydive.live"));
        assert!(!excluded("com.apple.calculator"));
    }
    #[test]
    fn privacy_rejects_value_and_overlay_text(){
        use ictl_ax::tree::attr;
        for id in [attr::VALUE,attr::PLACEHOLDER] {assert!(!attr::WALK.contains(&(id as i64)));}
        for id in [attr::VALUE,attr::PLACEHOLDER,attr::LABEL,attr::IDENTIFIER] {assert!(!attr::OVERLAY.contains(&(id as i64)));}
    }
}

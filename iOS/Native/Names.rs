// Resolve only an exact, unambiguous display name on the already paired device.
// No identifiers supplied by the remote party. No app list crosses the FFI or
// outlives the session: names are read once, kept here and matched here.
use super::*;
use idevice::installation_proxy::InstallationProxyClient;
use plist::Value;

/// An app the owner could open: original display label, normalized lowercase label, and bundle identifier.
struct Named {
    display: String,
    lower: String,
    id: String,
}

fn trimmed_spaces(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}
fn normalized(s: &str) -> String {
    trimmed_spaces(s).to_lowercase()
}
fn listed(entries: Vec<Value>) -> Vec<Named> {
    let mut all = Vec::new();
    for app in entries {
        let Some(d)=app.as_dictionary() else {continue};
        let get = |k: &str| d.get(k).and_then(Value::as_string);
        let Some(id)=get("CFBundleIdentifier") else {continue};
        if !matches!(get("ApplicationType"),Some("System"|"User")) ||
           d.get("IsHidden").and_then(Value::as_boolean)==Some(true) ||
           d.get("IsAppClip").and_then(Value::as_boolean)==Some(true) ||
           d.get("SBAppTags").and_then(Value::as_array).is_some_and(|a|a.iter().any(|s|s.as_string()==Some("hidden"))) ||
           get("CFBundlePackageType").is_some_and(|t|t!="APPL") {continue}
        let Some(label)=get("CFBundleDisplayName").filter(|s|!s.is_empty()).or_else(||get("CFBundleName")) else {continue};
        let clean_display = trimmed_spaces(label);
        if clean_display.is_empty() || id.is_empty() || id.len()>255 {continue}
        all.push(Named {
            lower: clean_display.to_lowercase(),
            display: clean_display,
            id: id.to_string(),
        });
    }
    all
}
fn resolve(apps: &[Named], requested: &str) -> Option<String> {
    let wanted = normalized(requested);
    if wanted.is_empty() || wanted.len()>240 {return None}
    let mut found = None;
    for app in apps {
        if app.lower != wanted {continue}
        if found.is_some_and(|name: &String| *name != app.id) {return None}
        found = Some(&app.id);
    }
    found.cloned()
}
// Only an explicit lookup retries an unavailable read. A successful list,
// including an empty one, is definitive. Leave time for activation inside
// the 4.5 s navigation deadline. Never retry the activation itself.
fn requested_list(mut read: impl FnMut(u64) -> Option<Vec<Named>>) -> Option<Vec<Named>> {
    read(2200).or_else(|| read(1000))
}

/// The session's list, and when it was read.
pub struct FlightNames(Mutex<Option<(Instant, Vec<Named>)>>);

/// A name that isn't in the list may belong to an app installed since.
const STALE: Duration = Duration::from_secs(20);

/// Reads the list without holding the device, so inputs go on meanwhile.
fn fetch(device: &RRDevice, budget_ms: u64) -> Option<Vec<Named>> {
    with_room(||{
        let (mut handle,mut handshake,stop)={
            let link=device.link.lock().unwrap_or_else(|e|e.into_inner());
            (link.handle.clone(),link.handshake.clone(),Stop(link.stop.0))
        };
        device.runtime.block_on(async {
            if stop.raised() {return Err("cancelled".into())}
            let work=tokio::time::timeout(Duration::from_millis(budget_ms),async {
                let mut service=InstallationProxyClient::connect_rsd(&mut handle,&mut handshake).await.ok()?;
                let fields=["CFBundleIdentifier","CFBundleName","CFBundleDisplayName","ApplicationType","CFBundlePackageType","IsHidden","IsAppClip","SBAppTags"];
                let mut opts=plist::Dictionary::new();
                opts.insert("ApplicationType".into(),Value::String("Any".into()));
                opts.insert("ReturnAttributes".into(),Value::Array(fields.into_iter().map(|s|Value::String(s.into())).collect()));
                Some(listed(service.browse(Some(Value::Dictionary(opts))).await.ok()?))
            });
            let ended=async {while !stop.raised() {tokio::time::sleep(Duration::from_millis(40)).await}};
            tokio::select! {
                list=work => list.ok().flatten().ok_or_else(||"unavailable".to_string()),
                ()=ended => Err("cancelled".into()),
            }
        })
    }).ok()
}

#[no_mangle]
pub extern "C" fn flight_names_new()->*mut FlightNames {Box::into_raw(Box::new(FlightNames(Mutex::new(None))))}
/// # Safety
/// Single owner, called only once, with no lookup under way.
#[no_mangle]
pub unsafe extern "C" fn flight_names_free(names:*mut FlightNames){
    if !names.is_null(){drop(unsafe{Box::from_raw(names)});}
}
/// Reads the list ahead of the first request. True when it is ready.
/// # Safety
/// Both handles are live.
#[no_mangle]
pub unsafe extern "C" fn flight_names_load(names:*mut FlightNames, device:*mut RRDevice)->bool {
    let (Some(names),Some(device))=(unsafe{names.as_ref()},unsafe{device.as_ref()}) else {return false};
    let mut kept=names.0.lock().unwrap_or_else(|e|e.into_inner());
    if kept.is_none() {*kept=fetch(device,2200).map(|list|(Instant::now(),list));}
    kept.is_some()
}
/// # Safety
/// Both handles are live. Name is a NUL-terminated label.
/// The caller frees the sole matching identifier with rr_string_free.
#[no_mangle]
pub unsafe extern "C" fn flight_resolve_application(names:*mut FlightNames, device:*mut RRDevice, name:*const c_char)->*mut c_char {
    let (Some(names),Some(device))=(unsafe{names.as_ref()},unsafe{device.as_ref()}) else {return std::ptr::null_mut()};
    if name.is_null(){return std::ptr::null_mut()}
    let Ok(name)=unsafe{CStr::from_ptr(name)}.to_str() else {return std::ptr::null_mut()};
    let mut kept=names.0.lock().unwrap_or_else(|e|e.into_inner());
    let known=kept.as_ref().and_then(|(_,list)|resolve(list,name));
    let found=known.or_else(||{
        if kept.as_ref().is_some_and(|(read,_)|read.elapsed()<STALE) {return None}
        let list=requested_list(|budget| fetch(device,budget))?;
        *kept=Some((Instant::now(),list));
        resolve(&kept.as_ref()?.1,name)
    });
    found.map(c_string).unwrap_or(std::ptr::null_mut())
}

/// Returns newline-separated unique visible display labels on this paired device
/// (never bundle identifiers or paths), loading once if not yet cached.
/// Freed by the caller with rr_string_free.
/// # Safety
/// Both handles are live.
#[no_mangle]
pub unsafe extern "C" fn flight_names_labels(names:*mut FlightNames, device:*mut RRDevice)->*mut c_char {
    let (Some(names),Some(device))=(unsafe{names.as_ref()},unsafe{device.as_ref()}) else {return std::ptr::null_mut()};
    let mut kept=names.0.lock().unwrap_or_else(|e|e.into_inner());
    if kept.is_none() {*kept=fetch(device,2200).map(|list|(Instant::now(),list));}
    let Some((_,list))=kept.as_ref() else {return std::ptr::null_mut()};
    let mut seen=std::collections::HashSet::new();
    let mut out=Vec::new();
    for item in list {
        if !item.display.contains('\n') && seen.insert(item.lower.clone()) {
            out.push(item.display.as_str());
        }
    }
    c_string(out.join("\n"))
}

// Resolve only an exact, unambiguous display name on the already paired device.
// No identifiers supplied by the remote party. No app list crosses the FFI.
use super::*;
use idevice::installation_proxy::InstallationProxyClient;
use plist::Value;

fn normalized(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ").to_lowercase()
}
fn resolve(entries: Vec<Value>, requested: &str) -> Option<String> {
    let wanted = normalized(requested);
    if wanted.is_empty() || wanted.len()>240 {return None}
    let mut found = None;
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
        if normalized(label)!=wanted || id.is_empty() || id.len()>255 {continue}
        if found.as_deref().is_some_and(|name| name!=id) {return None}
        found=Some(id.to_string());
    }
    found
}
/// # Safety
/// Device lives on the caller's serial queue. Name is a NUL-terminated label.
/// The caller frees the sole matching identifier with rr_string_free.
#[no_mangle]
pub unsafe extern "C" fn flight_resolve_application(device:*mut RRDevice, name:*const c_char)->*mut c_char {
    if device.is_null() || name.is_null(){return std::ptr::null_mut()}
    let Ok(name)=unsafe{CStr::from_ptr(name)}.to_str() else {return std::ptr::null_mut()};
    let device=unsafe{&*device};
    let result=with_room(||{
        let mut lock=device.link.lock().unwrap_or_else(|e|e.into_inner());
        let link=&mut *lock;
        if link.stop.raised(){return Err("cancelled".into())}
        device.runtime.block_on(async {
            tokio::time::timeout(Duration::from_millis(2200),async {
                let mut service=InstallationProxyClient::connect_rsd(&mut link.handle,&mut link.handshake).await.ok()?;
                let fields=["CFBundleIdentifier","CFBundleName","CFBundleDisplayName","ApplicationType","CFBundlePackageType","IsHidden","IsAppClip","SBAppTags"];
                let mut opts=plist::Dictionary::new();
                opts.insert("ApplicationType".into(),Value::String("Any".into()));
                opts.insert("ReturnAttributes".into(),Value::Array(fields.into_iter().map(|s|Value::String(s.into())).collect()));
                let entries=service.browse(Some(Value::Dictionary(opts))).await.ok()?;
                resolve(entries,name)
            }).await.ok().flatten().ok_or_else(||"unavailable".into())
        })
    });
    result.map(c_string).unwrap_or(std::ptr::null_mut())
}

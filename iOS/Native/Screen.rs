//! Which of this phone's own screens is lit, and how its picture is turned.
//! An iPhone Duo has two. Each has a touch panel of its own, and the panel
//! keeps its frame when the picture turns. Sizes, ids and turns only. Never a
//! picture, a name or anything on the screen.
use super::{c_string, find_touchscreen, kept_shown, quoted, screen_size, shown_display, with_room, DeviceInfo, RRDevice};
use idevice::{ReadWrite, RsdService as _};
use std::{ffi::c_char, time::Duration};

const SERVICE: &str = "com.apple.coredevice.deviceinfo";

#[derive(Debug, PartialEq)]
struct Pose {
    id: i64,
    width: u32,
    height: u32,
    /// Quarter turns clockwise that set the panel's own picture upright.
    turn: u8,
    /// The phone's own screens. A TV or a virtual display isn't one.
    screens: usize,
}

fn quarter(display: &plist::Dictionary, key: &str) -> u8 {
    match display.get(key).and_then(|v| v.as_string()) {
        Some("rot90") => 1,
        Some("rot180") => 2,
        Some("rot270") => 3,
        _ => 0,
    }
}

fn pose(displays: &plist::Value) -> Option<Pose> {
    let own = |d: &&plist::Dictionary| {
        d.get("external").and_then(|v| v.as_boolean()) != Some(true)
            && d.get("type").and_then(|v| v.as_string()).is_none_or(|kind| kind == "integrated")
    };
    let screens = displays.as_dictionary()?.get("displays")?.as_array()?
        .iter().filter_map(|d| d.as_dictionary()).filter(own).count();
    let shown = shown_display(displays)?;
    let (width, height) = screen_size(displays)?;
    Some(Pose {
        id: shown.get("displayId").and_then(|v| v.as_signed_integer()).unwrap_or(1),
        width,
        height,
        turn: (quarter(shown, "nativeOrientation") + quarter(shown, "currentOrientation")) & 3,
        screens,
    })
}

fn error(reason: &str) -> *mut c_char {
    c_string(format!(r#"{{"ok":false,"reason":{}}}"#, quoted(reason)))
}

/// Asks beside the inputs, and holds the device only to note a change. After a
/// fold the next touch goes to the other screen's panel.
/// # Safety
/// The device is live. One read at a time. Inputs may run on another thread.
#[no_mangle]
pub unsafe extern "C" fn flight_screen_read(dev: *mut RRDevice, timeout_ms: u32) -> *mut c_char {
    let Some(device) = (unsafe { dev.as_ref() }) else { return error("invalid") };
    let budget = Duration::from_millis(u64::from(timeout_ms.min(6000)));
    let answer = with_room(|| {
        let (mut handle, port) = {
            let link = device.link.lock().unwrap_or_else(|e| e.into_inner());
            if link.stop.raised() { return Err("stopped".to_owned()) }
            let port = link.handshake.services.get(SERVICE).ok_or("unavailable")?.port;
            (link.handle.clone(), port)
        };
        let displays = device.runtime.block_on(async {
            tokio::time::timeout(budget, async {
                let stream: Box<dyn ReadWrite> = Box::new(handle.connect(port).await.map_err(|_| "connect")?);
                let mut info = DeviceInfo::from_stream(stream).await.map_err(|_| "handshake")?;
                info.0.invoke("com.apple.coredevice.feature.getdisplayinfo", None).await.map_err(|_| "displays")
            }).await.map_err(|_| "timeout")?
        })?;
        let pose = pose(&displays).ok_or("no-screen")?;
        if pose.screens > 1 {
            let mut link = device.link.lock().unwrap_or_else(|e| e.into_inner());
            let link = &mut *link;
            let (unique, id) = kept_shown((None, None), Some(&displays));
            if unique != link.shown || link.shown_id != id || link.touchscreen.is_none() {
                if unique != link.shown || link.shown_id != id {
                    (link.shown, link.shown_id, link.shown_size) = (unique, id, screen_size(&displays));
                    link.touchscreen = None;
                }
                if link.hid.is_some() && !link.stop.raised() {
                    match device.runtime.block_on(async {
                        tokio::time::timeout(Duration::from_millis(1500), find_touchscreen(link)).await
                    }) {
                        Ok(resolved) => link.touchscreen = resolved,
                        Err(_) => {
                            // Outer timeout cancelled `list_connected_services()` mid-stream; drop `link.hid` so next touch reconnects cleanly.
                            link.hid = None;
                            link.touchscreen = None;
                        }
                    }
                }
            }
        }
        Ok(pose)
    });
    match answer {
        Ok(p) => c_string(format!(r#"{{"ok":true,"id":{},"width":{},"height":{},"turn":{},"screens":{}}}"#, p.id, p.width, p.height, p.turn, p.screens)),
        Err(reason) => error(&reason),
    }
}

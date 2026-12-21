//! C interface to the existing idevice pairing responder for SelfPair.swift.
//! The owner authorizes pairing in Settings. Swift checks that both endpoints
//! are local before handing off a socket. No secrets or error text are logged.
use idevice::remote_pairing::{PairableHost, PairableHostInfo, RpPairingFile, RpPairingSocket};
use std::ffi::{c_char, c_void, CStr, CString};
use std::os::fd::BorrowedFd;
use std::ptr::{null_mut, slice_from_raw_parts_mut};
use std::time::Duration;

pub struct Host(Option<(RpPairingFile, PairableHostInfo)>);
pub struct Record(RpPairingFile);
pub struct PairError {
    _failure: u8,
}

// None of the library's diagnostic strings cross the language boundary.
fn checked(operation: impl FnOnce() -> Option<()>) -> *mut PairError {
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(operation)) {
        Ok(Some(())) => null_mut(),
        _ => Box::into_raw(Box::new(PairError { _failure: 1 })),
    }
}

// Pass a boxed slice to Swift so the exact allocation size is preserved.
unsafe fn give(data: Vec<u8>, bytes: *mut *mut u8, len: *mut usize) {
    let data = data.into_boxed_slice();
    unsafe {
        *len = data.len();
        *bytes = Box::into_raw(data) as *mut u8;
    }
}

/// # Safety
/// Input strings must be NUL-terminated. Each output must point to distinct
/// writable storage. This app supports only its same-device Settings flow.
#[no_mangle]
pub unsafe extern "C" fn pairable_host_prepare(
    name: *const c_char,
    model: *const c_char,
    same_device: bool,
    out_host: *mut *mut Host,
    out_service: *mut *mut c_char,
    out_txt: *mut *mut u8,
    out_len: *mut usize,
    reserved: *mut c_void,
) -> *mut PairError {
    checked(|| {
        if name.is_null()
            || !same_device
            || !reserved.is_null()
            || out_host.is_null()
            || out_service.is_null()
            || out_txt.is_null()
            || out_len.is_null()
        {
            return None;
        }
        let name = unsafe { CStr::from_ptr(name) }.to_str().ok()?;
        let model = if model.is_null() {
            "Mac17,7" // Default used by idevice's pairable_host_prepare.
        } else {
            unsafe { CStr::from_ptr(model) }.to_str().ok()?
        };
        let file = RpPairingFile::generate(name);
        let mut info = PairableHostInfo::generate(name, model);
        info.allows_pinless_pairing = same_device;
        let service = CString::new(file.identifier()).ok()?;
        let mut dict = plist::Dictionary::new();
        for (k, v) in info.mdns_txt_records(file.identifier()) {
            dict.insert(k, plist::Value::String(v));
        }
        let mut txt = Vec::new();
        plist::to_writer_xml(&mut txt, &plist::Value::Dictionary(dict)).ok()?;
        let host = Box::new(Host(Some((file, info))));
        unsafe {
            *out_host = Box::into_raw(host);
            *out_service = service.into_raw();
            give(txt, out_txt, out_len);
        }
        Some(())
    })
}

/// # Safety
/// The caller retains the host exclusively and keeps fd open until return.
/// out_record must be writable. Only the connected, owner-approved socket
/// accepted by SelfPair may be used here. The worker never opens a listener.
#[no_mangle]
pub unsafe extern "C" fn pairable_host_accept_fd(
    host: *mut Host,
    fd: i32,
    cb: *mut c_void,
    ctx: *mut c_void,
    peer: *mut c_void,
    out_record: *mut *mut Record,
) -> *mut PairError {
    checked(|| {
        if fd < 0 || !cb.is_null() || !ctx.is_null() || !peer.is_null() || out_record.is_null() {
            return None;
        }
        let (mut file, info) = unsafe { host.as_mut() }?.0.take()?;
        let owned = unsafe { BorrowedFd::borrow_raw(fd) }
            .try_clone_to_owned()
            .ok()?;
        let socket = std::net::TcpStream::from(owned);
        socket.set_nonblocking(true).ok()?;
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .ok()?;
        runtime.block_on(async {
            let stream = tokio::net::TcpStream::from_std(socket).ok()?;
            let mut host = PairableHost::new(RpPairingSocket::new_device(stream), info);
            tokio::time::timeout(Duration::from_secs(75), host.accept(&mut file, |_| async {}))
                .await
                .ok()?
                .ok()?;
            Some(())
        })?;
        // The connection client requires a verified long-term peer key.
        file.peer_public_key.as_ref()?;
        file.peer_identifier.as_deref().filter(|id| !id.is_empty())?;
        unsafe { *out_record = Box::into_raw(Box::new(Record(file))) };
        Some(())
    })
}

/// # Safety
/// record must be live and both outputs must be distinct writable pointers.
#[no_mangle]
pub unsafe extern "C" fn rp_pairing_file_to_bytes(
    record: *const Record,
    out_bytes: *mut *mut u8,
    out_len: *mut usize,
) -> *mut PairError {
    checked(|| {
        if out_bytes.is_null() || out_len.is_null() {
            return None;
        }
        let file = &unsafe { record.as_ref() }?.0;
        unsafe { give(file.to_bytes(), out_bytes, out_len) };
        Some(())
    })
}

macro_rules! release {
    ($name:ident, $item:ty) => {
        /// # Safety
        /// The pointer must be null or an exclusively owned output of this module.
        #[no_mangle]
        pub unsafe extern "C" fn $name(value: *mut $item) {
            if !value.is_null() {
                drop(unsafe { Box::from_raw(value) });
            }
        }
    }
}
release!(pairable_host_free, Host);
release!(rp_pairing_file_free, Record);
release!(idevice_error_free, PairError);

/// # Safety
/// An unchanged string returned by this module, exactly once, or null.
#[no_mangle]
pub unsafe extern "C" fn idevice_string_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

/// # Safety
/// The exact, exclusively owned pointer and length returned by this module.
#[no_mangle]
pub unsafe extern "C" fn idevice_data_free(p: *mut u8, len: usize) {
    if p.is_null() {
        return;
    }
    let mut bytes = unsafe { Box::from_raw(slice_from_raw_parts_mut(p, len)) };
    for byte in bytes.iter_mut() {
        unsafe { std::ptr::write_volatile(byte, 0) };
    }
}

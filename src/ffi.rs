#![allow(unsafe_code)]

use core_foundation::array::CFArray;
use core_foundation::base::{CFAllocatorRef, CFType, CFTypeRef, TCFType};
use core_foundation::dictionary::{CFDictionary, CFDictionaryRef};
use core_foundation::number::CFNumber;
use core_foundation::string::{CFString, CFStringRef};
use std::ffi::{c_void, CString};
use std::os::raw::{c_char, c_int, c_uint};

type IoObject = c_uint;

#[link(name = "IOKit", kind = "framework")]
extern "C" {
    fn IOPSCopyPowerSourcesInfo() -> CFTypeRef;
    fn IOPSGetProvidingPowerSourceType(snapshot: CFTypeRef) -> CFStringRef;
    fn IOServiceMatching(name: *const c_char) -> *mut c_void;
    fn IOServiceGetMatchingService(main_port: c_uint, matching: *mut c_void) -> IoObject;
    fn IORegistryEntryCreateCFProperty(
        entry: IoObject,
        key: CFStringRef,
        allocator: CFAllocatorRef,
        options: c_uint,
    ) -> CFTypeRef;
    fn IOObjectRelease(object: IoObject) -> c_int;
    fn IOPMAssertionCreateWithName(
        assertion_type: CFStringRef,
        level: u32,
        name: CFStringRef,
        id: *mut u32,
    ) -> c_int;
    fn IOPMAssertionRelease(id: u32) -> c_int;
    fn IOPMCopyAssertionsByProcess(assertions: *mut CFDictionaryRef) -> c_int;
}

extern "C" {
    fn notify_register_check(name: *const c_char, out_token: *mut c_int) -> u32;
    fn notify_get_state(token: c_int, state: *mut u64) -> u32;
    fn notify_check(token: c_int, check: *mut c_int) -> u32;
}

pub fn notify_register(name: &str) -> Option<c_int> {
    let name = CString::new(name).ok()?;
    let mut token: c_int = 0;
    // SAFETY: `name` is NUL-terminated and `token` is a live c_int for the call to fill.
    let rc = unsafe { notify_register_check(name.as_ptr(), &raw mut token) };
    (rc == 0).then_some(token)
}

pub fn notify_changed(token: c_int) -> bool {
    let mut changed: c_int = 1;
    // SAFETY: `changed` is a live c_int for the call to fill. A bad token only returns an error.
    let rc = unsafe { notify_check(token, &raw mut changed) };
    rc != 0 || changed != 0
}

pub fn notify_state(token: c_int) -> Option<u64> {
    let mut state = 0u64;
    // SAFETY: `state` is a live u64 for the call to fill. A bad token only returns an error.
    let rc = unsafe { notify_get_state(token, &raw mut state) };
    (rc == 0).then_some(state)
}

pub fn providing_power_source() -> Option<String> {
    // SAFETY: takes no arguments and returns a new snapshot or null.
    let raw = unsafe { IOPSCopyPowerSourcesInfo() };
    if raw.is_null() {
        return None;
    }
    // SAFETY: `raw` is non-null and came from a Copy function, so CFType takes its one reference.
    let snapshot = unsafe { CFType::wrap_under_create_rule(raw) };
    // SAFETY: `snapshot` is the live power source blob the call expects.
    let source = unsafe { IOPSGetProvidingPowerSourceType(snapshot.as_CFTypeRef()) };
    if source.is_null() {
        return None;
    }
    // SAFETY: `source` is non-null and owned by `snapshot`, which is alive. Wrapping retains it.
    let source = unsafe { CFString::wrap_under_get_rule(source) };
    Some(source.to_string())
}

pub struct IoService(IoObject);

impl IoService {
    pub fn matching(class: &str) -> Option<Self> {
        let class = CString::new(class).ok()?;
        // SAFETY: `class` is NUL-terminated and outlives the call.
        let matching = unsafe { IOServiceMatching(class.as_ptr()) };
        if matching.is_null() {
            return None;
        }
        // SAFETY: `matching` is the dictionary created above. The call consumes it and it is not used again.
        let service = unsafe { IOServiceGetMatchingService(0, matching) };
        (service != 0).then_some(IoService(service))
    }

    pub fn property(&self, key: &CFString) -> Option<CFType> {
        // SAFETY: this value holds a reference to the service, and `key` is a live CFString.
        let value = unsafe {
            IORegistryEntryCreateCFProperty(self.0, key.as_concrete_TypeRef(), std::ptr::null(), 0)
        };
        if value.is_null() {
            return None;
        }
        // SAFETY: `value` is non-null and came from a Create function, so CFType takes its one reference.
        Some(unsafe { CFType::wrap_under_create_rule(value) })
    }
}

pub fn dictionary_value(holder: &CFType, key: &CFString) -> Option<CFType> {
    let holder = holder.downcast::<CFDictionary>()?;
    let value = *holder.find(key.as_CFTypeRef())?;
    // SAFETY: the registry stores only CF objects, and `holder` keeps this one alive. Wrapping retains it.
    Some(unsafe { CFType::wrap_under_get_rule(value) })
}

impl Drop for IoService {
    fn drop(&mut self) {
        // SAFETY: this value owns one reference to the service, and drop runs once.
        unsafe { IOObjectRelease(self.0) };
    }
}

pub type AssertionsByProcess = CFDictionary<CFNumber, CFArray<CFDictionary<CFString, CFType>>>;

pub fn assertions_by_process() -> Option<AssertionsByProcess> {
    let mut raw: CFDictionaryRef = std::ptr::null();
    // SAFETY: `raw` is a live out-pointer the call fills with a dictionary it creates.
    let rc = unsafe { IOPMCopyAssertionsByProcess(&raw mut raw) };
    if raw.is_null() {
        return None;
    }
    // SAFETY: `raw` is non-null and came from a Copy function, so this takes its one reference.
    // The key and value types are the ones IOPMLib.h documents.
    let all = unsafe { AssertionsByProcess::wrap_under_create_rule(raw) };
    (rc == 0).then_some(all)
}

pub fn assertion_create(kind: &CFString, name: &CFString) -> Result<u32, c_int> {
    let mut id = 0;
    // SAFETY: both strings are live CFStrings and `id` is a live u32 for the new ID.
    let rc = unsafe {
        IOPMAssertionCreateWithName(
            kind.as_concrete_TypeRef(),
            255,
            name.as_concrete_TypeRef(),
            &raw mut id,
        )
    };
    if rc != 0 || id == 0 {
        return Err(rc);
    }
    Ok(id)
}

pub fn assertion_release(id: u32) -> c_int {
    // SAFETY: the ID is a plain integer. An ID this process doesn't hold only returns an error.
    unsafe { IOPMAssertionRelease(id) }
}

pub fn sysctl_string(name: &str) -> Option<String> {
    let value = sysctl(name)?;
    let text = value.split(|b| *b == 0).next()?;
    Some(String::from_utf8_lossy(text).into_owned())
}

pub fn sysctl_is_set(name: &str) -> bool {
    sysctl(name).is_some_and(|value| value.iter().any(|b| *b != 0))
}

fn sysctl(name: &str) -> Option<Vec<u8>> {
    let name = CString::new(name).ok()?;
    let mut buf = [0u8; 256];
    let mut len = buf.len();
    // SAFETY: `name` is NUL-terminated and `len` holds the size of `buf`, which the call won't exceed.
    let rc = unsafe {
        libc::sysctlbyname(
            name.as_ptr(),
            buf.as_mut_ptr().cast(),
            &raw mut len,
            std::ptr::null_mut(),
            0,
        )
    };
    if rc != 0 {
        return None;
    }
    buf.get(..len).map(<[u8]>::to_vec)
}

pub fn process_path(pid: libc::pid_t) -> Option<String> {
    let mut buf = vec![0u8; libc::PROC_PIDPATHINFO_MAXSIZE as usize];
    let cap = u32::try_from(buf.len()).ok()?;
    // SAFETY: `cap` is the length of `buf`, so the path is written within it.
    let len = unsafe { libc::proc_pidpath(pid, buf.as_mut_ptr().cast(), cap) };
    let len = usize::try_from(len).ok().filter(|&n| n > 0)?;
    Some(String::from_utf8_lossy(buf.get(..len)?).into_owned())
}

pub fn restore_default_sigpipe() {
    use nix::sys::signal::{signal, SigHandler, Signal};
    // SAFETY: SIG_DFL installs no handler code, and this runs at startup before other threads.
    let _ = unsafe { signal(Signal::SIGPIPE, SigHandler::SigDfl) };
}

#[cfg(test)]
mod tests {
    use std::path::{Path, PathBuf};

    fn rust_files(dir: &Path, out: &mut Vec<PathBuf>) {
        for entry in std::fs::read_dir(dir).unwrap() {
            let path = entry.unwrap().path();
            if path.is_dir() {
                rust_files(&path, out);
            } else if path.extension().is_some_and(|e| e == "rs") {
                out.push(path);
            }
        }
    }

    #[test]
    fn unsafe_code_is_allowed_only_here() {
        let mut files = Vec::new();
        rust_files(
            &Path::new(env!("CARGO_MANIFEST_DIR")).join("src"),
            &mut files,
        );
        assert!(files.len() > 1);
        for path in files {
            let text = std::fs::read_to_string(&path).unwrap();
            let mentions = text.contains("unsafe_code");
            assert_eq!(mentions, path.ends_with("src/ffi.rs"), "{}", path.display());
        }
    }
}

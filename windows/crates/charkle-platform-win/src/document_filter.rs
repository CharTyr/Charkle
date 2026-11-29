#![allow(unsafe_code)]

use std::os::windows::ffi::OsStrExt;
use std::path::Path;

use windows::core::{IUnknown, Interface, PCWSTR, PWSTR};
use windows::Win32::Storage::IndexServer::{
    IFilter, LoadIFilter, CHUNK_EOW, CHUNK_NO_BREAK, CHUNK_TEXT, FILTER_S_LAST_TEXT,
    IFILTER_INIT_CANON_PARAGRAPHS, IFILTER_INIT_DISABLE_EMBEDDED, STAT_CHUNK,
};
use windows::Win32::System::Com::{
    CoInitializeEx, CoUninitialize, COINIT_APARTMENTTHREADED, COINIT_DISABLE_OLE1DDE,
};

struct ComApartment;

impl Drop for ComApartment {
    fn drop(&mut self) {
        unsafe { CoUninitialize() };
    }
}

pub fn read_legacy_document(path: &Path, limit: usize) -> Option<String> {
    unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE) }
        .ok()
        .ok()?;
    let _apartment = ComApartment;
    let path: Vec<u16> = path.as_os_str().encode_wide().chain([0]).collect();
    let mut raw = std::ptr::null_mut();
    unsafe { LoadIFilter(PCWSTR(path.as_ptr()), None::<&IUnknown>, &mut raw) }.ok()?;
    if raw.is_null() {
        return None;
    }
    let unknown = unsafe { IUnknown::from_raw(raw) };
    let filter: IFilter = unknown.cast().ok()?;
    let flags = (IFILTER_INIT_CANON_PARAGRAPHS.0 | IFILTER_INIT_DISABLE_EMBEDDED.0) as u32;
    let mut returned_flags = 0;
    if unsafe { filter.Init(flags, &[], &mut returned_flags) } < 0 {
        return None;
    }

    let mut output = Vec::new();
    let mut buffer = [0u16; 4096];
    for _ in 0..8192 {
        let mut chunk = STAT_CHUNK::default();
        if unsafe { filter.GetChunk(&mut chunk) } < 0 || output.len() >= limit {
            break;
        }
        if chunk.flags.0 & CHUNK_TEXT.0 == 0 {
            continue;
        }
        if !output.is_empty() && chunk.breakType != CHUNK_NO_BREAK {
            output.push(if chunk.breakType == CHUNK_EOW {
                b' ' as u16
            } else {
                b'\n' as u16
            });
        }
        while output.len() < limit {
            let mut size = buffer.len().min(limit - output.len()) as u32;
            let status = unsafe { filter.GetText(&mut size, PWSTR(buffer.as_mut_ptr())) };
            if status < 0 || size == 0 || size as usize > buffer.len() {
                break;
            }
            output.extend_from_slice(&buffer[..size as usize]);
            if status == FILTER_S_LAST_TEXT.0 {
                break;
            }
        }
    }
    let text = String::from_utf16_lossy(&output)
        .replace('\0', "")
        .replace('\u{0001}', " ");
    let text: String = text
        .char_indices()
        .take_while(|(index, ch)| index + ch.len_utf8() <= limit)
        .map(|(_, ch)| ch)
        .collect();
    let text = text.trim();
    (!text.is_empty()).then(|| text.to_owned())
}

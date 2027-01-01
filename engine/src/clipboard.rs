//! NSPasteboard 系统剪贴板集成：支持预编译忽略规则、多类型内容读取与回写。

use crate::config::Config;
use crate::model::{Item, ItemKind, NewItem};
use objc2::rc::Retained;
use objc2::runtime::ProtocolObject;
use objc2::AllocAnyThread;
use objc2_app_kit::{
    NSBitmapImageFileType, NSBitmapImageRep, NSCompositingOperation, NSDeviceRGBColorSpace,
    NSGraphicsContext, NSImageInterpolation, NSPasteboard, NSPasteboardTypeFileURL,
    NSPasteboardTypeHTML, NSPasteboardTypePNG, NSPasteboardTypeRTF, NSPasteboardTypeString,
    NSPasteboardTypeTIFF, NSPasteboardTypeURL, NSPasteboardWriting, NSWorkspace,
};
use objc2_foundation::{NSArray, NSData, NSDictionary, NSPoint, NSRect, NSSize, NSString, NSURL};
use regex::{Regex, RegexBuilder};
use std::collections::HashSet;

#[derive(Debug, Clone, Default)]
pub struct AppInfo {
    pub name: Option<String>,
    pub bundle_id: Option<String>,
}

/// 预编译的忽略规则缓存，仅在配置加载或更新时构建一次，消除轮询时的正则重编译开销。
pub struct CompiledRules {
    ignored_types: HashSet<String>,
    ignored_apps: HashSet<String>,
    ignore_all_except_listed: bool,
    ignored_regexps: Vec<Regex>,
}

impl CompiledRules {
    pub fn from_config(config: &Config) -> Self {
        let ignored_types = config.ignored_pasteboard_types.iter().cloned().collect();
        let ignored_apps = config.ignored_apps.iter().cloned().collect();
        let ignored_regexps = config
            .ignored_regexps
            .iter()
            .filter_map(|pattern| {
                RegexBuilder::new(pattern)
                    .case_insensitive(true)
                    .size_limit(1 << 20)
                    .build()
                    .ok()
            })
            .collect();
        Self {
            ignored_types,
            ignored_apps,
            ignore_all_except_listed: config.ignore_all_apps_except_listed,
            ignored_regexps,
        }
    }

    pub fn is_ignored_type(&self, pb_types: &[String]) -> bool {
        pb_types.iter().any(|t| self.ignored_types.contains(t))
    }

    pub fn is_ignored_app(&self, info: &AppInfo) -> bool {
        let Some(bundle) = info.bundle_id.as_deref() else {
            return self.ignore_all_except_listed;
        };
        let listed = self.ignored_apps.contains(bundle);
        if self.ignore_all_except_listed {
            !listed
        } else {
            listed
        }
    }

    pub fn matches_ignored_regex(&self, text: &str) -> bool {
        self.ignored_regexps.iter().any(|re| re.is_match(text))
    }
}

pub fn frontmost_app_info() -> AppInfo {
    let ws = NSWorkspace::sharedWorkspace();
    match ws.frontmostApplication() {
        Some(app) => AppInfo {
            name: app.localizedName().map(|s| s.to_string()),
            bundle_id: app.bundleIdentifier().map(|s| s.to_string()),
        },
        None => AppInfo::default(),
    }
}

fn clipboard() -> Retained<NSPasteboard> {
    match std::env::var("PASTEY_TEST_PASTEBOARD") {
        Ok(name) if !name.is_empty() => {
            NSPasteboard::pasteboardWithName(&NSString::from_str(&name))
        }
        _ => NSPasteboard::generalPasteboard(),
    }
}

pub fn pasteboard_change_count() -> isize {
    clipboard().changeCount()
}

#[cfg(test)]
fn is_ignored_type(pb_types: &[String], ignored: &[String]) -> bool {
    pb_types.iter().any(|t| ignored.iter().any(|ig| ig == t))
}

#[cfg(test)]
fn is_ignored_app(info: &AppInfo, config: &Config) -> bool {
    CompiledRules::from_config(config).is_ignored_app(info)
}

#[cfg(test)]
fn matches_ignored_regex(text: &str, config: &Config) -> bool {
    CompiledRules::from_config(config).matches_ignored_regex(text)
}

/// 将任意图像字节（如 TIFF / JPEG）统一转为 PNG 并返回像素宽高。
fn png_from_image_data(data: &[u8]) -> Option<(Vec<u8>, u32, u32)> {
    let nsdata = NSData::with_bytes(data);
    let rep = NSBitmapImageRep::imageRepWithData(&nsdata)?;
    let width = rep.pixelsWide().max(0) as u32;
    let height = rep.pixelsHigh().max(0) as u32;
    let props: Retained<NSDictionary<NSString, objc2::runtime::AnyObject>> = NSDictionary::new();
    let png =
        unsafe { rep.representationUsingType_properties(NSBitmapImageFileType::PNG, &props) }?;
    Some((png.to_vec(), width, height))
}

fn png_dimensions(png: &[u8]) -> Option<(u32, u32)> {
    let nsdata = NSData::with_bytes(png);
    let rep = NSBitmapImageRep::imageRepWithData(&nsdata)?;
    Some((
        rep.pixelsWide().max(0) as u32,
        rep.pixelsHigh().max(0) as u32,
    ))
}

fn tiff_from_png(png: &[u8]) -> Option<Vec<u8>> {
    let nsdata = NSData::with_bytes(png);
    let rep = NSBitmapImageRep::imageRepWithData(&nsdata)?;
    let props: Retained<NSDictionary<NSString, objc2::runtime::AnyObject>> = NSDictionary::new();
    let tiff =
        unsafe { rep.representationUsingType_properties(NSBitmapImageFileType::TIFF, &props) }?;
    Some(tiff.to_vec())
}

/// 按最长边 `max_px` 生成轻量缩略图 PNG；若原图本身足够小则直接返回 `None` 以便复用原图字节。
pub fn thumbnail_png_from_png(png: &[u8], max_px: u32) -> Option<Vec<u8>> {
    if max_px == 0 {
        return None;
    }
    let nsdata = NSData::with_bytes(png);
    let src_rep = NSBitmapImageRep::imageRepWithData(&nsdata)?;
    let src_w = src_rep.pixelsWide().max(0) as u32;
    let src_h = src_rep.pixelsHigh().max(0) as u32;
    if src_w == 0 || src_h == 0 || (src_w <= max_px && src_h <= max_px) {
        return None;
    }

    let scale = (max_px as f64) / (src_w.max(src_h) as f64);
    let dst_w = ((src_w as f64 * scale).round() as isize).max(1);
    let dst_h = ((src_h as f64 * scale).round() as isize).max(1);

    let dst_rep = unsafe {
        NSBitmapImageRep::initWithBitmapDataPlanes_pixelsWide_pixelsHigh_bitsPerSample_samplesPerPixel_hasAlpha_isPlanar_colorSpaceName_bytesPerRow_bitsPerPixel(
            NSBitmapImageRep::alloc(),
            std::ptr::null_mut(),
            dst_w,
            dst_h,
            8,
            4,
            true,
            false,
            NSDeviceRGBColorSpace,
            0,
            0,
        )
    }?;

    let ctx = NSGraphicsContext::graphicsContextWithBitmapImageRep(&dst_rep)?;
    NSGraphicsContext::saveGraphicsState_class();
    NSGraphicsContext::setCurrentContext(Some(&ctx));
    ctx.setImageInterpolation(NSImageInterpolation::High);

    let dst_rect = NSRect::new(
        NSPoint::new(0.0, 0.0),
        NSSize::new(dst_w as f64, dst_h as f64),
    );
    let _ = unsafe {
        src_rep.drawInRect_fromRect_operation_fraction_respectFlipped_hints(
            dst_rect,
            NSRect::ZERO,
            NSCompositingOperation::Copy,
            1.0,
            false,
            None,
        )
    };
    ctx.flushGraphics();
    NSGraphicsContext::restoreGraphicsState_class();

    let props: Retained<NSDictionary<NSString, objc2::runtime::AnyObject>> = NSDictionary::new();
    let out =
        unsafe { dst_rep.representationUsingType_properties(NSBitmapImageFileType::PNG, &props) }?;
    Some(out.to_vec())
}

fn read_file_paths(pb: &NSPasteboard) -> Vec<String> {
    let mut paths = Vec::new();
    if let Some(items) = pb.pasteboardItems() {
        for item in items.to_vec() {
            let Some(s) = item.stringForType(unsafe { NSPasteboardTypeFileURL }) else {
                continue;
            };
            if let Some(url) = NSURL::URLWithString(&s) {
                if url.isFileURL() {
                    if let Some(path) = url.path() {
                        paths.push(path.to_string());
                    }
                }
            }
        }
    }
    paths
}

fn read_image(pb: &NSPasteboard) -> Option<(Vec<u8>, u32, u32)> {
    if let Some(data) = pb.dataForType(unsafe { NSPasteboardTypePNG }) {
        let bytes = data.to_vec();
        let (w, h) = png_dimensions(&bytes).unwrap_or((0, 0));
        return Some((bytes, w, h));
    }
    let jpeg = NSString::from_str("public.jpeg");
    for ty in [unsafe { NSPasteboardTypeTIFF }, &jpeg] {
        if let Some(data) = pb.dataForType(ty) {
            let bytes = data.to_vec();
            if let Some((png, w, h)) = png_from_image_data(&bytes) {
                return Some((png, w, h));
            }
        }
    }
    None
}

/// 在 `changeCount` 变化后读取系统剪贴板快照，命中忽略规则或为空时返回 `None`。
pub fn read_clipboard(
    config: &Config,
    rules: &CompiledRules,
    screenshot_pending: bool,
) -> Option<NewItem> {
    let pb = clipboard();
    let pb_types: Vec<String> = pb
        .types()
        .map(|types| types.to_vec().iter().map(|t| t.to_string()).collect())
        .unwrap_or_default();
    if pb_types.is_empty() {
        return None;
    }

    let source = if screenshot_pending {
        AppInfo {
            name: Some("Screenshot".into()),
            bundle_id: Some("dev.pastey.Pastey".into()),
        }
    } else {
        frontmost_app_info()
    };
    if let Some(bundle) = source.bundle_id.as_deref() {
        if bundle == "dev.pastey.Pastey" && !screenshot_pending {
            // 自身前端发起的剪贴板回写已单独追踪，无需重复采集。
            return None;
        }
    }

    if !screenshot_pending && rules.is_ignored_type(&pb_types) {
        return None;
    }
    if !screenshot_pending && rules.is_ignored_app(&source) {
        return None;
    }

    let mut item = NewItem {
        is_screenshot: screenshot_pending,
        source_app: source.name.clone(),
        source_bundle_id: source.bundle_id.clone(),
        ..Default::default()
    };

    let file_paths = read_file_paths(&pb);
    let text = pb
        .stringForType(unsafe { NSPasteboardTypeString })
        .or_else(|| pb.stringForType(unsafe { NSPasteboardTypeURL }))
        .map(|s| s.to_string());

    let text_nonempty = text.as_deref().map(|t| !t.is_empty()).unwrap_or(false);
    let files_ok = config.save_files && !file_paths.is_empty();
    let image = if config.save_images || screenshot_pending {
        read_image(&pb)
    } else {
        None
    };

    if files_ok {
        item.kind = Some(ItemKind::Files);
        item.file_paths = file_paths;
        if config.save_text && text_nonempty {
            item.text = text;
        }
    } else if let Some((png, w, h)) = image {
        item.kind = Some(ItemKind::Image);
        item.image_png = Some(png);
        item.image_width = w;
        item.image_height = h;
        if config.save_text && text_nonempty {
            item.text = text;
        }
    } else if config.save_text && text_nonempty {
        item.kind = Some(ItemKind::Text);
        let text = text.unwrap();
        if config.save_text {
            if let Some(rtf) = pb.dataForType(unsafe { NSPasteboardTypeRTF }) {
                item.rtf = Some(rtf.to_vec());
            }
            if let Some(html) = pb.dataForType(unsafe { NSPasteboardTypeHTML }) {
                item.html = Some(html.to_vec());
            }
        }
        item.text = Some(text);
    } else {
        return None;
    }

    if item.is_empty() {
        return None;
    }

    if !screenshot_pending && !config.ignored_regexps.is_empty() {
        let mut haystack = item.text.clone().unwrap_or_default();
        haystack.push('\n');
        haystack.push_str(&item.file_paths.join("\n"));
        if rules.matches_ignored_regex(&haystack) {
            return None;
        }
    }

    Some(item)
}

fn write_text_types(pb: &NSPasteboard, item: &Item, plain: bool) -> bool {
    let Some(text) = item.text.as_deref() else {
        return false;
    };
    let mut ok = pb.setString_forType(&NSString::from_str(text), unsafe { NSPasteboardTypeString });
    if !plain {
        if let Some(rtf) = &item.rtf {
            let data = NSData::with_bytes(rtf);
            ok |= pb.setData_forType(Some(&data), unsafe { NSPasteboardTypeRTF });
        }
        if let Some(html) = &item.html {
            let data = NSData::with_bytes(html);
            ok |= pb.setData_forType(Some(&data), unsafe { NSPasteboardTypeHTML });
        }
    }
    ok
}

fn write_image_types(pb: &NSPasteboard, item: &Item) -> bool {
    let Some(png) = &item.image_png else {
        return false;
    };
    let mut ok = false;
    let data = NSData::with_bytes(png);
    ok |= pb.setData_forType(Some(&data), unsafe { NSPasteboardTypePNG });
    if let Some(tiff) = tiff_from_png(png) {
        let tiff_data = NSData::with_bytes(&tiff);
        ok |= pb.setData_forType(Some(&tiff_data), unsafe { NSPasteboardTypeTIFF });
    }
    if !ok {
        // Fall back to a plain string if the image failed to re-encode.
        if let Some(text) = &item.text {
            ok |=
                pb.setString_forType(&NSString::from_str(text), unsafe { NSPasteboardTypeString });
        }
    }
    ok
}

fn write_file_urls(pb: &NSPasteboard, item: &Item) -> bool {
    if item.file_paths.is_empty() {
        return false;
    }
    let urls: Vec<Retained<NSURL>> = item
        .file_paths
        .iter()
        .map(|p| NSURL::fileURLWithPath(&NSString::from_str(p)))
        .collect();
    let writers: Vec<&ProtocolObject<dyn NSPasteboardWriting>> = urls
        .iter()
        .map(|u| ProtocolObject::from_ref(&**u))
        .collect();
    let array = NSArray::from_slice(&writers);
    pb.writeObjects(&array)
}

/// Write a history item back to the system clipboard. When `plain` is true
/// only plain text is written for text items ("paste without formatting").
/// Returns the pasteboard change count after writing.
pub fn write_item(item: &Item, plain: bool) -> isize {
    let pb = clipboard();
    pb.clearContents();
    let outcome = match item.kind {
        ItemKind::Text => write_text_types(&pb, item, plain),
        ItemKind::Image => {
            let ok = write_image_types(&pb, item);
            if ok && !plain && item.text.is_some() {
                // Keep the text representation alongside the image, as Maccy
                // stores multiple pasteboard types per item.
                let _ = write_text_types(&pb, item, false);
            }
            ok
        }
        ItemKind::Files => {
            // Finder and other drop targets expect file URLs as pasteboard
            // items; do not add a stray string item alongside them.
            write_file_urls(&pb, item)
        }
    };
    if !outcome {
        // Best-effort fallback so selecting an item never leaves the clipboard empty.
        if let Some(text) = &item.text {
            pb.setString_forType(&NSString::from_str(text), unsafe { NSPasteboardTypeString });
        }
    }
    pb.changeCount()
}

pub fn clear_system_clipboard() {
    let pb = clipboard();
    pb.clearContents();
}

/// Plain-text snapshot of the general pasteboard (used by tests/tools).
#[allow(dead_code)]
pub fn clipboard_plain_text() -> Option<String> {
    clipboard()
        .stringForType(unsafe { NSPasteboardTypeString })
        .map(|s| s.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use objc2::AllocAnyThread;

    fn cfg() -> Config {
        Config::default()
    }

    #[test]
    fn ignored_types() {
        let c = cfg();
        assert!(is_ignored_type(
            &[
                "public.utf8-plain-text".into(),
                "org.nspasteboard.ConcealedType".into()
            ],
            &c.ignored_pasteboard_types
        ));
        assert!(!is_ignored_type(
            &["public.utf8-plain-text".into()],
            &c.ignored_pasteboard_types
        ));
    }

    #[test]
    fn ignored_apps_modes() {
        let mut c = cfg();
        c.ignored_apps = vec!["com.example.secret".into()];
        let app = AppInfo {
            name: Some("Secret".into()),
            bundle_id: Some("com.example.secret".into()),
        };
        let other = AppInfo {
            name: Some("Other".into()),
            bundle_id: Some("com.example.other".into()),
        };
        assert!(is_ignored_app(&app, &c));
        assert!(!is_ignored_app(&other, &c));
        c.ignore_all_apps_except_listed = true;
        assert!(!is_ignored_app(&app, &c));
        assert!(is_ignored_app(&other, &c));
    }

    #[test]
    fn ignored_regexps() {
        let mut c = cfg();
        c.ignored_regexps = vec![r"^SECRET-\d+".into()];
        assert!(matches_ignored_regex("secret-42 token", &c));
        assert!(!matches_ignored_regex("hello world", &c));
        c.ignored_regexps = vec!["(unclosed".into()];
        assert!(!matches_ignored_regex("anything", &c));
    }

    #[test]
    fn png_roundtrip_conversion_with_appkit() {
        // Build a tiny bitmap in memory, encode to PNG, then confirm our
        // dimension reader and TIFF conversion both work on the result.
        use objc2_app_kit::NSBitmapImageRep;
        let rep = unsafe {
            NSBitmapImageRep::initWithBitmapDataPlanes_pixelsWide_pixelsHigh_bitsPerSample_samplesPerPixel_hasAlpha_isPlanar_colorSpaceName_bytesPerRow_bitsPerPixel(
                NSBitmapImageRep::alloc(),
                std::ptr::null_mut(),
                3,
                2,
                8,
                4,
                true,
                false,
                objc2_app_kit::NSDeviceRGBColorSpace,
                0,
                0,
            )
        }
        .expect("bitmap rep");
        let props: Retained<NSDictionary<NSString, objc2::runtime::AnyObject>> =
            NSDictionary::new();
        let png =
            unsafe { rep.representationUsingType_properties(NSBitmapImageFileType::PNG, &props) }
                .expect("png encode");
        let bytes = png.to_vec();
        assert_eq!(png_dimensions(&bytes), Some((3, 2)));
        assert!(tiff_from_png(&bytes).is_some());
    }

    #[test]
    fn thumbnail_downscales_large_png() {
        use objc2_app_kit::NSBitmapImageRep;
        let rep = unsafe {
            NSBitmapImageRep::initWithBitmapDataPlanes_pixelsWide_pixelsHigh_bitsPerSample_samplesPerPixel_hasAlpha_isPlanar_colorSpaceName_bytesPerRow_bitsPerPixel(
                NSBitmapImageRep::alloc(),
                std::ptr::null_mut(),
                400,
                200,
                8,
                4,
                true,
                false,
                objc2_app_kit::NSDeviceRGBColorSpace,
                0,
                0,
            )
        }
        .expect("bitmap rep");
        let props: Retained<NSDictionary<NSString, objc2::runtime::AnyObject>> =
            NSDictionary::new();
        let png =
            unsafe { rep.representationUsingType_properties(NSBitmapImageFileType::PNG, &props) }
                .expect("png encode");
        let bytes = png.to_vec();
        let thumb = thumbnail_png_from_png(&bytes, 64).expect("thumbnail generated");
        assert_eq!(png_dimensions(&thumb), Some((64, 32)));
        // 小于 max_px 时返回 None 以直接复用原图字节。
        assert!(thumbnail_png_from_png(&thumb, 64).is_none());
    }
}

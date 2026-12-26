use purust_core::{PurustExceptionError, Value};
use std::sync::Arc;

pub fn Pypurs_Build_FileEmission_isMissingFile(err: Value) -> bool {
    let msg = if let Value::Class(ref payload) = *err.resolve() {
        if let Some(e) = payload.downcast_ref::<Arc<PurustExceptionError>>() {
            e.message.clone()
        } else if let Some(e) = payload.downcast_ref::<PurustExceptionError>() {
            e.message.clone()
        } else {
            String::new()
        }
    } else {
        String::new()
    };
    msg.contains("ENOENT")
        || msg.contains("No such file or directory")
        || msg.contains("no such file or directory")
}

pub fn Pypurs_Build_FileEmission_mkdirAndWriteIfChanged(
    dir: purust_core::PursString,
    file_path: purust_core::PursString,
    contents: purust_core::PursString,
) -> Value {
    Value::Func1(purust_core::Func1::Shared(Arc::new(move |_| {
        let dir_s = purust_core::purust_string_to_utf8_cow(dir.as_str());
        let path_s = purust_core::purust_string_to_utf8_cow(file_path.as_str());
        let body_s = purust_core::purust_string_to_utf8_cow(contents.as_str());
        let next = body_s.as_bytes();
        match std::fs::metadata(path_s.as_ref()) {
            Ok(meta) => {
                if meta.is_file() && meta.len() == next.len() as u64 {
                    if let Ok(prev) = std::fs::read(path_s.as_ref()) {
                        if prev == next {
                            return Value::Unit;
                        }
                    }
                }
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                std::fs::create_dir_all(dir_s.as_ref()).expect("mkdirAll failed");
            }
            Err(e) => panic!("{e}"),
        }
        if let Err(e) = std::fs::write(path_s.as_ref(), next) {
            if e.kind() == std::io::ErrorKind::NotFound {
                std::fs::create_dir_all(dir_s.as_ref()).expect("mkdirAll failed");
                std::fs::write(path_s.as_ref(), next).expect("writeFile failed");
            } else {
                panic!("writeFile failed: {e}");
            }
        }
        invalidate_pycache(path_s.as_ref());
        Value::Unit
    })))
}

fn invalidate_pycache(file_path: &str) {
    let p = std::path::Path::new(file_path);
    if p.extension().and_then(|e| e.to_str()) != Some("py") {
        return;
    }
    let (Some(parent), Some(stem)) = (p.parent(), p.file_stem().and_then(|s| s.to_str())) else {
        return;
    };
    let pycache_dir = parent.join("__pycache__");
    let Ok(entries) = std::fs::read_dir(&pycache_dir) else {
        return;
    };
    let prefix = format!("{stem}.");
    for entry in entries.flatten() {
        let name = entry.file_name();
        if let Some(s) = name.to_str() {
            if s.starts_with(&prefix) && s.ends_with(".pyc") {
                let _ = std::fs::remove_file(entry.path());
            }
        }
    }
}

use std::path::Path;

#[derive(Clone)]
pub struct FfiReadResult {
    pub found: bool,
    pub source: String,
    pub error: String,
}

pub fn readFirstExistingPyImpl(candidates: &[String]) -> FfiReadResult {
    for file_path in candidates {
        if file_path.is_empty() {
            continue;
        }
        let p = Path::new(file_path);
        if p.is_file() {
            match std::fs::read_to_string(p) {
                Ok(source) => {
                    return FfiReadResult {
                        found: true,
                        source,
                        error: String::new(),
                    };
                }
                Err(e) => {
                    return FfiReadResult {
                        found: false,
                        source: String::new(),
                        error: e.to_string(),
                    };
                }
            }
        }
    }
    FfiReadResult {
        found: false,
        source: String::new(),
        error: String::new(),
    }
}

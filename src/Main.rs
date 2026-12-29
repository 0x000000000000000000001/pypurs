pub fn cliArgs() -> Vec<String> {
    std::env::args().skip(1).collect()
}

pub fn exitFailure() {
    use std::io::Write as _;
    let _ = std::io::stdout().flush();
    let _ = std::io::stderr().flush();
    std::process::exit(1);
}

pub fn exitSuccess() {
    use std::io::Write as _;
    let _ = std::io::stdout().flush();
    let _ = std::io::stderr().flush();
    std::process::exit(0);
}

pub fn noPurlogEnv() -> bool {
    match std::env::var("PYPURS_NO_PURLOG") {
        Ok(v) => {
            let t = v.trim();
            t == "1" || t.eq_ignore_ascii_case("true")
        }
        Err(_) => false,
    }
}

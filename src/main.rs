mod cli;
mod daemon;
mod ffi;
mod files;
mod logging;
mod macos;
mod state;

fn main() {
    std::process::exit(cli::run());
}

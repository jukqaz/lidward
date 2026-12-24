mod apps;
mod cli;
mod conditions;
mod daemon;
mod ffi;
mod files;
mod guard;
mod install;
mod logging;
mod macos;
mod sense;
mod sim;
mod state;

fn main() {
    std::process::exit(cli::run());
}

mod apps;
mod cli;
mod conditions;
#[deny(clippy::print_stderr)]
mod daemon;
mod ffi;
mod files;
#[deny(clippy::print_stderr)]
mod guard;
mod install;
#[deny(clippy::print_stderr)]
mod logging;
mod macos;
mod sense;
mod sim;
mod state;

fn main() {
    std::process::exit(cli::run());
}

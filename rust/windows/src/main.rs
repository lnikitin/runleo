// Without this Windows would open a console. The connector gets its input and output from the program that starts it.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    asterleo_app::run(&args);
}

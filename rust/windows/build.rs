fn main() {
    // The tests look for buttons by their names.
    let debug = std::env::var("PROFILE").is_ok_and(|p| p == "debug");
    let config = slint_build::CompilerConfiguration::new().with_style("fluent".into()).with_debug_info(debug);
    slint_build::compile_with_config("ui/main.slint", config).unwrap();
    println!("cargo::rerun-if-env-changed=RUNLEO_SERVER");
}

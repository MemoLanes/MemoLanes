fn main() {
    let inputs = ["journey", "archive", "raw_data"].map(|name| format!("src/protos/{name}.proto"));
    for input in &inputs {
        println!("cargo:rerun-if-changed={input}");
    }
    protobuf_codegen::Codegen::new()
        .pure()
        .cargo_out_dir("protos")
        .include("src/protos")
        .inputs(inputs)
        .run_from_script();
}

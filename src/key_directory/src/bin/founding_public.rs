use std::io::{self, Read};
fn main() {
    let result = (|| -> anyhow::Result<serde_json::Value> {
        let mut input = String::new();
        io::stdin()
            .take(512 * 1024 + 1)
            .read_to_string(&mut input)?;
        securemesh_key_directory::server_founding::inspect(&input)
    })();
    match result {
        Ok(value) => println!("{value}"),
        Err(_) => {
            eprintln!("PUBLIC_FOUNDING_REJECTED");
            std::process::exit(1)
        }
    }
}

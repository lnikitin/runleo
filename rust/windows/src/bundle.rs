//! The file that adds the connector to Claude: an MCP Bundle, which is a zip archive with a description of a local server.
//! It only points to this program, so the connector is always as new as the program.

use serde_json::json;

pub fn bundle(program: &str) -> Vec<u8> {
    let manifest = json!({
        "manifest_version": "0.3",
        "name": "asterleo",
        "display_name": "Asterleo",
        "version": env!("CARGO_PKG_VERSION"),
        "description": "Reads, adds and changes your tasks in Asterleo on this computer.",
        "author": {"name": "lnikitin", "url": "https://github.com/lnikitin/runleo"},
        "homepage": "https://github.com/lnikitin/runleo",
        "license": "GPL-3.0-only",
        "icon": "icon.png",
        "server": {
            "type": "binary",
            "entry_point": "Asterleo.cmd",
            "mcp_config": {"command": program, "args": ["--mcp"]},
        },
        "tools_generated": true,
        "compatibility": {"platforms": ["win32"]},
    });
    let start = format!("@\"{}\" --mcp\r\n", program.replace('%', "%%"));
    zip(&[("manifest.json", manifest.to_string().as_bytes()), ("Asterleo.cmd", start.as_bytes()), ("icon.png", include_bytes!("../ui/icon.png"))])
}

fn crc(data: &[u8]) -> u32 {
    !data.iter().fold(!0, |crc, byte| (0..8).fold(crc ^ u32::from(*byte), |c, _| if c & 1 == 1 { c >> 1 ^ 0xEDB8_8320 } else { c >> 1 }))
}

/// An archive without compression
fn zip(files: &[(&str, &[u8])]) -> Vec<u8> {
    let (mut out, mut list) = (Vec::new(), Vec::new());
    for (name, data) in files {
        let mut about = Vec::new();
        about.extend([20u16, 0x800, 0, 0, 0x21].iter().flat_map(|x| x.to_le_bytes())); // version, UTF-8, stored, 1980-01-01
        about.extend([crc(data), data.len() as u32, data.len() as u32].iter().flat_map(|x| x.to_le_bytes()));
        about.extend([name.len() as u16, 0].iter().flat_map(|x| x.to_le_bytes()));
        list.extend(b"PK\x01\x02\x14\x00");
        list.extend(&about);
        list.extend([0u8; 10]);
        list.extend((out.len() as u32).to_le_bytes());
        list.extend(name.as_bytes());
        out.extend(b"PK\x03\x04");
        out.extend(&about);
        out.extend(name.as_bytes());
        out.extend(*data);
    }
    let start = out.len() as u32;
    out.extend(&list);
    out.extend(b"PK\x05\x06\0\0\0\0");
    out.extend([files.len() as u16; 2].iter().flat_map(|x| x.to_le_bytes()));
    out.extend([list.len() as u32, start].iter().flat_map(|x| x.to_le_bytes()));
    out.extend([0; 2]);
    out
}

#[cfg(test)]
mod tests {
    #[test]
    fn makes_an_archive() {
        assert_eq!(super::crc(b"123456789"), 0xCBF4_3926);
        let file = std::env::temp_dir().join("asterleo-bundle.mcpb");
        std::fs::write(&file, super::bundle(r"C:\Users\Лев\Asterleo.exe")).unwrap();
        let Ok(out) = std::process::Command::new("python3").args(["-c", "import sys,zipfile,json; z=zipfile.ZipFile(sys.argv[1]); assert z.testzip() is None; print(json.loads(z.read('manifest.json'))['server']['mcp_config']['command'], z.namelist())"]).arg(&file).env("PYTHONIOENCODING", "utf-8").output() else { return };
        assert_eq!(String::from_utf8_lossy(&out.stdout).trim(), r"C:\Users\Лев\Asterleo.exe ['manifest.json', 'Asterleo.cmd', 'icon.png']", "{}", String::from_utf8_lossy(&out.stderr));
    }
}

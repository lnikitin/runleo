//! Settings from the environment, see .env.example.

use crate::pages::Pages;
use crate::sso::{self, Provider};
use crate::{files, sync};
use std::net::IpAddr;
use std::path::PathBuf;

pub struct Config {
    pub db: PathBuf,
    /// The folder for the files of tasks
    pub files: PathBuf,
    pub listen: String,
    /// The user that is created on the first start
    pub user: String,
    pub password: String,
    /// Address of this server, without a slash at the end; empty if nobody has told
    pub public_url: String,
    /// Address of the web version, with a slash at the end: another site, or this server itself if it has the files
    pub web_url: String,
    /// The folder that web/build.ts makes. The Docker image has it.
    pub web_files: Option<PathBuf>,
    /// Domains and addresses that may sign in with Google, Microsoft or Apple; * is everybody
    pub allowed: Vec<String>,
    pub providers: Vec<Provider>,
    pub apple: Option<sso::AppleKey>,
    pub todo_import: Option<(String, String)>,
    pub pages: Option<Pages>,
    pub backups: usize,
    /// Where the server is now, if this is not it any more: an address, or what server/tools/sign.py has signed
    pub moved: String,
    /// The last day of a version of the protocol
    pub ends: Vec<(i64, String)>,
    pub proxies: Proxies,
    pub limits: Limits,
    /// ASTERLEO_TEST changes the limits and the addresses of Google, Microsoft and Apple.
    pub testing: bool,
}

/// Everything here has a value that suits everybody, except the two that .env.example names.
#[derive(Clone, Debug)]
pub struct Limits {
    pub sync: sync::Limits,
    pub files: files::Limits,
    /// Of one user; the one that has been silent for longest is signed out
    pub devices: i64,
    /// Open live connections of one user
    pub connections: usize,
    /// Marks of old states of one user; a device that has missed more changes than this reads everything again
    pub heads: i64,
    /// Requests of one user in a minute; every edit is sent at once and fetched by the other devices
    pub requests: u32,
}

impl Default for Limits {
    fn default() -> Self {
        Limits { sync: sync::Limits::default(), files: files::Limits::default(), devices: 100, connections: 100, heads: 50_000, requests: 600 }
    }
}

impl Config {
    /// Fails with a clear message instead of failing at the first sign-in.
    pub fn new(get: impl Fn(&str) -> Option<String>) -> Result<Config, String> {
        let env = |name: &str| get(name).unwrap_or_default().trim().to_owned();
        let number = |name: &str, usual: i64| match env(name).as_str() {
            "" => Ok(usual),
            x => x.parse::<i64>().ok().filter(|n| *n >= 0).ok_or(format!("{name} is not a number")),
        };
        let mut limits = Limits::default();
        limits.sync.items = number("ASTERLEO_MAX_ITEMS", limits.sync.items)?;
        limits.sync.bytes = number("ASTERLEO_MAX_MB", limits.sync.bytes / 1_000_000)?.saturating_mul(1_000_000);
        limits.files.user = number("ASTERLEO_MAX_FILES_MB", limits.files.user >> 20)?.saturating_mul(1 << 20);
        limits.files.file = number("ASTERLEO_MAX_FILE_MB", limits.files.file >> 20)?.saturating_mul(1 << 20);
        let test = env("ASTERLEO_TEST");
        for (name, value) in test.split_whitespace().filter_map(|x| x.split_once('=')).filter(|(n, _)| *n != "sign_in") {
            let n: i64 = value.parse().map_err(|_| format!("ASTERLEO_TEST: {name}"))?;
            match name {
                "data" => limits.sync.data = n as usize,
                "bytes" => limits.sync.bytes = n,
                "page" => limits.sync.page = n as usize,
                "devices" => limits.devices = n,
                "connections" => limits.connections = n as usize,
                "heads" => limits.heads = n,
                "requests" => limits.requests = n as u32,
                "files" => limits.files.user = n,
                "keep" => limits.files.keep = n,
                _ => return Err(format!("ASTERLEO_TEST: {name}")),
            }
        }

        let slash = |x: String| x.trim_end_matches('/').to_owned();
        let public_url = match (slash(env("ASTERLEO_PUBLIC_URL")), env("ASTERLEO_DOMAIN")) {
            (url, _) if !url.is_empty() => url,
            (_, domain) if !domain.is_empty() => format!("https://{domain}"),
            _ => String::new(),
        };
        let web_files = match env("ASTERLEO_WEB_FILES").as_str() {
            "" => std::env::current_exe().ok().and_then(|p| Some(p.parent()?.join("web"))),
            x => Some(PathBuf::from(x)),
        }
        .filter(|f| f.join("index.html").is_file());
        let web_url = match slash(env("ASTERLEO_WEB_URL")) {
            url if !url.is_empty() => format!("{url}/"),
            _ if !public_url.is_empty() && web_files.is_some() => format!("{public_url}/app/"),
            _ => String::new(),
        };
        let backups = number("ASTERLEO_BACKUPS", 7)? as usize;
        let moved = env("ASTERLEO_MOVED");
        if !moved.is_empty() && !moved.starts_with("http://") && !moved.starts_with("https://") && !(moved.contains('.') && moved.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))) {
            return Err("ASTERLEO_MOVED is neither an address with https:// nor the line that sign.py has made".into());
        }
        let mut ends = Vec::new();
        for x in env("ASTERLEO_PROTOCOL_ENDS").split(',').map(str::trim).filter(|x| !x.is_empty()) {
            let day = |d: &str| d.len() == 10 && d.bytes().enumerate().all(|(i, b)| if i == 4 || i == 7 { b == b'-' } else { b.is_ascii_digit() });
            let end = x.split_once('=').and_then(|(n, d)| Some((n.parse().ok()?, d.to_owned()))).filter(|(_, d)| day(d));
            ends.push(end.ok_or(format!("ASTERLEO_PROTOCOL_ENDS: {x} is not like 3=2030-12-31"))?);
        }
        let allowed: Vec<String> =
            env("ASTERLEO_ALLOWED").split(|c: char| c == ',' || c == ';' || c.is_whitespace()).map(|x| x.to_lowercase()).map(|x| x.strip_prefix('@').unwrap_or(&x).to_owned()).filter(|x| !x.is_empty()).collect();
        let (operator, contact) = (env("ASTERLEO_OPERATOR"), env("ASTERLEO_CONTACT"));
        let tenant = env("MICROSOFT_TENANT").to_lowercase();

        let id = |name: &str| env(&format!("{name}_CLIENT_ID"));
        let wanted: Vec<&str> = ["GOOGLE", "MICROSOFT"].into_iter().filter(|n| !id(n).is_empty()).collect();
        let apple_parts = ["APPLE_TEAM_ID", "APPLE_KEY_ID", "APPLE_PRIVATE_KEY"].map(env);
        let wants_apple = apple_parts.iter().any(|x| !x.is_empty()) || !env("APPLE_SERVICE_ID").is_empty();
        let (mut providers, mut apple) = (Vec::new(), None);
        if !wanted.is_empty() || wants_apple {
            if public_url.is_empty() {
                return Err("Set ASTERLEO_DOMAIN: Google, Microsoft and Apple sign-in needs a public HTTPS address".into());
            }
            for n in &wanted {
                let secret = env(&format!("{n}_CLIENT_SECRET"));
                if secret.is_empty() {
                    return Err(format!("{n}_CLIENT_SECRET is empty"));
                }
                providers.push(if *n == "GOOGLE" { Provider::google(id(n), secret) } else { Provider::microsoft(id(n), secret, &tenant) });
            }
            if wanted.contains(&"MICROSOFT") && !["common", "organizations", "consumers"].contains(&tenant.as_str()) && !sso::is_guid(&tenant) {
                return Err("MICROSOFT_TENANT must be the Directory (tenant) ID, consumers, organizations or common".into());
            }
            if wants_apple {
                let [team, key_id, key] = apple_parts;
                if team.is_empty() || key_id.is_empty() || key.is_empty() {
                    return Err("Apple sign-in needs APPLE_TEAM_ID, APPLE_KEY_ID and APPLE_PRIVATE_KEY".into());
                }
                let app = Some(env("APPLE_BUNDLE_ID")).filter(|x| !x.is_empty()).unwrap_or(sso::APPLE_APP.into());
                apple = Some(sso::AppleKey::new(team, key_id, &key, app).ok_or("APPLE_PRIVATE_KEY is not the content of a .p8 file")?);
                if !env("APPLE_SERVICE_ID").is_empty() {
                    providers.push(Provider::apple(env("APPLE_SERVICE_ID")));
                }
            }
            if allowed.is_empty() {
                return Err("Set ASTERLEO_ALLOWED: the domains and addresses that may sign in, or * for everyone".into());
            }
            if allowed.iter().any(|x| x == "*") && (operator.is_empty() || !contact.contains('@')) {
                return Err("Open registration needs ASTERLEO_OPERATOR and ASTERLEO_CONTACT for the privacy policy".into());
            }
        }
        if let Some(stand_in) = test.split_whitespace().find_map(|x| x.strip_prefix("sign_in=")) {
            // Only a program on this computer may take the place of Google, Microsoft and Apple.
            let port = stand_in.strip_prefix("http://127.0.0.1:").and_then(|p| p.parse::<u16>().ok()).ok_or("ASTERLEO_TEST: sign_in")?;
            let local = format!("http://127.0.0.1:{port}/fake");
            for p in &mut providers {
                p.token_url = format!("{local}/token");
                p.authorize_url = format!("{public_url}/fake/authorize");
            }
            if let Some(a) = &mut apple {
                a.address = local;
            }
        }

        let todo_import = match (env("MICROSOFT_IMPORT_CLIENT_ID"), id("MICROSOFT")) {
            (own, _) if !own.is_empty() => Some((own, "common".into())),
            (_, app) if !app.is_empty() => Some((app, tenant)),
            _ => None,
        };
        let db = PathBuf::from(Some(env("ASTERLEO_DB")).filter(|x| !x.is_empty()).unwrap_or("data/asterleo.db".into()));
        Ok(Config {
            files: match env("ASTERLEO_FILES").as_str() {
                "" => db.with_file_name("files"),
                x => x.into(),
            },
            db,
            listen: Some(env("ASTERLEO_LISTEN")).filter(|x| !x.is_empty()).unwrap_or("0.0.0.0:8080".into()),
            user: env("ASTERLEO_USER"),
            password: get("ASTERLEO_PASSWORD").unwrap_or_default(),
            web_url,
            web_files,
            allowed,
            providers,
            apple,
            todo_import,
            pages: (!operator.is_empty() && !contact.is_empty()).then(|| Pages::new(&operator, &contact, backups)),
            backups,
            moved,
            ends,
            proxies: Proxies::new(Some(env("FORWARDED_ALLOW_IPS")).filter(|x| !x.is_empty()).as_deref().unwrap_or("127.0.0.0/8,::1"))?,
            limits,
            testing: !test.is_empty(),
            public_url,
        })
    }

    pub fn https(&self) -> bool {
        self.public_url.starts_with("https://")
    }
}

/// Whose word counts about the address of a visitor. Everybody else could forge an address to get round the limits for signing in.
pub struct Proxies {
    all: bool,
    networks: Vec<(IpAddr, u32)>,
}

fn bits(ip: IpAddr) -> (u128, u32) {
    match ip.to_canonical() {
        IpAddr::V4(x) => (u128::from(x.to_bits()) << 96, 32),
        IpAddr::V6(x) => (x.to_bits(), 128),
    }
}

impl Proxies {
    fn new(text: &str) -> Result<Proxies, String> {
        let mut p = Proxies { all: false, networks: Vec::new() };
        for x in text.split(',').map(str::trim).filter(|x| !x.is_empty()) {
            if x == "*" {
                p.all = true;
                continue;
            }
            let (ip, size) = x.split_once('/').map_or((x, None), |(ip, size)| (ip, Some(size)));
            let network = ip.parse::<IpAddr>().ok().and_then(|ip| {
                let most = bits(ip).1;
                Some((ip, size.map_or(Some(most), |s| s.parse().ok().filter(|s| *s <= most))?))
            });
            p.networks.push(network.ok_or(format!("FORWARDED_ALLOW_IPS: {x} is not an address"))?);
        }
        Ok(p)
    }

    fn trusted(&self, ip: IpAddr) -> bool {
        let (a, kind) = bits(ip);
        self.all || self.networks.iter().any(|(network, size)| {
            let (b, other) = bits(*network);
            kind == other && (a ^ b).checked_shr(128 - size).unwrap_or(0) == 0
        })
    }

    /// The caller's address; somebody with IPv6 owns a whole /64 network. [forwarded] is X-Forwarded-For.
    pub fn visitor(&self, peer: IpAddr, forwarded: &str) -> String {
        let mut address = Ok(peer);
        if self.trusted(peer) {
            // Every proxy adds the address it was called from, so the last one that is not a proxy is the visitor.
            for x in forwarded.split(',').rev().map(str::trim).filter(|x| !x.is_empty()) {
                address = x.parse::<IpAddr>().map_err(|_| x);
                if !address.is_ok_and(|ip| self.trusted(ip)) {
                    break;
                }
            }
        }
        match address.map(|ip| ip.to_canonical()) {
            Ok(IpAddr::V6(ip)) => format!("{}/64", std::net::Ipv6Addr::from_bits(ip.to_bits() >> 64 << 64)),
            Ok(ip) => ip.to_string(),
            Err(x) => x.chars().take(64).collect(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn visitors() {
        let p = Proxies::new("127.0.0.0/8, 10.0.0.0/8,172.16.0.0/12,::1,fc00::/7").unwrap();
        for (peer, forwarded, visitor) in [
            ("203.0.113.5", "1.2.3.4", "203.0.113.5"), // a stranger may say what they want
            ("10.1.2.3", "", "10.1.2.3"),
            ("10.1.2.3", "1.2.3.4", "1.2.3.4"),
            ("127.0.0.1", "6.6.6.6, 1.2.3.4, 172.31.0.1", "1.2.3.4"),
            ("127.0.0.1", "172.32.0.1", "172.32.0.1"),
            ("127.0.0.1", "10.0.0.7,10.0.0.8", "10.0.0.7"),
            ("::ffff:10.1.2.3", "1.2.3.4", "1.2.3.4"),
            ("::1", "2001:db8:1:2:3:4:5:6", "2001:db8:1:2::/64"),
            ("2001:db8::1", "1.2.3.4", "2001:db8::/64"),
            ("10.1.2.3", "nonsense", "nonsense"),
        ] {
            assert_eq!(p.visitor(peer.parse().unwrap(), forwarded), visitor, "{peer} {forwarded}");
        }
        assert_eq!(Proxies::new("*").unwrap().visitor("8.8.8.8".parse().unwrap(), "1.2.3.4, 5.6.7.8"), "1.2.3.4");
        assert_eq!(Proxies::new("0.0.0.0/0").unwrap().visitor("8.8.8.8".parse().unwrap(), "1.2.3.4"), "1.2.3.4");
        for wrong in ["x", "10.0.0.0/33", "10.0.0/8", "::1/129", "1.2.3.4/"] {
            assert!(Proxies::new(wrong).is_err(), "{wrong}");
        }
    }

    #[test]
    fn a_wrong_setting_is_named() {
        let good = [
            ("ASTERLEO_PUBLIC_URL", "https://todo.example.com/"), ("ASTERLEO_ALLOWED", "@Company.com, friend@gmail.com"), ("GOOGLE_CLIENT_ID", "g"), ("GOOGLE_CLIENT_SECRET", "gs"),
            ("MICROSOFT_CLIENT_ID", "m"), ("MICROSOFT_CLIENT_SECRET", "ms"), ("MICROSOFT_TENANT", "11111111-2222-3333-4444-555555555555"),
        ];
        let with = |name: &str, value: &str| {
            Config::new(|n| if n == name { Some(value.into()) } else { good.iter().find(|(k, _)| *k == n).map(|(_, v)| v.to_string()) })
        };
        let c = with("", "").ok().unwrap();
        assert_eq!((c.public_url.as_str(), &c.allowed[..], c.providers.len(), c.backups), ("https://todo.example.com", &["company.com".to_owned(), "friend@gmail.com".to_owned()][..], 2, 7));
        for (name, value) in [
            ("ASTERLEO_ALLOWED", ""), ("MICROSOFT_TENANT", "company.com"), ("GOOGLE_CLIENT_SECRET", ""), ("ASTERLEO_PUBLIC_URL", ""), ("ASTERLEO_ALLOWED", "*"), ("APPLE_KEY_ID", "k"), ("ASTERLEO_BACKUPS", "many"),
            ("ASTERLEO_TEST", "sign_in=https://evil.example"), ("ASTERLEO_TEST", "sign_in=http://127.0.0.1:80@evil.example"), ("ASTERLEO_TEST", "page=x"), ("ASTERLEO_MOVED", "todo.example.com/x"), ("ASTERLEO_PROTOCOL_ENDS", "3"), ("ASTERLEO_PROTOCOL_ENDS", "3=soon"),
        ] {
            assert!(with(name, value).is_err_and(|e| !e.is_empty()), "{name}={value}");
        }
    }
}

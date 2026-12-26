//! Public pages: home, privacy policy and terms of service, and the last page of a sign-in.
//!
//! They are on when the operator is named in ASTERLEO_OPERATOR and ASTERLEO_CONTACT. The texts are in server/pages and describe what
//! this program actually does: update them together with the code. The first line of each file is its title. The server for
//! Cloudflare shows the same ones, see cloud/pages.py.

use std::collections::HashMap;

const FRAME: &str = include_str!("../../../server/pages/frame.html");
const PAGES: [(&str, &str); 4] = [
    ("/", include_str!("../../../server/pages/index.html")),
    ("/privacy", include_str!("../../../server/pages/privacy.html")),
    ("/terms", include_str!("../../../server/pages/terms.html")),
    ("/delete-account", include_str!("../../../server/pages/delete-account.html")),
];

pub struct Pages(HashMap<&'static str, String>);

pub fn escape(text: &str) -> String {
    text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;").replace('\'', "&#x27;")
}

/// What our own pages may do: show their style and run the one script with this nonce.
pub fn policy(nonce: &str) -> String {
    format!("default-src 'none'; style-src 'unsafe-inline'; script-src 'nonce-{nonce}'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
}

impl Pages {
    pub fn new(operator: &str, contact: &str, backups: usize) -> Pages {
        let page = |(path, text): (&'static str, &str)| {
            let (title, body) = text.split_once('\n').unwrap_or(("", text));
            let copies = match (backups, path) {
                (0, _) => String::new(),
                (n, "/privacy") => format!(" Daily backup copies are kept for {n} days, after which your data disappears from them too."),
                (n, _) => format!("<p>Backup copies of the database are kept for {n} days and then erased.</p>"),
            };
            let page = FRAME.trim_end().replace("{title}", title).replace("{body}", body.trim_end()).replace("{copies}", &copies);
            (path, page.replace("{operator}", &escape(operator)).replace("{contact}", &escape(contact)))
        };
        Pages(PAGES.into_iter().map(page).collect())
    }

    pub fn get(&self, path: &str) -> Option<&String> {
        self.0.get(path)
    }
}

/// The last page in the browser: returns to the app or asks to start again.
pub fn end_of_sign_in(language: &str, url: Option<&str>, nonce: &str) -> String {
    let (done, button, again) = match language {
        "ru" => ("Вернитесь в Asterleo", "Открыть Asterleo", "Ссылка для входа устарела. Начните вход в приложении заново."),
        "uz" => ("Asterleo’ga qayting", "Asterleo’ni ochish", "Kirish havolasi eskirgan. Ilovada qaytadan boshlang."),
        _ => ("Return to Asterleo", "Open Asterleo", "This sign-in link has expired. Start again in the app."),
    };
    let body = match url {
        None => format!("<h1>{again}</h1>"),
        Some(url) => {
            // Browsers may block the automatic switch to an app, hence the button.
            let script = serde_json::Value::from(url).to_string().replace('<', "\\u003c");
            format!("<h1>{done}</h1><a href=\"{}\">{button}</a><script nonce=\"{nonce}\">location.replace({script})</script>", escape(url))
        }
    };
    format!(
        "<!doctype html><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width\"><title>Asterleo</title><style>body{{font:18px system-ui,sans-serif;text-align:center;margin:20vh 24px;\
         color:#17211f;background:#f5fbf9}}h1{{font-size:24px}}a{{display:inline-block;margin-top:16px;padding:14px 28px;border-radius:28px;background:#0f766e;color:#fff;text-decoration:none}}</style>{body}"
    )
}

/// The address of the web version that a browser names as the origin of its pages.
pub fn origin(url: &str) -> Option<String> {
    let (scheme, rest) = url.split_once("://")?;
    Some(format!("{scheme}://{}", rest.split('/').next()?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nothing_is_left_open() {
        let pages = Pages::new("Lev <b>", "hi@example.com", 7);
        for (path, _) in PAGES {
            let page = pages.get(path).unwrap();
            assert!(page.contains("Lev &lt;b&gt;") && page.contains("hi@example.com") && !page.contains("<b>\"") && page.contains("<title>") && page.ends_with("</html>"), "{path}");
            for name in ["{title}", "{body}", "{copies}", "{operator}", "{contact}"] {
                assert!(!page.contains(name), "{path} {name}");
            }
        }
        assert!(pages.get("/privacy").unwrap().contains("kept for 7 days") && !Pages::new("a", "b", 0).get("/privacy").unwrap().contains("backup copies are"));
    }

    #[test]
    fn a_script_stays_a_text() {
        let page = end_of_sign_in("ru", Some("asterleo://auth?x=</script>&a=\"'"), "n");
        assert!(page.contains("location.replace(\"asterleo://auth?x=\\u003c/script>&a=\\\"'\")") && page.contains("Открыть Asterleo") && page.contains("x=&lt;/script&gt;&amp;a=&quot;&#x27;\""));
        assert_eq!(origin("https://app.example.com/app/").as_deref(), Some("https://app.example.com"));
        assert_eq!(crate::sso::encode(&[("a", "x y&z"), ("b", "ж")]), "a=x+y%26z&b=%D0%B6");
    }
}

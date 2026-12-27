use crate::{Row, Table, rows::RowExt};
use aes_gcm::{Aes256Gcm, KeyInit, Nonce, aead::{Aead, Payload}};
use base64::{Engine, prelude::BASE64_STANDARD, prelude::BASE64_URL_SAFE_NO_PAD};
use hmac::{Hmac, Mac};
use serde_json::Value;
use sha2::{Digest, Sha256};

pub fn sha256(text: impl AsRef<[u8]>) -> [u8; 32] {
    Sha256::digest(text).into()
}

pub(crate) fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

pub(crate) fn random<const N: usize>() -> [u8; N] {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).expect("the system has no random numbers");
    bytes
}

pub(crate) fn unhex<const N: usize>(text: &str) -> Option<[u8; N]> {
    let bytes: Option<Vec<u8>> = (0..text.len()).step_by(2).map(|i| u8::from_str_radix(text.get(i..i + 2)?, 16).ok()).collect();
    bytes?.try_into().ok()
}

fn uuid(mut b: [u8; 16], version: u8) -> String {
    b[6] = b[6] & 0x0f | version << 4;
    b[8] = b[8] & 0x3f | 0x80;
    let h = hex(&b);
    [&h[..8], &h[8..12], &h[12..16], &h[16..20], &h[20..]].join("-")
}

pub fn random_id() -> String {
    uuid(random(), 4)
}

/// Names of the next occurrences and of the built-in views. All apps use the same value.
const NAMESPACE: u128 = 0xb3c1a7de_52a4_4c0e_8a52_3f7f5a0c9e14;

/// The same name gives the same id on every device (UUID version 5).
pub(crate) fn named(name: &str) -> String {
    named_in(name, NAMESPACE)
}

pub(crate) fn named_in(name: &str, namespace: u128) -> String {
    let hash = sha1::Sha1::new().chain_update(namespace.to_be_bytes()).chain_update(name).finalize();
    uuid(hash[..16].try_into().unwrap(), 5)
}

pub fn url_safe(bytes: impl AsRef<[u8]>) -> String {
    BASE64_URL_SAFE_NO_PAD.encode(bytes)
}

/// A random text that nobody can guess, for signing in.
pub fn secret_text() -> String {
    url_safe(random::<32>())
}

fn hmac(key: &[u8], message: &[u8]) -> [u8; 32] {
    let mut mac = <Hmac<Sha256> as Mac>::new_from_slice(key).unwrap();
    mac.update(message);
    mac.finalize().into_bytes().into()
}

/// HKDF with SHA-256
pub(crate) fn derive(secret: &[u8], purpose: &str) -> [u8; 32] {
    hmac(&hmac(b"asterleo", secret), &[purpose.as_bytes(), &[1]].concat())
}

/// The key of an account or of a shared list and what is made with it. The first device makes the secret, 16 random bytes, and it never leaves
/// the devices of the user: a new one gets it from the recovery code.
#[derive(Clone, PartialEq, Eq)]
pub struct Keys {
    pub secret: [u8; 16],
    names: [u8; 32],
    rows: [u8; 32],
    /// What the server knows: it tells a right code from a wrong one.
    pub check: String,
    /// For a shared list: whoever says it to the server has the link.
    pub(crate) word: String,
}

impl Keys {
    pub fn from_secret(secret: [u8; 16]) -> Keys {
        let derive = |purpose: &str| derive(&secret, purpose);
        Keys { secret, names: derive("ids"), rows: derive("rows"), check: hex(&derive("check")[..16]), word: hex(&derive("word")[..16]) }
    }

    pub fn random() -> Keys {
        Keys::from_secret(random())
    }

    /// The name of a row on the server. Nobody can tell the id or the table from it.
    pub fn name(&self, table: Table, id: &str) -> String {
        hex(&hmac(&self.names, format!("{}/{id}", table.name()).as_bytes())[..16])
    }

    /// The id and the key of a file from another app. They are the same at every import and on every device, so that nothing comes twice.
    pub(crate) fn file(&self, source: &str) -> (String, [u8; 32]) {
        let of = |what: &str| hmac(&self.names, format!("{what}/{source}").as_bytes());
        (hex(&of("file")[..16]), of("file key"))
    }

    pub fn seal(&self, table: Table, row: &Row) -> String {
        let mut whole = row.wire();
        whole.insert("t".into(), table.name().into());
        let mut text = serde_json::to_vec(&whole).unwrap();
        // The length of a title is nobody's business.
        let step = if text.len() <= 1024 { 128 } else { 1024 };
        text.resize(text.len().next_multiple_of(step), b' ');
        let nonce: [u8; 12] = random();
        let aad = format!("asterleo/1/{}", self.name(table, row.id()));
        let sealed = Aes256Gcm::new(&self.rows.into()).encrypt(Nonce::from_slice(&nonce), Payload { msg: &text, aad: aad.as_bytes() });
        BASE64_STANDARD.encode([&[1][..], &nonce, &sealed.unwrap()].concat())
    }

    /// Whether this is sealed in a way that only a newer app knows.
    pub fn is_newer(data: &str) -> bool {
        BASE64_STANDARD.decode(data).is_ok_and(|raw| raw.first().is_some_and(|b| *b != 1))
    }

    /// None if this is not something that a device with the same key has made.
    pub fn open(&self, name: &str, data: &str) -> Option<(Table, Row)> {
        let raw = BASE64_STANDARD.decode(data).ok()?;
        if raw.len() < 29 || raw[0] != 1 {
            return None;
        }
        let aad = format!("asterleo/1/{name}");
        let text = Aes256Gcm::new(&self.rows.into()).decrypt(Nonce::from_slice(&raw[1..13]), Payload { msg: &raw[13..], aad: aad.as_bytes() }).ok()?;
        let Value::Object(mut row) = serde_json::from_slice(&text).ok()? else { return None };
        let table = Table::parse(row.remove("t")?.as_str()?)?;
        (row.get("id")?.is_string() && self.name(table, row.id()) == name).then_some((table, row))
    }

    // Recovery code: 128 bits of the secret and 12 of the checksum, five bits in a character

    const LETTERS: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ"; // no I, L, O and U: they are easily misread
    const QR: &str = "ASTERLEO:";

    fn checksum(secret: &[u8; 16]) -> u128 {
        let hash = sha256([b"asterleo code".as_slice(), secret].concat());
        u128::from(hash[0]) << 4 | u128::from(hash[1]) >> 4
    }

    pub fn recovery_code(&self) -> String {
        let (secret, sum) = (u128::from_be_bytes(self.secret), Self::checksum(&self.secret));
        // 140 bits do not fit into one number: the last three characters come from the end of the secret and the checksum.
        let bits = |i: u32| {
            let from_end = 140 - 5 * (i + 1);
            if from_end >= 12 { secret >> (from_end - 12) } else { (secret << (12 - from_end)) | (sum >> from_end) }
        };
        let code: String = (0..28).map(|i| char::from(Self::LETTERS[(bits(i) & 31) as usize])).collect();
        code.as_bytes().chunks(4).map(|c| std::str::from_utf8(c).unwrap()).collect::<Vec<_>>().join("-")
    }

    /// What the QR code says.
    pub fn qr_text(&self) -> String {
        Self::QR.to_string() + &self.recovery_code().replace('-', "")
    }

    /// The key from what the user has typed, or None if there is a mistake in it.
    pub fn from_code(code: &str) -> Option<Keys> {
        let text = code.trim().to_uppercase();
        let text = text.strip_prefix(Self::QR).unwrap_or(&text);
        let (mut secret, mut sum, mut count) = (0u128, 0u128, 0);
        for c in text.chars().filter(|c| !c.is_whitespace() && !"-\u{2010}\u{2011}\u{2013}\u{2014}".contains(*c)) {
            let c = match c {
                'O' => '0',
                'I' | 'L' => '1',
                c => c,
            };
            let digit = Self::LETTERS.iter().position(|x| char::from(*x) == c)? as u128;
            count += 1;
            match count {
                ..=25 => secret = secret << 5 | digit,
                26 => {
                    secret = secret << 3 | digit >> 2;
                    sum = digit & 3;
                }
                _ => sum = sum << 5 | digit,
            }
        }
        let secret = secret.to_be_bytes();
        (count == 28 && Self::checksum(&secret) == sum).then(|| Keys::from_secret(secret))
    }
}

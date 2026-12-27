//! What a list looks like: a solid color, a light shade, a picture or the user's photo. Keys and colors are the same as in
//! the other apps.

use crate::words::key;
use image::{DynamicImage, ImageFormat, imageops::FilterType};
use asterleo_core::{Database, View};
use serde_json::Value;
use slint::{Color, Rgb8Pixel, SharedPixelBuffer};
use std::path::{Path, PathBuf};

pub struct Theme {
    pub id: &'static str,
    pub name: &'static str,
    /// Color of check marks and stars. It is readable on white.
    pub tint: u32,
    pub light: Option<u32>,
    /// A small and a large picture
    pub picture: Option<(&'static [u8], &'static [u8])>,
}

const fn color(id: &'static str, name: &'static str, tint: u32) -> Theme {
    Theme { id, name, tint, light: None, picture: None }
}

const fn light(id: &'static str, name: &'static str, tint: u32, light: u32) -> Theme {
    Theme { id, name, tint, light: Some(light), picture: None }
}

macro_rules! picture {
    ($id:literal, $name:expr, $tint:literal) => {
        Theme {
            id: $id,
            name: $name,
            tint: $tint,
            light: None,
            picture: Some((include_bytes!(concat!("../themes/", $id, ".jpg")), include_bytes!(concat!("../../../design/assets/themes/", $id, "_wide.webp")))),
        }
    };
}

pub static THEMES: [Theme; 26] = [
    picture!("philippines", key("Philippines"), 0xB4452F),
    picture!("uzbekistan", key("Uzbekistan"), 0x0F7280),
    picture!("russia", key("Russia"), 0x335F99),
    picture!("mountains", key("Mountains"), 0x2A6A8C),
    picture!("forest", key("Forest"), 0x26694F),
    picture!("autumn", key("Autumn"), 0xA9501C),
    picture!("ocean", key("Ocean"), 0x0D658F),
    picture!("space", key("Space"), 0x6A3FA3),
    picture!("desert", key("Desert"), 0xB03A48),
    picture!("city", key("Night city"), 0x434C9C),
    color("teal", key("Teal"), 0x0F766E),
    color("blue", key("Blue"), 0x4A6FB5),
    color("purple", key("Purple"), 0x7A5DA8),
    color("pink", key("Pink"), 0xB34D78),
    color("red", key("Red"), 0xB4483C),
    color("orange", key("Orange"), 0xAF5F21),
    color("green", key("Green"), 0x3F7D46),
    color("grey", key("Grey"), 0x5B6673),
    light("light_teal", key("Light teal"), 0x0B5F58, 0xD3EDE9),
    light("light_blue", key("Light blue"), 0x35568F, 0xDCE7F8),
    light("light_purple", key("Light purple"), 0x61458D, 0xE9E0F6),
    light("light_pink", key("Light pink"), 0x93355E, 0xF9DFE9),
    light("light_red", key("Light red"), 0x96352A, 0xFADFDA),
    light("light_orange", key("Light orange"), 0x874512, 0xFBE5D0),
    light("light_green", key("Light green"), 0x2D6334, 0xDDF0DD),
    light("light_grey", key("Light grey"), 0x46505B, 0xE4E8EC),
];

pub const PICTURES: usize = 10;

pub fn hex(rgb: u32) -> Color {
    Color::from_argb_encoded(0xff00_0000 | rgb)
}

fn mix(rgb: u32, other: u32, part: f32) -> Color {
    let one = |shift: u32| {
        let (a, b) = ((rgb >> shift & 255) as f32, (other >> shift & 255) as f32);
        (a + (b - a) * part).round() as u8
    };
    Color::from_rgb_u8(one(16), one(8), one(0))
}

/// The look of a view.
#[derive(Clone, PartialEq)]
pub struct Look {
    pub id: String,
    pub tint: u32,
    pub light: Option<u32>,
    pub picture: Option<&'static str>,
    pub photo: Option<PathBuf>,
}

/// The colors of the members of a shared list. White text is readable on them.
pub const PEOPLE: [u32; 8] = [0x0F766E, 0x4A6FB5, 0x7A5DA8, 0xB34D78, 0xB4483C, 0xAF5F21, 0x3F7D46, 0x5B6673];

/// Setting that holds the name of the user's photo. The photo stays on this device.
pub fn photo_key(view: &View) -> String {
    format!("photo_{}", view.list().unwrap_or(view.kind()))
}

impl Look {
    pub fn of(view: &View, db: &Database, folder: &Path) -> Look {
        let photo = db.settings.get(&photo_key(view)).and_then(Value::as_str).map(|f| folder.join(f)).filter(|p| p.exists());
        // A theme from a newer version of the app looks like the default one here.
        if let Some(t) = db.theme(view).and_then(|id| THEMES.iter().find(|t| t.id == id)) {
            return Look { id: t.id.into(), tint: t.tint, light: t.light, picture: t.picture.map(|_| t.id), photo };
        }
        let tint = match view {
            View::MyDay => 0x3E6A8A,
            View::Important => 0xB34D78,
            View::Assigned => 0x3F7D46,
            View::All => 0xAF5F21,
            View::Completed => 0x5B6673,
            View::Planned | View::List(_) => 0x0F766E,
        };
        Look { id: String::new(), tint, light: None, picture: None, photo }
    }

    pub fn has_picture(&self) -> bool {
        self.picture.is_some() || self.photo.is_some()
    }

    pub fn accent(&self, dark: bool) -> Color {
        if dark { mix(self.tint, 0xffffff, 0.45) } else { hex(self.tint) }
    }

    pub fn background(&self, dark: bool) -> Color {
        match (self.light.filter(|_| !self.has_picture()), dark) {
            (Some(_), true) => hex(0x202020),
            (Some(light), false) => hex(light),
            (None, true) => mix(self.tint, 0, 0.62),
            (None, false) => hex(self.tint),
        }
    }

    /// Titles that stand right on the background.
    pub fn foreground(&self, dark: bool) -> Color {
        match (self.light.filter(|_| !self.has_picture()), dark) {
            (None, _) => hex(0xffffff),
            (_, true) => mix(self.tint, 0xffffff, 0.6),
            (_, false) => hex(self.tint),
        }
    }

    pub fn card(&self, dark: bool) -> Color {
        let base = if dark { hex(0x2c2c2c) } else { hex(0xffffff) };
        if self.has_picture() { base.with_alpha(if dark { 0.86 } else { 0.92 }) } else { base }
    }

    /// The picture in the size of the window, darker at the top, where the title is. It takes some milliseconds, so it is
    /// made outside the thread of the interface.
    pub fn backdrop(&self, dark: bool, width: u32, height: u32) -> Option<SharedPixelBuffer<Rgb8Pixel>> {
        if width == 0 || height == 0 {
            return None;
        }
        let picture = match (&self.photo, self.picture) {
            (Some(photo), _) => image::open(photo).ok()?,
            (None, Some(id)) => image::load_from_memory_with_format(THEMES.iter().find(|t| t.id == id)?.picture?.1, ImageFormat::WebP).ok()?,
            _ => return None,
        };
        let mut picture = picture.resize_to_fill(width, height, FilterType::Triangle).into_rgb8();
        // The title stays readable on any picture; the dark mode dims all of it.
        let (top, bottom) = match (dark, self.photo.is_some()) {
            (true, _) => (0.6, 0.45),
            (_, true) => (0.5, 0.1),
            _ => (0.32, 0.0),
        };
        for (y, row) in picture.rows_mut().enumerate() {
            let part = (y as f32 / height as f32 / 0.32).min(1.0);
            let keep = ((1.0 - (top + (bottom - top) * part)) * 256.0) as u32;
            row.for_each(|p| p.0.iter_mut().for_each(|c| *c = (u32::from(*c) * keep >> 8) as u8));
        }
        Some(SharedPixelBuffer::clone_from_slice(picture.as_raw(), width, height))
    }
}

/// A small picture for the choice of themes and the list of lists.
pub fn small(theme: &Theme) -> slint::Image {
    let Some((small, _)) = theme.picture else { return slint::Image::default() };
    to_image(image::load_from_memory_with_format(small, ImageFormat::Jpeg).ok().map(|p| p.thumbnail(240, 160)))
}

pub fn small_photo(path: &Path) -> slint::Image {
    to_image(image::open(path).ok().map(|p| p.thumbnail(240, 160)))
}

fn to_image(picture: Option<DynamicImage>) -> slint::Image {
    picture.map_or_else(slint::Image::default, |p| {
        let p = p.into_rgb8();
        slint::Image::from_rgb8(SharedPixelBuffer::clone_from_slice(p.as_raw(), p.width(), p.height()))
    })
}

/// A copy of the photo that is large enough for the screen, without its location and other details.
pub fn shrink(photo: &Path, copy: &Path) -> Option<()> {
    let picture = image::open(photo).ok()?;
    let picture = if picture.width().max(picture.height()) > 2560 { picture.resize(2560, 2560, FilterType::Triangle) } else { picture };
    picture.into_rgb8().save_with_format(copy, ImageFormat::Jpeg).ok()
}

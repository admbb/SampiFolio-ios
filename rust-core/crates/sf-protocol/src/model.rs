//! Domain models aligned verbatim with Android `NotebookModels.kt` (v7.24.28).

#[derive(Clone, Copy, PartialEq, Eq, Debug, Hash)]
#[repr(u8)]
pub enum ToolType {
    Pen = 0,
    Pencil = 1,
    Highlighter = 2,
    Laser = 3,
    Line = 4,
    Arrow = 5,
    Rect = 6,
    Oval = 7,
    Triangle = 8,
    Axes = 9,
    Eraser = 10,
    Lasso = 11,
    Text = 12,
    Pointer = 13,
    Hand = 14,
}

impl ToolType {
    pub fn from_u8(v: u8) -> Self {
        match v {
            0 => Self::Pen,
            1 => Self::Pencil,
            2 => Self::Highlighter,
            3 => Self::Laser,
            4 => Self::Line,
            5 => Self::Arrow,
            6 => Self::Rect,
            7 => Self::Oval,
            8 => Self::Triangle,
            9 => Self::Axes,
            10 => Self::Eraser,
            11 => Self::Lasso,
            12 => Self::Text,
            13 => Self::Pointer,
            14 => Self::Hand,
            _ => Self::Pen,
        }
    }

    pub fn from_android_name(name: &str) -> Self {
        match name {
            "PEN" => Self::Pen,
            "PENCIL" => Self::Pencil,
            "HIGHLIGHTER" => Self::Highlighter,
            "LASER" => Self::Laser,
            "LINE" => Self::Line,
            "ARROW" => Self::Arrow,
            "RECT" => Self::Rect,
            "OVAL" => Self::Oval,
            "TRIANGLE" => Self::Triangle,
            "AXES" => Self::Axes,
            "ERASER" => Self::Eraser,
            "LASSO" => Self::Lasso,
            "TEXT" => Self::Text,
            "POINTER" => Self::Pointer,
            "HAND" => Self::Hand,
            _ => Self::Pen,
        }
    }

    pub fn android_name(self) -> &'static str {
        match self {
            Self::Pen => "PEN",
            Self::Pencil => "PENCIL",
            Self::Highlighter => "HIGHLIGHTER",
            Self::Laser => "LASER",
            Self::Line => "LINE",
            Self::Arrow => "ARROW",
            Self::Rect => "RECT",
            Self::Oval => "OVAL",
            Self::Triangle => "TRIANGLE",
            Self::Axes => "AXES",
            Self::Eraser => "ERASER",
            Self::Lasso => "LASSO",
            Self::Text => "TEXT",
            Self::Pointer => "POINTER",
            Self::Hand => "HAND",
        }
    }

    pub fn is_handwriting(self) -> bool {
        matches!(self, Self::Pen | Self::Pencil | Self::Highlighter)
    }

    pub fn is_geometry(self) -> bool {
        matches!(
            self,
            Self::Line | Self::Arrow | Self::Rect | Self::Oval | Self::Triangle | Self::Axes
        )
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug, Hash)]
#[repr(u8)]
pub enum PenNibStyle {
    Fountain = 0,
    Ballpoint = 1,
    Calligraphy = 2,
}

impl PenNibStyle {
    pub fn from_u8(v: u8) -> Self {
        match v {
            1 => Self::Ballpoint,
            2 => Self::Calligraphy,
            _ => Self::Fountain,
        }
    }

    pub fn from_android_name(name: &str) -> Self {
        match name {
            "BALLPOINT" => Self::Ballpoint,
            "CALLIGRAPHY" => Self::Calligraphy,
            _ => Self::Fountain,
        }
    }

    pub fn android_name(self) -> &'static str {
        match self {
            Self::Fountain => "FOUNTAIN",
            Self::Ballpoint => "BALLPOINT",
            Self::Calligraphy => "CALLIGRAPHY",
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug, Hash)]
#[repr(u8)]
pub enum PencilGrade {
    H2 = 0,
    Hb = 1,
    B2 = 2,
    B4 = 3,
}

impl PencilGrade {
    pub fn alpha(self) -> f32 {
        match self {
            Self::H2 => 130.0 / 255.0,
            Self::Hb => 185.0 / 255.0,
            Self::B2 => 225.0 / 255.0,
            Self::B4 => 248.0 / 255.0,
        }
    }

    pub fn width_scale(self) -> f32 {
        match self {
            Self::H2 => 0.82,
            Self::Hb => 1.0,
            Self::B2 => 1.22,
            Self::B4 => 1.48,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug, Hash)]
#[repr(u8)]
pub enum EraserMode {
    Stroke = 0,
    Precision = 1,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug, Hash)]
#[repr(u8)]
pub enum CanvasMode {
    A4Paged = 0,
    Infinite = 1,
}

impl CanvasMode {
    pub fn from_android_name(name: &str) -> Self {
        match name {
            "INFINITE" => Self::Infinite,
            _ => Self::A4Paged,
        }
    }

    pub fn android_name(self) -> &'static str {
        match self {
            Self::A4Paged => "A4_PAGED",
            Self::Infinite => "INFINITE",
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug, Hash)]
#[repr(u8)]
pub enum PaperStyle {
    Blank = 0,
    Lined = 1,
    Grid = 2,
    Dot = 3,
    Cornell = 4,
    Engineering = 5,
    Trigonometric = 6,
    Oblique = 7,
    Polar = 8,
    NumberLines = 9,
    ThreeColumns = 10,
}

impl PaperStyle {
    pub fn from_u8(v: u8) -> Self {
        match v {
            0 => Self::Blank,
            1 => Self::Lined,
            2 => Self::Grid,
            3 => Self::Dot,
            4 => Self::Cornell,
            5 => Self::Engineering,
            6 => Self::Trigonometric,
            7 => Self::Oblique,
            8 => Self::Polar,
            9 => Self::NumberLines,
            10 => Self::ThreeColumns,
            _ => Self::Grid,
        }
    }

    pub fn from_android_name(name: &str) -> Self {
        match name {
            "BLANK" => Self::Blank,
            "LINED" => Self::Lined,
            "GRID" => Self::Grid,
            "DOT" => Self::Dot,
            "CORNELL" => Self::Cornell,
            "ENGINEERING" => Self::Engineering,
            "TRIGONOMETRIC" => Self::Trigonometric,
            "OBLIQUE" => Self::Oblique,
            "POLAR" => Self::Polar,
            "NUMBER_LINES" => Self::NumberLines,
            "THREE_COLUMNS" => Self::ThreeColumns,
            _ => Self::Grid,
        }
    }

    pub fn android_name(self) -> &'static str {
        match self {
            Self::Blank => "BLANK",
            Self::Lined => "LINED",
            Self::Grid => "GRID",
            Self::Dot => "DOT",
            Self::Cornell => "CORNELL",
            Self::Engineering => "ENGINEERING",
            Self::Trigonometric => "TRIGONOMETRIC",
            Self::Oblique => "OBLIQUE",
            Self::Polar => "POLAR",
            Self::NumberLines => "NUMBER_LINES",
            Self::ThreeColumns => "THREE_COLUMNS",
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug, Hash)]
#[repr(u8)]
pub enum PaperDensity {
    Compact = 0,
    Standard = 1,
    Spacious = 2,
}

impl PaperDensity {
    pub fn spacing_scale(self) -> f32 {
        match self {
            Self::Compact => 0.75,
            Self::Standard => 1.0,
            Self::Spacious => 1.4,
        }
    }

    pub fn android_name(self) -> &'static str {
        match self {
            Self::Compact => "COMPACT",
            Self::Standard => "STANDARD",
            Self::Spacious => "SPACIOUS",
        }
    }

    pub fn from_android_name(name: &str) -> Self {
        match name {
            "COMPACT" => Self::Compact,
            "SPACIOUS" => Self::Spacious,
            _ => Self::Standard,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct PaperOptions {
    pub density: PaperDensity,
    pub opacity: u8,
    pub hide_grid_in_pdf: bool,
}

impl Default for PaperOptions {
    fn default() -> Self {
        Self {
            density: PaperDensity::Standard,
            opacity: 100,
            hide_grid_in_pdf: false,
        }
    }
}

impl PaperOptions {
    pub fn line_alpha(self) -> f32 {
        (self.opacity.min(100) as f32) / 100.0
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug, Hash)]
#[repr(u8)]
pub enum PaperTheme {
    WarmIvory = 0,
    PureWhite = 1,
    EyeGreen = 2,
    DarkSlate = 3,
    BlackboardGreen = 4,
}

impl PaperTheme {
    pub fn from_u8(v: u8) -> Self {
        match v {
            0 => Self::WarmIvory,
            1 => Self::PureWhite,
            2 => Self::EyeGreen,
            3 => Self::DarkSlate,
            4 => Self::BlackboardGreen,
            _ => Self::WarmIvory,
        }
    }

    pub fn colors_argb(self) -> (u32, u32, u32, bool) {
        match self {
            Self::WarmIvory => (0xFFE6E3DC, 0xFFFAF8F2, 0xFFD8D3C8, false),
            Self::PureWhite => (0xFFE5E7EB, 0xFFFFFFFF, 0xFFD1D5DB, false),
            Self::EyeGreen => (0xFFDCE6DD, 0xFFEFF6EE, 0xFFC2D6C4, false),
            Self::DarkSlate => (0xFF111318, 0xFF1C2028, 0xFF2E3442, true),
            Self::BlackboardGreen => (0xFF101F1A, 0xFF18352B, 0xFF487367, true),
        }
    }

    pub fn android_name(self) -> &'static str {
        match self {
            Self::WarmIvory => "WARM_IVORY",
            Self::PureWhite => "PURE_WHITE",
            Self::EyeGreen => "EYE_GREEN",
            Self::DarkSlate => "DARK_SLATE",
            Self::BlackboardGreen => "BLACKBOARD_GREEN",
        }
    }

    pub fn from_android_name(name: &str) -> Self {
        match name {
            "PURE_WHITE" => Self::PureWhite,
            "EYE_GREEN" => Self::EyeGreen,
            "DARK_SLATE" => Self::DarkSlate,
            "BLACKBOARD_GREEN" => Self::BlackboardGreen,
            _ => Self::WarmIvory,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
pub struct StrokePoint {
    pub x: f32,
    pub y: f32,
    pub pressure: f32,
    pub tilt: f32,
    /// Resolved nib radius in world units. Zero uses the legacy pressure curve.
    pub half_width: f32,
}

impl StrokePoint {
    pub const fn new(x: f32, y: f32, pressure: f32, tilt: f32) -> Self {
        Self {
            x,
            y,
            pressure,
            tilt,
            half_width: 0.0,
        }
    }
}

#[derive(Clone, PartialEq, Debug)]
pub struct InkStroke {
    pub id: String,
    pub tool: ToolType,
    pub color_argb: u32,
    pub width: f32,
    pub alpha: u8,
    pub points: Vec<StrokePoint>,
    pub nib_style: PenNibStyle,
    pub dashed: bool,
    pub filled: bool,
    pub double_arrow: bool,
    pub version: i64,
    pub version_nonce: i32,
    pub is_deleted: bool,
    pub layer_id: i32,
}

impl InkStroke {
    pub fn aabb(&self) -> Option<[f32; 4]> {
        let first = self.points.first()?;
        let mut min_x = first.x;
        let mut min_y = first.y;
        let mut max_x = first.x;
        let mut max_y = first.y;
        let mut radius = first.half_width;
        for p in &self.points[1..] {
            radius = radius.max(p.half_width);
            if p.x < min_x {
                min_x = p.x;
            }
            if p.y < min_y {
                min_y = p.y;
            }
            if p.x > max_x {
                max_x = p.x;
            }
            if p.y > max_y {
                max_y = p.y;
            }
        }
        let pad = (self.width
            * if self.tool == ToolType::Highlighter {
                1.9
            } else {
                1.5
            })
        .max(2.0)
        .max(radius)
            + 1.0;
        Some([min_x - pad, min_y - pad, max_x + pad, max_y + pad])
    }
}

#[derive(Clone, PartialEq, Debug)]
pub struct FormulaCard {
    pub id: String,
    pub x: f32,
    pub y: f32,
    pub latex: String,
    pub font_size: f32,
    pub bg_color_argb: u32,
    pub version: i64,
    pub version_nonce: i32,
    pub is_deleted: bool,
}

#[derive(Clone, PartialEq, Debug)]
pub struct TextCard {
    pub id: String,
    pub x: f32,
    pub y: f32,
    pub text: String,
    pub color_argb: u32,
    pub font_size: f32,
    pub width: f32,
    pub rich_markdown: bool,
    pub bg_color_argb: u32,
    pub version: i64,
    pub version_nonce: i32,
    pub is_deleted: bool,
}

#[derive(Clone, PartialEq, Debug)]
pub struct ImageCard {
    pub id: String,
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
    pub blob_key: String,
    pub version: i64,
    pub version_nonce: i32,
    pub is_deleted: bool,
}

#[derive(Clone, PartialEq, Debug)]
pub struct GraphCard {
    pub id: String,
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
    pub expressions: Vec<String>,
    pub title: String,
    pub version: i64,
    pub version_nonce: i32,
    pub is_deleted: bool,
}

#[derive(Clone, PartialEq, Debug)]
pub struct NotePage {
    pub id: String,
    pub overlay_json: String,
    pub paper_style: PaperStyle,
    pub paper_options: PaperOptions,
    pub bookmarked: bool,
    pub pdf_file_name: Option<String>,
    pub pdf_page_index: i32,
    pub strokes: Vec<InkStroke>,
    pub formulas: Vec<FormulaCard>,
    pub texts: Vec<TextCard>,
    pub images: Vec<ImageCard>,
    pub graphs: Vec<GraphCard>,
    pub version: i64,
    pub version_nonce: i32,
    pub is_deleted: bool,
}

impl NotePage {
    pub fn new(id: impl Into<String>) -> Self {
        Self {
            id: id.into(),
            overlay_json: "{}".into(),
            paper_style: PaperStyle::Grid,
            paper_options: PaperOptions::default(),
            bookmarked: false,
            pdf_file_name: None,
            pdf_page_index: -1,
            strokes: Vec::new(),
            formulas: Vec::new(),
            texts: Vec::new(),
            images: Vec::new(),
            graphs: Vec::new(),
            version: 0,
            version_nonce: 0,
            is_deleted: false,
        }
    }
}

#[derive(Clone, PartialEq, Debug)]
pub struct NotebookDoc {
    pub id: String,
    pub title: String,
    pub subject: String,
    pub mode: CanvasMode,
    pub paper_theme: PaperTheme,
    pub active_page_index: usize,
    pub pages: Vec<NotePage>,
    pub updated_at_ms: i64,
}

impl NotebookDoc {
    pub fn new(id: impl Into<String>, title: impl Into<String>) -> Self {
        Self {
            id: id.into(),
            title: title.into(),
            subject: "数学".into(),
            mode: CanvasMode::A4Paged,
            paper_theme: PaperTheme::WarmIvory,
            active_page_index: 0,
            pages: vec![NotePage::new("page-0")],
            updated_at_ms: 0,
        }
    }
}

/// Converts Android signed 32-bit ARGB color (`Int`) to normalized RGBA `[f32; 4]`.
pub fn argb_to_rgba_f32(argb: u32) -> [f32; 4] {
    let a = ((argb >> 24) & 0xff) as f32 / 255.0;
    let r = ((argb >> 16) & 0xff) as f32 / 255.0;
    let g = ((argb >> 8) & 0xff) as f32 / 255.0;
    let b = (argb & 0xff) as f32 / 255.0;
    [r, g, b, a]
}
